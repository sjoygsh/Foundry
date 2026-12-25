//! `.fsav` — a world on disk (`docs/design/entity-storage.md` §9).
//!
//! **Not a package.** Reusing `.fpk` would mean giving every entity a content ID, and a
//! generated `save:entity.00417` is an identity derived from position — the precise
//! anti-pattern I2 exists to forbid. Content IDs name authored things; entities are not
//! authored. So this is its own format, with its own magic and its version in a field
//! rather than in the magic, which is the same discipline `.fpk` keeps for the same I8
//! reason.
//!
//! What it does share is everything below the container: the field-block layout and the
//! schema encoding are `data.fpk`'s, so a component's fields are laid out byte for byte the
//! way a record's are, against the same schema, with the same versioning rule.
//!
//! **Entity identity is preserved exactly.** A reloaded world hands out the same handles the
//! original would have, including the generations of slots that are free — so an `Entity`
//! stored inside a component's data is still correct with no remapping pass. That is what
//! keeps `scene` from having to know which fields are entity references, a fact that would
//! otherwise live in two places and be wrong in a mod's components first.
//!
//! **The reader trusts nothing.** Counts are bounded before allocation, every offset is
//! checked against the file's length, every owner entity is checked against the pool the
//! same file just described, and a component type this build does not know is reported and
//! skipped rather than fatal — a save from a session with a mod loaded opens without it,
//! minus that mod's components.

const std = @import("std");
const core = @import("core");
const data = @import("data");

const component = @import("component.zig");
const entity_mod = @import("entity.zig");
const world_mod = @import("world.zig");

const Allocator = std.mem.Allocator;
const Entities = entity_mod.Entities;
const Entity = entity_mod.Entity;
const Field = data.Field;
const World = world_mod.World;
const log = core.log.scoped(.scene);

// ---------------------------------------------------------------------------
// The format
// ---------------------------------------------------------------------------

pub const magic = "FSAV";

/// Bumped when the layout below changes. In a field, not in the magic, so a save from a
/// future Foundry reports "save format 3, this build understands 2" rather than "not a
/// save" — the practical value of I8 at a file boundary.
///
/// Version 2 (M47, `saves.md` §3) is version 1's world exactly, with two sections added at
/// the end of the header: the package set the save was written under, and each package's
/// own storage. Version 1 files (M4 to M46) are still read, and report no package set.
pub const format_version: u32 = 2;

/// ```
/// 0   magic            [4]u8   "FSAV"
/// 4   format_version   u32
/// 8   flags            u32     must be zero
/// 12  type_count       u32
/// 16  slot_count       u32     entity pool slots, live and free alike
/// 20  free_count       u32
/// 24  types_offset     u32     type entries, then their field declarations
/// 28  types_len        u32
/// 32  slots_offset     u32     slot_count fixed entries
/// 36  slots_len        u32
/// 40  free_offset      u32     free_count u32 slot indices, head first
/// 44  free_len         u32
/// 48  owners_offset    u32     each store's dense owner array, in dense order
/// 52  owners_len       u32
/// 56  fields_offset    u32     packed component blocks
/// 60  fields_len       u32
/// 64  strings_offset   u32     schema and field names
/// 68  strings_len      u32
/// --- version 2 ---
/// 72  packages_offset  u32     empty when the writer gave no package set, else one
/// 76  packages_len     u32       decl_offset u32 and block_offset u32: a block of
///                                `foundry:save_packages`, its schema carried like a type's
/// 80  storage_offset   u32     storage entries, in the package set's order
/// 84  storage_len      u32
/// ```
pub const header_size = 88;
/// Version 1's header, which stops before the package set.
pub const header_size_v1 = 72;

/// ```
/// 0   package          u64     the owning package's content ID, listed in the set
/// 8   schema_id        u64
/// 16  version          u32
/// 20  decl_offset      u32     into the declarations after the type entries
/// 24  block_offset     u32     into the fields section
/// 28  reserved         u32     must be zero
/// ```
const storage_entry_size = 32;

/// A package's storage is one record of at most this many bytes of block (`saves.md` §7),
/// so a mod's state cannot bloat every save.
pub const max_storage_bytes: u32 = 64 * 1024;

/// One package the save was written under (`saves.md` §8). Defined in `data` so `app`, which
/// cannot see `scene`, can produce the list.
pub const Package = data.package_set.Package;

/// How a save's package set differs from the one loaded now (`saves.md` §8).
pub const compare = package_report.compare;
pub const PackageReport = package_report.PackageReport;

/// A package's own storage: one record, laid against a schema the package declares.
pub const Storage = struct {
    /// Must be listed in the package set.
    package: core.ContentId,
    schema: data.Schema,
    /// One slot per field of `schema`.
    values: []const ?data.Value,
};

/// What a host gives a save besides the world (`saves.md` §3). `scene` encodes it and
/// interprets none of it: it knows no mods.
pub const Extras = struct {
    /// In load order, base first. Null writes a save with no package set, which a reader
    /// reports as unknown, as it does for version 1.
    packages: ?[]const Package = null,
    /// Written in the package set's order, whatever order it is given in.
    storage: []const Storage = &.{},
};

/// The engine's schema for the package set, carried in each save like a component's so a
/// later version may append fields under the ordinary rule.
pub const packages_schema_name = "foundry:save_packages";
const package_fields = [_]Field{
    .{ .name = "id", .type = .id },
    .{ .name = "name", .type = .string },
    .{ .name = "version", .type = .u32 },
    .{ .name = "native", .type = .bool },
    .{ .name = "loaded", .type = .bool },
};
const package_entry_type: data.FieldType = .{ .nested = &package_fields };
const packages_fields = [_]Field{.{ .name = "packages", .type = .{ .list = &package_entry_type } }};

/// ```
/// 0   schema_id        u64
/// 8   version          u32
/// 12  name_offset      u32     the type's spelling, for diagnostics
/// 16  name_len         u32
/// 20  decl_offset      u32     into the declarations after the entries
/// 24  dense_count      u32     how many entities have this component
/// 28  owners_offset    u32     into the owners section
/// 32  blocks_offset    u32     into the fields section
/// 36  reserved         u32     must be zero
/// ```
const type_entry_size = 40;

/// A slot's generation, and whether it is occupied.
///
/// Occupancy is stated even though the free list already implies it, so that the two can
/// be cross-checked: a file whose free list disagrees with its slots is refused rather than
/// producing a pool that hands out a handle somebody is still holding.
const slot_entry_size = 8;

const section_align = 8;

/// The format version of `bytes`, or null if it is not a save at all.
pub fn versionOf(bytes: []const u8) ?u32 {
    if (bytes.len < header_size_v1) return null;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return null;
    return std.mem.readInt(u32, bytes[4..8], .little);
}

// ---------------------------------------------------------------------------
// Writing
// ---------------------------------------------------------------------------

pub const WriteError = error{
    /// A save past the format's 32-bit offsets — four gigabytes of one world.
    SaveTooLarge,
    /// A component type's `serialize` disagreed with its own schema, which is a
    /// registration bug rather than a data one.
    ComponentNotSerializable,
} || ExtrasError || Allocator.Error;

/// The package set or storage disagreeing with itself. A writer refuses to produce it and a
/// reader refuses to load it, under the same names (`saves.md` §12).
pub const ExtrasError = error{
    /// One package appears twice in the set.
    SavePackageListedTwice,
    /// A package's ID is not the hash of its spelling, or the spelling is not an ID.
    SavePackageIdMismatch,
    /// Storage for a package the set does not list, or storage with no set at all.
    SaveStorageUnlisted,
    /// Two storage records for one package.
    SaveStorageListedTwice,
    /// A storage block past `max_storage_bytes`, or values that do not fit their schema.
    SaveStorageInvalid,
};

/// Writes `world` into `out`.
///
/// **Order is fixed and documented** (I9): component types in ascending type-handle index,
/// each store's components in dense order, entity slots in slot-index order, and the free
/// list in the order `add` will consume it. That is what makes a reloaded world iterate the
/// way the original did (§5) and two saves of the same world byte-identical.
///
/// A component type without both halves of its codec is **left out**, and so are its
/// components. `Registration.savable` is the rule and it is the type's own decision.
pub fn write(world: *World, gpa: Allocator, out: *std.ArrayList(u8)) WriteError!void {
    return writeWith(world, gpa, .{}, out);
}

/// Writes `world` with the package set and storage a host gives (`saves.md` §3). The world's
/// sections are exactly `write`'s; the package block and storage blocks follow its blocks.
/// `extras` is checked first, so a host's mistake is refused rather than written.
pub fn writeWith(world: *World, gpa: Allocator, extras: Extras, out: *std.ArrayList(u8)) WriteError!void {
    try checkExtras(extras);
    return writeUnchecked(world, gpa, extras, out);
}

