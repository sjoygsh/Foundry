//! `foundry:ui_layout` — where a game screen's widgets go, as content (ADR-0096,
//! `docs/design/game-ui.md` §9).
//!
//! ```fdt
//! foundry:ui_layout court:layouts.options {
//!     root   "panel"
//!     focus  "volume"                        # the node focused when the screen opens
//!     enter  "fade"                          # or "slide_up", "none"
//!     nodes [
//!         { name "panel"   kind "stack"  axis "vertical"  anchor "center"  width 460  padding 18  gap 6 }
//!         { name "heading" parent "panel"  kind "label"  text "@options"  scale 2  align "center" }
//!         { name "volume"  parent "panel"  kind "slider" text "@master_volume"  min 0 max 1 step 0.05 }
//!         { name "back"    parent "panel"  kind "button" text "@back"  width 160 }
//!     ]
//! }
//! ```
//!
//! **Flat, each node naming its parent,** which must appear earlier: `.fdt`'s lists of structs
//! carry it as it is, a cycle cannot be written, and sibling order is list order.
//!
//! **A size is a number or a fill.** `data` has no field that is either a number or a word, so
//! `width` and `height` are points, absent is `fit`, and `fill "width"`, `"height"` or `"both"`
//! with a `weight` (1 by default) shares what is left. A size and a fill on one axis is refused.
//!
//! **Text is a literal or `@name`,** a binding the game fills by name (§9.4); `@@` begins a
//! literal that starts with `@`. **Since version 2, `#key`** is the message `key` in the domain
//! the record's `strings` names, in the language chosen now (`localization.md` §8); `##` begins
//! a literal that starts with `#`. In a version 1 record a `#` is still literal, which is why
//! this is a version and not an addition (I8).
//!
//! **`check` is what one record can show,** and `fpack` runs it so a package is refused where the
//! engine would refuse it; `app` runs it again at load, because content may come from a mod. Every
//! refusal is named, and the node it was found in is reported beside it (`Fault`).
//!
//! **It lives here, not beside the kernel,** for `ui_theme`'s reason: `ui` sits at L1 with no
//! `data`. `app` reads the record into a plain `ui.Layout`, which is all the kernel ever sees.
//!
//! **`tone` joined v1 before any release** (M44 Step 10): a label's colour by the theme's role,
//! which the court's screens needed for their dim and accented lines.
//!
//! **Every name here is on authors' disks** (`CLAUDE.md` §7): the record's fields, the node
//! fields, the kinds and every word a field takes.

const std = @import("std");
const core = @import("core");
const data = @import("data");

const Allocator = std.mem.Allocator;
const Field = data.Field;
const FieldType = data.FieldType;
const Fields = data.fpk.Fields;
const List = data.fpk.List;
const Registry = data.Registry;
const Schema = data.Schema;
const SchemaId = data.SchemaId;

pub const name = "foundry:ui_layout";

/// How many nodes a layout may hold, and how deep its tree may be (§9.2). A screen past either
/// is a mistake or a hostile mod, and both bound the work a layout pass does.
pub const max_nodes = 512;
pub const max_depth = 32;
/// How long a node's name may be. A name is a key the game binds by, not text a player reads.
pub const max_name = 64;
/// How long a text, a tooltip or an image's name may be, in bytes.
pub const max_text = 4096;
/// How many columns a grid may have, and how many rows an area may show.
pub const max_columns = 64;
pub const max_rows = 256;
/// How long a `#key` may be: `locale`'s bound on a string table's keys, which `app` checks
/// agrees.
pub const max_key = 64;

/// What a node is: a container, or a widget of `game-ui.md` §7.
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

    /// Whether the focus may rest on it: what `focus` may name.
    pub fn focusable(self: Kind) bool {
        return switch (self) {
            .button, .checkbox, .slider, .dropdown, .radio_group, .stepper, .image_button, .text_field, .text_area => true,
            else => false,
        };
    }

    /// Whether `align` places its text rather than its children.
    fn alignsText(self: Kind) bool {
        return switch (self) {
            .label, .paragraph, .button => true,
            else => false,
        };
    }
};

pub const Axis = enum { vertical, horizontal };
/// The cross axis: where a container places its children across it.
pub const Align = enum { start, center, end, stretch };
/// The main axis: where a container places its children along it.
pub const Justify = enum { start, center, end, between };
/// Where a child of the viewport or of an overlay sits.
pub const Anchor = enum { top_left, top, top_right, left, center, right, bottom_left, bottom, bottom_right };
/// Which axes `fill` shares what is left on.
pub const Fill = enum { none, width, height, both };
/// How the screen arrives (`ui.popup.Enter`).
pub const Enter = enum { none, fade, slide_up };
/// Which of the theme's colours a label or paragraph is written in, by role.
pub const Tone = enum { text, dim, accent, positive, negative, warning };

/// Every field a node may carry, in the schema's order. The kind table below says which kinds
/// take which.
pub const NodeField = enum {
    name,
    parent,
    kind,
    axis,
    columns,
    width,
    height,
    fill,
    weight,
    min_width,
    max_width,
    padding,
    gap,
    @"align",
    justify,
    anchor,
    offset_x,
    offset_y,
    visible,
    text,
    tooltip,
    image,
    icon,
    scale,
    min,
    max,
    step,
    rows,
    enabled,
    tone,
};

