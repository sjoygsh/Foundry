//! The kernel: what persists between frames, and the interaction model built on it.
//!
//! An immediate-mode UI is three ideas and a loop. A widget is a function call, not an
//! object, so there is no second copy of the state being displayed that can drift from the
//! first. Two ids carry all the interaction state: `hot` is the widget under the pointer,
//! `active` is the one the pointer went down on and has not released. And layout is a
//! cursor rather than a solver.
//!
//! **This is the first subsystem in Foundry whose state is a memory of what the user was
//! doing a frame ago.** Everything else recomputes from state the game owns; a half-finished
//! drag exists nowhere but here, while the widget it belongs to is described afresh every
//! frame. Identity (`id.zig`) is how those two facts are reconciled.
//!
//! Design: `docs/design/ui.md` §2 and §4.

const std = @import("std");
const core = @import("core");

const Allocator = std.mem.Allocator;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Id = @import("id.zig").Id;
const Input = @import("input.zig").Input;
const Nav = @import("input.zig").Nav;
const draw = @import("draw.zig");
const layout = @import("layout.zig");
const Skin = @import("skin.zig").Skin;
const edit = @import("edit.zig");
const motion = @import("motion.zig");
const state_mod = @import("state.zig");
const style_mod = @import("style.zig");
const Style = style_mod.Style;
const Region = layout.Region;

const log = core.log.scoped(.ui);

/// What a widget learns about itself from one call to `interact`.
pub const Interaction = struct {
    /// The pointer is over this widget and nothing above it. Stable for the whole frame:
    /// see `Context.hot` for why it is a frame behind.
    hot: bool = false,
    /// The pointer went down on this widget and has not come up.
    active: bool = false,
    /// The pointer went down on this widget **this frame**.
    pressed: bool = false,
    /// The pointer came up over this widget after going down on it. The event a button
    /// means by "clicked", and deliberately not "the pointer went down", so that a user who
    /// presses the wrong control can slide off it and let go without consequence.
    clicked: bool = false,
    /// The widget was refused because another widget already used its id this frame. Its
    /// caller should still draw it — an inert control is easier to find than a missing one.
    duplicate: bool = false,
    /// The widget is inside a disabled scope. It is drawn, faded, and nothing else in this
    /// answer is ever true for it.
    disabled: bool = false,
    /// This frame's press is the second (or later) of a quick run on this same widget, by the
    /// window system's click count (`platform.MouseState.clicks`), so the user's own
    /// double-click setting decides it and the kernel keeps no timer (ADR-0097).
    double_clicked: bool = false,
};

/// What a focusable widget learns about navigation from `Context.focusable`.
pub const Focus = struct {
    /// Navigation is on this widget.
    focused: bool = false,
    /// `accept` was pressed with focus here: what a pointer click would have been. Consumed.
    accept: bool = false,
};

/// A direction or edge of `Nav` a focused widget may take for itself (`Context.takeNav`).
pub const NavIntent = enum { up, down, left, right, next, previous, accept, back };

/// One widget that can take focus this frame, in description order.
const Focusable = struct {
    id: Id,
    bounds: Rect,
    rank: u8,
};

/// How many popups may be open inside one another (`game-ui.md` §4). A ninth is refused with
/// a warning: a caller nesting that deep has lost track, and from M48 the caller may be a mod.
pub const max_popups = 8;

/// One open popup or modal this frame, outermost first.
pub const Popup = struct {
    id: Id,
    bounds: Rect,
    /// The rectangle it was opened from. A press there is the opener's to answer (a dropdown
    /// toggles), so it never closes the popup as a press outside.
    anchor: Rect,
    modal: bool,
    /// The pointer is inside a popup opened from within this one, found as those end first.
    pointer_inside: bool = false,
    /// The fade around it, given back when it ends.
    fade: f32 = 1,
};