/// `writeWith` without the check, so the reader's refusals can be tested against files only
/// a careless writer would produce.
fn writeUnchecked(world: *World, gpa: Allocator, extras: Extras, out: *std.ArrayList(u8)) WriteError!void {
    var b: Builder = .{ .gpa = gpa, .blocks = .{ .gpa = gpa }, .schemas = undefined };
    b.schemas = .{ .gpa = gpa, .blocks = &b.blocks };
    defer b.deinit();

    var types = world.types.iterator();
    while (types.next()) |entry| {
        const reg = entry.value;
        if (!reg.savable()) continue;
        // The schema as the registry holds it *now*: a package may have extended it, and
        // the blocks are laid out against the shape the file also carries.
        const schema = world.schemas.get(reg.schema) orelse continue;
        try b.addType(world, entry.id, reg.*, schema.*);
    }

    var slot: u32 = 0;
    while (world.entities.slotAt(slot)) |state| : (slot += 1) {
        try appendU32(gpa, &b.slots, state.generation);
        try appendU32(gpa, &b.slots, @intFromBool(state.value != null));
    }
    var free = world.entities.freeSlots();
    while (free.next()) |index| try appendU32(gpa, &b.free, index);

    if (extras.packages) |packages| {
        try b.addPackages(packages);
    }
    // Load order, whatever order the host listed its storage in, so two hosts holding the
    // same records write the same bytes. (A checked write has nothing unlisted.)
    const order = try gpa.alloc(u32, extras.storage.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.sort.insertion(u32, order, extras, struct {
        fn lessThan(x: Extras, a: u32, c: u32) bool {
            return positionOf(x, x.storage[a].package) < positionOf(x, x.storage[c].package);
        }
    }.lessThan);
    for (order) |i| try b.addStorage(extras.storage[i]);

    try b.assemble(slot, out);
}

/// Where a package sits in the set, or past its end when it is not listed.
fn positionOf(extras: Extras, package: core.ContentId) usize {
    const packages = extras.packages orelse return std.math.maxInt(usize);
    for (packages, 0..) |p, i| if (p.id.eql(package)) return i;
    return std.math.maxInt(usize);
}

fn checkExtras(extras: Extras) ExtrasError!void {
    const packages = extras.packages orelse {
        if (extras.storage.len != 0) return error.SaveStorageUnlisted;
        return;
    };
    for (packages, 0..) |p, i| {
        const spelled = data.id.contentId(p.name) catch return error.SavePackageIdMismatch;
        if (!spelled.eql(p.id)) return error.SavePackageIdMismatch;
        for (packages[0..i]) |q| if (q.id.eql(p.id)) return error.SavePackageListedTwice;
    }
    for (extras.storage, 0..) |st, i| {
        for (packages) |p| {
            if (p.id.eql(st.package)) break;
        } else return error.SaveStorageUnlisted;
        for (extras.storage[0..i]) |other| {
            if (other.package.eql(st.package)) return error.SaveStorageListedTwice;
        }
        if (st.values.len != st.schema.fields.len) return error.SaveStorageInvalid;
        if (data.fpk.blockSize(st.schema.fields) > max_storage_bytes) return error.SaveStorageInvalid;
    }
}

const Builder = struct {
    gpa: Allocator,
    blocks: data.BlockWriter,
    schemas: data.SchemaWriter,
    entries: std.ArrayList(u8) = .empty,
    slots: std.ArrayList(u8) = .empty,
    free: std.ArrayList(u8) = .empty,
    owners: std.ArrayList(u8) = .empty,
    /// Empty when no package set was given, which is how a reader tells "unknown".
    packages: std.ArrayList(u8) = .empty,
    storage: std.ArrayList(u8) = .empty,
    type_count: u32 = 0,
    free_count: u32 = 0,

    fn deinit(self: *Builder) void {
        self.schemas.deinit();
        self.blocks.deinit();
        self.entries.deinit(self.gpa);
        self.slots.deinit(self.gpa);
        self.free.deinit(self.gpa);
        self.owners.deinit(self.gpa);
        self.packages.deinit(self.gpa);
        self.storage.deinit(self.gpa);
        self.* = undefined;
    }

    fn addPackages(self: *Builder, packages: []const Package) WriteError!void {
        const decl_offset = self.schemas.add(&packages_fields) catch |err| return mapExtras(err);
        // Built as values, so the block goes through the same writer a record's does.
        const entries = try self.gpa.alloc(data.Value, packages.len);
        defer self.gpa.free(entries);
        const named = try self.gpa.alloc([5]data.NamedValue, packages.len);
        defer self.gpa.free(named);
        for (packages, entries, named) |p, *entry, *n| {
            n.* = .{
                .{ .name = "id", .value = .{ .id = p.id } },
                .{ .name = "name", .value = .{ .string = p.name } },
                .{ .name = "version", .value = .{ .int = p.version } },
                .{ .name = "native", .value = .{ .bool = p.native } },
                .{ .name = "loaded", .value = .{ .bool = p.loaded } },
            };
            entry.* = .{ .nested = n };
        }
        const block = self.blocks.begin(&packages_fields) catch |err| return mapExtras(err);
        block.set(0, .{ .list = entries }) catch |err| return mapExtras(err);
        try appendU32(self.gpa, &self.packages, decl_offset);
        try appendU32(self.gpa, &self.packages, block.base);
    }

    fn addStorage(self: *Builder, st: Storage) WriteError!void {
        const decl_offset = self.schemas.add(st.schema.fields) catch |err| return mapExtras(err);
        const block = self.blocks.begin(st.schema.fields) catch |err| return mapExtras(err);
        for (st.values, 0..) |slot, i| {
            const v = slot orelse continue;
            block.set(i, v) catch |err| return mapExtras(err);
        }
        try appendU64(self.gpa, &self.storage, st.package.hash);
        try appendU64(self.gpa, &self.storage, st.schema.id.hash);
        try appendU32(self.gpa, &self.storage, st.schema.version);
        try appendU32(self.gpa, &self.storage, decl_offset);
        try appendU32(self.gpa, &self.storage, block.base);
        try appendU32(self.gpa, &self.storage, 0); // reserved
    }

    fn addType(
        self: *Builder,
        world: *World,
        handle: component.ComponentType,
        reg: component.Registration,
        schema: data.Schema,
    ) WriteError!void {
        const store = &world.stores.items[handle.index];
        const count = store.count();

        const decl_offset = self.schemas.add(schema.fields) catch |err| return mapBlock(err, reg.name);
        const owners_offset = try cast32(self.owners.items.len);
        const blocks_offset = self.blocks.beginArray(schema.fields, count) catch |err| return mapBlock(err, reg.name);

        var dense: u32 = 0;
        while (dense < count) : (dense += 1) {
            try appendU64(self.gpa, &self.owners, store.ownerAt(dense).bits());
            const block = self.blocks.blockIn(blocks_offset, schema.fields, dense);
            reg.serialize.?(reg.ctx, store.at(dense).ptr, block) catch |err| {
                return mapBlock(err, reg.name);
            };
        }

        const name_ref = self.blocks.intern(reg.name) catch |err| return mapBlock(err, reg.name);
        try appendU64(self.gpa, &self.entries, schema.id.hash);
        try appendU32(self.gpa, &self.entries, schema.version);
        try appendU32(self.gpa, &self.entries, name_ref.offset);
        try appendU32(self.gpa, &self.entries, name_ref.len);
        try appendU32(self.gpa, &self.entries, decl_offset);
        try appendU32(self.gpa, &self.entries, count);
        try appendU32(self.gpa, &self.entries, owners_offset);
        try appendU32(self.gpa, &self.entries, blocks_offset);
        try appendU32(self.gpa, &self.entries, 0); // reserved
        self.type_count += 1;
    }

    fn assemble(self: *Builder, slot_count: u32, out: *std.ArrayList(u8)) WriteError!void {
        const types_len = try cast32(self.entries.items.len + self.schemas.decls.items.len);
        const slots_len = try cast32(self.slots.items.len);
        const free_len = try cast32(self.free.items.len);
        const owners_len = try cast32(self.owners.items.len);
        const packages_len = try cast32(self.packages.items.len);
        const storage_len = try cast32(self.storage.items.len);
        const fields_len = try cast32(self.blocks.fields.items.len);
        const strings_len = try cast32(self.blocks.strings.items.len);

        const types_offset: u32 = header_size;
        const slots_offset = alignUp(try addU32(types_offset, types_len));
        const free_offset = alignUp(try addU32(slots_offset, slots_len));
        const owners_offset = alignUp(try addU32(free_offset, free_len));
        const packages_offset = alignUp(try addU32(owners_offset, owners_len));
        const storage_offset = alignUp(try addU32(packages_offset, packages_len));
        const fields_offset = alignUp(try addU32(storage_offset, storage_len));
        const strings_offset = alignUp(try addU32(fields_offset, fields_len));
        const total = try addU32(strings_offset, strings_len);

        try out.ensureUnusedCapacity(self.gpa, total);
        const start = out.items.len;

        var header: [header_size]u8 = @splat(0);
        @memcpy(header[0..4], magic);
        std.mem.writeInt(u32, header[4..8], format_version, .little);
        std.mem.writeInt(u32, header[8..12], 0, .little); // flags
        std.mem.writeInt(u32, header[12..16], self.type_count, .little);
        std.mem.writeInt(u32, header[16..20], slot_count, .little);
        std.mem.writeInt(u32, header[20..24], free_len / 4, .little);
        std.mem.writeInt(u32, header[24..28], types_offset, .little);
        std.mem.writeInt(u32, header[28..32], types_len, .little);
        std.mem.writeInt(u32, header[32..36], slots_offset, .little);
        std.mem.writeInt(u32, header[36..40], slots_len, .little);
        std.mem.writeInt(u32, header[40..44], free_offset, .little);
        std.mem.writeInt(u32, header[44..48], free_len, .little);
        std.mem.writeInt(u32, header[48..52], owners_offset, .little);
        std.mem.writeInt(u32, header[52..56], owners_len, .little);
        std.mem.writeInt(u32, header[56..60], fields_offset, .little);
        std.mem.writeInt(u32, header[60..64], fields_len, .little);
        std.mem.writeInt(u32, header[64..68], strings_offset, .little);
        std.mem.writeInt(u32, header[68..72], strings_len, .little);
        std.mem.writeInt(u32, header[72..76], packages_offset, .little);
        std.mem.writeInt(u32, header[76..80], packages_len, .little);
        std.mem.writeInt(u32, header[80..84], storage_offset, .little);
        std.mem.writeInt(u32, header[84..88], storage_len, .little);
        try out.appendSlice(self.gpa, &header);

        try out.appendSlice(self.gpa, self.entries.items);
        try out.appendSlice(self.gpa, self.schemas.decls.items);
        try padTo(self.gpa, out, start, slots_offset);
        try out.appendSlice(self.gpa, self.slots.items);
        try padTo(self.gpa, out, start, free_offset);
        try out.appendSlice(self.gpa, self.free.items);
        try padTo(self.gpa, out, start, owners_offset);
        try out.appendSlice(self.gpa, self.owners.items);
        try padTo(self.gpa, out, start, packages_offset);
        try out.appendSlice(self.gpa, self.packages.items);
        try padTo(self.gpa, out, start, storage_offset);
        try out.appendSlice(self.gpa, self.storage.items);
        try padTo(self.gpa, out, start, fields_offset);
        try out.appendSlice(self.gpa, self.blocks.fields.items);
        try padTo(self.gpa, out, start, strings_offset);
        try out.appendSlice(self.gpa, self.blocks.strings.items);
    }
};

/// `data`'s block errors, in this file's vocabulary.
///
/// `ValueTypeMismatch` out of a serializer means the component type's own writer cannot
/// express the component type's own schema, which is a registration bug — so it is named
/// for what it is rather than passed through as a layout error.
fn mapBlock(err: data.fpk.BlockError, name: []const u8) WriteError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLarge => error.SaveTooLarge,
        error.ValueTypeMismatch => {
            log.warn("component type '{s}' cannot serialize against its own schema", .{name});
            return error.ComponentNotSerializable;
        },
    };
}

/// A package or storage block that will not encode: a storage value of the wrong type for
/// its own schema is the host's mistake, named as such.
fn mapExtras(err: data.fpk.BlockError) WriteError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooLarge => error.SaveTooLarge,
        error.ValueTypeMismatch => error.SaveStorageInvalid,
    };
}

fn alignUp(v: u32) u32 {
    return (v + section_align - 1) & ~@as(u32, section_align - 1);
}

fn cast32(v: usize) WriteError!u32 {
    return std.math.cast(u32, v) orelse error.SaveTooLarge;
}

fn addU32(a: u32, b: u32) WriteError!u32 {
    const sum, const overflow = @addWithOverflow(a, b);
    if (overflow != 0) return error.SaveTooLarge;
    return sum;
}

fn padTo(gpa: Allocator, out: *std.ArrayList(u8), start: usize, offset: u32) Allocator.Error!void {
    const written = out.items.len - start;
    if (written < offset) try out.appendNTimes(gpa, 0, offset - written);
}

fn appendU32(gpa: Allocator, out: *std.ArrayList(u8), v: u32) Allocator.Error!void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, v, .little);
    try out.appendSlice(gpa, &buf);
}

fn appendU64(gpa: Allocator, out: *std.ArrayList(u8), v: u64) Allocator.Error!void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, v, .little);
    try out.appendSlice(gpa, &buf);
}

// ---------------------------------------------------------------------------
// Reading
// ---------------------------------------------------------------------------

pub const ReadError = error{
    /// Too short, or the magic is not `FSAV`. Ask `versionOf` before reporting this.
    NotASave,
    SaveUnsupportedVersion,
    /// A flag bit this build does not know. Flags change how bytes are read, so an
    /// unknown one is refused rather than ignored.
    SaveUnsupportedFlags,
    /// The file disagrees with itself: an offset, a count, an owner entity the file's own
    /// pool does not have, or a slot table its free list contradicts.
    SaveCorrupt,
    /// Loading into a world that already has entities. A caller mistake rather than a bad
    /// file — a save carries absolute handles, so merging it into a populated world is a
    /// different operation with different rules (§9, and §13's fifth open question).
    WorldNotEmpty,
} || ExtrasError || Allocator.Error;

/// What a load found, and what it left out.
pub const Summary = struct {
    /// Live entities restored. Free slots are restored too and are not counted here.
    entities: u32 = 0,
    components: u32 = 0,
    /// Component types the file carries that this build did not load: no type registered
    /// for that schema ID, no deserializer, or a schema that disagrees with the registered
    /// one. Their components are absent from the loaded world, which is the point — a save
    /// from a session with a mod loaded opens without it.
    skipped_types: u32 = 0,
    /// Component types read at an older version and converted through their registered
    /// chain (`saves.md` §4). Counted in `components` too.
    migrated_types: u32 = 0,
    /// Component types this build knows, written at an older version it has no way across
    /// from: no chain, a gap in it, or a converter whose result does not fit the schema.
    /// Skipped like `skipped_types` and counted apart, because "unknown" and "known but no
    /// way across" are different reports and a mod author needs the second.
    unmigrated_types: u32 = 0,
};

/// A component type a load left out, kept so a report can lay it against the package whose
/// namespace it carries (`saves.md` §8).
pub const Skipped = struct {
    /// The type's spelling, `namespace:name`, as the file carries it.
    name: []const u8,
    version: u32,
    components: u32,
    /// Known to this build with no way across (`Summary.unmigrated_types`), rather than
    /// unknown to it.
    unmigrated: bool,
};

