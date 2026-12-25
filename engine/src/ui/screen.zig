//! The screen runner: a resolved `Layout` run through the kernel one frame at a time
//! (ADR-0096, `docs/design/game-ui.md` §10).
//!
//! ```zig
//! var screen = try ui.Screen.begin(ctx, &layout, arena);
//! try screen.text("options", t.options);              // fills "@options"
//! try screen.slider("volume", &options.volume);        // a value, read and written in place
//! try screen.choices("output", output_names, &output_index);
//! try screen.count("rows", bindings.len);              // a repeat's items
//! try screen.run();                                    // measures, places, calls each widget
//! if (screen.clicked("back")) ...
//! if (screen.changed("volume")) ...
//! ```
//!
//! **Bindings last one frame,** in the caller's arena, like every other immediate-mode
//! argument. Words bind by their binding's name (`@options`); values, counts, visibility and
//! enablement bind by their node's name.
//!
//! **What a layout leaves out is not an error.** A binding no node uses is ignored, so a mod's
//! layout may drop a row. A node whose binding was not given draws with a neutral value and
//! reports no change, and a word shows its `@name`, so a missing string is visible rather than
//! blank. Both are counted in `report`, for a game's tests.
//!
//! **Ids are by name** (§9.5): a widget is `layout.seed.child(node_name)`, and below a repeat,
//! `seed.child(repeat).childIndex(i).child(node_name)`. Reordering a layout keeps each widget's
//! focus and state; renaming a node resets only its own.
//!
//! **The game keeps its policy:** what a click means, which screen is up, and its own code
//! layouts, which it may mix with a `Screen` in one frame.

const std = @import("std");
const core = @import("core");

const Allocator = std.mem.Allocator;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const tree = @import("tree.zig");
const box = @import("box.zig");
const widget = @import("widget.zig");
const controls = @import("controls.zig");
const popup = @import("popup.zig");
const game = @import("game.zig");
const draw = @import("draw.zig");
const style_mod = @import("style.zig");
const Index = tree.Index;

/// A value a widget reads and writes in place.
pub const Value = union(enum) {
    slider: *f32,
    checkbox: *bool,
    /// A dropdown's, a radio group's or a stepper's options and the chosen one.
    choices: struct { options: []const []const u8, selected: *usize },
    /// A field's or an area's buffer and its length.
    field: struct { buffer: []u8, len: *usize },
    /// A progress bar's fraction.
    progress: f32,
};

/// What a frame's run left unbound, for a game's tests.
pub const Report = struct {
    /// Nodes that needed a binding and were not given one: a word, a value, a repeat's count
    /// or a theme image the skin lacks. Counted per item drawn. Words the layout's builder
    /// could not find (`Layout.unresolved`) are added once a frame.
    missing: u32 = 0,
    /// Bindings no node used: a word nothing names, or a value, picture, count, visibility or
    /// enablement for a node the layout lacks or one of another kind.
    unused: u32 = 0,
    /// Nodes whose words are wider than the box they were placed in, so the box cuts them: a
    /// label, a button or a control. A longer language shows here first. A paragraph wraps
    /// instead, and is never counted; a repeat's node is counted once, by its widest item.
    overflowing: u32 = 0,
    /// The overflowing node that is cut the most, by name, borrowed from the layout for the
    /// frame, and by how many points: what to widen first.
    widest: ?[]const u8 = null,
    widest_by: f32 = 0,
};

const TextBinding = struct { name: []const u8, item: ?u32, text: []const u8, used: bool = false };
const ValueBinding = struct { node: Index, item: ?u32, value: Value, used: bool = false };
const ImageBinding = struct { node: Index, item: ?u32, source: draw.Source, used: bool = false };
const Result = struct { clicked: bool = false, changed: bool = false, item: ?u32 = null };

