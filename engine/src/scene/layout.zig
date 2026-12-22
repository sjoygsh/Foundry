//! Components saved by layout (`docs/design/saves.md` §5, §6, ADR-0104).
//!
//! A component type `derive.zig` makes from a Zig struct knows its own fields. One a native mod
//! registers is raw C storage, and one a package declares in content has no struct at all. Both
//! become savable the same way: a **layout** says where each field of the type's schema sits in
//! the component's bytes, and the engine reads and writes the bytes under it. Nothing the mod
//! wrote runs during a save or a load.
//!
//! - **A native layout** gives each top-level field's `offsetof`. A `nested` field's own fields
//!   sit where a C compiler puts a struct of them: each at its natural alignment, in order, the
//!   struct rounded to its widest field. That is what C does for a struct of these types, so a
//!   mod writes an ordinary nested struct and nothing more.
//! - **A record component's layout** is computed the same way for the whole schema (`natural`).
//!
//! **Fixed-size fields only.** A struct holds `bool` (one byte, 0 or 1), the integer and float
//! types, `id` (a `u64` content ID) and nested blocks of those. A `string` or `list` needs
//! storage the struct does not own, so a layout naming one is refused. That is a design limit,
//! not a deferral (§5): variable data belongs in a package's storage, or in content named by ID.
//!
//! **The bytes are untrusted on the way out too.** A mod wrote them, so a `bool` that is not 0
//! or 1, or a float that is not finite, refuses the save (`ComponentNotSerializable`) rather than
//! writing a value no reader should believe. Every read is unaligned-safe, so a layout that
//! passed its checks never makes a misaligned access either.

const std = @import("std");
const core = @import("core");
const data = @import("data");

const component = @import("component.zig");

const Allocator = std.mem.Allocator;
const ComponentTypeInfo = component.ComponentTypeInfo;
const Field = data.Field;
const FieldType = data.FieldType;

/// One field's place in a native component, as a mod gives it.
pub const FieldLayout = struct {
    /// A top-level field of the type's schema, by name.
    name: []const u8,
    offset: u32,
};

/// Why a layout was refused. Each names the mistake, because a mod author reads it.
pub const LayoutError = error{
    /// A field of the schema has no entry.
    LayoutMissingField,
    /// An entry names a field the schema does not have.
    LayoutUnknownField,
    /// Two entries name one field.
    LayoutFieldTwice,
    /// A field's bytes run past the component's size.
    LayoutOutOfBounds,
    /// A field's offset is not a multiple of its alignment.
    LayoutMisaligned,
    /// Two fields share bytes.
    LayoutOverlap,
    /// A `string` or `list` field, here or inside a nested one, which a struct cannot hold.
    LayoutVariableSize,
};

/// A field's size and alignment in a C struct, or null for one a struct cannot hold.
pub fn fixedSize(t: FieldType) ?struct { size: u32, alignment: u32 } {
    return switch (t) {
        .bool => .{ .size = 1, .alignment = 1 },
        .i32, .u32, .f32 => .{ .size = 4, .alignment = 4 },
        .i64, .u64, .f64, .id => .{ .size = 8, .alignment = 8 },
        .string, .list => null,
        .nested => |fields| blk: {
            const n = naturalShape(fields) orelse break :blk null;
            break :blk .{ .size = n.size, .alignment = n.alignment };
        },
    };
}

const Shape = struct { size: u32, alignment: u32 };

fn naturalShape(fields: []const Field) ?Shape {
    var at: u32 = 0;
    var alignment: u32 = 1;
    for (fields) |f| {
        const s = fixedSize(f.type) orelse return null;
        at = std.mem.alignForward(u32, at, s.alignment) + s.size;
        alignment = @max(alignment, s.alignment);
    }
    return .{ .size = std.mem.alignForward(u32, at, alignment), .alignment = alignment };
}

/// The `index`-th field's offset in a natural struct of `fields`. Called only on fields
/// `naturalShape` accepted.
fn naturalOffset(fields: []const Field, index: usize) u32 {
    var at: u32 = 0;
    for (fields[0 .. index + 1], 0..) |f, i| {
        const s = fixedSize(f.type).?;
        at = std.mem.alignForward(u32, at, s.alignment);
        if (i == index) return at;
        at += s.size;
    }
    unreachable;
}

