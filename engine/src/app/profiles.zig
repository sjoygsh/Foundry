//! Profiles on disk: a player's named, ordered selections, one file each.
//!
//! **A profile is a selection and what the player allows it** (ADR-0040, ADR-0114): a display
//! name, the packages enabled in the player's order, and, per package version, the native
//! consents given and the grants allowed or refused. Settings stay global, and saves are the
//! game's.
//!
//! **One file per profile**, at `<user data>/profiles/<key>.fset`, in the settings envelope
//! under the engine's `foundry:profile` schema. It is the same format, validation and atomic
//! write as `settings.fset`, not a second one. Separate files keep a long mod list within its
//! own bounds, and let two instances edit different profiles without touching each other.
//!
//! **The key is a number, and the name is data.** A key is the smallest unused number from
//! 1, and it is the only thing that becomes a path. A name a player typed never does: that
//! would be a path-traversal bug waiting for its first creative player.
//!
//! **The order is kept as given**, never sorted. `app.settings.IdSet` sorts, and that
//! threw the player's order away at the first save (`distribution.md` §5, ADR-0040).
//!
//! Everything read here is untrusted, as every settings file is. A profile past its bounds,
//! or disagreeing with itself, is refused whole with a warning and left untouched: a
//! selection that is partly understood is worse than none.
//!
//! **Writes merge by field**, as settings do (`mod-management.md` §6): name, enabled list,
//! consents and grants are separate fields, so an instance renaming a profile and another
//! applying its selection keep both changes. A write never replaces a file another build wrote.
//!
//! **A version 1 file is converted when read**, and kept once beside the profile, as
//! `<key>.fset.v1`, by the first write that replaces it. Its consents are carried and it has no
//! grants, so every grant is asked about.
//!
//! Design: `docs/design/mod-management.md` §5, `docs/design/second3d.md` §9.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");

const settings = @import("settings.zig");

const Allocator = std.mem.Allocator;
const Os = platform.os.Os;

const log = core.log.scoped(.mods);

/// The directory under an application's user data that holds its profiles.
pub const dir_name = "profiles";
pub const extension = ".fset";

/// ADR-0040's bounds, and `mod-management.md` §5's.
pub const max_profiles = 64;
pub const max_enabled = 1024;
pub const max_consents = 256;
pub const max_name_bytes = 64;
/// Package versions a profile may hold grants for, and names in each of an entry's two lists.
/// The names are bounded well past what any build has, since a later one's are kept.
pub const max_grants = 1024;
pub const max_grant_names = 64;
pub const max_grant_name_bytes = 64;

/// What a profile file may hold. The list bound is the longest list's; the others are
/// held to theirs when a profile is validated.
pub const limits: settings.Limits = .{
    .max_file_bytes = 256 << 10,
    .max_fields = 8,
    .max_depth = 4,
    .max_list_elements = max_enabled,
    .max_string_bytes = data.id.max_bytes,
};

const consent_fields = [_]data.Field{
    .{ .name = "id", .type = .string },
    .{ .name = "version", .type = .u32 },
};
const consent_type: data.FieldType = .{ .nested = &consent_fields };

const name_type: data.FieldType = .string;
const grant_fields = [_]data.Field{
    .{ .name = "id", .type = .string },
    .{ .name = "version", .type = .u32 },
    .{ .name = "allowed", .type = .{ .list = &name_type }, .presence = .optional },
    .{ .name = "refused", .type = .{ .list = &name_type }, .presence = .optional },
};
const grants_type: data.FieldType = .{ .nested = &grant_fields };

/// `foundry:profile`, the engine's own. Its field names are on players' disks, so they are
/// kept as carefully as a manifest's (`CLAUDE.md` §7).
pub const schema: data.Schema = .{
    .id = data.SchemaId.parse("foundry:profile") catch unreachable,
    .version = 2,
    .fields = &(v1_fields ++ [_]data.Field{
        .{ .name = "grants", .type = .{ .list = &grants_type }, .presence = .optional },
    }),
};

/// Version 1 exactly as M14 shipped it: a selection and its consents.
const v1_fields = [_]data.Field{
    .{ .name = "name", .type = .string, .presence = .optional },
    .{ .name = "enabled", .type = .{ .list = &.string }, .presence = .optional },
    .{ .name = "consents", .type = .{ .list = &consent_type }, .presence = .optional },
};

/// The schema's history. **Every `Storage` this module opens is given it** (`storageFor`): a
/// profile store without it takes each older profile for another build's, and starts the
/// player from a fresh one.
const migrations = [_]settings.Migration{.{
    .from = .{ .id = schema.id, .version = 1, .fields = &v1_fields },
    .convert = fromV1,
}};

/// Nothing was asked about grants in version 1, so nothing is answered.
fn fromV1(_: Allocator, old: []const ?data.Value, new: []?data.Value) Allocator.Error!void {
    @memcpy(new[0..old.len], old);
}

