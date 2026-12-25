//! Operating-system services: filesystem, base directories, dynamic libraries and the
//! wall clock.
//!
//! ## Why this is separate from `Platform`
//!
//! `Platform` is what differs between *windowing* backends — windows, events, input,
//! the monotonic clock, the native surface. `Os` is what does not. A hand-written
//! Cocoa backend and a hand-written Win32 backend would share this file byte for byte,
//! so putting it behind the backend seam would only duplicate it, and would force the
//! null backend (§9) to carry a fake filesystem it has no use for. Splitting them
//! keeps the conformance interface focused on what genuinely varies.
//!
//! ## Why `std.Io` stops here
//!
//! Zig 0.16 makes I/O an explicit capability: every filesystem call takes an `Io`, and
//! `std.fs` is a deprecation shim over `std.Io.Dir`. `Os` owns one `std.Io.Threaded`
//! and never lets it out. No `std` type appears in any Foundry interface, so when that
//! API moves again — and in a pre-1.0 language it will — this file changes and nothing
//! else does. That is the same containment ADR-0001 asks of `core`, applied to the
//! module that exists to own OS specifics.
//!
//! ## Why the environment is passed in
//!
//! Zig 0.16 removed ambient environment access outright: `std.posix.getenv`,
//! `std.os.environ` and `std.process.getEnvVarOwned` are all gone, and the process
//! entry point receives the environment instead. That suits Foundry — configuration
//! read from the air is exactly the sort of hidden input I9 objects to — so `Os` takes
//! the variables it is allowed to see and reads nothing else.
//!
//! **Mounts, overlays, package layering and override resolution are NOT here.** They
//! belong to `data` and `asset`: they are content policy, not OS access, and I3
//! requires the base game to load through the same path a mod does. Putting that logic
//! here would make it OS-shaped instead of content-shaped, and would be the beginning
//! of a privileged loading path.
//!
//! Design: `docs/design/platform-interface.md` §5, §6, §7.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const library = @import("library.zig");
const workers_mod = @import("workers.zig");
const background_mod = @import("background.zig");

const Allocator = std.mem.Allocator;
const log = core.log.scoped(.platform);

pub const Library = library.Library;
pub const LibraryError = library.LibraryError;

pub const InitError = error{
    OutOfMemory,
    /// `Options.app_name` is not one ordinary directory name. It becomes a component of a
    /// path in the user's own data directory, so it is checked once here rather than
    /// trusted at every place that builds one (`distribution.md` §4).
    InvalidAppName,
};

/// Errors from filesystem access.
///
/// Deliberately narrow: `std`'s open and read error sets carry several dozen members
/// between them, and propagating those upward would make every caller in the engine
/// handle conditions it cannot distinguish or act on. Anything without a distinct
/// remedy collapses into `IoFailed` and is logged where it happens.
pub const FileError = error{
    FileNotFound,
    AccessDenied,
    /// The path names a directory where a file was wanted, or the reverse.
    WrongFileKind,
    /// Malformed, too long, or (for untrusted callers) escaping its root.
    InvalidPath,
    /// The file is larger than the caller said it was willing to read.
    FileTooLarge,
    /// Something already has that name. Its own member rather than `AccessDenied`, because
    /// for an exclusive create it is not a problem: it is the answer the caller asked the
    /// question to get, and it is not logged.
    AlreadyExists,
    /// The volume, or the user's share of it, is full. Its own member because the remedy is
    /// the player's and nobody else's: "free some space" can be said, "it failed" cannot be
    /// acted on.
    DiskFull,
    OutOfMemory,
    /// Anything else the OS reported. Logged at the site with the underlying cause.
    IoFailed,
};

/// Errors from resolving a well-known directory.
pub const PathError = error{
    /// The location cannot be determined — usually a missing environment variable,
    /// which is a legitimate state (a stripped container, a service account) rather
    /// than a bug to assert on.
    PathUnavailable,
    OutOfMemory,
    IoFailed,
};

pub const FileKind = enum { file, directory, other };

/// Whether a file being written is a program.
///
/// Two values rather than a permission number, because the only thing above this layer has
/// an opinion about is that one file: a release stages a program the operating system will
/// be asked to run, and a program written as ordinary data does not run
/// (`distribution.md` §8). Everything finer — owners, groups, read-only — belongs to
/// whoever installs the file, not to whoever wrote it.
pub const FileMode = enum {
    regular,
    executable,

    /// Whether this system has an executable bit at all. False on Windows, which decides by
    /// extension, and where asking for one is not an error but is not a change either.
    pub const has_bit = std.Io.File.Permissions.has_executable_bit;

    fn permissions(self: FileMode) std.Io.File.Permissions {
        return switch (self) {
            .regular => .default_file,
            .executable => .executable_file,
        };
    }
};

pub const FileInfo = struct {
    size: u64,
    kind: FileKind,
    /// Whether the system would let anyone execute this file.
    ///
    /// Always false where there is no such bit — Windows decides by extension — so a
    /// caller that copies it is copying "nothing to preserve" rather than a wrong answer.
    executable: bool = false,
    /// Modification time in nanoseconds since the Unix epoch.
    ///
    /// Wall-clock, and therefore not monotonic: it can move backwards when a clock is
    /// corrected or a file is copied. Fine for "did this change?" in hot reload (M2+),
    /// wrong for measuring anything.
    modified_ns: i64,
};

/// Bytes and metadata obtained from the same opened file.
///
/// Keeping these together matters for confined package reads: checking one path and then
/// opening it again would leave a race in which a symlink could replace the checked object.
pub const FileRead = struct {
    bytes: []u8,
    info: FileInfo,
};

/// A file being written a piece at a time, opened confined and owned by its caller.
///
/// **Created exclusively, never opened**, which is what makes it safe in a directory a
/// player can reach: an exclusive create fails on an existing name whatever that name is, so
/// a symlink planted there is refused rather than followed, and two processes cannot end up
/// holding the same file (`distribution.md` §10).
///
/// The counterpart of `replaceFileConfined` for output that arrives over a session rather
/// than all at once. There is no atomicity here and there cannot be: a log's value is that
/// the lines written before a crash survive it.
pub const AppendFile = struct {
    file: std.Io.File,
    the_io: std.Io,
    /// Bytes written through this handle. The caller's own cap is applied to it — this
    /// enforces none, because how large a log may be is not the filesystem's opinion.
    written: u64 = 0,

    pub fn append(self: *AppendFile, bytes: []const u8) FileError!void {
        self.file.writeStreamingAll(self.the_io, bytes) catch |err|
            return mapFileError(err, "append to", "an open file");
        self.written += bytes.len;
    }

    /// Pushes what has been written to the device. Called at the boundaries worth paying
    /// for — a session's start and its end — and not once a frame.
    pub fn sync(self: *AppendFile) FileError!void {
        self.file.sync(self.the_io) catch |err| return mapFileError(err, "sync", "an open file");
    }

    pub fn close(self: *AppendFile) void {
        self.file.close(self.the_io);
        self.* = undefined;
    }
};

/// Whether a completed replacement is known to have reached the disk.
///
/// Two outcomes rather than one, because the second is not a failure and must not be
/// reported as one: by the time it can happen the destination already names the new
/// bytes, and there is nothing left to roll back. Only a power loss in the window that
/// follows can still show the old file.
pub const Durability = enum {
    /// The bytes and the directory entry naming them were both flushed.
    durable,
    /// The new bytes are in place and readable; the entry naming them was not confirmed
    /// flushed. Some systems do not permit flushing a directory at all — Windows among
    /// them — so this is the ordinary answer there rather than a sign of trouble.
    entry_unflushed,
};

pub const DirEntry = struct {
    name: []const u8,
    kind: FileKind,
};

/// The result of listing a directory. Owns its entries; free with `deinit`.
pub const DirListing = struct {
    entries: []const DirEntry,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *DirListing) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// One environment variable, as supplied by whoever owns `main`.
pub const EnvVar = struct {
    name: []const u8,
    value: []const u8,
};

pub const Options = struct {
    /// The variables `Os` is permitted to see. Borrowed: they must outlive the `Os`.
    /// An empty list is valid and simply makes the environment-derived directories
    /// return `error.PathUnavailable`.
    env: []const EnvVar = &.{},
    /// Directory name for user data, under the OS's per-user location. A name mods
    /// and users will see on disk, so it is chosen once and not changed casually.
    /// Must satisfy `isValidAppName`.
    app_name: []const u8 = "foundry",
};

/// The decoration `Os.tempName` wraps a destination name in: a leading dot, `.tmp-`, and
/// sixteen hex digits.
const temp_marker = ".tmp-";
const temp_digits = 16;
const temp_decoration = 1 + temp_marker.len + temp_digits;

/// The one place a temporary's name is spelled. `isTempName` asks it too, so what a sweep
/// removes cannot drift from what a replacement makes.
fn formatTempName(buf: []u8, leaf: []const u8, stamp: u64) error{NoSpaceLeft}![]const u8 {
    return std.fmt.bufPrint(buf, ".{s}" ++ temp_marker ++ "{x:0>16}", .{ leaf, stamp });
}

/// Whether `name` is exactly one `formatTempName` makes: taken apart, built again, and the
/// same.
fn isTempName(name: []const u8) bool {
    if (name.len <= temp_decoration or name.len > temp_name_max) return false;
    const stamp = std.fmt.parseInt(u64, name[name.len - temp_digits ..], 16) catch return false;
    const leaf = name[1 .. name.len - temp_marker.len - temp_digits];
    var buf: [temp_name_max]u8 = undefined;
    const again = formatTempName(&buf, leaf, stamp) catch return false;
    return std.mem.eql(u8, name, again);
}

/// How old a temporary must be before `sweepTemporaries`' callers take it for one a crash
/// left. A replacement lives for milliseconds, so a day is far past any that is still
/// running, and past most clocks being wrong.
pub const abandoned_after_ns: u64 = 24 * std.time.ns_per_hour;

/// What one sweep may do: names looked at, and files removed. Whatever is left waits for the
/// next.
const sweep_max_looked = 4096;
const sweep_max_removed = 64;

/// Effectively every filesystem in use limits one path component to 255 bytes, and a
/// replacement that cannot name its own temporary file has to say so rather than build a
/// name the OS will refuse.
const temp_name_max = 255;

/// The longest destination name `Os.replaceFileConfined` can build a temporary sibling
/// for. Public because a caller that chooses its own file names needs to be able to refuse
/// one it could never replace, rather than discovering that on the first save.
pub const max_replaceable_name = temp_name_max - temp_decoration;

/// How many names a replacement tries before giving up. Exclusive creation can only lose
/// to a name that already exists, and the counter guarantees a different one next time, so
/// reaching the end of this means something other than a collision is wrong.
const temp_name_attempts = 8;

