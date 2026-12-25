//! Save slots on disk: a label, a picture and a save, one file each (ADR-0115).
//!
//! **One file per slot**, at `<user data>/saves/<key>.fslot`: a versioned header, the picture
//! as plain sRGB bytes, then the save exactly as the game gave it. One file replaced whole
//! cannot lose its picture or show another save's.
//!
//! **The save is opaque here.** `app` cannot see `scene` and does not need to: a slot holds
//! bytes, their length and their hash. The header repeats the package list so that a row can
//! show it, and **the header is for showing**. What a load does is decided by the save alone,
//! which `scene.save.readPackages` can be asked about first.
//!
//! **Listing reads fronts.** `list` reads each file's header and no more, through
//! `Os.readFilePrefixConfined`, so a full screen of saves does not mean every world read.
//! The cost is that a list cannot know a save's bytes are damaged until somebody reads them;
//! `Slots` remembers what `read` found, and the next list says it.
//!
//! **The key is a number, and the label is data**, as a profile's name is (`profiles.zig`).
//! Key 0 is the autosave: a key of its own rather than a mark in the file, so there is never a
//! second one, finding it reads nothing, and `freeKey` never offers it.
//!
//! **Every byte read here is untrusted**, because players send saves to each other. Sizes are
//! bounded before anything is allocated for them. A slot this build cannot use is listed with
//! its reason, and nothing here deletes it or writes over it: `remove` it first, which is the
//! player's decision. The hashes find damage, not malice; anyone can compute them.
//!
//! ## Writing does not hold up a frame
//!
//! `begin` copies what it is given and returns a `Ticket`; the hashing and the file are a
//! background task's. **Every piece of bookkeeping happens on the thread that owns the
//! `Slots`**, as a task graph's does: a task touches its own job and nothing else, so there is
//! no lock. Writes to one slot run in the order they were begun, the next starting only once
//! the one before it has finished. When a write finishes is presentation; no simulation may
//! read it (`background.md` §5).
//!
//! Design: `docs/design/second3d.md` §7.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");

const Allocator = std.mem.Allocator;
const FileError = platform.os.FileError;
const FileInfo = platform.os.FileInfo;
const Os = platform.os.Os;
const Tasks = core.Tasks;

const log = core.log.scoped(.saves);

/// The directory under an application's user data that holds its saves.
pub const dir_name = "saves";
pub const extension = ".fslot";

/// Slots an application may have, the autosave among them: keys 0 to 63.
pub const max_slots = 64;
/// The slot a game writes on its own. The player's are 1 and up.
pub const autosave_key: u32 = 0;

pub const max_label_bytes = 128;
pub const max_place_bytes = data.id.max_bytes;
/// More than a profile may enable (`profiles.max_enabled`), because the list also holds the
/// host's own packages and absent ones whose storage a save keeps.
pub const max_packages = 2048;
/// Either side of a picture, in pixels. A slot's is a thumbnail.
pub const max_picture_side = 1024;
pub const max_picture_bytes = max_picture_side * max_picture_side * 4;
pub const max_save_bytes = 64 << 20;

/// Writes begun and not yet finished, at once. Each holds a copy of its save.
pub const max_writes = 8;

// -- the format --------------------------------------------------------------------

pub const magic = "FSLT";
pub const format_version: u32 = 1;

/// Little-endian throughout, and packed: nothing is aligned.
///
/// ```
/// 0   magic            [4]u8   "FSLT"
/// 4   format_version   u32
/// 8   header_size      u32     these fields, the strings and the packages; the picture is next
/// 12  flags            u32     must be zero
/// 16  header_hash      u64     FNV-1a of the header after this field; what is before it is
///                              checked by value
/// 24  save_hash        u64     FNV-1a of the save
/// 32  saved_at         i64     UTC nanoseconds since the Unix epoch
/// 40  ticks_played     u64
/// 48  save_len         u64     never zero
/// 56  picture_len      u32     width * height * 4, or zero for no picture
/// 60  picture_width    u32
/// 64  picture_height   u32
/// 68  package_count    u32
/// 72  label_len        u32
/// 76  place_len        u32
/// 80  label, then place, then `package_count` packages:
///       id u64, version u32, flags u32 (1 native, 2 loaded), name_len u32, name
/// header_size                          the picture, tight sRGB RGBA8 rows from the top
/// header_size + picture_len            the save
/// header_size + picture_len + save_len the end of the file, exactly
/// ```
pub const fixed_header_size = 80;
const package_fixed_size = 20;
const header_hash_at = 16;
const hashed_from = 24;
const save_hash_at = 24;

const flag_native: u32 = 1;
const flag_loaded: u32 = 2;

pub const max_header_bytes = fixed_header_size + max_label_bytes + max_place_bytes +
    max_packages * (package_fixed_size + data.id.max_bytes);
pub const max_file_bytes = max_header_bytes + max_picture_bytes + max_save_bytes;

/// What a listing reads of each file first. Enough for a label and some hundreds of packages;
/// a longer header is read again, whole.
const first_read_bytes = 16 << 10;

/// One package the save was made with. Defined in `data`, so a game hands the same list to
/// `scene.save` and here.
pub const Package = data.package_set.Package;

/// What a game says about a save, to be shown. Borrowed.
pub const Details = struct {
    /// The player's own words, or empty. Shown, never a path.
    label: []const u8 = "",
    /// A key the game finds the place's name with, so a slot reads in the player's language.
    /// Untrusted when it comes back: the game looks it up, and shows something else if it is
    /// not there.
    place: []const u8 = "",
    ticks_played: u64 = 0,
    packages: []const Package = &.{},
};

/// Tight sRGB RGBA8 rows, from the top. Borrowed.
pub const Picture = struct {
    width: u32,
    height: u32,
    pixels: []const u8,
};

/// A slot's front, decoded.
pub const Header = struct {
    details: Details = .{},
    /// UTC nanoseconds since the Unix epoch, from this machine's clock when the write began.
    /// For ordering a list and for nothing else: clocks are wrong, and players share files.
    saved_at_ns: i64 = 0,
    /// Zero for a slot with no picture.
    picture_width: u32 = 0,
    picture_height: u32 = 0,
    save_bytes: u64 = 0,

    header_size: u32 = 0,
    picture_bytes: u32 = 0,
    save_hash: u64 = 0,
};

/// Why a slot cannot be used. The file is left as it is in every case.
pub const Problem = enum {
    /// Ends before its own header says it does.
    cut_short,
    /// Not this format at all.
    not_a_slot,
    /// This format, and disagreeing with itself.
    damaged,
    /// Written by a later version of this format.
    newer_version,
    /// Well formed, and past a bound.
    too_large,
    /// The save's bytes do not match their hash. Only a `read` can find this.
    save_damaged,
    /// A symlink, a directory or something else that is not an ordinary file.
    not_a_file,
    /// The file could not be read at all.
    unavailable,
};

pub const ReadError = error{
    /// No file has this key.
    Absent,
    CutShort,
    NotASlot,
    Damaged,
    NewerVersion,
    TooLarge,
    SaveDamaged,
    NotAFile,
    Unavailable,
} || Allocator.Error;

/// The reason a listing gives for `err`, or null for the two that say nothing about a file.
pub fn problemOf(err: ReadError) ?Problem {
    return switch (err) {
        error.Absent, error.OutOfMemory => null,
        error.CutShort => .cut_short,
        error.NotASlot => .not_a_slot,
        error.Damaged => .damaged,
        error.NewerVersion => .newer_version,
        error.TooLarge => .too_large,
        error.SaveDamaged => .save_damaged,
        error.NotAFile => .not_a_file,
        error.Unavailable => .unavailable,
    };
}

pub const WriteError = error{
    /// This run may not write.
    ReadOnly,
    /// Not a key a slot may have.
    InvalidKey,
    /// The label, the place or the packages are past a bound or malformed. Said in the log.
    InvalidDetails,
    /// The picture is past a bound, or its bytes are not its size.
    InvalidPicture,
    /// No bytes were given to save.
    EmptySave,
    /// The save is larger than a slot may hold.
    TooLarge,
    /// `max_writes` writes are still running.
    Busy,
    /// The file there now is one this build cannot use, and is kept. `remove` it first.
    Unusable,
    /// The folder or the file may not be written.
    Unwritable,
    DiskFull,
    /// The filesystem refused. Said once, in the log.
    WriteFailed,
} || Allocator.Error;

pub const RenameError = WriteError || error{Absent};

/// A write that was begun. A number no other write of the same `Slots` ever has.
pub const Ticket = enum(u64) { _ };

pub const Progress = union(enum) {
    saving,
    done,
    /// The slot is as it was before.
    failed: WriteError,
    /// No such write, or one whose answer was already given or dropped for newer ones.
    unknown,
};

/// One slot, as a listing found it.
pub const Entry = struct {
    key: u32,
    /// Empty when `problem` is set, and for a slot whose first write is still running.
    header: Header = .{},
    problem: ?Problem = null,
    /// A write to it is still running, so `header` is about to be out of date.
    saving: bool = false,
};

