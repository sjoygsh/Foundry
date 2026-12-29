//! The belfry's controls: which context is enabled, a tick's `Intent` and the menus' `Nav` read from
//! actions, what a binding is called on screen, which device the player last used, the pad's rumble,
//! and the Controls screen's own state.
//!
//! Nothing here reads a key by name. Every press comes from an action the belfry's content declares
//! (`content/input.fdt`), so a mod or a player's rebinding changes it with no code.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const input = @import("input");
const platform = @import("platform");
const ui = @import("ui");
const Intent = @import("intent.zig").Intent;
const text_mod = @import("text.zig");
const Text = text_mod.Text;

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Vec2 = core.math.Vec2;
const log = core.log.scoped(.belfry);
pub const Labels = app.InputSources.Labels;

pub const ids = struct {
    pub const move = ContentId.fromString("belfry:action.play.move");
    pub const look = ContentId.fromString("belfry:action.play.look");
    pub const look_stick = ContentId.fromString("belfry:action.play.look_stick");
    pub const run = ContentId.fromString("belfry:action.play.run");
    pub const jump = ContentId.fromString("belfry:action.play.jump");
    pub const use = ContentId.fromString("belfry:action.play.use");
    pub const drop = ContentId.fromString("belfry:action.play.drop");
    pub const pause = ContentId.fromString("belfry:action.play.pause");
    pub const menu_up = ContentId.fromString("belfry:action.menu.up");
    pub const menu_down = ContentId.fromString("belfry:action.menu.down");
    pub const menu_left = ContentId.fromString("belfry:action.menu.left");
    pub const menu_right = ContentId.fromString("belfry:action.menu.right");
    pub const menu_accept = ContentId.fromString("belfry:action.menu.accept");
    pub const menu_back = ContentId.fromString("belfry:action.menu.back");
    pub const panels = ContentId.fromString("belfry:action.panels");
    pub const play_context = ContentId.fromString("belfry:context.play");
    pub const menu_context = ContentId.fromString("belfry:context.menu");
};

/// The play context in play, the menus' otherwise. Answers whether it changed, which is when
/// `Guard.arm` runs. A mod that holds `input_contexts` switches its own beside these.
pub fn syncContexts(actions: *input.Actions, playing: bool) bool {
    const want = if (playing) ids.play_context else ids.menu_context;
    const drop = if (playing) ids.menu_context else ids.play_context;
    if (actions.isEnabled(want) and !actions.isEnabled(drop)) return false;
    actions.disable(drop);
    actions.enable(want) catch |err| {
        // Mods' contexts filled the list. The next frame asks again.
        log.warn("the controls' context could not be enabled ({t})", .{err});
        return false;
    };
    return true;
}

/// How far a look turns the view, and the pad's answer to being caught: `belfry:controls.main`.
pub const Feel = struct {
    mouse_radians: f32 = 0,
    stick_yaw: f32 = 0,
    stick_pitch: f32 = 0,
    rumble: Rumble = .{},

    pub const record_id = "belfry:controls.main";

    /// A record that is missing or wrong is refused with a line, and nothing turns the view.
    pub fn read(store: *const data.Store) Feel {
        return tryRead(store) orelse {
            log.warn("'{s}' is missing or refused; looking does nothing", .{record_id});
            return .{};
        };
    }

    fn tryRead(store: *const data.Store) ?Feel {
        const record = store.lookup(ContentId.fromString(record_id)) orelse return null;
        if (!record.schema.id.eql(data.SchemaId.fromStringUnchecked("belfry:controls"))) return null;
        const f = record.fields;
        const out: Feel = .{
            .mouse_radians = float(f, "mouse_radians") orelse return null,
            .stick_yaw = float(f, "stick_yaw") orelse return null,
            .stick_pitch = float(f, "stick_pitch") orelse return null,
            .rumble = .{
                .low = float(f, "caught_rumble_low") orelse return null,
                .high = float(f, "caught_rumble_high") orelse return null,
                .ms = @intCast(@min(int(f, "caught_rumble_ms") orelse return null, platform.gamepad.max_rumble_ms)),
            },
        };
        const turning = [_]struct { f32, f32 }{ .{ out.mouse_radians, 0.1 }, .{ out.stick_yaw, 30 }, .{ out.stick_pitch, 30 } };
        for (turning) |t| if (!(t[0] >= 0 and t[0] <= t[1])) return null;
        if (!platform.gamepad.rumbleValid(out.rumble.low, out.rumble.high, out.rumble.ms)) return null;
        return out;
    }
};

