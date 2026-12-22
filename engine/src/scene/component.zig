//! Component types: what one is, and what the world keeps about it.
//!
//! ADR-0010's binding constraint is that component types are registered **at runtime** and
//! storage is type-erased, because a `comptime` component set — the natural and fastest
//! thing to write in Zig — makes mod-defined components impossible. Native code registers
//! through a `comptime` helper that *produces* one of these structs; a mod registers the
//! same structure through the C ABI at M7. The registry cannot tell them apart, which is
//! what I6 is asking for.
//!
//! **A component type is a schema** (`entity-storage.md` §3). Its identity is a `SchemaId`,
//! its fields are a `data.Schema`, and its versioning, checking and defaults are the ones
//! `data` already implements and tests. A separate component-type ID space would have to be
//! kept in lockstep with a schema for anything ever saved or authored, and "kept in
//! lockstep" is a synonym for "eventually diverges".
//!
//! Design: `docs/design/entity-storage.md` §3 and §6.

const std = @import("std");
const core = @import("core");
const data = @import("data");

/// What writing a component's fields can fail with.
///
/// A serializer is writing bytes the engine itself produced, so `ValueTypeMismatch` means
/// the component type's schema disagrees with the struct behind it — a registration bug,
/// not a data one. It is returned rather than asserted because a mod supplies both halves
/// and neither is ours to assert about.
pub const SerializeError = data.fpk.BlockError;

/// Writes a component's bytes into a field block.
///
/// The mirror of `DeserializeFn`, and deliberately the same shape: `block` is laid out by
/// the component type's own schema, so what this writes is what that reads. A field left
/// unset reads back absent, which is exactly what an older schema version's missing field
/// looks like — so the two directions agree about "not there" without either having to
/// know the other's version.
pub const SerializeFn = *const fn (
    ctx: ?*anyopaque,
    component: [*]const u8,
    block: data.fpk.Block,
) SerializeError!void;

pub const DeserializeError = error{
    /// A value the record holds that the component's field cannot represent — a `u32`
    /// field whose record says 5,000,000,000. Untrusted input, so it is refused rather
    /// than truncated.
    ValueOutOfRange,
} || data.fpk.ReadError;

/// Fills a component's bytes from a record's fields.
///
/// **Untrusted:** the fields came from a package or a save, and a field the schema says is
/// there may be absent, out of range, or a shape the block does not actually hold. Absence
/// is not an error — an omitted optional field and a field added in a later schema version
/// both arrive that way, and the value already in `out` is the right answer for both.
pub const DeserializeFn = *const fn (
    ctx: ?*anyopaque,
    fields: data.fpk.Fields,
    out: [*]u8,
) DeserializeError!void;

/// Phantom tag for `ComponentType` (I1).
pub const ComponentTypes = opaque {};

/// A registered component type.
///
/// A handle rather than a bare index, even though nothing unregisters a type today and so
/// nothing can go stale. Two reasons, and the second is the real one: it costs four bytes
/// and reuses a pool the engine already tests, and **unloading a mod unregisters its
/// component types**, at which point every index held anywhere becomes a dangling
/// reference and the generation is the thing that catches it. Adding the generation
/// afterwards would mean revisiting every holder.
///
/// Because nothing is ever removed, `index` is dense and is exactly the position of the
/// type's storage. That is an implementation convenience this module may rely on and no
/// caller may.
pub const ComponentType = core.Handle(ComponentTypes);