pub const Listing = struct {
    arena: core.Arena,
    /// By key, ascending; the autosave first.
    entries: []const Entry = &.{},

    pub fn deinit(self: *Listing) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn find(self: *const Listing, key: u32) ?*const Entry {
        for (self.entries) |*e| if (e.key == key) return e;
        return null;
    }

    /// The smallest key a player's save may take, or null when all are taken. Never the
    /// autosave's, and never one whose file is unusable or still being written.
    pub fn freeKey(self: *const Listing) ?u32 {
        var key: u32 = autosave_key + 1;
        while (key < max_slots) : (key += 1) {
            if (self.find(key) == null) return key;
        }
        return null;
    }
};

/// A slot read whole, its save matching its hash.
pub const Slot = struct {
    gpa: Allocator,
    arena: core.Arena,
    bytes: []u8,
    header: Header,
    picture: ?Picture,
    /// The save, exactly as it was given to `write`.
    save: []const u8,

    pub fn deinit(self: *Slot) void {
        self.gpa.free(self.bytes);
        self.arena.deinit();
        self.* = undefined;
    }
};

/// A slot's picture, read without its save.
pub const StoredPicture = struct {
    gpa: Allocator,
    bytes: []u8,
    picture: Picture,

    pub fn deinit(self: *StoredPicture) void {
        self.gpa.free(self.bytes);
        self.* = undefined;
    }
};

/// A slot's key as a file name, or null when it is not one a slot may have.
pub fn leafOf(buf: *[16]u8, key: u32) ?[]const u8 {
    if (key >= max_slots) return null;
    return std.fmt.bufPrint(buf, "{d}{s}", .{ key, extension }) catch unreachable;
}

/// The key a file name spells, or null. Only the canonical spelling counts: `007.fslot`,
/// `64.fslot` and `3.fslot.bak` are not slots, whatever they hold.
pub fn keyOf(leaf: []const u8) ?u32 {
    if (!std.mem.endsWith(u8, leaf, extension)) return null;
    const stem = leaf[0 .. leaf.len - extension.len];
    if (stem.len == 0 or (stem.len > 1 and stem[0] == '0')) return null;
    for (stem) |c| if (!std.ascii.isDigit(c)) return null;
    const key = std.fmt.parseInt(u32, stem, 10) catch return null;
    return if (key < max_slots) key else null;
}

/// UTF-8 with no control characters, within `max` bytes. Empty is allowed: an autosave has no
/// label, and a game may have no places.
fn validText(text: []const u8, max: usize) bool {
    if (text.len > max or !std.unicode.utf8ValidateSlice(text)) return false;
    for (text) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

/// Whether `label` is one a slot may have.
pub fn validLabel(label: []const u8) bool {
    return validText(label, max_label_bytes);
}

/// Why `details` cannot be written, or null.
fn refuseDetails(gpa: Allocator, details: Details) Allocator.Error!?[]const u8 {
    if (!validLabel(details.label)) return "its label is too long, not UTF-8, or holds control characters";
    if (!validText(details.place, max_place_bytes)) return "its place is too long, not UTF-8, or holds control characters";
    return refusePackages(gpa, details.packages);
}

fn refusePackages(gpa: Allocator, packages: []const Package) Allocator.Error!?[]const u8 {
    if (packages.len > max_packages) return "it names more packages than a slot may";
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer seen.deinit(gpa);
    for (packages) |p| {
        const id = data.contentId(p.name) catch return "it names a package by something that is not a content id";
        if (!id.eql(p.id)) return "it names a package whose id is not its name's";
        if ((try seen.getOrPut(gpa, id.hash)).found_existing) return "it names one package twice";
    }
    return null;
}

// -- encoding ----------------------------------------------------------------------

fn put(comptime T: type, bytes: []u8, at: usize, value: T) void {
    std.mem.writeInt(T, bytes[at..][0..@sizeOf(T)], value, .little);
}

fn get(comptime T: type, bytes: []const u8, at: usize) T {
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}

/// A whole file but for its two hashes, which `seal` fills. The inputs were checked.
fn encode(gpa: Allocator, details: Details, saved_at_ns: i64, picture: ?Picture, save: []const u8) Allocator.Error![]u8 {
    var header_size: usize = fixed_header_size + details.label.len + details.place.len;
    for (details.packages) |p| header_size += package_fixed_size + p.name.len;
    const pixels: []const u8 = if (picture) |p| p.pixels else &.{};

    const bytes = try gpa.alloc(u8, header_size + pixels.len + save.len);
    @memset(bytes[0..fixed_header_size], 0);
    @memcpy(bytes[0..4], magic);
    put(u32, bytes, 4, format_version);
    put(u32, bytes, 8, @intCast(header_size));
    put(i64, bytes, 32, saved_at_ns);
    put(u64, bytes, 40, details.ticks_played);
    put(u64, bytes, 48, save.len);
    put(u32, bytes, 56, @intCast(pixels.len));
    if (picture) |p| {
        put(u32, bytes, 60, p.width);
        put(u32, bytes, 64, p.height);
    }
    put(u32, bytes, 68, @intCast(details.packages.len));
    put(u32, bytes, 72, @intCast(details.label.len));
    put(u32, bytes, 76, @intCast(details.place.len));

    var at: usize = fixed_header_size;
    for ([_][]const u8{ details.label, details.place }) |text| {
        @memcpy(bytes[at..][0..text.len], text);
        at += text.len;
    }
    for (details.packages) |p| {
        put(u64, bytes, at, p.id.hash);
        put(u32, bytes, at + 8, p.version);
        put(u32, bytes, at + 12, (if (p.native) flag_native else 0) | (if (p.loaded) flag_loaded else 0));
        put(u32, bytes, at + 16, @intCast(p.name.len));
        @memcpy(bytes[at + package_fixed_size ..][0..p.name.len], p.name);
        at += package_fixed_size + p.name.len;
    }
    @memcpy(bytes[at..][0..pixels.len], pixels);
    @memcpy(bytes[at + pixels.len ..], save);
    return bytes;
}

/// Fills in the hashes. Apart from `encode` because it is the slow half, a few milliseconds
/// for a save of a few megabytes, and a background task can do it.
fn seal(bytes: []u8) void {
    const header_size = get(u32, bytes, 8);
    const save_at = header_size + get(u32, bytes, 56);
    put(u64, bytes, save_hash_at, core.id.fnv1a64(bytes[save_at..]));
    put(u64, bytes, header_hash_at, core.id.fnv1a64(bytes[hashed_from..header_size]));
}

// -- decoding ----------------------------------------------------------------------

const DecodeError = ReadError || error{
    /// The header is longer than the bytes given, and the file has the rest.
    NeedMore,
};

/// Decodes a header from the front of a file `file_size` bytes long, holding the file's whole
/// length to what the header says. Strings are copied into `arena`. Every size is checked
/// before it is used, and the hash before any field but the header's own length is believed.
fn decodeHeader(gpa: Allocator, arena: Allocator, bytes: []const u8, file_size: u64) DecodeError!Header {
    const magic_len = @min(bytes.len, magic.len);
    if (!std.mem.eql(u8, bytes[0..magic_len], magic[0..magic_len])) return error.NotASlot;
    if (bytes.len < 8) return error.CutShort;
    // Before anything else is looked at: a later version may lay out all of it differently.
    const version = get(u32, bytes, 4);
    if (version > format_version) return error.NewerVersion;
    if (version == 0) return error.Damaged;
    if (bytes.len < fixed_header_size) return error.CutShort;

    const header_size = get(u32, bytes, 8);
    if (header_size < fixed_header_size) return error.Damaged;
    if (header_size > max_header_bytes) return error.TooLarge;
    if (header_size > file_size) return error.CutShort;
    if (header_size > bytes.len) return error.NeedMore;
    const head = bytes[0..header_size];

    if (core.id.fnv1a64(head[hashed_from..]) != get(u64, head, header_hash_at)) return error.Damaged;
    if (get(u32, head, 12) != 0) return error.Damaged;

    var out: Header = .{
        .saved_at_ns = get(i64, head, 32),
        .picture_width = get(u32, head, 60),
        .picture_height = get(u32, head, 64),
        .save_bytes = get(u64, head, 48),
        .header_size = header_size,
        .picture_bytes = get(u32, head, 56),
        .save_hash = get(u64, head, save_hash_at),
    };
    out.details.ticks_played = get(u64, head, 40);

    if (out.save_bytes == 0) return error.Damaged;
    if (out.save_bytes > max_save_bytes) return error.TooLarge;
    if (out.picture_width > max_picture_side or out.picture_height > max_picture_side) return error.TooLarge;
    // Both sides are bounded, so the product fits. One side of zero is not "no picture".
    if ((out.picture_width == 0) != (out.picture_height == 0)) return error.Damaged;
    if (out.picture_bytes != out.picture_width * out.picture_height * 4) return error.Damaged;
    const total = @as(u64, header_size) + out.picture_bytes + out.save_bytes;
    if (file_size < total) return error.CutShort;
    if (file_size > total) return error.Damaged;

    var rest = head[fixed_header_size..];
    out.details.label = try arena.dupe(u8, take(&rest, get(u32, head, 72)) orelse return error.Damaged);
    out.details.place = try arena.dupe(u8, take(&rest, get(u32, head, 76)) orelse return error.Damaged);

    const count = get(u32, head, 68);
    // Found in the bytes before room is made for them.
    if (count > max_packages or @as(u64, count) * package_fixed_size > rest.len) return error.Damaged;
    const packages = try arena.alloc(Package, count);
    for (packages) |*p| {
        const fixed = take(&rest, package_fixed_size) orelse return error.Damaged;
        const flags = get(u32, fixed, 12);
        if (flags & ~(flag_native | flag_loaded) != 0) return error.Damaged;
        const name = take(&rest, get(u32, fixed, 16)) orelse return error.Damaged;
        p.* = .{
            .id = .{ .hash = get(u64, fixed, 0) },
            .name = try arena.dupe(u8, name),
            .version = get(u32, fixed, 8),
            .native = flags & flag_native != 0,
            .loaded = flags & flag_loaded != 0,
        };
    }
    if (rest.len != 0) return error.Damaged;
    out.details.packages = packages;
    // The rules a writer is held to, so what is listed is always something that could be
    // written back.
    if (try refuseDetails(gpa, out.details)) |_| return error.Damaged;
    return out;
}

fn take(rest: *[]const u8, len: usize) ?[]const u8 {
    if (len > rest.len) return null;
    defer rest.* = rest.*[len..];
    return rest.*[0..len];
}

fn mapRead(err: FileError) ReadError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.FileNotFound => error.Absent,
        // A symlink is a path this will not follow, and a directory the wrong kind.
        error.InvalidPath, error.WrongFileKind => error.NotAFile,
        error.FileTooLarge => error.TooLarge,
        error.AccessDenied, error.AlreadyExists, error.DiskFull, error.IoFailed => error.Unavailable,
    };
}

