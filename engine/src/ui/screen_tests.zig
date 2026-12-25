//! `ui.Screen` with no device: a layout run frame by frame, its bindings, results, report and
//! ids read back (`game-ui.md` §10 and §13.2's layout list).

const std = @import("std");
const core = @import("core");

const testing = std.testing;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const Input = @import("input.zig").Input;
const Style = @import("style.zig").Style;
const tree = @import("tree.zig");
const Screen = @import("screen.zig").Screen;
const draw = @import("draw.zig");
const Skin = @import("skin.zig");
const Node = tree.Node;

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

const viewport: Rect = .init(0, 0, 800, 600);
const away: Vec2 = .init(790, 590);

fn drewText(ctx: *const Context, text: []const u8) bool {
    for (ctx.list.items()) |c| switch (c) {
        .text => |t| if (std.mem.eql(u8, ctx.list.textOf(t.text), text)) return true,
        else => {},
    };
    return false;
}

/// One frame: the bindings `bind` gives, then the run, with the frame's results kept in `out`.
const Frame = struct {
    ctx: *Context,
    arena: std.heap.ArenaAllocator,

    fn init(ctx: *Context) Frame {
        return .{ .ctx = ctx, .arena = .init(testing.allocator) };
    }

    fn deinit(self: *Frame) void {
        self.arena.deinit();
    }

    fn run(self: *Frame, input: Input, layout: *const tree.Layout, bind: anytype) !Screen {
        _ = self.arena.reset(.retain_capacity);
        self.ctx.begin(input, viewport);
        var screen = try Screen.begin(self.ctx, layout, self.arena.allocator());
        try bind.bind(&screen);
        try screen.run();
        self.ctx.end();
        return screen;
    }
};

fn framed(p: Vec2, phase: enum { up, pressed, released }, frame: u64) Input {
    var i: Input = switch (phase) {
        .up => .at(p, .up),
        .pressed => .at(p, .pressed),
        .released => .at(p, .released),
    };
    i.frame = frame;
    return i;
}

fn centre(r: Rect) Vec2 {
    return .init(r.x + r.w / 2, r.y + r.h / 2);
}

var options_nodes = [_]Node{
    .{ .name = "panel", .kind = .stack, .anchor = .center, .width = .{ .points = 300 }, .@"align" = .stretch },
    .{ .name = "title", .kind = .label, .parent = 0, .text = .{ .binding = "title" } },
    .{ .name = "volume", .kind = .slider, .parent = 0, .text = .{ .binding = "volume" } },
    .{ .name = "invert", .kind = .checkbox, .parent = 0, .text = .{ .literal = "Invert" } },
    .{ .name = "back", .kind = .button, .parent = 0, .text = .{ .binding = "back" } },
};

const OptionsBinds = struct {
    volume: *f32,

    fn bind(self: OptionsBinds, s: *Screen) !void {
        try s.text("title", "Options");
        try s.text("volume", "Volume");
        try s.slider("volume", self.volume);
        // Neither names anything the layout has.
        try s.text("nothing", "x");
        try s.slider("gone", self.volume);
    }
};

test "a screen places its widgets, fills its words and values, and reports what it lacks" {
    tree.link(&options_nodes);
    const layout: tree.Layout = .{ .nodes = &options_nodes, .root = 0, .seed = Id.ofContent(.fromString("t:options")) };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    var volume: f32 = 0.5;
    const binds: OptionsBinds = .{ .volume = &volume };

    var s = try f.run(framed(away, .up, 1), &layout, binds);
    try testing.expect(drewText(&ctx, "Options"));
    try testing.expect(drewText(&ctx, "Volume"));
    // The missing word shows its binding, not a blank.
    try testing.expect(drewText(&ctx, "@back"));
    // `@back` and the checkbox's value are missing; a word and a slider name nothing.
    try testing.expectEqual(@as(u32, 2), s.report().missing);
    try testing.expectEqual(@as(u32, 2), s.report().unused);

    // Placed by the box layout: centred in the viewport, its rows stretched across 300.
    const panel = s.rectOf("panel").?;
    try testing.expectEqual(@as(f32, 250), panel.x);
    const back = s.rectOf("back").?;
    try testing.expectEqual(@as(f32, 300 - 8), back.w);

    // A click on "back" is the screen's to report, by name.
    _ = try f.run(framed(centre(back), .up, 2), &layout, binds);
    _ = try f.run(framed(centre(back), .pressed, 3), &layout, binds);
    s = try f.run(framed(centre(back), .released, 4), &layout, binds);
    try testing.expect(s.clicked("back"));
    try testing.expect(!s.clicked("invert"));

    // A drag on the slider writes the bound value in place.
    const slider = s.rectOf("volume").?;
    _ = try f.run(framed(.init(slider.x + slider.w * 0.9, centre(slider).y), .up, 5), &layout, binds);
    s = try f.run(framed(.init(slider.x + slider.w * 0.9, centre(slider).y), .pressed, 6), &layout, binds);
    try testing.expect(s.changed("volume"));
    try testing.expect(volume > 0.8);

    // The unbound checkbox draws, toggles nothing it could report, and changes nothing.
    _ = try f.run(framed(.init(slider.x + slider.w * 0.9, centre(slider).y), .released, 7), &layout, binds);
    const invert = s.rectOf("invert").?;
    _ = try f.run(framed(centre(invert), .up, 8), &layout, binds);
    _ = try f.run(framed(centre(invert), .pressed, 9), &layout, binds);
    s = try f.run(framed(centre(invert), .released, 10), &layout, binds);
    try testing.expect(!s.changed("invert"));
    try testing.expectEqual(@as(u32, 2), s.report().missing);
}

