//! A package's own storage: one struct per package, not tied to an entity
//! (`docs/design/saves.md` §7, ADR-0102).
//!
//! A mod that wants a launch count, a quest log's flags or a seed registers a schema it
//! declares and a layout for its struct, exactly as it would a component. `Storages` keeps one
//! instance per package, hands its raw bytes to the mod, turns them into a save's `Storage`
//! records, and fills them back from a load, migrating as a component does.
//!
//! **Storage of a package that is absent is kept.** A record whose package registered nothing
//! this session stays as the save had it — bytes, schema and version — and is written into
//! the next save, its package listed with `loaded` false. A player who disables a mod for an
//! evening and saves does not lose that mod's progress for good.
//!
//! **A script's storage is its state** (§6). A package registered with `registerState` holds
//! opaque bytes and the version they were written under. The script manager writes them,
//! `scene` interprets none of them, and they travel as one `foundry:script_state` record.
//!
//! It is a value a host owns beside its world, not part of `World`: a world is entities, and
//! the host already gives a save its package set.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const layout_mod = @import("layout.zig");
const save = @import("save.zig");
const component = @import("component.zig");

const Allocator = std.mem.Allocator;
const Field = data.Field;
const Package = data.package_set.Package;

const log = core.log.scoped(.scene);

/// What a package registers for its storage.
pub const Registration = struct {
    package: core.ContentId,
    /// A schema the package declares. Borrowed for the life of the `Storages`.
    schema: data.Schema,
    /// Where each of the schema's fields sits in the package's struct (ADR-0104).
    layout: []const layout_mod.FieldLayout,
    size: u32,
    /// One per older version of `schema`, oldest first (`saves.md` §4).
    migrations: []const data.Migration = &.{},
    /// A native mod's converters, each from one old version straight to the struct.
    upgrades: []const component.Upgrade = &.{},
};

pub const RegisterError = error{
    /// The package already registered its storage. One record per package.
    StorageRegisteredTwice,
    /// The struct, or its block, past `save.max_storage_bytes`.
    StorageTooLarge,
} || layout_mod.LayoutError || Allocator.Error;

pub const ExtrasError = error{
    /// A registered struct holds a `bool` byte past 1 or a non-finite float.
    StorageNotSerializable,
} || Allocator.Error;

/// What a restore did, one count per record or registration.
pub const Restored = struct {
    /// Registered storage filled from the save as it was.
    filled: u32 = 0,
    /// Registered storage filled through its converter chain.
    migrated: u32 = 0,
    /// Registered storage the save had at a version, or under a schema, with no way across.
    /// Zeroed, as if the save had none, and logged.
    unmigrated: u32 = 0,
    /// Registered storage the save had no record for, zeroed.
    reset: u32 = 0,
    /// Records of packages that registered nothing, kept for the next save.
    kept: u32 = 0,
};

/// The record a script's state is saved as: the state's own version, and its bytes in hex, so
/// the record stays text a save's string section accepts (`saves.md` §6).
pub const state_schema_name = "foundry:script_state";
const state_fields = [_]Field{
    .{ .name = "state_version", .type = .u32 },
    .{ .name = "bytes", .type = .string },
};
pub const state_schema: data.Schema = .{
    .id = data.SchemaId.fromStringUnchecked(state_schema_name),
    .version = 1,
    .fields = &state_fields,
};

/// The most state bytes one package may save, before hex. A script's own bounds keep it far
/// below this; it is here so a forged save cannot ask for more.
pub const max_state_bytes: usize = 256 * 1024;

/// A package's saved state: what its manager wrote, and the version it wrote it under.
pub const State = struct {
    version: u32,
    bytes: []const u8,
};

pub const StateError = error{
    /// `setState` for a package that did not `registerState`.
    StateNotRegistered,
    /// Zero version, or past `max_state_bytes`.
    StateInvalid,
} || Allocator.Error;

const StateEntry = struct {
    package: core.ContentId,
    /// Owned by `gpa`; null until set or restored.
    bytes: ?[]u8 = null,
    version: u32 = 0,
};

const Entry = struct {
    package: core.ContentId,
    schema: data.Schema,
    layout: layout_mod.Layout,
    migrations: []const data.Migration,
    upgrades: []const component.Upgrade,
    bytes: []u8,
};

/// Every struct is aligned to eight bytes, the most any fixed-size field needs, so whatever
/// its layout's alignment the mod's pointer is good for it.
const max_align = 8;