const Front = struct { header: Header, info: FileInfo };

/// Reads and decodes one slot's header. A free function, because a background write asks it
/// too and may touch nothing of `Slots`.
fn readFront(gpa: Allocator, arena: Allocator, os: *Os, dir: []const u8, leaf: []const u8) ReadError!Front {
    for ([_]usize{ first_read_bytes, max_header_bytes }) |len| {
        const file = os.readFilePrefixConfined(gpa, dir, leaf, len) catch |err| return mapRead(err);
        defer gpa.free(file.bytes);
        const header = decodeHeader(gpa, arena, file.bytes, file.info.size) catch |err| switch (err) {
            error.NeedMore => continue,
            else => |e| return e,
        };
        return .{ .header = header, .info = file.info };
    }
    // The file changed between its size and its bytes. The next look sees it whole.
    return error.Unavailable;
}

/// Which file a `read` found damaged, so a list can say so until that file is replaced.
const Stamp = struct {
    size: u64,
    modified_ns: i64,

    fn of(info: FileInfo) Stamp {
        return .{ .size = info.size, .modified_ns = info.modified_ns };
    }

    fn is(self: ?Stamp, info: FileInfo) bool {
        const s = self orelse return false;
        return s.size == info.size and s.modified_ns == info.modified_ns;
    }
};

// -- one write ---------------------------------------------------------------------

const ReplaceFn = *const fn (os: *Os, root: []const u8, relative: []const u8, bytes: []const u8, max_bytes: usize) FileError!platform.os.Durability;

/// One write, on the heap so a task can hold it while `Slots` moves. From `launch` until
/// `done` is set it is the task's, and nothing else reads `bytes` or `result`.
const Job = struct {
    ticket: Ticket,
    key: u32,
    gpa: Allocator,
    os: *Os,
    /// Borrowed from `Slots`, which waits for every job before it frees it.
    dir: []const u8,
    /// The whole file but for its hashes. Freed when the job settles.
    bytes: []u8,
    known_damaged: ?Stamp = null,
    replace: ReplaceFn,
    state: enum { queued, running, settled } = .queued,
    done: core.tasks.Done = .{},
    result: WriteError!void = {},

    fn call(context: *anyopaque) void {
        const self: *Job = @ptrCast(@alignCast(context));
        self.result = self.perform();
        if (self.result) |_| {} else |err| log.warn("saves: slot {d} was not written ({t}); it is as it was", .{ self.key, err });
    }

    fn perform(self: *Job) WriteError!void {
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, self.key) orelse return error.InvalidKey;
        try self.refuseUnusable(leaf);
        self.os.createDirPath(self.dir) catch |err| return mapWrite(err);
        seal(self.bytes);
        const durability = self.replace(self.os, self.dir, leaf, self.bytes, max_file_bytes) catch |err| return mapWrite(err);
        if (durability == .entry_unflushed) {
            log.debug("saves: '{s}' was replaced but its directory entry was not flushed", .{leaf});
        }
    }

    /// Looks at the file about to be replaced, as late as possible: another copy of the game,
    /// or the player, may have put one there since the list was drawn.
    fn refuseUnusable(self: *Job, leaf: []const u8) WriteError!void {
        var arena: core.Arena = .init(self.gpa);
        defer arena.deinit();
        const front = readFront(self.gpa, arena.allocator(), self.os, self.dir, leaf) catch |err| switch (err) {
            error.Absent => return,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.Unusable,
        };
        if (Stamp.is(self.known_damaged, front.info)) return error.Unusable;
    }

    fn mapWrite(err: FileError) WriteError {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.AccessDenied => error.Unwritable,
            error.DiskFull => error.DiskFull,
            else => error.WriteFailed,
        };
    }
};

pub const Options = struct {
    /// Where writes run: the engine's `tasks()`. It must outlive the `Slots`. The default
    /// writes inside `begin`.
    tasks: Tasks = core.tasks.immediate,
    /// False for a run that must leave a player's files as it found them.
    persist: bool = true,
};

