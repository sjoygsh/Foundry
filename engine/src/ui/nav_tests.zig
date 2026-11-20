//! Focus and navigation (`game-ui.md` §5, ADR-0097), with no device: a `Nav` filled by hand,
//! the widgets described as a game would, and the focus read back after `end`.

const std = @import("std");
const core = @import("core");

const testing = std.testing;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const Input = @import("input.zig").Input;
const Nav = @import("input.zig").Nav;
const Style = @import("style.zig").Style;
const widget = @import("widget.zig");
const popup = @import("popup.zig");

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
/// Far from every widget, so the pointer never moves the focus by itself.
const away: Vec2 = .init(790, 590);

fn input(nav: Nav) Input {
    var i = Input.at(away, .up);
    i.nav = nav;
    return i;
}

fn id(name: []const u8) Id {
    return Id.root.child(name);
}

/// A grid of buttons named by their index, `columns` wide, 100x20 with gaps; `skip` leaves
/// one cell empty.
fn grid(ctx: *Context, count: usize, columns: usize, skip: ?usize) !void {
    for (0..count) |i| {
        if (skip == i) continue;
        const col: f32 = @floatFromInt(i % columns);
        const row: f32 = @floatFromInt(i / columns);
        _ = try widget.buttonIn(ctx, Id.root.childIndex(i), "b", .init(col * 120, row * 40, 100, 20));
    }
}

fn gridFrame(ctx: *Context, nav: Nav, count: usize, columns: usize, skip: ?usize) !void {
    ctx.begin(input(nav), screen);
    try grid(ctx, count, columns, skip);
    ctx.end();
}

fn focusedIndex(ctx: *const Context, count: usize) ?usize {
    for (0..count) |i| if (ctx.focus == Id.root.childIndex(i)) return i;
    return null;
}

test "a column is walked by up and down, and tab order wraps" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // Nothing focused: the first press lands on the first widget.
    try gridFrame(&ctx, .{ .down = true }, 4, 1, null);
    try testing.expectEqual(@as(?usize, 0), focusedIndex(&ctx, 4));
    try gridFrame(&ctx, .{ .down = true }, 4, 1, null);
    try gridFrame(&ctx, .{ .down = true }, 4, 1, null);
    try testing.expectEqual(@as(?usize, 2), focusedIndex(&ctx, 4));
    try gridFrame(&ctx, .{ .up = true }, 4, 1, null);
    try testing.expectEqual(@as(?usize, 1), focusedIndex(&ctx, 4));
    // Nothing above the top: the focus stays.
    try gridFrame(&ctx, .{ .up = true }, 4, 1, null);
    try gridFrame(&ctx, .{ .up = true }, 4, 1, null);
    try testing.expectEqual(@as(?usize, 0), focusedIndex(&ctx, 4));
    // Tab order wraps, both ways.
    try gridFrame(&ctx, .{ .previous = true }, 4, 1, null);
    try testing.expectEqual(@as(?usize, 3), focusedIndex(&ctx, 4));
    try gridFrame(&ctx, .{ .next = true }, 4, 1, null);
    try testing.expectEqual(@as(?usize, 0), focusedIndex(&ctx, 4));
}

test "a row is walked by left and right" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    try gridFrame(&ctx, .{ .right = true }, 3, 3, null);
    try gridFrame(&ctx, .{ .right = true }, 3, 3, null);
    try testing.expectEqual(@as(?usize, 1), focusedIndex(&ctx, 3));
    try gridFrame(&ctx, .{ .left = true }, 3, 3, null);
    try testing.expectEqual(@as(?usize, 0), focusedIndex(&ctx, 3));
    try gridFrame(&ctx, .{ .down = true }, 3, 3, null);
    try testing.expectEqual(@as(?usize, 0), focusedIndex(&ctx, 3));
}

test "a grid moves straight, never diagonally, and steps over a gap" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // The centre of a 3x3 grid.
    ctx.setFocus(Id.root.childIndex(4));
    try gridFrame(&ctx, .{}, 9, 3, null);
    try gridFrame(&ctx, .{ .right = true }, 9, 3, null);
    try testing.expectEqual(@as(?usize, 5), focusedIndex(&ctx, 9));
    try gridFrame(&ctx, .{ .down = true }, 9, 3, null);
    try testing.expectEqual(@as(?usize, 8), focusedIndex(&ctx, 9));
    try gridFrame(&ctx, .{ .left = true }, 9, 3, null);
    try testing.expectEqual(@as(?usize, 7), focusedIndex(&ctx, 9));
    // With the centre empty, up from the bottom middle crosses it to the top middle.
    try gridFrame(&ctx, .{ .up = true }, 9, 3, 4);
    try testing.expectEqual(@as(?usize, 1), focusedIndex(&ctx, 9));
}