const name_field = 0;
const enabled_field = 1;
const consents_field = 2;
const grants_field = 3;

/// Permission to load one package's native library, given for one version of it.
pub const Consent = struct {
    /// The package's content id, spelled.
    id: []const u8,
    version: u32,

    pub fn eql(a: Consent, b: Consent) bool {
        return a.version == b.version and std.mem.eql(u8, a.id, b.id);
    }
};

/// What the player answered about one version of one package. **An entry means they were
/// asked**, so one with two empty lists is an answer: its native code was refused, and it
/// wanted nothing else.
///
/// Names, not numbers, because a name this build lacks is a later build's and has to be
/// written back as it was found.
pub const Grants = struct {
    /// The package's content id, spelled.
    id: []const u8,
    version: u32,
    allowed: []const []const u8 = &.{},
    refused: []const []const u8 = &.{},
};

/// A profile's contents, borrowed.
pub const Contents = struct {
    name: []const u8,
    /// Content-id spellings in the player's order, each once.
    enabled: []const []const u8 = &.{},
    consents: []const Consent = &.{},
    /// One entry per package and version.
    grants: []const Grants = &.{},
};

/// A profile read from disk, owning its strings.
pub const Profile = struct {
    arena: core.Arena,
    key: u32,
    contents: Contents,

    pub fn deinit(self: *Profile) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// Why a profile file could not be used. The file is left as it is in every case.
pub const Problem = enum {
    /// This build's format, and unreadable.
    damaged,
    /// Written by another build, or against another schema: never read or replaced here.
    other_build,
    /// Readable, and past a bound or disagreeing with itself.
    refused,
    /// The file could not be read at all.
    unavailable,
};

/// One profile file, as a listing found it.
pub const Entry = struct {
    key: u32,
    /// Empty when `problem` is set.
    name: []const u8 = "",
    problem: ?Problem = null,
};

pub const Listing = struct {
    arena: core.Arena,
    /// By key, ascending.
    entries: []const Entry = &.{},

    pub fn deinit(self: *Listing) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn find(self: *const Listing, key: u32) ?*const Entry {
        for (self.entries) |*e| if (e.key == key) return e;
        return null;
    }

    /// The smallest key no file has, or null when all `max_profiles` are taken.
    pub fn freeKey(self: *const Listing) ?u32 {
        var key: u32 = 1;
        while (key <= max_profiles) : (key += 1) {
            if (self.find(key) == null) return key;
        }
        return null;
    }
};

pub const ReadError = error{
    /// No file has this key.
    Absent,
    Damaged,
    OtherBuild,
    Refused,
    Unavailable,
} || Allocator.Error;

pub const WriteError = error{
    /// This run may not write, or the key is not one a profile may have.
    ReadOnly,
    /// The contents are past a bound or disagree with themselves. Nothing was written.
    Refused,
    /// The stored file was written by another build, and is kept.
    OtherBuild,
    /// The encoded profile is larger than a profile file may be.
    TooLarge,
    /// The filesystem refused. Said once, in the log.
    WriteFailed,
} || Allocator.Error;

/// A profile's key as a file name, or null when it is not one a profile may have.
pub fn leafOf(buf: *[16]u8, key: u32) ?[]const u8 {
    if (key == 0 or key > max_profiles) return null;
    return std.fmt.bufPrint(buf, "{d}{s}", .{ key, extension }) catch unreachable;
}

/// The key a file name spells, or null. Only the canonical spelling counts: `007.fset`,
/// `65.fset` and `3.fset.bak` are not profiles, whatever they hold.
pub fn keyOf(leaf: []const u8) ?u32 {
    if (!std.mem.endsWith(u8, leaf, extension)) return null;
    const stem = leaf[0 .. leaf.len - extension.len];
    if (stem.len == 0 or stem[0] == '0') return null;
    for (stem) |c| if (!std.ascii.isDigit(c)) return null;
    const key = std.fmt.parseInt(u32, stem, 10) catch return null;
    if (key > max_profiles) return null;
    return key;
}

/// A display name a player may give a profile: 1 to 64 bytes of UTF-8 with no control
/// characters. It is shown, never used as a path.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name_bytes) return false;
    if (!std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

/// Whether `contents` is a profile this build would write and read back.
pub fn validate(gpa: Allocator, contents: Contents) Allocator.Error!?[]const u8 {
    if (!validName(contents.name)) return "has a name that is empty, too long, not UTF-8, or holds control characters";
    if (contents.enabled.len > max_enabled) return "enables more packages than a profile may";
    if (contents.consents.len > max_consents) return "holds more consents than a profile may";

    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer seen.deinit(gpa);
    for (contents.enabled) |spelling| {
        const id = data.contentId(spelling) catch return "enables something that is not a content id";
        if ((try seen.getOrPut(gpa, id.hash)).found_existing) return "enables one package twice";
    }
    for (contents.consents, 0..) |consent, i| {
        _ = data.contentId(consent.id) catch return "consents to something that is not a content id";
        for (contents.consents[0..i]) |earlier| {
            if (earlier.eql(consent)) return "holds one consent twice";
        }
    }

    if (contents.grants.len > max_grants) return "holds grants for more packages than a profile may";
    var answered: std.AutoHashMapUnmanaged(struct { u64, u32 }, void) = .empty;
    defer answered.deinit(gpa);
    for (contents.grants) |entry| {
        const id = data.contentId(entry.id) catch return "holds grants for something that is not a content id";
        if ((try answered.getOrPut(gpa, .{ id.hash, entry.version })).found_existing) return "holds one package version's grants twice";
        for ([_][]const []const u8{ entry.allowed, entry.refused }) |list| {
            if (list.len > max_grant_names) return "names more grants for one package than a profile may";
            for (list, 0..) |name, i| {
                if (!validGrantName(name)) return "names a grant that is empty, too long, not UTF-8, or holds control characters";
                if (holdsName(list[0..i], name)) return "names one grant twice";
            }
        }
        for (entry.allowed) |name| if (holdsName(entry.refused, name)) return "both allows and refuses one grant";
    }
    return null;
}

/// Whether a profile may hold `name` as a grant's. Not whether this build has that grant.
fn validGrantName(name: []const u8) bool {
    comptime std.debug.assert(max_grant_name_bytes == max_name_bytes);
    return validName(name);
}

fn holdsName(list: []const []const u8, name: []const u8) bool {
    for (list) |each| if (std.mem.eql(u8, each, name)) return true;
    return false;
}

/// An application's profiles directory.
pub const Store = struct {
    os: *Os,
    /// `<user data>/profiles`, absolute and owned. Every file below is confined to it.
    dir: []u8,
    /// False for a run that must leave a player's files as it found them.
    persist: bool,

    /// `root` is the application's user-data directory, which must be absolute. A store that
    /// may write removes the temporaries a crash left more than a day ago.
    pub fn open(gpa: Allocator, os: *Os, root: []const u8, persist: bool) (Allocator.Error || error{RootNotAbsolute})!Store {
        if (!platform.os.isAbsolute(root)) return error.RootNotAbsolute;
        const dir = platform.os.joinPath(gpa, &.{ root, dir_name }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.RootNotAbsolute,
        };
        if (persist) _ = os.sweepTemporaries(dir, "", platform.os.abandoned_after_ns);
        return .{ .os = os, .dir = dir, .persist = persist };
    }

    pub fn deinit(self: *Store, gpa: Allocator) void {
        gpa.free(self.dir);
        self.* = undefined;
    }

    /// The one way either direction opens a file, so neither can be without the history.
    fn storageFor(self: *Store, leaf: []const u8) settings.Storage.OpenError!settings.Storage {
        var storage = try settings.Storage.open(self.os, self.dir, leaf);
        storage.limits = limits;
        storage.migrations = &migrations;
        return storage;
    }

    /// Every profile file, readable or not, by key. A missing directory is the ordinary
    /// first run and lists nothing.
    pub fn list(self: *Store, gpa: Allocator) Allocator.Error!Listing {
        var out: Listing = .{ .arena = .init(gpa) };
        errdefer out.arena.deinit();
        const arena = out.arena.allocator();

        var listing = self.os.listDir(gpa, self.dir) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            if (err != error.FileNotFound) log.warn("profiles could not be listed ({t})", .{err});
            return out;
        };
        defer listing.deinit();

        var entries: std.ArrayList(Entry) = .empty;
        defer entries.deinit(gpa);
        for (listing.entries) |file| {
            if (file.kind != .file) continue;
            const key = keyOf(file.name) orelse continue;
            var profile = self.read(gpa, key) catch |err| {
                const problem: Problem = switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // Gone between listing and reading; not a profile any more.
                    error.Absent => continue,
                    error.Damaged => .damaged,
                    error.OtherBuild => .other_build,
                    error.Refused => .refused,
                    error.Unavailable => .unavailable,
                };
                try entries.append(gpa, .{ .key = key, .problem = problem });
                continue;
            };
            defer profile.deinit();
            try entries.append(gpa, .{ .key = key, .name = try arena.dupe(u8, profile.contents.name) });
        }
        std.mem.sort(Entry, entries.items, {}, lessByKey);
        out.entries = try arena.dupe(Entry, entries.items);
        return out;
    }

    /// Reads and validates one profile.
    pub fn read(self: *Store, gpa: Allocator, key: u32) ReadError!Profile {
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, key) orelse return error.Absent;
        var storage = self.storageFor(leaf) catch return error.Unavailable;

        var loaded = try storage.load(gpa, schema);
        defer loaded.deinit(gpa);
        const fields = switch (loaded.state) {
            .loaded => loaded.fields.?,
            .absent => return error.Absent,
            .damaged => return error.Damaged,
            .preserved => return error.OtherBuild,
            .unavailable => return error.Unavailable,
        };

        var profile: Profile = .{ .arena = .init(gpa), .key = key, .contents = .{ .name = "" } };
        errdefer profile.arena.deinit();
        const why = (try decodeContents(profile.arena.allocator(), fields, &profile.contents)) orelse
            (try validate(gpa, profile.contents));
        if (why) |reason| {
            log.warn("profiles: '{s}' {s}; leaving it as it is", .{ leaf, reason });
            return error.Refused;
        }
        return profile;
    }

    /// Writes profile `key`, atomically, merged over the file as it is now: a field whose
    /// value in `contents` equals its value in `baseline`, what this process read, keeps
    /// the file's current value. With no `baseline`, the file becomes `contents`. Never
    /// over a file another build wrote; a damaged one is copied aside first, and an older one
    /// kept, as a settings file is.
    pub fn write(self: *Store, gpa: Allocator, key: u32, contents: Contents, baseline: ?Contents) WriteError!void {
        if (!self.persist) return error.ReadOnly;
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, key) orelse return error.ReadOnly;
        if (try validate(gpa, contents)) |reason| {
            log.warn("profiles: not writing '{s}': it {s}", .{ leaf, reason });
            return error.Refused;
        }

        var storage = self.storageFor(leaf) catch return error.WriteFailed;

        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const values = try encodeContents(arena.allocator(), contents);
        const base = if (baseline) |b| try encodeContents(arena.allocator(), b) else null;
        storage.save(gpa, schema, &values, if (base) |*b| b else null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooLarge => return error.TooLarge,
            error.Preserved => return error.OtherBuild,
            else => {
                log.warn("profiles: '{s}' could not be written ({t})", .{ leaf, err });
                return error.WriteFailed;
            },
        };
    }

    /// Deletes profile `key`'s file, whatever it holds. Deleting nothing is not an error.
    pub fn remove(self: *Store, key: u32) error{ ReadOnly, WriteFailed }!void {
        if (!self.persist) return error.ReadOnly;
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, key) orelse return error.ReadOnly;
        self.os.deleteFileConfined(self.dir, leaf) catch |err| {
            log.warn("profiles: '{s}' could not be deleted ({t})", .{ leaf, err });
            return error.WriteFailed;
        };
    }
};

