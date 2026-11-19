//! The widget set of `game-ui.md` §7, with no device: each widget driven by the pointer and by
//! `Nav`, drawn flat and from a skin, and its draw list read back.

const std = @import("std");
const core = @import("core");

const testing = std.testing;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const Input = @import("input.zig").Input;
const Nav = @import("input.zig").Nav;
const draw = @import("draw.zig");
const Command = draw.Command;
const skin_mod = @import("skin.zig");
const Skin = skin_mod.Skin;
const Part = skin_mod.Part;
const Style = @import("style.zig").Style;
const Color = @import("style.zig").Color;
const controls = @import("controls.zig");
const widget = @import("widget.zig");

const control: Color = .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 };
const accent: Color = .{ .r = 0.2, .g = 0.5, .b = 0.9, .a = 1 };
const dim: Color = .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 };

fn testStyle() Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 20,
        .padding = .init(4, 4),
        .spacing = 2,
        .text = .white,
        .text_dim = dim,
        .surface = .black,
        .control = control,
        .control_hot = .{ .r = 0.3, .g = 0.3, .b = 0.3, .a = 1 },
        .control_active = .{ .r = 0.4, .g = 0.4, .b = 0.4, .a = 1 },
        .accent = accent,
    };
}

/// Every part a patch whose `x` is the part's number plus one, so a nine-slice names its part.
fn testSkin() Skin {
    var skin: Skin = .{ .patch_scale = 2 };
    inline for (std.meta.tags(Part)) |part| {
        skin.patches.set(part, .{ .source = .{ .image = .of(0), .x = @intFromEnum(part) + 1, .y = 0, .w = 6, .h = 12 }, .insets = .all(2) });
    }
    return skin;
}

fn drewPart(ctx: *const Context, part: Part) ?Rect {
    for (ctx.list.items()) |c| switch (c) {
        .nine_slice => |n| if (n.source.x == @intFromEnum(part) + 1) return n.bounds,
        else => {},
    };
    return null;
}

fn drewText(ctx: *const Context, text: []const u8) bool {
    for (ctx.list.items()) |c| switch (c) {
        .text => |t| if (std.mem.eql(u8, ctx.list.textOf(t.text), text)) return true,
        else => {},
    };
    return false;
}

fn rectsOf(ctx: *const Context, color: Color) usize {
    var n: usize = 0;
    for (ctx.list.items()) |c| switch (c) {
        .rect => |r| if (std.meta.eql(r.color, color)) {
            n += 1;
        },
        else => {},
    };
    return n;
}

const screen: Rect = .init(0, 0, 800, 600);
const away: Vec2 = .init(790, 590);

fn at(p: Vec2, phase: enum { up, pressed, released }) Input {
    return switch (phase) {
        .up => .at(p, .up),
        .pressed => .at(p, .pressed),
        .released => .at(p, .released),
    };
}

fn nav(n: Nav) Input {
    var i = Input.at(away, .up);
    i.nav = n;
    return i;
}

fn id(name: []const u8) Id {
    return Id.root.child(name);
}

/// What a widget's describing function returns, without its error.
fn Payload(comptime T: type) type {
    return @typeInfo(T).error_union.payload;
}

/// A click at `p`: one frame over it so it is hot, the press, and the release.
fn click(ctx: *Context, p: Vec2, describe: anytype) !Payload(@TypeOf(describe.run(ctx))) {
    ctx.begin(at(p, .up), screen);
    _ = try describe.run(ctx);
    ctx.end();
    ctx.begin(at(p, .pressed), screen);
    _ = try describe.run(ctx);
    ctx.end();
    ctx.begin(at(p, .released), screen);
    const result = try describe.run(ctx);
    ctx.end();
    return result;
}

fn once(ctx: *Context, in: Input, describe: anytype) !Payload(@TypeOf(describe.run(ctx))) {
    ctx.begin(in, screen);
    const result = try describe.run(ctx);
    ctx.end();
    return result;
}

const options = [_][]const u8{ "low", "medium", "high" };
const box: Rect = .init(10, 10, 120, 20);

const Dropdown = struct {
    selected: usize,
    fn run(self: @This(), ctx: *Context) !usize {
        return controls.dropdownIn(ctx, id("quality"), &options, self.selected, box);
    }
};

