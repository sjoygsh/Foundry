//! A `foundry:ui_layout` record, resolved into the plain `ui.Layout` the kernel runs (ADR-0096
//! decision 2, `docs/design/game-ui.md` §9.3).
//!
//! **Checked again here,** by the same `asset.ui_layout.check` `fpack` ran, because a record may
//! come from a mod's package that no compiler of ours has seen.
//!
//! **A layout that cannot be used is one warning and null:** its screen draws nothing, and the
//! game, told so, may show the error itself. Never a failed frame, the theme's rule (ADR-0041
//! decision 3).
//!
//! **Resolve again whenever content changes.** `Held` keeps one layout for a content generation
//! and resolves it again when the generation moves, which is how a reload re-lays a running
//! screen; a reload that breaks it warns once and draws nothing until the next.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const ui = @import("ui");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const schema = asset.ui_layout;

/// A layout resolved: the kernel's value, and the arena its nodes and strings live in.
pub const Layout = struct {
    layout: ui.Layout,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *Layout) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// Resolves layout `id` against the content loaded now, or returns null and adds exactly one
/// warning to `diags`, naming the layout and the first thing wrong with it.
pub fn resolve(gpa: Allocator, store: *const data.Store, id: ContentId, diags: *data.Diagnostics) Allocator.Error!?Layout {
    var why_buf: [192]u8 = undefined;
    var why: []const u8 = "";
    var label: []const u8 = "";
    return build(gpa, store, id, &why, &why_buf, &label) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            if (label.len != 0) {
                try diags.addFmt(gpa, .warning, .whole("<ui layout>"), 0, "", "ui layout '{s}' {s}; its screen draws nothing", .{ label, why });
            } else {
                try diags.addFmt(gpa, .warning, .whole("<ui layout>"), 0, "", "ui layout {f} {s}; its screen draws nothing", .{ id, why });
            }
            return null;
        },
    };
}

fn build(
    gpa: Allocator,
    store: *const data.Store,
    id: ContentId,
    why: *[]const u8,
    why_buf: []u8,
    label: *[]const u8,
) (error{Refused} || Allocator.Error)!Layout {
    const record = store.lookup(id) orelse {
        why.* = "is not loaded";
        return error.Refused;
    };
    label.* = record.name;
    if (!record.schema.id.eql(schema.ui_layout.id)) {
        why.* = "is not a foundry:ui_layout record";
        return error.Refused;
    }
    var fault: schema.Fault = .{};
    schema.check(record.fields, &fault) catch |err| {
        why.* = schema.describeAt(err, fault, why_buf);
        return error.Refused;
    };
    // Checked whole above, so what follows reads a record known to be sound; an error past this
    // point would be the checker and the reader disagreeing, and is refused all the same.
    const head = schema.header(record.fields) catch |err| {
        why.* = schema.describe(err);
        return error.Refused;
    };

    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const nodes = try a.alloc(ui.LayoutNode, head.nodes.len);
    for (nodes, 0..) |*out, i| {
        const n = schema.node(head.nodes, @intCast(i), &fault) catch |err| {
            why.* = schema.describeAt(err, fault, why_buf);
            return error.Refused;
        };
        out.* = try nodeOf(a, n);
        if (n.parent) |p| out.parent = indexIn(nodes[0..i], p);
    }
    ui.tree.link(nodes);

    return .{
        .layout = .{
            .nodes = nodes,
            .root = indexIn(nodes, head.root).?,
            // Its widgets' ids descend from the record's ID and their names (§9.5).
            .seed = ui.Id.ofContent(id),
            .focus = if (head.focus) |f| indexIn(nodes, f) else null,
            .enter = switch (head.enter) {
                .none => .none,
                .fade => .fade,
                .slide_up => .slide_up,
            },
        },
        .arena = arena,
    };
}

fn indexIn(nodes: []const ui.LayoutNode, name: []const u8) ?ui.tree.Index {
    for (nodes, 0..) |n, i| if (std.mem.eql(u8, n.name, name)) return @intCast(i);
    return null;
}