/// An application's save slots. Used from one thread; its writes run on `Options.tasks`.
pub const Slots = struct {
    gpa: Allocator,
    os: *Os,
    /// `<user data>/saves`, absolute and owned. Every file below is confined to it.
    dir: []u8,
    options: Options,
    /// In the order they were begun. Settled ones wait here for `poll`.
    jobs: std.ArrayList(*Job),
    next_ticket: u64 = 1,
    /// What `read` found, by key.
    known_damaged: [max_slots]?Stamp = @splat(null),
    /// Replaced only by this file's tests, to fail where no test can make a disk fail.
    replace: ReplaceFn = Os.replaceFileConfined,

    /// `root` is the application's user-data directory, which must be absolute. `gpa` must be
    /// safe to use from any thread when `options.tasks` runs on others, as the engine's
    /// `taskAllocator()` is. Creates nothing on disk; a run that may write removes the
    /// temporaries a crash left there more than a day ago.
    pub fn init(gpa: Allocator, os: *Os, root: []const u8, options: Options) (Allocator.Error || error{RootNotAbsolute})!Slots {
        if (!platform.os.isAbsolute(root)) return error.RootNotAbsolute;
        const dir = platform.os.joinPath(gpa, &.{ root, dir_name }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.RootNotAbsolute,
        };
        errdefer gpa.free(dir);
        const jobs: std.ArrayList(*Job) = try .initCapacity(gpa, max_writes);
        if (options.persist) _ = os.sweepTemporaries(dir, "", platform.os.abandoned_after_ns);
        return .{ .gpa = gpa, .os = os, .dir = dir, .options = options, .jobs = jobs };
    }

    /// Finishes every write that was begun, then frees. Quitting waits for a save. Must come
    /// before the engine it took its tasks from goes.
    pub fn deinit(self: *Slots) void {
        self.finishWrites();
        for (self.jobs.items) |job| self.gpa.destroy(job);
        self.jobs.deinit(self.gpa);
        self.gpa.free(self.dir);
        self.* = undefined;
    }

    // -- reading -------------------------------------------------------------------

    /// Every slot, usable or not, by key, reading only the front of each file. A slot with a
    /// write still running is listed even before its file exists. A missing directory is the
    /// ordinary first run and lists nothing.
    pub fn list(self: *Slots, gpa: Allocator) Allocator.Error!Listing {
        var out: Listing = .{ .arena = .init(gpa) };
        errdefer out.arena.deinit();
        const arena = out.arena.allocator();

        // Taken before the directory is read, so a write that finishes meanwhile is in one of
        // the two and never in neither.
        self.update();
        var found: [max_slots]?Entry = @splat(null);
        for (self.jobs.items) |job| {
            if (job.state != .settled) found[job.key] = .{ .key = job.key, .saving = true };
        }

        if (self.os.listDir(gpa, self.dir)) |listed| {
            var listing = listed;
            defer listing.deinit();
            for (listing.entries) |file| {
                // The kind is not asked: a symlink or a directory with a slot's name is listed
                // as unusable, because a key that looked free would be written to.
                const key = keyOf(file.name) orelse continue;
                var entry: Entry = .{ .key = key, .saving = self.isSaving(key) };
                if (readFront(gpa, arena, self.os, self.dir, file.name)) |front| {
                    if (Stamp.is(self.known_damaged[key], front.info)) {
                        entry.problem = .save_damaged;
                    } else {
                        entry.header = front.header;
                    }
                } else |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // Gone between listing and reading; not a slot any more.
                    error.Absent => continue,
                    else => |e| entry.problem = problemOf(e),
                }
                found[key] = entry;
            }
        } else |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            if (err != error.FileNotFound) log.warn("saves could not be listed ({t})", .{err});
        }

        var entries: std.ArrayList(Entry) = .empty;
        for (found) |entry| if (entry) |e| try entries.append(arena, e);
        out.entries = entries.items;
        return out;
    }

    /// Reads one slot whole and holds its save to its hash. Waits for a write to the same
    /// slot first, so what was just saved is what loads.
    pub fn read(self: *Slots, gpa: Allocator, key: u32) ReadError!Slot {
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, key) orelse return error.Absent;
        self.finishKey(key);

        var arena: core.Arena = .init(gpa);
        errdefer arena.deinit();
        // The front first: a file that will be refused is refused by its reason, before
        // anything of its size is allocated.
        _ = try readFront(gpa, arena.allocator(), self.os, self.dir, leaf);
        const file = self.os.readFileConfined(gpa, self.dir, leaf, max_file_bytes) catch |err| return mapRead(err);
        errdefer gpa.free(file.bytes);
        const header = decodeHeader(gpa, arena.allocator(), file.bytes, file.bytes.len) catch |err| switch (err) {
            // Unreachable for a whole file, and answered rather than asserted.
            error.NeedMore => return error.CutShort,
            else => |e| return e,
        };
        const save = file.bytes[header.header_size + header.picture_bytes ..];
        if (core.id.fnv1a64(save) != header.save_hash) {
            log.warn("saves: '{s}' holds a save that does not match its hash; leaving it as it is", .{leaf});
            self.known_damaged[key] = .of(file.info);
            return error.SaveDamaged;
        }
        return .{
            .gpa = gpa,
            .arena = arena,
            .bytes = file.bytes,
            .header = header,
            .picture = pictureIn(header, file.bytes),
            .save = save,
        };
    }

    /// Reads one slot's picture and not its save, or null when it has none. The pixels are
    /// not hashed: a damaged picture is a wrong picture.
    pub fn readPicture(self: *Slots, gpa: Allocator, key: u32) ReadError!?StoredPicture {
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, key) orelse return error.Absent;
        self.finishKey(key);

        var arena: core.Arena = .init(gpa);
        defer arena.deinit();
        const front = try readFront(gpa, arena.allocator(), self.os, self.dir, leaf);
        if (front.header.picture_bytes == 0) return null;

        const len = front.header.header_size + front.header.picture_bytes;
        const file = self.os.readFilePrefixConfined(gpa, self.dir, leaf, len) catch |err| return mapRead(err);
        errdefer gpa.free(file.bytes);
        // Decoded again from the bytes the picture is taken from, because another copy of the
        // game may have replaced the file between the two reads.
        const header = decodeHeader(gpa, arena.allocator(), file.bytes, file.info.size) catch |err| switch (err) {
            error.NeedMore => return error.Unavailable,
            else => |e| return e,
        };
        if (file.bytes.len < header.header_size + header.picture_bytes) return error.Unavailable;
        const picture = pictureIn(header, file.bytes) orelse {
            gpa.free(file.bytes);
            return null;
        };
        return .{ .gpa = gpa, .bytes = file.bytes, .picture = picture };
    }

    // -- writing -------------------------------------------------------------------

    /// Starts writing a slot, atomically, on the background pool. Everything is copied before
    /// this returns. A write that is refused or fails leaves the slot as it was; one over a
    /// file this build cannot use fails as `Unusable`.
    pub fn begin(self: *Slots, key: u32, details: Details, picture: ?Picture, save: []const u8) WriteError!Ticket {
        return self.beginAt(key, details, self.os.wallClockNanos(), picture, save);
    }

    fn beginAt(self: *Slots, key: u32, details: Details, saved_at_ns: i64, picture: ?Picture, save: []const u8) WriteError!Ticket {
        if (!self.options.persist) return error.ReadOnly;
        if (key >= max_slots) return error.InvalidKey;
        if (try refuseDetails(self.gpa, details)) |reason| {
            log.warn("saves: not writing slot {d}: {s}", .{ key, reason });
            return error.InvalidDetails;
        }
        if (picture) |p| {
            if (p.width == 0 or p.height == 0) return error.InvalidPicture;
            if (p.width > max_picture_side or p.height > max_picture_side) return error.InvalidPicture;
            if (p.pixels.len != @as(usize, p.width) * p.height * 4) return error.InvalidPicture;
        }
        if (save.len == 0) return error.EmptySave;
        if (save.len > max_save_bytes) return error.TooLarge;

        self.update();
        if (!self.makeRoom()) return error.Busy;
        const job = try self.gpa.create(Job);
        errdefer self.gpa.destroy(job);
        job.* = .{
            .ticket = @enumFromInt(self.next_ticket),
            .key = key,
            .gpa = self.gpa,
            .os = self.os,
            .dir = self.dir,
            .bytes = try encode(self.gpa, details, saved_at_ns, picture, save),
            .replace = self.replace,
        };
        self.next_ticket += 1;
        self.jobs.appendAssumeCapacity(job);
        self.update();
        return job.ticket;
    }

    /// `begin`, waiting for the answer.
    pub fn write(self: *Slots, key: u32, details: Details, picture: ?Picture, save: []const u8) WriteError!void {
        return self.finish(try self.begin(key, details, picture, save));
    }

    /// Gives a slot a new label and changes nothing else, not even when it was saved. The file
    /// is read once and written once, here and now: call it from a menu.
    pub fn rename(self: *Slots, key: u32, label: []const u8) RenameError!void {
        if (!self.options.persist) return error.ReadOnly;
        if (key >= max_slots) return error.InvalidKey;
        if (!validLabel(label)) return error.InvalidDetails;
        var slot = self.read(self.gpa, key) catch |err| return switch (err) {
            error.Absent => error.Absent,
            error.OutOfMemory => error.OutOfMemory,
            else => error.Unusable,
        };
        defer slot.deinit();
        var details = slot.header.details;
        details.label = label;
        return self.finish(try self.beginAt(key, details, slot.header.saved_at_ns, slot.picture, slot.save));
    }

    /// Deletes a slot's file, whatever it holds, once any write to it has finished. Deleting
    /// nothing is not an error.
    pub fn remove(self: *Slots, key: u32) error{ ReadOnly, InvalidKey, WriteFailed }!void {
        if (!self.options.persist) return error.ReadOnly;
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, key) orelse return error.InvalidKey;
        self.finishKey(key);
        self.os.deleteFileConfined(self.dir, leaf) catch |err| switch (err) {
            // No directory yet, so no file either.
            error.FileNotFound => {},
            else => {
                log.warn("saves: '{s}' could not be deleted ({t})", .{ leaf, err });
                return error.WriteFailed;
            },
        };
        self.known_damaged[key] = null;
    }

    /// How a write is getting on. `done` and `failed` are said once, and `unknown` after.
    pub fn poll(self: *Slots, ticket: Ticket) Progress {
        self.update();
        for (self.jobs.items, 0..) |job, i| {
            if (job.ticket != ticket) continue;
            if (job.state != .settled) return .saving;
            const result = job.result;
            _ = self.jobs.orderedRemove(i);
            self.gpa.destroy(job);
            return if (result) |_| .done else |err| .{ .failed = err };
        }
        return .unknown;
    }

    /// Whether a write to `key` has not finished, as of the last call that looked.
    pub fn isSaving(self: *const Slots, key: u32) bool {
        for (self.jobs.items) |job| if (job.key == key and job.state != .settled) return true;
        return false;
    }

    /// Takes finished writes' answers and starts what may start. `poll` and `list` do it too;
    /// a game that keeps no ticket calls this once a frame, or a second write to one slot
    /// waits for the next call that does.
    pub fn update(self: *Slots) void {
        var refused = false;
        for (self.jobs.items, 0..) |job, i| {
            if (job.state == .running and job.done.isSet()) self.settle(job);
            if (job.state == .queued and !refused and !self.waitsForEarlier(i)) {
                // A full queue is tried again at the next update. The rest are still looked
                // at, because one of them may have finished.
                self.launch(job) catch {
                    refused = true;
                };
            }
        }
    }

    /// Returns when every write that was begun has finished. Their answers stay for `poll`.
    pub fn finishWrites(self: *Slots) void {
        for (self.jobs.items) |job| self.finishJob(job);
    }

    fn finishKey(self: *Slots, key: u32) void {
        for (self.jobs.items) |job| if (job.key == key) self.finishJob(job);
    }

    fn finish(self: *Slots, ticket: Ticket) WriteError!void {
        for (self.jobs.items) |job| {
            if (job.ticket != ticket) continue;
            self.finishKey(job.key);
            break;
        }
        return switch (self.poll(ticket)) {
            .done => {},
            .failed => |err| err,
            // Begun by the caller a moment ago and finished above.
            .saving, .unknown => unreachable,
        };
    }

    /// Called in the order jobs were begun, so an earlier write to the same slot is over.
    fn finishJob(self: *Slots, job: *Job) void {
        switch (job.state) {
            .settled => return,
            .running => self.options.tasks.finish(&job.done),
            // Never started, because the executor was full or an earlier write was in the way.
            .queued => {
                job.known_damaged = self.known_damaged[job.key];
                Job.call(job);
            },
        }
        self.settle(job);
    }

    fn launch(self: *Slots, job: *Job) core.tasks.StartError!void {
        job.known_damaged = self.known_damaged[job.key];
        try self.options.tasks.start(.{ .context = job, .call = Job.call }, &job.done);
        job.state = .running;
        // `immediate` has already run it.
        if (job.done.isSet()) self.settle(job);
    }

    fn settle(self: *Slots, job: *Job) void {
        job.state = .settled;
        self.gpa.free(job.bytes);
        job.bytes = &.{};
        if (job.result) |_| self.known_damaged[job.key] = null else |_| {}
    }

    fn waitsForEarlier(self: *const Slots, index: usize) bool {
        const key = self.jobs.items[index].key;
        for (self.jobs.items[0..index]) |job| if (job.key == key and job.state != .settled) return true;
        return false;
    }

    /// Room for one more job, dropping the oldest answer nobody asked for if it must. A
    /// failure was logged when it happened.
    fn makeRoom(self: *Slots) bool {
        if (self.jobs.items.len < max_writes) return true;
        for (self.jobs.items, 0..) |job, i| {
            if (job.state != .settled) continue;
            _ = self.jobs.orderedRemove(i);
            self.gpa.destroy(job);
            return true;
        }
        return false;
    }
};