pub const Context = struct {
    gpa: Allocator,
    style: Style,
    /// The optional image-backed half of a game's theme (ADR-0041). A value beside
    /// `style`, replaced by the host when content changes and read but never written by
    /// the kernel. Null is the debug widget set: every widget keeps its flat drawing.
    /// The slices inside a skin are borrowed, so its producer must outlive every frame
    /// that installs it here.
    skin: ?Skin = null,
    input: Input = .{},
    list: draw.DrawList = .{},
    /// The open regions, outermost first (`layout.zig`). Reset every frame to one region
    /// covering the viewport, so there is always somewhere to put a widget.
    regions: layout.Stack = .{},

    /// The widget under the pointer, **resolved at the end of the previous frame**.
    ///
    /// This is the one piece of an immediate-mode UI that surprises people, and the reason
    /// is overlap. Widgets are described back to front, so whether a given widget is the
    /// topmost one under the pointer is not known until every widget has been described.
    /// Resolving `hot` in `end` and reading it during the next frame buys two things at
    /// once: a widget's hot state is consistent for the whole frame it draws in, and the
    /// topmost widget wins regardless of description order.
    ///
    /// The cost is one frame of latency between the pointer arriving over a control and the
    /// control accepting a press. With a physical pointer that is invisible — a person
    /// cannot see a button and press it inside 16ms — and it is what every immediate-mode UI
    /// that handles overlap correctly pays. `ui.md` §14 records the case where it is not
    /// free: synthesised or touch input that arrives already inside the control.
    hot: Id = .none,
    active: Id = .none,
    focus: Id = .none,

    /// Accumulated during the frame; becomes `hot` in `end`. Last writer wins, which is the
    /// topmost widget because description order is paint order.
    next_hot: Id = .none,

    /// Every id used this frame, so a collision is reported rather than silently giving one
    /// widget's clicks to another. Cleared, not freed, each frame.
    ///
    /// This costs one hash insert per widget. If it ever appears in the profiler M6 is
    /// building, gating it behind `runtime_safety` is the fix; guessing that it will before
    /// there is a profiler would be optimising ahead of measuring (rule 2).
    seen: std.AutoHashMapUnmanaged(Id, void) = .empty,
    duplicates: u32 = 0,

    /// What the kernel remembers between frames for the few widgets that need anything
    /// remembered: a scroll offset, a header's open flag, a caret (`state.zig`). Swept in
    /// `begin`, so a panel nobody has described for ten seconds gives its bytes back.
    states: state_mod.Store = .{},

    /// The pointer is over a container that swallows it, whether or not it reached a
    /// control. Set by `blockPointer`, cleared every frame, and read by `wantsPointer`.
    ///
    /// Without this, clicking the empty part of a debug panel would walk the player: the
    /// panel is not a widget, so nothing would be hot, so capture would say the UI did not
    /// want the click. `ui.md` §4 describes capture in terms of hot and active only; a
    /// container blocking the pointer is the part implementation added, and `samples/room`
    /// at step 6 is where it stops being theoretical.
    pointer_blocked: bool = false,

    /// A widget is **consuming typing** this frame. Set by `blockKeyboard`, cleared every
    /// frame, and read by `wantsKeyboard`.
    ///
    /// Separate from `focus`, and that separation is the whole of what this field is for.
    /// Focus is set by a press on *any* widget, so a game that asked "does something have
    /// focus" would stop answering its own movement keys the moment the user dragged a
    /// slider, and would go on ignoring them until they clicked the world again. What a
    /// game needs to know is narrower: is a control eating the characters I am about to
    /// read. Only a text field says yes.
    keyboard_blocked: bool = false,

    /// How many disabled scopes are open (`beginDisabled`). Nested scopes are one scope: a
    /// widget is disabled when any scope around it is.
    disabled_depth: u32 = 0,
    /// Anchored regions open (`ui.beginAnchored`): what is in them takes no input or focus.
    anchored_depth: u32 = 0,

    in_frame: bool = false,

    /// The viewport `begin` was given: what popups and tooltips are kept inside.
    viewport: Rect = .{},

    /// The popups open now, outermost first. A widget's **rank** is how many are open around
    /// it: zero on the screen, one inside a popup, and so on.
    popups: [max_popups]Popup = undefined,
    popup_depth: u8 = 0,
    /// The rank of `next_hot`, so a widget in a popup wins the pointer from one on the screen
    /// whatever their description order (`game-ui.md` §4).
    next_hot_rank: u8 = 0,
    /// The highest rank of a popup whose rectangle holds the pointer (every rank, for a
    /// modal): nothing ranked below it may be hot.
    block_rank: u8 = 0,

    /// The last widget `interact` answered, and where: what a `tooltip` attaches to.
    last_widget: Id = .none,
    last_bounds: Rect = .{},
    /// The widget that has been `hot` since `hover_time` seconds of `Input.dt` ago.
    hover: Id = .none,
    hover_time: f32 = 0,
    /// The widget the last press went down on, so a double-click is one on the same widget.
    last_press: Id = .none,

    // -- focus and navigation (`game-ui.md` §5) ---------------------------------------------

    /// Every widget that could take focus this frame, in description order with its rank.
    focusables: std.ArrayList(Focusable) = .empty,
    /// The intents a focused widget took for itself this frame, so focus does not also move.
    nav_taken: Nav = .{},
    /// The focus ring shows: set by a navigation intent, cleared when the pointer moves, so a
    /// mouse user never sees it and a pad user always does.
    focus_visible: bool = false,
    /// Moving the pointer onto a focusable widget moves the focus to it: the host's switch,
    /// for a game menu whose rows highlight under the pointer. A resting pointer never holds
    /// the focus against the keys.
    focus_follows_pointer: bool = false,
    /// The widget consuming typing and the arrows: a field taken by a press or by `accept`.
    /// Always the focused widget or none.
    editing: Id = .none,
    /// `back` reached the game this frame: no popup took it and nothing was being edited.
    back_requested: bool = false,
    /// How long focus has been where it is, in `Input.dt` seconds: a tooltip's delay for a
    /// pad user.
    focus_time: f32 = 0,
    /// Where the pointer was last frame, so a frame knows whether it moved.
    last_pointer: Vec2 = .{},
    pointer_moved: bool = false,
    /// The highest rank any focusable reached last frame, and, per rank, the widget focus left
    /// when a popup of that rank took it, to give it back when the popup closes.
    last_top_rank: u8 = 0,
    return_to: [max_popups + 1]Id = @splat(.none),
    /// The innermost popup described this frame: what `back` closes.
    top_popup: Id = .none,
    /// Where the focus goes when the next popup takes the stage, if it is there: a dropdown's
    /// chosen row rather than its first (`focusWhenOpened`).
    open_focus: Id = .none,
    /// The undo history of the editor being edited (`edit.zig`), forgotten when the focus leaves
    /// it.
    history: edit.History = .{},
    /// What a copy or cut this frame left for the host to put on the clipboard (`copied`).
    copy: std.ArrayList(u8) = .empty,
    has_copy: bool = false,
    /// An editor's scratch: cleaned text, and an area's drawn lines. Kept for their capacity.
    edit_scratch: std.ArrayList(u8) = .empty,
    edit_lines: std.ArrayList(edit.Line) = .empty,
    /// Values in motion (`motion.zig`, `game-ui.md` §6).
    motion: motion.Store = .{},
    /// Counts frames begun, so a value asked for twice in one frame steps once. Not
    /// `Input.frame`, which a caller may leave at zero.
    serial: u64 = 0,
    /// The product of every fade open now (a popup fading in, a screen entering); a disabled
    /// scope dims further by `Style.disabled_alpha`.
    fade: f32 = 1,

    pub fn init(gpa: Allocator, style: Style) Context {
        return .{ .gpa = gpa, .style = style };
    }

    pub fn deinit(self: *Context) void {
        self.list.deinit(self.gpa);
        self.regions.deinit(self.gpa);
        self.seen.deinit(self.gpa);
        self.states.deinit(self.gpa);
        self.motion.deinit(self.gpa);
        self.history.deinit(self.gpa);
        self.copy.deinit(self.gpa);
        self.edit_scratch.deinit(self.gpa);
        self.edit_lines.deinit(self.gpa);
        self.focusables.deinit(self.gpa);
        self.* = undefined;
    }

    /// Adopt this frame's input and clear last frame's description.
    ///
    /// `viewport` is the whole area the UI may use, in the same screen points the pointer
    /// is reported in. It becomes the outermost region, so a widget described without a
    /// panel around it still lands somewhere sensible and `begin` never has to allocate.
    pub fn begin(self: *Context, input: Input, viewport: Rect) void {
        if (self.in_frame) {
            // Reported, not asserted: a caller that lost track of its frames still gets a
            // working UI, and the message says which rule was broken.
            log.warn("begin called twice without end; the previous frame is discarded", .{});
        }
        self.in_frame = true;
        self.input = input;
        self.viewport = layout.sanitize(viewport);
        self.popup_depth = 0;
        self.next_hot_rank = 0;
        self.block_rank = 0;
        self.last_widget = .none;
        self.focusables.clearRetainingCapacity();
        self.nav_taken = .{};
        self.back_requested = false;
        self.top_popup = .none;
        self.pointer_moved = !std.meta.eql(input.pointer, self.last_pointer);
        self.last_pointer = input.pointer;
        // The ring follows the hand in use: hidden by a moving pointer, shown by navigation,
        // and decided before the frame's widgets draw it.
        if (self.pointer_moved) self.focus_visible = false;
        if (input.nav.any()) self.focus_visible = true;
        self.list.reset();
        self.regions.reset(.init(viewport, .vertical, self.style.spacing, .root));
        self.seen.clearRetainingCapacity();
        self.duplicates = 0;
        self.next_hot = .none;
        self.pointer_blocked = false;
        self.keyboard_blocked = false;
        self.disabled_depth = 0;
        self.anchored_depth = 0;
        self.fade = 1;
        self.has_copy = false;
        self.serial +%= 1;
        self.states.sweep(input.frame);
        self.motion.sweep(input.frame);
    }

    /// Resolve what the frame described. After this the draw list is complete and the
    /// capture queries below are answerable.
    pub fn end(self: *Context) void {
        if (!self.in_frame) {
            log.warn("end called without begin", .{});
            return;
        }
        self.in_frame = false;

        if (self.list.clipDepth() != 0) {
            log.warn("frame ended with {d} clip rectangle(s) unpopped", .{self.list.clipDepth()});
        }
        if (self.regions.depth() != 0) {
            log.warn("frame ended with {d} region(s) unclosed", .{self.regions.depth()});
        }
        if (self.duplicates != 0) {
            log.warn("{d} widget id(s) were used more than once this frame", .{self.duplicates});
        }
        if (self.disabled_depth != 0) {
            log.warn("frame ended with {d} disabled scope(s) open", .{self.disabled_depth});
        }
        if (self.popup_depth != 0) {
            log.warn("frame ended with {d} popup(s) unended", .{self.popup_depth});
            self.popup_depth = 0;
        }
        // The popups' and the tooltip's commands, joined after the screen's in paint order.
        // Allocation failure loses them for one frame rather than the frame itself.
        self.list.finish(self.gpa) catch log.warn("out of memory joining the popup layers; they are not drawn this frame", .{});

        // A widget under an open popup is not hot, however late it was described.
        const candidate: Id = if (self.next_hot_rank < self.block_rank) .none else self.next_hot;

        // A release no widget consumed ends the drag anyway. This has to happen *after* the
        // widgets have run, not before: clearing `active` in `begin` would eat the release
        // the widget was waiting for and no button would ever report a click. Without it, a
        // pointer released outside the window leaves a widget active forever and the next
        // click anywhere goes to it.
        if (self.input.pointerReleased()) self.active = .none;

        // A press that reached no widget takes the keyboard away from whatever had it.
        // Without this a text field goes on consuming typing after the user has clicked
        // somewhere else, which is the one focus rule a mouse-driven overlay needs — the
        // rest of focus handling is tab order, and `ui.md` §14 leaves that out of M6.
        if (self.input.pointerPressed() and candidate.isNone()) {
            self.focus = .none;
            self.editing = .none;
            self.last_press = .none;
        }

        // An active widget keeps the pointer even when it wanders off — that is what makes
        // a slider drag. Otherwise the topmost widget the pointer reached becomes hot.
        self.hot = if (self.active.isNone()) candidate else self.active;

        const focus_before = self.focus;
        self.navigate(candidate);
        // An editor's history is its own while it has the focus, and forgotten when it leaves:
        // the caller may rewrite an unfocused buffer, and a history that outlived it could undo
        // into text it never recorded (`game-ui.md` §8).
        if (!self.history.owner.isNone() and self.history.owner != self.focus) self.history.clear();

        // How long the hot widget has been hot, in the caller's seconds: a tooltip's delay.
        const dt = if (std.math.isFinite(self.input.dt) and self.input.dt > 0) self.input.dt else 0;
        self.focus_time = if (self.focus == focus_before and !self.focus.isNone()) self.focus_time + dt else 0;
        if (!self.hot.isNone() and self.hot == self.hover) {
            self.hover_time += dt;
        } else {
            self.hover = self.hot;
            self.hover_time = 0;
        }
    }

    /// The whole interaction model, in one call that every widget makes.
    ///
    /// A widget passes the rectangle it has decided to occupy and is told what the user did
    /// to it. Nothing is drawn here: describing and interacting are separate so a widget can
    /// choose its appearance from the answer.
    pub fn interact(self: *Context, id: Id, bounds: Rect) Interaction {
        if (id.isNone()) return .{};
        // An anchored region is a label over the world, never a control (`game-ui.md` §11.3).
        if (self.disabled_depth != 0 or self.anchored_depth != 0) return self.inert(id, bounds);
        if (!self.claim(id)) return .{ .duplicate = true };
        self.last_widget = id;
        self.last_bounds = bounds;

        const inside = bounds.contains(self.input.pointer);
        if (inside and self.popup_depth >= self.next_hot_rank) {
            self.next_hot = id;
            self.next_hot_rank = self.popup_depth;
        }

        var result: Interaction = .{ .hot = self.hot == id };

        if (self.active == id) {
            result.active = true;
            if (self.input.pointerReleased()) {
                result.clicked = inside;
                self.active = .none;
                result.active = false;
            }
        } else if (self.hot == id and self.active.isNone() and self.input.pointerPressed()) {
            self.active = id;
            self.focus = id;
            result.active = true;
            result.pressed = true;
            result.double_clicked = self.input.keys.mouse.clicks >= 2 and self.last_press == id;
            self.last_press = id;
        }

        return result;
    }

    /// True when a widget is hot or active, meaning **the game should not act on the
    /// pointer this frame**.
    ///
    /// Deliberately advisory. The kernel cannot filter the game's input without sitting
    /// between the game and `platform`, which would invert the layering and make the UI a
    /// mandatory part of every frame — the same rule `app-and-frame-loop.md` already applies
    /// to events, and for the same reason: what is obviously the overlay's click today is a
    /// game's binding tomorrow.
    /// Answered from the rectangles described **this** frame, not last frame's: `hot` has
    /// already been resolved by the time a caller asks, so a pointer arriving over a
    /// control is captured on the frame it arrives even though the control itself will not
    /// accept a press until the next one. Erring that way round is deliberate — a frame
    /// where neither the UI nor the game acts is a missed click; a frame where both act is
    /// a player who walked into a wall because they closed a panel.
    pub fn wantsPointer(self: *const Context) bool {
        return self.pointer_blocked or !self.hot.isNone() or !self.active.isNone();
    }

    /// True when a widget has keyboard focus **and will consume typing**, meaning the game
    /// should not read its own typed bindings this frame.
    ///
    /// Answered from what was described this frame, like `wantsPointer` and for the same
    /// reason. A field that is no longer described — the panel holding it was closed —
    /// wants nothing, whatever `focus` still says.
    ///
    /// **What a game holds back is the bindings a keyboard *types*.** A text field consumes
    /// characters and the keys that edit them; it does not consume escape, and a game that
    /// gave up its quit key while a field had focus would be a game with no way out of its
    /// own text box. `samples/room` is where that line is drawn in practice.
    pub fn wantsKeyboard(self: *const Context) bool {
        return self.keyboard_blocked;
    }

    pub fn isHot(self: *const Context, id: Id) bool {
        return self.hot == id and !id.isNone();
    }
    pub fn isActive(self: *const Context, id: Id) bool {
        return self.active == id and !id.isNone();
    }
    pub fn isFocused(self: *const Context, id: Id) bool {
        return self.focus == id and !id.isNone();
    }

    /// What the kernel remembers about `id`, created at its default the first time.
    ///
    /// **Never fails**, and the pointer is valid only until the next widget asks for one —
    /// widgets read it and write it inside a single call and never keep it. Anything a
    /// caller owns belongs with the caller instead; see `state.zig` for where that line is.
    pub fn stateOf(self: *Context, id: Id) *state_mod.State {
        return self.states.entry(self.gpa, id, self.input.frame);
    }

    /// Give up focus and any drag in progress. What a caller does when the overlay closes,
    /// or when the window loses focus and the release event will never arrive.
    pub fn clearInteraction(self: *Context) void {
        self.hot = .none;
        self.active = .none;
        self.focus = .none;
        self.editing = .none;
        self.next_hot = .none;
        self.pointer_blocked = false;
        self.keyboard_blocked = false;
    }

    // -- layout ----------------------------------------------------------------------

    /// The region widgets are currently placing themselves in. Never null: the outermost
    /// one covers the viewport `begin` was given.
    pub fn region(self: *Context) *Region {
        return self.regions.current();
    }

    /// Reserve the next rectangle for a widget that wants to be `desired` big. The region's
    /// axis decides which component of `desired` is honoured and which is stretched, so one
    /// widget stacks in a panel and sits side by side in a row without knowing which.
    pub fn take(self: *Context, desired: Vec2) Rect {
        return self.regions.current().takeSize(desired);
    }

    /// Place widgets inside `bounds` until the matching `endRegion`. `seed` names the
    /// region for id purposes; `.none` keeps the enclosing seed.
    pub fn beginRegion(
        self: *Context,
        bounds: Rect,
        axis: layout.Axis,
        spacing: f32,
        seed: Id,
    ) Allocator.Error!void {
        const inherited = if (seed.isNone()) self.regions.seed() else seed;
        try self.regions.push(self.gpa, .init(bounds, axis, spacing, inherited));
    }

    /// False when there was no nested region to close — reported rather than asserted, and
    /// the outermost region survives it, so a caller that miscounted still gets a frame.
    pub fn endRegion(self: *Context) bool {
        if (!self.regions.pop()) {
            log.warn("endRegion without a matching beginRegion", .{});
            return false;
        }
        return true;
    }

    /// Ids seeded by the current region, so the same call inside two panels names two
    /// widgets. Display text is never a source of identity — see `id.zig`.
    pub fn childId(self: *const Context, name: []const u8) Id {
        return self.regions.seed().child(name);
    }

    pub fn childIndex(self: *const Context, index: usize) Id {
        return self.regions.seed().childIndex(index);
    }

    // -- clipping --------------------------------------------------------------------

    pub fn pushClip(self: *Context, bounds: Rect) Allocator.Error!void {
        try self.list.pushClip(self.gpa, bounds);
    }

    pub fn popClip(self: *Context) Allocator.Error!void {
        if (!try self.list.popClip(self.gpa)) {
            log.warn("popClip without a matching pushClip", .{});
        }
    }

    // -- disabled scopes ---------------------------------------------------------------

    /// Everything described until the matching `endDisabled` is disabled: drawn faded by
    /// `Style.disabled_alpha`, and taking no hover, press or focus (ADR-0041). It still
    /// keeps the pointer from the game — a click on a greyed-out button must not walk the
    /// player — and it hides whatever is under it from the pointer, as any widget on top
    /// does.
    pub fn beginDisabled(self: *Context) void {
        self.disabled_depth += 1;
        self.refade();
    }

    /// Closes the innermost disabled scope. An unmatched call is reported, not asserted: from
    /// Step 7 a mod may be the caller (CLAUDE.md §7).
    pub fn endDisabled(self: *Context) void {
        if (self.disabled_depth == 0) {
            log.warn("endDisabled without a matching beginDisabled", .{});
            return;
        }
        self.disabled_depth -= 1;
        self.refade();
    }

    /// The draw list's fade from the fades open and the disabled scope.
    fn refade(self: *Context) void {
        self.list.fade = if (self.disabled_depth != 0) self.fade * self.style.disabled_alpha else self.fade;
    }

    /// Multiply the fade by `by` until `popFade` is given what this returned.
    pub fn pushFade(self: *Context, by: f32) f32 {
        const saved = self.fade;
        self.fade = saved * std.math.clamp(by, 0, 1);
        self.refade();
        return saved;
    }

    pub fn popFade(self: *Context, saved: f32) void {
        self.fade = saved;
        self.refade();
    }

    // -- motion ------------------------------------------------------------------------

    /// Step the value `id` toward `target` over `seconds` on `ease`, by this frame's
    /// `Input.dt`, and return it (`game-ui.md` §6). Created at its target, so a value that
    /// starts where it should be never moves; `animateFrom` names a start. A `dt` of zero
    /// jumps to the target.
    pub fn animate(self: *Context, id: Id, target: f32, seconds: f32, ease: motion.Ease) f32 {
        return self.animateFrom(id, target, target, seconds, ease);
    }

    /// `animate`, created at `start` the first time it is asked for.
    pub fn animateFrom(self: *Context, id: Id, start: f32, target: f32, seconds: f32, ease: motion.Ease) f32 {
        return self.motion.step(self.gpa, id, .{
            .start = start,
            .target = target,
            .seconds = seconds,
            .ease = ease,
            .dt = self.input.dt,
            .serial = self.serial,
            .frame = self.input.frame,
        });
    }

    /// Forget the motion of `id`, so it starts again the next time it is asked for.
    pub fn restartMotion(self: *Context, id: Id) void {
        self.motion.forget(id);
    }

    /// How far into view `id` has come since it appeared, 0 to 1, over `seconds`.
    pub fn appear(self: *Context, id: Id, seconds: f32) f32 {
        return self.animateFrom(id.child(motion_appear), 0, 1, seconds, .out_cubic);
    }

    /// Forget that `id` appeared, so its next appearance comes into view again.
    pub fn disappear(self: *Context, id: Id) void {
        self.motion.forget(id.child(motion_appear));
    }

    /// A control's fill for `interaction`: `base` blending toward `hot` over the style's
    /// `hover` and toward `active` over its `press`, instead of switching. With a `dt` of zero
    /// it is exactly the colour the state names: `active` when pressed, else `hot` when hot,
    /// else `base`.
    pub fn blendFill(self: *Context, id: Id, base: style_mod.Color, hot: style_mod.Color, active: style_mod.Color, interaction: Interaction) style_mod.Color {
        const t = self.style.transitions;
        const toward_hot = self.animate(id.child(motion_hot), if (interaction.hot) 1 else 0, t.hover, .out_cubic);
        const toward_active = self.animate(id.child(motion_active), if (interaction.active) 1 else 0, t.press, .out_cubic);
        return mix(mix(base, hot, toward_hot), active, toward_active);
    }

    pub fn isDisabled(self: *const Context) bool {
        return self.disabled_depth != 0;
    }

    /// `interact` for a widget in a disabled scope. The id is still claimed, so a duplicate
    /// is still found; a widget disabled while held or focused lets go of both.
    fn inert(self: *Context, id: Id, bounds: Rect) Interaction {
        const duplicate = !self.claim(id);
        if (bounds.contains(self.input.pointer)) {
            if (self.popup_depth >= self.next_hot_rank) {
                self.next_hot = .none;
                self.next_hot_rank = self.popup_depth;
            }
            self.pointer_blocked = true;
        }
        if (self.active == id) self.active = .none;
        if (self.focus == id) self.focus = .none;
        return .{ .disabled = true, .duplicate = duplicate };
    }

    /// Take the pointer away from the game while it is inside `bounds`, without competing
    /// for `hot`. What a container does: a panel is not a widget and must not be one — if
    /// it claimed `hot` it would take the press meant for the control the pointer moved
    /// onto — but a click on its empty half still must not reach the world behind it.
    pub fn blockPointer(self: *Context, bounds: Rect) void {
        if (bounds.contains(self.input.pointer)) self.pointer_blocked = true;
    }

    /// Declare that this widget is consuming typing. What a text field does while it has
    /// focus, and the only thing `wantsKeyboard` reports.
    ///
    /// A widget declares this rather than the kernel inferring it, for the same reason
    /// `blockPointer` exists: the kernel cannot know which of the controls a caller wrote
    /// treats a keystroke as a character and which treats it as a shortcut.
    pub fn blockKeyboard(self: *Context) void {
        self.keyboard_blocked = true;
    }

    // -- focus and navigation ------------------------------------------------------------

    /// Declare that `id`, answered by `interaction` and occupying `bounds`, can take focus,
    /// and learn what navigation does to it. Every widget that can be acted on calls this
    /// after `interact`; a label or an image never does. A disabled or duplicate widget is
    /// not focusable. Draws the focus ring around it when it is focused and the ring shows.
    pub fn focusable(self: *Context, id: Id, bounds: Rect, interaction: Interaction) Allocator.Error!Focus {
        if (id.isNone() or interaction.disabled or interaction.duplicate) return .{};
        self.focusables.append(self.gpa, .{ .id = id, .bounds = bounds, .rank = self.popup_depth }) catch {
            // Losing one widget's place in the focus order under memory pressure is better
            // than losing the widget.
            log.warn("out of memory recording the focus order; widget 0x{x:0>16} is not focusable this frame", .{id.bits()});
        };
        if (self.focus != id) return .{};
        if (self.focus_visible) try self.drawRing(bounds);
        return .{ .focused = true, .accept = self.takeNav(id, .accept) };
    }

    /// Take one of this frame's intents for the focused widget `id`, so focus does not also
    /// move by it: a slider takes `left` and `right`, a field being edited takes the arrows.
    /// False when `id` is not focused, the intent was not pressed, or something took it first.
    pub fn takeNav(self: *Context, id: Id, intent: NavIntent) bool {
        if (id.isNone() or self.focus != id) return false;
        switch (intent) {
            inline else => |tag| {
                const name = @tagName(tag);
                if (!@field(self.input.nav, name) or @field(self.nav_taken, name)) return false;
                @field(self.nav_taken, name) = true;
                return true;
            },
        }
    }

    /// Put the focus on `id` now: a screen's first control, or a layout's named node.
    /// The text a copy or cut left this frame, for the host to put on the clipboard after `end`
    /// (`game-ui.md` §8); null when nothing was copied. Borrowed until the next `begin`.
    pub fn copied(self: *const Context) ?[]const u8 {
        return if (self.has_copy) self.copy.items else null;
    }

    /// Leave `text` for the host's clipboard. An editor's call.
    pub fn setCopied(self: *Context, text: []const u8) Allocator.Error!void {
        self.copy.clearRetainingCapacity();
        try self.copy.appendSlice(self.gpa, text);
        self.has_copy = true;
    }

    /// When the popup about to open takes the focus, give it to `id` if `id` is in it, instead
    /// of its first widget. Forgotten once a popup has opened.
    pub fn focusWhenOpened(self: *Context, id: Id) void {
        self.open_focus = id;
    }

    pub fn setFocus(self: *Context, id: Id) void {
        self.focus = id;
        if (self.editing != id) self.editing = .none;
    }

    pub fn isEditing(self: *const Context, id: Id) bool {
        return self.editing == id and !id.isNone();
    }

    /// `id` takes typing and the arrows until `endEditing`, focus leaving it, or `back`.
    pub fn beginEditing(self: *Context, id: Id) void {
        self.focus = id;
        self.editing = id;
    }

    pub fn endEditing(self: *Context) void {
        self.editing = .none;
    }

    /// `back` reached the game this frame: no popup closed and no edit ended. What a game
    /// reads after `end` to pop its own screen.
    pub fn backRequested(self: *const Context) bool {
        return self.back_requested;
    }

    /// Move the focus at `end`, by this frame's intents, over this frame's focusable widgets.
    fn navigate(self: *Context, hot: Id) void {
        const nav = self.input.nav;
        const all = self.focusables.items;
        var top: u8 = 0;
        for (all) |f| top = @max(top, f.rank);
        const here = self.indexOf(self.focus, top);

        // A popup took the stage: remember where focus was, and move it inside. A popup closed:
        // give the focus back to what opened it, if that is still here.
        if (top > self.last_top_rank) {
            self.return_to[top] = self.focus;
            if (here == null) self.focus = if (self.indexOf(self.open_focus, top) != null) self.open_focus else self.firstAt(top);
            self.open_focus = .none;
        } else if (top < self.last_top_rank and here == null) {
            const back_to = self.return_to[self.last_top_rank];
            if (self.indexOf(back_to, top) != null) self.focus = back_to;
        }
        self.last_top_rank = top;

        // `back` closes the innermost popup before it reaches the game.
        if (nav.back and !self.nav_taken.back) {
            if (!self.top_popup.isNone()) self.closePopup(self.top_popup) else self.back_requested = true;
        }

        if (self.indexOf(self.focus, top)) |at| {
            if (nav.next and !self.nav_taken.next) {
                self.focus = self.nthAt(top, at, 1);
            } else if (nav.previous and !self.nav_taken.previous) {
                self.focus = self.nthAt(top, at, -1);
            } else if (self.direction()) |dir| {
                if (self.nearest(all[at], dir, top)) |to| self.focus = to;
            }
        } else if (nav.next or (self.direction() != null)) {
            self.focus = self.firstAt(top);
        } else if (nav.previous) {
            self.focus = self.lastAt(top);
        }

        if (self.focus_follows_pointer and self.pointer_moved and self.indexOf(hot, top) != null) self.focus = hot;
        if (self.editing != self.focus) self.editing = .none;
    }

    /// The direction pressed and not taken, as a unit vector in screen space (+y down).
    fn direction(self: *const Context) ?Vec2 {
        const nav = self.input.nav;
        const taken = self.nav_taken;
        if (nav.up and !taken.up) return .init(0, -1);
        if (nav.down and !taken.down) return .init(0, 1);
        if (nav.left and !taken.left) return .init(-1, 0);
        if (nav.right and !taken.right) return .init(1, 0);
        return null;
    }

    /// The focusable of rank `top` nearest `from` in direction `dir`: its centre within 45° of
    /// the direction, scored by the distance along it plus twice the distance across it, ties
    /// to description order. Null when nothing lies that way, and the focus stays.
    fn nearest(self: *const Context, from: Focusable, dir: Vec2, top: u8) ?Id {
        const origin = centre(from.bounds);
        var best: ?Id = null;
        var best_score: f32 = std.math.inf(f32);
        for (self.focusables.items) |f| {
            if (f.rank != top or f.id == from.id) continue;
            const delta = centre(f.bounds).sub(origin);
            const along = delta.dot(dir);
            // Across is the gap between the two rectangles' spans, not their centres: a wide
            // row straight under a narrow control is straight down, wherever its centre is.
            const across = spanGap(from.bounds, f.bounds, dir);
            if (!(along > 0) or across > along) continue;
            const score = along + 2 * across;
            if (score < best_score) {
                best_score = score;
                best = f.id;
            }
        }
        return best;
    }

    /// How far apart `a` and `b` are across `dir`: zero when their spans across it overlap.
    fn spanGap(a: Rect, b: Rect, dir: Vec2) f32 {
        if (dir.x != 0) return @max(0, @max(a.y, b.y) - @min(a.y + a.h, b.y + b.h));
        return @max(0, @max(a.x, b.x) - @min(a.x + a.w, b.x + b.w));
    }

    fn indexOf(self: *const Context, id: Id, top: u8) ?usize {
        if (id.isNone()) return null;
        for (self.focusables.items, 0..) |f, i| if (f.rank == top and f.id == id) return i;
        return null;
    }

    fn firstAt(self: *const Context, top: u8) Id {
        for (self.focusables.items) |f| if (f.rank == top) return f.id;
        return .none;
    }

    fn lastAt(self: *const Context, top: u8) Id {
        var last: Id = .none;
        for (self.focusables.items) |f| if (f.rank == top) {
            last = f.id;
        };
        return last;
    }

    /// The focusable of rank `top` one place from the one at `at`, forward when `by` is positive, wrapping.
    fn nthAt(self: *const Context, top: u8, at: usize, by: i2) Id {
        const items = self.focusables.items;
        var i = at;
        for (0..items.len) |_| {
            i = if (by > 0) (i + 1) % items.len else (i + items.len - 1) % items.len;
            if (items[i].rank == top) return items[i].id;
        }
        return items[at].id;
    }

    /// The ring around a focused widget: the theme's `focus` part when it has one, otherwise
    /// a frame of the focus colour just outside the widget, so it never covers the widget.
    fn drawRing(self: *Context, bounds: Rect) Allocator.Error!void {
        const t = @max(1, self.style.separator_thickness * 2);
        const ring: Rect = .init(bounds.x - t, bounds.y - t, bounds.w + t * 2, bounds.h + t * 2);
        if (self.skin) |skin| {
            if (skin.patch(.focus)) |patch| {
                return self.list.addNineSlice(self.gpa, ring, patch.source, patch.insets, skin.patch_scale, .white);
            }
        }
        const color = self.style.focus orelse self.style.accent;
        try self.list.addRect(self.gpa, .init(ring.x, ring.y, ring.w, t), color);
        try self.list.addRect(self.gpa, .init(ring.x, ring.y + ring.h - t, ring.w, t), color);
        try self.list.addRect(self.gpa, .init(ring.x, ring.y + t, t, ring.h - t * 2), color);
        try self.list.addRect(self.gpa, .init(ring.x + ring.w - t, ring.y + t, t, ring.h - t * 2), color);
    }

    // -- popups ------------------------------------------------------------------------

    /// Open the popup or modal `id` from the next frame it is described. Its open state is
    /// the kernel's, like a header's (`state.zig`), so the caller says when, not whether.
    pub fn openPopup(self: *Context, id: Id) void {
        if (id.isNone()) return;
        // Opened again, it fades in again.
        if (!self.isPopupOpen(id)) self.disappear(id);
        self.stateOf(id).open = true;
    }

    pub fn closePopup(self: *Context, id: Id) void {
        if (id.isNone() or self.states.peek(id) == null) return;
        self.stateOf(id).open = false;
    }

    pub fn isPopupOpen(self: *const Context, id: Id) bool {
        const state = self.states.peek(id) orelse return false;
        return state.open;
    }

    /// The rank of whatever is described now: how many popups are open around it.
    pub fn rank(self: *const Context) u8 {
        return self.popup_depth;
    }

    /// Enter the open popup `id` occupying `bounds`, opened from `anchor`: its commands go to
    /// the popup layer, its widgets outrank the screen, and the pointer inside it is its own.
    /// False, entering nothing, when the popup is closed or `max_popups` are already open.
    /// `ui.beginPopup` and `ui.beginModal` are its callers; they draw the panel.
    pub fn pushPopup(self: *Context, id: Id, bounds: Rect, anchor: Rect, modal: bool) Allocator.Error!bool {
        // Asked through `stateOf`, which touches it: an open popup described every frame is
        // never swept from under itself.
        if (id.isNone() or !self.stateOf(id).open) return false;
        if (self.popup_depth == max_popups) {
            log.warn("popup 0x{x:0>16} refused: {d} are already open inside one another", .{ id.bits(), max_popups });
            return false;
        }
        if (!try self.list.beginScope(self.gpa, .popup)) return false;
        const clean = layout.sanitize(bounds);
        self.popups[self.popup_depth] = .{ .id = id, .bounds = clean, .anchor = anchor, .modal = modal, .fade = self.fade };
        _ = self.pushFade(self.appear(id, self.style.transitions.popup));
        self.popup_depth += 1;
        self.top_popup = id;
        // A modal holds the pointer everywhere, and the keyboard with it: the game behind it
        // is waiting for an answer (`game-ui.md` §4).
        if (modal or clean.contains(self.input.pointer)) {
            self.block_rank = @max(self.block_rank, self.popup_depth);
            self.pointer_blocked = true;
        }
        if (modal) self.keyboard_blocked = true;
        return true;
    }

    /// Leave the innermost popup. A press this frame outside it, outside every popup opened
    /// from within it and outside its anchor closes it from the next frame; a modal closes only
    /// when its caller closes it. The press that closes a popup is not eaten: it reaches
    /// whatever it landed on, as every press does.
    pub fn popPopup(self: *Context) Allocator.Error!void {
        if (self.popup_depth == 0) {
            log.warn("endPopup without a matching beginPopup", .{});
            return;
        }
        _ = try self.list.endScope(self.gpa);
        self.popup_depth -= 1;
        const popup = self.popups[self.popup_depth];
        self.popFade(popup.fade);
        const pointer = self.input.pointer;
        const inside = popup.pointer_inside or popup.bounds.contains(pointer) or
            (!popup.modal and popup.anchor.contains(pointer));
        if (self.popup_depth > 0) {
            const parent = &self.popups[self.popup_depth - 1];
            parent.pointer_inside = parent.pointer_inside or inside;
        }
        if (!popup.modal and self.input.pointerPressed() and !inside) self.closePopup(popup.id);
    }

    /// False when this id has already been used this frame. Allocation failure is treated
    /// as "not a duplicate": losing collision *detection* under memory pressure is better
    /// than losing the widget.
    fn claim(self: *Context, id: Id) bool {
        const entry = self.seen.getOrPut(self.gpa, id) catch return true;
        if (entry.found_existing) {
            self.duplicates += 1;
            log.warn("widget id 0x{x:0>16} used more than once this frame", .{id.bits()});
            return false;
        }
        return true;
    }
};