const NoBinds = struct {
    fn bind(_: NoBinds, _: *Screen) !void {}
};

test "ids are by name: they survive a reorder, change on a rename, and a reload keeps the focus" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    const seed = Id.ofContent(.fromString("t:menu"));

    var a = [_]Node{
        .{ .name = "panel", .kind = .stack },
        .{ .name = "play", .kind = .button, .parent = 0, .text = .{ .literal = "Play" } },
        .{ .name = "quit", .kind = .button, .parent = 0, .text = .{ .literal = "Quit" } },
    };
    tree.link(&a);
    const first: tree.Layout = .{ .nodes = &a, .root = 0, .seed = seed, .focus = 1 };
    // Opening gives the layout's focus.
    _ = try f.run(framed(away, .up, 1), &first, NoBinds{});
    try testing.expectEqual(seed.child("play"), ctx.focus);
    ctx.setFocus(seed.child("quit"));
    _ = try f.run(framed(away, .up, 2), &first, NoBinds{});
    try testing.expectEqual(seed.child("quit"), ctx.focus);

    // A reload that reorders the rows: the screen is still up, so its focus stays on "quit",
    // which is the same widget wherever it now sits.
    var b = [_]Node{
        .{ .name = "panel", .kind = .stack },
        .{ .name = "quit", .kind = .button, .parent = 0, .text = .{ .literal = "Quit" } },
        .{ .name = "play", .kind = .button, .parent = 0, .text = .{ .literal = "Play" } },
    };
    tree.link(&b);
    const reordered: tree.Layout = .{ .nodes = &b, .root = 0, .seed = seed, .focus = 2 };
    const s = try f.run(framed(away, .up, 3), &reordered, NoBinds{});
    try testing.expectEqual(seed.child("quit"), ctx.focus);
    // And the focus is on the widget "quit" now is, at its new place.
    var focused: ?Rect = null;
    for (ctx.focusables.items) |fo| if (fo.id == ctx.focus) {
        focused = fo.bounds;
    };
    try testing.expectEqual(s.rectOf("quit").?, focused.?);
    try testing.expectEqual(seed.child("quit"), s.idOf("quit"));
    try testing.expectEqual(@as(f32, 0), s.rectOf("quit").?.y - s.rectOf("panel").?.y - 4);

    // A rename is a different widget: "quit" is gone, and "leave" is not it.
    b[1].name = "leave";
    _ = try f.run(framed(away, .up, 4), &reordered, NoBinds{});
    try testing.expect(seed.child("leave") != seed.child("quit"));
    var found = false;
    for (ctx.focusables.items) |fo| if (fo.id == ctx.focus) {
        found = true;
    };
    try testing.expect(!found);

    // Opened again after a frame it was not up: the layout's focus is given again.
    _ = try f.run(framed(away, .up, 9), &reordered, NoBinds{});
    try testing.expectEqual(seed.child("play"), ctx.focus);
}

var list_nodes = [_]Node{
    .{ .name = "panel", .kind = .stack },
    .{ .name = "rows", .kind = .repeat, .parent = 0 },
    .{ .name = "row", .kind = .button, .parent = 1, .text = .{ .binding = "row" } },
    .{ .name = "hidden", .kind = .label, .parent = 0, .text = .{ .literal = "Hidden" } },
    .{ .name = "tip", .kind = .label, .parent = 0, .text = .{ .literal = "Tip" } },
};