const FieldSet = std.EnumSet(NodeField);

fn set(comptime fields: []const NodeField) FieldSet {
    return FieldSet.initMany(fields);
}

/// What every node may carry: its identity, its size and its place.
const common = set(&.{ .name, .parent, .kind, .width, .height, .fill, .weight, .min_width, .max_width, .anchor, .offset_x, .offset_y, .visible });

/// The fields `kind` takes beyond `common`. A field outside it is refused, so a mistake such as
/// a `padding` on a button or a `text` on a stack is caught at its line rather than ignored.
pub fn fieldsOf(kind: Kind) FieldSet {
    const extra: FieldSet = switch (kind) {
        .stack => set(&.{ .axis, .padding, .gap, .@"align", .justify }),
        .grid => set(&.{ .columns, .padding, .gap, .@"align" }),
        .overlay => set(&.{.padding}),
        .scroll => set(&.{.padding}),
        .repeat => set(&.{ .axis, .gap, .@"align", .justify }),
        .label => set(&.{ .text, .tooltip, .scale, .@"align", .tone }),
        .paragraph => set(&.{ .text, .scale, .@"align", .tone }),
        .image => set(&.{ .image, .tooltip }),
        .icon => set(&.{ .icon, .tooltip }),
        .spacer, .separator => set(&.{}),
        .button => set(&.{ .text, .tooltip, .scale, .@"align", .enabled }),
        .checkbox, .dropdown, .stepper, .text_field => set(&.{ .text, .tooltip, .enabled }),
        .slider => set(&.{ .text, .tooltip, .enabled, .min, .max, .step }),
        .radio_group => set(&.{ .text, .tooltip, .enabled, .axis }),
        .progress => set(&.{ .text, .tooltip }),
        .image_button => set(&.{ .text, .image, .icon, .tooltip, .enabled }),
        .text_area => set(&.{ .text, .tooltip, .enabled, .rows }),
    };
    return common.unionWith(extra);
}

pub const node_fields: [std.enums.values(NodeField).len]Field = blk: {
    var fields: [std.enums.values(NodeField).len]Field = undefined;
    for (&fields, std.enums.values(NodeField)) |*f, which| {
        f.* = .{ .name = @tagName(which), .type = switch (which) {
            .name, .parent, .kind, .axis, .fill, .@"align", .justify, .anchor, .text, .tooltip, .image, .icon, .tone => .string,
            .columns, .rows => .u32,
            .visible, .enabled => .bool,
            else => .f32,
        }, .presence = switch (which) {
            .name, .kind => .required,
            else => .optional,
        } };
    }
    break :blk fields;
};

const node_type: FieldType = .{ .nested = &node_fields };

pub const ui_layout: Schema = .{
    .id = SchemaId.fromStringUnchecked(name),
    .version = 2,
    .fields = &v2_fields,
};

/// Version 2 is version 1 and `strings`, the domain a `#key` is looked up in (M46).
const v2_fields = v1_fields ++ [_]Field{
    .{ .name = "strings", .type = .id, .presence = .optional, .since = 2 },
};

/// Version 1, as M44 compiled it: what an older package was written against, in which `#` is
/// literal.
pub const ui_layout_v1: Schema = .{
    .id = ui_layout.id,
    .version = 1,
    .fields = &v1_fields,
};

const v1_fields = [_]Field{
    .{ .name = "root", .type = .string },
    .{ .name = "focus", .type = .string, .presence = .optional },
    .{ .name = "enter", .type = .string, .presence = .optional },
    .{ .name = "nodes", .type = .{ .list = &node_type } },
};

pub fn registerAll(gpa: Allocator, registry: *Registry) (data.schema.RegisterError || Allocator.Error)!void {
    _ = try registry.register(gpa, ui_layout);
}

/// A text field read: absent, a literal, a binding the game fills by name, or (since version 2)
/// a key in the record's string domain.
pub const Text = union(enum) {
    none,
    literal: []const u8,
    binding: []const u8,
    key: []const u8,

    /// `@name` is a binding and `@@...` a literal starting with `@`. When `keys` (a version 2
    /// record), `#key` is a key and `##...` a literal starting with `#`. Anything else is a
    /// literal.
    pub fn parse(raw: []const u8, keys: bool) Text {
        if (keys and raw.len != 0 and raw[0] == '#') {
            if (raw.len >= 2 and raw[1] == '#') return .{ .literal = raw[1..] };
            return .{ .key = raw[1..] };
        }
        if (raw.len == 0 or raw[0] != '@') return .{ .literal = raw };
        if (raw.len >= 2 and raw[1] == '@') return .{ .literal = raw[1..] };
        return .{ .binding = raw[1..] };
    }
};