const testing = std.testing;

fn testStyle() Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 20,
        .padding = .init(4, 4),
        .spacing = 2,
        .text = .white,
        .text_dim = .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 },
        .surface = .black,
        .control = .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 },
        .control_hot = .{ .r = 0.3, .g = 0.3, .b = 0.3, .a = 1 },
        .control_active = .{ .r = 0.4, .g = 0.4, .b = 0.4, .a = 1 },
        .accent = .{ .r = 0.2, .g = 0.5, .b = 0.9, .a = 1 },
    };
}

const screen: Rect = .init(0, 0, 800, 600);

/// One widget occupying `bounds`, described for one frame of `input`.
fn step(ctx: *Context, id: Id, bounds: Rect, input: Input) Interaction {
    ctx.begin(input, screen);
    const result = ctx.interact(id, bounds);
    ctx.end();
    return result;
}

const box: Rect = .init(0, 0, 100, 20);
const over_it: core.math.Vec2 = .init(50, 10);
const off_it: core.math.Vec2 = .init(500, 500);

test "press inside and release inside is exactly one click" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("ok");

    // Hovering first is not politeness, it is the model: `hot` resolves at the end of a
    // frame, so the frame that presses must be at least the second frame over the widget.
    _ = step(&ctx, id, box, .at(over_it, .up));
    try testing.expect(ctx.isHot(id));

    const pressed = step(&ctx, id, box, .at(over_it, .pressed));
    try testing.expect(pressed.pressed);
    try testing.expect(!pressed.clicked);

    const released = step(&ctx, id, box, .at(over_it, .released));
    try testing.expect(released.clicked);

    // And not again on the frame after.
    const after = step(&ctx, id, box, .at(over_it, .up));
    try testing.expect(!after.clicked);
}