/// What a save carried besides the world, owned by its own arena so it outlives the bytes
/// it was read from (a host keeps an absent package's storage for the next save, §7).
pub const Saved = struct {
    arena: std.heap.ArenaAllocator,
    format_version: u32 = 0,
    /// Null when the save does not say: version 1, or a writer that gave none.
    packages: ?[]const Package = null,
    storage: []const Storage = &.{},
    /// The component types the load left out, in the file's order.
    skipped: []const Skipped = &.{},

    pub fn init(gpa: Allocator) Saved {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(self: *Saved) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// The same values, ready to hand back to `writeWith`.
    pub fn extras(self: *const Saved) Extras {
        return .{ .packages = self.packages, .storage = self.storage };
    }
};

/// Loads a save into a **fresh** world whose component types are already registered.
///
/// Two passes, deliberately. Everything structural is validated before anything is
/// applied, so a corrupt file leaves the world exactly as it was rather than half
/// populated. The exception is an allocation failure during the second pass, which leaves
/// a partly populated world the caller should discard; there is no way to reserve the
/// whole of it up front and no honest way to pretend otherwise.
pub fn read(
    world: *World,
    gpa: Allocator,
    bytes: []const u8,
    limits: data.Limits,
) ReadError!Summary {
    return readWith(world, gpa, bytes, limits, null);
}

/// `read`, also handing back the package set and storage in `saved`, which the caller owns
/// and must `deinit` whether or not the read succeeded. They are validated in the first
/// pass with everything else, so a refused file leaves the world untouched and `saved`
/// empty.
pub fn readWith(
    world: *World,
    gpa: Allocator,
    bytes: []const u8,
    limits: data.Limits,
    saved: ?*Saved,
) ReadError!Summary {
    return readInto(world, gpa, bytes, limits, saved, .fresh);
}

/// `readWith` over a world that has had entities (`saves.md`, Step 6's resolution). The whole
/// file is validated first, exactly as for a fresh world, so a refused save leaves every
/// entity where it was. Only then is every entity destroyed through the ordinary path, so a
/// `destruct` runs, and the save's slots replace the pool's.
///
/// Registered types and systems stay. That is the point: a native mod registers at startup
/// and cannot register again, so a world that had to be rebuilt to load would lose it. A
/// handle held from before the load means whatever the save says it means, which is what a
/// save promises (handles survive exactly); a holder that wants the old world's meaning has
/// none to keep. An allocation failure in the second pass leaves a world to discard, as it
/// does for `readWith`.
pub fn readOver(
    world: *World,
    gpa: Allocator,
    bytes: []const u8,
    limits: data.Limits,
    saved: ?*Saved,
) ReadError!Summary {
    return readInto(world, gpa, bytes, limits, saved, .replace);
}

const Into = enum { fresh, replace };

fn readInto(
    world: *World,
    gpa: Allocator,
    bytes: []const u8,
    limits: data.Limits,
    saved: ?*Saved,
    into: Into,
) ReadError!Summary {
    if (into == .fresh and world.entities.capacity() != 0) return error.WorldNotEmpty;
    const file = try Sections.open(bytes);
    const version = file.version;
    const type_count = file.type_count;
    const slot_count = file.slot_count;
    const free_count = file.free_count;
    const types_section = file.types;
    const slots_section = file.slots;
    const free_section = file.free;
    const owners_section = file.owners;
    const fields_section = file.fields;
    const strings_section = file.strings;
    if (slot_count > world.limits.max_entities) return error.SaveCorrupt;
    if (type_count > world.limits.max_component_types) return error.SaveCorrupt;

    var arena: core.Arena = .init(gpa);
    defer arena.deinit();

    // --- pass one: the entity pool, as the file describes it ---------------
    const pool = try arena.allocator().alloc(core.HandlePool(Entities, void).Snapshot, slot_count);
    for (pool, 0..) |*s, i| {
        const e = slots_section[i * slot_entry_size ..][0..slot_entry_size];
        const generation = std.mem.readInt(u32, e[0..4], .little);
        const occupied = std.mem.readInt(u32, e[4..8], .little);
        if (generation == 0) return error.SaveCorrupt;
        if (occupied > 1) return error.SaveCorrupt;
        s.* = .{ .generation = generation, .value = if (occupied == 1) {} else null };
    }
    const free_list = try arena.allocator().alloc(u32, free_count);
    for (free_list, 0..) |*index, i| {
        index.* = std.mem.readInt(u32, free_section[i * 4 ..][0..4], .little);
    }

    // --- pass one: the component types, and every owner they name ----------
    const blocks: data.Blocks = .{
        .fields = fields_section,
        .strings = strings_section,
        .max_list_elements = limits.max_list_elements,
    };
    const decls = file.decls();

    // Blocks converted by a migration chain, laid against this build's schemas. Its
    // buffers settle only once every type is planned, so pass two takes the view.
    var migrated: data.BlockWriter = .{ .gpa = gpa };
    defer migrated.deinit();

    const plans = try arena.allocator().alloc(Plan, type_count);
    // Two entries for one component type would try to give an entity the same component
    // twice. Caught here rather than by the second `addComponent`, so it costs nothing
    // that has already been applied.
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var skipped: std.ArrayList(Skipped) = .empty;
    var summary: Summary = .{};
    for (plans, 0..) |*plan, i| {
        const e = types_section[i * type_entry_size ..][0..type_entry_size];
        if (std.mem.readInt(u32, e[36..40], .little) != 0) return error.SaveCorrupt;
        const id = std.mem.readInt(u64, e[0..8], .little);
        if ((try seen.fetchPut(arena.allocator(), id, {})) != null) return error.SaveCorrupt;
        plan.* = try planFor(world, &arena, e, decls, strings_section, owners_section, blocks, limits, pool, &migrated);
        if (plan.fields == null) {
            // `planFor` read the name, so it is in the strings section.
            try skipped.append(arena.allocator(), .{
                .name = stringAt(strings_section, e[12..20]).?,
                .version = std.mem.readInt(u32, e[8..12], .little),
                .components = std.mem.readInt(u32, e[24..28], .little),
                .unmigrated = plan.unmigrated,
            });
        }
        if (plan.unmigrated) {
            summary.unmigrated_types += 1;
        } else if (plan.fields == null) {
            summary.skipped_types += 1;
        } else if (plan.migrated) {
            summary.migrated_types += 1;
        }
    }
    const migrated_blocks: data.Blocks = .{
        .fields = migrated.fields.items,
        .strings = migrated.strings.items,
        .max_list_elements = limits.max_list_elements,
    };

    // --- pass one: the package set and storage (version 2) ------------------
    // Validated whether or not the caller wants them: a file whose extras are wrong is
    // refused, not half-trusted.
    var found: Found = .{};
    if (version >= 2) {
        const keep = if (saved) |sv| sv.arena.allocator() else arena.allocator();
        // Names and string values borrow from the strings section, so a caller keeping
        // them gets a copy that outlives `bytes`.
        const strings = if (saved != null) try keep.dupe(u8, strings_section) else strings_section;
        found = try readExtras(keep, bytes, decls, .{
            .fields = fields_section,
            .strings = strings,
            .max_list_elements = limits.max_list_elements,
        }, limits);
    }

    // --- pass two: apply ---------------------------------------------------
    if (into == .replace) {
        world.clear();
        world.entities.deinit(gpa);
    }
    world.entities.restore(gpa, pool, free_list) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSnapshot => return error.SaveCorrupt,
    };
    summary.entities = world.entities.count();

    for (plans) |plan| {
        const fields = plan.fields orelse continue;
        const source = if (plan.migrated) migrated_blocks else blocks;
        var dense: u32 = 0;
        while (dense < plan.count) : (dense += 1) {
            const owner = plan.ownerAt(owners_section, dense);
            // Both were checked in pass one, which is why neither can fail here.
            const view = source.blockInArray(plan.blocks_offset, fields, dense).?;
            const bytes_out = world.addComponent(owner, plan.type, null) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // Every one of these was ruled out in pass one, and reaching one means the
                // world changed underneath the load.
                else => return error.SaveCorrupt,
            };
            plan.deserialize(plan.ctx, view, bytes_out.ptr) catch {
                return error.SaveCorrupt;
            };
            summary.components += 1;
        }
    }
    if (saved) |sv| {
        sv.format_version = version;
        sv.packages = found.packages;
        sv.storage = found.storage;
        const keep = sv.arena.allocator();
        const list = try keep.alloc(Skipped, skipped.items.len);
        for (list, skipped.items) |*out, in| {
            out.* = in;
            out.name = try keep.dupe(u8, in.name);
        }
        sv.skipped = list;
    }
    return summary;
}

/// A file's header and its sections, checked before anything in them is believed. What every
/// reader starts from, so a file cannot be a save to one of them and not to another.
const Sections = struct {
    version: u32,
    type_count: u32,
    slot_count: u32,
    free_count: u32,
    types: []const u8,
    slots: []const u8,
    free: []const u8,
    owners: []const u8,
    fields: []const u8,
    strings: []const u8,

    fn open(bytes: []const u8) ReadError!Sections {
        if (bytes.len < header_size_v1) return error.NotASave;
        if (!std.mem.eql(u8, bytes[0..4], magic)) return error.NotASave;
        const version = std.mem.readInt(u32, bytes[4..8], .little);
        if (version != 1 and version != format_version) return error.SaveUnsupportedVersion;
        if (version >= 2 and bytes.len < header_size) return error.SaveCorrupt;
        if (std.mem.readInt(u32, bytes[8..12], .little) != 0) return error.SaveUnsupportedFlags;

        const self: Sections = .{
            .version = version,
            .type_count = std.mem.readInt(u32, bytes[12..16], .little),
            .slot_count = std.mem.readInt(u32, bytes[16..20], .little),
            .free_count = std.mem.readInt(u32, bytes[20..24], .little),
            .types = sectionAt(bytes, 24) orelse return error.SaveCorrupt,
            .slots = sectionAt(bytes, 32) orelse return error.SaveCorrupt,
            .free = sectionAt(bytes, 40) orelse return error.SaveCorrupt,
            .owners = sectionAt(bytes, 48) orelse return error.SaveCorrupt,
            .fields = sectionAt(bytes, 56) orelse return error.SaveCorrupt,
            .strings = sectionAt(bytes, 64) orelse return error.SaveCorrupt,
        };
        if (!std.unicode.utf8ValidateSlice(self.strings)) return error.SaveCorrupt;

        // Counts are believed only once the bytes to hold them have been found.
        if (@as(u64, self.type_count) * type_entry_size > self.types.len) return error.SaveCorrupt;
        if (@as(u64, self.slot_count) * slot_entry_size != self.slots.len) return error.SaveCorrupt;
        if (@as(u64, self.free_count) * 4 != self.free.len) return error.SaveCorrupt;
        if (self.free_count > self.slot_count) return error.SaveCorrupt;
        return self;
    }

    /// The field declarations, which follow the type entries.
    fn decls(self: Sections) []const u8 {
        return self.types[self.type_count * type_entry_size ..];
    }
};