/// How a person's look is read: the content's feel, the player's options, and whether the pointer
/// is captured.
pub const Look = struct {
    feel: Feel,
    sensitivity: f32 = 1,
    invert: bool = false,
    /// An uncaptured pointer's motion is a cursor's, not a look.
    captured: bool = true,
};

/// The seconds in a tick, by which a held stick turns the view.
pub const tick_seconds: f32 = 1.0 / 60.0;

/// One tick's intent from that tick's actions (`Step.actions`): presses and mouse motion arrive at
/// the first tick after they happened, levels at every tick.
///
/// **A look is radians to add to the keeper's:** turning right is a negative yaw, since a yaw is
/// about +Y, and looking up a positive pitch.
pub fn intentOf(frame: *const input.Frame, look: Look) Intent {
    const stick = frame.state(ids.look_stick).value;
    const motion = if (look.captured) frame.state(ids.look).value else Vec2.zero;
    const mouse = look.feel.mouse_radians * look.sensitivity;
    const turned = look.sensitivity * tick_seconds;
    // Mouse motion is +y down the screen, and the stick's +y is up.
    const up = -motion.y * mouse + stick.y * look.feel.stick_pitch * turned;
    return .{
        .move = frame.state(ids.move).value,
        .look_yaw = -(motion.x * mouse + stick.x * look.feel.stick_yaw * turned),
        .look_pitch = if (look.invert) -up else up,
        .run = frame.state(ids.run).held,
        .jump = frame.state(ids.jump).pressed,
        .use = frame.state(ids.use).pressed,
        .drop = frame.state(ids.drop).pressed,
    };
}

/// The button actions whose press a context change could fake.
const guarded = [_]ContentId{
    ids.jump,      ids.use,        ids.drop,        ids.menu_up,   ids.menu_down,
    ids.menu_left, ids.menu_right, ids.menu_accept, ids.menu_back,
};
/// How many of them, from the first, a tick reads. A frame reads the rest.
const ticked = 3;

/// **A button held across a change of context is not pressed by it.** An action in no enabled
/// context reads as rest, so one enabled while its key is still down reads as pressed: the pad's
/// south button that chose New game would jump. `arm` notes which of those actions' sources are
/// down when the context changes, and each stays silent until it is let go.
pub const Guard = struct {
    armed: [guarded.len]bool = @splat(false),
    /// No tick has read the actions since `arm`. A frame may run none, and the tick after it still finds the
    /// false press, even with the button let go by then: so a tick's action is freed only once one has.
    unread: bool = false,
    /// Let go before that tick.
    let_go: [ticked]bool = @splat(false),

    pub fn arm(self: *Guard, map: *const input.Map, snapshot: *const platform.InputSnapshot) void {
        for (guarded, &self.armed) |id, *armed| {
            const action = map.action(id) orelse {
                armed.* = false;
                continue;
            };
            armed.* = for (action.bindings()) |b| {
                if (sourceHeld(snapshot, b)) break true;
            } else false;
        }
        self.unread = true;
        self.let_go = @splat(false);
    }

    /// Once a frame, from the frame's actions: a guarded action that is no longer held is free.
    pub fn update(self: *Guard, frame: *const input.Frame) void {
        for (guarded, &self.armed, 0..) |id, *armed, i| {
            if (!armed.* or frame.state(id).held) continue;
            if (self.unread and i < ticked) self.let_go[i] = true else armed.* = false;
        }
    }

    pub fn pressed(self: *const Guard, frame: *const input.Frame, id: ContentId) bool {
        for (guarded, self.armed) |g, armed| if (g.eql(id) and armed) return false;
        return frame.state(id).pressed;
    }

    /// The tick's intent, with a held-over press taken out.
    pub fn apply(self: *Guard, frame: *const input.Frame, intent: *Intent) void {
        intent.jump = intent.jump and self.pressed(frame, ids.jump);
        intent.use = intent.use and self.pressed(frame, ids.use);
        intent.drop = intent.drop and self.pressed(frame, ids.drop);
        self.unread = false;
        for (&self.let_go, self.armed[0..ticked]) |*gone, *armed| {
            if (gone.*) armed.* = false;
            gone.* = false;
        }
    }
};