test "a dropdown opens on a click, chooses a row on another, and closes" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const d: Dropdown = .{ .selected = 0 };

    // Flat and closed: its fill, the chosen option, and the dim square that says it opens.
    _ = try once(&ctx, at(away, .up), d);
    try testing.expect(drewText(&ctx, "low") and !drewText(&ctx, "high"));
    try testing.expectEqual(@as(usize, 1), rectsOf(&ctx, dim));

    try testing.expectEqual(@as(usize, 0), try click(&ctx, .init(50, 20), d));
    // Open: the list below it, every option drawn.
    _ = try once(&ctx, at(away, .up), d);
    try testing.expect(drewText(&ctx, "medium") and drewText(&ctx, "high"));

    // The third row: below the box, inside the popup's padding, two rows and two gaps down.
    const row3: Vec2 = .init(50, 30 + 4 + 2 * 22 + 10);
    try testing.expectEqual(@as(usize, 2), try click(&ctx, row3, d));
    _ = try once(&ctx, at(away, .up), Dropdown{ .selected = 2 });
    try testing.expect(drewText(&ctx, "high") and !drewText(&ctx, "medium"));
}

test "a dropdown is opened by accept, its focus starts on the choice, and back closes it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const d: Dropdown = .{ .selected = 1 };
    _ = try once(&ctx, nav(.{ .down = true }), d);
    try testing.expectEqual(id("quality"), ctx.focus);

    _ = try once(&ctx, nav(.{ .accept = true }), d);
    try testing.expect(ctx.isPopupOpen(id("quality").child("\x00list")));
    // The list arrives, and the focus is on "medium", not on the first row.
    _ = try once(&ctx, nav(.{}), d);
    try testing.expectEqual(id("quality").child("\x00list").childIndex(1), ctx.focus);

    // Down to "high" and accepted: chosen, closed, and the focus is the dropdown's again.
    _ = try once(&ctx, nav(.{ .down = true }), d);
    try testing.expectEqual(@as(usize, 2), try once(&ctx, nav(.{ .accept = true }), d));
    _ = try once(&ctx, nav(.{}), d);
    try testing.expect(!ctx.isPopupOpen(id("quality").child("\x00list")));
    try testing.expectEqual(id("quality"), ctx.focus);

    // Open again, and back: closed with nothing chosen, and the game sees no back.
    _ = try once(&ctx, nav(.{ .accept = true }), d);
    _ = try once(&ctx, nav(.{}), d);
    try testing.expectEqual(@as(usize, 1), try once(&ctx, nav(.{ .back = true }), d));
    try testing.expect(!ctx.backRequested());
    try testing.expect(!ctx.isPopupOpen(id("quality").child("\x00list")));
}

test "a dropdown is drawn from its parts, open and closed" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    ctx.skin = testSkin();
    const d: Dropdown = .{ .selected = 0 };
    _ = try once(&ctx, at(away, .up), d);
    try testing.expectEqual(box, drewPart(&ctx, .dropdown).?);
    try testing.expectEqual(@as(usize, 0), rectsOf(&ctx, dim));
    ctx.openPopup(id("quality").child("\x00list"));
    _ = try once(&ctx, at(away, .up), d);
    try testing.expect(drewPart(&ctx, .dropdown_open) != null and drewPart(&ctx, .dropdown) == null);
    try testing.expect(drewPart(&ctx, .popup) != null and drewPart(&ctx, .row_selected) != null);
}

const Radio = struct {
    selected: usize,
    axis: @import("layout.zig").Axis = .horizontal,
    fn run(self: @This(), ctx: *Context) !usize {
        const bounds: Rect = if (self.axis == .horizontal) .init(10, 10, 400, 20) else .init(10, 10, 120, 70);
        return controls.radioGroupIn(ctx, id("difficulty"), &options, self.selected, self.axis, bounds);
    }
};

test "a radio group chooses by a click, and by left and right in a row, stopping at the ends" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // "low" is 4*3 + 12 + 24 = 48 wide, so the second option starts at 10 + 48 + 2.
    try testing.expectEqual(@as(usize, 1), try click(&ctx, .init(70, 20), Radio{ .selected = 0 }));
    // The click focused the group, so a pad continues from it.
    try testing.expectEqual(id("difficulty"), ctx.focus);
    try testing.expectEqual(@as(usize, 2), try once(&ctx, nav(.{ .right = true }), Radio{ .selected = 1 }));
    try testing.expectEqual(@as(usize, 2), try once(&ctx, nav(.{ .right = true }), Radio{ .selected = 2 }));
    try testing.expectEqual(@as(usize, 1), try once(&ctx, nav(.{ .left = true }), Radio{ .selected = 2 }));
    // Taken: the focus did not move away on any of them.
    try testing.expectEqual(id("difficulty"), ctx.focus);

    // Flat: the chosen option's mark in the accent, once, with the pointer moved so the focus
    // ring (also the accent) is hidden.
    _ = try once(&ctx, at(.init(700, 500), .up), Radio{ .selected = 1 });
    try testing.expectEqual(@as(usize, 1), rectsOf(&ctx, accent));
}

