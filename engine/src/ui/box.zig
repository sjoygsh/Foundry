//! The box layout: a `Layout`'s nodes, measured and placed into rectangles (ADR-0096,
//! `docs/design/game-ui.md` §9.6).
//!
//! **Known whole before it is drawn,** a layout is measured before it is placed, which the
//! cursor regions cannot do. Each axis is resolved by the same two passes, widths first:
//! 1. **measure, bottom up:** a leaf is the size its widget asks for (`Leaf.natural`), and a
//!    container the size of its children, plus its padding;
//! 2. **place, top down:** each container hands its children their sizes and positions: `fill`
//!    shares what is left by weight, `align` places across and `justify` along, and an
//!    overlay's children sit at their anchors.
//!
//! Then heights, by the same two passes, now that every width is known: that is how a
//! `paragraph` measures at the width its parent gives it, deterministically. No solver: each
//! axis is resolved once per pass, in node order, which puts parents before children.
//!
//! **A pure function** from nodes, what each leaf measures, a style and a viewport to
//! rectangles. It draws nothing and reads no input, so it is tested with no window, and code
//! may call it for a part of a screen.
//!
//! **A widget that does not fit keeps its size** and runs past its container, as a region's
//! does (`layout.zig`): clipping is a draw concern.

const std = @import("std");
const core = @import("core");

const Allocator = std.mem.Allocator;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const tree = @import("tree.zig");
const style_mod = @import("style.zig");
const Axis = @import("layout.zig").Axis;
const Style = style_mod.Style;
const Index = tree.Index;
const Node = tree.Node;

/// What the caller knows of one node before it is laid out.
pub const Leaf = struct {
    /// The size a leaf's widget asks for, its padding included. A container's is ignored.
    natural: Vec2 = .zero,
    /// A paragraph's text, measured again at the width it is placed at, at `scale`.
    wrap: ?[]const u8 = null,
    scale: f32 = 1,
    alignment: style_mod.Alignment = .left,
    /// Takes its container's cross extent when its size there is `fit`, as its cursor form
    /// takes the region's width: a separator, a progress bar, a text area.
    across: bool = false,
    /// False hides the node and everything under it: it takes no room and no gap.
    visible: bool = true,
    /// A repeat's items.
    count: u32 = 1,
};

/// Where one node went.
pub const Placed = struct {
    rect: Rect = .{},
    /// For a repeat, how far each item is from the one before; its child's rectangles are
    /// item 0's.
    stride: Vec2 = .zero,
    /// Whether it and every node above it is visible.
    visible: bool = true,
};

/// Lays out `layout`'s nodes inside `viewport` into `out`, one per node. `leaves` is what the
/// caller measured, one per node. Its root sits in the viewport as an overlay's child would.
pub fn place(layout: *const tree.Layout, leaves: []const Leaf, style: Style, viewport: Rect, out: []Placed) void {
    const nodes = layout.nodes;
    core.assert.always(leaves.len == nodes.len and out.len == nodes.len, "box.place: {d} nodes, {d} leaves, {d} out", .{ nodes.len, leaves.len, out.len });
    if (nodes.len == 0) return;
    const b: Box = .{ .layout = layout, .leaves = leaves, .style = style, .out = out };

    for (nodes, 0..) |n, i| {
        const own = leaves[i].visible and n.visible;
        out[i] = .{ .visible = if (n.parent) |p| own and out[p].visible else own };
    }
    for ([_]Axis{ .horizontal, .vertical }) |axis| {
        // Bottom up: children follow their parents, so a reverse walk measures them first.
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            b.setSize(@intCast(i), axis, b.measure(@intCast(i), axis));
        }
        b.placeRoot(axis, viewport);
        for (0..nodes.len) |at| b.distribute(@intCast(at), axis);
    }
}

