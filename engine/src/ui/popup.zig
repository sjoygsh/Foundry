//! Popups, modals and tooltips: what floats over a screen (`game-ui.md` §4, ADR-0097).
//!
//! The mechanics are the kernel's (`Context.pushPopup`, `popPopup` and the draw list's
//! layers): a popup's commands paint over everything on the screen whatever order they were
//! described in, its widgets win the pointer from the screen's, and a press outside it closes
//! it. What is here is placement and drawing: where a popup goes against what opened it, the
//! panel behind it, a modal's dimming, and a tooltip's delay and box.

const std = @import("std");
const core = @import("core");

const Allocator = std.mem.Allocator;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const SkinPart = @import("skin.zig").Part;
const Color = @import("style.zig").Color;

/// Where a popup goes against the rectangle it was opened from.
pub const Placement = enum {
    /// Under it, its left edges aligned; above it when it would leave the viewport below and
    /// fits above. A dropdown's list.
    below,
    /// To its right, its tops aligned; to its left when it would leave the viewport on the
    /// right and fits there. A submenu.
    right,
};

/// Where a popup of `size` opened from `anchor` goes in `viewport`: placed, flipped when it
/// would leave and fits on the other side, then clamped inside. Pure arithmetic.
pub fn place(anchor: Rect, size: Vec2, placement: Placement, viewport: Rect) Rect {
    const w = @max(0, size.x);
    const h = @max(0, size.y);
    var x: f32 = undefined;
    var y: f32 = undefined;
    switch (placement) {
        .below => {
            x = anchor.x;
            y = anchor.y + anchor.h;
            if (y + h > viewport.y + viewport.h and anchor.y - h >= viewport.y) y = anchor.y - h;
        },
        .right => {
            x = anchor.x + anchor.w;
            y = anchor.y;
            if (x + w > viewport.x + viewport.w and anchor.x - w >= viewport.x) x = anchor.x - w;
        },
    }
    return clampInto(.init(x, y, w, h), viewport);
}

/// `r` moved, never resized, so it lies inside `viewport` where it can; a rectangle larger
/// than the viewport keeps its top-left at the viewport's.
fn clampInto(r: Rect, viewport: Rect) Rect {
    const x = @max(viewport.x, @min(r.x, viewport.x + viewport.w - r.w));
    const y = @max(viewport.y, @min(r.y, viewport.y + viewport.h - r.h));
    return .init(@round(x), @round(y), r.w, r.h);
}

/// Begin the popup `id`, `size` big, opened from `anchor`, if it is open (`Context.openPopup`).
/// True when it is: describe its contents, which stack in a region inside its padding with ids
/// seeded by `id`, then call `endPopup`. False when closed or refused, and then there is
/// nothing to end.
pub fn beginPopup(ctx: *Context, id: Id, anchor: Rect, size: Vec2, placement: Placement) Allocator.Error!bool {
    const bounds = place(anchor, size, placement, ctx.viewport);
    if (!try ctx.pushPopup(id, bounds, anchor, false)) return false;
    const drawn = risen(ctx, id, bounds);
    try panel(ctx, drawn, .popup);
    try ctx.beginRegion(inset(drawn, ctx.style.padding), .vertical, ctx.style.spacing, id);
    return true;
}

pub fn endPopup(ctx: *Context) Allocator.Error!void {
    _ = ctx.endRegion();
    try ctx.popPopup();
}

/// Begin the modal `id`, `size` big and centred in the viewport, over a scrim, if it is open.
/// While it is, nothing under it takes the pointer, the keyboard or a press, and a press
/// outside it does not close it: only its caller does, usually from one of its buttons.
pub fn beginModal(ctx: *Context, id: Id, size: Vec2) Allocator.Error!bool {
    const vp = ctx.viewport;
    const bounds = clampInto(.init(vp.x + (vp.w - size.x) / 2, vp.y + (vp.h - size.y) / 2, @max(0, size.x), @max(0, size.y)), vp);
    if (!try ctx.pushPopup(id, bounds, .{}, true)) return false;
    try ctx.list.addRect(ctx.gpa, vp, ctx.style.scrim);
    const drawn = risen(ctx, id, bounds);
    try panel(ctx, drawn, .popup);
    try ctx.beginRegion(inset(drawn, ctx.style.padding), .vertical, ctx.style.spacing, id);
    return true;
}