const Outcome = enum { filled, migrated, unmigrated };

pub const Storages = struct {
    gpa: Allocator,
    /// Layouts and structs, which live as long as their registrations.
    arena: std.heap.ArenaAllocator,
    entries: std.ArrayList(Entry) = .empty,
    states: std.ArrayList(StateEntry) = .empty,
    /// The last save restored, owned: its records fill what registers later, and those of
    /// packages that register nothing are written again.
    last: save.Saved,

    pub fn init(gpa: Allocator) Storages {
        return .{ .gpa = gpa, .arena = .init(gpa), .last = .init(gpa) };
    }

    pub fn deinit(self: *Storages) void {
        for (self.states.items) |st| if (st.bytes) |b| self.gpa.free(b);
        self.states.deinit(self.gpa);
        self.entries.deinit(self.gpa);
        self.last.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    /// Registers a package's storage, zeroed, or filled at once from the last save restored
    /// when that save had a record for it.
    pub fn register(self: *Storages, reg: Registration) RegisterError!void {
        if (self.registered(reg.package)) return error.StorageRegisteredTwice;
        if (reg.size > save.max_storage_bytes) return error.StorageTooLarge;
        if (data.fpk.blockSize(reg.schema.fields) > save.max_storage_bytes) return error.StorageTooLarge;
        const arena = self.arena.allocator();
        const layout = try layout_mod.build(arena, reg.schema.fields, reg.layout, reg.size);
        const buffer = try arena.alignedAlloc(u8, .fromByteUnits(max_align), reg.size);
        @memset(buffer, 0);
        try self.entries.append(self.gpa, .{
            .package = reg.package,
            .schema = reg.schema,
            .layout = layout,
            .migrations = reg.migrations,
            .upgrades = reg.upgrades,
            .bytes = buffer,
        });
        const e = &self.entries.items[self.entries.items.len - 1];
        if (self.recordOf(reg.package)) |st| _ = self.fill(e, st);
    }

    /// Registers a package whose storage is a script's state (§6), empty until `setState` or
    /// a restore fills it. A package holds a struct or a state, never both.
    pub fn registerState(self: *Storages, package: core.ContentId) RegisterError!void {
        if (self.registered(package)) return error.StorageRegisteredTwice;
        try self.states.append(self.gpa, .{ .package = package });
        const e = &self.states.items[self.states.items.len - 1];
        if (self.recordOf(package)) |st| _ = self.fillState(e, st);
    }

    /// Replaces a package's state with a copy of `bytes`, to be written by the next save.
    pub fn setState(self: *Storages, package: core.ContentId, version: u32, bytes_in: []const u8) StateError!void {
        const e = self.stateEntryOf(package) orelse return error.StateNotRegistered;
        if (version == 0 or bytes_in.len > max_state_bytes) return error.StateInvalid;
        const copy = try self.gpa.dupe(u8, bytes_in);
        if (e.bytes) |old| self.gpa.free(old);
        e.bytes = copy;
        e.version = version;
    }

    /// A package's state, as last set or restored, or null when there is none. Borrowed
    /// until the next `setState`, `restore` or `deinit`.
    pub fn state(self: *const Storages, package: core.ContentId) ?State {
        for (self.states.items) |e| {
            if (!e.package.eql(package)) continue;
            const b = e.bytes orelse return null;
            return .{ .version = e.version, .bytes = b };
        }
        return null;
    }

    /// A package's struct, to read and write in place, or null when it registered none.
    /// Aligned to eight bytes.
    pub fn bytes(self: *const Storages, package: core.ContentId) ?[]u8 {
        for (self.entries.items) |e| if (e.package.eql(package)) return e.bytes;
        return null;
    }

    /// Fills every registered struct from `saved`, which the call takes over: `saved` is left
    /// empty, and what it held is `last()`. Compare its package set first, or read it there.
    pub fn restore(self: *Storages, saved: *save.Saved) Restored {
        self.last.deinit();
        self.last = saved.*;
        saved.* = .init(self.gpa);

        var r: Restored = .{};
        for (self.entries.items) |*e| {
            const st = self.recordOf(e.package) orelse {
                @memset(e.bytes, 0);
                r.reset += 1;
                continue;
            };
            switch (self.fill(e, st)) {
                .filled => r.filled += 1,
                .migrated => r.migrated += 1,
                .unmigrated => r.unmigrated += 1,
            }
        }
        for (self.states.items) |*e| {
            const st = self.recordOf(e.package) orelse {
                self.clearState(e);
                r.reset += 1;
                continue;
            };
            switch (self.fillState(e, st)) {
                .filled => r.filled += 1,
                .migrated => r.migrated += 1,
                .unmigrated => r.unmigrated += 1,
            }
        }
        for (self.last.storage) |st| {
            if (!self.registered(st.package)) r.kept += 1;
        }
        return r;
    }

    /// The save last restored, whose package set a host may still compare.
    pub fn lastRestored(self: *const Storages) *const save.Saved {
        return &self.last;
    }

    /// The package set and storage for the next save: `loaded`, the packages loaded now in
    /// load order, then each package whose kept storage this carries and which is not
    /// loaded, marked `loaded = false`. Everything is allocated in `arena`.
    pub fn extras(self: *const Storages, arena: Allocator, loaded: []const Package) ExtrasError!save.Extras {
        var packages: std.ArrayList(Package) = .empty;
        try packages.appendSlice(arena, loaded);
        var storage: std.ArrayList(save.Storage) = .empty;

        for (self.entries.items) |e| {
            try storage.append(arena, try serialize(self.gpa, arena, e));
        }
        for (self.states.items) |e| {
            const b = e.bytes orelse continue;
            const hex = try arena.alloc(u8, b.len * 2);
            for (b, 0..) |byte, i| {
                hex[2 * i] = hex_digits[byte >> 4];
                hex[2 * i + 1] = hex_digits[byte & 0xf];
            }
            const values = try arena.alloc(?data.Value, state_fields.len);
            values[0] = .{ .int = e.version };
            values[1] = .{ .string = hex };
            try storage.append(arena, .{ .package = e.package, .schema = state_schema, .values = values });
        }
        for (self.last.storage) |st| {
            if (self.registered(st.package)) continue;
            try storage.append(arena, st);
            for (loaded) |p| {
                if (p.id.eql(st.package)) break;
            } else {
                // Listed, since the reader checked every record against the set.
                for (self.last.packages orelse &.{}) |p| {
                    if (!p.id.eql(st.package)) continue;
                    var carried = p;
                    carried.loaded = false;
                    try packages.append(arena, carried);
                    break;
                }
            }
        }
        return .{ .packages = packages.items, .storage = storage.items };
    }

    fn entryOf(self: *const Storages, package: core.ContentId) ?*const Entry {
        for (self.entries.items) |*e| if (e.package.eql(package)) return e;
        return null;
    }

    fn stateEntryOf(self: *Storages, package: core.ContentId) ?*StateEntry {
        for (self.states.items) |*e| if (e.package.eql(package)) return e;
        return null;
    }

    /// Whether a package holds storage of either kind this session.
    fn registered(self: *const Storages, package: core.ContentId) bool {
        if (self.entryOf(package) != null) return true;
        for (self.states.items) |e| if (e.package.eql(package)) return true;
        return false;
    }

    fn clearState(self: *Storages, e: *StateEntry) void {
        if (e.bytes) |b| self.gpa.free(b);
        e.bytes = null;
        e.version = 0;
    }

    /// Fills a state from a save's record. A record under another schema, at a version this
    /// build does not read, or whose bytes are not even hex within the bound leaves the state
    /// empty, as if the save had none: the manager then starts the package from `init`.
    fn fillState(self: *Storages, e: *StateEntry, st: save.Storage) Outcome {
        self.clearState(e);
        if (!st.schema.id.eql(state_schema.id) or st.schema.version != state_schema.version or
            !prefixAgrees(st.schema.fields, &state_fields) or st.values.len < state_fields.len)
        {
            log.warn("a package's script state is under another schema or version in the save; it starts empty", .{});
            return .unmigrated;
        }
        const version: u32 = switch (st.values[0] orelse return .unmigrated) {
            .int => |v| std.math.cast(u32, v) orelse return .unmigrated,
            else => return .unmigrated,
        };
        const hex = switch (st.values[1] orelse return .unmigrated) {
            .string => |v| v,
            else => return .unmigrated,
        };
        if (version == 0 or hex.len % 2 != 0 or hex.len / 2 > max_state_bytes) return .unmigrated;
        const out = self.gpa.alloc(u8, hex.len / 2) catch return .unmigrated;
        for (out, 0..) |*byte, i| {
            const hi = hexValue(hex[2 * i]) orelse {
                self.gpa.free(out);
                return .unmigrated;
            };
            const lo = hexValue(hex[2 * i + 1]) orelse {
                self.gpa.free(out);
                return .unmigrated;
            };
            byte.* = (hi << 4) | lo;
        }
        e.bytes = out;
        e.version = version;
        return .filled;
    }

    fn recordOf(self: *const Storages, package: core.ContentId) ?save.Storage {
        for (self.last.storage) |st| if (st.package.eql(package)) return st;
        return null;
    }

    /// Fills `e` from `st`, or zeroes it when there is no way across. The record stays in
    /// `last` either way, unwritten from then on: the registered package owns its storage.
    fn fill(self: *Storages, e: *Entry, st: save.Storage) Outcome {
        const outcome = self.fillFrom(e, st) catch |err| {
            log.warn("storage of a package could not be read from the save ({t}); it starts empty", .{err});
            @memset(e.bytes, 0);
            return .unmigrated;
        };
        if (outcome == .unmigrated) @memset(e.bytes, 0);
        return outcome;
    }

    fn fillFrom(self: *Storages, e: *Entry, st: save.Storage) !Outcome {
        if (!st.schema.id.eql(e.schema.id)) {
            log.warn("a package's storage is under another schema in the save; it starts empty", .{});
            return .unmigrated;
        }
        var scratch: std.heap.ArenaAllocator = .init(self.gpa);
        defer scratch.deinit();
        const arena = scratch.allocator();

        var fields = st.schema.fields;
        var values = st.values;
        var migrated = false;
        var upgrade: ?component.Upgrade = null;
        const version = st.schema.version;
        if (version < e.schema.version) {
            if (component.Upgrade.find(e.upgrades, version)) |up| {
                upgrade = up;
            } else if (data.migration.chainFrom(e.migrations, e.schema, version)) |chain| {
                if (!prefixAgrees(fields, chain[0].from.fields)) return .unmigrated;
                values = try data.migration.walk(arena, chain, e.schema, values);
                fields = e.schema.fields;
                migrated = true;
            } else {
                // A converter at or after the save's version means the meaning changed
                // there, so an agreeing shape is no licence to read it (Step 1's gap rule).
                for (e.upgrades) |u| if (u.from_version >= version) return .unmigrated;
                for (e.migrations) |m| if (m.from.version >= version) return .unmigrated;
                if (!prefixAgrees(fields, e.schema.fields)) return .unmigrated;
            }
        } else if (!prefixAgrees(fields, e.schema.fields)) {
            return .unmigrated;
        }

        var writer: data.BlockWriter = .{ .gpa = arena };
        const block = try writer.begin(fields);
        for (fields, values, 0..) |field, slot, i| {
            const v = slot orelse {
                if (migrated and field.presence == .required) return .unmigrated;
                continue;
            };
            block.set(i, v) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return .unmigrated,
            };
        }
        const blocks: data.Blocks = .{ .fields = writer.fields.items, .strings = writer.strings.items };
        const view = blocks.blockAt(block.base, fields).?;
        // Into a copy, so a value that does not fit leaves the struct untouched.
        const out = try arena.alignedAlloc(u8, .fromByteUnits(max_align), e.bytes.len);
        @memset(out, 0);
        if (upgrade) |up| {
            if (!up.convert(up.ctx, view, st.schema, out.ptr)) return .unmigrated;
            // What the converter wrote is checked as any value a save would write.
            var check: data.BlockWriter = .{ .gpa = arena };
            const written = try check.begin(e.schema.fields);
            e.layout.write(out.ptr, written) catch return .unmigrated;
            migrated = true;
        } else {
            e.layout.read(view, out.ptr) catch return .unmigrated;
        }
        @memcpy(e.bytes, out);
        return if (migrated) .migrated else .filled;
    }
};