const Box = struct {
    layout: *const tree.Layout,
    leaves: []const Leaf,
    style: Style,
    out: []Placed,

    fn node(b: Box, i: Index) *const Node {
        return &b.layout.nodes[i];
    }

    fn size(b: Box, i: Index, axis: Axis) f32 {
        const r = b.out[i].rect;
        return if (axis == .horizontal) r.w else r.h;
    }

    fn setSize(b: Box, i: Index, axis: Axis, v: f32) void {
        if (axis == .horizontal) b.out[i].rect.w = v else b.out[i].rect.h = v;
    }

    fn pos(b: Box, i: Index, axis: Axis) f32 {
        const r = b.out[i].rect;
        return if (axis == .horizontal) r.x else r.y;
    }

    fn setPos(b: Box, i: Index, axis: Axis, v: f32) void {
        if (axis == .horizontal) b.out[i].rect.x = v else b.out[i].rect.y = v;
    }

    fn spec(b: Box, i: Index, axis: Axis) tree.Size {
        return if (axis == .horizontal) b.node(i).width else b.node(i).height;
    }

    fn padding(b: Box, i: Index, axis: Axis) f32 {
        const n = b.node(i);
        // A repeat has none: its items are spaced by its gap, and its own box is theirs.
        if (!n.kind.isContainer() or n.kind == .repeat) return 0;
        return n.padding orelse if (axis == .horizontal) b.style.padding.x else b.style.padding.y;
    }

    fn gap(b: Box, i: Index) f32 {
        return b.node(i).gap orelse b.style.spacing;
    }

    /// `v` within the node's `min_width` and `max_width`, on the axis they bound.
    fn clamped(b: Box, i: Index, axis: Axis, v: f32) f32 {
        if (axis != .horizontal) return v;
        const n = b.node(i);
        return @max(n.min_width, @min(v, n.max_width));
    }

    fn visibleChildren(b: Box, i: Index) VisibleChildren {
        return .{ .b = b, .it = b.layout.children(i) };
    }

    // -- measure ---------------------------------------------------------------------

    /// What node `i` asks for along `axis`: its points, or what its content measures.
    fn measure(b: Box, i: Index, axis: Axis) f32 {
        return b.clamped(i, axis, switch (b.spec(i, axis)) {
            .points => |p| p,
            .fit, .fill => b.content(i, axis),
        });
    }

    fn content(b: Box, i: Index, axis: Axis) f32 {
        const n = b.node(i);
        const leaf = b.leaves[i];
        if (!n.kind.isContainer()) {
            if (axis == .vertical) {
                if (leaf.wrap) |text| return b.wrappedHeight(text, leaf, b.out[i].rect.w);
            }
            return if (axis == .horizontal) leaf.natural.x else leaf.natural.y;
        }
        const pad = b.padding(i, axis) * 2;
        const g = b.gap(i);
        var total: f32 = 0;
        switch (n.kind) {
            .stack => {
                var k: u32 = 0;
                var it = b.visibleChildren(i);
                while (it.next()) |c| : (k += 1) {
                    total = if (n.axis == axis) total + b.size(c, axis) else @max(total, b.size(c, axis));
                }
                if (n.axis == axis and k > 1) total += g * @as(f32, @floatFromInt(k - 1));
            },
            .repeat => {
                var it = b.visibleChildren(i);
                if (it.next()) |c| {
                    const count: f32 = @floatFromInt(leaf.count);
                    total = if (n.axis == axis)
                        (if (leaf.count == 0) 0 else count * b.size(c, axis) + (count - 1) * g)
                    else
                        b.size(c, axis);
                }
            },
            .grid => {
                const cols: u32 = @max(1, n.columns);
                var lines: [max_grid_lines]f32 = @splat(0);
                var used: u32 = 0;
                var k: u32 = 0;
                var it = b.visibleChildren(i);
                while (it.next()) |c| : (k += 1) {
                    const line = gridLine(k, cols, axis);
                    if (line >= max_grid_lines) continue;
                    lines[line] = @max(lines[line], b.size(c, axis));
                    used = @max(used, line + 1);
                }
                for (lines[0..used]) |l| total += l;
                if (used > 1) total += g * @as(f32, @floatFromInt(used - 1));
            },
            .overlay, .scroll => {
                var it = b.visibleChildren(i);
                while (it.next()) |c| total = @max(total, b.size(c, axis));
            },
            else => unreachable,
        }
        return total + pad;
    }

    fn wrappedHeight(b: Box, text: []const u8, leaf: Leaf, width: f32) f32 {
        const s = b.style;
        const inner = @max(0, width - s.padding.x * 2);
        const measured = s.font.measureIn(text, s.text_scale * leaf.scale, .{ .width = inner, .alignment = leaf.alignment });
        return @max(@max(s.line_height, leaf.natural.y), measured.y + s.padding.y * 2);
    }

    // -- place -----------------------------------------------------------------------

    fn placeRoot(b: Box, axis: Axis, viewport: Rect) void {
        const root = b.layout.root;
        const start = if (axis == .horizontal) viewport.x else viewport.y;
        const extent = @max(0, if (axis == .horizontal) viewport.w else viewport.h);
        b.anchored(root, axis, start, extent);
    }

    /// Node `i`'s children placed along `axis` inside it.
    fn distribute(b: Box, i: Index, axis: Axis) void {
        const n = b.node(i);
        if (!n.kind.isContainer() or !b.out[i].visible) return;
        const pad = b.padding(i, axis);
        const start = b.pos(i, axis) + pad;
        const inner = @max(0, b.size(i, axis) - pad * 2);
        switch (n.kind) {
            .stack => if (n.axis == axis) b.along(i, axis, start, inner) else {
                var it = b.visibleChildren(i);
                while (it.next()) |c| b.across(c, axis, start, inner, n.@"align");
            },
            .repeat => {
                var it = b.visibleChildren(i);
                const c = it.next() orelse return;
                if (n.axis == axis) {
                    const count: f32 = @floatFromInt(b.leaves[i].count);
                    const each = switch (b.spec(c, axis)) {
                        .fill => if (count > 0) @max(0, (inner - (count - 1) * b.gap(i)) / count) else 0,
                        else => b.size(c, axis),
                    };
                    b.setSize(c, axis, b.clamped(c, axis, each));
                    b.setPos(c, axis, start);
                    const stride = b.size(c, axis) + b.gap(i);
                    if (axis == .horizontal) b.out[i].stride.x = stride else b.out[i].stride.y = stride;
                } else b.across(c, axis, start, inner, n.@"align");
            },
            .grid => b.grid(i, axis, start, inner),
            .overlay => {
                var it = b.visibleChildren(i);
                while (it.next()) |c| b.anchored(c, axis, start, inner);
            },
            // A scroll's child is as tall as it measures, under the scroll's top, and as wide
            // as the scroll less its bar. The bar's room is kept whether or not it shows, so
            // the child's width never depends on its own height.
            .scroll => {
                var it = b.visibleChildren(i);
                while (it.next()) |c| {
                    if (axis == .vertical) {
                        b.setPos(c, axis, start);
                    } else b.across(c, axis, start, @max(0, inner - @max(0, b.style.scrollbar)), .stretch);
                }
            },
            else => unreachable,
        }
    }

    /// A stack's children along its own axis: fixed ones keep their size, fills share what is
    /// left by weight, and with no fill, `justify` places the run.
    fn along(b: Box, i: Index, axis: Axis, start: f32, inner: f32) void {
        const g = b.gap(i);
        var fixed: f32 = 0;
        var weights: f32 = 0;
        var k: u32 = 0;
        var it = b.visibleChildren(i);
        while (it.next()) |c| : (k += 1) {
            switch (b.spec(c, axis)) {
                .fill => |w| weights += w,
                else => fixed += b.size(c, axis),
            }
        }
        if (k == 0) return;
        const gaps = g * @as(f32, @floatFromInt(k - 1));
        const left = @max(0, inner - fixed - gaps);

        var offset: f32 = 0;
        var between = g;
        if (weights == 0) switch (b.node(i).justify) {
            .start => {},
            .center => offset = left / 2,
            .end => offset = left,
            .between => if (k > 1) {
                between = g + left / @as(f32, @floatFromInt(k - 1));
            },
        };
        var at = start + offset;
        it = b.visibleChildren(i);
        while (it.next()) |c| {
            switch (b.spec(c, axis)) {
                .fill => |w| b.setSize(c, axis, b.clamped(c, axis, left * w / weights)),
                else => {},
            }
            b.setPos(c, axis, at);
            at += b.size(c, axis) + between;
        }
    }

    /// One child across its container: its points, the whole extent when it fills or the
    /// container stretches, else what it measured, placed by `alignment`.
    fn across(b: Box, c: Index, axis: Axis, start: f32, inner: f32, alignment: tree.Align) void {
        const whole = switch (b.spec(c, axis)) {
            .points => false,
            .fill => true,
            .fit => alignment == .stretch or b.leaves[c].across,
        };
        if (whole) b.setSize(c, axis, b.clamped(c, axis, inner));
        const s = b.size(c, axis);
        b.setPos(c, axis, start + switch (alignment) {
            .start, .stretch => 0,
            .center => (inner - s) / 2,
            .end => inner - s,
        });
    }

    /// A child of an overlay, or the root in the viewport: at its anchor along this axis, then
    /// moved by its offset.
    fn anchored(b: Box, c: Index, axis: Axis, start: f32, inner: f32) void {
        const n = b.node(c);
        const where: tree.Align = if (n.anchor) |a| anchorAlong(a, axis) else .start;
        b.across(c, axis, start, inner, where);
        b.setPos(c, axis, b.pos(c, axis) + if (axis == .horizontal) n.offset.x else n.offset.y);
    }

    /// A grid's children in rows of `columns`: each column as wide as its widest child (or an
    /// equal share when the grid stretches), each row as tall as its tallest, a child placed in
    /// its cell by `align`.
    fn grid(b: Box, i: Index, axis: Axis, start: f32, inner: f32) void {
        const n = b.node(i);
        const cols: u32 = @max(1, n.columns);
        const g = b.gap(i);
        var lines: [max_grid_lines]f32 = @splat(0);
        var used: u32 = 0;
        var k: u32 = 0;
        var it = b.visibleChildren(i);
        while (it.next()) |c| : (k += 1) {
            const line = gridLine(k, cols, axis);
            if (line >= max_grid_lines) continue;
            lines[line] = @max(lines[line], b.size(c, axis));
            used = @max(used, line + 1);
        }
        if (used == 0) return;
        if (n.@"align" == .stretch and axis == .horizontal) {
            const share = @max(0, (inner - g * @as(f32, @floatFromInt(used - 1))) / @as(f32, @floatFromInt(used)));
            for (lines[0..used]) |*l| l.* = share;
        }
        var starts: [max_grid_lines]f32 = undefined;
        var at = start;
        for (lines[0..used], 0..) |l, line| {
            starts[line] = at;
            at += l + g;
        }
        k = 0;
        it = b.visibleChildren(i);
        while (it.next()) |c| : (k += 1) {
            const line = gridLine(k, cols, axis);
            if (line >= max_grid_lines) continue;
            b.across(c, axis, starts[line], lines[line], n.@"align");
        }
    }
};