fn pictureIn(header: Header, bytes: []const u8) ?Picture {
    if (header.picture_bytes == 0) return null;
    return .{
        .width = header.picture_width,
        .height = header.picture_height,
        .pixels = bytes[header.header_size..][0..header.picture_bytes],
    };
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    root: []u8,
    os: *Os,
    slots: Slots,

    fn init(options: Options) !Fixture {
        const gpa = testing.allocator;
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const len = try tmp.dir.realPath(testing.io, &path_buf);
        const root = try gpa.dupe(u8, path_buf[0..len]);
        errdefer gpa.free(root);
        const os = try Os.init(gpa, .{});
        errdefer os.deinit();
        return .{ .tmp = tmp, .root = root, .os = os, .slots = try Slots.init(gpa, os, root, options) };
    }

    fn deinit(self: *Fixture) void {
        self.slots.deinit();
        self.closeRest();
    }

    /// What is left once a test has torn the slots down itself.
    fn closeRest(self: *Fixture) void {
        self.os.deinit();
        testing.allocator.free(self.root);
        self.tmp.cleanup();
    }

    /// Writes raw bytes as a file in the saves directory.
    fn raw(self: *Fixture, leaf: []const u8, bytes: []const u8) !void {
        try self.os.createDirPath(self.slots.dir);
        const path = try platform.os.joinPath(testing.allocator, &.{ self.slots.dir, leaf });
        defer testing.allocator.free(path);
        try self.os.writeFile(path, bytes);
    }

    fn bytesOf(self: *Fixture, leaf: []const u8) ![]u8 {
        const file = try self.os.readFileConfined(testing.allocator, self.slots.dir, leaf, max_file_bytes);
        return file.bytes;
    }

    fn problem(self: *Fixture, key: u32) !?Problem {
        var listing = try self.slots.list(testing.allocator);
        defer listing.deinit();
        return (listing.find(key) orelse return error.TestUnexpectedResult).problem;
    }

    fn expectSave(self: *Fixture, key: u32, want: []const u8) !void {
        var slot = try self.slots.read(testing.allocator, key);
        defer slot.deinit();
        try testing.expectEqualSlices(u8, want, slot.save);
    }

    /// How many files the saves directory holds: a leftover temporary would be one more.
    fn files(self: *Fixture) !usize {
        var listing = try self.os.listDir(testing.allocator, self.slots.dir);
        defer listing.deinit();
        return listing.entries.len;
    }
};

const test_packages = [_]Package{
    .{ .id = .fromString("foundry:core"), .name = "foundry:core", .version = 1 },
    .{ .id = .fromString("belfry:content"), .name = "belfry:content", .version = 3 },
    .{ .id = .fromString("orbiter:content"), .name = "orbiter:content", .version = 7, .native = true, .loaded = false },
};

const test_details: Details = .{
    .label = "../../Before the bell \u{2728}",
    .place = "place.lower_gallery",
    .ticks_played = 216_000,
    .packages = &test_packages,
};

const test_pixels: [16 * 9 * 4]u8 = blk: {
    var pixels: [16 * 9 * 4]u8 = undefined;
    for (&pixels, 0..) |*b, i| b.* = @truncate(i * 31);
    break :blk pixels;
};
const test_picture: Picture = .{ .width = 16, .height = 9, .pixels = &test_pixels };

const test_save = "FSAV" ++ "a world, as far as anybody here knows" ** 8;

fn testFile(details: Details, picture: ?Picture) ![]u8 {
    const bytes = try encode(testing.allocator, details, 1_766_620_800_000_000_000, picture, test_save);
    seal(bytes);
    return bytes;
}

/// Makes a patched header hash true again, as anybody making a hostile file would.
fn reseal(bytes: []u8) void {
    const header_size = @min(get(u32, bytes, 8), bytes.len);
    if (header_size < hashed_from) return;
    put(u64, bytes, header_hash_at, core.id.fnv1a64(bytes[hashed_from..header_size]));
}

test "a slot round trips byte for byte, and its label never becomes a path" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const before = f.os.wallClockNanos();
    try f.slots.write(3, test_details, test_picture, test_save);
    const after = f.os.wallClockNanos();

    var slot = try f.slots.read(testing.allocator, 3);
    defer slot.deinit();
    try testing.expectEqualDeep(test_details, slot.header.details);
    try testing.expectEqualSlices(u8, test_save, slot.save);
    try testing.expectEqualDeep(test_picture, slot.picture.?);
    try testing.expect(slot.header.saved_at_ns >= before and slot.header.saved_at_ns <= after);

    // What a list says without the save is what the slot says with it.
    var listing = try f.slots.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 1), listing.entries.len);
    try testing.expectEqual(@as(u32, 3), listing.entries[0].key);
    try testing.expectEqualDeep(slot.header, listing.entries[0].header);

    var picture = (try f.slots.readPicture(testing.allocator, 3)).?;
    defer picture.deinit();
    try testing.expectEqualDeep(test_picture, picture.picture);
    try testing.expectEqual(@as(usize, 1), try f.files());
}

test "a slot with no picture, no label and no packages is a slot" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    try f.slots.write(autosave_key, .{}, null, "x");
    var slot = try f.slots.read(testing.allocator, autosave_key);
    defer slot.deinit();
    try testing.expect(slot.picture == null);
    try testing.expectEqualStrings("x", slot.save);
    try testing.expectEqualStrings("", slot.header.details.label);
    try testing.expect((try f.slots.readPicture(testing.allocator, autosave_key)) == null);
    try testing.expectError(error.Absent, f.slots.read(testing.allocator, 1));
    try testing.expectError(error.Absent, f.slots.readPicture(testing.allocator, max_slots));
}

test "the file format is pinned" {
    // Slots are on players' disks. If this moves, the format's version must.
    const bytes = try testFile(test_details, test_picture);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("FSLT", bytes[0..4]);
    try testing.expectEqual(@as(u32, 1), get(u32, bytes, 4));
    try testing.expectEqual(@as(usize, 1101), bytes.len);
    try testing.expectEqual(@as(u64, 7842353770991815710), core.id.fnv1a64(bytes));
}

test "keys are numbers, the autosave's is never offered, and only canonical names are slots" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    var none = try f.slots.list(testing.allocator);
    try testing.expectEqual(@as(usize, 0), none.entries.len);
    try testing.expectEqual(@as(?u32, 1), none.freeKey());
    none.deinit();

    for ([_]u32{ 4, 0, 1, 2 }) |key| try f.slots.write(key, .{}, null, "s");
    for ([_][]const u8{ "007.fslot", "00.fslot", "64.fslot", "3.fslot.bak", ".fslot", "x.fslot", ".3.fslot.tmp-0" }) |leaf| {
        try f.raw(leaf, "not a slot");
    }
    var listing = try f.slots.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 4), listing.entries.len);
    for (listing.entries, [_]u32{ 0, 1, 2, 4 }) |e, key| {
        try testing.expectEqual(key, e.key);
        try testing.expectEqual(@as(?Problem, null), e.problem);
    }
    try testing.expectEqual(@as(?u32, 3), listing.freeKey());

    try f.slots.remove(2);
    try f.slots.remove(2);
    try testing.expectError(error.InvalidKey, f.slots.remove(max_slots));
    try testing.expectError(error.InvalidKey, f.slots.write(max_slots, .{}, null, "s"));
    var after = try f.slots.list(testing.allocator);
    defer after.deinit();
    try testing.expectEqual(@as(?u32, 2), after.freeKey());
}