test "press inside and release outside is not a click, then or later" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("ok");

    _ = step(&ctx, id, box, .at(over_it, .up));
    _ = step(&ctx, id, box, .at(over_it, .pressed));

    const released = step(&ctx, id, box, .at(off_it, .released));
    try testing.expect(!released.clicked);

    const after = step(&ctx, id, box, .at(over_it, .up));
    try testing.expect(!after.clicked);
}

test "a drag may leave the widget and come back" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("slider");

    _ = step(&ctx, id, box, .at(over_it, .up));
    _ = step(&ctx, id, box, .at(over_it, .pressed));

    // Off the widget and still held: active, which is what makes a slider keep tracking.
    const away = step(&ctx, id, box, .at(off_it, .held));
    try testing.expect(away.active);
    try testing.expect(ctx.isActive(id));

    const back = step(&ctx, id, box, .at(over_it, .released));
    try testing.expect(back.clicked);
}

test "the topmost widget wins the pointer, whatever order it was described in" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const under = Id.root.child("under");
    const over = Id.root.child("over");

    // Both cover the pointer. `over` is described second, so it is painted on top.
    ctx.begin(.at(over_it, .up), screen);
    _ = ctx.interact(under, box);
    _ = ctx.interact(over, box);
    ctx.end();

    try testing.expect(ctx.isHot(over));
    try testing.expect(!ctx.isHot(under));

    // And the click goes to the one on top, not to the one described first.
    ctx.begin(.at(over_it, .pressed), screen);
    const under_result = ctx.interact(under, box);
    const over_result = ctx.interact(over, box);
    ctx.end();
    try testing.expect(!under_result.pressed);
    try testing.expect(over_result.pressed);
}