/// One node as written, its strings borrowed from the package's bytes. An absent optional is
/// null; what it then means is the kernel's default, which `app` fills in.
pub const Node = struct {
    name: []const u8,
    parent: ?[]const u8 = null,
    kind: Kind,
    axis: ?Axis = null,
    columns: ?u32 = null,
    width: ?f32 = null,
    height: ?f32 = null,
    fill: Fill = .none,
    weight: f32 = 1,
    min_width: ?f32 = null,
    max_width: ?f32 = null,
    padding: ?f32 = null,
    gap: ?f32 = null,
    @"align": ?Align = null,
    justify: ?Justify = null,
    anchor: ?Anchor = null,
    offset_x: f32 = 0,
    offset_y: f32 = 0,
    visible: bool = true,
    text: Text = .none,
    tooltip: Text = .none,
    image: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    scale: ?f32 = null,
    min: ?f32 = null,
    max: ?f32 = null,
    step: ?f32 = null,
    rows: ?u32 = null,
    enabled: bool = true,
    tone: Tone = .text,
};

/// The record's own fields, with its node list still to read.
pub const Header = struct {
    root: []const u8,
    focus: ?[]const u8,
    enter: Enter,
    nodes: List,
    /// Whether `#` begins a key: the record was compiled against version 2 or later.
    keys: bool,
    /// The domain its keys are looked up in, when it names one.
    strings: ?core.ContentId,
};

pub const DecodeError = error{
    Unreadable,
    EmptyName,
    NameTooLong,
    DuplicateName,
    ParentNotEarlier,
    UnknownParent,
    UnknownKind,
    UnknownValue,
    FieldNotForKind,
    ChildUnderLeaf,
    NotOneChild,
    UnknownRoot,
    RootHasParent,
    SecondRoot,
    UnknownFocus,
    FocusNotFocusable,
    TooManyNodes,
    TooDeep,
    InvalidSize,
    MinAboveMax,
    SizeAndFill,
    AnchorNotPlaced,
    InvalidNumber,
    InvalidRange,
    EmptyBinding,
    TextTooLong,
    KeyWithoutStrings,
    InvalidKey,
};

/// Where in a record a refusal was found, for a message that points at it.
pub const Fault = struct {
    /// The node's index in the list, when the refusal is one node's.
    node: ?u32 = null,
    /// Its name, when it could be read.
    node_name: []const u8 = "",
    /// The field, when the refusal is one field's.
    field: ?NodeField = null,
};

/// A phrase naming what is wrong, for a diagnostic or a log line: "'<id>' <phrase>".
pub fn describe(err: DecodeError) []const u8 {
    return switch (err) {
        error.Unreadable => "cannot be read against its schema",
        error.EmptyName => "has a node with an empty name",
        error.NameTooLong => "has a node whose name is longer than 64 bytes",
        error.DuplicateName => "names two nodes alike",
        error.ParentNotEarlier => "has a node whose parent is defined after it",
        error.UnknownParent => "has a node whose parent is no node",
        error.UnknownKind => "has a node whose kind is not one a layout knows",
        error.UnknownValue => "has a field whose word is not one it takes",
        error.FieldNotForKind => "has a field on a node whose kind takes none",
        error.ChildUnderLeaf => "has a child under a node that holds none",
        error.NotOneChild => "has a scroll or repeat without exactly one child",
        error.UnknownRoot => "has a root that names no node",
        error.RootHasParent => "has a root that names a parent",
        error.SecondRoot => "has a node with no parent that is not the root",
        error.UnknownFocus => "has a focus that names no node",
        error.FocusNotFocusable => "has a focus that names a node the focus cannot rest on",
        error.TooManyNodes => "has more than 512 nodes",
        error.TooDeep => "nests deeper than 32 nodes",
        error.InvalidSize => "has a size, padding or gap that is negative or not finite",
        error.MinAboveMax => "has a min_width above its max_width",
        error.SizeAndFill => "has both a size and a fill on one axis",
        error.AnchorNotPlaced => "anchors a node that is neither the root nor a child of an overlay",
        error.InvalidNumber => "has a weight, scale, offset, step, column or row count out of range",
        error.InvalidRange => "has a slider whose min is not below its max",
        error.EmptyBinding => "has a text binding with no name",
        error.TextTooLong => "has a text, tooltip or image longer than 4096 bytes",
        error.KeyWithoutStrings => "has a #key but names no strings domain",
        error.InvalidKey => "has a #key that is not a dotted lowercase name (a-z, 0-9, _ and .) of 1 to 64 bytes",
    };
}

/// `describe`, and where: "... (node 'volume', field 'padding')".
pub fn describeAt(err: DecodeError, fault: Fault, buf: []u8) []const u8 {
    const phrase = describe(err);
    if (fault.node == null) return phrase;
    if (fault.field) |f| {
        if (fault.node_name.len != 0) return std.fmt.bufPrint(buf, "{s} (node '{s}', field '{s}')", .{ phrase, fault.node_name, @tagName(f) }) catch phrase;
        return std.fmt.bufPrint(buf, "{s} (node {d}, field '{s}')", .{ phrase, fault.node.?, @tagName(f) }) catch phrase;
    }
    if (fault.node_name.len != 0) return std.fmt.bufPrint(buf, "{s} (node '{s}')", .{ phrase, fault.node_name }) catch phrase;
    return std.fmt.bufPrint(buf, "{s} (node {d})", .{ phrase, fault.node.? }) catch phrase;
}