/// `e`'s struct as a save's record, its values in `arena`.
fn serialize(gpa: Allocator, arena: Allocator, e: Entry) ExtrasError!save.Storage {
    var writer: data.BlockWriter = .{ .gpa = gpa };
    defer writer.deinit();
    const block = writer.begin(e.schema.fields) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.StorageNotSerializable,
    };
    e.layout.write(e.bytes.ptr, block) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.StorageNotSerializable,
    };
    const blocks: data.Blocks = .{ .fields = writer.fields.items, .strings = writer.strings.items };
    const view = blocks.blockAt(block.base, e.schema.fields).?;
    const values = try arena.alloc(?data.Value, e.schema.fields.len);
    for (values, 0..) |*v, i| {
        v.* = view.valueAt(arena, @intCast(i)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Just written by the engine's own codec against this schema.
            else => unreachable,
        };
    }
    return .{ .package = e.package, .schema = e.schema, .values = values };
}

const hex_digits = "0123456789abcdef";

/// Lower-case only: the writer writes one spelling, so a save has one byte form (I9).
fn hexValue(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        else => null,
    };
}

fn prefixAgrees(a: []const Field, b: []const Field) bool {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| if (!x.eql(y)) return false;
    return true;
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const World = @import("world.zig").World;
const package_report = @import("package_report.zig");

const Counter = extern struct {
    seed: u64,
    launches: u32,
    lucky: bool,
};

const counter_fields = [_]Field{
    .{ .name = "launches", .type = .u32 },
    .{ .name = "seed", .type = .u64 },
    .{ .name = "lucky", .type = .bool },
};
const counter_layout = [_]layout_mod.FieldLayout{
    .{ .name = "launches", .offset = @offsetOf(Counter, "launches") },
    .{ .name = "seed", .offset = @offsetOf(Counter, "seed") },
    .{ .name = "lucky", .offset = @offsetOf(Counter, "lucky") },
};

fn pkg(comptime name: []const u8) Package {
    return .{ .id = data.id.contentId(name) catch unreachable, .name = name, .version = 1 };
}
const base = pkg("game:content");
const orbiter = pkg("orbiter:content");

fn counterSchema(version: u32, fields: []const Field) data.Schema {
    return .{ .id = data.SchemaId.parse("orbiter:counter") catch unreachable, .version = version, .fields = fields };
}

fn counterRegistration() Registration {
    return .{ .package = orbiter.id, .schema = counterSchema(1, &counter_fields), .layout = &counter_layout, .size = @sizeOf(Counter) };
}

fn counterOf(s: *const Storages) *align(1) Counter {
    return @ptrCast(s.bytes(orbiter.id).?.ptr);
}

/// Saves an empty world with `storages`' extras and reads it back into a fresh `Saved`.
fn roundTrip(storages: *const Storages, loaded: []const Package) !save.Saved {
    const gpa = testing.allocator;
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try world.saveWith(try storages.extras(arena.allocator(), loaded), &bytes);

    var fresh: World = .init(gpa, &registry, .default);
    defer fresh.deinit();
    var saved: save.Saved = .init(gpa);
    errdefer saved.deinit();
    _ = try fresh.loadWith(bytes.items, .default, &saved);
    return saved;
}

test "storage round-trips through a save" {
    var a: Storages = .init(testing.allocator);
    defer a.deinit();
    try a.register(counterRegistration());
    counterOf(&a).* = .{ .seed = 0xfeed_beef_1234, .launches = 7, .lucky = true };

    var saved = try roundTrip(&a, &.{ base, orbiter });
    defer saved.deinit();
    try testing.expectEqual(@as(usize, 1), saved.storage.len);

    var b: Storages = .init(testing.allocator);
    defer b.deinit();
    try b.register(counterRegistration());
    const r = b.restore(&saved);
    try testing.expectEqual(@as(u32, 1), r.filled);
    try testing.expectEqual(@as(u32, 0), r.kept);
    try testing.expectEqual(@as(u64, 0xfeed_beef_1234), counterOf(&b).seed);
    try testing.expectEqual(@as(u32, 7), counterOf(&b).launches);
    try testing.expect(counterOf(&b).lucky);
    // `saved` was taken over.
    try testing.expectEqual(@as(usize, 0), saved.storage.len);
    try testing.expectEqual(@as(usize, 1), b.lastRestored().storage.len);
}

test "storage registered after the restore is filled from it" {
    var a: Storages = .init(testing.allocator);
    defer a.deinit();
    try a.register(counterRegistration());
    counterOf(&a).launches = 3;
    var saved = try roundTrip(&a, &.{ base, orbiter });
    defer saved.deinit();

    var b: Storages = .init(testing.allocator);
    defer b.deinit();
    const r = b.restore(&saved);
    try testing.expectEqual(@as(u32, 1), r.kept);
    try b.register(counterRegistration());
    try testing.expectEqual(@as(u32, 3), counterOf(&b).launches);
}

test "an absent package's storage is kept across a re-save, and comes back when it does" {
    const gpa = testing.allocator;
    var a: Storages = .init(gpa);
    defer a.deinit();
    try a.register(counterRegistration());
    counterOf(&a).* = .{ .seed = 99, .launches = 41, .lucky = false };
    var first = try roundTrip(&a, &.{ base, orbiter });
    defer first.deinit();

    // An evening without the orbiter: nothing registers its storage, and the game saves.
    var without: Storages = .init(gpa);
    defer without.deinit();
    try testing.expectEqual(@as(u32, 1), without.restore(&first).kept);
    var second = try roundTrip(&without, &.{base});
    defer second.deinit();
    const listed = second.packages.?;
    try testing.expectEqual(@as(usize, 2), listed.len);
    try testing.expect(listed[1].id.eql(orbiter.id));
    try testing.expect(!listed[1].loaded);
    try testing.expect(listed[0].loaded);

    // The report says it is carried, not missing: the save was not written under it.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report = try package_report.compare(arena.allocator(), &second, &.{base});
    try testing.expectEqual(@as(usize, 0), report.missing.len);
    try testing.expectEqual(@as(usize, 1), report.carried.len);

    // The orbiter returns, and its progress with it.
    var back: Storages = .init(gpa);
    defer back.deinit();
    try back.register(counterRegistration());
    try testing.expectEqual(@as(u32, 1), back.restore(&second).filled);
    try testing.expectEqual(@as(u32, 41), counterOf(&back).launches);
    try testing.expectEqual(@as(u64, 99), counterOf(&back).seed);

    // Saved again with it loaded, it is an ordinary member of the set.
    var third = try roundTrip(&back, &.{ base, orbiter });
    defer third.deinit();
    try testing.expectEqual(@as(usize, 2), third.packages.?.len);
    try testing.expect(third.packages.?[1].loaded);
}

test "registered storage the save has no record for is zeroed" {
    var a: Storages = .init(testing.allocator);
    defer a.deinit();
    var saved = try roundTrip(&a, &.{base});
    defer saved.deinit();

    var b: Storages = .init(testing.allocator);
    defer b.deinit();
    try b.register(counterRegistration());
    counterOf(&b).launches = 12;
    try testing.expectEqual(@as(u32, 1), b.restore(&saved).reset);
    try testing.expectEqual(@as(u32, 0), counterOf(&b).launches);
}

test "storage refuses a second registration, a bound and a bad layout" {
    var s: Storages = .init(testing.allocator);
    defer s.deinit();
    try s.register(counterRegistration());
    try testing.expectError(error.StorageRegisteredTwice, s.register(counterRegistration()));

    var big = counterRegistration();
    big.package = base.id;
    big.size = save.max_storage_bytes + 8;
    try testing.expectError(error.StorageTooLarge, s.register(big));

    var bad = counterRegistration();
    bad.package = base.id;
    bad.layout = counter_layout[0..2];
    try testing.expectError(error.LayoutMissingField, s.register(bad));
}

test "a struct holding a bool past 1 is not serializable" {
    var s: Storages = .init(testing.allocator);
    defer s.deinit();
    try s.register(counterRegistration());
    s.bytes(orbiter.id).?[@offsetOf(Counter, "lucky")] = 2;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.StorageNotSerializable, s.extras(arena.allocator(), &.{ base, orbiter }));
}

