//! Transitions (`game-ui.md` §6, ADR-0097), with no device: frames described with a `dt` the
//! test chooses, and the draw list read back. Durations and steps are powers of two, so a value
//! lands on its target exactly when the arithmetic says it should.

const std = @import("std");
const core = @import("core");

const testing = std.testing;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const Input = @import("input.zig").Input;
const Command = @import("draw.zig").Command;
const style_mod = @import("style.zig");
const Style = style_mod.Style;
const Color = style_mod.Color;
const widget = @import("widget.zig");
const game = @import("game.zig");
const popup = @import("popup.zig");

const control: Color = .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 };
const control_hot: Color = .{ .r = 0.6, .g = 0.6, .b = 0.6, .a = 1 };
const control_active: Color = .{ .r = 1, .g = 0.5, .b = 0, .a = 1 };

fn testStyle() Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 20,
        .padding = .init(4, 4),
        .spacing = 2,
        .text = .white,
        .text_dim = .white,
        .surface = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
        .control = control,
        .control_hot = control_hot,
        .control_active = control_active,
        .accent = .white,
        .tooltip_delay = 0,
        .transitions = .{ .hover = 0.125, .press = 0.0625, .popup = 0.125, .screen = 0.25 },
    };
}

const screen: Rect = .init(0, 0, 800, 600);
const button: Rect = .init(10, 10, 100, 20);
const over: Vec2 = .init(50, 20);
const away: Vec2 = .init(790, 590);
const step: f32 = 0.03125;

fn id(name: []const u8) Id {
    return Id.root.child(name);
}

/// One frame of everything that moves: a button, a checkbox, tabs and a row; a popup, a modal
/// and a tooltip; a screen that enters by sliding up.
fn scene(ctx: *Context, in: Input) !void {
    return sceneEntering(ctx, in, .none);
}

fn sceneEntering(ctx: *Context, in: Input, enter: popup.Enter) !void {
    ctx.begin(in, screen);
    const entering = popup.beginEnter(ctx, id("screen"), enter, screen);
    // Laid out in the bounds the screen enters in, as a screen runner lays out its root.
    const top = entering.bounds.y;
    _ = try widget.buttonIn(ctx, id("button"), "go", .init(button.x, top + button.y, button.w, button.h));
    try popup.tooltip(ctx, "a tip");
    try ctx.beginRegion(.init(0, top + 40, 400, 200), .vertical, 2, id("panel"));
    var on = true;
    _ = try widget.checkbox(ctx, id("check"), "on", &on);
    _ = try game.tabs(ctx, id("tabs"), &.{ "a", "b" }, 0);
    _ = try game.selectable(ctx, id("row"), "row", true);
    _ = ctx.endRegion();
    if (try popup.beginPopup(ctx, id("menu"), .init(400, 10, 100, 20), .init(100, 60), .below)) {
        _ = try widget.button(ctx, id("item"), "item");
        try popup.endPopup(ctx);
    }
    if (try popup.beginModal(ctx, id("ask"), .init(200, 100))) try popup.endModal(ctx);
    popup.endEnter(ctx, entering);
    ctx.end();
}

fn frame(pointer: Vec2, dt: f32) Input {
    var i = Input.at(pointer, .up);
    i.dt = dt;
    return i;
}

fn open(ctx: *Context) void {
    ctx.openPopup(id("menu"));
    ctx.openPopup(id("ask"));
}

test "with a dt of zero every frame is the frame without transitions, command for command" {
    var moving: Context = .init(testing.allocator, testStyle());
    defer moving.deinit();
    var still_style = testStyle();
    still_style.transitions = .{ .hover = 0, .press = 0, .popup = 0, .screen = 0 };
    var still: Context = .init(testing.allocator, still_style);
    defer still.deinit();
    moving.openPopup(id("menu"));
    still.openPopup(id("menu"));

    // The pointer walks on, off, on and presses: every state change jumps.
    const pointers = [_]Vec2{ away, over, away, over, over };
    for (pointers, 0..) |p, k| {
        var in = frame(p, 0);
        if (k == 4) in = Input.at(p, .pressed);
        try sceneEntering(&moving, in, .slide_up);
        try sceneEntering(&still, in, .slide_up);
        try testing.expectEqualSlices(Command, still.list.items(), moving.list.items());
    }
    // And that frame is the one the states name: the button pressed is exactly its colour.
    try testing.expectEqual(control_active, moving.list.items()[0].rect.color);

    // A modal and its scrim too.
    open(&moving);
    open(&still);
    try sceneEntering(&moving, frame(over, 0), .fade);
    try sceneEntering(&still, frame(over, 0), .fade);
    try testing.expectEqualSlices(Command, still.list.items(), moving.list.items());
}

test "a control's colour reaches hot in its hover time and pressed in its press time" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    try scene(&ctx, frame(away, step));
    try testing.expectEqual(control, ctx.list.items()[0].rect.color);

    // Hot is decided at the end of a frame, so the blend begins on the frame after.
    try scene(&ctx, frame(over, step));
    var last = control.r;
    for (0..3) |_| {
        try scene(&ctx, frame(over, step));
        const c = ctx.list.items()[0].rect.color;
        try testing.expect(c.r > last and c.r < control_hot.r);
        last = c.r;
    }
    try scene(&ctx, frame(over, step));
    try testing.expectEqual(control_hot, ctx.list.items()[0].rect.color);

    // Pressed: two steps of a 0.0625 press.
    var down = Input.at(over, .pressed);
    down.dt = step;
    try scene(&ctx, down);
    const halfway = ctx.list.items()[0].rect.color;
    try testing.expect(halfway.g < control_hot.g and halfway.g > control_active.g);
    var held = Input.at(over, .held);
    held.dt = step;
    try scene(&ctx, held);
    try testing.expectEqual(control_active, ctx.list.items()[0].rect.color);
}