/// Reads the record's own fields.
pub fn header(fields: Fields) DecodeError!Header {
    const root = try stringOf(fields, "root") orelse return error.Unreadable;
    const focus = try stringOf(fields, "focus");
    var enter: Enter = .none;
    if (try stringOf(fields, "enter")) |word| enter = std.meta.stringToEnum(Enter, word) orelse return error.UnknownValue;
    const index = indexOf(fields, "nodes") orelse return error.Unreadable;
    const nodes = (fields.listAt(index) catch return error.Unreadable) orelse return error.Unreadable;
    if (nodes.len > max_nodes) return error.TooManyNodes;
    const strings_at = indexOf(fields, "strings");
    const strings = if (strings_at) |i| fields.idAt(i) catch return error.Unreadable else null;
    return .{ .root = root, .focus = focus, .enter = enter, .nodes = nodes, .keys = strings_at != null, .strings = strings };
}

/// Reads node `i` of `head` and checks what it can show alone: its kind, its words, its numbers
/// and that every field it carries is one its kind takes. Where it sits in the tree is
/// `check`'s.
pub fn node(head: Header, i: u32, fault: *Fault) DecodeError!Node {
    const list = head.nodes;
    fault.* = .{ .node = i };
    const fields = (list.nestedAt(i) catch return error.Unreadable) orelse return error.Unreadable;

    const node_name = try stringOf(fields, "name") orelse return error.Unreadable;
    fault.node_name = node_name;
    if (node_name.len == 0) return error.EmptyName;
    if (node_name.len > max_name) {
        fault.node_name = "";
        return error.NameTooLong;
    }
    const kind_word = try stringOf(fields, "kind") orelse return error.Unreadable;
    fault.field = .kind;
    var out: Node = .{ .name = node_name, .kind = std.meta.stringToEnum(Kind, kind_word) orelse return error.UnknownKind };

    // Every field written must be one the kind takes.
    const allowed = fieldsOf(out.kind);
    for (fields.fields, 0..) |decl, index| {
        if (!fields.present(@intCast(index))) continue;
        // A field a later version added and this one does not know is not this check's.
        const which = std.meta.stringToEnum(NodeField, decl.name) orelse continue;
        if (!allowed.contains(which)) {
            fault.field = which;
            return error.FieldNotForKind;
        }
    }

    fault.field = .parent;
    out.parent = try stringOf(fields, "parent");
    fault.field = .axis;
    out.axis = try wordOf(Axis, fields, "axis");
    fault.field = .fill;
    out.fill = try wordOf(Fill, fields, "fill") orelse .none;
    fault.field = .@"align";
    out.@"align" = try wordOf(Align, fields, "align");
    if (out.kind.alignsText() and out.@"align" == .stretch) return error.UnknownValue;
    fault.field = .justify;
    out.justify = try wordOf(Justify, fields, "justify");
    fault.field = .tone;
    out.tone = try wordOf(Tone, fields, "tone") orelse .text;
    fault.field = .anchor;
    out.anchor = try wordOf(Anchor, fields, "anchor");

    inline for (.{ "width", "height", "min_width", "max_width", "padding", "gap" }) |field| {
        fault.field = @field(NodeField, field);
        if (try floatOf(fields, field)) |v| {
            if (!std.math.isFinite(v) or v < 0) return error.InvalidSize;
            @field(out, field) = v;
        }
    }
    fault.field = .min_width;
    if (out.min_width != null and out.max_width != null and out.min_width.? > out.max_width.?) return error.MinAboveMax;
    fault.field = .fill;
    if (out.width != null and (out.fill == .width or out.fill == .both)) return error.SizeAndFill;
    if (out.height != null and (out.fill == .height or out.fill == .both)) return error.SizeAndFill;

    fault.field = .weight;
    if (try floatOf(fields, "weight")) |v| {
        if (!std.math.isFinite(v) or v <= 0) return error.InvalidNumber;
        out.weight = v;
    }
    fault.field = .scale;
    if (try floatOf(fields, "scale")) |v| {
        if (!std.math.isFinite(v) or v <= 0) return error.InvalidNumber;
        out.scale = v;
    }
    inline for (.{ "offset_x", "offset_y" }) |field| {
        fault.field = @field(NodeField, field);
        if (try floatOf(fields, field)) |v| {
            if (!std.math.isFinite(v)) return error.InvalidNumber;
            @field(out, field) = v;
        }
    }
    inline for (.{ "min", "max" }) |field| {
        fault.field = @field(NodeField, field);
        if (try floatOf(fields, field)) |v| {
            if (!std.math.isFinite(v)) return error.InvalidNumber;
            @field(out, field) = v;
        }
    }
    fault.field = .step;
    if (try floatOf(fields, "step")) |v| {
        if (!std.math.isFinite(v) or v < 0) return error.InvalidNumber;
        out.step = v;
    }
    // Against the kernel's defaults, 0 and 1, when only one end is written.
    fault.field = if (out.min != null) .min else .max;
    if ((out.min != null or out.max != null) and !((out.min orelse 0) < (out.max orelse 1))) return error.InvalidRange;
    fault.field = .columns;
    if (try uintOf(fields, "columns")) |v| {
        if (v == 0 or v > max_columns) return error.InvalidNumber;
        out.columns = v;
    }
    fault.field = .rows;
    if (try uintOf(fields, "rows")) |v| {
        if (v == 0 or v > max_rows) return error.InvalidNumber;
        out.rows = v;
    }
    fault.field = .visible;
    if (try boolOf(fields, "visible")) |v| out.visible = v;
    fault.field = .enabled;
    if (try boolOf(fields, "enabled")) |v| out.enabled = v;

    inline for (.{ "text", "tooltip" }) |field| {
        fault.field = @field(NodeField, field);
        if (try stringOf(fields, field)) |raw| {
            if (raw.len > max_text) return error.TextTooLong;
            const text = Text.parse(raw, head.keys);
            if (text == .binding and text.binding.len == 0) return error.EmptyBinding;
            if (text == .key) {
                if (head.strings == null) return error.KeyWithoutStrings;
                if (!validKey(text.key)) return error.InvalidKey;
            }
            @field(out, field) = text;
        }
    }
    inline for (.{ "image", "icon" }) |field| {
        fault.field = @field(NodeField, field);
        if (try stringOf(fields, field)) |raw| {
            if (raw.len > max_text) return error.TextTooLong;
            @field(out, field) = raw;
        }
    }
    fault.field = null;
    return out;
}