/// The most columns or rows a grid lays out; a child past them is not placed. Columns are
/// bounded by `asset.ui_layout.max_columns`, and rows by the node count.
const max_grid_lines = 512;

/// Which column (`horizontal`) or row (`vertical`) child `k` of a grid is in.
fn gridLine(k: u32, cols: u32, axis: Axis) u32 {
    return if (axis == .horizontal) k % cols else k / cols;
}

fn anchorAlong(a: tree.Anchor, axis: Axis) tree.Align {
    return switch (axis) {
        .horizontal => switch (a) {
            .top_left, .left, .bottom_left => .start,
            .top, .center, .bottom => .center,
            .top_right, .right, .bottom_right => .end,
        },
        .vertical => switch (a) {
            .top_left, .top, .top_right => .start,
            .left, .center, .right => .center,
            .bottom_left, .bottom, .bottom_right => .end,
        },
    };
}

const VisibleChildren = struct {
    b: Box,
    it: tree.Children,

    fn next(self: *VisibleChildren) ?Index {
        while (self.it.next()) |c| if (self.b.out[c].visible) return c;
        return null;
    }
};

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;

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

/// Lays `nodes` out in a 400 by 300 viewport, every leaf asking for 40 by 20 unless `leaves`
/// says otherwise.
fn run(nodes: []Node, root: Index, leaves_in: ?[]const Leaf, out: []Placed) void {
    tree.link(nodes);
    var leaves: [32]Leaf = @splat(.{ .natural = .init(40, 20) });
    if (leaves_in) |l| @memcpy(leaves[0..l.len], l);
    const l: tree.Layout = .{ .nodes = nodes, .root = root };
    place(&l, leaves[0..nodes.len], testStyle(), .init(0, 0, 400, 300), out);
}