/// Where each top-level field of a schema sits, validated. Owned by whoever built it.
pub const Layout = struct {
    fields: []const Field,
    /// One per field, in schema order.
    offsets: []const u32,
    size: u32,
    alignment: u32,

    /// Writes the struct at `bytes` into `block`, laid against `fields`. Refuses a `bool`
    /// byte past 1 and a non-finite float (`ValueTypeMismatch`).
    pub fn write(self: Layout, bytes: [*]const u8, block: data.fpk.Block) component.SerializeError!void {
        for (self.fields, self.offsets, 0..) |f, at, i| {
            if (i >= block.fields.len) break;
            try writeField(f.type, bytes + at, block, i);
        }
    }

    /// Fills the struct at `out` from `fields`, leaving any field the block lacks as it was.
    pub fn read(self: Layout, fields: data.fpk.Fields, out: [*]u8) component.DeserializeError!void {
        const count = fields.count();
        for (self.fields, self.offsets, 0..) |f, at, i| {
            if (i >= count) break;
            try readField(f.type, out + at, fields, @intCast(i));
        }
    }
};

/// Validates a native layout against `fields`, the schema's, for a component of `size` bytes.
pub fn build(arena: Allocator, fields: []const Field, entries: []const FieldLayout, size: u32) (LayoutError || Allocator.Error)!Layout {
    const offsets = try arena.alloc(u32, fields.len);
    const seen = try arena.alloc(bool, fields.len);
    @memset(seen, false);
    var alignment: u32 = 1;
    for (entries) |entry| {
        const index = for (fields, 0..) |f, i| {
            if (std.mem.eql(u8, f.name, entry.name)) break i;
        } else return error.LayoutUnknownField;
        if (seen[index]) return error.LayoutFieldTwice;
        seen[index] = true;
        const s = fixedSize(fields[index].type) orelse return error.LayoutVariableSize;
        if (@as(u64, entry.offset) + s.size > size) return error.LayoutOutOfBounds;
        if (entry.offset % s.alignment != 0) return error.LayoutMisaligned;
        offsets[index] = entry.offset;
        alignment = @max(alignment, s.alignment);
    }
    for (seen) |s| if (!s) return error.LayoutMissingField;
    // Overlap: every pair, which a schema's few fields make cheap and a sort would only hide.
    for (fields, offsets, 0..) |a, a_at, i| {
        const a_end = a_at + fixedSize(a.type).?.size;
        for (fields[i + 1 ..], offsets[i + 1 ..]) |b, b_at| {
            const b_end = b_at + fixedSize(b.type).?.size;
            if (a_at < b_end and b_at < a_end) return error.LayoutOverlap;
        }
    }
    return .{ .fields = fields, .offsets = offsets, .size = size, .alignment = alignment };
}

/// The layout a C compiler would give a struct of `fields`: a record component's (§6).
pub fn natural(arena: Allocator, fields: []const Field) (LayoutError || Allocator.Error)!Layout {
    const shape = naturalShape(fields) orelse return error.LayoutVariableSize;
    const offsets = try arena.alloc(u32, fields.len);
    for (offsets, 0..) |*o, i| o.* = naturalOffset(fields, i);
    return .{ .fields = fields, .offsets = offsets, .size = shape.size, .alignment = shape.alignment };
}