fn lessByKey(_: void, a: Entry, b: Entry) bool {
    return a.key < b.key;
}

/// Copies a decoded block's values into `arena`, or says why they cannot be a profile.
fn decodeContents(arena: Allocator, fields: data.fpk.Fields, out: *Contents) Allocator.Error!?[]const u8 {
    const name = (fields.stringAt(name_field) catch return "has an unreadable name") orelse return "has no name";
    out.name = try arena.dupe(u8, name);

    if (fields.listAt(enabled_field) catch return "has an unreadable package list") |list| {
        if (list.len > max_enabled) return "enables more packages than a profile may";
        const enabled = try arena.alloc([]const u8, list.len);
        for (enabled, 0..) |*slot, i| {
            const value = (list.valueAt(arena, @intCast(i)) catch return "has an unreadable package list") orelse
                return "has an unreadable package list";
            if (value != .string) return "has an unreadable package list";
            slot.* = try arena.dupe(u8, value.string);
        }
        out.enabled = enabled;
    }

    if (fields.listAt(consents_field) catch return "has unreadable consents") |list| {
        if (list.len > max_consents) return "holds more consents than a profile may";
        const consents = try arena.alloc(Consent, list.len);
        for (consents, 0..) |*slot, i| {
            const entry = (list.nestedAt(@intCast(i)) catch return "has unreadable consents") orelse
                return "has unreadable consents";
            const id = (entry.stringAt(0) catch return "has unreadable consents") orelse return "has unreadable consents";
            const version = (entry.intAt(1) catch return "has unreadable consents") orelse return "has unreadable consents";
            slot.* = .{
                .id = try arena.dupe(u8, id),
                .version = std.math.cast(u32, version) orelse return "has unreadable consents",
            };
        }
        out.consents = consents;
    }

    if (fields.listAt(grants_field) catch return "has unreadable grants") |list| {
        if (list.len > max_grants) return "holds grants for more packages than a profile may";
        const grants = try arena.alloc(Grants, list.len);
        for (grants, 0..) |*slot, i| {
            const entry = (list.nestedAt(@intCast(i)) catch return "has unreadable grants") orelse
                return "has unreadable grants";
            const id = (entry.stringAt(0) catch return "has unreadable grants") orelse return "has unreadable grants";
            const version = (entry.intAt(1) catch return "has unreadable grants") orelse return "has unreadable grants";
            slot.* = .{
                .id = try arena.dupe(u8, id),
                .version = std.math.cast(u32, version) orelse return "has unreadable grants",
            };
            for ([_]u32{ 2, 3 }, [_]*[]const []const u8{ &slot.allowed, &slot.refused }) |field, into| {
                const stored = (entry.listAt(field) catch return "has unreadable grants") orelse continue;
                if (stored.len > max_grant_names) return "names more grants for one package than a profile may";
                const names = try arena.alloc([]const u8, stored.len);
                for (names, 0..) |*text, n| {
                    const value = (stored.valueAt(arena, @intCast(n)) catch return "has unreadable grants") orelse
                        return "has unreadable grants";
                    if (value != .string) return "has unreadable grants";
                    text.* = try arena.dupe(u8, value.string);
                }
                into.* = names;
            }
        }
        out.grants = grants;
    }
    return null;
}