const ListBinds = struct {
    rows: usize,

    fn bind(self: ListBinds, s: *Screen) !void {
        s.count("rows", self.rows);
        for (0..self.rows) |i| try s.textAt("row", i, ([_][]const u8{ "first", "second", "third" })[i]);
        s.visible("hidden", false);
    }
};

test "a repeat runs its child once per item, each its own widget, and a hidden node is not drawn" {
    tree.link(&list_nodes);
    const seed = Id.ofContent(.fromString("t:list"));
    const layout: tree.Layout = .{ .nodes = &list_nodes, .root = 0, .seed = seed };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    const binds: ListBinds = .{ .rows = 3 };

    var s = try f.run(framed(away, .up, 1), &layout, binds);
    for ([_][]const u8{ "first", "second", "third" }) |w| try testing.expect(drewText(&ctx, w));
    try testing.expect(!drewText(&ctx, "Hidden"));
    try testing.expectEqual(@as(u32, 0), s.report().missing);
    try testing.expectEqual(@as(u32, 0), s.report().unused);

    // Every item is as wide as the widest, so the rows line up; the second is one stride down.
    const row = s.rectOf("row").?;
    try testing.expectEqual(@as(f32, "second".len * 8 + 8), row.w);
    const second: Vec2 = .init(row.x + row.w / 2, row.y + row.h + 2 + row.h / 2);
    _ = try f.run(framed(second, .up, 2), &layout, binds);
    _ = try f.run(framed(second, .pressed, 3), &layout, binds);
    s = try f.run(framed(second, .released, 4), &layout, binds);
    try testing.expect(s.clicked("row"));
    try testing.expectEqual(@as(?usize, 1), s.item("row"));

    // Each item is its own focus stop, under the repeat's index.
    const items = seed.child("rows");
    var stops: u32 = 0;
    for (ctx.focusables.items) |fo| {
        if (fo.id == items.childIndex(0).child("row") or fo.id == items.childIndex(1).child("row") or fo.id == items.childIndex(2).child("row")) stops += 1;
    }
    try testing.expectEqual(@as(u32, 3), stops);

    // The hidden label takes no room: "tip" sits right under the rows.
    try testing.expectEqual(row.y + 3 * row.h + 2 * 2 + 2, s.rectOf("tip").?.y);
}

var bar_nodes = [_]Node{
    .{ .name = "rows", .kind = .repeat },
    .{ .name = "row", .kind = .progress, .parent = 0 },
    .{ .name = "tip", .kind = .label, .parent = 0, .text = .{ .literal = "Tip" } },
};

test "a caller that keeps no pointers asks for a node's value, and puts the focus by name" {
    tree.link(&bar_nodes);
    const seed = Id.ofContent(.fromString("t:bars"));
    const layout: tree.Layout = .{ .nodes = &bar_nodes, .root = 0, .seed = seed };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    ctx.begin(framed(away, .up, 1), viewport);
    defer ctx.end();
    var s = try Screen.begin(&ctx, &layout, arena.allocator());
    try s.valueAt("row", null, .{ .progress = 0.25 });
    try s.valueAt("row", 1, .{ .progress = 0.5 });
    // The item's own, or what every item shares.
    try testing.expectEqual(@as(f32, 0.5), s.valueFor("row", 1).?.progress);
    try testing.expectEqual(@as(f32, 0.25), s.valueFor("row", 2).?.progress);
    try testing.expectEqual(@as(f32, 0.25), s.valueFor("row", null).?.progress);
    try testing.expect(s.valueFor("tip", null) == null and s.valueFor("gone", null) == null);

    try testing.expect(s.focus("row"));
    try testing.expect(ctx.isFocused(seed.child("rows").childIndex(0).child("row")));
    try testing.expect(!s.focus("gone"));
    try testing.expect(ctx.isFocused(seed.child("rows").childIndex(0).child("row")));
}

test "a repeat whose count is not given draws nothing and is counted missing" {
    tree.link(&list_nodes);
    const layout: tree.Layout = .{ .nodes = &list_nodes, .root = 0 };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    const s = try f.run(framed(away, .up, 1), &layout, NoBinds{});
    try testing.expectEqual(@as(u32, 1), s.report().missing);
    try testing.expect(drewText(&ctx, "Hidden"));
}