/// What a layout type's codec carries: its layout, and the registration's own `ctx`,
/// `construct` and `destruct`, which it forwards, so a native mod's hooks still see their
/// context.
const Codec = struct {
    layout: Layout,
    inner_ctx: ?*anyopaque,
    construct: ?*const fn (ctx: ?*anyopaque, out: [*]u8) void,
    destruct: ?*const fn (ctx: ?*anyopaque, component: [*]u8) void,

    fn of(ctx: ?*anyopaque) *const Codec {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn constructFwd(ctx: ?*anyopaque, out: [*]u8) void {
        const self = of(ctx);
        if (self.construct) |f| f(self.inner_ctx, out) else @memset(out[0..self.layout.size], 0);
    }

    fn destructFwd(ctx: ?*anyopaque, bytes: [*]u8) void {
        const self = of(ctx);
        if (self.destruct) |f| f(self.inner_ctx, bytes);
    }

    fn serialize(ctx: ?*anyopaque, bytes: [*]const u8, block: data.fpk.Block) component.SerializeError!void {
        return of(ctx).layout.write(bytes, block);
    }

    fn deserialize(ctx: ?*anyopaque, fields: data.fpk.Fields, out: [*]u8) component.DeserializeError!void {
        return of(ctx).layout.read(fields, out);
    }
};

fn writeField(t: FieldType, at: [*]const u8, block: data.fpk.Block, index: usize) component.SerializeError!void {
    switch (t) {
        .bool => {
            // Untrusted: anything but 0 or 1 is not a C `bool` this engine will write down.
            if (at[0] > 1) return error.ValueTypeMismatch;
            try block.set(index, .{ .bool = at[0] == 1 });
        },
        .i32 => try block.set(index, .{ .int = std.mem.readInt(i32, at[0..4], .little) }),
        .u32 => try block.set(index, .{ .int = std.mem.readInt(u32, at[0..4], .little) }),
        .i64 => try block.set(index, .{ .int = std.mem.readInt(i64, at[0..8], .little) }),
        .u64 => try block.set(index, .{ .int = std.mem.readInt(u64, at[0..8], .little) }),
        .f32 => {
            const v: f32 = @bitCast(std.mem.readInt(u32, at[0..4], .little));
            if (!std.math.isFinite(v)) return error.ValueTypeMismatch;
            try block.set(index, .{ .float = v });
        },
        .f64 => {
            const v: f64 = @bitCast(std.mem.readInt(u64, at[0..8], .little));
            if (!std.math.isFinite(v)) return error.ValueTypeMismatch;
            try block.set(index, .{ .float = v });
        },
        .id => try block.set(index, .{ .id = .{ .hash = std.mem.readInt(u64, at[0..8], .little) } }),
        .nested => |fields| {
            const inner = try block.nested(index);
            for (fields, 0..) |f, i| try writeField(f.type, at + naturalOffset(fields, i), inner, i);
        },
        // A layout with one of these was refused when it was built.
        .string, .list => unreachable,
    }
}

fn readField(t: FieldType, out: [*]u8, fields: data.fpk.Fields, index: u32) component.DeserializeError!void {
    switch (t) {
        .bool => if (try fields.boolAt(index)) |v| {
            out[0] = @intFromBool(v);
        },
        .i32 => try readInt(i32, out, fields, index),
        .u32 => try readInt(u32, out, fields, index),
        .i64 => try readInt(i64, out, fields, index),
        .u64 => try readInt(u64, out, fields, index),
        .f32 => if (try fields.floatAt(index)) |v| {
            const f: f32 = @floatCast(v);
            std.mem.writeInt(u32, out[0..4], @bitCast(f), .little);
        },
        .f64 => if (try fields.floatAt(index)) |v| {
            std.mem.writeInt(u64, out[0..8], @bitCast(v), .little);
        },
        .id => if (try fields.idAt(index)) |v| {
            std.mem.writeInt(u64, out[0..8], v.hash, .little);
        },
        .nested => |inner_fields| if (try fields.nestedAt(index)) |inner| {
            const count = inner.count();
            for (inner_fields, 0..) |f, i| {
                if (i >= count) break;
                try readField(f.type, out + naturalOffset(inner_fields, i), inner, @intCast(i));
            }
        },
        .string, .list => unreachable,
    }
}

fn readInt(comptime T: type, out: [*]u8, fields: data.fpk.Fields, index: u32) component.DeserializeError!void {
    const v = try fields.intAt(index) orelse return;
    const n = std.math.cast(T, v) orelse return error.ValueOutOfRange;
    std.mem.writeInt(T, out[0..@sizeOf(T)], n, .little);
}

/// `info` made savable by `layout`: its `serialize` and `deserialize` are the engine's, and
/// its own `ctx`, `construct` and `destruct` are forwarded. The codec is allocated in `arena`,
/// which must outlive the registration (a world's arena does).
pub fn componentType(arena: Allocator, info: ComponentTypeInfo, layout: Layout) Allocator.Error!ComponentTypeInfo {
    const codec = try arena.create(Codec);
    codec.* = .{ .layout = layout, .inner_ctx = info.ctx, .construct = info.construct, .destruct = info.destruct };
    var out = info;
    out.ctx = codec;
    out.construct = &Codec.constructFwd;
    out.destruct = if (info.destruct != null) &Codec.destructFwd else null;
    out.serialize = &Codec.serialize;
    out.deserialize = &Codec.deserialize;
    return out;
}

/// The layout a registered type was made with, or null for a type not built by
/// `componentType` (a derived Zig type, or a native type with its own codec). A field's place
/// in the struct is published from this, so a converter can fill a struct it did not declare.
pub fn layoutOf(info: *const component.Registration) ?*const Layout {
    if (info.serialize != &Codec.serialize) return null;
    return &Codec.of(info.ctx).layout;
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;

const flat = [_]Field{
    .{ .name = "speed", .type = .f32 },
    .{ .name = "turns", .type = .u32 },
    .{ .name = "on", .type = .bool },
};

test "a native layout is refused for each mistake, by name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const good = [_]FieldLayout{ .{ .name = "speed", .offset = 0 }, .{ .name = "turns", .offset = 4 }, .{ .name = "on", .offset = 8 } };
    const ok = try build(a, &flat, &good, 12);
    try testing.expectEqualSlices(u32, &.{ 0, 4, 8 }, ok.offsets);
    try testing.expectEqual(@as(u32, 4), ok.alignment);

    try testing.expectError(error.LayoutMissingField, build(a, &flat, good[0..2], 12));
    try testing.expectError(error.LayoutUnknownField, build(a, &flat, &(good ++ [_]FieldLayout{.{ .name = "spin", .offset = 9 }}), 12));
    try testing.expectError(error.LayoutFieldTwice, build(a, &flat, &(good ++ [_]FieldLayout{.{ .name = "on", .offset = 9 }}), 12));
    try testing.expectError(error.LayoutOutOfBounds, build(a, &flat, &good, 8));
    const misaligned = [_]FieldLayout{ .{ .name = "speed", .offset = 0 }, .{ .name = "turns", .offset = 6 }, .{ .name = "on", .offset = 10 } };
    try testing.expectError(error.LayoutMisaligned, build(a, &flat, &misaligned, 12));
    const overlap = [_]FieldLayout{ .{ .name = "speed", .offset = 0 }, .{ .name = "turns", .offset = 4 }, .{ .name = "on", .offset = 5 } };
    try testing.expectError(error.LayoutOverlap, build(a, &flat, &overlap, 12));

    const with_string = [_]Field{ .{ .name = "speed", .type = .f32 }, .{ .name = "label", .type = .string } };
    try testing.expectError(error.LayoutVariableSize, build(a, &with_string, &.{ .{ .name = "speed", .offset = 0 }, .{ .name = "label", .offset = 8 } }, 16));
    const elem: FieldType = .u32;
    const inner = [_]Field{.{ .name = "items", .type = .{ .list = &elem } }};
    const with_list = [_]Field{.{ .name = "bag", .type = .{ .nested = &inner } }};
    try testing.expectError(error.LayoutVariableSize, build(a, &with_list, &.{.{ .name = "bag", .offset = 0 }}, 16));
    try testing.expectError(error.LayoutVariableSize, natural(a, &with_list));
}

test "a natural layout is a C struct's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const point = [_]Field{ .{ .name = "x", .type = .f32 }, .{ .name = "y", .type = .f32 } };
    const fields = [_]Field{
        .{ .name = "on", .type = .bool },
        .{ .name = "at", .type = .{ .nested = &point } },
        .{ .name = "tick", .type = .i64 },
        .{ .name = "colour", .type = .id },
        .{ .name = "hp", .type = .u32 },
    };
    const C = extern struct { on: bool, at: extern struct { x: f32, y: f32 }, tick: i64, colour: u64, hp: u32 };
    const l = try natural(arena.allocator(), &fields);
    try testing.expectEqualSlices(u32, &.{ @offsetOf(C, "on"), @offsetOf(C, "at"), @offsetOf(C, "tick"), @offsetOf(C, "colour"), @offsetOf(C, "hp") }, l.offsets);
    try testing.expectEqual(@as(u32, @sizeOf(C)), l.size);
    try testing.expectEqual(@as(u32, @alignOf(C)), l.alignment);
}