fn expectRect(want: Rect, got: Placed) !void {
    try testing.expectEqual(want, got.rect);
}

test "a fit stack is its children's size plus padding and gaps, placed at the viewport's corner" {
    var nodes = [_]Node{
        .{ .name = "panel", .kind = .stack, .padding = 10, .gap = 5 },
        .{ .name = "a", .kind = .label, .parent = 0 },
        .{ .name = "b", .kind = .button, .parent = 0, .width = .{ .points = 60 } },
    };
    var out: [3]Placed = undefined;
    run(&nodes, 0, null, &out);
    // 60 wide at most, two rows of 20 and one gap of 5, plus 10 each side.
    try expectRect(.init(0, 0, 80, 65), out[0]);
    try expectRect(.init(10, 10, 40, 20), out[1]);
    try expectRect(.init(10, 35, 60, 20), out[2]);
}

test "fill shares what is left along a stack by weight" {
    var nodes = [_]Node{
        .{ .name = "row", .kind = .stack, .axis = .horizontal, .width = .{ .points = 300 }, .padding = 0, .gap = 10 },
        .{ .name = "fixed", .kind = .button, .parent = 0 },
        .{ .name = "one", .kind = .spacer, .parent = 0, .width = .{ .fill = 1 } },
        .{ .name = "two", .kind = .spacer, .parent = 0, .width = .{ .fill = 2 } },
    };
    var out: [4]Placed = undefined;
    run(&nodes, 0, null, &out);
    // 300 - 40 - 2 gaps of 10 = 240 left: 80 and 160.
    try expectRect(.init(0, 0, 40, 20), out[1]);
    try expectRect(.init(50, 0, 80, 20), out[2]);
    try expectRect(.init(140, 0, 160, 20), out[3]);
    // Across, a fit row is its tallest child.
    try testing.expectEqual(@as(f32, 20), out[0].rect.h);
}