/// The first popup panel's command: the rectangle of the surface colour inside the popup
/// layer, at the menu's column.
fn menuPanel(ctx: *const Context) ?Command {
    for (ctx.list.items()) |c| switch (c) {
        .rect => |r| if (r.bounds.x == 400 and r.bounds.w == 100) return c,
        else => {},
    };
    return null;
}

test "a popup fades and rises in over its time, closes at once and fades in again" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.openPopup(id("menu"));
    const at: Rect = .init(400, 30, 100, 60);

    try scene(&ctx, frame(away, step));
    const first = menuPanel(&ctx).?.rect;
    try testing.expect(first.color.a > 0 and first.color.a < 1);
    try testing.expect(first.bounds.y > at.y);
    for (0..2) |_| try scene(&ctx, frame(away, step));
    try scene(&ctx, frame(away, step));
    const settled = menuPanel(&ctx).?.rect;
    try testing.expectEqual(@as(f32, 1), settled.color.a);
    try testing.expectEqual(at, settled.bounds);

    // Closed, it is gone on the next frame, with nothing fading out to take a click.
    ctx.closePopup(id("menu"));
    try scene(&ctx, frame(away, step));
    try testing.expectEqual(@as(?Command, null), menuPanel(&ctx));

    // Opened again, it comes in again.
    ctx.openPopup(id("menu"));
    try scene(&ctx, frame(away, step));
    try testing.expect(menuPanel(&ctx).?.rect.color.a < 1);
}

test "a modal's scrim fades in with it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.openPopup(id("ask"));
    try scene(&ctx, frame(away, step));
    const scrim = ctx.style.scrim;
    var found = false;
    for (ctx.list.items()) |c| switch (c) {
        .rect => |r| if (std.meta.eql(r.bounds, screen)) {
            try testing.expect(r.color.a < scrim.a and r.color.a > 0);
            found = true;
        },
        else => {},
    };
    try testing.expect(found);
}

test "a tooltip fades in each time it shows" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const Tip = struct {
        fn alpha(c: *const Context) ?f32 {
            for (c.list.items()) |cmd| switch (cmd) {
                .text => |t| if (std.mem.eql(u8, c.list.textOf(t.text), "a tip")) return t.color.a,
                else => {},
            };
            return null;
        }
    };
    try scene(&ctx, frame(over, step));
    for (0..4) |_| try scene(&ctx, frame(over, step));
    // Hovered on the second frame, shown from the third, settled four steps later.
    try testing.expectEqual(@as(?f32, 1), Tip.alpha(&ctx));
    // Left: hot is decided at the end of a frame, so it is gone on the second frame away.
    try scene(&ctx, frame(away, step));
    try scene(&ctx, frame(away, step));
    try testing.expectEqual(@as(?f32, null), Tip.alpha(&ctx));
    try scene(&ctx, frame(over, step));
    try scene(&ctx, frame(over, step));
    try testing.expect(Tip.alpha(&ctx).? < 1);
}

test "a screen enters by sliding up over its time, once" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    try sceneEntering(&ctx, frame(away, step), .slide_up);
    const first = ctx.list.items()[0].rect;
    try testing.expect(first.color.a < 1);
    try testing.expect(first.bounds.y > button.y);
    for (0..6) |_| try sceneEntering(&ctx, frame(away, step), .slide_up);
    try testing.expect(ctx.list.items()[0].rect.color.a < 1);
    try sceneEntering(&ctx, frame(away, step), .slide_up);
    try testing.expectEqual(button, ctx.list.items()[0].rect.bounds);
    try testing.expectEqual(control, ctx.list.items()[0].rect.color);

    // In place, its contents are where it laid them out; it does not enter again.
    const entering = popup.beginEnter(&ctx, id("screen"), .slide_up, screen);
    try testing.expectEqual(screen, entering.bounds);
    try testing.expectEqual(@as(f32, 1), entering.progress);
    popup.endEnter(&ctx, entering);

    // Forgotten, it enters again, lower and faded.
    ctx.disappear(id("screen"));
    ctx.begin(frame(away, step), screen);
    const again = popup.beginEnter(&ctx, id("screen"), .slide_up, screen);
    try testing.expect(again.bounds.y > 0 and again.progress < 1);
    try testing.expect(ctx.list.fade < 1);
    popup.endEnter(&ctx, again);
    try testing.expectEqual(@as(f32, 1), ctx.list.fade);
    ctx.end();
}

test "a fade nests inside a disabled scope and gives it back" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.begin(frame(away, 0), screen);
    const saved = ctx.pushFade(0.5);
    ctx.beginDisabled();
    try testing.expectEqual(0.5 * ctx.style.disabled_alpha, ctx.list.fade);
    ctx.endDisabled();
    try testing.expectEqual(@as(f32, 0.5), ctx.list.fade);
    ctx.popFade(saved);
    try testing.expectEqual(@as(f32, 1), ctx.list.fade);
    ctx.end();
}