pub const Os = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    env: []const EnvVar,
    app_name: []const u8,
    /// Distinguishes the temporary files this process's replacements create. Neither
    /// randomness nor security: exclusive creation is what makes a name ours, and this
    /// only has to stop two replacements in one process from choosing the same one.
    /// Atomic because a background task replaces files too (`app.saves`).
    temp_sequence: std.atomic.Value(u64) = .init(0),

    /// Heap-allocated because `std.Io.Threaded` publishes its own address inside the
    /// `Io` it hands out; an `Os` that moved after init would leave that dangling.
    /// One allocation for the lifetime of the process is a fair price for making the
    /// hazard structurally impossible.
    pub fn init(gpa: Allocator, options: Options) InitError!*Os {
        if (!isValidAppName(options.app_name)) return error.InvalidAppName;
        const self = try gpa.create(Os);
        self.* = .{
            .gpa = gpa,
            // The environment is deliberately not handed to `std`: Foundry answers
            // environment questions from `options.env` and nothing else.
            .threaded = .init(gpa, .{}),
            .env = options.env,
            .app_name = options.app_name,
        };
        return self;
    }

    pub fn deinit(self: *Os) void {
        const gpa = self.gpa;
        self.threaded.deinit();
        gpa.destroy(self);
    }

    fn io(self: *Os) std.Io {
        return self.threaded.io();
    }

    /// Starts a worker pool that waits on this `Os`'s I/O instance.
    ///
    /// **Here rather than in `workers.zig`**, so the `Io` still never leaves `platform`: the pool
    /// is handed it by the one object that owns it. Stop the pool before this `Os` is torn down
    /// (`jobs-and-threading.md` §4).
    pub fn startWorkers(
        self: *Os,
        gpa: Allocator,
        options: workers_mod.Options,
    ) Allocator.Error!*workers_mod.Workers {
        return workers_mod.Workers.init(gpa, self.io(), options);
    }

    /// Starts the background pool, on this `Os`'s `Io`, which still never leaves this module
    /// (`docs/design/background.md` §4). A background task may call `readFileConfined`,
    /// `readFilePrefixConfined`, `statFileConfined`, `replaceFileConfined` and `createDirPath`,
    /// and nothing else here: they keep no state between calls but the `Io`, which is safe to
    /// share, and a counter for temporary names, which is atomic.
    pub fn startBackground(
        self: *Os,
        gpa: Allocator,
        options: background_mod.Options,
    ) Allocator.Error!*background_mod.Background {
        return background_mod.Background.init(gpa, self.io(), options);
    }

    // -- environment ---------------------------------------------------------------

    pub fn envVar(self: *Os, name: []const u8) ?[]const u8 {
        for (self.env) |v| {
            if (std.mem.eql(u8, v.name, name)) return v.value;
        }
        return null;
    }

    // -- wall clock ----------------------------------------------------------------

    /// Nanoseconds since the Unix epoch.
    ///
    /// **Never for simulation.** It jumps when the system clock is corrected, when NTP
    /// steps it, and across daylight-saving boundaries; I9 forbids simulation reading
    /// it at all. Logs need timestamps and saves need dates — that is what this is for.
    ///
    /// It returns a plain integer rather than a `core.time.Instant` on purpose: the
    /// two are not interchangeable, and the type system is a better guard against
    /// mixing them than a naming convention would be. Monotonic time comes from
    /// `Platform.now`.
    pub fn wallClockNanos(self: *Os) i64 {
        const ts = std.Io.Clock.real.now(self.io());
        return std.math.cast(i64, ts.nanoseconds) orelse std.math.maxInt(i64);
    }

    /// Nanoseconds of real elapsed time since an arbitrary origin, never moving backwards.
    ///
    /// **For deadlines that are not simulation**, and only those. `Platform.now` is the
    /// frame clock, and under the null backend it is synthetic by design; a headless host
    /// still owes a network service real elapsed time, because a peer on the other end of
    /// a socket is not synthetic (`networking.md`, Step 6). Like the wall clock, it is a
    /// plain integer rather than an `Instant`, so it cannot reach simulation by accident.
    pub fn monotonicNanos(self: *Os) u64 {
        const ts = std.Io.Clock.awake.now(self.io());
        return std.math.cast(u64, ts.nanoseconds) orelse std.math.maxInt(u64);
    }

    /// Yields the thread for approximately `duration`.
    ///
    /// Real time, necessarily: sleeping against a synthetic clock would not sleep. It
    /// lives here rather than on `Platform` for that reason — it is an OS service like
    /// the filesystem, not something a windowing backend varies.
    ///
    /// Approximate by nature. The OS guarantees *at least* this long, and schedulers
    /// routinely overshoot by a millisecond or more, so nothing whose correctness
    /// depends on the duration may use it. The fixed timestep exists precisely so that
    /// simulation does not care how long a frame actually took.
    pub fn sleep(self: *Os, duration: core.time.Duration) void {
        if (duration.ns <= 0) return;
        std.Io.sleep(
            self.io(),
            .fromNanoseconds(duration.ns),
            .awake,
        ) catch |err| {
            log.debug("sleep interrupted: {t}", .{err});
        };
    }

    // -- filesystem ----------------------------------------------------------------

    /// Reads a whole file. The caller owns the returned bytes.
    ///
    /// `max_bytes` is required rather than optional: every caller knows roughly how
    /// big the thing it is reading should be, and a content package naming a
    /// hundred-gigabyte file should fail with `FileTooLarge` rather than exhaust
    /// memory. Untrusted input is bounded at the boundary, not after it.
    pub fn readFile(self: *Os, gpa: Allocator, path: []const u8, max_bytes: usize) FileError![]u8 {
        const the_io = self.io();
        var file = (if (isAbsolute(path))
            std.Io.Dir.openFileAbsolute(the_io, path, .{ .allow_directory = true })
        else
            std.Io.Dir.cwd().openFile(the_io, path, .{ .allow_directory = true })) catch |err|
            return mapFileError(err, "open", path);
        defer file.close(the_io);

        const st = file.stat(the_io) catch |err| return mapFileError(err, "stat", path);
        if (st.kind != .file) return error.WrongFileKind;
        if (st.size > max_bytes) return error.FileTooLarge;

        // The stat is classification, not the bound: the file can grow after it. Keep the
        // limit on the read so no change between those operations can exceed the caller's cap.
        var reader = file.reader(the_io, &.{});
        return reader.interface.allocRemaining(gpa, .limited(max_bytes)) catch |err|
            return mapFileError(err, "read", path);
    }

    /// Reads one package-relative file without following a symlink or reparse point below
    /// `root`. The root itself is a host-supplied capability and may be a symlink; every
    /// component selected by untrusted package content is opened relative to an already-open
    /// directory handle with following disabled.
    ///
    /// This deliberately rejects symlinks rather than resolving and comparing paths. The
    /// latter is a check-then-open race; handle-relative traversal validates the object that
    /// is actually read. `info` describes that same opened object.
    pub fn readFileConfined(
        self: *Os,
        gpa: Allocator,
        root: []const u8,
        relative: []const u8,
        max_bytes: usize,
    ) FileError!FileRead {
        const the_io = self.io();
        var file = try self.openFileConfined(root, relative);
        defer file.close(the_io);

        const st = file.stat(the_io) catch |err| return mapConfinedError(err, "stat", relative);
        if (st.kind != .file) return error.WrongFileKind;
        if (st.size > max_bytes) return error.FileTooLarge;

        var reader = file.reader(the_io, &.{});
        const bytes = reader.interface.allocRemaining(gpa, .limited(max_bytes)) catch |err|
            return mapConfinedError(err, "read", relative);
        return .{ .bytes = bytes, .info = infoFromStat(st) };
    }

    /// The first `max_bytes` of a confined file, or all of a shorter one, under the same
    /// no-symlink rules as `readFileConfined`.
    ///
    /// For a format that says at its front what the rest is, so a list of large files costs a
    /// list of small reads. A longer file is the ordinary case and not an error: `info.size`
    /// is the whole file's, from the same open object, so a caller can tell that a file was
    /// cut short without reading to its end. Nothing past the prefix is read, and nothing
    /// larger than it is allocated.
    pub fn readFilePrefixConfined(
        self: *Os,
        gpa: Allocator,
        root: []const u8,
        relative: []const u8,
        max_bytes: usize,
    ) FileError!FileRead {
        const the_io = self.io();
        var file = try self.openFileConfined(root, relative);
        defer file.close(the_io);

        const st = file.stat(the_io) catch |err| return mapConfinedError(err, "stat", relative);
        if (st.kind != .file) return error.WrongFileKind;

        const buffer = try gpa.alloc(u8, @intCast(@min(st.size, max_bytes)));
        errdefer gpa.free(buffer);
        var reader = file.reader(the_io, &.{});
        const len = reader.interface.readSliceShort(buffer) catch |err|
            return mapConfinedError(err, "read", relative);
        // Shorter than the stat said: the file shrank in between. What was read is returned,
        // and it disagrees with `info.size`, which is the caller's sign.
        const bytes = if (len == buffer.len) buffer else try gpa.realloc(buffer, len);
        return .{ .bytes = bytes, .info = infoFromStat(st) };
    }

    /// Metadata for a confined file. This opens the object under the same no-symlink rules
    /// as `readFileConfined`; it is suitable for change detection, not as authorization for
    /// a later ordinary path open.
    pub fn statFileConfined(self: *Os, root: []const u8, relative: []const u8) FileError!FileInfo {
        const the_io = self.io();
        var file = try self.openFileConfined(root, relative);
        defer file.close(the_io);
        const st = file.stat(the_io) catch |err| return mapConfinedError(err, "stat", relative);
        if (st.kind != .file) return error.WrongFileKind;
        return infoFromStat(st);
    }

    /// The directory holding a confined path's last component, and that component.
    ///
    /// The caller closes `dir`. Split out because reading a confined file and replacing
    /// one need the same walk and must not disagree about it: a second implementation of
    /// "open every component without following a link" is a second place for the rule to
    /// be almost right.
    const ConfinedParent = struct {
        dir: std.Io.Dir,
        /// Borrowed from the caller's `relative`.
        leaf: []const u8,
    };

    fn openParentConfined(self: *Os, root: []const u8, relative: []const u8) FileError!ConfinedParent {
        if (!isSafeRelativePath(relative)) return error.InvalidPath;

        var component_count: usize = 0;
        var leaf: []const u8 = &.{};
        var count_it = std.mem.splitScalar(u8, relative, '/');
        while (count_it.next()) |component| {
            if (component.len == 0 or std.mem.eql(u8, component, ".")) continue;
            component_count += 1;
            leaf = component;
        }
        if (component_count == 0) return error.InvalidPath;

        const the_io = self.io();
        var current = (if (isAbsolute(root))
            std.Io.Dir.openDirAbsolute(the_io, root, .{})
        else
            std.Io.Dir.cwd().openDir(the_io, root, .{})) catch |err|
            return mapConfinedError(err, "open root for", relative);
        errdefer current.close(the_io);

        var component_index: usize = 0;
        var it = std.mem.splitScalar(u8, relative, '/');
        while (it.next()) |component| {
            if (component.len == 0 or std.mem.eql(u8, component, ".")) continue;
            component_index += 1;
            if (component_index == component_count) break;

            const next = current.openDir(the_io, component, .{
                .follow_symlinks = false,
            }) catch |err| return mapConfinedError(err, "open", relative);
            current.close(the_io);
            current = next;
        }
        return .{ .dir = current, .leaf = leaf };
    }

    fn openFileConfined(self: *Os, root: []const u8, relative: []const u8) FileError!std.Io.File {
        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);

        var file = parent.dir.openFile(the_io, parent.leaf, .{
            .allow_directory = false,
            .follow_symlinks = false,
            .resolve_beneath = true,
        }) catch |err| return mapConfinedError(err, "open", relative);
        // Zig 0.16.0 opens a file it must not follow for asynchronous I/O on Windows yet labels
        // the handle blocking, and `std` chooses how to wait for a read from that label, so the
        // first read reached `unreachable`. Correct the label to what `File.Flags` documents
        // for such a handle; remove this when a toolchain upgrade labels it itself.
        if (builtin.os.tag == .windows) file.flags.nonblocking = true;
        return file;
    }

    /// Writes a whole file, replacing anything already there.
    pub fn writeFile(self: *Os, path: []const u8, bytes: []const u8) FileError!void {
        return self.writeFileMode(path, bytes, .regular);
    }

    /// Writes a whole file that the system will be asked to execute.
    ///
    /// Separate from `writeFile` rather than a default argument, because "this file is a
    /// program" is a decision a caller makes deliberately and exactly once per file.
    pub fn writeFileMode(self: *Os, path: []const u8, bytes: []const u8, mode: FileMode) FileError!void {
        const the_io = self.io();
        const flags: std.Io.Dir.CreateFileOptions = .{ .permissions = mode.permissions() };
        if (isAbsolute(path)) {
            var file = std.Io.Dir.createFileAbsolute(the_io, path, flags) catch |err|
                return mapFileError(err, "create", path);
            defer file.close(the_io);
            var buffer: [4096]u8 = undefined;
            var writer = file.writer(the_io, &buffer);
            writer.interface.writeAll(bytes) catch |err| return mapFileError(err, "write", path);
            writer.interface.flush() catch |err| return mapFileError(err, "flush", path);
            return;
        }
        std.Io.Dir.cwd().writeFile(the_io, .{ .sub_path = path, .data = bytes, .flags = flags }) catch |err|
            return mapFileError(err, "write", path);
    }

    /// Replaces one confined file with `bytes`, without the destination ever naming a
    /// partly written file.
    ///
    /// The counterpart of `readFileConfined`, and confined for the same reason: `root` is
    /// a capability the host supplies, every component below it is opened with following
    /// disabled, and nothing the caller passes can name a file outside it. `relative`'s
    /// last component is the destination, and it is replaced as a *leaf* — a symlink
    /// sitting there is overwritten, never followed to whatever it points at.
    ///
    /// The order is what makes it safe. A temporary sibling is created exclusively, the
    /// bytes are written and flushed to the device, and only then does one rename put the
    /// new file where the old one was. Nothing truncates the destination, so every failure
    /// before the rename leaves the previous file exactly as it was, and every failure
    /// after it has already succeeded. The temporary file is removed on any failure — that
    /// one and no other, since a name this call did not create is not this call's to
    /// delete.
    ///
    /// `max_bytes` is checked before anything is opened: a caller that cannot say how big
    /// its own file should be has no business replacing one.
    pub fn replaceFileConfined(
        self: *Os,
        root: []const u8,
        relative: []const u8,
        bytes: []const u8,
        max_bytes: usize,
    ) FileError!Durability {
        if (bytes.len > max_bytes) return error.FileTooLarge;

        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);

        var name_buf: [temp_name_max]u8 = undefined;
        var temp_name: []const u8 = undefined;
        var file: std.Io.File = undefined;
        var created = false;
        var attempt: u32 = 0;
        while (attempt < temp_name_attempts) : (attempt += 1) {
            temp_name = try self.tempName(&name_buf, parent.leaf);
            file = parent.dir.createFile(the_io, temp_name, .{
                .truncate = false,
                // Exclusive creation is the whole of the claim to this name, and it is
                // also why the temporary file needs no symlink check of its own: a name
                // already taken by anything, a dangling link included, fails here.
                .exclusive = true,
                .resolve_beneath = true,
            }) catch |err| switch (err) {
                error.PathAlreadyExists => continue,
                else => return mapConfinedError(err, "create a temporary file beside", relative),
            };
            created = true;
            break;
        }
        if (!created) {
            log.warn("could not find an unused temporary name beside '{s}'", .{relative});
            return error.IoFailed;
        }

        self.writeSynced(file, bytes, relative) catch |err| {
            parent.dir.deleteFile(the_io, temp_name) catch {};
            return err;
        };

        std.Io.Dir.rename(parent.dir, temp_name, parent.dir, parent.leaf, the_io) catch |err| {
            parent.dir.deleteFile(the_io, temp_name) catch {};
            return mapConfinedError(err, "replace", relative);
        };

        // The destination now names the new bytes. Flushing the directory is what makes
        // that survive a power loss, and it is reported rather than retried: the
        // replacement has happened, so a failure here is a weaker guarantee and not a
        // failed write. Systems that do not allow flushing a directory land here too.
        return flushDir(parent.dir, the_io);
    }

    /// Publishes one new confined file atomically, and refuses when anything already has
    /// the destination name.
    ///
    /// This is deliberately separate from `replaceFileConfined`: a new authoring document
    /// must not turn a stale view of an absent file into an overwrite of a file another
    /// editor just created. The bytes are written and synced under an exclusive temporary
    /// sibling first, then a non-replacing rename (or an atomic hard link on filesystems
    /// without that rename operation) makes the complete file visible in one step.
    pub fn createFileConfined(
        self: *Os,
        root: []const u8,
        relative: []const u8,
        bytes: []const u8,
        max_bytes: usize,
    ) FileError!Durability {
        if (bytes.len > max_bytes) return error.FileTooLarge;

        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);

        var name_buf: [temp_name_max]u8 = undefined;
        var temp_name: []const u8 = undefined;
        var file: std.Io.File = undefined;
        var created = false;
        var attempt: u32 = 0;
        while (attempt < temp_name_attempts) : (attempt += 1) {
            temp_name = try self.tempName(&name_buf, parent.leaf);
            file = parent.dir.createFile(the_io, temp_name, .{
                .truncate = false,
                .exclusive = true,
                .resolve_beneath = true,
            }) catch |err| switch (err) {
                error.PathAlreadyExists => continue,
                else => return mapConfinedError(err, "create a temporary file beside", relative),
            };
            created = true;
            break;
        }
        if (!created) {
            log.warn("could not find an unused temporary name beside '{s}'", .{relative});
            return error.IoFailed;
        }

        self.writeSynced(file, bytes, relative) catch |err| {
            parent.dir.deleteFile(the_io, temp_name) catch {};
            return err;
        };

        parent.dir.renamePreserve(temp_name, parent.dir, parent.leaf, the_io) catch |rename_err| switch (rename_err) {
            error.PathAlreadyExists => {
                parent.dir.deleteFile(the_io, temp_name) catch {};
                return error.AlreadyExists;
            },
            error.OperationUnsupported => {
                // A hard link has the same create-if-absent property and is atomic. Both
                // names are in one directory, so it cannot cross a filesystem boundary.
                parent.dir.hardLink(temp_name, parent.dir, parent.leaf, the_io, .{}) catch |link_err| {
                    parent.dir.deleteFile(the_io, temp_name) catch {};
                    return switch (link_err) {
                        error.PathAlreadyExists => error.AlreadyExists,
                        else => mapConfinedError(link_err, "publish", relative),
                    };
                };
                // Publication has happened and cannot honestly be reported as a failed
                // save. A failed unlink leaves one hidden hard-link sibling to recover,
                // but the destination already names the complete synced bytes.
                parent.dir.deleteFile(the_io, temp_name) catch |delete_err|
                    log.warn("published '{s}', but could not remove its temporary sibling: {t}", .{ relative, delete_err });
            },
            else => {
                parent.dir.deleteFile(the_io, temp_name) catch {};
                return mapConfinedError(rename_err, "publish", relative);
            },
        };

        return flushDir(parent.dir, the_io);
    }

    /// Writes a whole open file and puts it on the device. Closes it either way.
    fn writeSynced(self: *Os, file: std.Io.File, bytes: []const u8, what: []const u8) FileError!void {
        const the_io = self.io();
        defer file.close(the_io);

        var buffer: [4096]u8 = undefined;
        var writer = file.writer(the_io, &buffer);
        // The interface says only `WriteFailed`; the file's writer kept why, and a full disk
        // is a reason a player can act on.
        writer.interface.writeAll(bytes) catch |err|
            return mapFileError(writer.err orelse err, "write", what);
        writer.interface.flush() catch |err|
            return mapFileError(writer.err orelse err, "flush", what);
        // Before the rename, not after. A rename publishes whatever the file contains, so
        // syncing afterwards would be publishing bytes and then hoping.
        file.sync(the_io) catch |err| return mapFileError(err, "sync", what);
    }

    /// A name for the temporary file a replacement writes before it renames.
    ///
    /// Leading dot so that a half-finished replacement does not show up among the user's
    /// own files, and the destination's name inside it so that a leftover one — which only
    /// a crash between creation and rename can produce — says what it belonged to.
    fn tempName(self: *Os, buf: []u8, leaf: []const u8) FileError![]const u8 {
        if (leaf.len > max_replaceable_name) return error.InvalidPath;
        const sequence = self.temp_sequence.fetchAdd(1, .monotonic) +% 1;
        // Deliberately not random. Uniqueness within a process comes from the counter and
        // between processes from the clock, and exclusive creation is what actually
        // guarantees the name is ours — so this only has to make a collision rare, without
        // threading a generator through the filesystem to do it (CLAUDE.md §7).
        const stamp = @as(u64, @bitCast(self.wallClockNanos())) ^
            (sequence *% 0x9e3779b97f4a7c15);
        return formatTempName(buf, leaf, stamp) catch return error.InvalidPath;
    }

    /// Removes the temporary files that replacements in one directory left when their process
    /// died between creating and renaming, and returns how many. `relative_dir` may be empty,
    /// for `root` itself.
    ///
    /// Only an ordinary file, directly in that directory, whose name is exactly one a
    /// replacement makes and which was last written more than `older_than_ns` ago by the wall
    /// clock. A younger one may be another process's write in progress. One from the future
    /// has no age anybody can trust, and is kept. A link is not followed and not removed.
    ///
    /// Bounded, best effort, and never an error: nothing waits on this having worked. For a
    /// caller that keeps files there and may write; a run that must leave them as it found
    /// them does not call it.
    pub fn sweepTemporaries(self: *Os, root: []const u8, relative_dir: []const u8, older_than_ns: u64) u32 {
        const the_io = self.io();
        var dir = self.openDirConfined(root, relative_dir) catch |err| {
            // No directory yet is the ordinary first run.
            if (err != error.FileNotFound) log.warn("could not look in '{s}' for leftover files ({t})", .{ relative_dir, err });
            return 0;
        };
        defer dir.close(the_io);

        // Chosen first and removed after, because removing while iterating may skip names.
        var names: [sweep_max_removed][temp_name_max]u8 = undefined;
        var lens: [sweep_max_removed]u8 = undefined;
        var count: usize = 0;
        const now: i128 = self.wallClockNanos();
        var it = dir.iterate();
        var looked: u32 = 0;
        while (looked < sweep_max_looked and count < names.len) : (looked += 1) {
            const entry = (it.next(the_io) catch |err| {
                log.warn("could not list '{s}' for leftover files ({t})", .{ relative_dir, err });
                break;
            }) orelse break;
            if (!isTempName(entry.name)) continue;
            const st = dir.statFile(the_io, entry.name, .{ .follow_symlinks = false }) catch |err| {
                if (err != error.FileNotFound) log.warn("could not look at leftover '{s}' ({t})", .{ entry.name, err });
                continue;
            };
            if (st.kind != .file) continue;
            // Negative for a file from the future, and never past the bound.
            if (now - st.mtime.nanoseconds <= older_than_ns) continue;
            @memcpy(names[count][0..entry.name.len], entry.name);
            lens[count] = @intCast(entry.name.len);
            count += 1;
        }

        var removed: u32 = 0;
        for (names[0..count], lens[0..count]) |*name, len| {
            dir.deleteFile(the_io, name[0..len]) catch |err| {
                // Another copy of the program may be sweeping too.
                if (err != error.FileNotFound) log.warn("could not remove leftover '{s}' ({t})", .{ name[0..len], err });
                continue;
            };
            removed += 1;
        }
        if (removed != 0) log.info("removed {d} file(s) an interrupted write left in '{s}'", .{ removed, relative_dir });
        return removed;
    }

    /// Whether something exists at `path`. Says nothing about what kind of thing.
    /// Opens a confined file for appending, failing if anything already has that name.
    ///
    /// The exclusive create is doing two jobs at once. It refuses a symlink without having
    /// to test for one, and it is the whole of the concurrency story for session logs: two
    /// processes racing for the same name, one wins, and the loser tries the next name
    /// rather than sharing a file (`distribution.md` §10).
    pub fn createAppendConfined(self: *Os, root: []const u8, relative: []const u8) FileError!AppendFile {
        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);

        const file = parent.dir.createFile(the_io, parent.leaf, .{
            .exclusive = true,
            .truncate = false,
        }) catch |err| switch (err) {
            // Expected, and quiet. A caller competing for a name is *using* this outcome,
            // and a warning would put a line about the ordinary case in every log.
            error.PathAlreadyExists => return error.AlreadyExists,
            else => return mapConfinedError(err, "create", relative),
        };
        return .{ .file = file, .the_io = the_io };
    }

    /// Removes a confined file. Missing is not an error: the caller wanted it gone.
    pub fn deleteFileConfined(self: *Os, root: []const u8, relative: []const u8) FileError!void {
        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);

        parent.dir.deleteFile(the_io, parent.leaf) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return mapConfinedError(err, "delete", relative),
        };
    }

    /// Creates exactly one directory below a confined root and refuses an existing name.
    pub fn createDirConfined(self: *Os, root: []const u8, relative: []const u8) FileError!void {
        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);
        parent.dir.createDir(the_io, parent.leaf, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => return error.AlreadyExists,
            else => return mapConfinedError(err, "create directory", relative),
        };
    }

    /// Creates missing directories below `root`, opening every existing component without
    /// following links. Unlike `createDirPath`, package-controlled path components can use
    /// this without turning an intermediate symlink into write authority outside the root.
    pub fn createDirPathConfined(self: *Os, root: []const u8, relative: []const u8) FileError!void {
        if (!isSafeRelativePath(relative)) return error.InvalidPath;
        const the_io = self.io();
        var current = (if (isAbsolute(root))
            std.Io.Dir.openDirAbsolute(the_io, root, .{})
        else
            std.Io.Dir.cwd().openDir(the_io, root, .{})) catch |err|
            return mapConfinedError(err, "open root for", relative);
        defer current.close(the_io);

        var it = std.mem.splitScalar(u8, relative, '/');
        while (it.next()) |component| {
            if (component.len == 0 or std.mem.eql(u8, component, ".")) continue;
            const next = current.openDir(the_io, component, .{ .follow_symlinks = false }) catch |open_err| switch (open_err) {
                error.FileNotFound => blk: {
                    current.createDir(the_io, component, .default_dir) catch |create_err| switch (create_err) {
                        // Another cooperating creator won the race; opening it below still
                        // verifies that what won is a directory and not a link.
                        error.PathAlreadyExists => {},
                        else => return mapConfinedError(create_err, "create directory path", relative),
                    };
                    break :blk current.openDir(the_io, component, .{ .follow_symlinks = false }) catch |err|
                        return mapConfinedError(err, "open created directory path", relative);
                },
                else => return mapConfinedError(open_err, "open directory path", relative),
            };
            current.close(the_io);
            current = next;
        }
    }

    /// Removes exactly one confined tree. `deleteTree` does not follow a symlink at its
    /// initial entry, and every parent component was already opened without following one.
    /// Missing is success, as for `deleteFileConfined`.
    pub fn deleteTreeConfined(self: *Os, root: []const u8, relative: []const u8) FileError!void {
        const the_io = self.io();
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);
        parent.dir.deleteTree(the_io, parent.leaf) catch |err|
            return mapConfinedError(err, "delete tree", relative);
    }

    pub fn exists(self: *Os, path: []const u8) bool {
        _ = self.statFile(path) catch return false;
        return true;
    }

    pub fn statFile(self: *Os, path: []const u8) FileError!FileInfo {
        const the_io = self.io();
        const st = (if (isAbsolute(path))
            statAbsolute(the_io, path)
        else
            std.Io.Dir.cwd().statFile(the_io, path, .{})) catch |err|
            return mapFileError(err, "stat", path);

        return infoFromStat(st);
    }

    fn statAbsolute(the_io: std.Io, path: []const u8) !std.Io.File.Stat {
        var file = try std.Io.Dir.openFileAbsolute(the_io, path, .{});
        defer file.close(the_io);
        return file.stat(the_io);
    }

    /// Creates a directory and any missing parents. Succeeds if it already exists.
    pub fn createDirPath(self: *Os, path: []const u8) FileError!void {
        const the_io = self.io();
        var dir = std.Io.Dir.cwd();
        var opened: ?std.Io.Dir = null;
        defer if (opened) |*d| d.close(the_io);

        if (isAbsolute(path)) {
            // Split "/a/b/c" into the root and the rest, since createDirPath is
            // relative-only. On Windows the root includes the drive.
            const root_len = absoluteRootLength(path);
            opened = std.Io.Dir.openDirAbsolute(the_io, path[0..root_len], .{}) catch |err|
                return mapFileError(err, "open root of", path);
            dir = opened.?;
            const rest = std.mem.trimStart(u8, path[root_len..], "/\\");
            if (rest.len == 0) return;
            return dir.createDirPath(the_io, rest) catch |err| mapFileError(err, "create", path);
        }

        dir.createDirPath(the_io, path) catch |err| return mapFileError(err, "create", path);
    }

    /// Lists a directory's immediate children. Order is whatever the OS returns and is
    /// **not** stable across platforms or runs, so anything order-sensitive — content
    /// package discovery above all (I9) — must sort the result itself.
    pub fn listDir(self: *Os, gpa: Allocator, path: []const u8) FileError!DirListing {
        const the_io = self.io();
        var dir = (if (isAbsolute(path))
            std.Io.Dir.openDirAbsolute(the_io, path, .{ .iterate = true })
        else
            std.Io.Dir.cwd().openDir(the_io, path, .{ .iterate = true })) catch |err|
            return mapFileError(err, "open", path);
        defer dir.close(the_io);

        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const arena_gpa = arena.allocator();

        var entries: std.ArrayList(DirEntry) = .empty;
        var it = dir.iterate();
        while (it.next(the_io) catch |err| return mapFileError(err, "iterate", path)) |entry| {
            const name = try arena_gpa.dupe(u8, entry.name);
            try entries.append(arena_gpa, .{ .name = name, .kind = mapKind(entry.kind) });
        }

        return .{ .entries = try entries.toOwnedSlice(arena_gpa), .arena = arena };
    }

    /// Opens a directory below `root` for iterating, or `root` itself for an empty `relative`.
    /// The caller closes it.
    fn openDirConfined(self: *Os, root: []const u8, relative: []const u8) FileError!std.Io.Dir {
        const the_io = self.io();
        if (relative.len == 0 or std.mem.eql(u8, relative, ".")) {
            return (if (isAbsolute(root))
                std.Io.Dir.openDirAbsolute(the_io, root, .{ .iterate = true })
            else
                std.Io.Dir.cwd().openDir(the_io, root, .{ .iterate = true })) catch |err|
                return mapConfinedError(err, "open root for", relative);
        }
        var parent = try self.openParentConfined(root, relative);
        defer parent.dir.close(the_io);
        return parent.dir.openDir(the_io, parent.leaf, .{
            .follow_symlinks = false,
            .iterate = true,
        }) catch |err| return mapConfinedError(err, "open directory", relative);
    }

    /// Lists a directory under a granted root without following any component below that
    /// root. The root itself is the host capability and may be a symlink; `relative` may be
    /// empty to list that root.
    pub fn listDirConfined(self: *Os, gpa: Allocator, root: []const u8, relative: []const u8) FileError!DirListing {
        const the_io = self.io();
        var dir = try self.openDirConfined(root, relative);
        defer dir.close(the_io);

        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const arena_gpa = arena.allocator();
        var entries: std.ArrayList(DirEntry) = .empty;
        var it = dir.iterate();
        while (it.next(the_io) catch |err| return mapConfinedError(err, "iterate", relative)) |entry| {
            try entries.append(arena_gpa, .{
                .name = try arena_gpa.dupe(u8, entry.name),
                .kind = mapKind(entry.kind),
            });
        }
        return .{ .entries = try entries.toOwnedSlice(arena_gpa), .arena = arena };
    }

    /// Canonicalizes an existing host-granted path. This is for comparing capability roots,
    /// never for authorizing a later open; the actual reads and writes remain handle-relative
    /// and no-follow.
    pub fn canonicalPathAlloc(self: *Os, gpa: Allocator, path: []const u8) FileError![:0]u8 {
        const the_io = self.io();
        const resolved = (if (isAbsolute(path))
            std.Io.Dir.realPathFileAbsoluteAlloc(the_io, path, gpa)
        else
            std.Io.Dir.cwd().realPathFileAlloc(the_io, path, gpa)) catch |err|
            return mapFileError(err, "canonicalize", path);
        return resolved;
    }

    // -- base directories ----------------------------------------------------------

    /// The directory containing the running executable. The caller owns the result.
    pub fn executableDirAlloc(self: *Os, gpa: Allocator) PathError![]u8 {
        return std.process.executableDirPathAlloc(self.io(), gpa) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => {
                log.warn("could not determine the executable directory: {t}", .{err});
                return error.PathUnavailable;
            },
        };
    }

    /// Where this application may write per-user data: saves, settings, logs.
    ///
    /// Not created by this call — deciding whether to create it belongs to whoever is
    /// about to write there. Derived from the environment, so it is unavailable rather
    /// than guessed when the relevant variables are absent.
    pub fn userDataDirAlloc(self: *Os, gpa: Allocator) PathError![]u8 {
        return switch (builtin.os.tag) {
            .windows => blk: {
                const appdata = self.envVar("APPDATA") orelse break :blk error.PathUnavailable;
                if (!isAbsolute(appdata)) break :blk error.PathUnavailable;
                break :blk joinPath(gpa, &.{ appdata, self.app_name });
            },
            .macos, .ios, .tvos, .watchos, .visionos => blk: {
                const home = self.envVar("HOME") orelse break :blk error.PathUnavailable;
                if (!isAbsolute(home)) break :blk error.PathUnavailable;
                break :blk joinPath(gpa, &.{ home, "Library", "Application Support", self.app_name });
            },
            // The XDG base directory specification, which Linux and the BSDs follow.
            else => blk: {
                if (self.envVar("XDG_DATA_HOME")) |xdg| {
                    if (xdg.len > 0) {
                        if (!isAbsolute(xdg)) break :blk error.PathUnavailable;
                        break :blk joinPath(gpa, &.{ xdg, self.app_name });
                    }
                }
                const home = self.envVar("HOME") orelse break :blk error.PathUnavailable;
                if (!isAbsolute(home)) break :blk error.PathUnavailable;
                break :blk joinPath(gpa, &.{ home, ".local", "share", self.app_name });
            },
        };
    }

    /// A directory for files that may vanish at any time.
    pub fn tempDirAlloc(self: *Os, gpa: Allocator) PathError![]u8 {
        const names: []const []const u8 = if (builtin.os.tag == .windows)
            &.{ "TEMP", "TMP" }
        else
            &.{ "TMPDIR", "TMP" };

        for (names) |name| {
            if (self.envVar(name)) |value| {
                if (value.len > 0) return gpa.dupe(u8, std.mem.trimEnd(u8, value, "/\\"));
            }
        }
        // POSIX guarantees /tmp exists; Windows has no equivalent fallback worth
        // guessing at, so it reports the truth instead.
        if (builtin.os.tag == .windows) return error.PathUnavailable;
        return gpa.dupe(u8, "/tmp");
    }

    // -- dynamic libraries ---------------------------------------------------------

    pub fn openLibrary(self: *Os, path: []const u8) LibraryError!Library {
        return Library.open(self.gpa, path);
    }

    /// Opens a library the operating system provides, by bare name, from the system's own
    /// location only (`Library.openSystem`).
    pub fn openSystemLibrary(self: *Os, name: []const u8) LibraryError!Library {
        return Library.openSystem(self.gpa, name);
    }
};

