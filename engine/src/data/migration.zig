//! Converting values written against an older schema version into the current one
//! (`docs/design/saves.md` §4, ADR-0103).
//!
//! **One shape for every file that outlives a build.** A preference file (`app.settings`) and
//! a save's component blocks (`scene.save`) both hold field values laid against a schema that
//! may since have changed. A change that only appends defaulted fields needs nothing: the
//! reader lays the old block against the schema it was written with. Anything else (a
//! rename, a retype, a split, a unit change) is ordinary code over the old version's values,
//! registered per old version and walked in order.
//!
//! There is no generic schema diff. A framework guessing at intent would guess wrong exactly
//! when a field changed meaning rather than shape, and that is when a migration matters.
//!
//! It lives in `data` because both of its users sit above it and neither may see the other:
//! `app` cannot see `scene`, and `scene` cannot see `app`.

const std = @import("std");
const schema_mod = @import("schema.zig");
const value_mod = @import("value.zig");

const Allocator = std.mem.Allocator;
const Schema = schema_mod.Schema;
const Value = value_mod.Value;

/// One step of a schema's history: how values written at `from.version` become values of
/// the next version.
///
/// A schema's owner lists one per older version, oldest first, ending at the version before
/// its current one.
pub const Migration = struct {
    /// The schema values at this step were written against, exactly as it was.
    from: Schema,
    /// Fills `new`, one slot per field of the next version and all null on entry, from
    /// `old`, one slot per field of `from`. Anything it allocates comes from `arena`, which
    /// lives as long as the values do.
    ///
    /// **Pure.** It sees one value and returns one: no other record, no clock, no world. A
    /// conversion that cannot be expressed leaves a required slot null or fills one with the
    /// wrong type, and the caller's encoding against the next schema refuses it.
    convert: *const fn (arena: Allocator, old: []const ?Value, new: []?Value) Allocator.Error!void,
};

/// The chain from `version` to `target`, or null when `migrations` cannot make that walk:
/// no step starts there, a step is missing, a step names another schema, or the last step
/// does not end at `target.version`.
pub fn chainFrom(migrations: []const Migration, target: Schema, version: u32) ?[]const Migration {
    const start = for (migrations, 0..) |m, i| {
        if (m.from.version == version) break i;
    } else return null;
    const chain = migrations[start..];
    for (chain, 0..) |m, i| {
        if (!m.from.id.eql(target.id)) return null;
        if (m.from.version != version + i) return null;
    }
    if (chain[chain.len - 1].from.version + 1 != target.version) return null;
    return chain;
}

/// Walks `chain` from `values`, one slot per field of `chain[0].from`, to values of
/// `target`, one slot per field. Everything is allocated in `arena`.
pub fn walk(
    arena: Allocator,
    chain: []const Migration,
    target: Schema,
    values: []const ?Value,
) Allocator.Error![]const ?Value {
    var current = values;
    for (chain, 0..) |step, i| {
        const next = if (i + 1 < chain.len) chain[i + 1].from else target;
        const converted = try arena.alloc(?Value, next.fields.len);
        @memset(converted, null);
        try step.convert(arena, current, converted);
        current = converted;
    }
    return current;
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const id = @import("id.zig");

fn testSchema(version: u32, fields: []const schema_mod.Field) Schema {
    return .{ .id = id.SchemaId.parse("test:thing") catch unreachable, .version = version, .fields = fields };
}

const v1_fields = [_]schema_mod.Field{.{ .name = "hp", .type = .i32 }};
const v2_fields = [_]schema_mod.Field{.{ .name = "health", .type = .i32 }};
const v3_fields = [_]schema_mod.Field{ .{ .name = "health", .type = .f32 }, .{ .name = "max", .type = .f32 } };

fn renameHp(_: Allocator, old: []const ?Value, new: []?Value) Allocator.Error!void {
    new[0] = old[0];
}

fn toFloat(_: Allocator, old: []const ?Value, new: []?Value) Allocator.Error!void {
    const hp: f64 = @floatFromInt(old[0].?.int);
    new[0] = .{ .float = hp };
    new[1] = .{ .float = 100 };
}

const history = [_]Migration{
    .{ .from = testSchema(1, &v1_fields), .convert = renameHp },
    .{ .from = testSchema(2, &v2_fields), .convert = toFloat },
};

test "a chain is found from any older version and walked to the current one" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const target = testSchema(3, &v3_fields);

    const from_one = chainFrom(&history, target, 1).?;
    try testing.expectEqual(@as(usize, 2), from_one.len);
    const out = try walk(arena.allocator(), from_one, target, &.{Value{ .int = 42 }});
    try testing.expectEqual(@as(usize, 2), out.len);
    try testing.expectEqual(@as(f64, 42), out[0].?.float);
    try testing.expectEqual(@as(f64, 100), out[1].?.float);

    const from_two = chainFrom(&history, target, 2).?;
    try testing.expectEqual(@as(usize, 1), from_two.len);
}

test "a chain that cannot reach the target is no chain" {
    const target = testSchema(3, &v3_fields);
    // No step starts at version 3, which is current, or at an unknown 0.
    try testing.expect(chainFrom(&history, target, 3) == null);
    try testing.expect(chainFrom(&history, target, 0) == null);
    // A gap: version 1's step alone does not reach version 3.
    try testing.expect(chainFrom(history[0..1], target, 1) == null);
    // A step that names another schema.
    var other = history;
    other[1].from.id = id.SchemaId.parse("test:other") catch unreachable;
    try testing.expect(chainFrom(&other, target, 1) == null);
    // A target past the last step.
    try testing.expect(chainFrom(&history, testSchema(4, &v3_fields), 1) == null);
}