test "a radio column moves by up and down, and is drawn from its parts" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    _ = try once(&ctx, nav(.{ .down = true }), Radio{ .selected = 0, .axis = .vertical });
    try testing.expectEqual(id("difficulty"), ctx.focus);
    try testing.expectEqual(@as(usize, 1), try once(&ctx, nav(.{ .down = true }), Radio{ .selected = 0, .axis = .vertical }));
    try testing.expectEqual(@as(usize, 1), try once(&ctx, nav(.{ .right = true }), Radio{ .selected = 1, .axis = .vertical }));

    ctx.skin = testSkin();
    _ = try once(&ctx, at(away, .up), Radio{ .selected = 2, .axis = .vertical });
    var on: usize = 0;
    var off: usize = 0;
    for (ctx.list.items()) |c| if (c == .nine_slice) {
        if (c.nine_slice.source.x == @intFromEnum(Part.radio_on) + 1) on += 1;
        if (c.nine_slice.source.x == @intFromEnum(Part.radio_off) + 1) off += 1;
    };
    try testing.expectEqual(@as(usize, 1), on);
    try testing.expectEqual(@as(usize, 2), off);
    try testing.expectEqual(@as(usize, 0), rectsOf(&ctx, accent));
}

const Stepper = struct {
    selected: usize,
    fn run(self: @This(), ctx: *Context) !usize {
        return controls.stepperIn(ctx, id("output"), &options, self.selected, .init(10, 10, 140, 20));
    }
};

test "a stepper cycles by its arrows and by left and right, wrapping" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    // The right arrow is the last 20 points.
    try testing.expectEqual(@as(usize, 1), try click(&ctx, .init(140, 20), Stepper{ .selected = 0 }));
    try testing.expectEqual(@as(usize, 2), try click(&ctx, .init(20, 20), Stepper{ .selected = 0 }));
    try testing.expectEqual(id("output"), ctx.focus);
    try testing.expectEqual(@as(usize, 0), try once(&ctx, nav(.{ .right = true }), Stepper{ .selected = 2 }));
    try testing.expectEqual(@as(usize, 2), try once(&ctx, nav(.{ .left = true }), Stepper{ .selected = 0 }));
    try testing.expectEqual(id("output"), ctx.focus);
    _ = try once(&ctx, at(away, .up), Stepper{ .selected = 1 });
    try testing.expect(drewText(&ctx, "medium") and !drewText(&ctx, "low"));

    ctx.skin = testSkin();
    _ = try once(&ctx, at(away, .up), Stepper{ .selected = 1 });
    try testing.expectEqual(Rect.init(10, 10, 20, 20), drewPart(&ctx, .stepper_left).?);
    try testing.expectEqual(Rect.init(130, 10, 20, 20), drewPart(&ctx, .stepper_right).?);
}

test "a progress bar fills by its fraction, clamps, is empty for NaN, and is never focused" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const bar: Rect = .init(10, 10, 200, 8);
    for ([_]struct { f32, ?f32 }{ .{ 0.25, 50 }, .{ 3, 200 }, .{ -1, null }, .{ std.math.nan(f32), null } }) |case| {
        ctx.begin(nav(.{ .down = true }), screen);
        try controls.progressIn(&ctx, case[0], bar);
        ctx.end();
        var fill: ?f32 = null;
        for (ctx.list.items()) |c| if (c == .rect and std.meta.eql(c.rect.color, accent)) {
            fill = c.rect.bounds.w;
        };
        try testing.expectEqual(case[1], fill);
        try testing.expectEqual(Id.none, ctx.focus);
    }
    ctx.skin = testSkin();
    ctx.begin(nav(.{}), screen);
    try controls.progressIn(&ctx, 0.5, bar);
    ctx.end();
    try testing.expectEqual(bar, drewPart(&ctx, .progress_track).?);
    try testing.expectEqual(Rect.init(10, 10, 100, 8), drewPart(&ctx, .progress_fill).?);
}

const Icon = struct {
    text: []const u8,
    fn run(self: @This(), ctx: *Context) !bool {
        const source: draw.Source = .{ .image = .of(3), .x = 0, .y = 0, .w = 16, .h = 16 };
        return controls.imageButtonIn(ctx, id("map"), source, self.text, .init(10, 10, 100, 40));
    }
};

fn imageOf(ctx: *const Context) Rect {
    for (ctx.list.items()) |c| if (c == .image) return c.image.bounds;
    unreachable;
}