test "align places across a stack, and stretch takes its whole width" {
    var nodes = [_]Node{
        .{ .name = "col", .kind = .stack, .width = .{ .points = 100 }, .padding = 0, .gap = 0, .@"align" = .center },
        .{ .name = "a", .kind = .label, .parent = 0 },
        .{ .name = "end", .kind = .stack, .parent = 0, .width = .{ .points = 100 }, .padding = 0, .@"align" = .end },
        .{ .name = "b", .kind = .label, .parent = 2 },
        .{ .name = "wide", .kind = .stack, .parent = 0, .width = .{ .points = 100 }, .padding = 0, .@"align" = .stretch },
        .{ .name = "c", .kind = .label, .parent = 4 },
    };
    var out: [6]Placed = undefined;
    run(&nodes, 0, null, &out);
    try expectRect(.init(30, 0, 40, 20), out[1]);
    try expectRect(.init(60, 20, 40, 20), out[3]);
    try expectRect(.init(0, 40, 100, 20), out[5]);
}

test "justify places the run along a stack, between spreading the gaps" {
    inline for (.{ .{ .center, 100 }, .{ .end, 200 } }) |case| {
        var nodes = [_]Node{
            .{ .name = "row", .kind = .stack, .axis = .horizontal, .width = .{ .points = 300 }, .padding = 0, .gap = 10, .justify = case[0] },
            .{ .name = "a", .kind = .label, .parent = 0 },
            .{ .name = "b", .kind = .label, .parent = 0 },
        };
        var out: [3]Placed = undefined;
        run(&nodes, 0, null, &out);
        // 300 - 90 = 210 left; centred 105 in, at the end 210 in.
        try testing.expectEqual(@as(f32, if (case[1] == 100) 105 else 210), out[1].rect.x);
    }
    var nodes = [_]Node{
        .{ .name = "row", .kind = .stack, .axis = .horizontal, .width = .{ .points = 300 }, .padding = 0, .gap = 10, .justify = .between },
        .{ .name = "a", .kind = .label, .parent = 0 },
        .{ .name = "b", .kind = .label, .parent = 0 },
        .{ .name = "c", .kind = .label, .parent = 0 },
    };
    var out: [4]Placed = undefined;
    run(&nodes, 0, null, &out);
    // 300 - 120 - 20 = 160 left, shared between two gaps: each 10 + 80.
    try testing.expectEqual(@as(f32, 0), out[1].rect.x);
    try testing.expectEqual(@as(f32, 130), out[2].rect.x);
    try testing.expectEqual(@as(f32, 260), out[3].rect.x);
}

