//! The v9 save values (`docs/design/saves.md` §10, ADR-0102 to ADR-0104), exactly as
//! `foundry.h` states them. Every one is `extern`, and `agreement.zig` and `agreement.c` hold
//! both languages to the same layout.

const types = @import("types.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Record = types.Record;
const Result = types.Result;
const Str = types.Str;

/// `FoundryFieldLayout`, 24 bytes: where one field of a schema sits in a mod's struct.
pub const FieldLayout = extern struct {
    name: Str = .empty,
    offset: u32 = 0,
    reserved: u32 = 0,
};

/// A converter from one older version of a schema straight into the current struct. `old`
/// is a record over the block as the save carries it, readable with the `record_*` calls
/// for the length of the call; `out` is the struct, constructed. Anything but `FOUNDRY_OK`
/// declines, and the type (or storage) is then unmigrated.
pub const ConvertFn = *const fn (ctx: ?*anyopaque, old: Record, old_version: u32, out: ?*anyopaque) callconv(.c) Result;

/// `FoundryConverter`, 24 bytes.
pub const Converter = extern struct {
    from_version: u32 = 0,
    reserved: u32 = 0,
    ctx: ?*anyopaque = null,
    convert: ?ConvertFn = null,
};

/// Which list of a package report `save_package_report_entry` reads.
pub const PackageList = enum(u32) {
    missing = 0,
    added = 1,
    changed = 2,
    carried = 3,
};

/// `FoundryPackageReport`, 24 bytes: the last load's report, as counts.
pub const PackageReport = extern struct {
    /// 0 when the save did not say which packages it was written under; the counts are then
    /// zero and mean nothing.
    known: Bool = 0,
    reordered: Bool = 0,
    reserved0: [2]u8 = @splat(0),
    missing: u32 = 0,
    added: u32 = 0,
    changed: u32 = 0,
    carried: u32 = 0,
    reserved: u32 = 0,
};

/// `FoundryPackageEntry`, 48 bytes: one package of a report's list.
pub const PackageEntry = extern struct {
    id: ContentId = .{ .hash = 0 },
    /// The ID's spelling. Borrowed until the host's next load.
    name: Str = .empty,
    /// As loaded now; for a missing or carried package, as the save had it.
    version: u32 = 0,
    /// The save's version, for a changed package; otherwise equal to `version`.
    saved_version: u32 = 0,
    /// For a missing package: component types and components skipped under its namespace.
    types: u32 = 0,
    components: u32 = 0,
    native: Bool = 0,
    reserved: [7]u8 = @splat(0),
};

const std = @import("std");

test "the v9 values are the sizes the header states" {
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(FieldLayout));
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(Converter));
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(PackageReport));
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(PackageEntry));
}