var tone_nodes = [_]Node{
    .{ .name = "panel", .kind = .stack },
    .{ .name = "plain", .kind = .label, .parent = 0, .text = .{ .literal = "plain" } },
    .{ .name = "dim", .kind = .label, .parent = 0, .text = .{ .literal = "dim" }, .tone = .dim },
    .{ .name = "accent", .kind = .label, .parent = 0, .text = .{ .literal = "accent" }, .tone = .accent },
    .{ .name = "note", .kind = .paragraph, .parent = 0, .text = .{ .literal = "note" }, .tone = .accent },
    .{ .name = "bad", .kind = .label, .parent = 0, .text = .{ .literal = "bad" }, .tone = .negative },
};

fn colourOf(ctx: *const Context, text: []const u8) ?@import("style.zig").Color {
    for (ctx.list.items()) |c| switch (c) {
        .text => |t| if (std.mem.eql(u8, ctx.list.textOf(t.text), text)) return t.color,
        else => {},
    };
    return null;
}

test "a label or paragraph is drawn in its tone, and a skin's tone falls back to the text" {
    tree.link(&tone_nodes);
    const layout: tree.Layout = .{ .nodes = &tone_nodes, .root = 0, .seed = Id.ofContent(.fromString("t:tones")) };
    var style = testStyle();
    style.text = .linear(1, 1, 1, 1);
    style.text_dim = .linear(0.5, 0.5, 0.5, 1);
    style.accent = .linear(0.2, 0.9, 0.6, 1);
    var ctx: Context = .init(testing.allocator, style);
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    _ = try f.run(framed(away, .up, 1), &layout, NoBinds{});
    try testing.expectEqual(style.text, colourOf(&ctx, "plain").?);
    try testing.expectEqual(style.text_dim, colourOf(&ctx, "dim").?);
    try testing.expectEqual(style.accent, colourOf(&ctx, "accent").?);
    try testing.expectEqual(style.accent, colourOf(&ctx, "note").?);
    // No skin: the theme's other tones are the text's.
    try testing.expectEqual(style.text, colourOf(&ctx, "bad").?);
    // The paragraph's tone did not leak into the style.
    try testing.expectEqual(style.text, ctx.style.text);
}

test "words a layout's builder could not find count as missing in the screen's report" {
    var nodes = [_]Node{
        .{ .name = "panel", .kind = .stack },
        .{ .name = "title", .kind = .label, .parent = 0, .text = .{ .literal = "\u{27e6}#menu.title\u{27e7}" } },
    };
    tree.link(&nodes);
    var layout: tree.Layout = .{ .nodes = &nodes, .root = 0, .unresolved = 1 };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    const Nothing = struct {
        fn bind(_: @This(), _: *Screen) !void {}
    };
    // Drawn as spelled, and counted once a frame, not once a draw.
    const s = try f.run(framed(away, .up, 1), &layout, Nothing{});
    try testing.expect(drewText(&ctx, "\u{27e6}#menu.title\u{27e7}"));
    try testing.expectEqual(@as(u32, 1), s.report().missing);
    layout.unresolved = 0;
    try testing.expectEqual(@as(u32, 0), (try f.run(framed(away, .up, 2), &layout, Nothing{})).report().missing);
}

test "words wider than their box count as overflowing, and a paragraph that wraps does not" {
    // The test style's font is 8 units a character at scale 1, and pads 4 each side.
    var nodes = [_]Node{
        .{ .name = "panel", .kind = .stack, .width = .{ .points = 400 } },
        .{ .name = "fits", .kind = .button, .parent = 0, .width = .{ .points = 120 }, .text = .{ .literal = "Play" } },
        .{ .name = "cut", .kind = .button, .parent = 0, .width = .{ .points = 120 }, .text = .{ .literal = "A much longer word" } },
        .{ .name = "wraps", .kind = .paragraph, .parent = 0, .width = .{ .points = 120 }, .text = .{ .literal = "A much longer word than fits" } },
        .{ .name = "hidden", .kind = .label, .parent = 0, .width = .{ .points = 40 }, .text = .{ .literal = "Not shown at all" } },
    };
    tree.link(&nodes);
    const layout: tree.Layout = .{ .nodes = &nodes, .root = 0 };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var f: Frame = .init(&ctx);
    defer f.deinit();
    const Hide = struct {
        fn bind(_: @This(), s: *Screen) !void {
            s.visible("hidden", false);
        }
    };
    const s = try f.run(framed(away, .up, 1), &layout, Hide{});
    const report = s.report();
    try testing.expectEqual(@as(u32, 0), report.missing);
    try testing.expectEqual(@as(u32, 0), report.unused);
    try testing.expectEqual(@as(u32, 1), report.overflowing);
    // Named, and by how much: the button's words and padding against its 120 points.
    try testing.expectEqualStrings("cut", report.widest.?);
    try testing.expect(report.widest_by > 0);
}