const old_fields = [_]Field{.{ .name = "count", .type = .u32 }};

fn countToLaunches(_: Allocator, old: []const ?data.Value, new: []?data.Value) Allocator.Error!void {
    new[0] = old[0];
    new[1] = .{ .int = 1 };
    new[2] = .{ .bool = false };
}

fn oldSave(count: u32) !save.Saved {
    var a: Storages = .init(testing.allocator);
    defer a.deinit();
    const Old = extern struct { count: u32 };
    try a.register(.{
        .package = orbiter.id,
        .schema = counterSchema(1, &old_fields),
        .layout = &.{.{ .name = "count", .offset = 0 }},
        .size = @sizeOf(Old),
    });
    std.mem.writeInt(u32, a.bytes(orbiter.id).?[0..4], count, .little);
    return roundTrip(&a, &.{ base, orbiter });
}

test "storage migrates through its chain, and a gap leaves it empty" {
    const chain = [_]data.Migration{.{ .from = counterSchema(1, &old_fields), .convert = &countToLaunches }};
    var reg = counterRegistration();
    reg.schema = counterSchema(2, &counter_fields);
    reg.migrations = &chain;

    var saved = try oldSave(5);
    defer saved.deinit();
    var s: Storages = .init(testing.allocator);
    defer s.deinit();
    try s.register(reg);
    try testing.expectEqual(@as(u32, 1), s.restore(&saved).migrated);
    try testing.expectEqual(@as(u32, 5), counterOf(&s).launches);
    try testing.expectEqual(@as(u64, 1), counterOf(&s).seed);

    // At v3 with only a v2 converter, a v1 record has no way across, even when its shape
    // agrees: the converter says the meaning changed after v1.
    var plain: Storages = .init(testing.allocator);
    defer plain.deinit();
    try plain.register(counterRegistration());
    counterOf(&plain).launches = 5;
    var again = try roundTrip(&plain, &.{ base, orbiter });
    defer again.deinit();
    const gap_chain = [_]data.Migration{.{ .from = counterSchema(2, &counter_fields), .convert = &keepAll }};
    var gap = counterRegistration();
    gap.schema = counterSchema(3, &counter_fields);
    gap.migrations = &gap_chain;
    var t: Storages = .init(testing.allocator);
    defer t.deinit();
    try t.register(gap);
    counterOf(&t).launches = 77;
    try testing.expectEqual(@as(u32, 1), t.restore(&again).unmigrated);
    try testing.expectEqual(@as(u32, 0), counterOf(&t).launches);
}