pub const Screen = struct {
    ctx: *Context,
    layout: *const tree.Layout,
    arena: Allocator,
    texts: std.ArrayList(TextBinding) = .empty,
    values: std.ArrayList(ValueBinding) = .empty,
    images: std.ArrayList(ImageBinding) = .empty,
    counts: []?u32,
    shown: []?bool,
    enabled: []?bool,
    /// A word's spelling when it is missing, `@name`, made once per node.
    missing_text: [][]const u8,
    missing_tip: [][]const u8,
    leaves: []box.Leaf,
    placed: []box.Placed,
    results: []Result,
    unused: u32 = 0,
    missing: u32 = 0,
    overflowing: u32 = 0,
    widest: ?[]const u8 = null,
    widest_by: f32 = 0,

    /// Starts a frame's run of `layout`, its bindings and results in `arena`, which must
    /// outlive the frame's queries.
    pub fn begin(ctx: *Context, layout: *const tree.Layout, arena: Allocator) Allocator.Error!Screen {
        const n = layout.nodes.len;
        const self: Screen = .{
            .ctx = ctx,
            .layout = layout,
            .arena = arena,
            .counts = try arena.alloc(?u32, n),
            .shown = try arena.alloc(?bool, n),
            .enabled = try arena.alloc(?bool, n),
            .missing_text = try arena.alloc([]const u8, n),
            .missing_tip = try arena.alloc([]const u8, n),
            .leaves = try arena.alloc(box.Leaf, n),
            .placed = try arena.alloc(box.Placed, n),
            .results = try arena.alloc(Result, n),
        };
        @memset(self.counts, null);
        @memset(self.shown, null);
        @memset(self.enabled, null);
        @memset(self.results, .{});
        for (layout.nodes, 0..) |node, i| {
            self.missing_text[i] = try spelled(arena, node.text);
            self.missing_tip[i] = try spelled(arena, node.tooltip);
        }
        return self;
    }

    fn spelled(arena: Allocator, t: tree.Text) Allocator.Error![]const u8 {
        return switch (t) {
            .binding => |name| try std.mem.concat(arena, u8, &.{ "@", name }),
            else => "",
        };
    }

    // -- bindings ----------------------------------------------------------------------

    /// Fills the binding `@name` with `shown` for every node that shows it.
    pub fn text(self: *Screen, name: []const u8, shown: []const u8) Allocator.Error!void {
        try self.texts.append(self.arena, .{ .name = name, .item = null, .text = shown });
    }

    /// Fills `@name` for item `i` of the repeat a node is in, before any binding for all items.
    pub fn textAt(self: *Screen, name: []const u8, i: usize, shown: []const u8) Allocator.Error!void {
        try self.texts.append(self.arena, .{ .name = name, .item = @intCast(i), .text = shown });
    }

    pub fn slider(self: *Screen, node: []const u8, value: *f32) Allocator.Error!void {
        try self.valueAt(node, null, .{ .slider = value });
    }

    pub fn checkbox(self: *Screen, node: []const u8, value: *bool) Allocator.Error!void {
        try self.valueAt(node, null, .{ .checkbox = value });
    }

    pub fn choices(self: *Screen, node: []const u8, options: []const []const u8, selected: *usize) Allocator.Error!void {
        try self.valueAt(node, null, .{ .choices = .{ .options = options, .selected = selected } });
    }

    pub fn field(self: *Screen, node: []const u8, buffer: []u8, len: *usize) Allocator.Error!void {
        try self.valueAt(node, null, .{ .field = .{ .buffer = buffer, .len = len } });
    }

    pub fn progress(self: *Screen, node: []const u8, fraction: f32) Allocator.Error!void {
        try self.valueAt(node, null, .{ .progress = fraction });
    }

    /// A value for item `i` of the repeat `node` is in; one bound with no item serves the
    /// items that have none of their own.
    pub fn valueAt(self: *Screen, node: []const u8, i: ?usize, value: Value) Allocator.Error!void {
        const at = self.layout.find(node) orelse {
            self.unused += 1;
            return;
        };
        const fits = switch (value) {
            .slider => self.layout.nodes[at].kind == .slider,
            .checkbox => self.layout.nodes[at].kind == .checkbox,
            .choices => switch (self.layout.nodes[at].kind) {
                .dropdown, .radio_group, .stepper => true,
                else => false,
            },
            .field => switch (self.layout.nodes[at].kind) {
                .text_field, .text_area => true,
                else => false,
            },
            .progress => self.layout.nodes[at].kind == .progress,
        };
        if (!fits) {
            self.unused += 1;
            return;
        }
        try self.values.append(self.arena, .{ .node = at, .item = if (i) |n| @intCast(n) else null, .value = value });
    }

    /// Shows `source` in the `image` or `image_button` node `node`, in place of the theme's
    /// image of its `image` or `icon` name. The picture is the caller's: `source` numbers an
    /// entry of the table the walker is given, beside the theme's own (`app.UiTheme.images`).
    /// It is measured and placed as the theme's images are. An empty source is not a picture:
    /// it counts unused, and the theme's is shown.
    pub fn image(self: *Screen, node: []const u8, source: draw.Source) Allocator.Error!void {
        try self.bindImage(node, null, source);
    }

    /// `image` for item `i` of the repeat `node` is in, before any picture for all items, so
    /// that each row shows its own. An item given none shows the theme's.
    pub fn imageAt(self: *Screen, node: []const u8, i: usize, source: draw.Source) Allocator.Error!void {
        try self.bindImage(node, @intCast(i), source);
    }

    fn bindImage(self: *Screen, node: []const u8, i: ?u32, source: draw.Source) Allocator.Error!void {
        const at = self.layout.find(node) orelse return self.unbound();
        const fits = switch (self.layout.nodes[at].kind) {
            .image, .image_button => true,
            else => false,
        };
        if (!fits or source.isEmpty()) return self.unbound();
        try self.images.append(self.arena, .{ .node = at, .item = i, .source = source });
    }

    /// How many items repeat `node` draws.
    pub fn count(self: *Screen, node: []const u8, items: usize) void {
        const at = self.layout.find(node) orelse return self.unbound();
        if (self.layout.nodes[at].kind != .repeat) return self.unbound();
        self.counts[at] = std.math.cast(u32, items) orelse std.math.maxInt(u32);
    }

    /// Shows or hides `node` and everything under it, over the layout's own `visible`.
    pub fn visible(self: *Screen, node: []const u8, shown: bool) void {
        const at = self.layout.find(node) orelse return self.unbound();
        self.shown[at] = shown;
    }

    /// Enables or disables `node` and everything under it, over the layout's own `enabled`.
    pub fn enable(self: *Screen, node: []const u8, on: bool) void {
        const at = self.layout.find(node) orelse return self.unbound();
        self.enabled[at] = on;
    }

    fn unbound(self: *Screen) void {
        self.unused += 1;
    }

    // -- results -----------------------------------------------------------------------

    /// Whether `node` was clicked or accepted this frame.
    pub fn clicked(self: *const Screen, node: []const u8) bool {
        const at = self.layout.find(node) orelse return false;
        return self.results[at].clicked;
    }

    /// Whether `node`'s value changed this frame.
    pub fn changed(self: *const Screen, node: []const u8) bool {
        const at = self.layout.find(node) orelse return false;
        return self.results[at].changed;
    }

    /// Which item of its repeat `node` was clicked or changed in, when it was.
    pub fn item(self: *const Screen, node: []const u8) ?usize {
        const at = self.layout.find(node) orelse return null;
        return if (self.results[at].item) |i| i else null;
    }

    /// The value `node` was given, for item `i` of its repeat when it is in one: after `run`,
    /// where a change was written. For a caller that keeps no pointers of its own, as a mod's.
    pub fn valueFor(self: *Screen, node: []const u8, i: ?usize) ?Value {
        const at = self.layout.find(node) orelse return null;
        return self.valueOf(at, if (i) |n| std.math.cast(u32, n) else null, false);
    }

    /// Puts the focus on `node`, in the first item of any repeat it is in. False when the layout
    /// lacks it.
    pub fn focus(self: *const Screen, node: []const u8) bool {
        const at = self.layout.find(node) orelse return false;
        self.ctx.setFocus(self.firstId(at));
        return true;
    }

    pub fn report(self: *const Screen) Report {
        return .{ .missing = self.missing +| self.layout.unresolved, .unused = self.unused, .overflowing = self.overflowing, .widest = self.widest, .widest_by = self.widest_by };
    }

    /// The rectangle `node` was placed at this frame (item 0's, under a repeat).
    pub fn rectOf(self: *const Screen, node: []const u8) ?Rect {
        const at = self.layout.find(node) orelse return null;
        return self.placed[at].rect;
    }

    /// The id node `node` has on this screen, for a caller that sets the focus itself.
    pub fn idOf(self: *const Screen, node: []const u8) Id {
        return self.layout.seed.child(node);
    }

    // -- run ---------------------------------------------------------------------------

    /// Measures and places the layout in the frame's viewport, then describes every widget in
    /// it, in description order. On the frame a screen opens, the first it is described or
    /// the first after a frame it was not (by `Input.frame`), the layout's `focus` takes the
    /// focus.
    pub fn run(self: *Screen) Allocator.Error!void {
        const ctx = self.ctx;
        const l = self.layout;
        if (l.nodes.len == 0) return;

        const entering = popup.beginEnter(ctx, l.seed, l.enter, ctx.viewport);
        defer popup.endEnter(ctx, entering);

        for (0..l.nodes.len) |i| self.leaves[i] = self.leafOf(@intCast(i));
        box.place(l, self.leaves, ctx.style, entering.bounds, self.placed);
        for (l.nodes, self.leaves, self.placed) |n, leaf, p| {
            if (!p.visible or !cuts(n.kind)) continue;
            // A button's image shrinks to its box: with no words beside it, nothing is cut.
            if (n.kind == .image_button and n.text == .none) continue;
            // Half a unit of slack, for a width that is the sum of rounded parts.
            if (leaf.natural.x > p.rect.w + 0.5) {
                self.overflowing += 1;
                if (leaf.natural.x - p.rect.w > self.widest_by) {
                    self.widest_by = leaf.natural.x - p.rect.w;
                    self.widest = n.name;
                }
            }
        }

        // Once per opening: a screen not described on the frame before this one is opening,
        // and its layout's focus is given. A reload, which describes it every frame, keeps
        // the focus where it was, by name.
        const before = ctx.states.peek(l.seed);
        const frame = ctx.input.frame;
        const opening = if (before) |s| s.touched + 1 < frame else true;
        _ = ctx.stateOf(l.seed);
        if (opening) if (l.focus) |f| ctx.setFocus(self.firstId(f));

        try self.walk(l.root, .zero, l.seed, null);

        for (self.texts.items) |t| if (!t.used) {
            self.unused += 1;
        };
        for (self.values.items) |v| if (!v.used) {
            self.unused += 1;
        };
        for (self.images.items) |b| if (!b.used) {
            self.unused += 1;
        };
    }

    /// Node `f`'s id in the first item of every repeat above it.
    fn firstId(self: *const Screen, f: Index) Id {
        var chain: [64]Index = undefined;
        var depth: usize = 0;
        var at: ?Index = self.layout.nodes[f].parent;
        while (at) |p| : (at = self.layout.nodes[p].parent) {
            if (depth == chain.len) break;
            chain[depth] = p;
            depth += 1;
        }
        var id = self.layout.seed;
        while (depth > 0) {
            depth -= 1;
            const p = chain[depth];
            if (self.layout.nodes[p].kind == .repeat) id = id.child(self.layout.nodes[p].name).childIndex(0);
        }
        return id.child(self.layout.nodes[f].name);
    }

    fn walk(self: *Screen, i: Index, offset: Vec2, base: Id, at_item: ?u32) Allocator.Error!void {
        const p = self.placed[i];
        if (!p.visible) return;
        const n = &self.layout.nodes[i];
        const rect: Rect = .init(p.rect.x + offset.x, p.rect.y + offset.y, p.rect.w, p.rect.h);

        const off = !(self.enabled[i] orelse n.enabled);
        if (off) self.ctx.beginDisabled();
        defer if (off) self.ctx.endDisabled();

        switch (n.kind) {
            .stack, .grid, .overlay => {
                var it = self.layout.children(i);
                while (it.next()) |c| try self.walk(c, offset, base, at_item);
            },
            .scroll => {
                const id = base.child(n.name);
                var bottom: f32 = 0;
                var it = self.layout.children(i);
                while (it.next()) |c| if (self.placed[c].visible) {
                    bottom = @max(bottom, self.placed[c].rect.y + self.placed[c].rect.h - p.rect.y);
                };
                const pad = n.padding orelse self.ctx.style.padding.y;
                try widget.beginScroll(self.ctx, id, rect, bottom + pad);
                const scrolled: Vec2 = .init(offset.x, offset.y - self.ctx.stateOf(id).scroll);
                it = self.layout.children(i);
                while (it.next()) |c| try self.walk(c, scrolled, base, at_item);
                try widget.endScroll(self.ctx);
            },
            .repeat => {
                var it = self.layout.children(i);
                const c = it.next() orelse return;
                const items = self.counts[i] orelse blk: {
                    self.missing += 1;
                    break :blk 0;
                };
                for (0..items) |k| {
                    const kf: f32 = @floatFromInt(k);
                    const at: Vec2 = .init(offset.x + p.stride.x * kf, offset.y + p.stride.y * kf);
                    try self.walk(c, at, base.child(n.name).childIndex(k), @intCast(k));
                }
            },
            else => try self.describe(i, rect, base.child(n.name), at_item),
        }
    }

    /// The words node `i` shows for item `at_item`: its literal, its binding filled, or its
    /// `@name` counted missing.
    fn words(self: *Screen, t: tree.Text, at_item: ?u32, missing_spelling: []const u8, count_missing: bool) []const u8 {
        switch (t) {
            .none => return "",
            .literal => |s| return s,
            .binding => |name| {
                var fallback: ?*TextBinding = null;
                for (self.texts.items) |*b| if (std.mem.eql(u8, b.name, name)) {
                    if (b.item != null and at_item != null and b.item.? == at_item.?) {
                        if (count_missing) b.used = true;
                        return b.text;
                    }
                    if (b.item == null and fallback == null) fallback = b;
                };
                if (fallback) |b| {
                    if (count_missing) b.used = true;
                    return b.text;
                }
                if (count_missing) self.missing += 1;
                return missing_spelling;
            },
        }
    }

    fn valueOf(self: *Screen, i: Index, at_item: ?u32, mark: bool) ?Value {
        var fallback: ?*ValueBinding = null;
        for (self.values.items) |*v| if (v.node == i) {
            if (v.item != null and at_item != null and v.item.? == at_item.?) {
                if (mark) v.used = true;
                return v.value;
            }
            if (v.item == null and fallback == null) fallback = v;
        };
        if (fallback) |v| {
            if (mark) v.used = true;
            return v.value;
        }
        return null;
    }

    /// The innermost repeat above node `i` and its item count, for measuring every item.
    fn itemsAbove(self: *const Screen, i: Index) u32 {
        var at: ?Index = self.layout.nodes[i].parent;
        while (at) |p| : (at = self.layout.nodes[p].parent) {
            if (self.layout.nodes[p].kind == .repeat) return self.counts[p] orelse 0;
        }
        return 0;
    }

    // -- measure -----------------------------------------------------------------------

    fn leafOf(self: *Screen, i: Index) box.Leaf {
        const n = &self.layout.nodes[i];
        var leaf: box.Leaf = .{
            .visible = self.shown[i] orelse true,
            .count = self.counts[i] orelse 0,
            .scale = n.scale,
            .alignment = n.text_align,
        };
        if (n.kind.isContainer()) return leaf;

        const ctx = self.ctx;
        const saved = ctx.style.text_scale;
        ctx.style.text_scale = saved * scaleOf(n.scale);
        defer ctx.style.text_scale = saved;

        // Under a repeat, as large as its largest item, so every item fits the one size.
        const items = self.itemsAbove(i);
        var k: u32 = 0;
        while (true) : (k += 1) {
            const at_item: ?u32 = if (items == 0) null else k;
            const shown = self.words(n.text, at_item, self.missing_text[i], false);
            const size = self.natural(i, shown, at_item, &leaf);
            leaf.natural = .init(@max(leaf.natural.x, size.x), @max(leaf.natural.y, size.y));
            if (n.kind == .paragraph and (leaf.wrap == null or shown.len > leaf.wrap.?.len)) leaf.wrap = shown;
            if (k + 1 >= items) break;
        }
        return leaf;
    }

    fn natural(self: *Screen, i: Index, shown: []const u8, at_item: ?u32, leaf: *box.Leaf) Vec2 {
        const ctx = self.ctx;
        const s = ctx.style;
        const n = &self.layout.nodes[i];
        const m = s.font.measure(shown, s.text_scale);
        const line = @max(s.line_height, m.y + s.padding.y * 2);
        return switch (n.kind) {
            .label, .button, .paragraph => .init(m.x + s.padding.x * 2, line),
            .checkbox => widget.checkboxSize(s, shown),
            .slider => .init(m.x + s.padding.x * 4, s.line_height),
            .dropdown, .stepper, .radio_group => blk: {
                const options: []const []const u8 = if (self.valueOf(i, at_item, false)) |v| switch (v) {
                    .choices => |c| c.options,
                    else => &.{},
                } else &.{};
                if (n.kind == .radio_group) break :blk controls.radioSize(ctx, options, n.axis);
                var widest: f32 = 0;
                for (options) |o| widest = @max(widest, s.font.measure(o, s.text_scale).x);
                break :blk if (n.kind == .dropdown)
                    .init(widest + s.padding.x * 3 + widget.markerSide(s), s.line_height)
                else
                    .init(widest + s.padding.x * 4 + s.line_height * 2, s.line_height);
            },
            .progress => blk: {
                leaf.across = true;
                break :blk .init(0, s.line_height);
            },
            .text_field => .init(s.line_height * 8, s.line_height),
            .text_area => blk: {
                leaf.across = true;
                break :blk .init(0, widget.textAreaHeight(s, n.rows));
            },
            .separator => blk: {
                leaf.across = true;
                const main = @max(0, s.separator_thickness) + s.spacing * 2;
                break :blk .init(main, main);
            },
            .spacer => .zero,
            .image, .icon => self.imageSize(i, at_item),
            .image_button => blk: {
                const picture = self.imageSize(i, at_item);
                const label = if (shown.len == 0) 0 else m.x + s.padding.x;
                break :blk .init(picture.x + label + s.padding.x * 2, @max(s.line_height, picture.y + s.padding.y * 2));
            },
            .stack, .grid, .overlay, .scroll, .repeat => unreachable,
        };
    }

    /// The picture node `i` was given for item `at_item`, or else its theme image, by its
    /// `image` or else its `icon` name.
    fn sourceOf(self: *Screen, i: Index, at_item: ?u32, mark: bool) ?draw.Source {
        var fallback: ?*ImageBinding = null;
        for (self.images.items) |*b| if (b.node == i) {
            if (b.item != null and at_item != null and b.item.? == at_item.?) {
                if (mark) b.used = true;
                return b.source;
            }
            if (b.item == null and fallback == null) fallback = b;
        };
        if (fallback) |b| {
            if (mark) b.used = true;
            return b.source;
        }
        const n = &self.layout.nodes[i];
        const skin = self.ctx.skin orelse return null;
        const name = n.image orelse n.icon orelse return null;
        return skin.icon(name);
    }

    fn imageSize(self: *Screen, i: Index, at_item: ?u32) Vec2 {
        const source = self.sourceOf(i, at_item, false) orelse return .zero;
        const scale = if (self.ctx.skin) |skin| skin.patch_scale else 1;
        return .init(@as(f32, @floatFromInt(source.w)) * scale, @as(f32, @floatFromInt(source.h)) * scale);
    }

    // -- describe ----------------------------------------------------------------------

    fn describe(self: *Screen, i: Index, rect: Rect, id: Id, at_item: ?u32) Allocator.Error!void {
        const ctx = self.ctx;
        const n = &self.layout.nodes[i];
        const saved = ctx.style.text_scale;
        ctx.style.text_scale = saved * scaleOf(n.scale);
        defer ctx.style.text_scale = saved;

        const shown = self.words(n.text, at_item, self.missing_text[i], true);
        const value = self.valueOf(i, at_item, true);
        var result: Result = .{};
        switch (n.kind) {
            .label => try labelIn(ctx, shown, rect, n.text_align, toneOf(ctx, n.tone)),
            .paragraph => {
                const saved_text = ctx.style.text;
                ctx.style.text = toneOf(ctx, n.tone);
                defer ctx.style.text = saved_text;
                try widget.paragraphIn(ctx, shown, widget.inset(rect, ctx.style.padding), n.text_align);
            },
            .image, .icon => if (self.sourceOf(i, at_item, true)) |source| {
                try game.imageIn(ctx, source, rect, .white);
            } else {
                self.missing += 1;
            },
            .spacer => {},
            .separator => try self.separatorIn(i, rect),
            .button => result.clicked = try widget.buttonIn(ctx, id, shown, rect),
            .image_button => if (self.sourceOf(i, at_item, true)) |source| {
                result.clicked = try controls.imageButtonIn(ctx, id, source, shown, rect);
            } else {
                self.missing += 1;
                result.clicked = try widget.buttonIn(ctx, id, shown, rect);
            },
            .checkbox => {
                var neutral = false;
                const v = if (value) |b| b.checkbox else self.lacking(&neutral);
                result.changed = try widget.checkboxIn(ctx, id, shown, v, rect) and value != null;
            },
            .slider => {
                var neutral: f32 = n.min;
                const v = if (value) |b| b.slider else self.lacking(&neutral);
                result.changed = try widget.sliderIn(ctx, id, shown, v, n.min, n.max, n.step, rect) and value != null;
            },
            .dropdown, .radio_group, .stepper => {
                var neutral: usize = 0;
                const options: []const []const u8 = if (value) |b| b.choices.options else &.{};
                const selected = if (value) |b| b.choices.selected else self.lacking(&neutral);
                const chosen = switch (n.kind) {
                    .dropdown => try controls.dropdownIn(ctx, id, options, selected.*, rect),
                    .radio_group => try controls.radioGroupIn(ctx, id, options, selected.*, n.axis, rect),
                    else => try controls.stepperIn(ctx, id, options, selected.*, rect),
                };
                if (value != null and chosen != selected.*) {
                    selected.* = chosen;
                    result.changed = true;
                }
            },
            .progress => {
                const fraction = if (value) |b| b.progress else blk: {
                    self.missing += 1;
                    break :blk 0;
                };
                try controls.progressIn(ctx, fraction, rect);
            },
            .text_field, .text_area => {
                var empty: [0]u8 = .{};
                var none: usize = 0;
                const buffer: []u8 = if (value) |b| b.field.buffer else &empty;
                const len = if (value) |b| b.field.len else self.lacking(&none);
                result.changed = (if (n.kind == .text_field)
                    try widget.textFieldIn(ctx, id, buffer, len, rect)
                else
                    try widget.textAreaIn(ctx, id, buffer, len, rect)) and value != null;
                // Its words are a hint, shown while it is empty and not being edited.
                if (len.* == 0 and shown.len != 0 and !ctx.isEditing(id)) {
                    try labelIn(ctx, shown, rect, .left, ctx.style.text_dim);
                }
            },
            .stack, .grid, .overlay, .scroll, .repeat => unreachable,
        }
        if (result.clicked or result.changed) {
            result.item = at_item;
            self.results[i] = result;
        }
        if (n.tooltip != .none) {
            try popup.tooltip(ctx, self.words(n.tooltip, at_item, self.missing_tip[i], true));
        }
    }

    /// A neutral value for a widget with no binding, counted missing.
    fn lacking(self: *Screen, neutral: anytype) @TypeOf(neutral) {
        self.missing += 1;
        return neutral;
    }

    /// A line across `rect`, along its parent's axis: a row's separators stand up.
    fn separatorIn(self: *Screen, i: Index, rect: Rect) Allocator.Error!void {
        const ctx = self.ctx;
        const thickness = @max(0, ctx.style.separator_thickness);
        const parent = if (self.layout.nodes[i].parent) |p| &self.layout.nodes[p] else null;
        const upright = if (parent) |p| (p.kind == .stack or p.kind == .repeat) and p.axis == .horizontal else false;
        const line: Rect = if (upright)
            .init(rect.x + (rect.w - thickness) / 2, rect.y, thickness, rect.h)
        else
            .init(rect.x, rect.y + (rect.h - thickness) / 2, rect.w, thickness);
        try ctx.list.addRect(ctx.gpa, line, ctx.style.text_dim);
    }
};