/// The index of the node named `wanted` among the first `before` nodes of `list`, or null.
pub fn find(list: List, before: u32, wanted: []const u8) DecodeError!?u32 {
    var i: u32 = 0;
    while (i < before) : (i += 1) {
        const fields = (list.nestedAt(i) catch return error.Unreadable) orelse return error.Unreadable;
        const n = try stringOf(fields, "name") orelse return error.Unreadable;
        if (std.mem.eql(u8, n, wanted)) return i;
    }
    return null;
}

/// Checks a whole record: every node alone, then the tree they make. Allocates nothing, so the
/// compiler and a load run it alike, and its bounds are fixed by `max_nodes`.
pub fn check(fields: Fields, fault: *Fault) DecodeError!void {
    fault.* = .{};
    const head = try header(fields);
    const count = head.nodes.len;

    var names: [max_nodes][]const u8 = undefined;
    var kinds: [max_nodes]Kind = undefined;
    var parents: [max_nodes]?u16 = undefined;
    var depths: [max_nodes]u8 = undefined;
    var children: [max_nodes]u16 = @splat(0);
    var anchored: [max_nodes]bool = undefined;

    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const n = try node(head, i, fault);
        fault.* = .{ .node = i, .node_name = n.name };
        for (names[0..i]) |seen| if (std.mem.eql(u8, seen, n.name)) return error.DuplicateName;
        names[i] = n.name;
        kinds[i] = n.kind;
        anchored[i] = n.anchor != null;
        if (n.parent) |p| {
            fault.field = .parent;
            const parent: u32 = for (names[0..i], 0..) |seen, at| {
                if (std.mem.eql(u8, seen, p)) break @intCast(at);
            } else {
                // Named later is a different mistake from named nowhere, and says how to fix it.
                if (try laterIndex(head.nodes, i + 1, p)) return error.ParentNotEarlier;
                return error.UnknownParent;
            };
            if (!kinds[parent].isContainer()) return error.ChildUnderLeaf;
            if (depths[parent] >= max_depth) return error.TooDeep;
            parents[i] = @intCast(parent);
            depths[i] = depths[parent] + 1;
            children[parent] += 1;
            fault.field = .anchor;
            if (n.anchor != null and kinds[parent] != .overlay) return error.AnchorNotPlaced;
        } else {
            parents[i] = null;
            depths[i] = 1;
        }
    }

    fault.* = .{};
    const root = for (names[0..count], 0..) |seen, at| {
        if (std.mem.eql(u8, seen, head.root)) break at;
    } else return error.UnknownRoot;
    if (parents[root] != null) return error.RootHasParent;

    i = 0;
    while (i < count) : (i += 1) {
        fault.* = .{ .node = i, .node_name = names[i] };
        if (parents[i] == null and i != root) return error.SecondRoot;
        if ((kinds[i] == .scroll or kinds[i] == .repeat) and children[i] != 1) return error.NotOneChild;
    }

    fault.* = .{};
    if (head.focus) |focus| {
        const at = for (names[0..count], 0..) |seen, at| {
            if (std.mem.eql(u8, seen, focus)) break at;
        } else return error.UnknownFocus;
        if (!kinds[at].focusable()) return error.FocusNotFocusable;
    }
}