pub fn endModal(ctx: *Context) Allocator.Error!void {
    return endPopup(ctx);
}

/// Attach `text` to the widget described just before: once that widget has been hot for the
/// style's `tooltip_delay` seconds of `Input.dt`, the text shows in the tooltip layer, wrapped
/// to `tooltip_width`, below and right of the pointer and kept inside the viewport. A tooltip
/// is never hot and takes no input; one shows at a time, because only one widget is hot.
pub fn tooltip(ctx: *Context, text: []const u8) Allocator.Error!void {
    const id = ctx.last_widget;
    if (id.isNone() or text.len == 0) return;
    const delay = ctx.style.tooltip_delay;
    const hovered = ctx.hover == id and ctx.hot == id and ctx.hover_time >= delay;
    // For a pad or keyboard user, the focus waiting there as long (`game-ui.md` §5).
    const focused = ctx.focus == id and ctx.focus_visible and ctx.focus_time >= delay;
    // Forgotten while hidden, so each showing fades in.
    const motion_id = id.child(tooltip_motion);
    if (!hovered and !focused) return ctx.disappear(motion_id);

    const style = ctx.style;
    const pad = style.padding;
    const wrap = @max(0, @min(style.tooltip_width, ctx.viewport.w) - pad.x * 2);
    const size = style.font.measureIn(text, style.text_scale, .{ .width = wrap });
    // Below and right of the pointer, or under the focused widget's left edge.
    const at = if (hovered)
        ctx.input.pointer.add(.init(pad.x, style.line_height))
    else
        Vec2.init(ctx.last_bounds.x, ctx.last_bounds.y + ctx.last_bounds.h + pad.y);
    const placed = clampInto(.init(at.x, at.y, size.x + pad.x * 2, size.y + pad.y * 2), ctx.viewport);

    if (!try ctx.list.beginScope(ctx.gpa, .tooltip)) return;
    const shown = ctx.appear(motion_id, style.transitions.popup);
    const saved = ctx.pushFade(shown);
    defer ctx.popFade(saved);
    const bounds = risenBy(placed, shown, style.popup_rise);
    try panel(ctx, bounds, .tooltip);
    try ctx.list.addTextIn(ctx.gpa, .init(bounds.x + pad.x, bounds.y + pad.y), text, style.text, style.text_scale, .{ .width = wrap });
    _ = try ctx.list.endScope(ctx.gpa);
}

const tooltip_motion = "\x00tooltip";

/// How a screen comes into view the first time it is described (`game-ui.md` §6, §9).
pub const Enter = enum {
    /// At once.
    none,
    /// Fading in over the style's `screen` transition.
    fade,
    /// Fading in while rising `Style.screen_rise` points into place.
    slide_up,
};

/// What `beginEnter` changed, for `endEnter` to give back.
pub const Entering = struct {
    /// Where the screen is drawn this frame: its bounds, lower while it slides up.
    bounds: Rect,
    /// How far in it is, 0 to 1.
    progress: f32,
    saved_fade: f32,
};

/// Begin describing screen `id`, laid out in `bounds`, as it enters by `enter`: everything
/// described until `endEnter` fades with it, and a screen sliding up is described in the
/// returned `bounds`. A screen enters once, the first time it is described, and again after
/// `Context.disappear(id)`; with a `dt` of zero it is in place at once.
pub fn beginEnter(ctx: *Context, id: Id, enter: Enter, bounds: Rect) Entering {
    const progress: f32 = if (enter == .none) 1 else ctx.appear(id, ctx.style.transitions.screen);
    const rise: f32 = if (enter == .slide_up) ctx.style.screen_rise else 0;
    return .{
        .bounds = risenBy(bounds, progress, rise),
        .progress = progress,
        .saved_fade = ctx.pushFade(progress),
    };
}

pub fn endEnter(ctx: *Context, entering: Entering) void {
    ctx.popFade(entering.saved_fade);
}

/// A popup's bounds as drawn while it fades in: lower by what it has still to rise.
fn risen(ctx: *Context, id: Id, bounds: Rect) Rect {
    return risenBy(bounds, ctx.appear(id, ctx.style.transitions.popup), ctx.style.popup_rise);
}