/// Whether a binding's source is down in `s`: a button held, or a pad axis past its threshold.
fn sourceHeld(s: *const platform.InputSnapshot, b: input.Binding) bool {
    return switch (b.source) {
        .key => |k| s.isHeld(k),
        .mouse_button => |m| s.mouse.isHeld(m),
        .pad_button => |p| for (s.gamepads) |pad| {
            if (pad.connected and pad.isHeld(p)) break true;
        } else false,
        .pad_axis => |a| for (s.gamepads) |pad| {
            if (pad.connected and pad.axis(a) * std.math.sign(b.scale) >= b.threshold) break true;
        } else false,
        .pad_stick, .mouse_motion, .mouse_wheel, .wheel => false,
    };
}

/// The kernel's intents from the menus' actions, with a press the context change faked held back.
/// Whether the actions hear no keyboard: a script plays, or somebody types in a mod's text field. Escape is let
/// through to them, or a player who was typing could not pause.
pub fn keyboardTaken(by_script: bool, typing: bool, in: *const platform.InputSnapshot) bool {
    return by_script or (typing and !in.isHeld(.escape));
}

/// Pause is `back` too, in play and in a menu.
///
/// `editing` is `Context.wantsKeyboard()` as of the last frame. While a name is typed, a key that
/// types or erases is the field's, whatever menu action it is bound to: Backspace is Back in a menu,
/// and here it erases.
pub fn menuNav(frame: *const input.Frame, snapshot: *const platform.InputSnapshot, guard: *const Guard, editing: bool, typed: bool) ui.Nav {
    if (editing and (typed or snapshot.wasPressed(.backspace))) return .{};
    var nav = app.uiNav(frame, snapshot, .{});
    nav.up = guard.pressed(frame, ids.menu_up);
    nav.down = guard.pressed(frame, ids.menu_down);
    nav.left = guard.pressed(frame, ids.menu_left);
    nav.right = guard.pressed(frame, ids.menu_right);
    nav.accept = guard.pressed(frame, ids.menu_accept);
    nav.back = guard.pressed(frame, ids.menu_back) or frame.state(ids.pause).pressed;
    return nav;
}

/// Which half of a binding list a source belongs to: the Controls screen's two columns.
pub const Column = app.rebinding.Device;

/// The pad the player touched last, or the keyboard and mouse: what a prompt names.
pub const LastDevice = struct {
    pad: ?u8 = null,

    pub fn note(self: *LastDevice, s: *const platform.InputSnapshot) void {
        if (s.keys_pressed.count() != 0 or s.mouse.buttons_pressed.count() != 0 or
            (s.mouse.captured and (s.mouse.motion.x != 0 or s.mouse.motion.y != 0))) self.pad = null;
        for (s.gamepads, 0..) |pad, slot| {
            if (!pad.connected) continue;
            var moved = pad.buttons_pressed.count() != 0;
            for (pad.axes) |v| moved = moved or @abs(v) >= 0.5;
            if (moved) self.pad = @intCast(slot);
        }
        if (self.pad) |slot| if (!s.gamepads[slot].connected) {
            self.pad = null;
        };
    }

    pub fn column(self: LastDevice) Column {
        return if (self.pad == null) .keyboard else .pad;
    }

    /// The pad itself, for what it prints on its buttons.
    pub fn state(self: LastDevice, s: *const platform.InputSnapshot) ?platform.GamepadState {
        return if (self.pad) |slot| s.gamepads[slot] else null;
    }
};