/// One slot per schema field, borrowing `contents` and allocating only the list shells.
fn encodeContents(arena: Allocator, contents: Contents) Allocator.Error![schema.fields.len]?data.Value {
    const enabled = try arena.alloc(data.Value, contents.enabled.len);
    for (enabled, contents.enabled) |*v, spelling| v.* = .{ .string = spelling };
    const consents = try arena.alloc(data.Value, contents.consents.len);
    for (consents, contents.consents) |*v, consent| {
        const named = try arena.alloc(data.NamedValue, 2);
        named[0] = .{ .name = "id", .value = .{ .string = consent.id } };
        named[1] = .{ .name = "version", .value = .{ .int = consent.version } };
        v.* = .{ .nested = named };
    }
    const grants = try arena.alloc(data.Value, contents.grants.len);
    for (grants, contents.grants) |*v, entry| {
        var named: std.ArrayList(data.NamedValue) = try .initCapacity(arena, grant_fields.len);
        named.appendAssumeCapacity(.{ .name = "id", .value = .{ .string = entry.id } });
        named.appendAssumeCapacity(.{ .name = "version", .value = .{ .int = entry.version } });
        for ([_][]const u8{ "allowed", "refused" }, [_][]const []const u8{ entry.allowed, entry.refused }) |field, list| {
            if (list.len == 0) continue;
            const names = try arena.alloc(data.Value, list.len);
            for (names, list) |*n, name| n.* = .{ .string = name };
            named.appendAssumeCapacity(.{ .name = field, .value = .{ .list = names } });
        }
        v.* = .{ .nested = named.items };
    }
    return .{
        .{ .string = contents.name },
        if (enabled.len == 0) null else .{ .list = enabled },
        if (consents.len == 0) null else .{ .list = consents },
        if (grants.len == 0) null else .{ .list = grants },
    };
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    root: []u8,
    os: *Os,
    store: Store,

    fn init(persist: bool) !Fixture {
        const gpa = testing.allocator;
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(testing.io, &path_buf);
        const root = try gpa.dupe(u8, path_buf[0..len]);
        errdefer gpa.free(root);
        const os = try Os.init(gpa, .{});
        errdefer os.deinit();
        return .{ .tmp = tmp, .root = root, .os = os, .store = try Store.open(gpa, os, root, persist) };
    }

    fn deinit(self: *Fixture) void {
        self.store.deinit(testing.allocator);
        self.os.deinit();
        testing.allocator.free(self.root);
        self.tmp.cleanup();
    }

    /// Writes raw bytes as a file in the profiles directory.
    fn raw(self: *Fixture, leaf: []const u8, bytes: []const u8) !void {
        try self.os.createDirPath(self.store.dir);
        const path = try platform.os.joinPath(testing.allocator, &.{ self.store.dir, leaf });
        defer testing.allocator.free(path);
        try self.os.writeFile(path, bytes);
    }

    fn bytesOf(self: *Fixture, leaf: []const u8) ![]u8 {
        const path = try platform.os.joinPath(testing.allocator, &.{ self.store.dir, leaf });
        defer testing.allocator.free(path);
        return self.os.readFile(testing.allocator, path, 1 << 20);
    }

    /// Encodes values straight through the settings codec, so a test can write what
    /// `Store.write` would refuse to.
    fn forge(self: *Fixture, leaf: []const u8, values: []const ?data.Value) !void {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(testing.allocator);
        try settings.encode(testing.allocator, schema, values, limits, &bytes);
        try self.raw(leaf, bytes.items);
    }
};