/// `r` moved down by `(1 - progress) * rise` whole points; exactly `r` once in place.
fn risenBy(r: Rect, progress: f32, rise: f32) Rect {
    if (progress >= 1 or !std.math.isFinite(rise)) return r;
    return .init(r.x, r.y + @round((1 - std.math.clamp(progress, 0, 1)) * rise), r.w, r.h);
}

/// A popup's or tooltip's panel: its skin part when the theme has one, the surface colour
/// otherwise.
fn panel(ctx: *Context, bounds: Rect, part: SkinPart) Allocator.Error!void {
    if (ctx.skin) |skin| {
        if (skin.patch(part)) |patch| {
            return ctx.list.addNineSlice(ctx.gpa, bounds, patch.source, patch.insets, skin.patch_scale, .white);
        }
    }
    try ctx.list.addRect(ctx.gpa, bounds, ctx.style.surface);
}

fn inset(r: Rect, by: Vec2) Rect {
    return .init(r.x + by.x, r.y + by.y, @max(0, r.w - by.x * 2), @max(0, r.h - by.y * 2));
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const Input = @import("input.zig").Input;
const Style = @import("style.zig").Style;
const button = @import("widget.zig").buttonIn;

fn testStyle() Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 20,
        .padding = .init(4, 4),
        .spacing = 2,
        .text = .white,
        .text_dim = .white,
        .surface = .black,
        .control = .black,
        .control_hot = .black,
        .control_active = .black,
        .accent = .white,
    };
}

const screen: Rect = .init(0, 0, 800, 600);

fn withDt(input: Input, dt: f32) Input {
    var i = input;
    i.dt = dt;
    return i;
}

test "a popup goes below its anchor, flips above at the bottom, and stays on screen" {
    const anchor: Rect = .init(100, 100, 80, 20);
    try testing.expectEqual(Rect.init(100, 120, 120, 60), place(anchor, .init(120, 60), .below, screen));
    // Near the bottom it flips above.
    const low: Rect = .init(100, 560, 80, 20);
    try testing.expectEqual(Rect.init(100, 500, 120, 60), place(low, .init(120, 60), .below, screen));
    // At the right edge it is pushed back in; to the right of an anchor at the edge, it flips
    // to the left.
    try testing.expectEqual(@as(f32, 680), place(.init(760, 100, 30, 20), .init(120, 60), .below, screen).x);
    try testing.expectEqual(@as(f32, 640), place(.init(760, 100, 30, 20), .init(120, 60), .right, screen).x);
    // Larger than the screen: its top-left at the screen's.
    try testing.expectEqual(Rect.init(0, 0, 900, 700), place(anchor, .init(900, 700), .below, screen));
}

test "an open popup's button wins the pointer from a screen button described after it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const menu = Id.root.child("menu");
    const item = Id.root.child("item");
    const behind = Id.root.child("behind");
    const anchor: Rect = .init(0, 0, 100, 20);
    ctx.openPopup(menu);

    // The popup is at 0,20 and 100x60; the screen button covers the same place and is
    // described after it, which until layers made it the one on top.
    var frame: u32 = 0;
    while (frame < 3) : (frame += 1) {
        ctx.begin(.at(.init(50, 40), if (frame == 2) .pressed else .up), screen);
        if (try beginPopup(&ctx, menu, anchor, .init(100, 60), .below)) {
            _ = try button(&ctx, item, "Item", .init(4, 24, 92, 20));
            try endPopup(&ctx);
        }
        const behind_result = ctx.interact(behind, .init(0, 20, 100, 60));
        ctx.end();
        try testing.expect(!behind_result.pressed);
        if (frame == 2) try testing.expect(ctx.isActive(item));
    }
    try testing.expect(ctx.isHot(item));
    try testing.expect(ctx.wantsPointer());

    // The popup's commands paint last, after the screen's described later.
    const items = ctx.list.items();
    try testing.expectEqual(Rect.init(0, 20, 100, 60), items[items.len - 3].rect.bounds);
}