/// Whether a node at or after `from` is named `wanted`.
fn laterIndex(list: List, from: u32, wanted: []const u8) DecodeError!bool {
    var i = from;
    while (i < list.len) : (i += 1) {
        const fields = (list.nestedAt(i) catch return error.Unreadable) orelse return error.Unreadable;
        const n = try stringOf(fields, "name") orelse return error.Unreadable;
        if (std.mem.eql(u8, n, wanted)) return true;
    }
    return false;
}

/// `locale`'s rule for a string table's key: `[a-z0-9_.]`, 1 to `max_key` bytes.
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > max_key) return false;
    for (key) |c| switch (c) {
        'a'...'z', '0'...'9', '_', '.' => {},
        else => return false,
    };
    return true;
}

fn indexOf(fields: Fields, field: []const u8) ?u32 {
    for (fields.fields, 0..) |f, i| if (std.mem.eql(u8, f.name, field)) return @intCast(i);
    return null;
}

fn floatOf(fields: Fields, field: []const u8) DecodeError!?f32 {
    const i = indexOf(fields, field) orelse return null;
    const value = (fields.floatAt(i) catch return error.Unreadable) orelse return null;
    return @floatCast(value);
}

fn uintOf(fields: Fields, field: []const u8) DecodeError!?u32 {
    const i = indexOf(fields, field) orelse return null;
    const value = (fields.intAt(i) catch return error.Unreadable) orelse return null;
    return std.math.cast(u32, value) orelse error.InvalidNumber;
}

fn boolOf(fields: Fields, field: []const u8) DecodeError!?bool {
    const i = indexOf(fields, field) orelse return null;
    return fields.boolAt(i) catch return error.Unreadable;
}

fn stringOf(fields: Fields, field: []const u8) DecodeError!?[]const u8 {
    const i = indexOf(fields, field) orelse return null;
    return fields.stringAt(i) catch return error.Unreadable;
}

fn wordOf(comptime E: type, fields: Fields, field: []const u8) DecodeError!?E {
    const word = try stringOf(fields, field) orelse return null;
    return std.meta.stringToEnum(E, word) orelse error.UnknownValue;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

var fault_name: [max_name]u8 = undefined;

/// Compiles `source` and checks its one layout, returning the refusal or null.
fn refusal(source: []const u8, fault: *Fault) !?DecodeError {
    return refusalAgainst(ui_layout, source, fault);
}

/// `refusal`, compiled against `schema`: version 1 for an older package.
fn refusalAgainst(schema: Schema, source: []const u8, fault: *Fault) !?DecodeError {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    _ = try registry.register(gpa, schema);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    var doc = try data.parser.parse(gpa, "layouts.fdt", source, .{ .namespace = "t" }, &diags);
    defer doc.deinit(gpa);
    var package = try data.check.Package.init(gpa, "t:content", 1, .default);
    defer package.deinit(gpa);
    try package.addDocument(gpa, &doc, &registry, &diags);
    try testing.expect(!diags.failed);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try data.fpk.write(gpa, &package, &registry, &bytes);
    var reader = try data.fpk.Reader.open(gpa, bytes.items, .default);
    defer reader.deinit();
    const view = reader.record(0).?;
    const fields = reader.fieldsOf(view, reader.schemaFor(view.schema_id).?.*);
    // The fault's name is borrowed from the package's bytes, which go when this returns.
    defer {
        const n = @min(fault.node_name.len, fault_name.len);
        @memcpy(fault_name[0..n], fault.node_name[0..n]);
        fault.node_name = fault_name[0..n];
    }
    check(fields, fault) catch |err| {
        const refused: ?DecodeError = err;
        return refused;
    };
    return null;
}

fn layout(comptime head: []const u8, comptime nodes: []const u8) []const u8 {
    return "foundry:ui_layout t:layout { " ++ head ++ " nodes [ " ++ nodes ++ " ] }";
}

const panel = "{ name \"panel\" kind \"stack\" anchor \"center\" width 460 padding 18 gap 6 }";

test "a well-formed layout checks, and every kind and word is one the schema reads" {
    var fault: Fault = .{};
    const source = layout("root \"panel\" focus \"volume\" enter \"slide_up\"", panel ++
        \\ { name "heading" parent "panel" kind "label" text "@options" scale 2 align "center" }
        \\ { name "volume" parent "panel" kind "slider" text "@master_volume" tooltip "@volume_tip" min 0 max 1 step 0.05 }
        \\ { name "list" parent "panel" kind "scroll" height 200 fill "width" }
        \\ { name "rows" parent "list" kind "repeat" axis "vertical" gap 2 }
        \\ { name "row" parent "rows" kind "button" text "literal" }
        \\ { name "grid" parent "panel" kind "grid" columns 2 align "stretch" }
        \\ { name "notes" parent "grid" kind "text_area" rows 6 }
        \\ { name "picker" parent "grid" kind "radio_group" axis "horizontal" }
    );
    try testing.expectEqual(@as(?DecodeError, null), try refusal(source, &fault));
}

test "every refusal of game-ui.md §9.2 is named, with the node it was found in" {
    const Case = struct { head: []const u8 = "root \"panel\"", nodes: []const u8, err: DecodeError, node: ?[]const u8 = null };
    const cases = [_]Case{
        .{ .nodes = panel ++ " { name \"panel\" parent \"panel\" kind \"label\" }", .err = error.DuplicateName, .node = "panel" },
        .{ .nodes = panel ++ " { name \"\" parent \"panel\" kind \"label\" }", .err = error.EmptyName },
        .{ .nodes = panel ++ " { name \"a\" parent \"b\" kind \"label\" } { name \"b\" parent \"panel\" kind \"stack\" }", .err = error.ParentNotEarlier, .node = "a" },
        .{ .nodes = panel ++ " { name \"a\" parent \"nowhere\" kind \"label\" }", .err = error.UnknownParent, .node = "a" },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"window\" }", .err = error.UnknownKind, .node = "a" },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"button\" padding 4 }", .err = error.FieldNotForKind, .node = "a" },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" } { name \"b\" parent \"a\" kind \"label\" }", .err = error.ChildUnderLeaf, .node = "b" },
        .{ .nodes = panel ++ " { name \"s\" parent \"panel\" kind \"scroll\" }", .err = error.NotOneChild, .node = "s" },
        .{ .nodes = panel ++ " { name \"r\" parent \"panel\" kind \"repeat\" } { name \"x\" parent \"r\" kind \"label\" } { name \"y\" parent \"r\" kind \"label\" }", .err = error.NotOneChild, .node = "r" },
        .{ .head = "root \"nothing\"", .nodes = panel, .err = error.UnknownRoot },
        .{ .head = "root \"panel\" focus \"nothing\"", .nodes = panel, .err = error.UnknownFocus },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"spacer\" width -1 }", .err = error.InvalidSize, .node = "a" },
        // `.fdt` has no spelling for a non-finite number, so a negative padding stands for both.
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"stack\" padding -2 }", .err = error.InvalidSize, .node = "a" },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"spacer\" min_width 10 max_width 5 }", .err = error.MinAboveMax, .node = "a" },
    };
    for (cases) |case| {
        var fault: Fault = .{};
        const source = try std.mem.concat(testing.allocator, u8, &.{ "foundry:ui_layout t:layout { ", case.head, " nodes [ ", case.nodes, " ] }" });
        defer testing.allocator.free(source);
        const got = try refusal(source, &fault);
        testing.expectEqual(@as(?DecodeError, case.err), got) catch |err| {
            std.debug.print("expected {t} for: {s}\n", .{ case.err, case.nodes });
            return err;
        };
        if (case.node) |n| try testing.expectEqualStrings(n, fault.node_name);
    }
}