// -- paths ---------------------------------------------------------------------------

/// Joins path components with `/`, skipping empty ones. The caller owns the result.
pub fn joinPath(gpa: Allocator, parts: []const []const u8) PathError![]u8 {
    var total: usize = 0;
    var count: usize = 0;
    for (parts) |p| {
        const trimmed = std.mem.trim(u8, p, "/");
        if (trimmed.len == 0) continue;
        total += trimmed.len;
        count += 1;
    }
    if (count == 0) return gpa.dupe(u8, "");
    // On Windows an absolute path starts with a drive letter rather than a separator,
    // so only re-add a leading slash when the original had one.
    const leading = parts.len > 0 and parts[0].len > 0 and (parts[0][0] == '/' or parts[0][0] == '\\');
    total += count - 1 + @intFromBool(leading);

    const out = try gpa.alloc(u8, total);
    var i: usize = 0;
    if (leading) {
        out[0] = '/';
        i = 1;
    }
    var written: usize = 0;
    for (parts) |p| {
        const trimmed = std.mem.trim(u8, p, "/");
        if (trimmed.len == 0) continue;
        if (written > 0) {
            out[i] = '/';
            i += 1;
        }
        @memcpy(out[i..][0..trimmed.len], trimmed);
        i += trimmed.len;
        written += 1;
    }
    return out;
}