/// What one source is called: a key by the keyboard's layout, a face button by what `pad` prints on
/// it, anything else by `belfry:strings`, and its own name as the last resort.
pub fn sourceLabel(t: Text, source: input.Source, labels: ?Labels, pad: ?platform.GamepadState) Allocator.Error![]const u8 {
    switch (source) {
        .key => |k| {
            var buf: [platform.key.label_capacity]u8 = undefined;
            const shown = if (labels) |l| l.label(l.ctx, k, &buf) else platform.key.boundedLabel(k.name(), &buf);
            return t.arena.dupe(u8, if (shown.len != 0) shown else k.name());
        },
        .pad_button => |b| if (pad) |p| {
            const printed = p.labelOf(b);
            if (printed != .none) if (try text_mod.faceWord(t, @tagName(printed))) |word| return word;
        },
        else => {},
    }
    var buf: [input.source.max_name]u8 = undefined;
    const name = source.name(&buf);
    return try text_mod.sourceWord(t, name) orelse t.arena.dupe(u8, name);
}

/// Every binding of `action` on `column`, each labelled, separated by spaces, or empty.
fn columnLabel(t: Text, action: *const input.Action, column: Column, labels: ?Labels, pad: ?platform.GamepadState) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (action.bindings()) |b| {
        if (Column.of(b.source) != column) continue;
        if (out.items.len != 0) try out.appendSlice(t.arena, "  ");
        try out.appendSlice(t.arena, try sourceLabel(t, b.source, labels, pad));
    }
    return out.items;
}

/// A prompt's key cap: `id`'s first binding on the device the player last used, or on the other one
/// when that device has none.
pub fn actionLabel(t: Text, map: *const input.Map, id: ContentId, device: LastDevice, snapshot: *const platform.InputSnapshot, labels: ?Labels) Allocator.Error![]const u8 {
    const action = map.action(id) orelse return "";
    const first = device.column();
    for ([_]Column{ first, if (first == .pad) .keyboard else .pad }) |column| {
        for (action.bindings()) |b| {
            if (Column.of(b.source) == column) return sourceLabel(t, b.source, labels, device.state(snapshot));
        }
    }
    return "";
}

// -- the Controls screen ---------------------------------------------------------------

/// Every rebindable action, in the order the screen lists them, and the key that names it. Look and
/// Pause are not rebindable and not listed.
pub const rows = [_]struct { id: ContentId, name: []const u8 }{
    .{ .id = ids.move, .name = "action.move" },
    .{ .id = ids.look_stick, .name = "action.look_stick" },
    .{ .id = ids.run, .name = "action.run" },
    .{ .id = ids.jump, .name = "action.jump" },
    .{ .id = ids.use, .name = "action.use" },
    .{ .id = ids.drop, .name = "action.drop" },
    .{ .id = ids.menu_up, .name = "action.menu_up" },
    .{ .id = ids.menu_down, .name = "action.menu_down" },
    .{ .id = ids.menu_left, .name = "action.menu_left" },
    .{ .id = ids.menu_right, .name = "action.menu_right" },
    .{ .id = ids.menu_accept, .name = "action.menu_accept" },
    .{ .id = ids.menu_back, .name = "action.menu_back" },
    .{ .id = ids.panels, .name = "action.panels" },
};

/// What cancels a capture and so never becomes a binding: Pause's and Back's sources.
const cancels = [_]ContentId{ ids.pause, ids.menu_back };