test "the bounds: more than 512 nodes, and a tree deeper than 32" {
    var fault: Fault = .{};
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "foundry:ui_layout t:layout { root \"n0\" nodes [ { name \"n0\" kind \"stack\" }");
    for (1..max_nodes + 1) |i| try text.print(testing.allocator, " {{ name \"n{d}\" parent \"n0\" kind \"spacer\" }}", .{i});
    try text.appendSlice(testing.allocator, " ] }");
    try testing.expectEqual(@as(?DecodeError, error.TooManyNodes), try refusal(text.items, &fault));

    text.clearRetainingCapacity();
    try text.appendSlice(testing.allocator, "foundry:ui_layout t:layout { root \"n0\" nodes [ { name \"n0\" kind \"stack\" }");
    for (1..max_depth) |i| try text.print(testing.allocator, " {{ name \"n{d}\" parent \"n{d}\" kind \"stack\" }}", .{ i, i - 1 });
    // Exactly 32 deep checks; one more does not.
    {
        const deep = try std.mem.concat(testing.allocator, u8, &.{ text.items, " ] }" });
        defer testing.allocator.free(deep);
        try testing.expectEqual(@as(?DecodeError, null), try refusal(deep, &fault));
    }
    try text.print(testing.allocator, " {{ name \"n{d}\" parent \"n{d}\" kind \"stack\" }}", .{ max_depth, max_depth - 1 });
    try text.appendSlice(testing.allocator, " ] }");
    try testing.expectEqual(@as(?DecodeError, error.TooDeep), try refusal(text.items, &fault));
    try testing.expectEqualStrings("n32", fault.node_name);
}