/// Whether a path is safe to resolve relative to a content root.
///
/// **The check that keeps a mod from reading `/etc/passwd` or writing over the engine.**
/// It is here, in force, before there are any mods, because retrofitting path
/// validation after untrusted paths are already flowing means auditing every call site
/// instead of one. Rejects absolute paths, drive letters, backslashes (so a Windows
/// separator cannot slip past a `/`-based check), `..` components, and embedded NULs.
///
/// This is validation, not an assertion: a path that fails is bad external input and
/// the caller reports it (`docs/design/core-memory-and-handles.md` §5).
pub fn isSafeRelativePath(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path[0] == '/' or path[0] == '\\') return false;
    if (path.len >= 2 and path[1] == ':') return false; // C:\... and C:...
    if (std.mem.indexOfScalar(u8, path, 0) != null) return false;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return false;

    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |component| {
        if (std.mem.eql(u8, component, "..")) return false;
    }
    return true;
}

/// Whether `name` is one ordinary directory name for an application's user data.
///
/// One ASCII component of at most 64 bytes, made of letters, digits, `.`, `_` and `-`, and
/// neither `.` nor `..`. Deliberately narrower than what a filesystem would accept: this
/// name is chosen by a build and is seen by users and mod authors on disk, so the bound
/// worth enforcing is "a name a person can type", not "a name the OS tolerates".
pub fn isValidAppName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or
            (c >= '0' and c <= '9') or c == '.' or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