test "a profile round trips with its order and its consents, and the name never becomes a path" {
    var f = try Fixture.init(true);
    defer f.deinit();

    // Not sorted, and a name full of separators: the file is still `1.fset`.
    const contents: Contents = .{
        .name = "../../Night run ✨",
        .enabled = &.{ "z:last", "a:first", "m:middle" },
        .consents = &.{ .{ .id = "n:native", .version = 3 }, .{ .id = "n:native", .version = 2 } },
    };
    try f.store.write(testing.allocator, 1, contents, null);

    var profile = try f.store.read(testing.allocator, 1);
    defer profile.deinit();
    try testing.expectEqualStrings(contents.name, profile.contents.name);
    try testing.expectEqual(@as(usize, 3), profile.contents.enabled.len);
    for (contents.enabled, profile.contents.enabled) |want, got| try testing.expectEqualStrings(want, got);
    try testing.expectEqual(@as(usize, 2), profile.contents.consents.len);
    for (contents.consents, profile.contents.consents) |want, got| try testing.expect(want.eql(got));

    const bytes = try f.bytesOf("1.fset");
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("FSET", bytes[0..4]);

    // An empty profile is a profile, and absent lists read back as empty.
    try f.store.write(testing.allocator, 2, .{ .name = "Empty" }, null);
    var empty = try f.store.read(testing.allocator, 2);
    defer empty.deinit();
    try testing.expectEqual(@as(usize, 0), empty.contents.enabled.len);
    try testing.expectEqual(@as(usize, 0), empty.contents.consents.len);
}