test "identity survives the label changing every frame" {
    // The localisation case from `ui.md` §3, asserted rather than hoped for: a widget's id
    // is not derived from what it displays, so translating the UI mid-drag changes nothing.
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("confirm");

    _ = step(&ctx, id, box, .at(over_it, .up));
    _ = step(&ctx, id, box, .at(over_it, .pressed));
    try testing.expect(ctx.isActive(id));

    // The language changes. Nothing about identity does.
    for ([_][]const u8{ "Confirmer", "Bestatigen", "確認" }) |_| {
        const held = step(&ctx, id, box, .at(over_it, .held));
        try testing.expect(held.active);
    }

    const released = step(&ctx, id, box, .at(over_it, .released));
    try testing.expect(released.clicked);
}

test "a duplicate id is reported and inert, and the first widget still works" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("twice");

    _ = step(&ctx, id, box, .at(over_it, .up));

    ctx.begin(.at(over_it, .pressed), screen);
    const first = ctx.interact(id, box);
    const second = ctx.interact(id, box);
    ctx.end();

    try testing.expect(first.pressed);
    try testing.expect(second.duplicate);
    try testing.expect(!second.pressed);
    try testing.expectEqual(@as(u32, 1), ctx.duplicates);
}

test "capture is true over a control and false over empty space" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("ok");

    _ = step(&ctx, id, box, .at(off_it, .up));
    try testing.expect(!ctx.wantsPointer());

    _ = step(&ctx, id, box, .at(over_it, .up));
    try testing.expect(ctx.wantsPointer());

    // A drag keeps the pointer even once it has left the widget, because releasing there
    // must not be delivered to the game as a click on the world.
    _ = step(&ctx, id, box, .at(over_it, .pressed));
    _ = step(&ctx, id, box, .at(off_it, .held));
    try testing.expect(ctx.wantsPointer());
}