comptime {
    // The record's kinds and the kernel's are one list, mapped by name.
    const a = std.enums.values(schema.Kind);
    const b = std.enums.values(ui.LayoutKind);
    if (a.len != b.len) @compileError("asset.ui_layout.Kind and ui.LayoutKind differ");
    for (a, b) |x, y| if (!std.mem.eql(u8, @tagName(x), @tagName(y))) @compileError("asset.ui_layout.Kind and ui.LayoutKind differ");
}

fn nodeOf(a: Allocator, n: schema.Node) Allocator.Error!ui.LayoutNode {
    const kind: ui.LayoutKind = @enumFromInt(@intFromEnum(n.kind));
    var out: ui.LayoutNode = .{
        .name = try a.dupe(u8, n.name),
        .kind = kind,
        .columns = if (n.columns) |c| @intCast(c) else 1,
        .width = sizeOf(n.width, n.fill == .width or n.fill == .both, n.weight),
        .height = sizeOf(n.height, n.fill == .height or n.fill == .both, n.weight),
        .min_width = n.min_width orelse 0,
        .max_width = n.max_width orelse std.math.inf(f32),
        .padding = n.padding,
        .gap = n.gap,
        .justify = if (n.justify) |j| @enumFromInt(@intFromEnum(j)) else .start,
        .anchor = if (n.anchor) |an| @enumFromInt(@intFromEnum(an)) else null,
        .offset = .init(n.offset_x, n.offset_y),
        .visible = n.visible,
        .enabled = n.enabled,
        .text = try textOf(a, n.text),
        .tooltip = try textOf(a, n.tooltip),
        .image = if (n.image) |s| try a.dupe(u8, s) else null,
        .icon = if (n.icon) |s| try a.dupe(u8, s) else null,
        .scale = n.scale orelse 1,
        .min = n.min orelse 0,
        .max = n.max orelse 1,
        .step = n.step orelse 0,
        .rows = if (n.rows) |r| @intCast(r) else 3,
        .tone = @enumFromInt(@intFromEnum(n.tone)),
    };
    if (n.axis) |axis| out.axis = switch (axis) {
        .vertical => .vertical,
        .horizontal => .horizontal,
    };
    // One word, two meanings: a container's cross axis, or where a text sits.
    if (n.@"align") |al| switch (kind) {
        .label, .paragraph, .button => out.text_align = switch (al) {
            .start => .left,
            .center => .center,
            .end => .right,
            // Refused by the checker for a text.
            .stretch => .left,
        },
        else => out.@"align" = @enumFromInt(@intFromEnum(al)),
    };
    return out;
}

comptime {
    for (.{ .{ schema.Align, ui.tree.Align }, .{ schema.Justify, ui.tree.Justify }, .{ schema.Anchor, ui.tree.Anchor }, .{ schema.Tone, ui.tree.Tone } }) |pair| {
        const a = std.enums.values(pair[0]);
        const b = std.enums.values(pair[1]);
        if (a.len != b.len) @compileError("a layout word list differs from the kernel's");
        for (a, b) |x, y| if (!std.mem.eql(u8, @tagName(x), @tagName(y))) @compileError("a layout word list differs from the kernel's");
    }
}

fn sizeOf(points: ?f32, fill: bool, weight: f32) ui.LayoutSize {
    if (points) |p| return .{ .points = p };
    if (fill) return .{ .fill = weight };
    return .fit;
}

fn textOf(a: Allocator, text: schema.Text) Allocator.Error!ui.LayoutText {
    return switch (text) {
        .none => .none,
        .literal => |s| .{ .literal = try a.dupe(u8, s) },
        .binding => |s| .{ .binding = try a.dupe(u8, s) },
    };
}