test "the popup's empty space holds the pointer from the screen under it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const menu = Id.root.child("menu");
    const behind = Id.root.child("behind");
    ctx.openPopup(menu);
    for (0..2) |_| {
        ctx.begin(.at(.init(50, 70), .up), screen);
        if (try beginPopup(&ctx, menu, .init(0, 0, 100, 20), .init(100, 60), .below)) try endPopup(&ctx);
        _ = ctx.interact(behind, .init(0, 20, 100, 60));
        ctx.end();
    }
    try testing.expect(!ctx.isHot(behind));
    try testing.expect(ctx.wantsPointer());
}

test "a press outside a popup closes it, and one on its anchor or inside does not" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const menu = Id.root.child("menu");
    const anchor: Rect = .init(0, 0, 100, 20);
    ctx.openPopup(menu);

    const Frame = struct {
        fn run(c: *Context, id: Id, a: Rect, input: Input) !bool {
            c.begin(input, screen);
            const open = try beginPopup(c, id, a, .init(100, 60), .below);
            if (open) try endPopup(c);
            c.end();
            return open;
        }
    };
    try testing.expect(try Frame.run(&ctx, menu, anchor, .at(.init(50, 40), .pressed)));
    try testing.expect(try Frame.run(&ctx, menu, anchor, .at(.init(50, 10), .pressed)));
    try testing.expect(try Frame.run(&ctx, menu, anchor, .at(.init(500, 500), .pressed)));
    // Closed from the frame after the press.
    try testing.expect(!try Frame.run(&ctx, menu, anchor, .at(.init(500, 500), .up)));
    try testing.expect(!ctx.isPopupOpen(menu));
}

test "a press inside a nested popup keeps its parent open" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const outer = Id.root.child("outer");
    const inner = Id.root.child("inner");
    ctx.openPopup(outer);
    ctx.openPopup(inner);
    for (0..2) |_| {
        // The inner popup is to the right of the outer one: a press in it is outside the outer.
        ctx.begin(.at(.init(150, 50), .pressed), screen);
        if (try beginPopup(&ctx, outer, .init(0, 0, 100, 20), .init(100, 100), .below)) {
            if (try beginPopup(&ctx, inner, .init(0, 30, 100, 20), .init(100, 60), .right)) try endPopup(&ctx);
            try endPopup(&ctx);
        }
        ctx.end();
    }
    try testing.expect(ctx.isPopupOpen(outer));
    try testing.expect(ctx.isPopupOpen(inner));
}

test "a modal holds everything below it, and a press outside it does not close it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const ask = Id.root.child("ask");
    const behind = Id.root.child("behind");
    ctx.openPopup(ask);
    for (0..3) |_| {
        // The pointer is on a screen button well outside the modal.
        ctx.begin(.at(.init(10, 10), .pressed), screen);
        const result = ctx.interact(behind, .init(0, 0, 100, 20));
        if (try beginModal(&ctx, ask, .init(200, 100))) try endModal(&ctx);
        ctx.end();
        try testing.expect(!result.pressed);
    }
    try testing.expect(!ctx.isHot(behind));
    try testing.expect(ctx.isPopupOpen(ask));
    try testing.expect(ctx.wantsPointer());
    try testing.expect(ctx.wantsKeyboard());
    // Centred, over a scrim the size of the screen.
    var scrim = false;
    var centred = false;
    for (ctx.list.items()) |c| if (c == .rect) {
        if (std.meta.eql(c.rect.bounds, screen) and c.rect.color.a == ctx.style.scrim.a) scrim = true;
        if (std.meta.eql(c.rect.bounds, Rect.init(300, 250, 200, 100))) centred = true;
    };
    try testing.expect(scrim and centred);

    // Closed by its caller, the screen is the screen's again.
    ctx.closePopup(ask);
    for (0..2) |_| {
        ctx.begin(.at(.init(10, 10), .up), screen);
        _ = ctx.interact(behind, .init(0, 0, 100, 20));
        if (try beginModal(&ctx, ask, .init(200, 100))) try endModal(&ctx);
        ctx.end();
    }
    try testing.expect(ctx.isHot(behind));
}