test "sixty-four slots are listed without reading a save" {
    var f = try Fixture.init(.{});
    defer f.deinit();

    // Saves of the largest size, nearly all of it a hole. Their hashes are wrong, which only
    // reading them could tell. Windows gives a hole real room, so there they are small.
    const save_len: u64 = if (builtin.os.tag == .windows) 1 << 20 else max_save_bytes;
    try f.os.createDirPath(f.slots.dir);
    var dir = try f.tmp.dir.openDir(testing.io, dir_name, .{});
    defer dir.close(testing.io);
    for (0..max_slots) |key| {
        var label_buf: [16]u8 = undefined;
        var details = test_details;
        details.label = try std.fmt.bufPrint(&label_buf, "slot {d}", .{key});
        const bytes = try testFile(details, test_picture);
        defer testing.allocator.free(bytes);
        put(u64, bytes, 48, save_len);
        reseal(bytes);
        var buf: [16]u8 = undefined;
        const leaf = leafOf(&buf, @intCast(key)).?;
        try f.raw(leaf, bytes);
        var file = try dir.openFile(testing.io, leaf, .{ .mode = .read_write });
        defer file.close(testing.io);
        try file.setLength(testing.io, bytes.len - test_save.len + save_len);
    }

    // `Os` allocates what it reads, so what a list allocates bounds what it read.
    var counted: testing.FailingAllocator = .init(testing.allocator, .{});
    var listing = try f.slots.list(counted.allocator());
    defer listing.deinit();
    try testing.expectEqual(@as(usize, max_slots), listing.entries.len);
    try testing.expect(counted.allocated_bytes < max_slots * 2 * first_read_bytes);
    try testing.expectEqual(@as(?u32, null), listing.freeKey());
    for (listing.entries, 0..) |e, key| {
        try testing.expectEqual(@as(?Problem, null), e.problem);
        try testing.expectEqual(save_len, e.header.save_bytes);
        var label_buf: [16]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&label_buf, "slot {d}", .{key}), e.header.details.label);
    }

    // Nor does a picture.
    counted = .init(testing.allocator, .{});
    var picture = (try f.slots.readPicture(counted.allocator(), 5)).?;
    defer picture.deinit();
    try testing.expectEqualDeep(test_picture, picture.picture);
    try testing.expect(counted.allocated_bytes < 4 * first_read_bytes);
}

test "a header longer than the first read is read again, whole" {
    const gpa = testing.allocator;
    var f = try Fixture.init(.{});
    defer f.deinit();
    var arena: core.Arena = .init(gpa);
    defer arena.deinit();
    const packages = try arena.allocator().alloc(Package, max_packages);
    for (packages, 0..) |*p, i| {
        const name = try std.fmt.allocPrint(arena.allocator(), "mod{d}:content", .{i});
        p.* = .{ .id = .fromString(name), .name = name, .version = @intCast(i) };
    }
    try f.slots.write(1, .{ .packages = packages }, test_picture, test_save);
    var listing = try f.slots.list(gpa);
    defer listing.deinit();
    try testing.expect(listing.entries[0].header.header_size > first_read_bytes);
    try testing.expectEqualDeep(@as([]const Package, packages), listing.entries[0].header.details.packages);
    try f.expectSave(1, test_save);
    var picture = (try f.slots.readPicture(gpa, 1)).?;
    defer picture.deinit();
    try testing.expectEqualDeep(test_picture, picture.picture);
}

test "a slot cut at any length is listed as cut short, and kept" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const good = try testFile(test_details, test_picture);
    defer testing.allocator.free(good);
    const save_at = good.len - test_save.len;

    var len: usize = 0;
    while (len < good.len) : (len += if (len < save_at) 1 else 13) {
        try f.raw("1.fslot", good[0..len]);
        try testing.expectError(error.CutShort, f.slots.read(testing.allocator, 1));
        try testing.expectError(error.CutShort, f.slots.readPicture(testing.allocator, 1));
        try testing.expectEqual(@as(?Problem, .cut_short), try f.problem(1));
    }
    try testing.expectError(error.Unusable, f.slots.write(1, .{}, null, "mine"));
    try testing.expectEqual(@as(?Problem, .cut_short), try f.problem(1));

    // One byte too many disagrees with the header as much as one too few.
    const long = try std.mem.concat(testing.allocator, u8, &.{ good, "!" });
    defer testing.allocator.free(long);
    try f.raw("1.fslot", long);
    try testing.expectEqual(@as(?Problem, .damaged), try f.problem(1));
}

test "no changed header byte is believed, and no changed save is loaded" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const bytes = try testFile(test_details, test_picture);
    defer testing.allocator.free(bytes);
    const header_size = get(u32, bytes, 8);

    for (0..header_size) |i| {
        for ([_]u8{ 0x01, 0x80, 0xff }) |mask| {
            bytes[i] ^= mask;
            defer bytes[i] ^= mask;
            try f.raw("1.fslot", bytes);
            if (f.slots.read(testing.allocator, 1)) |slot| {
                var s = slot;
                s.deinit();
                std.debug.print("header byte {d} ^ 0x{x} was believed\n", .{ i, mask });
                return error.TestUnexpectedResult;
            } else |err| try testing.expect(problemOf(err) != null);
            // The hash of the save is in the header too, so a list already knows.
            try testing.expect(try f.problem(1) != null);
        }
    }

    var i = bytes.len - test_save.len;
    while (i < bytes.len) : (i += 7) {
        bytes[i] ^= 0x10;
        defer bytes[i] ^= 0x10;
        try f.raw("1.fslot", bytes);
        try testing.expectError(error.SaveDamaged, f.slots.read(testing.allocator, 1));
    }
}

test "a save that does not match its hash is listed as damaged once somebody has read it" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const bytes = try testFile(test_details, test_picture);
    defer testing.allocator.free(bytes);
    bytes[bytes.len - 1] ^= 1;
    try f.raw("1.fslot", bytes);

    // A list reads no save, so at first it cannot know.
    try testing.expectEqual(@as(?Problem, null), try f.problem(1));
    try testing.expectError(error.SaveDamaged, f.slots.read(testing.allocator, 1));
    try testing.expectEqual(@as(?Problem, .save_damaged), try f.problem(1));

    // From then on it is kept like any other damaged slot, until the player lets it go.
    try testing.expectError(error.Unusable, f.slots.write(1, .{}, null, "mine"));
    try testing.expectError(error.Unusable, f.slots.rename(1, "New name"));
    const kept = try f.bytesOf("1.fslot");
    defer testing.allocator.free(kept);
    try testing.expectEqualSlices(u8, bytes, kept);

    try f.slots.remove(1);
    try f.slots.write(1, .{}, null, "mine");
    try testing.expectEqual(@as(?Problem, null), try f.problem(1));
    try f.expectSave(1, "mine");
}

test "a well made hostile header is refused by name, before anything of its size is allocated" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const good = try testFile(test_details, test_picture);
    defer testing.allocator.free(good);
    const label_at = fixed_header_size;
    const packages_at = label_at + test_details.label.len + test_details.place.len;

    const Patch = struct { at: usize, bytes: []const u8, want: Problem };
    const huge = "\xff\xff\xff\xff";
    const cases = [_]Patch{
        .{ .at = 0, .bytes = "FPAK", .want = .not_a_slot },
        .{ .at = 4, .bytes = "\x02\x00\x00\x00", .want = .newer_version },
        .{ .at = 4, .bytes = "\x00\x00\x00\x00", .want = .damaged },
        .{ .at = 8, .bytes = "\x10\x00\x00\x00", .want = .damaged },
        .{ .at = 8, .bytes = huge, .want = .too_large },
        .{ .at = 12, .bytes = "\x01\x00\x00\x00", .want = .damaged },
        .{ .at = 48, .bytes = huge ++ huge, .want = .too_large },
        .{ .at = 48, .bytes = "\x00" ** 8, .want = .damaged },
        .{ .at = 48, .bytes = "\x00\x00\x00\x01", .want = .cut_short },
        .{ .at = 56, .bytes = huge, .want = .damaged },
        .{ .at = 60, .bytes = huge, .want = .too_large },
        .{ .at = 64, .bytes = "\x01\x04\x00\x00", .want = .too_large },
        .{ .at = 56, .bytes = "\x00" ** 8, .want = .damaged },
        .{ .at = 68, .bytes = huge, .want = .damaged },
        .{ .at = 68, .bytes = "\x02\x00\x00\x00", .want = .damaged },
        .{ .at = 72, .bytes = huge, .want = .damaged },
        .{ .at = 76, .bytes = huge, .want = .damaged },
        .{ .at = label_at, .bytes = "\x07", .want = .damaged },
        .{ .at = label_at, .bytes = "\xff", .want = .damaged },
        .{ .at = packages_at, .bytes = "\x00", .want = .damaged },
        .{ .at = packages_at + 12, .bytes = "\x04", .want = .damaged },
        .{ .at = packages_at + 16, .bytes = huge, .want = .damaged },
        .{ .at = packages_at + 20, .bytes = "F", .want = .damaged },
    };
    for (cases, 0..) |case, i| {
        const bytes = try testing.allocator.dupe(u8, good);
        defer testing.allocator.free(bytes);
        @memcpy(bytes[case.at..][0..case.bytes.len], case.bytes);
        reseal(bytes);
        try f.raw("1.fslot", bytes);
        var counted: testing.FailingAllocator = .init(testing.allocator, .{});
        var listing = try f.slots.list(counted.allocator());
        defer listing.deinit();
        testing.expectEqual(@as(?Problem, case.want), listing.entries[0].problem) catch |err| {
            std.debug.print("case {d}\n", .{i});
            return err;
        };
        try testing.expect(counted.allocated_bytes < 4 * first_read_bytes);
        try testing.expectEqual(@as(usize, 0), listing.entries[0].header.details.label.len);
    }

    // One package named twice agrees with itself in every other way.
    const twice = [_]Package{ test_packages[0], test_packages[0] };
    const bytes = try testFile(.{ .packages = &twice }, null);
    defer testing.allocator.free(bytes);
    try f.raw("1.fslot", bytes);
    try testing.expectEqual(@as(?Problem, .damaged), try f.problem(1));
}