fn keepAll(_: Allocator, old: []const ?data.Value, new: []?data.Value) Allocator.Error!void {
    @memcpy(new, old);
}

test "storage under another schema is not read" {
    var saved = try oldSave(5);
    defer saved.deinit();
    var reg = counterRegistration();
    reg.schema = .{ .id = data.SchemaId.parse("orbiter:other") catch unreachable, .version = 1, .fields = &counter_fields };
    var s: Storages = .init(testing.allocator);
    defer s.deinit();
    try s.register(reg);
    try testing.expectEqual(@as(u32, 1), s.restore(&saved).unmigrated);
}

test "two saves of the same storage are byte-identical, in either registration order" {
    const gpa = testing.allocator;
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();

    var outs: [2]std.ArrayList(u8) = .{ .empty, .empty };
    defer for (&outs) |*o| o.deinit(gpa);
    for (&outs, 0..) |*out, order| {
        var s: Storages = .init(gpa);
        defer s.deinit();
        var other = counterRegistration();
        other.package = base.id;
        if (order == 0) {
            try s.register(counterRegistration());
            try s.register(other);
        } else {
            try s.register(other);
            try s.register(counterRegistration());
        }
        counterOf(&s).launches = 9;
        try world.saveWith(try s.extras(arena.allocator(), &.{ base, orbiter }), out);
    }
    try testing.expectEqualSlices(u8, outs[0].items, outs[1].items);
}