/// One layout kept for a content generation, resolved again when the generation moves.
pub const Held = struct {
    id: ContentId,
    generation: ?u64 = null,
    resolved: ?Layout = null,

    pub fn init(id: ContentId) Held {
        return .{ .id = id };
    }

    pub fn deinit(self: *Held) void {
        if (self.resolved) |*r| r.deinit();
        self.* = undefined;
    }

    /// The layout for content generation `generation`, resolved on first use and again when it
    /// differs from the last; null, with one warning per generation, when it cannot be used.
    pub fn get(self: *Held, gpa: Allocator, store: *const data.Store, generation: u64, diags: *data.Diagnostics) Allocator.Error!?*const ui.Layout {
        if (self.generation == null or self.generation.? != generation) {
            const next = try resolve(gpa, store, self.id, diags);
            if (self.resolved) |*r| r.deinit();
            self.resolved = next;
            self.generation = generation;
        }
        return if (self.resolved) |*r| &r.layout else null;
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

/// One package compiled from `.fdt` text into a store, as a load would add it.
const Loaded = struct {
    registry: data.Registry,
    diags: data.Diagnostics,
    store: data.Store,
    bytes: std.ArrayList(u8) = .empty,

    fn init(self: *Loaded, source: []const u8) !void {
        const gpa = testing.allocator;
        self.* = .{ .registry = .init(gpa, .default), .diags = .init(gpa, .default), .store = .init(gpa, .default) };
        try schema.registerAll(gpa, &self.registry);
        var doc = try data.parser.parse(gpa, "layouts.fdt", source, .{ .namespace = "t" }, &self.diags);
        defer doc.deinit(gpa);
        var package = try data.check.Package.init(gpa, "t:content", 1, .default);
        defer package.deinit(gpa);
        try package.addDocument(gpa, &doc, &self.registry, &self.diags);
        try data.fpk.write(gpa, &package, &self.registry, &self.bytes);
        _ = try self.store.add(gpa, "t:content", self.bytes.items, &self.registry, &self.diags);
    }

    fn deinit(self: *Loaded) void {
        const gpa = testing.allocator;
        self.store.deinit(gpa);
        self.bytes.deinit(gpa);
        self.diags.deinit(gpa);
        self.registry.deinit(gpa);
    }
};

const good =
    \\foundry:ui_layout t:options {
    \\    root "panel" focus "volume" enter "fade"
    \\    nodes [
    \\        { name "panel" kind "stack" anchor "center" width 460 padding 18 gap 6 align "stretch" justify "center" }
    \\        { name "heading" parent "panel" kind "label" text "@options" scale 2 align "center" tone "accent" }
    \\        { name "volume" parent "panel" kind "slider" text "@master_volume" tooltip "Loudness" min 0 max 1 step 0.05 fill "width" weight 2 }
    \\        { name "back" parent "panel" kind "button" text "@back" width 160 visible false }
    \\    ]
    \\}
;

test "a layout resolves into the kernel's value, every field mapped" {
    var l: Loaded = undefined;
    try l.init(good);
    defer l.deinit();
    var resolved = (try resolve(testing.allocator, &l.store, .fromString("t:options"), &l.diags)).?;
    defer resolved.deinit();
    const layout = &resolved.layout;

    try testing.expectEqual(@as(usize, 4), layout.nodes.len);
    try testing.expectEqual(@as(ui.tree.Index, 0), layout.root);
    try testing.expectEqual(@as(?ui.tree.Index, 2), layout.focus);
    try testing.expectEqual(ui.popup.Enter.fade, layout.enter);
    try testing.expectEqual(ui.Id.ofContent(.fromString("t:options")), layout.seed);

    const panel = layout.nodes[0];
    try testing.expectEqual(ui.LayoutKind.stack, panel.kind);
    try testing.expectEqual(ui.tree.Anchor.center, panel.anchor.?);
    try testing.expectEqual(ui.LayoutSize{ .points = 460 }, panel.width);
    try testing.expectEqual(ui.LayoutSize.fit, panel.height);
    try testing.expectEqual(@as(?f32, 18), panel.padding);
    try testing.expectEqual(ui.tree.Align.stretch, panel.@"align");
    try testing.expectEqual(ui.tree.Justify.center, panel.justify);
    try testing.expectEqual(@as(u16, 3), panel.child_count);

    const heading = layout.nodes[1];
    try testing.expectEqual(@as(?ui.tree.Index, 0), heading.parent);
    try testing.expectEqualStrings("options", heading.text.binding);
    try testing.expectEqual(ui.TextAlignment.center, heading.text_align);
    try testing.expectEqual(@as(f32, 2), heading.scale);
    try testing.expectEqual(ui.tree.Tone.accent, heading.tone);
    try testing.expectEqual(@as(?ui.tree.Index, 2), heading.next_sibling);

    const volume = layout.nodes[2];
    try testing.expectEqual(ui.LayoutSize{ .fill = 2 }, volume.width);
    try testing.expectEqualStrings("Loudness", volume.tooltip.literal);
    try testing.expectEqual(@as(f32, 0.05), volume.step);

    const back = layout.nodes[3];
    try testing.expect(!back.visible);
    try testing.expectEqual(@as(?ui.tree.Index, null), back.next_sibling);
    try testing.expectEqual(@as(u32, 0), l.diags.items.items.len);
}

test "a layout that is wrong, missing or of another kind warns once and resolves to nothing" {
    var l: Loaded = undefined;
    try l.init(
        \\foundry:ui_layout t:bad { root "panel" nodes [ { name "panel" kind "stack" } { name "x" parent "panel" kind "button" padding 4 } ] }
    );
    defer l.deinit();
    try testing.expectEqual(@as(?Layout, null), try resolve(testing.allocator, &l.store, .fromString("t:bad"), &l.diags));
    try testing.expectEqual(@as(?Layout, null), try resolve(testing.allocator, &l.store, .fromString("t:absent"), &l.diags));
    try testing.expectEqual(@as(usize, 2), l.diags.items.items.len);
    try testing.expect(std.mem.indexOf(u8, l.diags.items.items[0].message, "ui layout 't:bad' has a field on a node whose kind takes none (node 'x', field 'padding')") != null);
    try testing.expect(std.mem.indexOf(u8, l.diags.items.items[1].message, "is not loaded") != null);
}

test "held, a layout resolves once a generation and again when content changes" {
    var first: Loaded = undefined;
    try first.init(good);
    defer first.deinit();
    var second: Loaded = undefined;
    // The same record overridden: the rows reordered and one renamed.
    try second.init(
        \\foundry:ui_layout t:options { root "panel" nodes [ { name "panel" kind "stack" } { name "quit" parent "panel" kind "button" } { name "volume" parent "panel" kind "slider" } ] }
    );
    defer second.deinit();

    var held: Held = .init(.fromString("t:options"));
    defer held.deinit();
    const a = (try held.get(testing.allocator, &first.store, 1, &first.diags)).?;
    try testing.expectEqual(@as(usize, 4), a.nodes.len);
    // Same generation: the same value, not resolved again.
    try testing.expectEqual(a, (try held.get(testing.allocator, &first.store, 1, &first.diags)).?);
    const b = (try held.get(testing.allocator, &second.store, 2, &second.diags)).?;
    try testing.expectEqual(@as(usize, 3), b.nodes.len);
    try testing.expectEqualStrings("quit", b.nodes[1].name);
    // A generation whose record is gone draws nothing, and warns once.
    var empty: Loaded = undefined;
    try empty.init("");
    defer empty.deinit();
    try testing.expectEqual(@as(?*const ui.Layout, null), try held.get(testing.allocator, &empty.store, 3, &empty.diags));
    try testing.expectEqual(@as(?*const ui.Layout, null), try held.get(testing.allocator, &empty.store, 3, &empty.diags));
    try testing.expectEqual(@as(usize, 1), empty.diags.items.items.len);
}

/// Each refusal of `game-ui.md` §9.2, as a mod could write it, and the phrase that names it.
const refusals = [_]struct { nodes: []const u8, head: []const u8 = "root \"panel\"", says: []const u8 }{
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"panel\" parent \"panel\" kind \"label\" }", .says = "names two nodes alike (node 'panel')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"\" parent \"panel\" kind \"label\" }", .says = "has a node with an empty name" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"b\" kind \"label\" } { name \"b\" parent \"panel\" kind \"stack\" }", .says = "has a node whose parent is defined after it (node 'a', field 'parent')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"gone\" kind \"label\" }", .says = "has a node whose parent is no node (node 'a', field 'parent')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"window\" }", .says = "has a node whose kind is not one a layout knows (node 'a', field 'kind')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"button\" gap 2 }", .says = "has a field on a node whose kind takes none (node 'a', field 'gap')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"label\" } { name \"b\" parent \"a\" kind \"label\" }", .says = "has a child under a node that holds none (node 'b', field 'parent')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"s\" parent \"panel\" kind \"scroll\" }", .says = "has a scroll or repeat without exactly one child (node 's')" },
    .{ .head = "root \"nothing\"", .nodes = "{ name \"panel\" kind \"stack\" }", .says = "has a root that names no node" },
    .{ .head = "root \"panel\" focus \"nothing\"", .nodes = "{ name \"panel\" kind \"stack\" }", .says = "has a focus that names no node" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"spacer\" width -4 }", .says = "has a size, padding or gap that is negative or not finite (node 'a', field 'width')" },
    .{ .nodes = "{ name \"panel\" kind \"stack\" } { name \"a\" parent \"panel\" kind \"spacer\" min_width 9 max_width 3 }", .says = "has a min_width above its max_width (node 'a', field 'min_width')" },
};

/// The bounds, which need a long record: 513 nodes, and a chain 33 deep.
fn boundsSources(gpa: Allocator) ![2][]u8 {
    var many: std.ArrayList(u8) = .empty;
    errdefer many.deinit(gpa);
    try many.appendSlice(gpa, "foundry:ui_layout t:layout { root \"n0\" nodes [ { name \"n0\" kind \"stack\" }");
    for (1..schema.max_nodes + 1) |i| try many.print(gpa, " {{ name \"n{d}\" parent \"n0\" kind \"spacer\" }}", .{i});
    try many.appendSlice(gpa, " ] }\n");
    var deep: std.ArrayList(u8) = .empty;
    errdefer deep.deinit(gpa);
    try deep.appendSlice(gpa, "foundry:ui_layout t:layout { root \"n0\" nodes [ { name \"n0\" kind \"stack\" }");
    for (1..schema.max_depth + 1) |i| try deep.print(gpa, " {{ name \"n{d}\" parent \"n{d}\" kind \"stack\" }}", .{ i, i - 1 });
    try deep.appendSlice(gpa, " ] }\n");
    return .{ try many.toOwnedSlice(gpa), try deep.toOwnedSlice(gpa) };
}

test "at load, every refusal of §9.2 is one warning that names it" {
    const gpa = testing.allocator;
    for (refusals) |case| {
        const source = try std.mem.concat(gpa, u8, &.{ "foundry:ui_layout t:layout { ", case.head, " nodes [ ", case.nodes, " ] }" });
        defer gpa.free(source);
        var l: Loaded = undefined;
        try l.init(source);
        defer l.deinit();
        try testing.expectEqual(@as(?Layout, null), try resolve(gpa, &l.store, .fromString("t:layout"), &l.diags));
        try testing.expectEqual(@as(usize, 1), l.diags.count());
        testing.expect(std.mem.indexOf(u8, l.diags.items.items[0].message, case.says) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ case.says, l.diags.items.items[0].message });
            return err;
        };
    }
    const sources = try boundsSources(gpa);
    defer for (sources) |s| gpa.free(s);
    for (sources, [_][]const u8{ "has more than 512 nodes", "nests deeper than 32 nodes (node 'n32'" }) |source, says| {
        var l: Loaded = undefined;
        try l.init(source);
        defer l.deinit();
        try testing.expectEqual(@as(?Layout, null), try resolve(gpa, &l.store, .fromString("t:layout"), &l.diags));
        try testing.expect(std.mem.indexOf(u8, l.diags.items.items[0].message, says) != null);
    }
}