test "a focused slider takes left and right for itself, and accept clicks a button" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var value: f32 = 0.5;
    var clicked = false;
    const Frame = struct {
        fn run(c: *Context, nav: Nav, v: *f32, b: *bool) !void {
            c.begin(input(nav), screen);
            try c.beginRegion(.init(0, 0, 300, 200), .horizontal, 10, .none);
            _ = try widget.slider(c, id("volume"), "Volume", v, 0, 1);
            b.* = try widget.button(c, id("ok"), "OK");
            _ = c.endRegion();
            c.end();
        }
    };
    ctx.setFocus(id("volume"));
    try Frame.run(&ctx, .{ .right = true }, &value, &clicked);
    // Stepped by a twentieth, and the focus did not move to the button on its right.
    try testing.expectApproxEqAbs(@as(f32, 0.55), value, 1e-6);
    try testing.expect(ctx.isFocused(id("volume")));
    try Frame.run(&ctx, .{ .left = true }, &value, &clicked);
    try Frame.run(&ctx, .{ .left = true }, &value, &clicked);
    try testing.expectApproxEqAbs(@as(f32, 0.45), value, 1e-6);

    ctx.setFocus(id("ok"));
    try Frame.run(&ctx, .{ .accept = true }, &value, &clicked);
    try testing.expect(clicked);
    try Frame.run(&ctx, .{}, &value, &clicked);
    try testing.expect(!clicked);
}

test "back closes the innermost popup first, then reaches the game" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const menu = id("menu");
    ctx.openPopup(menu);
    const Frame = struct {
        fn run(c: *Context, nav: Nav, m: Id) !void {
            c.begin(input(nav), screen);
            _ = try widget.buttonIn(c, id("opener"), "Open", .init(0, 0, 100, 20));
            if (try popup.beginPopup(c, m, .init(0, 0, 100, 20), .init(100, 60), .below)) {
                _ = try widget.button(c, id("item"), "Item");
                try popup.endPopup(c);
            }
            c.end();
        }
    };
    try Frame.run(&ctx, .{ .back = true }, menu);
    try testing.expect(!ctx.isPopupOpen(menu));
    try testing.expect(!ctx.backRequested());
    try Frame.run(&ctx, .{ .back = true }, menu);
    try testing.expect(ctx.backRequested());
}

test "a popup takes the focus when it opens and gives it back when it closes" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const menu = id("menu");
    const Frame = struct {
        fn run(c: *Context, nav: Nav, m: Id) !void {
            c.begin(input(nav), screen);
            if (try widget.buttonIn(c, id("opener"), "Open", .init(0, 0, 100, 20))) c.openPopup(m);
            _ = try widget.buttonIn(c, id("other"), "Other", .init(0, 200, 100, 20));
            if (try popup.beginPopup(c, m, .init(0, 0, 100, 20), .init(100, 80), .below)) {
                _ = try widget.button(c, id("first"), "First");
                _ = try widget.button(c, id("second"), "Second");
                try popup.endPopup(c);
            }
            c.end();
        }
    };
    ctx.setFocus(id("opener"));
    try Frame.run(&ctx, .{}, menu);
    try Frame.run(&ctx, .{ .accept = true }, menu);
    // Open from the next frame; then the focus moves inside, and stays inside.
    try Frame.run(&ctx, .{}, menu);
    try testing.expect(ctx.isFocused(id("first")));
    try Frame.run(&ctx, .{ .down = true }, menu);
    try Frame.run(&ctx, .{ .down = true }, menu);
    try testing.expect(ctx.isFocused(id("second")));
    // The screen's "other" is not reachable while the popup is up.
    try Frame.run(&ctx, .{ .next = true }, menu);
    try testing.expect(ctx.isFocused(id("first")));
    try Frame.run(&ctx, .{ .back = true }, menu);
    try Frame.run(&ctx, .{}, menu);
    try testing.expect(ctx.isFocused(id("opener")));
}

test "the ring shows after navigation and hides when the pointer moves" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const Count = struct {
        fn rings(c: *const Context) usize {
            var n: usize = 0;
            // The ring is four bars two units thick just outside the focused button.
            for (c.list.items()) |cmd| if (cmd == .rect and (cmd.rect.bounds.w == 2 or cmd.rect.bounds.h == 2)) {
                n += 1;
            };
            return n;
        }
    };
    ctx.setFocus(Id.root.childIndex(0));
    try gridFrame(&ctx, .{}, 2, 1, null);
    try testing.expectEqual(@as(usize, 0), Count.rings(&ctx));
    try gridFrame(&ctx, .{ .down = true }, 2, 1, null);
    try gridFrame(&ctx, .{ .up = true }, 2, 1, null);
    try testing.expectEqual(@as(usize, 4), Count.rings(&ctx));

    ctx.begin(.at(.init(500, 300), .up), screen);
    try grid(&ctx, 2, 1, null);
    ctx.end();
    try testing.expectEqual(@as(usize, 0), Count.rings(&ctx));
    // Without the host's switch, hovering never moves the focus.
    try testing.expect(ctx.isFocused(Id.root.childIndex(0)));
}