/// Everything the engine needs to store, construct, destroy and eventually serialize a
/// component type, described at runtime.
///
/// Deliberately C-ABI-shaped ahead of M7 (ADR-0004): `ctx` rather than a closure, plain
/// function pointers, no Zig-only types in the fields a mod would have to fill in.
pub const ComponentTypeInfo = struct {
    /// Identity and serialized shape, in one value so a component type cannot disagree
    /// with itself. Registration hands this to `data.Registry`, where the ordinary rules
    /// apply — additive versioning, no two packages disagreeing about one schema.
    schema: data.Schema,

    /// The authored spelling of `schema.id`, for diagnostics. Copied at registration, so
    /// a mod's string does not have to outlive the call.
    name: []const u8,

    /// Bytes per component. **Zero is legal and means a marker** — a component that
    /// records only that an entity has it. Storage keeps presence and no bytes, and such
    /// a type ordinarily declares an empty schema, since there is nothing to save.
    size: u32,
    /// A power of two, at least 1. For a native type this is `@alignOf` and the registry
    /// checks it against the Zig type it was derived from.
    alignment: u32,

    ctx: ?*anyopaque = null,
    /// Optional. Absent means zero-initialised is a valid component.
    construct: ?*const fn (ctx: ?*anyopaque, out: [*]u8) void = null,
    /// Optional. Absent means the component owns nothing that needs releasing.
    destruct: ?*const fn (ctx: ?*anyopaque, component: [*]u8) void = null,
    /// Optional. Absent means the type cannot be built from data: content naming it is
    /// refused rather than silently producing a zeroed component. `componentType` always
    /// supplies one; a hand-written registration for something purely internal need not.
    deserialize: ?DeserializeFn = null,
    /// Optional. Absent means the type is **not saved**: a world written to a file leaves
    /// it out, and reloading produces entities without it. That is the right default for
    /// a derived cache or a frame-local marker, and it is a decision the type makes rather
    /// than one the save format makes for it.
    serialize: ?SerializeFn = null,
    /// The schema's history, oldest first, for versions whose change was not additive
    /// (`data.Migration`, `saves.md` §4). A save holding components at one of those versions
    /// is converted through the chain before `deserialize` sees it. Borrowed for the
    /// world's life; a derived type's is a `comptime` constant.
    migrations: []const data.Migration = &.{},
    /// Native converters, each from one older version straight into the component's bytes
    /// (`Upgrade`). Borrowed for the world's life.
    upgrades: []const Upgrade = &.{},
};

/// A converter a native mod supplies: one older version's block, read as the save carries
/// it, straight into the component's (or a storage struct's) bytes (`saves.md` Step 4's
/// Resolution).
///
/// A C mod cannot describe the intermediate versions of its schema across the table, so it
/// cannot walk a `data.Migration` chain; it converts from each old version it still reads
/// to the current struct in one step. `out` arrives constructed (or zeroed), and the
/// engine then serializes it under the type's own codec, so whatever the converter wrote is
/// checked as any untrusted value is. Pure, as a `data.Migration` is.
pub const Upgrade = struct {
    from_version: u32,
    ctx: ?*anyopaque = null,
    /// False when the block cannot be converted; the type is then unmigrated.
    convert: *const fn (ctx: ?*anyopaque, old: data.fpk.Fields, old_schema: data.Schema, out: [*]u8) bool,

    /// The upgrade from `version`, if one is listed.
    pub fn find(upgrades: []const Upgrade, version: u32) ?Upgrade {
        for (upgrades) |u| if (u.from_version == version) return u;
        return null;
    }
};

/// A component type as the world holds it, after registration.
///
/// It keeps the schema **handle**, never a copy of the schema. `data.Registry` updates a
/// schema in place behind its handle when a later package extends it, so everything
/// holding the handle follows the extension — and a copy taken here would be the one thing
/// that quietly did not.
pub const Registration = struct {
    id: data.SchemaId,
    schema: data.SchemaHandle,
    /// Owned by the world's arena.
    name: []const u8,

    size: u32,
    alignment: u32,
    /// `size` rounded up to `alignment`: the distance between consecutive components in a
    /// dense array. Computed once here rather than at every access.
    stride: u32,

    ctx: ?*anyopaque,
    construct: ?*const fn (ctx: ?*anyopaque, out: [*]u8) void,
    destruct: ?*const fn (ctx: ?*anyopaque, component: [*]u8) void,
    deserialize: ?DeserializeFn,
    serialize: ?SerializeFn,
    /// Borrowed, as `ComponentTypeInfo.migrations` is.
    migrations: []const data.Migration = &.{},
    upgrades: []const Upgrade = &.{},

    /// Whether a save carries this type. Both halves are required: a type that can be
    /// written and not read back would produce a file this build cannot open, which is a
    /// worse outcome than not saving it.
    pub fn savable(self: Registration) bool {
        return self.serialize != null and self.deserialize != null;
    }
};

/// The stride a dense array of this type uses.
pub fn strideFor(size: u32, alignment: u32) u32 {
    if (size == 0) return 0;
    return std.mem.alignForward(u32, size, alignment);
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

test "stride rounds a component up to its alignment" {
    try testing.expectEqual(@as(u32, 4), strideFor(4, 4));
    try testing.expectEqual(@as(u32, 8), strideFor(5, 4));
    try testing.expectEqual(@as(u32, 16), strideFor(12, 8));
    // A marker occupies nothing, and its dense array is a length rather than bytes.
    try testing.expectEqual(@as(u32, 0), strideFor(0, 1));
}

test "a component type handle is distinct from an entity" {
    const entity = @import("entity.zig");
    try testing.expect(ComponentType != entity.Entity);
}