pub const Rebinder = struct {
    /// The capture and its question: idle while the player browses.
    hearing: app.Rebinding = .{},
    column: Column = .keyboard,

    /// While it listens, every press is the capture's, and the kernel is given none.
    pub fn busy(self: *const Rebinder) bool {
        return self.hearing.state != .idle;
    }

    pub fn begin(self: *Rebinder, map: *const input.Map, row: usize, column: Column) void {
        if (row >= rows.len) return;
        self.column = column;
        _ = self.hearing.begin(map, rows[row].id, column, &cancels);
    }

    /// One frame of a capture: the press heard, the swap accepted, or Back leaving it.
    pub fn update(self: *Rebinder, nav: ui.Nav, snapshot: *const platform.InputSnapshot, map: *const input.Map) ?app.rebinding.Change {
        if (nav.back) {
            self.hearing.cancel();
            return null;
        }
        switch (self.hearing.state) {
            .idle => {},
            .listening => switch (self.hearing.feed(snapshot, map)) {
                .change => |change| return change,
                .nothing, .another, .clash, .gone => {},
            },
            .clash => if (nav.accept) return self.hearing.swap(map),
        }
        return null;
    }
};

/// What the Controls screen shows this frame, in the frame's arena.
pub const Table = struct {
    names: [rows.len][]const u8,
    cells: [rows.len][2][]const u8,
    line: []const u8 = "",
    detail: []const u8 = "",

    pub fn of(t: Text, state: *const Rebinder, map: *const input.Map, labels: ?Labels, pad: ?platform.GamepadState) Allocator.Error!Table {
        var self: Table = .{ .names = undefined, .cells = undefined };
        for (rows, 0..) |r, i| {
            self.names[i] = try t.word(r.name);
            const action = map.action(r.id);
            for ([_]Column{ .keyboard, .pad }, 0..) |c, n| {
                const shown = if (action) |a| try columnLabel(t, a, c, labels, pad) else "";
                self.cells[i][n] = if (shown.len == 0) try t.word("controls.unbound") else shown;
            }
        }
        switch (state.hearing.state) {
            .idle => {},
            .listening => {
                self.line = try t.word(if (state.column == .pad) "controls.press_pad" else "controls.press_key");
                if (state.hearing.asking()) |n| self.line = try t.with("controls.asking", &.{
                    .string("prompt", self.line),
                    .string("direction", try t.of("controls.sequence_", @tagName(n))),
                });
                self.detail = try t.word("controls.press_cancel");
            },
            .clash => {
                const source = if (state.hearing.heardSource()) |s| try sourceLabel(t, s, labels, pad) else "";
                const other = state.hearing.clashing();
                const name = for (rows) |r| {
                    if (other.len != 0 and r.id.eql(other[0])) break r.name;
                } else "controls.another_action";
                self.line = try t.with("controls.conflict", &.{ .string("source", source), .string("action", try t.word(name)) });
                self.detail = try t.word("controls.conflict_hint");
            },
        }
        return self;
    }
};

/// The pad's answer to being caught. Presentation only.
pub const Rumble = struct {
    low: f32 = 0,
    high: f32 = 0,
    ms: u32 = 0,

    /// Every connected pad, since any of them may be the player's.
    pub fn play(self: Rumble, engine: *app.Engine) void {
        if (self.ms == 0) return;
        for (engine.input.gamepads) |pad| {
            if (!pad.connected) continue;
            engine.platform.setGamepadRumble(pad.handle, self.low, self.high, self.ms) catch |err| {
                log.info("rumble unavailable ({t})", .{err});
            };
        }
    }
};

fn float(f: data.fpk.Fields, name: []const u8) ?f32 {
    for (f.fields, 0..) |field, i| if (std.mem.eql(u8, field.name, name)) {
        const v: f32 = @floatCast((f.floatAt(@intCast(i)) catch return null) orelse return null);
        return if (std.math.isFinite(v)) v else null;
    };
    return null;
}

fn int(f: data.fpk.Fields, name: []const u8) ?u64 {
    for (f.fields, 0..) |field, i| if (std.mem.eql(u8, field.name, name)) {
        const v = (f.intAt(@intCast(i)) catch return null) orelse return null;
        return std.math.cast(u64, v);
    };
    return null;
}