test "focus alone does not take the keyboard; consuming typing does" {
    // The distinction `samples/room` exists to prove. A press focuses whatever it lands on,
    // including a slider — and a game whose movement keys died until the user clicked the
    // world again would be a game the overlay broke.
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("slider");

    try testing.expect(!ctx.wantsKeyboard());

    _ = step(&ctx, id, box, .at(over_it, .up));
    _ = step(&ctx, id, box, .at(over_it, .pressed));
    try testing.expect(ctx.isFocused(id));
    try testing.expect(ctx.wantsKeyboard() == false);

    // What a text field does inside its own call, while it has focus.
    ctx.begin(.at(over_it, .held), screen);
    _ = ctx.interact(id, box);
    ctx.blockKeyboard();
    ctx.end();
    try testing.expect(ctx.wantsKeyboard());

    // And it lasts exactly one frame: a field that is no longer described — the panel
    // holding it was closed — consumes nothing, whatever `focus` still says.
    ctx.begin(.at(over_it, .held), screen);
    ctx.end();
    try testing.expect(!ctx.wantsKeyboard());
    try testing.expect(ctx.isFocused(id));
}

test "a release the UI never saw does not strand an active widget" {
    // The window loses focus mid-drag and the release goes somewhere else. The next frame
    // that reports a release — anywhere — ends it.
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("ok");

    _ = step(&ctx, id, box, .at(over_it, .up));
    _ = step(&ctx, id, box, .at(over_it, .pressed));
    try testing.expect(ctx.isActive(id));

    // Frames where the widget is not described at all.
    ctx.begin(.at(off_it, .held), screen);
    ctx.end();
    ctx.begin(.at(off_it, .released), screen);
    ctx.end();

    try testing.expect(!ctx.isActive(id));
    try testing.expect(ctx.active.isNone());
}