test "keys are the smallest unused number, and only canonical names are profiles" {
    var f = try Fixture.init(true);
    defer f.deinit();

    var none = try f.store.list(testing.allocator);
    try testing.expectEqual(@as(usize, 0), none.entries.len);
    try testing.expectEqual(@as(?u32, 1), none.freeKey());
    none.deinit();

    for ([_]u32{ 4, 1, 2 }) |key| try f.store.write(testing.allocator, key, .{ .name = "P" }, null);
    for ([_][]const u8{ "007.fset", "65.fset", "0.fset", "3.fset.bak", "notes.txt", "x.fset" }) |leaf| {
        try f.raw(leaf, "not a profile");
    }

    var listing = try f.store.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 3), listing.entries.len);
    for (listing.entries, [_]u32{ 1, 2, 4 }) |e, key| {
        try testing.expectEqual(key, e.key);
        try testing.expectEqual(@as(?Problem, null), e.problem);
    }
    try testing.expectEqual(@as(?u32, 3), listing.freeKey());

    // Keys outside 1..64 are not writable at all.
    try testing.expectError(error.ReadOnly, f.store.write(testing.allocator, 0, .{ .name = "P" }, null));
    try testing.expectError(error.ReadOnly, f.store.write(testing.allocator, max_profiles + 1, .{ .name = "P" }, null));

    try f.store.remove(2);
    try f.store.remove(2);
    var after = try f.store.list(testing.allocator);
    defer after.deinit();
    try testing.expectEqual(@as(?u32, 2), after.freeKey());
}

test "hostile profiles are refused whole and left exactly as they were" {
    var f = try Fixture.init(true);
    defer f.deinit();

    var too_many: [max_consents + 1]data.Value = undefined;
    var named: [max_consents + 1][2]data.NamedValue = undefined;
    for (&too_many, &named, 0..) |*v, *pair, i| {
        pair.* = .{ .{ .name = "id", .value = .{ .string = "n:native" } }, .{ .name = "version", .value = .{ .int = @intCast(i + 1) } } };
        v.* = .{ .nested = pair };
    }
    const cases = [_]struct { leaf: []const u8, values: [4]?data.Value, problem: Problem }{
        .{ .leaf = "1.fset", .values = .{ null, null, null, null }, .problem = .refused },
        .{ .leaf = "2.fset", .values = .{ .{ .string = "" }, null, null, null }, .problem = .refused },
        .{ .leaf = "3.fset", .values = .{ .{ .string = "\xff\xfe" }, null, null, null }, .problem = .refused },
        .{ .leaf = "4.fset", .values = .{ .{ .string = "a\x07bell" }, null, null, null }, .problem = .refused },
        .{ .leaf = "5.fset", .values = .{ .{ .string = "x" ** (max_name_bytes + 1) }, null, null, null }, .problem = .refused },
        .{ .leaf = "6.fset", .values = .{ .{ .string = "P" }, .{ .list = &.{ .{ .string = "a:one" }, .{ .string = "a:one" } } }, null, null }, .problem = .refused },
        .{ .leaf = "7.fset", .values = .{ .{ .string = "P" }, .{ .list = &.{.{ .string = "Not An Id" }} }, null, null }, .problem = .refused },
        .{ .leaf = "8.fset", .values = .{ .{ .string = "P" }, null, .{ .list = &too_many }, null }, .problem = .refused },
    };
    for (cases) |case| try f.forge(case.leaf, &case.values);

    // A truncated file, a future version of the schema, and one past the size bound.
    var good: std.ArrayList(u8) = .empty;
    defer good.deinit(testing.allocator);
    try settings.encode(testing.allocator, schema, &.{ .{ .string = "P" }, null, null, null }, limits, &good);
    try f.raw("9.fset", good.items[0 .. good.items.len - 3]);
    var future = try testing.allocator.dupe(u8, good.items);
    defer testing.allocator.free(future);
    std.mem.writeInt(u32, future[16..20], schema.version + 1, .little);
    try f.raw("10.fset", future);
    const huge = try testing.allocator.alloc(u8, limits.max_file_bytes + 1);
    defer testing.allocator.free(huge);
    @memset(huge, 0);
    @memcpy(huge[0..good.items.len], good.items);
    try f.raw("11.fset", huge);

    var before: [11][]u8 = undefined;
    for (&before, 1..) |*b, key| {
        var buf: [16]u8 = undefined;
        b.* = try f.bytesOf(leafOf(&buf, @intCast(key)).?);
    }
    defer for (before) |b| testing.allocator.free(b);

    var listing = try f.store.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 11), listing.entries.len);
    for (cases, 0..) |case, i| try testing.expectEqual(@as(?Problem, case.problem), listing.entries[i].problem);
    try testing.expectEqual(@as(?Problem, .damaged), listing.entries[8].problem);
    try testing.expectEqual(@as(?Problem, .other_build), listing.entries[9].problem);
    try testing.expectEqual(@as(?Problem, .other_build), listing.entries[10].problem);

    // A future file is never replaced, and nothing was touched by reading.
    try testing.expectError(error.OtherBuild, f.store.write(testing.allocator, 10, .{ .name = "Mine" }, null));
    for (before, 1..) |b, key| {
        var buf: [16]u8 = undefined;
        const now = try f.bytesOf(leafOf(&buf, @intCast(key)).?);
        defer testing.allocator.free(now);
        try testing.expectEqualSlices(u8, b, now);
    }

    // And the store will not write what it would refuse to read.
    try testing.expectError(error.Refused, f.store.write(testing.allocator, 12, .{ .name = "" }, null));
    try testing.expectError(error.Refused, f.store.write(testing.allocator, 12, .{ .name = "P", .enabled = &.{ "a:one", "a:one" } }, null));
}