test "a grid's columns are their widest child, or equal when it stretches" {
    var leaves = [_]Leaf{ .{}, .{ .natural = .init(30, 20) }, .{ .natural = .init(50, 10) }, .{ .natural = .init(20, 20) }, .{ .natural = .init(40, 30) }, .{ .natural = .init(10, 10) } };
    var nodes = [_]Node{
        .{ .name = "grid", .kind = .grid, .columns = 2, .padding = 0, .gap = 4 },
        .{ .name = "a", .kind = .label, .parent = 0 },
        .{ .name = "b", .kind = .label, .parent = 0 },
        .{ .name = "c", .kind = .label, .parent = 0 },
        .{ .name = "d", .kind = .label, .parent = 0 },
        .{ .name = "e", .kind = .label, .parent = 0 },
    };
    var out: [6]Placed = undefined;
    run(&nodes, 0, &leaves, &out);
    // Columns 30 and 50, rows 20, 30 and 10, gaps 4.
    try expectRect(.init(0, 0, 84, 68), out[0]);
    try expectRect(.init(0, 0, 30, 20), out[1]);
    try expectRect(.init(34, 0, 50, 10), out[2]);
    try expectRect(.init(0, 24, 20, 20), out[3]);
    try expectRect(.init(34, 24, 40, 30), out[4]);
    try expectRect(.init(0, 58, 10, 10), out[5]);

    nodes[0].width = .{ .points = 204 };
    nodes[0].@"align" = .stretch;
    run(&nodes, 0, &leaves, &out);
    // Two equal columns of 100 either side of the gap, each child stretched to its cell.
    try expectRect(.init(104, 0, 100, 20), out[2]);
    try expectRect(.init(0, 58, 100, 10), out[5]);
}

test "an overlay's children sit at their anchors, moved by their offsets" {
    var nodes = [_]Node{
        .{ .name = "screen", .kind = .overlay, .width = .{ .fill = 1 }, .height = .{ .fill = 1 }, .padding = 0 },
        .{ .name = "center", .kind = .label, .parent = 0, .anchor = .center },
        .{ .name = "bottom", .kind = .label, .parent = 0, .anchor = .bottom, .offset = .init(0, -40) },
        .{ .name = "corner", .kind = .label, .parent = 0, .anchor = .top_right, .offset = .init(-5, 5) },
        .{ .name = "free", .kind = .label, .parent = 0 },
        .{ .name = "cover", .kind = .spacer, .parent = 0, .width = .{ .fill = 1 }, .height = .{ .fill = 1 } },
    };
    var out: [6]Placed = undefined;
    run(&nodes, 0, null, &out);
    try expectRect(.init(0, 0, 400, 300), out[0]);
    try expectRect(.init(180, 140, 40, 20), out[1]);
    try expectRect(.init(180, 240, 40, 20), out[2]);
    try expectRect(.init(355, 5, 40, 20), out[3]);
    try expectRect(.init(0, 0, 40, 20), out[4]);
    try expectRect(.init(0, 0, 400, 300), out[5]);
}