test "a widget with no id does nothing at all" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const result = step(&ctx, .none, box, .at(over_it, .pressed));
    try testing.expect(!result.pressed);
    try testing.expect(!result.duplicate);
    try testing.expect(ctx.hot.isNone());
}

test "a widget described with nothing open lands in the viewport" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();

    ctx.begin(.at(off_it, .up), screen);
    // No panel, no row: the outermost region is the viewport, so this is a full-width row
    // at the top of the screen. There is deliberately no way to have no region at all.
    try testing.expectEqual(Rect.init(0, 0, 800, 20), ctx.take(.init(0, 20)));
    ctx.end();
}

test "regions nest, unwind, and survive being closed too often" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();

    ctx.begin(.at(off_it, .up), screen);
    try ctx.beginRegion(.init(10, 10, 100, 100), .horizontal, 0, ctx.childId("inner"));
    try testing.expectEqual(@as(u32, 1), ctx.regions.depth());
    try testing.expectEqual(Rect.init(10, 10, 20, 100), ctx.take(.init(20, 20)));

    try testing.expect(ctx.endRegion());
    // One too many: reported, and the viewport region is still there to place widgets in.
    try testing.expect(!ctx.endRegion());
    try testing.expectEqual(Rect.init(0, 0, 800, 20), ctx.take(.init(0, 20)));
    ctx.end();
}