/// Which packages a save names, owned by its own arena so it outlives the bytes.
pub const SavedPackages = struct {
    arena: std.heap.ArenaAllocator,
    format_version: u32,
    /// Null when the save does not say: version 1, or a writer that gave none.
    packages: ?[]const Package,

    pub fn deinit(self: *SavedPackages) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// The package set of a save, without building a world (`second3d.md` §7): what a game asks
/// before it offers to load one, and all it needs to turn on the packages a save was made with.
///
/// Everything read is validated by the code `readWith` runs, the packages' storage included,
/// so whatever this refuses a load refuses under the same name. It does not look at entities
/// or components: an answer says what the save was made with, not that it will load.
pub fn readPackages(gpa: Allocator, bytes: []const u8, limits: data.Limits) ReadError!SavedPackages {
    const file = try Sections.open(bytes);
    var out: SavedPackages = .{ .arena = .init(gpa), .format_version = file.version, .packages = null };
    errdefer out.arena.deinit();
    if (file.version < 2) return out;

    // Storage is decoded only to be checked, so it stays in an arena of its own.
    var scratch: core.Arena = .init(gpa);
    defer scratch.deinit();
    const found = try readExtras(scratch.allocator(), bytes, file.decls(), .{
        .fields = file.fields,
        .strings = file.strings,
        .max_list_elements = limits.max_list_elements,
    }, limits);
    const packages = found.packages orelse return out;

    const keep = out.arena.allocator();
    const copied = try keep.dupe(Package, packages);
    for (copied) |*p| p.name = try keep.dupe(u8, p.name);
    out.packages = copied;
    return out;
}

const Found = struct {
    packages: ?[]const Package = null,
    storage: []const Storage = &.{},
};

/// The package set and storage of a version 2 file, validated against each other.
fn readExtras(
    arena: Allocator,
    bytes: []const u8,
    decls: []const u8,
    blocks: data.Blocks,
    limits: data.Limits,
) ReadError!Found {
    const packages_section = sectionAt(bytes, 72) orelse return error.SaveCorrupt;
    const storage_section = sectionAt(bytes, 80) orelse return error.SaveCorrupt;
    if (storage_section.len % storage_entry_size != 0) return error.SaveCorrupt;
    const storage_count = storage_section.len / storage_entry_size;

    if (packages_section.len == 0) {
        if (storage_count != 0) return error.SaveStorageUnlisted;
        return .{};
    }
    if (packages_section.len != 8) return error.SaveCorrupt;

    const fields = try schemaAt(arena, decls, std.mem.readInt(u32, packages_section[0..4], .little), blocks.strings, limits);
    if (fields.len < packages_fields.len or !prefixAgrees(fields, &packages_fields)) return error.SaveCorrupt;
    const block = blocks.blockAt(std.mem.readInt(u32, packages_section[4..8], .little), fields) orelse return error.SaveCorrupt;
    const list = (block.listAt(0) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;

    const packages = try arena.alloc(Package, list.len);
    for (packages, 0..) |*p, i| {
        const entry = (list.nestedAt(@intCast(i)) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;
        const id = (entry.idAt(0) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;
        const name = (entry.stringAt(1) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;
        const ver = (entry.intAt(2) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;
        const native = (entry.boolAt(3) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;
        const loaded = (entry.boolAt(4) catch return error.SaveCorrupt) orelse return error.SaveCorrupt;
        const spelled = data.id.contentId(name) catch return error.SavePackageIdMismatch;
        if (!spelled.eql(id)) return error.SavePackageIdMismatch;
        for (packages[0..i]) |q| if (q.id.eql(id)) return error.SavePackageListedTwice;
        p.* = .{ .id = id, .name = name, .version = std.math.cast(u32, ver) orelse return error.SaveCorrupt, .native = native, .loaded = loaded };
    }

    // One record per package at most, so a count past the set is wrong before it is read.
    if (storage_count > packages.len) return error.SaveStorageListedTwice;
    const storage = try arena.alloc(Storage, storage_count);
    for (storage, 0..) |*st, i| {
        const e = storage_section[i * storage_entry_size ..][0..storage_entry_size];
        if (std.mem.readInt(u32, e[28..32], .little) != 0) return error.SaveCorrupt;
        const package: core.ContentId = .{ .hash = std.mem.readInt(u64, e[0..8], .little) };
        for (packages) |p| {
            if (p.id.eql(package)) break;
        } else return error.SaveStorageUnlisted;
        for (storage[0..i]) |other| {
            if (other.package.eql(package)) return error.SaveStorageListedTwice;
        }
        const schema_id: data.SchemaId = .{ .hash = std.mem.readInt(u64, e[8..16], .little) };
        const schema_version = std.mem.readInt(u32, e[16..20], .little);
        if (schema_version == 0) return error.SaveCorrupt;
        const st_fields = try schemaAt(arena, decls, std.mem.readInt(u32, e[20..24], .little), blocks.strings, limits);
        if (data.fpk.blockSize(st_fields) > max_storage_bytes) return error.SaveStorageInvalid;
        const view = blocks.blockAt(std.mem.readInt(u32, e[24..28], .little), st_fields) orelse return error.SaveCorrupt;
        const values = try arena.alloc(?data.Value, st_fields.len);
        for (values, 0..) |*v, f| {
            v.* = view.valueAt(arena, @intCast(f)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.SaveCorrupt,
            };
        }
        st.* = .{
            .package = package,
            .schema = .{ .id = schema_id, .version = schema_version, .fields = st_fields },
            .values = values,
        };
    }
    return .{ .packages = packages, .storage = storage };
}

/// A schema carried in the declarations, decoded under a package's limits.
fn schemaAt(arena: Allocator, decls: []const u8, offset: u32, strings: []const u8, limits: data.Limits) ReadError![]const Field {
    if (offset > decls.len) return error.SaveCorrupt;
    var decoder: data.SchemaDecoder = .{
        .bytes = decls,
        .pos = offset,
        .arena = arena,
        .strings = strings,
        .limits = limits,
    };
    return decoder.readFields() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.SaveCorrupt,
    };
}

/// One component type's entry, resolved against this build. `fields` is null for a type
/// that is being skipped.
const Plan = struct {
    type: component.ComponentType = .none,
    ctx: ?*anyopaque = null,
    deserialize: component.DeserializeFn = undefined,
    /// The schema **the file was written with**, which is what the blocks are laid out
    /// against — not this build's, which may have appended fields since.
    fields: ?[]const Field = null,
    count: u32 = 0,
    owners_offset: u32 = 0,
    blocks_offset: u32 = 0,
    /// The blocks were converted through a chain and live in the migration writer, laid
    /// against this build's schema rather than the file's.
    migrated: bool = false,
    /// Skipped because no chain reaches this build's version (`Summary.unmigrated_types`).
    unmigrated: bool = false,

    fn ownerAt(self: Plan, owners: []const u8, dense: u32) Entity {
        return Entity.fromBits(std.mem.readInt(u64, owners[self.owners_offset + dense * 8 ..][0..8], .little));
    }
};

fn planFor(
    world: *World,
    arena: *core.Arena,
    entry: *const [type_entry_size]u8,
    decls: []const u8,
    strings: []const u8,
    owners: []const u8,
    blocks: data.Blocks,
    limits: data.Limits,
    pool: []const core.HandlePool(Entities, void).Snapshot,
    migrated: *data.BlockWriter,
) ReadError!Plan {
    const schema_id: data.SchemaId = .{ .hash = std.mem.readInt(u64, entry[0..8], .little) };
    const version = std.mem.readInt(u32, entry[8..12], .little);
    const name = stringAt(strings, entry[12..20]) orelse return error.SaveCorrupt;
    const decl_offset = std.mem.readInt(u32, entry[20..24], .little);
    const count = std.mem.readInt(u32, entry[24..28], .little);
    const owners_offset = std.mem.readInt(u32, entry[28..32], .little);
    const blocks_offset = std.mem.readInt(u32, entry[32..36], .little);

    if (decl_offset > decls.len) return error.SaveCorrupt;
    if (count > world.limits.max_entities) return error.SaveCorrupt;
    if (@as(u64, owners_offset) + @as(u64, count) * 8 > owners.len) return error.SaveCorrupt;

    // The schema the file carries, decoded before anything is read against it. Bounded by
    // the same limits a package's is, and for the same reason.
    var decoder: data.SchemaDecoder = .{
        .bytes = decls,
        .pos = decl_offset,
        .arena = arena.allocator(),
        .strings = strings,
        .limits = limits,
    };
    const fields = decoder.readFields() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.SaveCorrupt,
    };

    // Every block has to be inside the fields section whether or not this build wants the
    // type, because a file whose offsets are wrong is corrupt rather than skippable.
    var dense: u32 = 0;
    while (dense < count) : (dense += 1) {
        if (blocks.blockInArray(blocks_offset, fields, dense) == null) return error.SaveCorrupt;
        const bits = std.mem.readInt(u64, owners[owners_offset + dense * 8 ..][0..8], .little);
        const owner = Entity.fromBits(bits);
        // Live in the pool the same file just described — checked here rather than trusted
        // to `addComponent`, so the check happens before anything has been applied.
        if (owner.index >= pool.len) return error.SaveCorrupt;
        const slot = pool[owner.index];
        if (slot.value == null or slot.generation != owner.generation) return error.SaveCorrupt;
    }

    const handle = world.findComponent(schema_id) orelse {
        log.debug("save carries component type '{s}' v{d}, which is not registered; skipping {d}", .{ name, version, count });
        return .{};
    };
    const reg = world.componentInfo(handle).?;
    const deserialize = reg.deserialize orelse {
        log.warn("component type '{s}' cannot be built from data; skipping {d} from the save", .{ name, count });
        return .{};
    };
    // The blocks are read by position, so a file that ordered the fields differently would
    // read one field's bytes into another and report success. Same rule as a package's
    // schema agreement, and the same refusal.
    const registered = world.schemas.get(reg.schema) orelse return .{};

    // An older version with a chain is converted even when its shape still agrees: a unit
    // change keeps the shape and moves the meaning, and that is the case a chain is for.
    if (version < registered.version) {
        if (data.migration.chainFrom(reg.migrations, registered.*, version)) |chain| {
            const base = migrate(arena.allocator(), migrated, chain, registered.*, fields, blocks, blocks_offset, count) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.SaveCorrupt => return error.SaveCorrupt,
                error.DoesNotFit => {
                    log.warn("component type '{s}' v{d} did not convert to v{d}; skipping {d}", .{ name, version, registered.version, count });
                    return .{ .unmigrated = true };
                },
            };
            log.debug("component type '{s}' converted from v{d} to v{d} ({d})", .{ name, version, registered.version, count });
            return .{
                .type = handle,
                .ctx = reg.ctx,
                .deserialize = deserialize,
                .fields = registered.fields,
                .count = count,
                .owners_offset = owners_offset,
                .blocks_offset = base,
                .migrated = true,
            };
        }
    }

    // A native mod's converter goes from the file's version straight to the struct.
    if (version < registered.version) {
        if (component.Upgrade.find(reg.upgrades, version)) |up| {
            const old_schema: data.Schema = .{ .id = schema_id, .version = version, .fields = fields };
            const base = upgradeBlocks(arena.allocator(), migrated, up, reg.*, registered.*, old_schema, blocks, blocks_offset, count) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.DoesNotFit => {
                    log.warn("component type '{s}' v{d} did not convert to v{d}; skipping {d}", .{ name, version, registered.version, count });
                    return .{ .unmigrated = true };
                },
            };
            return .{
                .type = handle,
                .ctx = reg.ctx,
                .deserialize = deserialize,
                .fields = registered.fields,
                .count = count,
                .owners_offset = owners_offset,
                .blocks_offset = base,
                .migrated = true,
            };
        }
    }

    // A converter registered at or after the file's version means the meaning changed
    // somewhere on the way, so reading the old block additively would be wrong even where
    // the shape agrees. With no chain to walk, the type is unmigrated.
    if (version < registered.version) {
        for (reg.upgrades) |u| {
            if (u.from_version >= version) {
                log.warn("component type '{s}' is at v{d} in the save, and no converter reads that version; skipping {d}", .{ name, version, count });
                return .{ .unmigrated = true };
            }
        }
        for (reg.migrations) |m| {
            if (m.from.version >= version) {
                log.warn("component type '{s}' is at v{d} in the save, and its chain to v{d} has a gap; skipping {d}", .{ name, version, registered.version, count });
                return .{ .unmigrated = true };
            }
        }
    }

    if (!prefixAgrees(fields, registered.fields)) {
        if (version < registered.version) {
            log.warn("component type '{s}' is at v{d} in the save, and nothing converts it to v{d}; skipping {d}", .{ name, version, registered.version, count });
            return .{ .unmigrated = true };
        }
        log.warn("component type '{s}' in the save disagrees with the registered schema; skipping {d}", .{ name, count });
        return .{};
    }

    return .{
        .type = handle,
        .ctx = reg.ctx,
        .deserialize = deserialize,
        .fields = fields,
        .count = count,
        .owners_offset = owners_offset,
        .blocks_offset = blocks_offset,
    };
}

/// Converts `count` blocks read against `fields`, the file's schema, through `chain` into
/// blocks of `target` in `out`, and returns where the run starts.
///
/// `DoesNotFit` when the file's schema is not the chain's starting shape, or a converter
/// leaves a required field empty or fills one with the wrong type. Nothing is applied
/// either way: this is pass one.
fn migrate(
    arena: Allocator,
    out: *data.BlockWriter,
    chain: []const data.Migration,
    target: data.Schema,
    fields: []const Field,
    blocks: data.Blocks,
    blocks_offset: u32,
    count: u32,
) (error{ DoesNotFit, SaveCorrupt } || Allocator.Error)!u32 {
    const from = chain[0].from;
    if (!prefixAgrees(fields, from.fields)) return error.DoesNotFit;
    const base = out.beginArray(target.fields, count) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.DoesNotFit,
    };
    const old = try arena.alloc(?data.Value, from.fields.len);
    var dense: u32 = 0;
    while (dense < count) : (dense += 1) {
        // In bounds: `planFor` checked every block before asking.
        const view = blocks.blockInArray(blocks_offset, fields, dense).?;
        for (old, 0..) |*slot, i| {
            slot.* = view.valueAt(arena, @intCast(i)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.SaveCorrupt,
            };
        }
        const new = try data.migration.walk(arena, chain, target, old);
        const block = out.blockIn(base, target.fields, dense);
        for (target.fields, new, 0..) |field, slot, i| {
            const v = slot orelse {
                if (field.presence == .required) return error.DoesNotFit;
                continue;
            };
            block.set(i, v) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.DoesNotFit,
            };
        }
    }
    return base;
}

/// Converts `count` blocks written against `old_schema` through a native `Upgrade` into the
/// struct, then lays each against `target` with the type's own `serialize`, so what the
/// converter wrote is checked as any value is. `DoesNotFit` when the converter declines, or
/// its struct does not serialize.
fn upgradeBlocks(
    arena: Allocator,
    out: *data.BlockWriter,
    up: component.Upgrade,
    reg: component.Registration,
    target: data.Schema,
    old_schema: data.Schema,
    blocks: data.Blocks,
    blocks_offset: u32,
    count: u32,
) (error{DoesNotFit} || Allocator.Error)!u32 {
    const serialize = reg.serialize orelse return error.DoesNotFit;
    const base = out.beginArray(target.fields, count) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.DoesNotFit,
    };
    const len = @max(reg.size, 1);
    const temp_ptr = arena.rawAlloc(len, .fromByteUnits(reg.alignment), @returnAddress()) orelse return error.OutOfMemory;
    const temp = temp_ptr[0..len];
    var dense: u32 = 0;
    while (dense < count) : (dense += 1) {
        // In bounds: `planFor` checked every block before asking.
        const view = blocks.blockInArray(blocks_offset, old_schema.fields, dense).?;
        if (reg.construct) |construct| construct(reg.ctx, temp.ptr) else @memset(temp, 0);
        const converted = up.convert(up.ctx, view, old_schema, temp.ptr);
        const written = if (converted) serialize(reg.ctx, temp.ptr, out.blockIn(base, target.fields, dense)) else {};
        if (reg.destruct) |destruct| destruct(reg.ctx, temp.ptr);
        if (!converted) return error.DoesNotFit;
        written catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.DoesNotFit,
        };
    }
    return base;
}