/// Whether `path` names a location from the filesystem root rather than from wherever the
/// process happens to be. Public because a host directory that is not absolute is one a
/// caller must refuse: resolving it would write beside the current directory, which in a
/// shipped application is an app bundle or a read-only install (`distribution.md` §6).
pub fn isAbsolute(path: []const u8) bool {
    if (path.len == 0) return false;
    if (builtin.os.tag == .windows) {
        if (path.len >= 2 and path[1] == ':') return true;
        return path[0] == '\\' or path[0] == '/';
    }
    return path[0] == '/';
}

fn absoluteRootLength(path: []const u8) usize {
    if (builtin.os.tag == .windows and path.len >= 3 and path[1] == ':') return 3; // "C:\"
    return 1; // "/"
}

// -- error mapping -------------------------------------------------------------------

/// Collapses `std`'s wide error sets into Foundry's narrow ones.
///
/// Takes `anyerror` deliberately. Matching on a concrete `std` error set would make
/// this file fail to compile every time `std` adds or renames a member — which, in a
/// pre-1.0 language, is a maintenance tax with no safety benefit, since the `else`
/// branch is the right answer for anything Foundry cannot act on differently.
fn mapFileError(err: anyerror, comptime verb: []const u8, path: []const u8) FileError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.FileNotFound => error.FileNotFound,
        error.PathAlreadyExists => error.AlreadyExists,
        error.AccessDenied, error.PermissionDenied => error.AccessDenied,
        error.IsDir, error.NotDir => error.WrongFileKind,
        error.NameTooLong, error.BadPathName, error.InvalidUtf8, error.InvalidWtf8 => error.InvalidPath,
        error.StreamTooLong, error.FileTooBig => error.FileTooLarge,
        error.NoSpaceLeft, error.DiskQuota => error.DiskFull,
        else => {
            log.warn("failed to " ++ verb ++ " '{s}': {t}", .{ path, err });
            return error.IoFailed;
        },
    };
}

fn flushDir(dir: std.Io.Dir, the_io: std.Io) Durability {
    var dir_file = dir.openFile(the_io, ".", .{ .allow_directory = true }) catch
        return .entry_unflushed;
    defer dir_file.close(the_io);
    dir_file.sync(the_io) catch return .entry_unflushed;
    return .durable;
}

/// Confined traversal treats a symlink loop and an intermediate non-directory as a rejected
/// path. Both are the observable results of opening a component with following disabled, and
/// neither may be softened into "missing" at the asset boundary.
fn mapConfinedError(err: anyerror, comptime verb: []const u8, relative: []const u8) FileError {
    return switch (err) {
        error.SymLinkLoop, error.NotDir => error.InvalidPath,
        else => mapFileError(err, verb, relative),
    };
}

fn infoFromStat(st: std.Io.File.Stat) FileInfo {
    return .{
        .size = st.size,
        .kind = mapKind(st.kind),
        .modified_ns = std.math.cast(i64, st.mtime.nanoseconds) orelse 0,
        .executable = FileMode.has_bit and (st.permissions.toMode() & 0o111) != 0,
    };
}

fn mapKind(kind: std.Io.File.Kind) FileKind {
    return switch (kind) {
        .file => .file,
        .directory => .directory,
        else => .other,
    };
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;

fn testOs(env: []const EnvVar) !*Os {
    return Os.init(testing.allocator, .{ .env = env, .app_name = "foundry-test" });
}

/// The absolute path of a test's temporary directory. Tests exercise absolute paths
/// deliberately: content roots and user data directories are absolute in practice, and
/// the absolute and relative code paths differ (see `isAbsolute`).
fn tmpPath(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    const n = try tmp.dir.realPath(testing.io, buf);
    return buf[0..n];
}

test "reads back what it writes" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const path = try joinPath(testing.allocator, &.{ dir, "hello.txt" });
    defer testing.allocator.free(path);

    try os.writeFile(path, "content is data");
    try testing.expect(os.exists(path));

    const read = try os.readFile(testing.allocator, path, 1024);
    defer testing.allocator.free(read);
    try testing.expectEqualStrings("content is data", read);

    const info = try os.statFile(path);
    try testing.expectEqual(FileKind.file, info.kind);
    try testing.expectEqual(@as(u64, 15), info.size);
}