test "an anchored root sits in the viewport, and min and max bound a width" {
    var nodes = [_]Node{
        .{ .name = "panel", .kind = .stack, .anchor = .bottom_right, .padding = 0, .min_width = 120 },
        .{ .name = "a", .kind = .label, .parent = 0, .width = .{ .fill = 1 }, .max_width = 90 },
    };
    var out: [2]Placed = undefined;
    run(&nodes, 0, null, &out);
    try expectRect(.init(280, 280, 120, 20), out[0]);
    try expectRect(.init(280, 280, 90, 20), out[1]);
}

test "a paragraph measures its height at the width it is placed at" {
    // "aaaa bbbb cccc" is 14 cells of 8, 112 unwrapped, plus padding.
    var leaves = [_]Leaf{ .{}, .{ .natural = .init(120, 20), .wrap = "aaaa bbbb cccc" }, .{} };
    var nodes = [_]Node{
        .{ .name = "col", .kind = .stack, .width = .{ .points = 108 }, .padding = 0, .gap = 0, .@"align" = .stretch },
        .{ .name = "text", .kind = .paragraph, .parent = 0 },
        .{ .name = "after", .kind = .label, .parent = 0 },
    };
    var out: [3]Placed = undefined;
    run(&nodes, 0, &leaves, &out);
    // 100 wide inside the style's padding fits "aaaa bbbb" (72) and not the rest: two lines,
    // plus padding top and bottom.
    const style = testStyle();
    const two = style.font.measureIn("aaaa bbbb cccc", 1, .{ .width = 100 }).y;
    try testing.expect(two > style.font.measure("aaaa", 1).y);
    try testing.expectEqual(@max(style.line_height, two + 8), out[1].rect.h);
    try testing.expectEqual(out[1].rect.h, out[2].rect.y);
}

test "a repeat lays its one child out count times, a hidden node takes no room" {
    const l: Leaf = .{ .natural = .init(40, 20) };
    var leaves = [_]Leaf{ l, .{ .count = 3 }, l, .{ .natural = l.natural, .visible = false }, l };
    var nodes = [_]Node{
        .{ .name = "col", .kind = .stack, .padding = 0, .gap = 6 },
        .{ .name = "rows", .kind = .repeat, .parent = 0, .gap = 2 },
        .{ .name = "row", .kind = .button, .parent = 1 },
        .{ .name = "hidden", .kind = .label, .parent = 0 },
        .{ .name = "last", .kind = .label, .parent = 0 },
    };
    var out: [5]Placed = undefined;
    run(&nodes, 0, &leaves, &out);
    // Three rows of 20 and two gaps of 2.
    try expectRect(.init(0, 0, 40, 64), out[1]);
    try testing.expectEqual(Vec2.init(0, 22), out[1].stride);
    try expectRect(.init(0, 0, 40, 20), out[2]);
    try testing.expect(!out[3].visible);
    // No room and no gap for the hidden label.
    try testing.expectEqual(@as(f32, 70), out[4].rect.y);
    try testing.expectEqual(@as(f32, 90), out[0].rect.h);
}

test "a leaf that asks to span its container does, and a scroll's child is as tall as it measures" {
    var leaves = [_]Leaf{ .{}, .{ .natural = .init(0, 5), .across = true }, .{}, .{}, .{ .natural = .init(40, 500) } };
    var nodes = [_]Node{
        .{ .name = "col", .kind = .stack, .width = .{ .points = 200 }, .padding = 0, .gap = 0 },
        .{ .name = "line", .kind = .separator, .parent = 0 },
        .{ .name = "list", .kind = .scroll, .parent = 0, .height = .{ .points = 100 }, .padding = 0, .width = .{ .fill = 1 } },
        .{ .name = "inner", .kind = .stack, .parent = 2, .padding = 0 },
        .{ .name = "tall", .kind = .label, .parent = 3 },
    };
    var out: [5]Placed = undefined;
    run(&nodes, 0, &leaves, &out);
    try expectRect(.init(0, 0, 200, 5), out[1]);
    try expectRect(.init(0, 5, 200, 100), out[2]);
    // The style's bar is 12 wide.
    try expectRect(.init(0, 5, 188, 500), out[3]);
}