/// Whether two field lists agree everywhere they overlap.
///
/// A schema may only append, so the shorter one being a prefix of the longer is exactly
/// what compatibility means (`content-schemas.md` §3).
fn prefixAgrees(a: []const Field, b: []const Field) bool {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| {
        if (!x.eql(y)) return false;
    }
    return true;
}

fn sectionAt(bytes: []const u8, header_offset: usize) ?[]const u8 {
    const offset = std.mem.readInt(u32, bytes[header_offset..][0..4], .little);
    const len = std.mem.readInt(u32, bytes[header_offset + 4 ..][0..4], .little);
    if (offset % section_align != 0) return null;
    if (@as(u64, offset) + len > bytes.len) return null;
    return bytes[offset..][0..len];
}

fn stringAt(strings: []const u8, ref: *const [8]u8) ?[]const u8 {
    const offset = std.mem.readInt(u32, ref[0..4], .little);
    const len = std.mem.readInt(u32, ref[4..8], .little);
    const end = @as(u64, offset) + len;
    if (end > strings.len) return null;
    return strings[offset..][0..len];
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const derive = @import("derive.zig");
const package_report = @import("package_report.zig");
const layout_mod = @import("layout.zig");

const Pos = struct {
    pub const component = "test:pos";
    x: f32 = 0,
    y: f32 = 0,
};

const Health = struct {
    pub const component = "test:health";
    hp: i32 = 100,
    alive: bool = true,
};

const Link = struct {
    pub const component = "test:link";
    /// The field that only works because identity survives a reload.
    other: Entity = .none,
    texture: core.ContentId = .none,
};

const Player = struct {
    pub const component = "test:player";
};

/// A world with the four types above registered, and nothing else.
const Fixture = struct {
    gpa: Allocator,
    registry: data.Registry,
    world: World,
    pos: component.ComponentType = .none,
    health: component.ComponentType = .none,
    link: component.ComponentType = .none,
    player: component.ComponentType = .none,

    fn init(gpa: Allocator) !*Fixture {
        const self = try gpa.create(Fixture);
        self.* = .{ .gpa = gpa, .registry = .init(gpa, .default), .world = undefined };
        self.world = .init(gpa, &self.registry, .default);
        self.pos = try self.world.registerComponent(derive.componentType(Pos));
        self.health = try self.world.registerComponent(derive.componentType(Health));
        self.link = try self.world.registerComponent(derive.componentType(Link));
        self.player = try self.world.registerComponent(derive.componentType(Player));
        return self;
    }

    fn deinit(self: *Fixture) void {
        self.world.deinit();
        self.registry.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    fn add(self: *Fixture, e: Entity, t: component.ComponentType, value: anytype) !void {
        const bytes = std.mem.asBytes(&value);
        _ = try self.world.addComponent(e, t, bytes[0..@sizeOf(@TypeOf(value))]);
    }

    fn get(self: *Fixture, comptime T: type, e: Entity, t: component.ComponentType) ?T {
        const bytes = self.world.getComponent(e, t) orelse return null;
        var out: T = undefined;
        @memcpy(std.mem.asBytes(&out)[0..@sizeOf(T)], bytes);
        return out;
    }
};

/// Builds the same world every time: four entities, one of them destroyed so the pool has
/// a hole and a reused slot, and a component that refers to another entity.
fn populate(f: *Fixture) !struct { a: Entity, b: Entity, c: Entity, gone: Entity } {
    const a = try f.world.create();
    const gone = try f.world.create();
    const b = try f.world.create();

    try f.add(a, f.pos, Pos{ .x = 1.5, .y = -2.5 });
    try f.add(a, f.health, Health{ .hp = 42, .alive = false });
    try f.add(gone, f.pos, Pos{ .x = 9, .y = 9 });
    try f.add(b, f.pos, Pos{ .x = 3, .y = 4 });
    try f.add(b, f.link, Link{ .other = a, .texture = try data.id.contentId("test:tex.stone") });
    try f.add(b, f.player, Player{});

    // Destroyed after its components were added, so the dense arrays have had a hole
    // swapped out of them and the pool has a free slot with an advanced generation.
    try testing.expect(f.world.destroy(gone));
    const c = try f.world.create(); // reuses `gone`'s slot at a new generation
    try f.add(c, f.pos, Pos{ .x = -1, .y = -1 });

    return .{ .a = a, .b = b, .c = c, .gone = gone };
}

fn saveOf(f: *Fixture) !std.ArrayList(u8) {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(f.gpa);
    try f.world.save(&bytes);
    return bytes;
}

test "a world survives a round trip through a save" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    const summary = try g.world.load(bytes.items, .default);

    try testing.expectEqual(@as(u32, 3), summary.entities);
    try testing.expectEqual(@as(u32, 6), summary.components);
    try testing.expectEqual(@as(u32, 0), summary.skipped_types);

    // The same handles, not merely the same number of entities.
    try testing.expect(g.world.contains(e.a));
    try testing.expect(g.world.contains(e.b));
    try testing.expect(g.world.contains(e.c));
    // And the destroyed one is still destroyed, at the generation it died at.
    try testing.expect(!g.world.contains(e.gone));

    try testing.expectEqual(@as(f32, 1.5), g.get(Pos, e.a, g.pos).?.x);
    try testing.expectEqual(@as(f32, -2.5), g.get(Pos, e.a, g.pos).?.y);
    try testing.expectEqual(@as(i32, 42), g.get(Health, e.a, g.health).?.hp);
    try testing.expectEqual(false, g.get(Health, e.a, g.health).?.alive);
    try testing.expectEqual(@as(f32, 3), g.get(Pos, e.b, g.pos).?.x);
    try testing.expect(g.world.hasComponent(e.b, g.player));
    try testing.expect(!g.world.hasComponent(e.a, g.player));
    try testing.expect(g.get(Health, e.b, g.health) == null);
}

test "an entity reference inside a component still points at the same entity" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    _ = try g.world.load(bytes.items, .default);

    // This is the whole reason the pool's exact state is in the file. `other` is a raw
    // 64-bit handle written by a serializer that has no idea it is one — no remapping
    // pass, and `scene` never has to know which fields are entity references.
    const link = g.get(Link, e.b, g.link).?;
    try testing.expect(link.other.eql(e.a));
    try testing.expect(g.world.contains(link.other));
    try testing.expectEqual(@as(f32, 1.5), g.get(Pos, link.other, g.pos).?.x);
    try testing.expect(link.texture.eql(try data.id.contentId("test:tex.stone")));
}

test "a reloaded world hands out the handles the original would have" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    _ = try g.world.load(bytes.items, .default);

    // Not just the same count: the next entity each world creates is the same handle, and
    // the one after it too. Anything less and a save-reload changes what a later handle
    // means.
    for (0..3) |_| {
        const original = try f.world.create();
        const reloaded = try g.world.create();
        try testing.expect(original.eql(reloaded));
    }
}

test "iteration order survives the round trip" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    _ = try g.world.load(bytes.items, .default);

    // Dense order is written and restored in dense order, so a query visits the same
    // entities in the same sequence — including the swap-removal shuffle that destroying
    // an entity left behind. §5's rule is only worth anything if a reload keeps it.
    var before = f.world.query(&.{f.pos});
    var after = g.world.query(&.{g.pos});
    while (before.next()) |expected| {
        const actual = after.next() orelse return error.TestUnexpectedResult;
        try testing.expect(expected.eql(actual));
    }
    try testing.expect(after.next() == null);
}

test "two saves of one world are byte-identical" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var first = try saveOf(f);
    defer first.deinit(gpa);
    var second = try saveOf(f);
    defer second.deinit(gpa);
    try testing.expectEqualSlices(u8, first.items, second.items);
}

test "a component type the build does not know is skipped, not fatal" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    // A build without the mod that defined `test:link` and `test:player`.
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    const pos = try world.registerComponent(derive.componentType(Pos));

    const summary = try world.load(bytes.items, .default);
    try testing.expectEqual(@as(u32, 3), summary.entities);
    try testing.expectEqual(@as(u32, 3), summary.skipped_types); // health, link, player
    try testing.expectEqual(@as(u32, 3), summary.components);

    // The entities are all there, minus the components this build cannot name.
    try testing.expect(world.contains(e.a));
    try testing.expect(world.getComponent(e.a, pos) != null);
}

test "a type whose schema disagrees with the save is skipped" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    // Same content ID, fields in the other order. Reading by position would put `y` into
    // `x` and report success, which is worse than not loading it at all.
    const Swapped = struct {
        pub const component = "test:pos";
        y: f32 = 0,
        x: f32 = 0,
    };
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    const pos = try world.registerComponent(derive.componentType(Swapped));

    const summary = try world.load(bytes.items, .default);
    try testing.expectEqual(@as(u32, 3), summary.entities);
    try testing.expectEqual(@as(u32, 0), world.componentCount(pos));
    try testing.expectEqual(@as(u32, 4), summary.skipped_types);
}

test "a type that cannot be serialized is left out of the file" {
    const gpa = testing.allocator;
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();

    // A registration with no codec at all: something purely internal, or a derived cache.
    var info = derive.componentType(Pos);
    info.serialize = null;
    info.deserialize = null;
    const pos = try world.registerComponent(info);

    const e = try world.create();
    _ = try world.addComponent(e, pos, null);

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try world.save(&bytes);

    const f = try Fixture.init(gpa);
    defer f.deinit();
    const summary = try f.world.load(bytes.items, .default);
    // The entity is saved; its unsaveable component is not, and its absence is not an
    // error on either side.
    try testing.expectEqual(@as(u32, 1), summary.entities);
    try testing.expectEqual(@as(u32, 0), summary.components);
    try testing.expectEqual(@as(u32, 0), summary.skipped_types);
    try testing.expect(!f.world.hasComponent(e, f.pos));
}