test "a missing file is an error, never a panic" {
    var os = try testOs(&.{});
    defer os.deinit();

    try testing.expectError(error.FileNotFound, os.readFile(testing.allocator, "/definitely/not/here", 16));
    try testing.expectError(error.FileNotFound, os.statFile("/definitely/not/here"));
    try testing.expect(!os.exists("/definitely/not/here"));
}

test "a path of the wrong kind is an error, never a panic" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const file = try joinPath(testing.allocator, &.{ dir, "a-file" });
    defer testing.allocator.free(file);
    try os.writeFile(file, "x");

    // Listing a file: the OS says "not a directory" and Foundry says WrongFileKind.
    try testing.expectError(error.WrongFileKind, os.listDir(testing.allocator, file));

    // The absolute and relative branches open differently, but classify the handle they
    // opened the same way. In particular, macOS permits opening a directory for reading;
    // the platform boundary must not wait for a later read to turn that into IoFailed.
    try testing.expectError(error.WrongFileKind, os.readFile(testing.allocator, dir, 16));
    const relative_dir = try joinPath(
        testing.allocator,
        &.{ ".zig-cache", "tmp", tmp.sub_path[0..] },
    );
    defer testing.allocator.free(relative_dir);
    try testing.expectError(error.WrongFileKind, os.readFile(testing.allocator, relative_dir, 16));
}

test "a file larger than the caller allowed is refused" {
    // Bounding untrusted input at the boundary: a content package must not be able to
    // ask the engine to allocate whatever it likes.
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const path = try joinPath(testing.allocator, &.{ dir, "big.bin" });
    defer testing.allocator.free(path);

    try os.writeFile(path, "x" ** 100);
    try testing.expectError(error.FileTooLarge, os.readFile(testing.allocator, path, 10));
}

test "an allocation failure while reading closes the file and frees partial bytes" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const path = try joinPath(testing.allocator, &.{ dir, "allocation.bin" });
    defer testing.allocator.free(path);
    try os.writeFile(path, "bounded bytes");

    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    try testing.expectError(
        error.OutOfMemory,
        os.readFile(failing.allocator(), path, 1024),
    );

    // A second open succeeds after the failed one. The testing allocator also reports any
    // partial allocation retained by allocRemaining when this test returns.
    const read = try os.readFile(testing.allocator, path, 1024);
    defer testing.allocator.free(read);
    try testing.expectEqualStrings("bounded bytes", read);
}

test "a confined read returns bytes and metadata from an ordinary package file" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const nested = try joinPath(testing.allocator, &.{ dir, "scripts" });
    defer testing.allocator.free(nested);
    try os.createDirPath(nested);
    const path = try joinPath(testing.allocator, &.{ nested, "main.lua" });
    defer testing.allocator.free(path);
    try os.writeFile(path, "return 42");

    const read = try os.readFileConfined(testing.allocator, dir, "scripts/main.lua", 256 << 10);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("return 42", read.bytes);
    try testing.expectEqual(@as(u64, 9), read.info.size);
    try testing.expectEqual(FileKind.file, read.info.kind);

    const info = try os.statFileConfined(dir, "scripts/main.lua");
    try testing.expectEqual(read.info.size, info.size);
    try testing.expectEqual(read.info.modified_ns, info.modified_ns);
}

test "confined reads on a background thread agree with the main thread's, while it reads too" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);

    const files = 16;
    var names: [files][16]u8 = undefined;
    var lens: [files]usize = undefined;
    for (0..files) |i| {
        const name = try std.fmt.bufPrint(&names[i], "f{d}.bin", .{i});
        lens[i] = name.len;
        const path = try joinPath(testing.allocator, &.{ dir, name });
        defer testing.allocator.free(path);
        const bytes = try testing.allocator.alloc(u8, 1000 + i * 37);
        defer testing.allocator.free(bytes);
        for (bytes, 0..) |*b, j| b.* = @truncate(i * 7 + j);
        try os.writeFile(path, bytes);
    }

    const pool = try os.startBackground(testing.allocator, .{ .count = 2 });
    defer pool.deinit();

    const Read = struct {
        os: *Os,
        dir: []const u8,
        name: []const u8,
        bytes: ?[]u8 = null,
        info: FileInfo = undefined,
        stat: FileInfo = undefined,
        fn call(erased: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(erased));
            const read = self.os.readFileConfined(testing.allocator, self.dir, self.name, 1 << 20) catch return;
            self.bytes = read.bytes;
            self.info = read.info;
            self.stat = self.os.statFileConfined(self.dir, self.name) catch return;
        }
    };
    var reads: [files]Read = undefined;
    var done: [files]core.tasks.Done = @splat(.{});
    for (&reads, &done, 0..) |*r, *d, i| {
        r.* = .{ .os = os, .dir = dir, .name = names[i][0..lens[i]] };
        try pool.tasks().start(.{ .context = r, .call = Read.call }, d);
    }
    // The main thread reads the same files in reverse while the pool reads them forward.
    var main_reads: [files]FileRead = undefined;
    var i: usize = files;
    while (i > 0) {
        i -= 1;
        main_reads[i] = try os.readFileConfined(testing.allocator, dir, names[i][0..lens[i]], 1 << 20);
    }
    pool.tasks().wait();
    for (reads, main_reads, done) |r, m, d| {
        defer testing.allocator.free(m.bytes);
        try testing.expect(d.isSet());
        const bytes = r.bytes orelse return error.TestUnexpectedResult;
        defer testing.allocator.free(bytes);
        try testing.expectEqualSlices(u8, m.bytes, bytes);
        try testing.expectEqual(m.info.size, r.info.size);
        try testing.expectEqual(m.info.modified_ns, r.stat.modified_ns);
    }
}

test "a confined prefix read returns the front, the whole file's size, and allocates no more" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    _ = try os.replaceFileConfined(dir, "long.bin", "header" ++ "x" ** 5000, 1 << 20);
    _ = try os.replaceFileConfined(dir, "empty.bin", "", 1 << 20);

    // A fixed buffer of the prefix's size: reading or allocating more would fail.
    var room: [6]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&room);
    const front = try os.readFilePrefixConfined(fixed.allocator(), dir, "long.bin", 6);
    try testing.expectEqualStrings("header", front.bytes);
    try testing.expectEqual(@as(u64, 5006), front.info.size);

    // A prefix past the end is the whole file, and an empty file is empty.
    const whole = try os.readFilePrefixConfined(testing.allocator, dir, "long.bin", 1 << 20);
    defer testing.allocator.free(whole.bytes);
    try testing.expectEqual(@as(usize, 5006), whole.bytes.len);
    const empty = try os.readFilePrefixConfined(testing.allocator, dir, "empty.bin", 16);
    defer testing.allocator.free(empty.bytes);
    try testing.expectEqual(@as(usize, 0), empty.bytes.len);

    try testing.expectError(error.FileNotFound, os.readFilePrefixConfined(testing.allocator, dir, "absent.bin", 6));
    try testing.expectError(error.InvalidPath, os.readFilePrefixConfined(testing.allocator, dir, "../long.bin", 6));
    try os.createDirPathConfined(dir, "folder");
    try testing.expectError(error.WrongFileKind, os.readFilePrefixConfined(testing.allocator, dir, "folder", 6));
}

test "a replacement the system stops part way says why, and leaves the previous file alone" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    var os = try testOs(&.{});
    defer os.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    _ = try os.replaceFileConfined(dir, "settings.fset", "original", 1024);

    // No test can fill a disk, so the process's own file size limit stands in: the write
    // itself fails part way through, which is where a full disk fails too. Exceeding it also
    // raises a signal, ignored for as long as the limit is down.
    const posix = std.posix;
    const ignore: posix.Sigaction = .{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 };
    var before: posix.Sigaction = undefined;
    posix.sigaction(.XFSZ, &ignore, &before);
    defer posix.sigaction(.XFSZ, &before, null);
    const limit = try posix.getrlimit(.FSIZE);
    try posix.setrlimit(.FSIZE, .{ .cur = 16 << 10, .max = limit.max });
    const result = os.replaceFileConfined(dir, "settings.fset", "x" ** (64 << 10), 1 << 20);
    try posix.setrlimit(.FSIZE, limit);
    try testing.expectError(error.FileTooLarge, result);

    const read = try os.readFileConfined(testing.allocator, dir, "settings.fset", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("original", read.bytes);
    try testing.expectEqual(@as(usize, 1), try countEntries(os, dir));
}

test "a full disk and a spent quota have a name of their own" {
    try testing.expectEqual(@as(FileError, error.DiskFull), mapFileError(error.NoSpaceLeft, "write", "x"));
    try testing.expectEqual(@as(FileError, error.DiskFull), mapConfinedError(error.DiskQuota, "write", "x"));
}

test "a confined read rejects final and intermediate symlinks" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    var os = try testOs(&.{});
    defer os.deinit();

    var root_tmp = testing.tmpDir(.{});
    defer root_tmp.cleanup();
    var outside_tmp = testing.tmpDir(.{});
    defer outside_tmp.cleanup();
    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var outside_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = try tmpPath(&root_tmp, &root_buf);
    const outside = try tmpPath(&outside_tmp, &outside_buf);
    const secret = try joinPath(testing.allocator, &.{ outside, "secret.lua" });
    defer testing.allocator.free(secret);
    try os.writeFile(secret, "outside");

    try root_tmp.dir.symLink(testing.io, secret, "final.lua", .{});
    try root_tmp.dir.symLink(testing.io, outside, "linked", .{ .is_directory = true });

    // Ordinary reads deliberately follow links. The confined package path below is the
    // stricter authority and continues to reject the very same final component.
    const ordinary_link = try joinPath(testing.allocator, &.{ root, "final.lua" });
    defer testing.allocator.free(ordinary_link);
    const ordinary = try os.readFile(testing.allocator, ordinary_link, 1024);
    defer testing.allocator.free(ordinary);
    try testing.expectEqualStrings("outside", ordinary);

    try testing.expectError(
        error.InvalidPath,
        os.readFileConfined(testing.allocator, root, "final.lua", 1024),
    );
    try testing.expectError(
        error.InvalidPath,
        os.readFileConfined(testing.allocator, root, "linked/secret.lua", 1024),
    );
    try testing.expectError(error.InvalidPath, os.statFileConfined(root, "final.lua"));
    try testing.expectError(error.InvalidPath, os.readFilePrefixConfined(testing.allocator, root, "final.lua", 4));
    try testing.expectError(error.InvalidPath, os.readFilePrefixConfined(testing.allocator, root, "linked/secret.lua", 4));
}

test "listing a directory finds what was written into it" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);

    const a = try joinPath(testing.allocator, &.{ dir, "a.txt" });
    defer testing.allocator.free(a);
    try os.writeFile(a, "a");

    var listing = try os.listDir(testing.allocator, dir);
    defer listing.deinit();

    var found = false;
    for (listing.entries) |entry| {
        if (std.mem.eql(u8, entry.name, "a.txt")) {
            found = true;
            try testing.expectEqual(FileKind.file, entry.kind);
        }
    }
    try testing.expect(found);
}