test "a slot from a later version is listed as that, and never replaced or renamed" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    // Nothing after the version is known to be where version 1 has it.
    const future = "FSLT" ++ "\x02\x00\x00\x00" ++ "whatever a later Foundry writes";
    try f.raw("2.fslot", future);
    try testing.expectEqual(@as(?Problem, .newer_version), try f.problem(2));
    try testing.expectError(error.NewerVersion, f.slots.read(testing.allocator, 2));
    try testing.expectError(error.Unusable, f.slots.write(2, .{}, null, "mine"));
    try testing.expectError(error.Unusable, f.slots.rename(2, "Mine"));
    const kept = try f.bytesOf("2.fslot");
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings(future, kept);
    try testing.expectEqual(@as(usize, 1), try f.files());
}

test "a symlink or a directory with a slot's name is listed, not followed, and its key not offered" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init(.{});
    defer f.deinit();
    const good = try testFile(test_details, null);
    defer testing.allocator.free(good);
    try f.raw("elsewhere.bin", good);
    try f.tmp.dir.symLink(testing.io, "elsewhere.bin", dir_name ++ "/1.fslot", .{});
    try f.os.createDirPathConfined(f.slots.dir, "2.fslot");

    var listing = try f.slots.list(testing.allocator);
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 2), listing.entries.len);
    for (listing.entries) |e| try testing.expectEqual(@as(?Problem, .not_a_file), e.problem);
    try testing.expectEqual(@as(?u32, 3), listing.freeKey());

    for ([_]u32{ 1, 2 }) |key| {
        try testing.expectError(error.NotAFile, f.slots.read(testing.allocator, key));
        try testing.expectError(error.Unusable, f.slots.write(key, .{}, null, "mine"));
    }
    // Removing the link removes the link.
    try f.slots.remove(1);
    const kept = try f.bytesOf("elsewhere.bin");
    defer testing.allocator.free(kept);
    try testing.expectEqualSlices(u8, good, kept);
}

test "a slot this build would not read back is not written" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const mismatched = [_]Package{.{ .id = .fromString("a:b"), .name = "a:c", .version = 1 }};
    const twice = [_]Package{ test_packages[0], test_packages[0] };
    const nameless = [_]Package{.{ .id = .fromString("Not An Id"), .name = "Not An Id", .version = 1 }};
    for ([_]Details{
        .{ .label = "x" ** (max_label_bytes + 1) },
        .{ .label = "two\nlines" },
        .{ .label = "\xff\xfe" },
        .{ .place = "x" ** (max_place_bytes + 1) },
        .{ .packages = &mismatched },
        .{ .packages = &twice },
        .{ .packages = &nameless },
    }) |details| try testing.expectError(error.InvalidDetails, f.slots.write(1, details, null, "s"));
    for ([_]Picture{
        .{ .width = 16, .height = 8, .pixels = &test_pixels },
        .{ .width = 0, .height = 0, .pixels = "" },
        .{ .width = max_picture_side + 1, .height = 1, .pixels = &([_]u8{0} ** ((max_picture_side + 1) * 4)) },
    }) |picture| try testing.expectError(error.InvalidPicture, f.slots.write(1, .{}, picture, "s"));
    try testing.expectError(error.EmptySave, f.slots.write(1, .{}, null, ""));
    const big = try testing.allocator.alloc(u8, max_save_bytes + 1);
    defer testing.allocator.free(big);
    try testing.expectError(error.TooLarge, f.slots.write(1, .{}, null, big));
    try testing.expect(!f.os.exists(f.slots.dir));
}

test "a run that may not write leaves the directory as it found it" {
    var f = try Fixture.init(.{ .persist = false });
    defer f.deinit();
    try testing.expectError(error.ReadOnly, f.slots.write(1, .{}, null, "s"));
    try testing.expectError(error.ReadOnly, f.slots.rename(1, "s"));
    try testing.expectError(error.ReadOnly, f.slots.remove(1));
    try testing.expect(!f.os.exists(f.slots.dir));
}

test "opening the slots removes what a crash left, and never another copy's write in progress" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const young = ".1.fslot.tmp-0123456789abcdef";
    const old = ".2.fslot.tmp-0123456789abcdef";
    try f.raw(young, "half a sl");
    try f.raw(old, "half a sl");
    var file = try f.tmp.dir.openFile(testing.io, dir_name ++ "/" ++ old, .{ .mode = .read_write });
    const then = f.os.wallClockNanos() - 2 * @as(i64, platform.os.abandoned_after_ns);
    try file.setTimestamps(testing.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = then } } });
    file.close(testing.io);

    // A run that may not write removes nothing.
    var reader = try Slots.init(testing.allocator, f.os, f.root, .{ .persist = false });
    reader.deinit();
    try testing.expectEqual(@as(usize, 2), try f.files());
    var writer = try Slots.init(testing.allocator, f.os, f.root, .{});
    writer.deinit();
    try testing.expectEqual(@as(usize, 1), try f.files());
    const kept = try f.bytesOf(young);
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("half a sl", kept);
}

test "a rename changes the label and nothing else" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    const old = try testFile(test_details, test_picture);
    defer testing.allocator.free(old);
    try f.raw("1.fslot", old);
    try f.slots.rename(1, "The top");

    var details = test_details;
    details.label = "The top";
    const want = try testFile(details, test_picture);
    defer testing.allocator.free(want);
    const got = try f.bytesOf("1.fslot");
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, want, got);

    try testing.expectError(error.Absent, f.slots.rename(2, "Nothing"));
    try testing.expectError(error.InvalidDetails, f.slots.rename(1, "a\x00b"));
}

fn replaceOnFullDisk(_: *Os, _: []const u8, _: []const u8, _: []const u8, _: usize) FileError!platform.os.Durability {
    return error.DiskFull;
}

fn replaceBroken(_: *Os, _: []const u8, _: []const u8, _: []const u8, _: usize) FileError!platform.os.Durability {
    return error.IoFailed;
}

test "a full disk or a failed replace is said by name, and the old slot is whole" {
    var f = try Fixture.init(.{});
    defer f.deinit();
    try f.slots.write(1, test_details, test_picture, test_save);

    f.slots.replace = replaceOnFullDisk;
    try testing.expectError(error.DiskFull, f.slots.write(1, .{}, null, "new"));
    f.slots.replace = replaceBroken;
    const ticket = try f.slots.begin(1, .{}, null, "new");
    try testing.expectEqual(Progress{ .failed = error.WriteFailed }, f.slots.poll(ticket));
    try f.expectSave(1, test_save);

    f.slots.replace = Os.replaceFileConfined;
    try f.slots.write(1, .{}, null, "new");
    try f.expectSave(1, "new");
}

test "a folder that may not be written is said by name, and the old slot is whole" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init(.{});
    defer f.deinit();
    const read_only: std.Io.File.Permissions = @enumFromInt(0o555);
    const writable: std.Io.File.Permissions = @enumFromInt(0o755);

    // A root the folder cannot be made in.
    try f.tmp.dir.createDir(testing.io, "locked", read_only);
    const locked = try platform.os.joinPath(testing.allocator, &.{ f.root, "locked" });
    defer testing.allocator.free(locked);
    var elsewhere = try Slots.init(testing.allocator, f.os, locked, .{});
    defer elsewhere.deinit();
    try testing.expectError(error.Unwritable, elsewhere.write(1, .{}, null, "s"));

    // And a folder that is there.
    try f.slots.write(1, test_details, test_picture, test_save);
    try f.tmp.dir.setFilePermissions(testing.io, dir_name, read_only, .{});
    defer f.tmp.dir.setFilePermissions(testing.io, dir_name, writable, .{}) catch {};
    try testing.expectError(error.Unwritable, f.slots.write(1, .{}, null, "new"));
    try testing.expectError(error.Unwritable, f.slots.write(2, .{}, null, "new"));
    try f.expectSave(1, test_save);
    try testing.expectEqual(@as(usize, 1), try f.files());
}