test "loading into a world that already has entities is refused" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    _ = try g.world.create();
    try testing.expectError(error.WorldNotEmpty, g.world.load(bytes.items, .default));
}

test "a load over a live world replaces its entities, and a refused one leaves them" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);
    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    const mine = try g.world.create();
    try g.add(mine, g.pos, Pos{ .x = 7, .y = 7 });
    const other = try g.world.create();
    try g.add(other, g.health, Health{ .hp = 1, .alive = true });

    // Refused files first: each one leaves both entities exactly as they were.
    try testing.expectError(error.NotASave, g.world.loadOver("not a save", .default, null));
    var corrupt = try bytes.clone(gpa);
    defer corrupt.deinit(gpa);
    std.mem.writeInt(u32, corrupt.items[16..20], 999, .little); // a slot count past its section
    try testing.expectError(error.SaveCorrupt, g.world.loadOver(corrupt.items, .default, null));
    try testing.expectEqual(@as(u32, 2), g.world.entityCount());
    try testing.expectEqual(@as(f32, 7), g.get(Pos, mine, g.pos).?.x);

    const summary = try g.world.loadOver(bytes.items, .default, null);
    try testing.expectEqual(@as(u32, 3), summary.entities);
    try testing.expectEqual(@as(u32, 3), g.world.entityCount());
    // The save's handles, exactly, and nothing of what the world held before.
    try testing.expectEqual(@as(f32, 1.5), g.get(Pos, e.a, g.pos).?.x);
    try testing.expect(g.world.contains(e.c));
    try testing.expect(!g.world.contains(e.gone));
    try testing.expectEqual(@as(u32, 1), g.world.componentCount(g.health)); // `a`'s, not `other`'s

    // And it saves as the world it came from.
    var again = try saveOf(g);
    defer again.deinit(gpa);
    try testing.expectEqualSlices(u8, bytes.items, again.items);
}

test "a save is recognised by its own magic and version" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);
    try testing.expectEqual(format_version, versionOf(bytes.items).?);
    try testing.expect(versionOf("nope") == null);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    try testing.expectError(error.NotASave, g.world.load("not a save at all", .default));
    try testing.expectError(error.NotASave, g.world.load(&.{}, .default));

    // A save from a later Foundry says so, rather than saying it is not a save.
    var future = try bytes.clone(gpa);
    defer future.deinit(gpa);
    std.mem.writeInt(u32, future.items[4..8], format_version + 1, .little);
    try testing.expectError(error.SaveUnsupportedVersion, g.world.load(future.items, .default));

    // And a flag bit this build does not know changes how bytes are read, so it is
    // refused rather than ignored.
    var flagged = try bytes.clone(gpa);
    defer flagged.deinit(gpa);
    std.mem.writeInt(u32, flagged.items[8..12], 1, .little);
    try testing.expectError(error.SaveUnsupportedFlags, g.world.load(flagged.items, .default));
}

test "one changed byte anywhere is refused or loads cleanly, never anything else" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    // The `.fpk` reader's test, applied to the same discipline: every single-byte change,
    // every bit. Nothing here may read out of bounds, allocate wildly or panic — and a
    // load that succeeds must produce a world that is still internally consistent.
    for (0..bytes.items.len) |i| {
        for ([_]u8{ 0x00, 0x01, 0x7f, 0x80, 0xff }) |patch| {
            const original = bytes.items[i];
            if (original == patch) continue;
            bytes.items[i] = patch;
            defer bytes.items[i] = original;

            const g = try Fixture.init(gpa);
            defer g.deinit();
            const summary = g.world.load(bytes.items, .default) catch continue;
            try testing.expectEqual(summary.entities, g.world.entityCount());
        }
    }
}

test "an empty world round-trips" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);

    const g = try Fixture.init(gpa);
    defer g.deinit();
    const summary = try g.world.load(bytes.items, .default);
    try testing.expectEqual(@as(u32, 0), summary.entities);
    try testing.expectEqual(@as(u32, 0), summary.components);
    // Four registered types, all of them empty, all of them still carried — so a save of
    // an empty world still says what shape its components had.
    try testing.expectEqual(@as(u32, 0), summary.skipped_types);
}

test "clear leaves the world usable and the old handles stale" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);

    f.world.clear();
    try testing.expectEqual(@as(u32, 0), f.world.entityCount());
    try testing.expectEqual(@as(u32, 0), f.world.componentCount(f.pos));
    try testing.expect(!f.world.contains(e.a));

    // And the slots come back at advanced generations, so a handle held across a clear
    // does not come back looking live.
    const fresh = try f.world.create();
    try testing.expect(!fresh.eql(e.a));
    try testing.expect(f.world.contains(fresh));
}

// -- version 2: the package set and storage (`saves.md` §3, §7) ------------------------

const test_counter_fields = [_]Field{
    .{ .name = "launches", .type = .u32 },
    .{ .name = "motto", .type = .string },
};

fn testPackages() ![3]Package {
    return .{
        .{ .id = try data.id.contentId("foundry:core"), .name = "foundry:core", .version = 1 },
        .{ .id = try data.id.contentId("test:content"), .name = "test:content", .version = 4 },
        .{ .id = try data.id.contentId("orbiter:content"), .name = "orbiter:content", .version = 1, .native = true },
    };
}

fn testStorage(package: []const u8, launches: u32, motto: []const u8) !Storage {
    const S = struct {
        var values: [8][2]?data.Value = undefined;
        var next: usize = 0;
    };
    const slot = &S.values[S.next % S.values.len];
    S.next += 1;
    slot.* = .{ .{ .int = launches }, .{ .string = motto } };
    return .{
        .package = try data.id.contentId(package),
        .schema = .{ .id = try data.SchemaId.parse("test:counter"), .version = 1, .fields = &test_counter_fields },
        .values = slot,
    };
}

fn saveWithExtras(f: *Fixture, extras: Extras) !std.ArrayList(u8) {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(f.gpa);
    try f.world.saveWith(extras, &bytes);
    return bytes;
}

fn writeCareless(f: *Fixture, extras: Extras) !std.ArrayList(u8) {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(f.gpa);
    try writeUnchecked(&f.world, f.gpa, extras, &bytes);
    return bytes;
}

/// The same world as a version 1 file, as M4 to M46 wrote it: version 2 with no package set
/// is version 1's sections behind a header 16 bytes longer, both new sections empty.
fn downgrade(gpa: Allocator, v2: []const u8) !std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, v2[0..header_size_v1]);
    try out.appendSlice(gpa, v2[header_size..]);
    std.mem.writeInt(u32, out.items[4..8], 1, .little);
    var at: usize = 24;
    while (at < header_size_v1) : (at += 8) {
        const offset = std.mem.readInt(u32, out.items[at..][0..4], .little);
        std.mem.writeInt(u32, out.items[at..][0..4], offset - (header_size - header_size_v1), .little);
    }
    return out;
}

test "a version 2 save carries its package set and storage, and re-saves byte for byte" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);

    const packages = try testPackages();
    const storage = [_]Storage{
        try testStorage("orbiter:content", 7, "round and round"),
        try testStorage("test:content", 2, ""),
    };
    var bytes = try saveWithExtras(f, .{ .packages = &packages, .storage = &storage });
    defer bytes.deinit(gpa);
    try testing.expectEqual(@as(?u32, 2), versionOf(bytes.items));

    const g = try Fixture.init(gpa);
    defer g.deinit();
    var saved: Saved = .init(gpa);
    defer saved.deinit();
    const summary = try g.world.loadWith(bytes.items, .default, &saved);
    try testing.expectEqual(@as(u32, 3), summary.entities);
    try testing.expectEqual(@as(u32, 6), summary.components);
    try testing.expect(g.world.contains(e.b));

    try testing.expectEqual(@as(u32, 2), saved.format_version);
    const back = saved.packages.?;
    try testing.expectEqual(@as(usize, 3), back.len);
    try testing.expectEqualStrings("orbiter:content", back[2].name);
    try testing.expect(back[2].native);
    try testing.expectEqual(@as(u32, 4), back[1].version);
    try testing.expect(!back[1].native);

    // Storage comes back in load order, whatever order it was given in.
    try testing.expectEqual(@as(usize, 2), saved.storage.len);
    try testing.expect(saved.storage[0].package.eql(packages[1].id));
    try testing.expect(saved.storage[1].package.eql(packages[2].id));
    try testing.expectEqual(@as(i128, 7), saved.storage[1].values[0].?.int);

    // Kept past the bytes it was read from, as a host keeps an absent package's storage.
    var copy = try bytes.clone(gpa);
    defer copy.deinit(gpa);
    @memset(bytes.items, 0);
    try testing.expectEqualStrings("round and round", saved.storage[1].values[1].?.string);

    // Save, load and save is the same file.
    var again = try saveWithExtras(g, saved.extras());
    defer again.deinit(gpa);
    try testing.expectEqualSlices(u8, copy.items, again.items);

    // And two hosts listing the same storage in different orders write the same bytes.
    const reversed = [_]Storage{ storage[1], storage[0] };
    var other = try saveWithExtras(f, .{ .packages = &packages, .storage = &reversed });
    defer other.deinit(gpa);
    try testing.expectEqualSlices(u8, copy.items, other.items);
}

test "a save with no package set says so, and a version 1 file still reads" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    const e = try populate(f);

    var bytes = try saveOf(f);
    defer bytes.deinit(gpa);
    var v1 = try downgrade(gpa, bytes.items);
    defer v1.deinit(gpa);
    try testing.expectEqual(@as(?u32, 1), versionOf(v1.items));

    for ([_][]const u8{ bytes.items, v1.items }, [_]u32{ 2, 1 }) |file, version| {
        const g = try Fixture.init(gpa);
        defer g.deinit();
        var saved: Saved = .init(gpa);
        defer saved.deinit();
        const summary = try g.world.loadWith(file, .default, &saved);
        try testing.expectEqual(@as(u32, 3), summary.entities);
        try testing.expectEqual(@as(u32, 6), summary.components);
        try testing.expect(g.get(Link, e.b, g.link).?.other.eql(e.a));
        try testing.expectEqual(version, saved.format_version);
        try testing.expect(saved.packages == null);
        try testing.expectEqual(@as(usize, 0), saved.storage.len);

        // A version 1 file re-saves as version 2 with the same world.
        var resaved = try saveOf(g);
        defer resaved.deinit(gpa);
        try testing.expectEqualSlices(u8, bytes.items, resaved.items);
    }

    // A version 2 header cut short is corrupt, not a version 1 file.
    const g = try Fixture.init(gpa);
    defer g.deinit();
    try testing.expectError(error.SaveCorrupt, g.world.load(bytes.items[0..80], .default));
}

test "a load keeps what it skipped, and the report lays it against the missing package" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);
    const packages = try testPackages();
    var bytes = try saveWithExtras(f, .{ .packages = &packages });
    defer bytes.deinit(gpa);

    // A build without `test:content`, whose namespace three of the four types carry.
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    _ = try world.registerComponent(derive.componentType(Pos));
    var saved: Saved = .init(gpa);
    defer saved.deinit();
    const summary = try world.loadWith(bytes.items, .default, &saved);
    try testing.expectEqual(@as(usize, summary.skipped_types), saved.skipped.len);
    var skipped_components: u32 = 0;
    for (saved.skipped) |s| {
        try testing.expect(std.mem.startsWith(u8, s.name, "test:"));
        try testing.expect(!s.unmigrated);
        skipped_components += s.components;
    }
    try testing.expect(skipped_components > 0);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report = try package_report.compare(arena.allocator(), &saved, &.{ packages[0], packages[2] });
    try testing.expect(report.known);
    try testing.expectEqual(@as(usize, 1), report.missing.len);
    try testing.expect(report.missing[0].package.id.eql(packages[1].id));
    try testing.expectEqual(@as(u32, 3), report.missing[0].types);
    try testing.expectEqual(skipped_components, report.missing[0].components);

    // A version 1 file says nothing about its set, and the report says "unknown".
    var plain = try saveOf(f);
    defer plain.deinit(gpa);
    var v1 = try downgrade(gpa, plain.items);
    defer v1.deinit(gpa);
    const g = try Fixture.init(gpa);
    defer g.deinit();
    var old: Saved = .init(gpa);
    defer old.deinit();
    _ = try g.world.loadWith(v1.items, .default, &old);
    try testing.expect(!(try package_report.compare(arena.allocator(), &old, &packages)).known);
}