test "what one node shows alone: words, numbers, fills, anchors, bindings and the root" {
    const Case = struct { head: []const u8 = "root \"panel\"", nodes: []const u8, err: DecodeError };
    const cases = [_]Case{
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"stack\" axis \"diagonal\" }", .err = error.UnknownValue },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" tone \"loud\" }", .err = error.UnknownValue },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"button\" tone \"dim\" }", .err = error.FieldNotForKind },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" align \"stretch\" }", .err = error.UnknownValue },
        .{ .head = "root \"panel\" enter \"spin\"", .nodes = panel, .err = error.UnknownValue },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"spacer\" width 10 fill \"both\" }", .err = error.SizeAndFill },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"spacer\" fill \"width\" weight 0 }", .err = error.InvalidNumber },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" scale -1 }", .err = error.InvalidNumber },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"grid\" columns 0 }", .err = error.InvalidNumber },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"text_area\" rows 0 }", .err = error.InvalidNumber },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"slider\" min 1 max 1 }", .err = error.InvalidRange },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"slider\" min 2 }", .err = error.InvalidRange },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"@\" }", .err = error.EmptyBinding },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" anchor \"top\" }", .err = error.AnchorNotPlaced },
        .{ .nodes = panel ++ " { name \"a\" kind \"label\" }", .err = error.SecondRoot },
        .{ .head = "root \"a\"", .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" }", .err = error.RootHasParent },
        .{ .head = "root \"panel\" focus \"a\"", .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" }", .err = error.FocusNotFocusable },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"stack\" text \"words\" }", .err = error.FieldNotForKind },
        .{ .nodes = panel ++ " { name \"a123456789a123456789a123456789a123456789a123456789a123456789abcde\" parent \"panel\" kind \"label\" }", .err = error.NameTooLong },
    };
    for (cases) |case| {
        var fault: Fault = .{};
        const source = try std.mem.concat(testing.allocator, u8, &.{ "foundry:ui_layout t:layout { ", case.head, " nodes [ ", case.nodes, " ] }" });
        defer testing.allocator.free(source);
        testing.expectEqual(@as(?DecodeError, case.err), try refusal(source, &fault)) catch |err| {
            std.debug.print("expected {t} for: {s}\n", .{ case.err, case.nodes });
            return err;
        };
    }
    // An anchored child of an overlay, and an anchored root, are what anchors are for.
    var fault: Fault = .{};
    try testing.expectEqual(@as(?DecodeError, null), try refusal(layout("root \"o\"", "{ name \"o\" kind \"overlay\" anchor \"center\" } { name \"a\" parent \"o\" kind \"label\" anchor \"bottom\" offset_y -40 text \"@@literal\" }"), &fault));
}

test "text is a literal, a binding, or a literal escaped with @@" {
    for ([_]bool{ false, true }) |keys| {
        try testing.expectEqualStrings("plain", Text.parse("plain", keys).literal);
        try testing.expectEqualStrings("options", Text.parse("@options", keys).binding);
        try testing.expectEqualStrings("@home", Text.parse("@@home", keys).literal);
        try testing.expectEqualStrings("", Text.parse("", keys).literal);
    }
}

test "since version 2, #key is a key and ## a literal #; in version 1 both are literal" {
    try testing.expectEqualStrings("menu.play", Text.parse("#menu.play", true).key);
    try testing.expectEqualStrings("#1 seed", Text.parse("##1 seed", true).literal);
    try testing.expectEqualStrings("", Text.parse("#", true).key);
    try testing.expectEqualStrings("#menu.play", Text.parse("#menu.play", false).literal);
    try testing.expectEqualStrings("##1 seed", Text.parse("##1 seed", false).literal);
}

test "a #key needs a strings domain and a key's shape; a version 1 record reads it as words" {
    const head = "root \"panel\" strings t:strings";
    const cases = [_]struct { head: []const u8 = head, nodes: []const u8, err: ?DecodeError }{
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"#menu.play\" tooltip \"#menu.play_tip\" }", .err = null },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"##1 seed\" }", .err = null },
        .{ .head = "root \"panel\"", .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"#menu.play\" }", .err = error.KeyWithoutStrings },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"#\" }", .err = error.InvalidKey },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"#Menu Play\" }", .err = error.InvalidKey },
        .{ .nodes = panel ++ " { name \"a\" parent \"panel\" kind \"button\" tooltip \"#a123456789a123456789a123456789a123456789a123456789a123456789abcde\" }", .err = error.InvalidKey },
    };
    for (cases) |case| {
        var fault: Fault = .{};
        const source = try std.mem.concat(testing.allocator, u8, &.{ "foundry:ui_layout t:layout { ", case.head, " nodes [ ", case.nodes, " ] }" });
        defer testing.allocator.free(source);
        testing.expectEqual(case.err, try refusal(source, &fault)) catch |err| {
            std.debug.print("for: {s}\n", .{case.nodes});
            return err;
        };
    }
    // The node and field are named.
    var fault: Fault = .{};
    _ = try refusal(layout("root \"panel\" strings t:strings", panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"#Bad\" }"), &fault);
    var buf: [192]u8 = undefined;
    try testing.expectEqualStrings(
        "has a #key that is not a dotted lowercase name (a-z, 0-9, _ and .) of 1 to 64 bytes (node 'a', field 'text')",
        describeAt(error.InvalidKey, fault, &buf),
    );
    // Compiled against version 1, `#Menu Play` is words and needs no domain.
    try testing.expectEqual(@as(?DecodeError, null), try refusalAgainst(ui_layout_v1, layout("root \"panel\"", panel ++ " { name \"a\" parent \"panel\" kind \"label\" text \"#Menu Play\" }"), &fault));
}

test "a refusal says where it was found" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings(
        "has a field on a node whose kind takes none (node 'back', field 'padding')",
        describeAt(error.FieldNotForKind, .{ .node = 3, .node_name = "back", .field = .padding }, &buf),
    );
    try testing.expectEqualStrings("has a root that names no node", describeAt(error.UnknownRoot, .{}, &buf));
}