/// Whether a node of `kind` draws its words on one line its box can cut.
fn cuts(kind: tree.Kind) bool {
    return switch (kind) {
        .label, .button, .image_button, .checkbox, .slider, .dropdown, .stepper, .radio_group => true,
        else => false,
    };
}

fn scaleOf(scale: f32) f32 {
    return if (std.math.isFinite(scale) and scale > 0) scale else 1;
}

/// One line of words in `rect`, inset by the padding and placed by `alignment`, centred
/// vertically: what a layout's `label` draws.
/// The colour a tone names: the style's text, dim text or accent, or the skin's for the rest,
/// which a style alone writes in its text.
fn toneOf(ctx: *const Context, tone: tree.Tone) style_mod.Color {
    return switch (tone) {
        .text => ctx.style.text,
        .dim => ctx.style.text_dim,
        .accent => ctx.style.accent,
        .positive => if (ctx.skin) |s| s.positive else ctx.style.text,
        .negative => if (ctx.skin) |s| s.negative else ctx.style.text,
        .warning => if (ctx.skin) |s| s.warning else ctx.style.text,
    };
}

fn labelIn(ctx: *Context, words: []const u8, rect: Rect, alignment: style_mod.Alignment, color: style_mod.Color) Allocator.Error!void {
    if (words.len == 0) return;
    const s = ctx.style;
    const size = s.font.measure(words, s.text_scale);
    const x = switch (alignment) {
        .left => rect.x + s.padding.x,
        .center => rect.x + (rect.w - size.x) / 2,
        .right => rect.x + rect.w - s.padding.x - size.x,
    };
    try ctx.list.addText(ctx.gpa, .init(@round(x), @round(rect.y + (rect.h - size.y) / 2)), words, color, s.text_scale);
}