test "a writer refuses a package set or storage that disagrees with itself" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);

    var packages = try testPackages();
    const twice = [_]Package{ packages[0], packages[1], packages[0] };
    try testing.expectError(error.SavePackageListedTwice, f.world.saveWith(.{ .packages = &twice }, &out));

    var wrong = packages;
    wrong[1].name = "test:other";
    try testing.expectError(error.SavePackageIdMismatch, f.world.saveWith(.{ .packages = &wrong }, &out));
    wrong[1].name = "not an id";
    try testing.expectError(error.SavePackageIdMismatch, f.world.saveWith(.{ .packages = &wrong }, &out));

    const unlisted = [_]Storage{try testStorage("test:elsewhere", 1, "")};
    try testing.expectError(error.SaveStorageUnlisted, f.world.saveWith(.{ .packages = &packages, .storage = &unlisted }, &out));
    try testing.expectError(error.SaveStorageUnlisted, f.world.saveWith(.{ .storage = &unlisted }, &out));

    const doubled = [_]Storage{ try testStorage("test:content", 1, ""), try testStorage("test:content", 2, "") };
    try testing.expectError(error.SaveStorageListedTwice, f.world.saveWith(.{ .packages = &packages, .storage = &doubled }, &out));

    var mistyped = try testStorage("test:content", 1, "");
    const bad_values = [_]?data.Value{ .{ .string = "seven" }, null };
    mistyped.values = &bad_values;
    try testing.expectError(error.SaveStorageInvalid, f.world.saveWith(.{ .packages = &packages, .storage = &.{mistyped} }, &out));

    var big = try testStorage("test:content", 1, "");
    big.schema.fields = &huge_fields;
    big.values = &(.{null} ** huge_fields.len);
    try testing.expectError(error.SaveStorageInvalid, f.world.saveWith(.{ .packages = &packages, .storage = &.{big} }, &out));
    try testing.expectEqual(@as(usize, 0), out.items.len);
    packages[0].version = 2; // still a valid set
    try f.world.saveWith(.{ .packages = &packages }, &out);
}

/// A storage schema past `max_storage_bytes`: three inline structs of 3,000 `u64`s.
const huge_row = [_]Field{.{ .name = "n", .type = .u64 }} ** 3000;
const huge_fields = [_]Field{.{ .name = "row", .type = .{ .nested = &huge_row } }} ** 3;

test "a reader refuses a package set or storage that disagrees with itself" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);
    const g = try Fixture.init(gpa);
    defer g.deinit();

    const packages = try testPackages();
    {
        const twice = [_]Package{ packages[0], packages[1], packages[0] };
        var bytes = try writeCareless(f, .{ .packages = &twice });
        defer bytes.deinit(gpa);
        try testing.expectError(error.SavePackageListedTwice, g.world.load(bytes.items, .default));
    }
    {
        var wrong = packages;
        wrong[1].name = "test:other";
        var bytes = try writeCareless(f, .{ .packages = &wrong });
        defer bytes.deinit(gpa);
        try testing.expectError(error.SavePackageIdMismatch, g.world.load(bytes.items, .default));
    }
    {
        const unlisted = [_]Storage{try testStorage("test:elsewhere", 1, "")};
        var bytes = try writeCareless(f, .{ .packages = &packages, .storage = &unlisted });
        defer bytes.deinit(gpa);
        try testing.expectError(error.SaveStorageUnlisted, g.world.load(bytes.items, .default));
        var bare = try writeCareless(f, .{ .storage = &unlisted });
        defer bare.deinit(gpa);
        try testing.expectError(error.SaveStorageUnlisted, g.world.load(bare.items, .default));
    }
    {
        const doubled = [_]Storage{ try testStorage("test:content", 1, ""), try testStorage("test:content", 2, "") };
        var bytes = try writeCareless(f, .{ .packages = &packages, .storage = &doubled });
        defer bytes.deinit(gpa);
        try testing.expectError(error.SaveStorageListedTwice, g.world.load(bytes.items, .default));
    }
    {
        var big = try testStorage("test:content", 1, "");
        big.schema.fields = &huge_fields;
        big.values = &(.{null} ** huge_fields.len);
        var bytes = try writeCareless(f, .{ .packages = &packages, .storage = &.{big} });
        defer bytes.deinit(gpa);
        try testing.expectError(error.SaveStorageInvalid, g.world.load(bytes.items, .default));
    }
    {
        const storage = [_]Storage{try testStorage("test:content", 1, "")};
        var bytes = try saveWithExtras(f, .{ .packages = &packages, .storage = &storage });
        defer bytes.deinit(gpa);
        // A section outside the file.
        var past = try bytes.clone(gpa);
        defer past.deinit(gpa);
        std.mem.writeInt(u32, past.items[72..76], @intCast(alignUp(@intCast(past.items.len))), .little);
        try testing.expectError(error.SaveCorrupt, g.world.load(past.items, .default));
        // Storage that is not whole entries.
        var ragged = try bytes.clone(gpa);
        defer ragged.deinit(gpa);
        std.mem.writeInt(u32, ragged.items[84..88], storage_entry_size - 1, .little);
        try testing.expectError(error.SaveCorrupt, g.world.load(ragged.items, .default));
        // A package section that is not one reference.
        var long = try bytes.clone(gpa);
        defer long.deinit(gpa);
        std.mem.writeInt(u32, long.items[76..80], 16, .little);
        try testing.expectError(error.SaveCorrupt, g.world.load(long.items, .default));
        // None of it touched the world.
        try testing.expectEqual(@as(u32, 0), g.world.entityCount());
        _ = try g.world.load(bytes.items, .default);
    }
}

test "one changed byte in a version 2 save is refused or loads cleanly" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    const packages = try testPackages();
    const storage = [_]Storage{try testStorage("orbiter:content", 3, "spin")};
    var bytes = try saveWithExtras(f, .{ .packages = &packages, .storage = &storage });
    defer bytes.deinit(gpa);

    for (0..bytes.items.len) |i| {
        for ([_]u8{ 0x00, 0x01, 0x7f, 0x80, 0xff }) |patch| {
            const original = bytes.items[i];
            if (original == patch) continue;
            bytes.items[i] = patch;
            defer bytes.items[i] = original;

            const g = try Fixture.init(gpa);
            defer g.deinit();
            var saved: Saved = .init(gpa);
            defer saved.deinit();
            const summary = g.world.loadWith(bytes.items, .default, &saved) catch {
                // Refused means nothing came back.
                try testing.expect(saved.packages == null);
                continue;
            };
            try testing.expectEqual(summary.entities, g.world.entityCount());
            // Whatever survived still satisfies the rules a writer enforces, so it re-saves.
            var resaved: std.ArrayList(u8) = .empty;
            defer resaved.deinit(gpa);
            g.world.saveWith(saved.extras(), &resaved) catch |err| switch (err) {
                // A patched schema can describe a storage block the values do not fill.
                error.SaveStorageInvalid => {},
                else => return err,
            };
        }
    }
}

// -- migration (`saves.md` §4, ADR-0103) -----------------------------------------------

/// `test:meter` at version 1: an integer hit-point count.
const MeterV1 = struct {
    pub const component = "test:meter";
    hp: i32 = 0,
};

const meter_v1_fields = [_]Field{.{ .name = "hp", .type = .i32 }};
const meter_v2_fields = [_]Field{.{ .name = "health", .type = .i32 }};

fn meterSchema(version: u32, fields: []const Field) data.Schema {
    return .{ .id = data.SchemaId.parse("test:meter") catch unreachable, .version = version, .fields = fields };
}

/// v1 to v2 renamed the field; v2 to v3 made it a fraction of a maximum, a unit change.
fn meterRename(_: Allocator, old: []const ?data.Value, new: []?data.Value) Allocator.Error!void {
    new[0] = old[0];
}

fn meterToFraction(_: Allocator, old: []const ?data.Value, new: []?data.Value) Allocator.Error!void {
    const hp: f64 = @floatFromInt(old[0].?.int);
    new[0] = .{ .float = hp / 200 };
    new[1] = .{ .float = 200 };
}

/// A converter that answers in the wrong type, as a buggy one would.
fn meterWrong(_: Allocator, _: []const ?data.Value, new: []?data.Value) Allocator.Error!void {
    new[0] = .{ .string = "full" };
    new[1] = .{ .float = 200 };
}

const meter_history = [_]data.Migration{
    .{ .from = meterSchema(1, &meter_v1_fields), .convert = meterRename },
    .{ .from = meterSchema(2, &meter_v2_fields), .convert = meterToFraction },
};

const MeterV3 = struct {
    pub const component = "test:meter";
    pub const component_version: u32 = 3;
    pub const component_migrations: []const data.Migration = &meter_history;
    health: f32 = 0,
    max: f32 = 0,
};

/// A world at version 1 of `test:meter` with `Pos` beside it, saved.
fn meterSave(gpa: Allocator) !struct { bytes: std.ArrayList(u8), a: Entity, b: Entity } {
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    const meter = try world.registerComponent(derive.componentType(MeterV1));
    const pos = try world.registerComponent(derive.componentType(Pos));
    const a = try world.create();
    const b = try world.create();
    _ = try world.addComponent(a, meter, std.mem.asBytes(&MeterV1{ .hp = 150 }));
    _ = try world.addComponent(b, meter, std.mem.asBytes(&MeterV1{ .hp = 50 }));
    _ = try world.addComponent(b, pos, std.mem.asBytes(&Pos{ .x = 1, .y = 2 }));
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    try world.save(&bytes);
    return .{ .bytes = bytes, .a = a, .b = b };
}

/// Loads `bytes` into a world whose `test:meter` is `info`.
fn meterLoad(gpa: Allocator, bytes: []const u8, info: component.ComponentTypeInfo, check: anytype) !void {
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    const meter = try world.registerComponent(info);
    const pos = try world.registerComponent(derive.componentType(Pos));
    const summary = try world.load(bytes, .default);
    try check.run(&world, meter, pos, summary);
}

test "a two-step chain converts an old component to the current version" {
    const gpa = testing.allocator;
    var old = try meterSave(gpa);
    defer old.bytes.deinit(gpa);
    const a = old.a;
    const b = old.b;
    try meterLoad(gpa, old.bytes.items, derive.componentType(MeterV3), struct {
        a: Entity,
        b: Entity,
        fn run(self: @This(), world: *World, meter: component.ComponentType, pos: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 1), summary.migrated_types);
            try testing.expectEqual(@as(u32, 0), summary.unmigrated_types);
            try testing.expectEqual(@as(u32, 0), summary.skipped_types);
            try testing.expectEqual(@as(u32, 3), summary.components);
            var got: MeterV3 = undefined;
            @memcpy(std.mem.asBytes(&got), world.getComponent(self.a, meter).?);
            try testing.expectEqual(@as(f32, 0.75), got.health);
            try testing.expectEqual(@as(f32, 200), got.max);
            @memcpy(std.mem.asBytes(&got), world.getComponent(self.b, meter).?);
            try testing.expectEqual(@as(f32, 0.25), got.health);
            try testing.expect(world.getComponent(self.b, pos) != null);
        }
    }{ .a = a, .b = b });

    // A converted world saves at the current version, and reads back with nothing to do.
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    _ = try world.registerComponent(derive.componentType(MeterV3));
    _ = try world.registerComponent(derive.componentType(Pos));
    _ = try world.load(old.bytes.items, .default);
    var current: std.ArrayList(u8) = .empty;
    defer current.deinit(gpa);
    try world.save(&current);
    try meterLoad(gpa, current.items, derive.componentType(MeterV3), struct {
        fn run(_: @This(), _: *World, _: component.ComponentType, _: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 0), summary.migrated_types);
            try testing.expectEqual(@as(u32, 3), summary.components);
        }
    }{});
}

