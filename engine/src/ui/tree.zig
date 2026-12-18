//! A screen's layout as the kernel holds it: a plain value, a node array and its strings
//! (ADR-0096, `docs/design/game-ui.md` §9.3).
//!
//! **What it is not:** a record. `asset` and `data` never reach the kernel; `app` reads a
//! `foundry:ui_layout` into this, exactly as a theme becomes `ui.Style`. Code may build one too,
//! for a part of a screen, and the box layout and the screen runner (`box.zig`, `Screen`) take
//! nothing else.
//!
//! **Nodes are in description order,** parents before their children, and each knows its parent,
//! first child and next sibling, so a pass walks the tree with no allocation and in the order the
//! layout was written, which is the focus order (§5).
//!
//! **No string here is display text the kernel chose** (I5): a `Text` is the layout's literal or
//! the name of a binding the game fills.

const std = @import("std");
const core = @import("core");

const Vec2 = core.math.Vec2;
const popup = @import("popup.zig");
const layout = @import("layout.zig");
const style = @import("style.zig");
const Id = @import("id.zig").Id;

/// A node's index in `Layout.nodes`.
pub const Index = u16;

pub const Kind = enum {
    stack,
    grid,
    overlay,
    scroll,
    repeat,
    label,
    paragraph,
    image,
    icon,
    spacer,
    separator,
    button,
    checkbox,
    slider,
    dropdown,
    radio_group,
    stepper,
    progress,
    image_button,
    text_field,
    text_area,

    pub fn isContainer(self: Kind) bool {
        return switch (self) {
            .stack, .grid, .overlay, .scroll, .repeat => true,
            else => false,
        };
    }
};

/// One axis's size: as big as the content (`fit`), a number of points, or a share of what is
/// left by weight.
pub const Size = union(enum) {
    fit,
    points: f32,
    fill: f32,
};

pub const Align = enum { start, center, end, stretch };
pub const Justify = enum { start, center, end, between };
pub const Anchor = enum { top_left, top, top_right, left, center, right, bottom_left, bottom, bottom_right };
/// Which of the style's or skin's colours a label or paragraph is written in.
pub const Tone = enum { text, dim, accent, positive, negative, warning };

/// A text field: none, the layout's own words, or the name of a binding the game fills.
pub const Text = union(enum) {
    none,
    literal: []const u8,
    binding: []const u8,
};

pub const Node = struct {
    name: []const u8,
    kind: Kind,
    parent: ?Index = null,
    first_child: ?Index = null,
    next_sibling: ?Index = null,
    child_count: u16 = 0,

    axis: layout.Axis = .vertical,
    columns: u16 = 1,
    width: Size = .fit,
    height: Size = .fit,
    min_width: f32 = 0,
    max_width: f32 = std.math.inf(f32),
    /// Absent, the style's own padding and spacing, which the box layout reads (Step 8).
    padding: ?f32 = null,
    gap: ?f32 = null,
    @"align": Align = .start,
    justify: Justify = .start,
    anchor: ?Anchor = null,
    offset: Vec2 = .zero,
    visible: bool = true,
    enabled: bool = true,

    text: Text = .none,
    tooltip: Text = .none,
    /// Where text sits in a label, paragraph or button.
    text_align: style.Alignment = .left,
    tone: Tone = .text,
    image: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    scale: f32 = 1,
    min: f32 = 0,
    max: f32 = 1,
    /// Zero is continuous.
    step: f32 = 0,
    rows: u16 = 3,
};

pub const Layout = struct {
    nodes: []const Node,
    root: Index,
    /// What the screen's widget ids descend from: `Id.ofContent` of the record's content ID
    /// for a resolved layout, any seed for one code builds.
    seed: Id = .root,
    /// The node focused when the screen opens.
    focus: ?Index = null,
    enter: popup.Enter = .none,
    /// Words its builder could not find (a layout's `#key` missing from every table), already
    /// spelled into the nodes as literals. A screen's report counts them as missing, beside
    /// its bindings, so a game's check covers both.
    unresolved: u32 = 0,

    /// The node named `name`, or null.
    pub fn find(self: *const Layout, name: []const u8) ?Index {
        for (self.nodes, 0..) |n, i| if (std.mem.eql(u8, n.name, name)) return @intCast(i);
        return null;
    }

    /// Node `i`'s children, in description order.
    pub fn children(self: *const Layout, i: Index) Children {
        return .{ .nodes = self.nodes, .cursor = self.nodes[i].first_child };
    }
};

pub const Children = struct {
    nodes: []const Node,
    cursor: ?Index,

    pub fn next(self: *Children) ?Index {
        const at = self.cursor orelse return null;
        self.cursor = self.nodes[at].next_sibling;
        return at;
    }
};

/// Fills each node's `first_child`, `next_sibling` and `child_count` from its `parent`, so a
/// layout built from parents alone can be walked. Parents must come before their children,
/// which `asset.ui_layout.check` has already held a record to.
pub fn link(nodes: []Node) void {
    for (nodes) |*n| {
        n.first_child = null;
        n.next_sibling = null;
        n.child_count = 0;
    }
    // Backwards, so each child is pushed on the front and siblings end up in list order.
    var i = nodes.len;
    while (i > 0) {
        i -= 1;
        const p = nodes[i].parent orelse continue;
        nodes[i].next_sibling = nodes[p].first_child;
        nodes[p].first_child = @intCast(i);
        nodes[p].child_count += 1;
    }
}

const testing = std.testing;

test "linking from parents walks children in description order" {
    var nodes = [_]Node{
        .{ .name = "panel", .kind = .stack },
        .{ .name = "a", .kind = .label, .parent = 0 },
        .{ .name = "inner", .kind = .overlay, .parent = 0 },
        .{ .name = "b", .kind = .label, .parent = 2 },
        .{ .name = "c", .kind = .button, .parent = 0 },
    };
    link(&nodes);
    const l: Layout = .{ .nodes = &nodes, .root = 0 };
    var it = l.children(0);
    try testing.expectEqual(@as(?Index, 1), it.next());
    try testing.expectEqual(@as(?Index, 2), it.next());
    try testing.expectEqual(@as(?Index, 4), it.next());
    try testing.expectEqual(@as(?Index, null), it.next());
    try testing.expectEqual(@as(u16, 3), nodes[0].child_count);
    try testing.expectEqual(@as(u16, 1), nodes[2].child_count);
    try testing.expectEqual(@as(?Index, 4), l.find("c"));
    try testing.expectEqual(@as(?Index, null), l.find("d"));
}