fn countUpgrade(_: ?*anyopaque, old: data.fpk.Fields, old_schema: data.Schema, out: [*]u8) bool {
    if (old_schema.version != 1) return false;
    const count = (old.intAt(0) catch return false) orelse return false;
    const c: *align(1) Counter = @ptrCast(out);
    c.* = .{ .seed = 2, .launches = @intCast(count), .lucky = true };
    return true;
}

fn countBadBool(_: ?*anyopaque, _: data.fpk.Fields, _: data.Schema, out: [*]u8) bool {
    out[@offsetOf(Counter, "lucky")] = 9;
    return true;
}

test "storage upgrades straight to the struct, and what the converter wrote is checked" {
    var reg = counterRegistration();
    reg.schema = counterSchema(2, &counter_fields);
    const good = [_]component.Upgrade{.{ .from_version = 1, .convert = countUpgrade }};
    reg.upgrades = &good;

    var saved = try oldSave(6);
    defer saved.deinit();
    var s: Storages = .init(testing.allocator);
    defer s.deinit();
    try s.register(reg);
    try testing.expectEqual(@as(u32, 1), s.restore(&saved).migrated);
    try testing.expectEqual(@as(u32, 6), counterOf(&s).launches);
    try testing.expectEqual(@as(u64, 2), counterOf(&s).seed);

    const bad = [_]component.Upgrade{.{ .from_version = 1, .convert = countBadBool }};
    reg.upgrades = &bad;
    var again = try oldSave(6);
    defer again.deinit();
    var t: Storages = .init(testing.allocator);
    defer t.deinit();
    try t.register(reg);
    try testing.expectEqual(@as(u32, 1), t.restore(&again).unmigrated);
    try testing.expect(!counterOf(&t).lucky);
}