test "opening the store removes a temporary a crash left, unless it may not write" {
    var f = try Fixture.init(true);
    defer f.deinit();
    const old = ".1.fset.tmp-0123456789abcdef";
    try f.raw(old, "half a pro");
    var file = try f.tmp.dir.openFile(testing.io, dir_name ++ "/" ++ old, .{ .mode = .read_write });
    const then = f.os.wallClockNanos() - 2 * @as(i64, platform.os.abandoned_after_ns);
    try file.setTimestamps(testing.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = then } } });
    file.close(testing.io);

    var reader = try Store.open(testing.allocator, f.os, f.root, false);
    reader.deinit(testing.allocator);
    testing.allocator.free(try f.bytesOf(old));
    var writer = try Store.open(testing.allocator, f.os, f.root, true);
    writer.deinit(testing.allocator);
    try testing.expectError(error.FileNotFound, f.bytesOf(old));
}

test "a run that may not write leaves the directory as it found it" {
    var f = try Fixture.init(false);
    defer f.deinit();
    try testing.expectError(error.ReadOnly, f.store.write(testing.allocator, 1, .{ .name = "P" }, null));
    try testing.expectError(error.ReadOnly, f.store.remove(1));
    var listing = try f.store.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 0), listing.entries.len);
    try testing.expect(!f.os.exists(f.store.dir));
}

test "a version 1 profile keeps its order and its consents, and its file until something is written" {
    const fixture = @embedFile("testdata/profile-v1.fset");
    var f = try Fixture.init(true);
    defer f.deinit();
    try f.raw("1.fset", fixture);

    const enabled = [_][]const u8{ "rug:content", "gone:lamps", "night:content", "lamps:content" };
    const consents = [_]Consent{
        .{ .id = "night:content", .version = 1 },
        .{ .id = "gone:lamps", .version = 7 },
        .{ .id = "night:content", .version = 3 },
    };
    {
        var profile = try f.store.read(testing.allocator, 1);
        defer profile.deinit();
        try testing.expectEqualStrings("Night run ✨", profile.contents.name);
        try testing.expectEqualDeep(@as([]const []const u8, &enabled), profile.contents.enabled);
        try testing.expectEqualDeep(@as([]const Consent, &consents), profile.contents.consents);
        try testing.expectEqual(@as(usize, 0), profile.contents.grants.len);
    }
    // Listing and reading write nothing.
    var listing = try f.store.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(?Problem, null), listing.entries[0].problem);
    const unread = try f.bytesOf("1.fset");
    defer testing.allocator.free(unread);
    try testing.expectEqualSlices(u8, fixture, unread);

    // Two writes, each of one field: both land over the converted file, and the version 1
    // file is kept once, whole, under a name that is no profile's.
    const base: Contents = .{ .name = "Night run ✨", .enabled = &enabled, .consents = &consents };
    var ours = base;
    ours.grants = &.{.{ .id = "rug:content", .version = 1, .refused = &.{"camera"} }};
    try f.store.write(testing.allocator, 1, ours, base);
    var renamed = base;
    renamed.name = "Later";
    try f.store.write(testing.allocator, 1, renamed, base);

    var profile = try f.store.read(testing.allocator, 1);
    defer profile.deinit();
    try testing.expectEqualStrings("Later", profile.contents.name);
    try testing.expectEqualDeep(@as([]const []const u8, &enabled), profile.contents.enabled);
    try testing.expectEqualDeep(@as([]const Consent, &consents), profile.contents.consents);
    try testing.expectEqualDeep(ours.grants, profile.contents.grants);
    const kept = try f.bytesOf("1.fset.v1");
    defer testing.allocator.free(kept);
    try testing.expectEqualSlices(u8, fixture, kept);
    var after = try f.store.list(testing.allocator);
    defer after.deinit();
    try testing.expectEqual(@as(usize, 1), after.entries.len);
}