test "a background write copies what it is given, and its slot shows as saving until it is done" {
    var manual = try core.tasks.Manual.init(testing.allocator, 4);
    defer manual.deinit();
    var f = try Fixture.init(.{ .tasks = manual.tasks() });
    defer f.deinit();

    var label = "First".*;
    var save = "the world as it was".*;
    var pixels = test_pixels;
    const ticket = try f.slots.begin(1, .{ .label = &label }, .{ .width = 16, .height = 9, .pixels = &pixels }, &save);
    @memset(&label, 'x');
    @memset(&save, 'x');
    @memset(&pixels, 0);

    try testing.expectEqual(Progress.saving, f.slots.poll(ticket));
    try testing.expect(!f.os.exists(f.slots.dir));
    {
        // No file yet, and the key is taken all the same.
        var listing = try f.slots.list(testing.allocator);
        defer listing.deinit();
        try testing.expect(listing.find(1).?.saving);
        try testing.expectEqual(@as(?u32, 2), listing.freeKey());
    }
    manual.runAll();
    try testing.expectEqual(Progress.done, f.slots.poll(ticket));
    try testing.expectEqual(Progress.unknown, f.slots.poll(ticket));

    var slot = try f.slots.read(testing.allocator, 1);
    defer slot.deinit();
    try testing.expectEqualStrings("First", slot.header.details.label);
    try testing.expectEqualStrings("the world as it was", slot.save);
    try testing.expectEqualSlices(u8, &test_pixels, slot.picture.?.pixels);
    var listing = try f.slots.list(testing.allocator);
    defer listing.deinit();
    try testing.expect(!listing.find(1).?.saving);
}

test "writes to one slot run in order whatever the pool does, and a failure stops none after it" {
    var manual = try core.tasks.Manual.init(testing.allocator, 8);
    defer manual.deinit();
    var f = try Fixture.init(.{ .tasks = manual.tasks() });
    defer f.deinit();

    f.slots.replace = replaceOnFullDisk;
    const first = try f.slots.begin(1, .{}, null, "first");
    f.slots.replace = Os.replaceFileConfined;
    const second = try f.slots.begin(1, .{}, null, "second");
    const third = try f.slots.begin(1, .{}, null, "third");
    const other = try f.slots.begin(2, .{}, null, "other");

    // Only the first of slot 1's is in the pool's hands, so no order of running is wrong.
    try testing.expectEqual(@as(u32, 2), manual.pending());
    manual.runLast();
    try testing.expectEqual(Progress.done, f.slots.poll(other));
    try testing.expectEqual(Progress.saving, f.slots.poll(third));
    manual.runLast();
    try testing.expectEqual(Progress{ .failed = error.DiskFull }, f.slots.poll(first));
    manual.runLast();
    try testing.expectEqual(Progress.done, f.slots.poll(second));
    try testing.expectEqual(Progress.saving, f.slots.poll(third));
    manual.runLast();
    try testing.expectEqual(Progress.done, f.slots.poll(third));
    try f.expectSave(1, "third");
}

test "a full pool is tried again, and too many writes at once are refused" {
    var manual = try core.tasks.Manual.init(testing.allocator, 1);
    defer manual.deinit();
    var f = try Fixture.init(.{ .tasks = manual.tasks() });
    defer f.deinit();

    var tickets: [max_writes]Ticket = undefined;
    for (&tickets, 0..) |*t, i| t.* = try f.slots.begin(@intCast(i), .{}, null, "s");
    try testing.expectEqual(@as(u32, 1), manual.pending());
    try testing.expectError(error.Busy, f.slots.begin(9, .{}, null, "s"));
    for (tickets) |_| {
        manual.runNext();
        f.slots.update();
    }
    // Nobody asked after them, and new writes still find room.
    const late = try f.slots.begin(9, .{}, null, "s");
    try testing.expectEqual(Progress.unknown, f.slots.poll(tickets[0]));
    try testing.expectEqual(Progress.done, f.slots.poll(tickets[1]));
    try testing.expectEqual(Progress.saving, f.slots.poll(late));
}

test "a finished write is seen past one the pool has no room for" {
    var manual = try core.tasks.Manual.init(testing.allocator, 2);
    defer manual.deinit();
    var f = try Fixture.init(.{ .tasks = manual.tasks() });
    defer f.deinit();
    _ = try f.slots.begin(1, .{}, null, "one");
    _ = try f.slots.begin(1, .{}, null, "two");
    const other = try f.slots.begin(2, .{}, null, "other");
    manual.runAll();

    // Somebody else's work takes all the room before slot 1's second write can start.
    const Idle = struct {
        fn call(_: *anyopaque) void {}
    };
    var done: [2]core.tasks.Done = @splat(.{});
    for (&done) |*d| try manual.tasks().start(.{ .context = d, .call = Idle.call }, d);
    defer manual.runAll();
    try testing.expectEqual(Progress.done, f.slots.poll(other));
    try testing.expect(f.slots.isSaving(1));
}

test "reading, renaming and removing wait for the write before them" {
    var manual = try core.tasks.Manual.init(testing.allocator, 8);
    defer manual.deinit();
    var f = try Fixture.init(.{ .tasks = manual.tasks() });
    defer f.deinit();
    _ = try f.slots.begin(1, .{}, null, "one");
    _ = try f.slots.begin(1, .{}, null, "two");
    _ = try f.slots.begin(2, .{}, null, "other");
    try f.expectSave(1, "two");
    // Slot 2's own write was nobody's business.
    try testing.expectEqual(@as(u32, 1), manual.pending());

    _ = try f.slots.begin(1, .{}, null, "three");
    try f.slots.rename(1, "Three");
    try f.expectSave(1, "three");

    _ = try f.slots.begin(1, .{}, null, "four");
    try f.slots.remove(1);
    try testing.expectError(error.Absent, f.slots.read(testing.allocator, 1));
    try testing.expect(f.slots.isSaving(2));
}

test "shutdown finishes what was begun, started or not" {
    var manual = try core.tasks.Manual.init(testing.allocator, 1);
    defer manual.deinit();
    var f = try Fixture.init(.{ .tasks = manual.tasks() });
    defer f.closeRest();
    _ = try f.slots.begin(1, .{}, null, "one");
    _ = try f.slots.begin(1, .{}, null, "two");
    _ = try f.slots.begin(2, .{}, null, "other");
    f.slots.deinit();
    try testing.expectEqual(@as(u32, 0), manual.pending());

    var again = try Slots.init(testing.allocator, f.os, f.root, .{});
    defer again.deinit();
    for ([_]u32{ 1, 2 }, [_][]const u8{ "two", "other" }) |key, want| {
        var slot = try again.read(testing.allocator, key);
        defer slot.deinit();
        try testing.expectEqualStrings(want, slot.save);
    }
}

test "real threads write in order, and shutdown waits for one in flight" {
    const gpa = testing.allocator;
    var f = try Fixture.init(.{});
    defer f.deinit();
    const pool = try f.os.startBackground(gpa, .{ .count = 2 });
    defer pool.deinit();

    const save = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(save);
    for (0..3) |round| {
        var slots = try Slots.init(gpa, f.os, f.root, .{ .tasks = pool.tasks() });
        for (0..max_writes) |i| {
            @memset(save, @intCast(round * max_writes + i));
            _ = try slots.begin(@intCast(1 + i % 2), .{ .ticks_played = i }, null, save);
        }
        slots.deinit();
        for ([_]u32{ 1, 2 }, [_]usize{ max_writes - 2, max_writes - 1 }) |key, last| {
            var slot = try f.slots.read(gpa, key);
            defer slot.deinit();
            try testing.expectEqual(@as(u64, last), slot.header.details.ticks_played);
            try testing.expect(std.mem.allEqual(u8, slot.save, @intCast(round * max_writes + last)));
        }
    }
    try testing.expectEqual(@as(usize, 2), try f.files());
}

test "two copies of the game writing one slot at once leave one of them, whole" {
    const gpa = testing.allocator;
    var f = try Fixture.init(.{});
    defer f.deinit();
    // Each copy has its own `Os` and its own pool, as two processes do.
    const os = [2]*Os{ try Os.init(gpa, .{}), try Os.init(gpa, .{}) };
    defer for (os) |o| o.deinit();
    const pools = [2]*platform.Background{ try os[0].startBackground(gpa, .{ .count = 1 }), try os[1].startBackground(gpa, .{ .count = 1 }) };
    defer for (pools) |p| p.deinit();
    var copies: [2]Slots = undefined;
    for (&copies, os, pools) |*c, o, p| c.* = try Slots.init(gpa, o, f.root, .{ .tasks = p.tasks() });
    defer for (&copies) |*c| c.deinit();

    const saves = [2][]const u8{ "a" ** 40_000, "b" ** 70_000 };
    for (0..12) |_| {
        var tickets: [2]Ticket = undefined;
        for (&copies, &tickets, saves, 0..) |*c, *t, save, i| t.* = try c.begin(1, .{ .ticks_played = i }, null, save);
        for (&copies, tickets) |*c, t| {
            c.finishWrites();
            try testing.expectEqual(Progress.done, c.poll(t));
        }
        var slot = try f.slots.read(gpa, 1);
        defer slot.deinit();
        try testing.expectEqualStrings(saves[@intCast(slot.header.details.ticks_played)], slot.save);
    }
    try testing.expectEqual(@as(usize, 1), try f.files());
}