test "a script's state round-trips as bytes, and a struct and a state cannot share a package" {
    const gpa = testing.allocator;
    var a: Storages = .init(gpa);
    defer a.deinit();
    try a.registerState(orbiter.id);
    try testing.expect(a.state(orbiter.id) == null);
    try testing.expectError(error.StorageRegisteredTwice, a.registerState(orbiter.id));
    try testing.expectError(error.StorageRegisteredTwice, a.register(counterRegistration()));
    try testing.expectError(error.StateNotRegistered, a.setState(base.id, 1, "x"));
    try testing.expectError(error.StateInvalid, a.setState(orbiter.id, 0, "x"));
    const big = try gpa.alloc(u8, max_state_bytes + 1);
    defer gpa.free(big);
    try testing.expectError(error.StateInvalid, a.setState(orbiter.id, 1, big));
    // Every byte value, so the hex both ways is exercised whole.
    var all: [256]u8 = undefined;
    for (&all, 0..) |*b, i| b.* = @intCast(i);
    try a.setState(orbiter.id, 3, &all);

    var saved = try roundTrip(&a, &.{ base, orbiter });
    defer saved.deinit();
    try testing.expectEqual(@as(usize, 1), saved.storage.len);
    try testing.expect(saved.storage[0].schema.id.eql(state_schema.id));

    var b: Storages = .init(gpa);
    defer b.deinit();
    try b.registerState(orbiter.id);
    try testing.expectEqual(@as(u32, 1), b.restore(&saved).filled);
    const got = b.state(orbiter.id).?;
    try testing.expectEqual(@as(u32, 3), got.version);
    try testing.expectEqualSlices(u8, &all, got.bytes);

    // Registered after the restore, filled at once; and a save with no record empties it.
    var c: Storages = .init(gpa);
    defer c.deinit();
    var again = try roundTrip(&b, &.{ base, orbiter });
    defer again.deinit();
    _ = c.restore(&again);
    try c.registerState(orbiter.id);
    try testing.expectEqualSlices(u8, &all, c.state(orbiter.id).?.bytes);
    var empty_storages: Storages = .init(gpa);
    defer empty_storages.deinit();
    var empty = try roundTrip(&empty_storages, &.{base});
    defer empty.deinit();
    try testing.expectEqual(@as(u32, 1), c.restore(&empty).reset);
    try testing.expect(c.state(orbiter.id) == null);
}