test "with focus following the pointer, moving onto a widget focuses it and resting does not hold it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.focus_follows_pointer = true;
    const Frame = struct {
        fn run(c: *Context, at: Vec2, nav: Nav) !void {
            var i = Input.at(at, .up);
            i.nav = nav;
            c.begin(i, screen);
            try grid(c, 3, 1, null);
            c.end();
        }
    };
    try Frame.run(&ctx, .init(50, 50), .{});
    try Frame.run(&ctx, .init(51, 50), .{});
    try testing.expectEqual(@as(?usize, 1), focusedIndex(&ctx, 3));
    // The pointer rests on the second; the keys move the focus off it, and it stays off.
    try Frame.run(&ctx, .init(51, 50), .{ .down = true });
    try Frame.run(&ctx, .init(51, 50), .{});
    try testing.expectEqual(@as(?usize, 2), focusedIndex(&ctx, 3));
}

test "a field is passed over by navigation, edited by accept, and let go by back" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [32]u8 = undefined;
    var len: usize = 0;
    const Frame = struct {
        fn run(c: *Context, nav: Nav, b: []u8, l: *usize) !void {
            c.begin(input(nav), screen);
            _ = try widget.textField(c, id("name"), b, l);
            _ = try widget.button(c, id("ok"), "OK");
            c.end();
        }
    };
    try Frame.run(&ctx, .{ .down = true }, &buf, &len);
    try testing.expect(ctx.isFocused(id("name")));
    try testing.expect(!ctx.isEditing(id("name")));
    try testing.expect(!ctx.wantsKeyboard());

    try Frame.run(&ctx, .{ .accept = true }, &buf, &len);
    try testing.expect(ctx.isEditing(id("name")));
    // While editing, the arrows are the caret's: down does not leave the field.
    try Frame.run(&ctx, .{ .down = true }, &buf, &len);
    try testing.expect(ctx.isFocused(id("name")));
    try testing.expect(ctx.wantsKeyboard());
    // Back ends the edit and goes no further.
    try Frame.run(&ctx, .{ .back = true }, &buf, &len);
    try testing.expect(!ctx.isEditing(id("name")));
    try testing.expect(!ctx.backRequested());
    try Frame.run(&ctx, .{ .down = true }, &buf, &len);
    try testing.expect(ctx.isFocused(id("ok")));
}

test "a tooltip shows for the focused widget after its delay, under it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.style.tooltip_delay = 0.25;
    ctx.setFocus(id("help"));
    var shown = false;
    for (0..6) |_| {
        var i = input(.{});
        i.dt = 0.125;
        // One intent to show the ring, then rest.
        if (!ctx.focus_visible) i.nav.right = true;
        ctx.begin(i, screen);
        _ = try widget.buttonIn(&ctx, id("help"), "?", .init(10, 10, 40, 20));
        try popup.tooltip(&ctx, "What this does");
        ctx.end();
        for (ctx.list.items()) |c| if (c == .text and ctx.list.textOf(c.text.text).len > 5) {
            shown = true;
            try testing.expectEqual(@as(f32, 10 + 4), c.text.at.x);
            try testing.expectEqual(@as(f32, 30 + 4 + 4), c.text.at.y);
        };
    }
    try testing.expect(shown);
}

test "a widget far to one side is not below, however nothing else is" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // B is 30 lower but 300 to the right: outside the 45° cone, so down from A stays on A.
    const Frame = struct {
        fn run(c: *Context, nav: Nav) !void {
            c.begin(input(nav), screen);
            _ = try widget.buttonIn(c, id("a"), "A", .init(0, 0, 100, 20));
            _ = try widget.buttonIn(c, id("b"), "B", .init(300, 30, 100, 20));
            c.end();
        }
    };
    ctx.setFocus(id("a"));
    try Frame.run(&ctx, .{ .down = true });
    try testing.expect(ctx.isFocused(id("a")));
    // To the right it is, well inside the cone.
    try Frame.run(&ctx, .{ .right = true });
    try testing.expect(ctx.isFocused(id("b")));
}

test "a wide row under a narrow control is below it, wherever its centre is" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // A check at the right of its row, and under it a button the width of the panel, whose
    // centre is 230 to the left and only 40 lower: below, since their spans overlap.
    const Frame = struct {
        fn run(c: *Context, nav: Nav) !void {
            c.begin(input(nav), screen);
            _ = try widget.buttonIn(c, id("check"), "C", .init(320, 0, 240, 30));
            _ = try widget.buttonIn(c, id("wide"), "W", .init(0, 40, 560, 30));
            c.end();
        }
    };
    ctx.setFocus(id("check"));
    try Frame.run(&ctx, .{ .down = true });
    try testing.expect(ctx.isFocused(id("wide")));
    try Frame.run(&ctx, .{ .up = true });
    try testing.expect(ctx.isFocused(id("check")));
}