test "a gap in the chain, or a converter that does not fit, skips the type and is counted apart" {
    const gpa = testing.allocator;
    var old = try meterSave(gpa);
    defer old.bytes.deinit(gpa);

    const Unmigrated = struct {
        fn run(_: @This(), world: *World, meter: component.ComponentType, pos: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 1), summary.unmigrated_types);
            try testing.expectEqual(@as(u32, 0), summary.skipped_types);
            try testing.expectEqual(@as(u32, 0), summary.migrated_types);
            // The type is absent and everything else loaded, as the first pass found it.
            try testing.expectEqual(@as(u32, 0), world.componentCount(meter));
            try testing.expectEqual(@as(u32, 1), world.componentCount(pos));
            try testing.expectEqual(@as(u32, 2), world.entityCount());
        }
    };

    // Version 2's step alone: nothing starts at version 1.
    var gap = derive.componentType(MeterV3);
    gap.migrations = meter_history[1..];
    try meterLoad(gpa, old.bytes.items, gap, Unmigrated{});

    // No chain at all, and a shape that no longer agrees.
    var none = derive.componentType(MeterV3);
    none.migrations = &.{};
    try meterLoad(gpa, old.bytes.items, none, Unmigrated{});

    // A converter whose answer is the wrong type for the schema.
    const wrong = [_]data.Migration{
        meter_history[0],
        .{ .from = meterSchema(2, &meter_v2_fields), .convert = meterWrong },
    };
    var broken = derive.componentType(MeterV3);
    broken.migrations = &wrong;
    try meterLoad(gpa, old.bytes.items, broken, Unmigrated{});
}

test "a converter after the file's version stops an additive read" {
    const gpa = testing.allocator;
    var old = try meterSave(gpa);
    defer old.bytes.deinit(gpa);

    // Version 2 appended a defaulted field, which needs no converter; version 3 halved the
    // unit and kept the shape, which does. A version 1 file with only version 2's step
    // registered has a gap, and must not be read as though nothing changed.
    const MeterAppended = struct {
        pub const component = "test:meter";
        pub const component_version: u32 = 3;
        pub const component_since = .{ .max = 2 };
        hp: i32 = 0,
        max: i32 = 100,
    };
    const v2_appended = [_]Field{ .{ .name = "hp", .type = .i32 }, .{ .name = "max", .type = .i32, .presence = .{ .default = .{ .int = 100 } }, .since = 2 } };
    const halve = struct {
        fn convert(_: Allocator, o: []const ?data.Value, n: []?data.Value) Allocator.Error!void {
            n[0] = .{ .int = @divTrunc(o[0].?.int, 2) };
            n[1] = o[1];
        }
    }.convert;
    const only_two = [_]data.Migration{.{ .from = meterSchema(2, &v2_appended), .convert = halve }};
    var info = derive.componentType(MeterAppended);
    info.migrations = &only_two;
    try meterLoad(gpa, old.bytes.items, info, struct {
        fn run(_: @This(), world: *World, meter: component.ComponentType, _: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 1), summary.unmigrated_types);
            try testing.expectEqual(@as(u32, 0), world.componentCount(meter));
        }
    }{});

    // With the shape-keeping version 1 step present too, the chain is walked even though
    // version 1's block would have read additively.
    const keep = struct {
        fn convert(_: Allocator, o: []const ?data.Value, n: []?data.Value) Allocator.Error!void {
            n[0] = o[0];
        }
    }.convert;
    const both = [_]data.Migration{
        .{ .from = meterSchema(1, &meter_v1_fields), .convert = keep },
        only_two[0],
    };
    info.migrations = &both;
    const a = old.a;
    try meterLoad(gpa, old.bytes.items, info, struct {
        a: Entity,
        fn run(self: @This(), world: *World, meter: component.ComponentType, _: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 1), summary.migrated_types);
            const got = std.mem.bytesToValue(MeterAppended, world.getComponent(self.a, meter).?);
            try testing.expectEqual(@as(i32, 75), got.hp);
            try testing.expectEqual(@as(i32, 100), got.max);
        }
    }{ .a = a });
}

// -- native upgrades (`saves.md` Step 4's Resolution) ---------------------------------

/// Version 1's `hp` straight to version 3's fraction, as a C mod's converter would.
fn meterUpgrade(_: ?*anyopaque, old: data.fpk.Fields, old_schema: data.Schema, out: [*]u8) bool {
    if (old_schema.version != 1) return false;
    const hp = (old.intAt(0) catch return false) orelse return false;
    const m: MeterV3 = .{ .health = @as(f32, @floatFromInt(hp)) / 200, .max = 200 };
    @memcpy(out[0..@sizeOf(MeterV3)], std.mem.asBytes(&m));
    return true;
}

fn meterDecline(_: ?*anyopaque, _: data.fpk.Fields, _: data.Schema, _: [*]u8) bool {
    return false;
}

/// Writes a NaN, which the type's own codec must refuse.
fn meterNan(_: ?*anyopaque, _: data.fpk.Fields, _: data.Schema, out: [*]u8) bool {
    const m: MeterV3 = .{ .health = std.math.nan(f32), .max = 200 };
    @memcpy(out[0..@sizeOf(MeterV3)], std.mem.asBytes(&m));
    return true;
}

test "a native upgrade converts an old component straight to the current struct" {
    const gpa = testing.allocator;
    var old = try meterSave(gpa);
    defer old.bytes.deinit(gpa);

    const upgrades = [_]component.Upgrade{.{ .from_version = 1, .convert = meterUpgrade }};
    var info = derive.componentType(MeterV3);
    info.migrations = &.{};
    info.upgrades = &upgrades;
    try meterLoad(gpa, old.bytes.items, info, struct {
        a: Entity,
        fn run(self: @This(), world: *World, meter: component.ComponentType, _: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 1), summary.migrated_types);
            try testing.expectEqual(@as(u32, 3), summary.components);
            var got: MeterV3 = undefined;
            @memcpy(std.mem.asBytes(&got), world.getComponent(self.a, meter).?);
            try testing.expectEqual(@as(f32, 0.75), got.health);
            try testing.expectEqual(@as(f32, 200), got.max);
        }
    }{ .a = old.a });

    const Unmigrated = struct {
        fn run(_: @This(), world: *World, meter: component.ComponentType, pos: component.ComponentType, summary: Summary) !void {
            try testing.expectEqual(@as(u32, 1), summary.unmigrated_types);
            try testing.expectEqual(@as(u32, 0), world.componentCount(meter));
            try testing.expectEqual(@as(u32, 1), world.componentCount(pos));
        }
    };
    // A converter that declines, one whose struct does not serialize, and one for version 2
    // only, which stands in the way of an additive read of version 1.
    // The NaN is refused by a layout type's codec, which is what a native mod's type has.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const meter_v3_fields = [_]Field{ .{ .name = "health", .type = .f32 }, .{ .name = "max", .type = .f32 } };
    const laid = try layout_mod.build(arena.allocator(), &meter_v3_fields, &.{
        .{ .name = "health", .offset = @offsetOf(MeterV3, "health") },
        .{ .name = "max", .offset = @offsetOf(MeterV3, "max") },
    }, @sizeOf(MeterV3));
    for ([_]component.Upgrade{
        .{ .from_version = 1, .convert = meterDecline },
        .{ .from_version = 1, .convert = meterNan },
        .{ .from_version = 2, .convert = meterUpgrade },
    }) |up| {
        const one = [_]component.Upgrade{up};
        var bad = try layout_mod.componentType(arena.allocator(), derive.componentType(MeterV3), laid);
        bad.migrations = &.{};
        bad.upgrades = &one;
        try meterLoad(gpa, old.bytes.items, bad, Unmigrated{});
    }
}

test "converters attach to a type once, and never to a handle the world does not hold" {
    const gpa = testing.allocator;
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    var info = derive.componentType(MeterV3);
    info.migrations = &.{};
    const meter = try world.registerComponent(info);

    const first = [_]component.Upgrade{.{ .from_version = 1, .convert = meterUpgrade }};
    const second = [_]component.Upgrade{.{ .from_version = 1, .convert = meterDecline }};
    try world.setUpgrades(meter, &first);
    // A second package's converters cannot replace the first's.
    try testing.expectError(error.UpgradesAlreadySet, world.setUpgrades(meter, &second));
    try testing.expectEqual(@as(usize, 1), world.componentInfo(meter).?.upgrades.len);
    try testing.expect(world.componentInfo(meter).?.upgrades[0].convert == &meterUpgrade);
    try testing.expectError(error.InvalidHandle, world.setUpgrades(.{ .index = 99, .generation = 1 }, &first));
}

// -- the package set alone (`second3d.md` §7) -------------------------------------------

test "a save's packages are read without a world, and outlive the bytes" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    var packages = try testPackages();
    packages[1].loaded = false;
    const storage = [_]Storage{try testStorage("orbiter:content", 7, "round")};
    var bytes = try saveWithExtras(f, .{ .packages = &packages, .storage = &storage });
    defer bytes.deinit(gpa);

    var named = try readPackages(gpa, bytes.items, .default);
    defer named.deinit();
    @memset(bytes.items, 0xaa);
    try testing.expectEqual(@as(u32, 2), named.format_version);
    try testing.expectEqual(packages.len, named.packages.?.len);
    for (packages, named.packages.?) |want, got| try testing.expectEqualDeep(want, got);

    // A save that does not say is not a save made with nothing.
    var silent = try saveOf(f);
    defer silent.deinit(gpa);
    var v1 = try downgrade(gpa, silent.items);
    defer v1.deinit(gpa);
    for ([_][]const u8{ silent.items, v1.items }, [_]u32{ 2, 1 }) |file, version| {
        var unknown = try readPackages(gpa, file, .default);
        defer unknown.deinit();
        try testing.expectEqual(version, unknown.format_version);
        try testing.expect(unknown.packages == null);
    }

    try testing.expectError(error.NotASave, readPackages(gpa, "FPAK", .default));
    std.mem.writeInt(u32, silent.items[4..8], format_version + 1, .little);
    try testing.expectError(error.SaveUnsupportedVersion, readPackages(gpa, silent.items, .default));
}

test "a save's packages read alone are what a load reads, whatever byte is changed or cut" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();
    _ = try populate(f);

    const packages = try testPackages();
    const storage = [_]Storage{try testStorage("orbiter:content", 3, "spin")};
    var bytes = try saveWithExtras(f, .{ .packages = &packages, .storage = &storage });
    defer bytes.deinit(gpa);

    const check = struct {
        fn check(a: Allocator, file: []const u8) !void {
            const g = try Fixture.init(a);
            defer g.deinit();
            var saved: Saved = .init(a);
            defer saved.deinit();
            const loads = if (g.world.loadWith(file, .default, &saved)) |_| true else |_| false;
            var named = readPackages(a, file, .default) catch {
                // Whatever this refuses, a load refuses.
                try testing.expect(!loads);
                return;
            };
            defer named.deinit();
            if (loads) try testing.expectEqualDeep(saved.packages, named.packages);
        }
    }.check;

    for (0..bytes.items.len) |i| {
        try check(gpa, bytes.items[0..i]);
        for ([_]u8{ 0x00, 0x01, 0x7f, 0xff }) |patch| {
            const original = bytes.items[i];
            defer bytes.items[i] = original;
            bytes.items[i] = patch;
            try check(gpa, bytes.items);
        }
    }
}

test "a package set or storage that disagrees with itself is refused by the same names" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa);
    defer f.deinit();

    const good = try testPackages();
    const twice = [_]Package{ good[0], good[0] };
    var misspelled = good;
    misspelled[1].id = good[2].id;
    const stray = [_]Storage{try testStorage("nobody:here", 1, "")};
    const cases = [_]struct { extras: Extras, want: ReadError }{
        .{ .extras = .{ .packages = &twice }, .want = error.SavePackageListedTwice },
        .{ .extras = .{ .packages = &misspelled }, .want = error.SavePackageIdMismatch },
        .{ .extras = .{ .packages = &good, .storage = &stray }, .want = error.SaveStorageUnlisted },
    };
    for (cases) |case| {
        var bytes = try writeCareless(f, case.extras);
        defer bytes.deinit(gpa);
        try testing.expectError(case.want, readPackages(gpa, bytes.items, .default));
    }
}
