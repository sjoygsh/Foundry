//! How the packages a save was written under differ from the ones loaded now
//! (`docs/design/saves.md` §8, ADR-0102).
//!
//! **The engine reports; the game decides.** Nothing here refuses a load. A missing package's
//! components were already skipped by the reader, and its storage is kept by `Storages`; this
//! says what that means, so a game can warn, ask or refuse by its own policy.
//!
//! A report carries only what a manifest publishes: IDs, spellings, versions and the native
//! flag. Never a path.

const std = @import("std");
const data = @import("data");
const save = @import("save.zig");

const Allocator = std.mem.Allocator;
const Package = data.package_set.Package;

/// A package in the save and not loaded now, with what the load left out under its
/// namespace.
pub const Missing = struct {
    package: Package,
    /// Component types and components skipped whose type's namespace is the package's.
    types: u32 = 0,
    components: u32 = 0,
};

/// A package in both, at a different version.
pub const Changed = struct {
    /// As loaded now.
    package: Package,
    saved_version: u32,
};

pub const PackageReport = struct {
    /// False when the save does not say which packages it was written under (version 1,
    /// or a writer that gave no set). Every list is then empty and means nothing.
    known: bool,
    /// In the save's order.
    missing: []const Missing = &.{},
    /// In the current load order.
    added: []const Package = &.{},
    /// In the current load order.
    changed: []const Changed = &.{},
    /// Packages the save carries storage for without having been written under them (a
    /// mod disabled when it was saved, `Package.loaded` false), and still not loaded. Their
    /// storage is kept again.
    carried: []const Package = &.{},
    /// The packages in both appear in a different order. Load order decides overrides, so a
    /// reorder can change content even when the set is the same.
    reordered: bool = false,

    /// Whether the save was written under exactly this set, in this order, at these versions.
    pub fn same(self: PackageReport) bool {
        return self.known and self.missing.len == 0 and self.added.len == 0 and
            self.changed.len == 0 and self.carried.len == 0 and !self.reordered;
    }
};

/// Compares the set `saved` was written under with `current`, the set loaded now in load
/// order. Every list is allocated in `arena`; the packages borrow from both arguments.
pub fn compare(arena: Allocator, saved: *const save.Saved, current: []const Package) Allocator.Error!PackageReport {
    const listed = saved.packages orelse return .{ .known = false };
    // Only the packages the save was written under; a carried one is not among them.
    var under: std.ArrayList(Package) = .empty;
    var carried: std.ArrayList(Package) = .empty;
    for (listed) |p| {
        if (p.loaded) {
            try under.append(arena, p);
        } else if (find(current, p) == null) {
            try carried.append(arena, p);
        }
    }
    const before = under.items;

    var missing: std.ArrayList(Missing) = .empty;
    for (before) |p| {
        if (find(current, p) != null) continue;
        var m: Missing = .{ .package = p };
        const ns = p.namespace();
        for (saved.skipped) |s| {
            if (ns.len == 0 or !std.mem.eql(u8, namespaceOf(s.name), ns)) continue;
            m.types += 1;
            m.components += s.components;
        }
        try missing.append(arena, m);
    }

    var added: std.ArrayList(Package) = .empty;
    var changed: std.ArrayList(Changed) = .empty;
    for (current) |p| {
        const i = find(before, p) orelse {
            try added.append(arena, p);
            continue;
        };
        if (before[i].version != p.version) {
            try changed.append(arena, .{ .package = p, .saved_version = before[i].version });
        }
    }

    // The common packages, walked in the current order, must also rise in the save's.
    var reordered = false;
    var last: ?usize = null;
    for (current) |p| {
        const i = find(before, p) orelse continue;
        if (last) |l| if (i < l) {
            reordered = true;
            break;
        };
        last = i;
    }

    return .{
        .known = true,
        .missing = missing.items,
        .added = added.items,
        .changed = changed.items,
        .carried = carried.items,
        .reordered = reordered,
    };
}

fn find(list: []const Package, p: Package) ?usize {
    for (list, 0..) |q, i| if (q.id.eql(p.id)) return i;
    return null;
}

fn namespaceOf(name: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, name, ':') orelse return "";
    return name[0..colon];
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;

fn pkg(comptime name: []const u8, version: u32) Package {
    return .{ .id = data.id.contentId(name) catch unreachable, .name = name, .version = version };
}

const base = pkg("game:content", 1);
const orbiter = pkg("orbiter:content", 2);
const tweaks = pkg("tweaks:content", 1);

fn savedWith(packages: ?[]const Package, skipped: []const save.Skipped) save.Saved {
    var s = save.Saved.init(testing.allocator);
    s.packages = packages;
    s.skipped = skipped;
    return s;
}