test "a forged script state is refused whole: odd, upper-case or non-hex bytes, or a zero version" {
    const gpa = testing.allocator;
    const cases = [_]struct { version: i64, hex: []const u8 }{
        .{ .version = 1, .hex = "abc" },
        .{ .version = 1, .hex = "AB" },
        .{ .version = 1, .hex = "zz" },
        .{ .version = 0, .hex = "ab" },
        .{ .version = -1, .hex = "ab" },
    };
    for (cases) |case| {
        var s: Storages = .init(gpa);
        defer s.deinit();
        try s.registerState(orbiter.id);
        const values = [_]?data.Value{ .{ .int = case.version }, .{ .string = case.hex } };
        var e = &s.states.items[0];
        try testing.expectEqual(Outcome.unmigrated, s.fillState(e, .{ .package = orbiter.id, .schema = state_schema, .values = &values }));
        e = &s.states.items[0];
        try testing.expect(e.bytes == null);
    }
    var s: Storages = .init(gpa);
    defer s.deinit();
    try s.registerState(orbiter.id);
    const good = [_]?data.Value{ .{ .int = 2 }, .{ .string = "00ff" } };
    try testing.expectEqual(Outcome.filled, s.fillState(&s.states.items[0], .{ .package = orbiter.id, .schema = state_schema, .values = &good }));
    try testing.expectEqualSlices(u8, &.{ 0x00, 0xff }, s.state(orbiter.id).?.bytes);
    // Under another schema, even with the same fields.
    var other = state_schema;
    other.id = data.SchemaId.parse("orbiter:state") catch unreachable;
    try testing.expectEqual(Outcome.unmigrated, s.fillState(&s.states.items[0], .{ .package = orbiter.id, .schema = other, .values = &good }));
    try testing.expect(s.state(orbiter.id) == null);
}