test "nesting past eight popups is refused" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.begin(.at(.zero, .up), screen);
    var opened: usize = 0;
    for (0..9) |i| {
        const id = Id.root.childIndex(i);
        ctx.openPopup(id);
        if (try beginPopup(&ctx, id, .init(0, 0, 10, 10), .init(10, 10), .below)) opened += 1;
    }
    try testing.expectEqual(@as(usize, 8), opened);
    for (0..opened) |_| try endPopup(&ctx);
    ctx.end();
}

test "a tooltip shows after its delay in the caller's seconds, and never takes input" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const id = Id.root.child("help");
    const bounds: Rect = .init(0, 0, 100, 20);

    var shown_at: ?usize = null;
    for (0..8) |frame| {
        // An eighth of a second a frame against the half-second default.
        ctx.begin(withDt(.at(.init(50, 10), .up), 0.125), screen);
        _ = ctx.interact(id, bounds);
        try tooltip(&ctx, "A long explanation that wraps");
        ctx.end();
        const has = for (ctx.list.items()) |c| {
            if (c == .text) break true;
        } else false;
        if (has and shown_at == null) shown_at = frame;
    }
    // Hot from the end of frame 0; half a second accrues over frames 1 to 4, so it shows
    // from frame 5.
    try testing.expectEqual(@as(?usize, 5), shown_at);
    try testing.expect(ctx.isHot(id));

    // With time stopped it never shows: a scripted run is exact.
    var still: Context = .init(testing.allocator, testStyle());
    defer still.deinit();
    for (0..20) |_| {
        still.begin(.at(.init(50, 10), .up), screen);
        _ = still.interact(id, bounds);
        try tooltip(&still, "never");
        still.end();
    }
    for (still.list.items()) |c| try testing.expect(c != .text);

    // Moving off resets the wait.
    ctx.begin(withDt(.at(.init(500, 500), .up), 0.1), screen);
    _ = ctx.interact(id, bounds);
    ctx.end();
    try testing.expectEqual(@as(f32, 0), ctx.hover_time);
}

test "a tooltip near the corner is kept on screen, wrapped to its width" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.style.tooltip_delay = 0;
    const id = Id.root.child("help");
    for (0..2) |_| {
        ctx.begin(.at(.init(790, 590), .up), screen);
        _ = ctx.interact(id, .init(700, 580, 100, 20));
        try tooltip(&ctx, "aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj kkkk llll mmmm nnnn oooo");
        ctx.end();
    }
    const items = ctx.list.items();
    const box = items[items.len - 2].rect.bounds;
    try testing.expect(box.x + box.w <= 800 and box.y + box.h <= 600);
    try testing.expect(box.w <= 280);
    try testing.expectEqual(@as(f32, 272), items[items.len - 1].text.wrap.width);
}

/// A press and its release at `p` with the platform's click count `clicks`, over two widgets
/// "a" (top) and "b" (below it): whether each called the press a double-click.
fn clickAt(c: *Context, p: Vec2, clicks: u8) [2]bool {
    const ids = [2]Id{ Id.root.child("a"), Id.root.child("b") };
    const boxes = [2]Rect{ .init(0, 0, 100, 20), .init(0, 40, 100, 20) };
    var input = Input.at(p, .pressed);
    input.keys.mouse.clicks = clicks;
    var out: [2]bool = undefined;
    for ([_]Input{ input, .at(p, .released), .at(p, .up) }, 0..) |frame, n| {
        c.begin(frame, screen);
        for (ids, boxes, 0..) |id, b, i| {
            const r = c.interact(id, b);
            if (n == 0) out[i] = r.double_clicked;
        }
        c.end();
    }
    return out;
}

test "a double-click is two quick presses on the same widget, by the platform's count" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // Hover first: a press lands on the widget that was hot.
    _ = clickAt(&ctx, .init(50, 10), 0);
    try testing.expect(!clickAt(&ctx, .init(50, 10), 1)[0]);
    try testing.expect(clickAt(&ctx, .init(50, 10), 2)[0]);
    // The next click on another widget is not a double-click on it, whatever the count says.
    ctx.begin(.at(.init(50, 50), .up), screen);
    _ = ctx.interact(Id.root.child("b"), .init(0, 40, 100, 20));
    ctx.end();
    try testing.expect(!clickAt(&ctx, .init(50, 50), 2)[1]);
}