test "ids are seeded by the region they are asked for in" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();

    ctx.begin(.at(off_it, .up), screen);
    const outer = ctx.childId("save");

    try ctx.beginRegion(screen, .vertical, 0, Id.root.child("panel_a"));
    const in_a = ctx.childId("save");
    _ = ctx.endRegion();

    try ctx.beginRegion(screen, .vertical, 0, Id.root.child("panel_b"));
    const in_b = ctx.childId("save");
    _ = ctx.endRegion();
    ctx.end();

    // The same call in two panels names two widgets, which is what makes a panel reusable.
    try testing.expect(in_a != in_b);
    try testing.expect(in_a != outer);
    // And an empty seed inherits rather than resetting to the root.
    ctx.begin(.at(off_it, .up), screen);
    try ctx.beginRegion(screen, .vertical, 0, Id.root.child("panel_a"));
    try ctx.beginRegion(screen, .vertical, 0, .none);
    try testing.expectEqual(in_a, ctx.childId("save"));
    _ = ctx.endRegion();
    _ = ctx.endRegion();
    ctx.end();
}

test "capture is answered from this frame's rectangles, not last frame's" {
    // `ui.md` §11: capture must be right "on the frame it matters and not one frame late".
    // `hot` is resolved in `end`, which runs before a caller asks, so the very first frame
    // the pointer is over a control the game is already told to keep off it — even though
    // the control itself will not accept a press until the frame after.
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("ok");

    _ = step(&ctx, id, box, .at(off_it, .up));
    try testing.expect(!ctx.wantsPointer());

    _ = step(&ctx, id, box, .at(over_it, .up));
    try testing.expect(ctx.wantsPointer());
}

test "clipping is a draw concern and leaves layout alone" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();

    ctx.begin(.at(off_it, .up), screen);
    try ctx.pushClip(.init(0, 0, 10, 10));
    // The clip does not shrink the region: the row is still the viewport's full width.
    try testing.expectEqual(Rect.init(0, 0, 800, 20), ctx.take(.init(0, 20)));
    try ctx.popClip();
    ctx.end();

    try testing.expectEqual(@as(u32, 0), ctx.list.clipDepth());
}

/// The motion ids a widget's own id is salted with, one per value it moves.
const motion_hot = "\x00motion.hot";
const motion_active = "\x00motion.active";
const motion_appear = "\x00motion.appear";

/// `a` toward `b` by `t`, and exactly `a` at 0 and `b` at 1.
fn mix(a: style_mod.Color, b: style_mod.Color, t: f32) style_mod.Color {
    if (t <= 0) return a;
    if (t >= 1) return b;
    return .{
        .r = a.r + (b.r - a.r) * t,
        .g = a.g + (b.g - a.g) * t,
        .b = a.b + (b.b - a.b) * t,
        .a = a.a + (b.a - a.a) * t,
    };
}

fn centre(r: Rect) Vec2 {
    return .init(r.x + r.w / 2, r.y + r.h / 2);
}