test "grants round trip by name, a name this build lacks included, and an empty entry is an answer" {
    var f = try Fixture.init(true);
    defer f.deinit();
    const contents: Contents = .{ .name = "P", .grants = &.{
        .{ .id = "n:native", .version = 3, .allowed = &.{ "teleport", "camera" }, .refused = &.{"rumble"} },
        .{ .id = "n:native", .version = 2 },
        .{ .id = "a:script", .version = 3, .refused = &.{ "mix", "time_travel" } },
    } };
    try f.store.write(testing.allocator, 1, contents, null);
    var profile = try f.store.read(testing.allocator, 1);
    defer profile.deinit();
    try testing.expectEqualDeep(contents.grants, profile.contents.grants);
}

test "hostile grants are refused for what is wrong with them, and the file is left as it was" {
    var f = try Fixture.init(true);
    defer f.deinit();
    const gpa = testing.allocator;

    var crowd: [max_grants + 1]Grants = undefined;
    for (&crowd, 0..) |*g, i| g.* = .{ .id = "n:native", .version = @intCast(i + 1) };
    var name_bytes: [max_grant_names + 1][8]u8 = undefined;
    var names: [max_grant_names + 1][]const u8 = undefined;
    for (&names, &name_bytes, 0..) |*n, *b, i| n.* = std.fmt.bufPrint(b, "g{d}", .{i}) catch unreachable;

    const cases = [_]struct { grants: []const Grants, why: []const u8 }{
        .{ .grants = &.{.{ .id = "Not An Id", .version = 1 }}, .why = "not a content id" },
        .{ .grants = &.{ .{ .id = "a:one", .version = 1 }, .{ .id = "a:one", .version = 1, .allowed = &.{"mix"} } }, .why = "version's grants twice" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .allowed = &.{ "mix", "mix" } }}, .why = "one grant twice" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .refused = &.{ "mix", "mix" } }}, .why = "one grant twice" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .allowed = &.{"mix"}, .refused = &.{ "look", "mix" } }}, .why = "both allows and refuses" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .allowed = &.{""} }}, .why = "a grant that is empty" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .refused = &.{"x" ** (max_grant_name_bytes + 1)} }}, .why = "too long" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .refused = &.{"be\x07ll"} }}, .why = "control characters" },
        .{ .grants = &.{.{ .id = "a:one", .version = 1, .allowed = &names }}, .why = "more grants for one package" },
        .{ .grants = &crowd, .why = "more packages than a profile may" },
    };
    for (cases) |case| {
        const contents: Contents = .{ .name = "P", .grants = case.grants };
        const why = (try validate(gpa, contents)).?;
        testing.expect(std.mem.indexOf(u8, why, case.why) != null) catch |err| {
            std.debug.print("'{s}' does not say '{s}'\n", .{ why, case.why });
            return err;
        };
        // Neither written nor, when another program wrote it, read or changed.
        try testing.expectError(error.Refused, f.store.write(gpa, 1, contents, null));
        try testing.expectError(error.Absent, f.store.read(gpa, 1));

        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const values = try encodeContents(arena.allocator(), contents);
        // Past the codec's own list bound a file cannot even be made; it is damaged there.
        if (case.grants.len > limits.max_list_elements) continue;
        try f.forge("2.fset", &values);
        const before = try f.bytesOf("2.fset");
        defer gpa.free(before);
        try testing.expectError(error.Refused, f.store.read(gpa, 2));
        const after = try f.bytesOf("2.fset");
        defer gpa.free(after);
        try testing.expectEqualSlices(u8, before, after);
    }

    // The most a profile may hold is one it can.
    try f.store.write(gpa, 3, .{ .name = "P", .grants = crowd[0..max_grants] }, null);
    var full = try f.store.read(gpa, 3);
    defer full.deinit();
    try testing.expectEqual(@as(usize, max_grants), full.contents.grants.len);
}