test "an image button is clicked and accepted, with its image fitted and its label after it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    try testing.expect(try click(&ctx, .init(50, 30), Icon{ .text = "" }));
    // No label: centred in its padding, at its own size.
    try testing.expectEqual(Rect.init(52, 22, 16, 16), imageOf(&ctx));
    try testing.expect(try once(&ctx, nav(.{ .accept = true }), Icon{ .text = "" }));

    // With a skin it is three times its size by the patch scale, 48, shrunk to the 32 the
    // padding leaves, at the left with the label after it, on the button's own parts.
    var skin = testSkin();
    skin.patch_scale = 3;
    ctx.skin = skin;
    try testing.expect(!try once(&ctx, at(away, .up), Icon{ .text = "map" }));
    try testing.expectEqual(Rect.init(14, 14, 32, 32), imageOf(&ctx));
    try testing.expect(drewText(&ctx, "map"));
    try testing.expect(drewPart(&ctx, .button) != null);
}

const Slider = struct {
    value: *f32,
    fn run(self: @This(), ctx: *Context) !bool {
        return widget.sliderIn(ctx, id("volume"), "v", self.value, 0, 1, 0.25, .init(0, 0, 100, 20));
    }
};

test "a slider with a step moves by it, lands a drag on it, and draws its track and thumb" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var value: f32 = 0.5;
    _ = try once(&ctx, nav(.{ .down = true }), Slider{ .value = &value });
    try testing.expect(try once(&ctx, nav(.{ .right = true }), Slider{ .value = &value }));
    try testing.expectEqual(@as(f32, 0.75), value);
    _ = try once(&ctx, nav(.{ .right = true }), Slider{ .value = &value });
    try testing.expect(!try once(&ctx, nav(.{ .right = true }), Slider{ .value = &value }));
    try testing.expectEqual(@as(f32, 1), value);

    // A press at 0.4 of the way lands on 0.5, the nearest step.
    _ = try click(&ctx, .init(40, 10), Slider{ .value = &value });
    try testing.expectEqual(@as(f32, 0.5), value);

    ctx.skin = testSkin();
    _ = try once(&ctx, at(away, .up), Slider{ .value = &value });
    try testing.expectEqual(Rect.init(0, 0, 100, 20), drewPart(&ctx, .slider_track).?);
    // The thumb is its image's 6 points at scale 2, halfway along what is left.
    try testing.expectEqual(Rect.init(44, 0, 12, 20), drewPart(&ctx, .slider_thumb).?);
    try testing.expect(drewPart(&ctx, .field) == null);
    try testing.expectEqual(@as(usize, 0), rectsOf(&ctx, accent));
}

test "an integer slider moves by its step, and a drag lands on one" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const Int = struct {
        value: *i32,
        fn run(self: @This(), c: *Context) !bool {
            return widget.sliderIntIn(c, id("count"), "n", self.value, 0, 100, 10, .init(0, 0, 100, 20));
        }
    };
    var value: i32 = 50;
    _ = try once(&ctx, nav(.{ .down = true }), Int{ .value = &value });
    _ = try once(&ctx, nav(.{ .left = true }), Int{ .value = &value });
    try testing.expectEqual(@as(i32, 40), value);
    _ = try click(&ctx, .init(33, 10), Int{ .value = &value });
    try testing.expectEqual(@as(i32, 30), value);
}

test "disabled, nothing takes the focus, and with no options each returns 0 and draws" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const Disabled = struct {
        fn run(_: @This(), c: *Context) !usize {
            c.beginDisabled();
            defer c.endDisabled();
            const a = try controls.radioGroupIn(c, id("r"), &options, 0, .horizontal, .init(0, 0, 300, 20));
            const b = try controls.stepperIn(c, id("s"), &options, 0, .init(0, 30, 140, 20));
            const d = try controls.dropdownIn(c, id("d"), &options, 0, .init(0, 60, 120, 20));
            return a + b + d;
        }
    };
    _ = try once(&ctx, nav(.{ .down = true }), Disabled{});
    _ = try once(&ctx, nav(.{ .down = true }), Disabled{});
    try testing.expectEqual(Id.none, ctx.focus);

    const Empty = struct {
        fn run(_: @This(), c: *Context) !usize {
            const none = [_][]const u8{};
            return try controls.dropdownIn(c, id("d"), &none, 4, box) +
                try controls.radioGroupIn(c, id("r"), &none, 4, .vertical, box) +
                try controls.stepperIn(c, id("s"), &none, 4, box);
        }
    };
    try testing.expectEqual(@as(usize, 0), try click(&ctx, .init(50, 20), Empty{}));
    try testing.expect(!ctx.isPopupOpen(id("d").child("\x00list")));
}