test "listing something that is not a directory is an error" {
    var os = try testOs(&.{});
    defer os.deinit();
    const result = os.listDir(testing.allocator, "/definitely/not/here");
    try testing.expect(std.meta.isError(result));
}

test "path traversal is rejected" {
    // Every one of these is something a mod could put in a manifest.
    try testing.expect(!isSafeRelativePath("../../etc/passwd"));
    try testing.expect(!isSafeRelativePath("textures/../../secret"));
    try testing.expect(!isSafeRelativePath("/etc/passwd"));
    try testing.expect(!isSafeRelativePath("\\windows\\system32"));
    try testing.expect(!isSafeRelativePath("C:\\windows"));
    try testing.expect(!isSafeRelativePath("C:relative"));
    try testing.expect(!isSafeRelativePath("textures\\sneaky.png")); // backslash separator
    try testing.expect(!isSafeRelativePath("nul\x00byte"));
    try testing.expect(!isSafeRelativePath(""));
}

test "ordinary relative paths are accepted" {
    try testing.expect(isSafeRelativePath("textures/hero.png"));
    try testing.expect(isSafeRelativePath("a"));
    try testing.expect(isSafeRelativePath("./config.ftx"));
    // A file merely containing dots is not a traversal.
    try testing.expect(isSafeRelativePath("weird..name/file.txt"));
}

test "path joining" {
    const cases = [_]struct { parts: []const []const u8, want: []const u8 }{
        .{ .parts = &.{ "/home/user", "Library", "Application Support", "foundry" }, .want = "/home/user/Library/Application Support/foundry" },
        .{ .parts = &.{ "a", "b" }, .want = "a/b" },
        .{ .parts = &.{ "a/", "/b" }, .want = "a/b" },
        .{ .parts = &.{ "", "b" }, .want = "b" },
        .{ .parts = &.{"/root"}, .want = "/root" },
    };
    for (cases) |c| {
        const got = try joinPath(testing.allocator, c.parts);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(c.want, got);
    }
}

test "environment lookup sees only what it was given" {
    var os = try testOs(&.{
        .{ .name = "HOME", .value = "/home/tester" },
        .{ .name = "EMPTY", .value = "" },
    });
    defer os.deinit();

    try testing.expectEqualStrings("/home/tester", os.envVar("HOME").?);
    try testing.expectEqualStrings("", os.envVar("EMPTY").?);
    // Nothing is read from the real process environment.
    try testing.expectEqual(@as(?[]const u8, null), os.envVar("PATH"));
}

test "user data directory is derived, not guessed" {
    var os = try testOs(&.{.{ .name = "HOME", .value = "/home/tester" }});
    defer os.deinit();

    if (builtin.os.tag == .macos) {
        const path = try os.userDataDirAlloc(testing.allocator);
        defer testing.allocator.free(path);
        try testing.expectEqualStrings("/home/tester/Library/Application Support/foundry-test", path);
    }
}

test "an unavailable directory says so instead of inventing one" {
    var os = try testOs(&.{});
    defer os.deinit();
    try testing.expectError(error.PathUnavailable, os.userDataDirAlloc(testing.allocator));
}

test "a relative environment directory is unavailable rather than resolved from cwd" {
    var os = try testOs(&.{
        .{ .name = "HOME", .value = "relative-home" },
        .{ .name = "XDG_DATA_HOME", .value = "relative-xdg" },
        .{ .name = "APPDATA", .value = "relative-appdata" },
    });
    defer os.deinit();
    try testing.expectError(error.PathUnavailable, os.userDataDirAlloc(testing.allocator));
}

test "the executable directory is discoverable" {
    var os = try testOs(&.{});
    defer os.deinit();
    const dir = try os.executableDirAlloc(testing.allocator);
    defer testing.allocator.free(dir);
    try testing.expect(dir.len > 0);
    try testing.expect(os.exists(dir));
}

test "sleeping advances real time and refuses nonsense" {
    var os = try testOs(&.{});
    defer os.deinit();

    // Zero and negative durations return immediately rather than blocking forever or
    // trapping on an unsigned conversion.
    os.sleep(.zero);
    os.sleep(.fromNanos(-1));

    // Timed on the clock the sleep waits on. The wall clock is a different clock: on Windows
    // it once measured a 5 ms sleep as shorter than 5 ms (M14 Step 9), which says nothing
    // about the sleep.
    const before = os.monotonicNanos();
    os.sleep(.fromMillis(5));
    const slept = os.monotonicNanos() - before;

    // At least the requested time. No upper bound is asserted: schedulers overshoot,
    // and a test that demanded precision here would fail on a loaded machine.
    try testing.expect(slept >= 5 * std.time.ns_per_ms);
}

test "the wall clock is plausible and is not an Instant" {
    var os = try testOs(&.{});
    defer os.deinit();

    // 2020-01-01 in nanoseconds. Anything earlier means the clock is not what we think.
    try testing.expect(os.wallClockNanos() > 1_577_836_800 * std.time.ns_per_s);

    // The type is the enforcement: simulation code takes `core.time.Instant`, and this
    // is not one, so wall-clock time cannot reach it by accident (I9).
    try testing.expect(@TypeOf(os.wallClockNanos()) != core.time.Instant);
}

test "the monotonic clock advances in real time and is not an Instant" {
    var os = try testOs(&.{});
    defer os.deinit();

    const before = os.monotonicNanos();
    os.sleep(.fromMillis(5));
    const after = os.monotonicNanos();
    try testing.expect(after - before >= 5 * std.time.ns_per_ms);
    try testing.expect(@TypeOf(os.monotonicNanos()) != core.time.Instant);
}

test "creating a directory path is idempotent" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const nested = try joinPath(testing.allocator, &.{ dir, "a", "b", "c" });
    defer testing.allocator.free(nested);

    try os.createDirPath(nested);
    try os.createDirPath(nested); // again: not an error
    const info = try os.statFile(nested);
    try testing.expectEqual(FileKind.directory, info.kind);
}

// -- confined replacement ------------------------------------------------------------

/// Counts what is actually in a directory, which is how the replacement tests check that
/// no temporary file was left behind. A leftover would be invisible to a `readFile` of the
/// destination and is exactly the kind of mess the rename order exists to avoid.
fn countEntries(os: *Os, dir: []const u8) !usize {
    var listing = try os.listDir(testing.allocator, dir);
    defer listing.deinit();
    return listing.entries.len;
}

test "a confined replacement swaps a file's contents and leaves nothing behind" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);

    // The first write has no file to replace, which is the ordinary first-run case.
    _ = try os.replaceFileConfined(dir, "settings.fset", "first", 1024);
    const durability = try os.replaceFileConfined(dir, "settings.fset", "second", 1024);
    try testing.expect(durability == .durable or durability == .entry_unflushed);

    const read = try os.readFileConfined(testing.allocator, dir, "settings.fset", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("second", read.bytes);
    try testing.expectEqual(@as(usize, 1), try countEntries(os, dir));
}

test "a confined replacement writes through a subdirectory it is given" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    const logs = try joinPath(testing.allocator, &.{ dir, "logs" });
    defer testing.allocator.free(logs);
    try os.createDirPath(logs);

    _ = try os.replaceFileConfined(dir, "logs/session.log", "line", 1024);
    const read = try os.readFileConfined(testing.allocator, dir, "logs/session.log", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("line", read.bytes);
    try testing.expectEqual(@as(usize, 1), try countEntries(os, logs));
}

test "confined create publishes once and never replaces the winner" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);

    const durability = try os.createFileConfined(dir, "new.fdt", "complete", 1024);
    try testing.expect(durability == .durable or durability == .entry_unflushed);
    try testing.expectError(error.AlreadyExists, os.createFileConfined(dir, "new.fdt", "replacement", 1024));

    const read = try os.readFileConfined(testing.allocator, dir, "new.fdt", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("complete", read.bytes);
    try testing.expectEqual(@as(usize, 1), try countEntries(os, dir));
}

test "confined directory operations do not cross an intermediate link" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    var os = try testOs(&.{});
    defer os.deinit();
    var root_tmp = testing.tmpDir(.{});
    defer root_tmp.cleanup();
    var outside_tmp = testing.tmpDir(.{});
    defer outside_tmp.cleanup();
    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var outside_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = try tmpPath(&root_tmp, &root_buf);
    const outside = try tmpPath(&outside_tmp, &outside_buf);

    try os.createDirPathConfined(root, "candidates/one/assets");
    _ = try os.createFileConfined(root, "candidates/one/assets/a.bin", "a", 16);
    var listing = try os.listDirConfined(testing.allocator, root, "candidates/one/assets");
    defer listing.deinit();
    try testing.expectEqual(@as(usize, 1), listing.entries.len);

    try root_tmp.dir.symLink(testing.io, outside, "linked", .{ .is_directory = true });
    try testing.expectError(error.InvalidPath, os.createDirPathConfined(root, "linked/escape"));
    try testing.expectError(error.InvalidPath, os.listDirConfined(testing.allocator, root, "linked"));

    try os.deleteTreeConfined(root, "candidates/one");
    try testing.expectError(error.FileNotFound, os.listDirConfined(testing.allocator, root, "candidates/one"));
}

test "a replacement that cannot finish leaves the previous file and no temporary" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    _ = try os.replaceFileConfined(dir, "settings.fset", "original", 1024);

    // Too large: refused before anything is opened, which is the only way a bound on
    // untrusted size is worth having.
    try testing.expectError(
        error.FileTooLarge,
        os.replaceFileConfined(dir, "settings.fset", "much too long", 4),
    );
    // A directory component that does not exist: the walk fails before the temporary
    // file, so there is nothing to clean up and nothing to damage.
    try testing.expectError(
        error.FileNotFound,
        os.replaceFileConfined(dir, "absent/settings.fset", "x", 1024),
    );
    // Escaping the root is a path error, not a file that happens not to be there.
    try testing.expectError(
        error.InvalidPath,
        os.replaceFileConfined(dir, "../escaped.fset", "x", 1024),
    );
    try testing.expectError(
        error.InvalidPath,
        os.replaceFileConfined(dir, "", "x", 1024),
    );

    const read = try os.readFileConfined(testing.allocator, dir, "settings.fset", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("original", read.bytes);
    try testing.expectEqual(@as(usize, 1), try countEntries(os, dir));
}