var slot_nodes = [_]Node{
    .{ .name = "rows", .kind = .repeat },
    .{ .name = "row", .kind = .stack, .parent = 0 },
    .{ .name = "shot", .kind = .image, .parent = 1, .icon = "place" },
    .{ .name = "load", .kind = .image_button, .parent = 1, .image = "place", .width = .{ .points = 40 }, .height = .{ .points = 40 } },
    .{ .name = "badge", .kind = .icon, .parent = 1, .icon = "place" },
};

const place: draw.Source = .{ .image = .of(0), .x = 8, .w = 8, .h = 8 };

fn pictureOf(n: u32) draw.Source {
    return .{ .image = .of(n), .w = 64, .h = 36 };
}

/// Every image drawn, in order.
fn drawnImages(ctx: *const Context, out: []draw.Source) []const draw.Source {
    var n: usize = 0;
    for (ctx.list.items()) |c| switch (c) {
        .image => |i| {
            out[n] = i.source;
            n += 1;
        },
        else => {},
    };
    return out[0..n];
}

test "each row of a repeat shows its own picture, and one given none shows the theme's" {
    tree.link(&slot_nodes);
    const layout: tree.Layout = .{ .nodes = &slot_nodes, .root = 0, .seed = Id.ofContent(.fromString("t:slots")) };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const icons = [_]Skin.Icon{.{ .name = "place", .source = place }};
    ctx.skin = .{ .icons = &icons };
    var f: Frame = .init(&ctx);
    defer f.deinit();

    const Two = struct {
        fn bind(_: @This(), s: *Screen) !void {
            s.count("rows", 3);
            try s.imageAt("shot", 0, pictureOf(1));
            try s.imageAt("shot", 1, pictureOf(2));
            try s.imageAt("load", 1, pictureOf(2));
        }
    };
    var buffer: [16]draw.Source = undefined;
    var s = try f.run(framed(away, .up, 1), &layout, Two{});
    try testing.expectEqualSlices(draw.Source, &.{ pictureOf(1), place, place, pictureOf(2), pictureOf(2), place, place, place, place }, drawnImages(&ctx, &buffer));
    try testing.expectEqual(@as(u32, 0), s.report().missing);
    try testing.expectEqual(@as(u32, 0), s.report().unused);
    // Every row is as large as the largest picture, and a button that shrinks its picture to
    // its box cuts no words.
    try testing.expectEqual(Vec2.init(64, 36), Vec2.init(s.rectOf("shot").?.w, s.rectOf("shot").?.h));
    try testing.expectEqual(@as(u32, 0), s.report().overflowing);

    // One for every row, and one row's own before it, with no theme to fall back to.
    ctx.skin = null;
    const All = struct {
        fn bind(_: @This(), sc: *Screen) !void {
            sc.count("rows", 2);
            try sc.image("shot", pictureOf(3));
            try sc.imageAt("shot", 1, pictureOf(4));
        }
    };
    s = try f.run(framed(away, .up, 2), &layout, All{});
    try testing.expectEqualSlices(draw.Source, &.{ pictureOf(3), pictureOf(4) }, drawnImages(&ctx, &buffer));
    // The two buttons and the two icons, which nothing names now.
    try testing.expectEqual(@as(u32, 4), s.report().missing);
}

test "a picture for no node, another kind of node, a row not drawn or nothing at all counts as unused" {
    tree.link(&slot_nodes);
    const layout: tree.Layout = .{ .nodes = &slot_nodes, .root = 0, .seed = Id.ofContent(.fromString("t:slots")) };
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const icons = [_]Skin.Icon{.{ .name = "place", .source = place }};
    ctx.skin = .{ .icons = &icons };
    var f: Frame = .init(&ctx);
    defer f.deinit();
    const Wrong = struct {
        fn bind(_: @This(), s: *Screen) !void {
            s.count("rows", 1);
            try s.image("gone", pictureOf(1));
            try s.image("badge", pictureOf(1));
            try s.imageAt("rows", 0, pictureOf(1));
            try s.imageAt("shot", 5, pictureOf(1));
            try s.imageAt("shot", 0, .{ .image = .of(1), .w = 0, .h = 36 });
        }
    };
    const s = try f.run(framed(away, .up, 1), &layout, Wrong{});
    var buffer: [16]draw.Source = undefined;
    try testing.expectEqualSlices(draw.Source, &.{ place, place, place }, drawnImages(&ctx, &buffer));
    try testing.expectEqual(@as(u32, 5), s.report().unused);
    try testing.expectEqual(@as(u32, 0), s.report().missing);
}