test "the same set, in the same order, reports nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s = savedWith(&.{ base, orbiter }, &.{});
    defer s.deinit();
    const r = try compare(arena.allocator(), &s, &.{ base, orbiter });
    try testing.expect(r.same());
}

test "a save with no set reports unknown" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s = savedWith(null, &.{});
    defer s.deinit();
    const r = try compare(arena.allocator(), &s, &.{base});
    try testing.expect(!r.known);
    try testing.expect(!r.same());
    try testing.expectEqual(@as(usize, 0), r.added.len);
}

test "a missing package is reported with the components skipped under its namespace" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const skipped = [_]save.Skipped{
        .{ .name = "orbiter:spin", .version = 1, .components = 3, .unmigrated = false },
        .{ .name = "orbiter:glow", .version = 2, .components = 1, .unmigrated = false },
        .{ .name = "other:thing", .version = 1, .components = 7, .unmigrated = false },
        // A namespace the package's is a prefix of is not the package's.
        .{ .name = "orbiterx:spin", .version = 1, .components = 5, .unmigrated = false },
    };
    var s = savedWith(&.{ base, orbiter }, &skipped);
    defer s.deinit();
    const r = try compare(arena.allocator(), &s, &.{base});
    try testing.expect(!r.same());
    try testing.expectEqual(@as(usize, 1), r.missing.len);
    try testing.expect(r.missing[0].package.id.eql(orbiter.id));
    try testing.expectEqual(@as(u32, 2), r.missing[0].types);
    try testing.expectEqual(@as(u32, 4), r.missing[0].components);
    try testing.expectEqual(@as(usize, 0), r.added.len);
    try testing.expect(!r.reordered);
}

test "an added package is reported" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s = savedWith(&.{base}, &.{});
    defer s.deinit();
    const r = try compare(arena.allocator(), &s, &.{ base, orbiter });
    try testing.expectEqual(@as(usize, 1), r.added.len);
    try testing.expect(r.added[0].id.eql(orbiter.id));
    try testing.expectEqual(@as(usize, 0), r.missing.len);
    try testing.expect(!r.reordered);
}

test "a changed version is reported with both versions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s = savedWith(&.{ base, orbiter }, &.{});
    defer s.deinit();
    const r = try compare(arena.allocator(), &s, &.{ base, pkg("orbiter:content", 3) });
    try testing.expectEqual(@as(usize, 1), r.changed.len);
    try testing.expectEqual(@as(u32, 2), r.changed[0].saved_version);
    try testing.expectEqual(@as(u32, 3), r.changed[0].package.version);
    try testing.expect(!r.reordered);
}

test "a reorder of the same set is reported" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var s = savedWith(&.{ base, orbiter, tweaks }, &.{});
    defer s.deinit();
    const r = try compare(arena.allocator(), &s, &.{ base, tweaks, orbiter });
    try testing.expect(r.reordered);
    try testing.expectEqual(@as(usize, 0), r.missing.len);
    try testing.expectEqual(@as(usize, 0), r.added.len);
    try testing.expectEqual(@as(usize, 0), r.changed.len);
}

test "every difference at once" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const skipped = [_]save.Skipped{.{ .name = "tweaks:knob", .version = 1, .components = 2, .unmigrated = false }};
    var s = savedWith(&.{ base, orbiter, tweaks }, &skipped);
    defer s.deinit();
    const extra = pkg("extra:content", 1);
    // tweaks missing, extra added, orbiter changed and now before base.
    const r = try compare(arena.allocator(), &s, &.{ pkg("orbiter:content", 5), base, extra });
    try testing.expectEqual(@as(usize, 1), r.missing.len);
    try testing.expect(r.missing[0].package.id.eql(tweaks.id));
    try testing.expectEqual(@as(u32, 2), r.missing[0].components);
    try testing.expectEqual(@as(usize, 1), r.added.len);
    try testing.expect(r.added[0].id.eql(extra.id));
    try testing.expectEqual(@as(usize, 1), r.changed.len);
    try testing.expect(r.reordered);
}

test "a carried package is neither missing nor part of the set; loaded again, it is added" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var carried = orbiter;
    carried.loaded = false;
    var s = savedWith(&.{ base, carried }, &.{});
    defer s.deinit();

    const without = try compare(arena.allocator(), &s, &.{base});
    try testing.expectEqual(@as(usize, 0), without.missing.len);
    try testing.expectEqual(@as(usize, 1), without.carried.len);
    try testing.expect(without.carried[0].id.eql(orbiter.id));
    try testing.expect(!without.same());

    const with = try compare(arena.allocator(), &s, &.{ base, orbiter });
    try testing.expectEqual(@as(usize, 0), with.carried.len);
    try testing.expectEqual(@as(usize, 1), with.added.len);
    try testing.expect(!with.reordered);
}