test "a replacement overwrites a symlinked destination instead of what it points at" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    var os = try testOs(&.{});
    defer os.deinit();

    var root_tmp = testing.tmpDir(.{});
    defer root_tmp.cleanup();
    var outside_tmp = testing.tmpDir(.{});
    defer outside_tmp.cleanup();
    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var outside_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root = try tmpPath(&root_tmp, &root_buf);
    const outside = try tmpPath(&outside_tmp, &outside_buf);

    const target = try joinPath(testing.allocator, &.{ outside, "elsewhere.fset" });
    defer testing.allocator.free(target);
    try os.writeFile(target, "not yours");

    try root_tmp.dir.symLink(testing.io, target, "settings.fset", .{});
    try root_tmp.dir.symLink(testing.io, outside, "linked", .{ .is_directory = true });

    // The destination is replaced as a name: the link is gone and the file it pointed at
    // is untouched. A writer that resolved the link first would have written through it.
    _ = try os.replaceFileConfined(root, "settings.fset", "ours", 1024);
    const elsewhere = try os.readFile(testing.allocator, target, 1024);
    defer testing.allocator.free(elsewhere);
    try testing.expectEqualStrings("not yours", elsewhere);

    const read = try os.readFileConfined(testing.allocator, root, "settings.fset", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("ours", read.bytes);

    // An intermediate link is refused outright: there is no version of following one that
    // stays inside the root the host handed over.
    try testing.expectError(
        error.InvalidPath,
        os.replaceFileConfined(root, "linked/elsewhere.fset", "x", 1024),
    );
}

test "a replacement refuses a name it cannot build a temporary beside" {
    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);

    const long = try testing.allocator.alloc(u8, max_replaceable_name + 1);
    defer testing.allocator.free(long);
    @memset(long, 'n');

    try testing.expectError(error.InvalidPath, os.replaceFileConfined(dir, long, "x", 1024));
    try testing.expectEqual(@as(usize, 0), try countEntries(os, dir));
}

test "temporary names differ between replacements in one process" {
    var os = try testOs(&.{});
    defer os.deinit();

    var first: [temp_name_max]u8 = undefined;
    var second: [temp_name_max]u8 = undefined;
    const a = try os.tempName(&first, "settings.fset");
    const b = try os.tempName(&second, "settings.fset");

    try testing.expect(!std.mem.eql(u8, a, b));
    try testing.expect(std.mem.startsWith(u8, a, ".settings.fset.tmp-"));
    try testing.expect(a.len <= temp_name_max);
}

/// Writes a file last changed `age_ns` ago, or that far in the future when negative.
fn writeAged(os: *Os, dir: std.Io.Dir, name: []const u8, age_ns: i64) !void {
    var file = try dir.createFile(testing.io, name, .{});
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, "half a fi");
    try file.setTimestamps(testing.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = os.wallClockNanos() - age_ns } } });
}

const two_days_ns: i64 = 2 * 24 * std.time.ns_per_hour;

test "a sweep removes an old temporary and nothing else" {
    var os = try testOs(&.{});
    defer os.deinit();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    try os.createDirPathConfined(dir, "saves/.deep.tmp-0123456789abcdef");
    var saves = try tmp.dir.openDir(testing.io, "saves", .{});
    defer saves.close(testing.io);

    // A name the replacement's own code made, so the two are seen to agree.
    var name_buf: [temp_name_max]u8 = undefined;
    const real = try os.tempName(&name_buf, "1.fslot");
    try writeAged(os, saves, real, two_days_ns);

    // Everything else, each wrong in one way.
    const kept = [_]struct { []const u8, i64 }{
        .{ ".2.fslot.tmp-0123456789abcdef", @divExact(two_days_ns, 4) },
        .{ ".3.fslot.tmp-0123456789abcdef", -two_days_ns },
        .{ "1.fslot", two_days_ns },
        .{ ".tmp-notes", two_days_ns },
        .{ ".1.fslot.tmp-xyz", two_days_ns },
        .{ ".1.fslot.tmp-0123456789abcde", two_days_ns },
        .{ ".1.fslot.tmp-00123456789abcdef", two_days_ns },
        .{ ".1.fslot.tmp-0123456789ABCDEF", two_days_ns },
        .{ ".1.fslot.tmp-+123456789abcdef", two_days_ns },
        .{ ".1.fslot.tmp-0123456789abcdef.bak", two_days_ns },
        .{ "1.fslot.tmp-0123456789abcdef", two_days_ns },
        .{ "x1.fslot.tmp-0123456789abcdef", two_days_ns },
        .{ ".1.fslot.tmq-0123456789abcdef", two_days_ns },
        .{ "..tmp-0123456789abcdef"[1..], two_days_ns },
    };
    for (kept) |k| try writeAged(os, saves, k[0], k[1]);
    // The same name one folder up is another folder's business.
    try writeAged(os, tmp.dir, ".1.fslot.tmp-0123456789abcdef", two_days_ns);

    try testing.expectEqual(@as(u32, 1), os.sweepTemporaries(dir, "saves", abandoned_after_ns));
    try testing.expectError(error.FileNotFound, saves.statFile(testing.io, real, .{}));
    for (kept) |k| _ = try saves.statFile(testing.io, k[0], .{});
    try testing.expectEqual(kept.len + 1, try countEntriesIn(os, dir, "saves"));
    try testing.expectEqual(@as(u32, 1), os.sweepTemporaries(dir, "", abandoned_after_ns));
    try testing.expectEqual(kept.len + 1, try countEntriesIn(os, dir, "saves"));
}

fn countEntriesIn(os: *Os, root: []const u8, relative: []const u8) !usize {
    var listing = try os.listDirConfined(testing.allocator, root, relative);
    defer listing.deinit();
    return listing.entries.len;
}

test "a sweep never follows or removes a link, and never enters a linked folder" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var os = try testOs(&.{});
    defer os.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    try os.createDirPathConfined(dir, "saves");
    try os.createDirPathConfined(dir, "elsewhere");
    try writeAged(os, tmp.dir, "elsewhere/.1.fslot.tmp-0123456789abcdef", two_days_ns);
    // The link is as old as what it points at, so only being a link keeps it.
    const link = "saves/.1.fslot.tmp-0123456789abcdef";
    try tmp.dir.symLink(testing.io, "../elsewhere/.1.fslot.tmp-0123456789abcdef", link, .{});
    try tmp.dir.setTimestamps(testing.io, link, .{
        .follow_symlinks = false,
        .modify_timestamp = .{ .new = .{ .nanoseconds = os.wallClockNanos() - two_days_ns } },
    });
    try tmp.dir.symLink(testing.io, "elsewhere", "linked", .{ .is_directory = true });

    try testing.expectEqual(@as(u32, 0), os.sweepTemporaries(dir, "saves", abandoned_after_ns));
    try testing.expectEqual(@as(u32, 0), os.sweepTemporaries(dir, "linked", abandoned_after_ns));
    try testing.expectEqual(@as(usize, 1), try countEntriesIn(os, dir, "saves"));
    try testing.expectEqual(@as(usize, 1), try countEntriesIn(os, dir, "elsewhere"));
}

test "a sweep of a folder that is absent or cannot be read is not an error" {
    var os = try testOs(&.{});
    defer os.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    try testing.expectEqual(@as(u32, 0), os.sweepTemporaries(dir, "saves", abandoned_after_ns));
    if (builtin.os.tag == .windows) return;

    try os.createDirPathConfined(dir, "saves");
    try writeAged(os, tmp.dir, "saves/.1.fslot.tmp-0123456789abcdef", two_days_ns);
    const writable: std.Io.File.Permissions = @enumFromInt(0o755);
    // Closed altogether, then readable with nothing removable.
    for ([_]std.Io.File.Permissions{ @enumFromInt(0o000), @enumFromInt(0o555) }) |permissions| {
        try tmp.dir.setFilePermissions(testing.io, "saves", permissions, .{});
        defer tmp.dir.setFilePermissions(testing.io, "saves", writable, .{}) catch {};
        try testing.expectEqual(@as(u32, 0), os.sweepTemporaries(dir, "saves", abandoned_after_ns));
    }
    try testing.expectEqual(@as(u32, 1), os.sweepTemporaries(dir, "saves", abandoned_after_ns));
}

test "one sweep removes a bounded number, and the next goes on" {
    var os = try testOs(&.{});
    defer os.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = try tmpPath(&tmp, &buf);
    for (0..sweep_max_removed + 3) |_| {
        var name_buf: [temp_name_max]u8 = undefined;
        try writeAged(os, tmp.dir, try os.tempName(&name_buf, "a"), two_days_ns);
    }
    try testing.expectEqual(@as(u32, sweep_max_removed), os.sweepTemporaries(dir, "", abandoned_after_ns));
    try testing.expectEqual(@as(u32, 3), os.sweepTemporaries(dir, "", abandoned_after_ns));
}

test "a replacement into a directory it may not write leaves the old file alone" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;

    var os = try testOs(&.{});
    defer os.deinit();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const parent = try tmpPath(&tmp, &buf);
    const dir = try joinPath(testing.allocator, &.{ parent, "user-data" });
    defer testing.allocator.free(dir);
    try os.createDirPath(dir);
    _ = try os.replaceFileConfined(dir, "settings.fset", "original", 1024);

    const read_only: std.Io.File.Permissions = @enumFromInt(0o555);
    const writable: std.Io.File.Permissions = @enumFromInt(0o755);
    try tmp.dir.setFilePermissions(testing.io, "user-data", read_only, .{});
    defer tmp.dir.setFilePermissions(testing.io, "user-data", writable, .{}) catch {};

    // The temporary file cannot even be created, which is the earliest of the boundaries
    // a replacement can fail at and the one that must obviously not destroy anything.
    try testing.expectError(
        error.AccessDenied,
        os.replaceFileConfined(dir, "settings.fset", "replacement", 1024),
    );

    const read = try os.readFileConfined(testing.allocator, dir, "settings.fset", 1024);
    defer testing.allocator.free(read.bytes);
    try testing.expectEqualStrings("original", read.bytes);
    try testing.expectEqual(@as(usize, 1), try countEntries(os, dir));
}

test "an application directory name is one ordinary component" {
    try testing.expect(isValidAppName("foundry"));
    try testing.expect(isValidAppName("foundry-room"));
    try testing.expect(isValidAppName("foundry_sandbox.2"));

    try testing.expect(!isValidAppName(""));
    try testing.expect(!isValidAppName("."));
    try testing.expect(!isValidAppName(".."));
    try testing.expect(!isValidAppName("has/slash"));
    try testing.expect(!isValidAppName("has\\backslash"));
    try testing.expect(!isValidAppName("has space"));
    try testing.expect(!isValidAppName("caf\u{00e9}"));
    try testing.expect(!isValidAppName("n" ** 65));

    // Refused where it enters rather than where it becomes a path, so that no caller of
    // `userDataDirAlloc` has to wonder.
    try testing.expectError(
        error.InvalidAppName,
        Os.init(testing.allocator, .{ .app_name = "../escape" }),
    );
}
