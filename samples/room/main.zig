//! `samples/room` — the smallest thing that is a game rather than a demonstration of one.
//!
//! **Why there are two samples.** `samples/sandbox` demonstrates capabilities: four
//! thousand sprites, a frame-statistics readout, entity picking, world save and load,
//! window resizing on a key. Every one of those is evidence for a milestone, and together
//! they are exactly what M5's exit criterion asks *not* to look like — "something a person
//! can play for five minutes without knowing it is a tech demo." The two requirements pull
//! against each other and both are worth keeping, so they are kept in two places.
//!
//! This one has no statistics, no frame times and no stress test. It has a hall with the
//! lights out, six lamps, a door and a way out. What it is evidence *for* is the claim M5's
//! exit criterion is really making: **that Foundry can carry a game.** The measure of that
//! is not what this sample does, it is what the engine had to gain for it to — which is
//! nothing. Not one line of `engine/` changed to make this run.
//!
//! **The card is the exception, and it is here to prove one thing.** Tab opens a small
//! panel over the hall — who is walking, how loud it is, and a way to close it again — and
//! the hall keeps running behind it. That is the arrangement `ui.md` §4 says a game has to
//! get right: a click on the card must not also send the walker at it, and a "w" typed into
//! the name must not also be a step. Capture is **advisory** by design — the kernel refuses
//! to sit between the game and the device — so getting it right is the game's job, and this
//! is the smallest game where getting it wrong is visible. The autopilot opens the card and
//! clicks it too, so a scripted run answers the question rather than a person having to.
//!
//! **M opens the mod screen** (`mod-management.md` §11): what is installed, the player's own
//! order, conflicts, profiles, and what waits for the next start. It is `mods_screen.zig`, and
//! it is built only from the public table a native mod receives (I4), through a UI context of
//! its own lent to an `abi.Host`. The card's capture rules cover it, and the autopilot visits
//! it once, changing a pending selection and taking it back.
//!
//! **Everything is content.** The map, the art, the sounds, the six lamp placements, the
//! walker's speed, the camera's zoom and every string on screen live in
//! `samples/room/content/`, and a package loaded after it changes any of them with nothing
//! rebuilt (I3, I5). The sample names content ids and no paths at all (ADR-0021).
//!
//! **Author coordinates.** Content places things by column and row of the map *as written*
//! — row 0 is the first row of `hall.grid`, the one at the top of the screen. The world is
//! Y-up with its origin in the middle of the map, and converting between the two is exactly
//! the arithmetic a person placing a lamp should never have to do. `Place.of` is where it
//! happens, once, and it is the only place in the sample that knows the map is upside down
//! relative to the file that draws it.
//!
//! **The autopilot is why the loop is checkable.** A sample whose completability can only
//! be established by a person holding a key is a sample nobody establishes anything about.
//! Set `FOUNDRY_ROOM_AUTOPILOT`, or run a headless build, and the walker goes and finds the
//! lamps itself — so "can this actually be finished" is a question a scripted run answers.
//!
//! **F1 shows the debug overlay** (`FOUNDRY_ROOM_OVERLAY` starts it open). That is the whole
//! of what the second consumer needed: one import and a key, with no engine change between
//! them — which is the claim ADR-0025 makes, checked by a game that is not the one the
//! overlay grew up next to.

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");

// The public table (ADR-0004). The room builds its mod screen through it, as a mod would
// have to, and lends the host behind it the mod set it started from (I4, ADR-0040).
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const data = @import("data");
// The in-process debug overlay (ADR-0025). A game opts in by importing it; nothing in the
// engine depends on it, and the key that shows it is this sample's to choose.
const debug = @import("debug");
const physics2d = @import("physics2d");
const platform = @import("platform");
const render2d = @import("render2d");
const rhi = @import("rhi");
const scene = @import("scene");
// The kernel, named directly. A game reaches `ui` for the same reason it reaches `scene`:
// `app` composes the engine, it does not stand in front of it (CLAUDE.md §4.3).
const ui = @import("ui");

const mods_screen = @import("mods_screen.zig");

const log = core.log.scoped(.room);

/// **What loads, and in what order — the mod set's answer, not this sample's.**
///
/// The sample names two things: the package it cannot run without (`foundry:core`, package
/// zero) and the package it *is*. Both are required, so neither is ever a player's choice.
/// Everything else comes from the roots it grants, and the order from the manifests those
/// packages carry and the order the player saved (ADR-0027, ADR-0040). `app.ModSet` finds,
/// resolves and remembers all of it, so a mod screen asks the same object startup did.
///
/// **`FOUNDRY_ROOM_PACKAGES` is a list of content ids**, not of filenames — enable
/// `brighter:content`, not `brighter`. It is appended after the saved selection for this
/// session only and never saved: a developer's override, not a player's choice.
///
/// The set is returned started: its `loaded` order is the one `Engine.init` is given.
fn openMods(
    gpa: std.mem.Allocator,
    os: *platform.os.Os,
    content_dir: []const u8,
    env: []const platform.os.EnvVar,
    prefs: *Preferences,
    include_user_packages: bool,
    session: *app.diagnostics.Session,
) !app.ModSet {
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);

    // The installation and the player's `mods/` are two host-granted roots, and which is
    // which is the host's to say: a player's copy of an installed package is skipped, not
    // fatal (ADR-0040). A missing `mods/` is the ordinary first-run state; an unavailable
    // user-data location leaves installed content usable.
    const user_dir = if (include_user_packages) try app.mods.userRoot(gpa, os) else null;
    defer if (user_dir) |dir| gpa.free(dir);
    const both = [_]app.mods.Root{
        .{ .dir = content_dir, .origin = .installed },
        .{ .dir = user_dir orelse "", .origin = .user },
    };
    const roots = if (user_dir != null) both[0..] else both[0..1];

    var mods = try app.ModSet.init(gpa, os, roots, .{
        .required = &.{ try data.contentId("foundry:core"), try data.contentId("room:content") },
    }, &diags);
    errdefer mods.deinit();

    // **What the player enabled**: their active profile, named by the preferences read
    // before anything was discovered — which is why §4 puts settings ahead of discovery.
    try prefs.attachProfiles(gpa, os, &mods);
    for (mods.pending()) |id| log.info("enabling '{s}' (profile {?d})", .{ mods.spelling(id).?, mods.savedProfile() });

    var extra: std.ArrayList(core.ContentId) = .empty;
    defer extra.deinit(gpa);
    if (envValue(env, "FOUNDRY_ROOM_PACKAGES")) |text| {
        var it = std.mem.splitScalar(u8, text, ',');
        while (it.next()) |raw| {
            const name = std.mem.trim(u8, raw, " ");
            if (name.len == 0) continue;
            const id = data.contentId(name) catch {
                log.warn("FOUNDRY_ROOM_PACKAGES: '{s}' is not a content id", .{name});
                continue;
            };
            log.info("enabling '{s}'", .{name});
            try extra.append(gpa, id);
        }
    }

    // Everything the set had to say about what it found: a skipped mod is a message, not a
    // failure to start, and the message is the whole point of it being one. A fatal one is
    // said too, before the error that stops the sample.
    const loaded = mods.start(extra.items, &diags) catch |err| {
        for (diags.items.items) |d| log.err("content: {s}", .{d.message});
        return err;
    };
    for (diags.items.items) |d| log.warn("content: {s}", .{d.message});

    // The resolved load order, into the session's header. It is the first thing anyone
    // reading a stranger's log wants to know, and it is only knowable here
    // (`distribution.md` §10).
    var summary: std.ArrayList(app.diagnostics.Package) = .empty;
    defer summary.deinit(gpa);
    for (loaded.order) |entry| {
        log.info("load order: {s} version {d}", .{ entry.name, entry.version });
        try summary.append(gpa, .{ .id = entry.name, .version = entry.version });
    }
    session.notePackages(summary.items);
    return mods;
}

fn envValue(env: []const platform.os.EnvVar, name: []const u8) ?[]const u8 {
    for (env) |v| {
        if (std.mem.eql(u8, v.name, name)) return v.value;
    }
    return null;
}

/// `FOUNDRY_ROOM_WORKERS`, when set: how many worker threads the engine starts, `0` for
/// none. It exists so M12 can compare this sample against itself; unset lets the engine
/// choose. Worker count changes only how fast disjoint work runs (ADR-0036).
fn workersFrom(env: []const platform.os.EnvVar) ?u16 {
    const text = envValue(env, "FOUNDRY_ROOM_WORKERS") orelse return null;
    return std.fmt.parseInt(u16, text, 10) catch {
        log.warn("FOUNDRY_ROOM_WORKERS='{s}' is not a thread count; the engine chooses", .{text});
        return null;
    };
}

// ---------------------------------------------------------------------------------------
// What the player chose, and where it is kept.

/// The directory this application's user data lives under, inside the OS's per-user
/// location. **Bootstrap identity**: chosen by the build, seen by players and mod authors on
/// disk, and not something a content record may move (ADR-0031).
/// Foundry's logging, installed the way a game installs it.
///
/// **A root source file is the only place `std.log` can be routed from**, and the room had
/// never done it — so its lines went to std's default handler, its overlay's log console
/// saw nothing, and a session log would have been a header with no session under it. One
/// line, in the one file that can carry it (`app-and-frame-loop.md` §5).
pub const std_options = app.std_options;

const app_name = "foundry-room";

/// The room's look, as a record content may override (ADR-0041).
const theme_id = "room:ui.theme";

/// The product's own version, which is not the engine's and not the ABI's (§4). A game
/// states its own; this is the sample stating the one its release description carries.
const product_version = "0.9.0";

/// The window size and the master volume — the two things this sample lets a player change
/// and expects to find again next time.
///
/// Three layers, in the order `distribution.md` §4 gives them: the sample's own fallback,
/// the `room:config.main` record its package carries, and `settings.fset` in the user's data
/// directory. The **origin** of each resolved value is kept rather than discarded, because a
/// content reload may move a default and must not move something the player chose.
///
/// `app.settings.File` owns the part that is the same for every application — where the file
/// is, whether this run may write it, and when a change is written. What is here is what is
/// this sample's: which fields exist, what counts as a usable value, and where one goes.
///
/// Two rules about when this is live at all, each with its own reason:
///
///   * A **headless** run neither reads nor applies preferences. It has no window to size
///     and no audible mixer, so reading them would be a hidden input with no visible effect
///     — exactly what I9 objects to, and it would make a scripted run depend on whatever
///     happens to be saved on the machine running it.
///   * A **frame-budgeted** run never writes them (§4). A budget marks a run nobody is
///     watching, and such a run must leave a person's choices exactly as it found them.
const Preferences = struct {
    file: app.settings.File = .{},
    /// The packages a version 1 file had enabled, which this start moves into the first
    /// profile (`mod-management.md` §6). Empty unless this run converted such a file.
    carried: app.settings.IdSet = .{},
    /// The profile the file names; after `attachProfiles`, the one the next start uses, or
    /// null while that is a fresh profile no file holds yet.
    profile: ?u32 = null,

    width: app.settings.Resolved(u32) = .{ .value = fallback_width, .origin = .fallback },
    height: app.settings.Resolved(u32) = .{ .value = fallback_height, .origin = .fallback },
    volume: app.settings.Resolved(f32) = .{ .value = fallback_volume, .origin = .fallback },

    /// The application's own settings schema. Held here rather than registered with the
    /// content store: preferences are not content, carry no manifest and are not merged
    /// (ADR-0031). `app.settings` validates and encodes against it.
    ///
    /// **Version 2 (M14):** the enabled packages left for a profile of their own, in the
    /// player's order, and the active profile's key arrived (ADR-0040).
    const schema: data.Schema = .{
        .id = data.SchemaId.parse("room:preferences") catch unreachable,
        .version = 2,
        .fields = &.{
            .{ .name = "window_width", .type = .u32, .presence = .optional },
            .{ .name = "window_height", .type = .u32, .presence = .optional },
            .{ .name = "master_volume", .type = .f32, .presence = .optional },
            .{ .name = "profile", .type = .u32, .presence = .optional },
        },
    };

    /// Version 1, exactly as M9 shipped it, so that a file it wrote is still read.
    const schema_v1: data.Schema = .{
        .id = schema.id,
        .version = 1,
        .fields = &.{
            .{ .name = "window_width", .type = .u32, .presence = .optional },
            .{ .name = "window_height", .type = .u32, .presence = .optional },
            .{ .name = "master_volume", .type = .f32, .presence = .optional },
            .{ .name = "enabled", .type = .{ .list = &.string }, .presence = .optional },
        },
    };

    const migrations = [_]app.settings.Migration{.{ .from = schema_v1, .convert = fromVersion1 }};

    /// Version 1 to 2: the window and the volume carry over as they were. The enabled list
    /// has no field to go to; `open` reads it from the old file, and `attachProfiles` moves
    /// it into the first profile.
    fn fromVersion1(_: std.mem.Allocator, old: []const ?data.Value, new: []?data.Value) std.mem.Allocator.Error!void {
        @memcpy(new[0..3], old[0..3]);
    }

    /// The package's own defaults, as an ordinary record a mod can override.
    const record_id = "room:config.main";

    /// What the sample knows without any content at all. Not a duplicate of the record:
    /// these are the values that keep the hall openable when the package is missing.
    const fallback_width: u32 = 1280;
    const fallback_height: u32 = 720;
    const fallback_volume: f32 = 1;

    /// §5's usable bounds. Narrower than what the codec allows, because a window smaller
    /// than this cannot hold the card and one larger is past what any display reports.
    const min_size: u32 = 320;
    const max_size: u32 = 8192;

    /// How many packages a version 1 selection may name, as version 1 bounded it.
    const max_carried = 64;

    fn open(
        gpa: std.mem.Allocator,
        os: *platform.os.Os,
        headless: bool,
        budgeted: bool,
    ) std.mem.Allocator.Error!Preferences {
        if (headless) return .{};

        var self: Preferences = .{
            .file = try app.settings.File.open(gpa, os, schema, .{ .persist = !budgeted, .migrations = &migrations }),
        };
        if (self.file.older(gpa, schema_v1)) |v1| {
            self.carried = try app.settings.IdSet.read(gpa, v1, "enabled", max_carried);
        }
        if (self.file.layer(schema)) |layer| {
            const index = schema.fieldIndex("profile").?;
            const key = (layer.fields.intAt(index) catch null) orelse null;
            self.profile = if (key) |k| std.math.cast(u32, k) else null;
        }
        log.info("preferences: {t}, profile {?d}, {d} package(s) carried from version 1", .{
            self.file.state(), self.profile, self.carried.ids.len,
        });
        return self;
    }

    fn deinit(self: *Preferences, gpa: std.mem.Allocator) void {
        self.carried.deinit(gpa);
        self.file.deinit(gpa);
        self.* = .{};
    }

    /// Starts `mods` from the profile this file names, falling back as ADR-0040 says, and
    /// finishes the version 1 → 2 conversion: packages version 1 enabled become the first
    /// profile, "Default", in the content-id order version 1 kept them. That happens only
    /// when no profile exists yet, so a second start before settings are saved creates
    /// nothing twice. A run that does not write keeps it in memory.
    ///
    /// A run with no user data (every headless one) has no profiles and starts with none.
    fn attachProfiles(self: *Preferences, gpa: std.mem.Allocator, os: *platform.os.Os, mods: *app.ModSet) !void {
        if (self.file.dir.len == 0) return;
        const store = app.profiles.Store.open(gpa, os, self.file.dir, self.file.persist) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                log.warn("profiles are unavailable ({t})", .{err});
                return;
            },
        };
        try mods.attachProfiles(store, self.profile, .{ .name = "Default", .enabled = self.carried.ids });
        if (self.carried.ids.len != 0 and self.file.persist) {
            mods.saveFresh() catch |err| log.warn("the first profile could not be written ({t}); it is kept for this run", .{err});
        }
        self.profile = if (mods.savedIsFresh()) null else mods.savedProfile();
    }

    /// Resolves every value the player has not already chosen in this session.
    ///
    /// Called once after content is loaded and again after every content reload. A field
    /// whose origin is already `.user` is left alone, which is §5's rule made literal: a
    /// reload may move a default and may not move a choice.
    fn resolve(self: *Preferences, engine: *app.Engine) void {
        const record = engine.store.lookup(core.ContentId.fromString(record_id));
        const content: ?app.settings.Layer = if (record) |r|
            .{ .schema = r.schema, .fields = r.fields, .origin = .content }
        else
            null;
        self.resolveFrom(content);
    }

    /// `resolve`, with the content layer already found.
    fn resolveFrom(self: *Preferences, content: ?app.settings.Layer) void {
        const layers = [_]?app.settings.Layer{ content, self.file.layer(schema) };

        if (!self.width.isUser())
            self.width = app.settings.resolveInt(u32, "window_width", fallback_width, min_size, max_size, &layers);
        if (!self.height.isUser())
            self.height = app.settings.resolveInt(u32, "window_height", fallback_height, min_size, max_size, &layers);
        if (!self.volume.isUser())
            self.volume = app.settings.resolveFloat(f32, "master_volume", fallback_volume, 0, 1, &layers);
    }

    /// Puts the resolved values where they are visible, through interfaces that already
    /// existed. Nothing here is a new engine capability.
    fn apply(self: *Preferences, engine: *app.Engine, mixer: ?*audio.Mixer) void {
        if (mixer) |m| m.setMasterGain(self.volume.value);

        const info = engine.windowInfo() orelse return;
        if (info.logical_size.width == self.width.value and info.logical_size.height == self.height.value) return;
        engine.setWindowSize(.{ .width = self.width.value, .height = self.height.value }) catch |err| {
            // A tiling compositor declines, and so does a window manager with its own
            // ideas. What the window actually is then becomes the truth, and the resize
            // event that follows records it.
            log.info("the window manager kept its own size ({t})", .{err});
        };
    }

    /// A resize the user performed. Our own `setWindowSize` echoes back as one of these,
    /// which is why a size equal to what is already resolved changes nothing.
    fn noteResize(self: *Preferences, size: platform.Size) void {
        const width = std.math.cast(u32, size.width) orelse return;
        const height = std.math.cast(u32, size.height) orelse return;
        if (width == self.width.value and height == self.height.value) return;
        if (width < min_size or width > max_size) return;
        if (height < min_size or height > max_size) return;

        self.width = .{ .value = width, .origin = .user };
        self.height = .{ .value = height, .origin = .user };
        self.file.touch();
    }

    /// The profile the next start uses, recorded when the mod screen applies one. Written at
    /// once rather than when things settle: the profile file already says what to load, and
    /// a crash in between would start the next run from the previous one.
    fn noteProfile(self: *Preferences, gpa: std.mem.Allocator, key: u32) void {
        self.profile = key;
        self.file.touch();
        self.flush(gpa);
    }

    fn noteVolume(self: *Preferences, value: f32) void {
        if (!std.math.isFinite(value)) return;
        const chosen = std.math.clamp(value, 0, 1);
        if (self.volume.isUser() and self.volume.value == chosen) return;
        self.volume = .{ .value = chosen, .origin = .user };
        self.file.touch();
    }

    /// What gets written: the player's own choices, and nothing else.
    ///
    /// A value still coming from content is deliberately left absent. Writing it back would
    /// freeze it — the package that supplied it could never change it again, because the
    /// file would outrank it forever after.
    fn values(self: *const Preferences) [4]?data.Value {
        return .{
            if (self.width.isUser()) data.Value{ .int = self.width.value } else null,
            if (self.height.isUser()) data.Value{ .int = self.height.value } else null,
            if (self.volume.isUser()) data.Value{ .float = self.volume.value } else null,
            if (self.profile) |key| data.Value{ .int = key } else null,
        };
    }

    fn tick(self: *Preferences, gpa: std.mem.Allocator) void {
        const chosen = self.values();
        self.file.tick(gpa, schema, &chosen);
    }

    fn flush(self: *Preferences, gpa: std.mem.Allocator) void {
        const chosen = self.values();
        self.file.flush(gpa, schema, &chosen);
    }
};

/// The window's icon: an asset of this package's own `icon` kind, named by `window_icon` in
/// `room:config.main`, so a package loaded after this one can change it (`vulkan.md` §9).
///
/// The engine supplies no icon and decodes none for a window. The sample registers a loader for
/// its own kind, as a mod adding an asset kind would (I6), decodes the PNG with Foundry's own
/// decoder, lends the pixels to the window for one call and releases the image. Every failure
/// is the package's or the window system's, so it is reported and the window keeps its default.
const WindowIcon = struct {
    const schema = data.SchemaId.parse("room:icon") catch unreachable;

    fn apply(engine: *app.Engine) void {
        const config = engine.store.lookup(core.ContentId.fromString(Preferences.record_id)) orelse return;
        const field = config.schema.fieldIndex("window_icon") orelse return;
        const id = (config.fields.idAt(field) catch null) orelse return;

        engine.assets.registerLoader(engine.gpa, loader) catch |err| {
            log.warn("window icon: no loader ({t})", .{err});
            return;
        };
        defer _ = engine.assets.unregisterLoader(engine.gpa, schema);
        const handle = engine.assets.acquireOf(engine.gpa, id, schema) catch |err| {
            log.warn("window icon {f} did not load ({t}); the window keeps its default", .{ id, err });
            return;
        };
        defer engine.assets.release(handle);

        const image: *const asset.Image = @ptrCast(@alignCast(engine.assets.payloadOf(handle).?.pointer().?));
        engine.setWindowIcon(.{
            .width = image.width,
            .height = image.height,
            .stride = @intCast(image.strideBytes()),
            .pixels = image.pixels,
        }) catch |err| {
            log.warn("window icon {f} refused ({t}); the window keeps its default", .{ id, err });
            return;
        };
        log.info("window icon: {f}, {d}x{d}", .{ id, image.width, image.height });
    }

    const loader: asset.Loader = .{ .schema = schema, .load = load, .unload = unload };

    fn load(ctx: ?*anyopaque, gpa: std.mem.Allocator, record: asset.Record, bytes: []const u8) asset.LoadError!asset.Payload {
        _ = ctx;
        _ = record;
        const image = try gpa.create(asset.Image);
        errdefer gpa.destroy(image);
        // Bounded by what a window accepts, so an oversized image is refused before it is
        // expanded rather than after.
        image.* = asset.png.decode(gpa, bytes, .{
            .max_dimension = platform.WindowIcon.max_dimension,
        }) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.UnsupportedImage => error.UnsupportedVersion,
            error.ImageTooLarge => error.LoadFailed,
            error.InvalidImage => error.InvalidAsset,
        };
        return .fromPointer(image);
    }

    fn unload(ctx: ?*anyopaque, gpa: std.mem.Allocator, payload: asset.Payload) void {
        _ = ctx;
        const image: *asset.Image = @ptrCast(@alignCast(payload.pointer().?));
        image.deinit(gpa);
        gpa.destroy(image);
    }
};

/// A headless build has no window and no way to deliver a quit event, so it bounds itself.
///
/// **A cap on the walk, not its length**: the run quits the moment the autopilot steps out
/// of the hall, and this is only how long it is allowed to take. Generous, because the
/// null platform's clock advances a millisecond a frame and the hall is a minute's walk —
/// a run that stopped halfway would prove the sample starts and nothing at all about
/// whether it can be finished, which is the one thing this run is for.
const default_headless_frames: u64 = 60000;

/// What this build is, for the head of a session's log (`distribution.md` §4).
///
/// Assembled by the application, because none of it is the engine's to know: the ABI's
/// version is not a product version, and a header that guessed would be wrong on the one
/// build somebody asks about.
fn buildIdentity() app.diagnostics.Build {
    return .{
        .application = "Foundry Room",
        .version = product_version,
        .revision = build_options.revision,
        .target = @tagName(builtin.target.cpu.arch) ++ "-" ++ @tagName(builtin.target.os.tag),
        .platform_backend = @tagName(platform.backend),
        .rhi_backend = @tagName(rhi.backend),
        .optimize = @tagName(builtin.mode),
    };
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    const env = try app.environment(gpa, init);
    defer gpa.free(env);

    var os = try platform.os.Os.init(gpa, .{ .env = env, .app_name = app_name });
    defer os.deinit();

    // **Before settings, before discovery, before the engine.** The failures worth keeping
    // evidence of are exactly the ones that happen before there is an engine to ask, so the
    // session is the first thing that exists (`distribution.md` §10).
    //
    // A frame-budgeted or headless run keeps nothing, by the rule Step 2 set for
    // preferences: a scripted run must not depend on — or write to — whatever is on the
    // machine running it (I9). `FOUNDRY_ROOM_DIAGNOSTICS` opts one back in, which is how a
    // scripted run can demonstrate the thing at all.
    const budgeted = envValue(env, "FOUNDRY_ROOM_FRAMES") != null or platform.backend == .null;
    const keep = !budgeted or envValue(env, "FOUNDRY_ROOM_DIAGNOSTICS") != null;
    const session = try app.diagnostics.Session.open(gpa, os, buildIdentity(), .{ .enabled = keep });
    defer session.deinit();
    if (session.logPath()) |leaf| {
        // **Relative, deliberately.** The absolute path runs through this user's home
        // directory, and this line is captured into the very file it names — §10 says a log
        // does not collect home paths, and the easiest way to keep that true is not to
        // write one. Where `logs/` lives is in the shipping guide.
        log.info("this session's log: {s}/{s}", .{ app.diagnostics.dir_name, leaf });
    }

    run(gpa, env, os, session) catch |err| {
        // §10: a concise named cause, and where to find the rest, before a nonzero exit.
        log.err("{s}: {t}", .{ stoppedAt(session), err });
        if (session.logPath()) |leaf| {
            log.err("what happened is in {s}/{s}, under this application's data directory", .{
                app.diagnostics.dir_name, leaf,
            });
        }
        session.finish(.failed);
        return err;
    };
    session.finish(.clean);
}

fn run(
    gpa: std.mem.Allocator,
    env: []const platform.os.EnvVar,
    discovery_os: *platform.os.Os,
    session: *app.diagnostics.Session,
) !void {
    const headless = platform.backend == .null;

    // **Discovery happens before the engine exists**, which is not an accident of ordering:
    // finding out what is installed must not require deciding what to load, because what to
    // load is the answer (`public-abi.md` §13, phase 1). So the sample opens its own `Os`,
    // asks where content lives, discovers, resolves — and only then builds an engine, which
    // is handed both the directory and the order so the two cannot disagree.
    session.setStage(.discovery);
    const content_dir = try installedContentDir(gpa, discovery_os);
    defer gpa.free(content_dir);

    // **Before discovery**, because the set of packages a player enabled is one of the
    // things kept here (`distribution.md` §4, startup order). A budgeted run reads them and
    // never writes them; a headless one does neither.
    const budgeted = envValue(env, "FOUNDRY_ROOM_FRAMES") != null or headless;
    var prefs = try Preferences.open(gpa, discovery_os, headless, budgeted);
    defer prefs.deinit(gpa);

    // An ordinary windowed run considers the user's installed packages. A headless bar
    // run has deliberately read no user preferences (Step 2), so it also avoids ambient
    // user packages unless the caller explicitly supplies the package-list input.
    const include_user_packages = !headless or envValue(env, "FOUNDRY_ROOM_PACKAGES") != null;
    var mods = try openMods(
        gpa,
        discovery_os,
        content_dir,
        env,
        &prefs,
        include_user_packages,
        session,
    );
    defer mods.deinit();
    // Borrowed from the set, which outlives the engine's copy of them.
    const packages = try mods.contentPackages(gpa);
    defer gpa.free(packages);

    session.setStage(.startup);
    var engine = try app.Engine.init(gpa, .{
        .env = env,
        .app_name = "foundry-room",
        .log_level = .info,
        .headless = headless,
        .workers = workersFrom(env),
        .tick_rate_hz = 60,
        .window = .{
            .title = "The Long Hall",
            .logical_width = 1280,
            .logical_height = 720,
            .surface = app.window_surface,
        },
        .content_dir = content_dir,
        .content = packages,
    });
    defer engine.deinit();

    var room = try Room.init(gpa, engine.gpu, engine.jobs());
    defer room.deinit(engine);
    room.prefs = &prefs;
    try room.load(engine);
    room.attachMods(engine, &mods);

    // §4 step 4: the built-in fallback, then the package's own record, then whatever the
    // player saved — resolved once content is loaded, and applied through the interfaces
    // that already existed, before the first ordinary frame.
    prefs.resolve(engine);
    prefs.apply(engine, room.mixer);
    WindowIcon.apply(engine);
    room.volume = prefs.volume.value;
    log.info("window {d}x{d} ({t}), volume {d:.2} ({t})", .{
        prefs.width.value,  prefs.height.value,  prefs.width.origin,
        prefs.volume.value, prefs.volume.origin,
    });

    // Nobody can hold a key in a headless run, so it drives itself. A windowed run can opt
    // in, which is what makes the scripted path and the played path the same path.
    room.autopilot = headless or engine.os.envVar("FOUNDRY_ROOM_AUTOPILOT") != null;

    // The overlay starts hidden and F1 shows it. `FOUNDRY_ROOM_OVERLAY` starts it open, for
    // the same reason the autopilot exists: a path nobody can reach in a scripted run is a
    // path a scripted run proves nothing about, and this one is the second consumer's — the
    // whole point of the room adopting it.
    room.overlay_open = engine.os.envVar("FOUNDRY_ROOM_OVERLAY") != null;
    // `FOUNDRY_ROOM_MODS` starts with the mod screen open, for the same reason: a screen
    // nobody can hold open in a scripted run is one no capture of it can be taken of.
    if (engine.os.envVar("FOUNDRY_ROOM_MODS") != null) room.openScreen();

    const frame_limit = frameLimit(engine, headless);

    if (headless) {
        log.info("headless build ({t} backend): running {d} frames on autopilot", .{
            platform.backend, frame_limit.?,
        });
    } else {
        const info = engine.windowInfo().?;
        log.info("window: {d}x{d} points, {d}x{d} pixels, scale {d:.2}", .{
            info.logical_size.width, info.logical_size.height,
            info.pixel_size.width,   info.pixel_size.height,
            info.scale,
        });
        log.info("light every lamp in the hall. wasd or the arrows walk, a click sends the walker there, tab opens the card and m the mods; escape closes either, or quits", .{});
        if (room.autopilot) log.info("autopilot is on; the walker finds them itself", .{});
    }

    session.setStage(.running);
    while (!engine.shouldQuit()) {
        engine.beginFrame();

        // Immediately after `beginFrame`, which is where a hot reload happens. Anything the
        // sample derived from content is derived again here, before the frame reads it.
        room.refresh(engine);

        // Text is the one event the room reads. The rest are drained so the window keeps
        // answering, which is what they were always for.
        room.typed_len = 0;
        while (engine.nextEvent()) |ev| room.noteEvent(ev);

        // **Described before anything else looks at the pointer**, so that by the time the
        // hall is asked whether a click was meant for it, the card has already answered.
        // That order is the whole of what a game has to get right here, and it is why
        // these two lines are next to each other rather than one at each end of the frame.
        try room.describeUi(engine);
        room.command(engine);

        while (engine.nextStep()) |step| room.step(step);

        // After the steps, because the keyboard half of the rule is decided inside one.
        room.auditCapture();

        // A finished headless run has nothing left to prove, and the frame cap is a bound
        // on how long the walk may take rather than how long it must.
        if (headless and room.finished) engine.requestQuit();

        room.present(engine);
        try room.submit(engine);

        var skipped = false;
        engine.renderFrame(.{ .label = "room", .clear = room.clearColor() }, &room.renderer) catch |err| {
            // Only an image that is not there this frame — a minimised or occluded window — is
            // skipped. Anything else ends the run, and the session records a failure rather
            // than a clean exit (ADR-0035).
            if (!app.Engine.frameSkippable(err)) {
                log.err("frame {d} failed: {t}", .{ engine.frame_index, err });
                return err;
            }
            skipped = true;
        };

        engine.endFrame();

        // A change that has stopped changing gets written. Never inside the frame that
        // made it, so a drag costs one write rather than one per frame.
        prefs.tick(gpa);

        // Once a frame, and outside the log lock: `drainSession` copies under it and this
        // writes after it, so a slow disk never stalls a thread that is trying to log (§10).
        session.drain();

        // A windowed Metal build is paced by the display. The null backend has no swapchain
        // to wait on and would otherwise spin as fast as the CPU allows.
        if (!headless and rhi.backend == .null) engine.os.sleep(.fromMillis(2));

        // Nor does a skipped frame, which presented nothing: a minimised Vulkan window would
        // otherwise spin a core. One simulation step, after the frame's own work, is a little
        // under the rate a presenting frame gives.
        if (skipped) engine.os.sleep(engine.step_delta);

        if (frame_limit) |limit| {
            if (engine.frame_index >= limit) break;
        }
    }

    // A normal shutdown, which is the other moment §6 names. A fatal exit reaches none of
    // this, deliberately: there is nothing trustworthy to write from a broken process.
    session.setStage(.shutdown);
    prefs.flush(gpa);

    // What a scripted run has to say for itself. "Finished" is the only line here that
    // means the sample is completable; the rest is how far it got.
    const at = room.playerAt() orelse core.math.Vec2.zero;
    log.info("{s} at ({d:.0}, {d:.0}) after {d} frames, {d} ticks: {d} of {d} lamps lit, door {s}, {d} contact(s), {d} sound(s) started", .{
        if (room.finished) "finished" else "stopped",
        at.x,
        at.y,
        engine.frame_index,
        engine.stepper.tick,
        room.lit,
        room.lamps,
        if (room.doors.items.len == 0) "open" else "shut",
        room.contacts,
        room.sounds_played,
    });

    // Every span's median, the report the sandbox makes too (`jobs-and-threading.md` §8).
    // Present only when the engine profiled, which by default is a Debug build.
    if (engine.profiler()) |recorder| {
        if (core.profile.spanMedians(recorder, gpa)) |medians| {
            defer gpa.free(medians);
            for (medians) |m| {
                log.info("span '{s}': median {d:.3}ms over {d} of {d} frames", .{
                    recorder.nameOf(m.name),
                    @as(f32, @floatFromInt(m.median_ns)) / @as(f32, @floatFromInt(core.time.ns_per_ms)),
                    m.frames,
                    recorder.frameCount(),
                });
            }
        } else |_| {
            // A summary that cannot allocate at exit says less, and nothing depends on it.
        }
    }

    // The other thing a scripted run is for. "0 failures" is the line that says the hall
    // never acted on an input the card had taken (`auditCapture`); the counts either side
    // of it are how much of a chance it had to.
    log.info("card: opened {d} time(s), took {d} click(s), name '{s}'; hall took {d} walk command(s), {d} capture failure(s)", .{
        room.card_opens,
        room.clicks_taken,
        room.name[0..room.name_len],
        room.walk_commands,
        room.capture_failures,
    });
    log.info("mods: screen opened {d} time(s), {d} change(s) made, {d} revert(s), pending selection {s}", .{
        room.screen_opens,
        room.screen.changes,
        room.screen.reverts,
        if (mods.changed()) "changed" else "as saved",
    });
    if (room.capture_failures != 0) log.err("capture is broken: see the lines above", .{});
}

/// The build chooses one installation layout. There is no fallback search from a bundle to
/// a loose tree: a signed application reading some parent directory by accident is exactly
/// the ambient authority `distribution.md` §7 excludes.
fn installedContentDir(gpa: std.mem.Allocator, os: *platform.os.Os) ![]u8 {
    if (!build_options.bundle_layout) return app.contentDirOf(gpa, os, null);

    const executable_dir = try os.executableDirAlloc(gpa);
    defer gpa.free(executable_dir);
    if (!std.mem.eql(u8, std.fs.path.basename(executable_dir), "MacOS")) {
        log.err("this build requires the macOS application layout", .{});
        return error.ContentUnavailable;
    }
    const contents = std.fs.path.dirname(executable_dir) orelse return error.ContentUnavailable;
    if (!std.mem.eql(u8, std.fs.path.basename(contents), "Contents")) return error.ContentUnavailable;
    return platform.os.joinPath(gpa, &.{ contents, "Resources", "content" });
}

/// A frame cap, from `FOUNDRY_ROOM_FRAMES`, or the headless default.
fn frameLimit(engine: *app.Engine, headless: bool) ?u64 {
    if (engine.os.envVar("FOUNDRY_ROOM_FRAMES")) |text| {
        if (std.fmt.parseInt(u64, std.mem.trim(u8, text, " "), 10) catch null) |value| {
            if (value > 0) return value;
        }
        log.warn("FOUNDRY_ROOM_FRAMES is not a positive number; ignoring it", .{});
    }
    return if (headless) default_headless_frames else null;
}

/// Everything the room is, read from content rather than written here.
const Settings = struct {
    sheet: core.ContentId,
    font: core.ContentId,
    /// Where the font's texture keeps solid texels for the UI's rectangles, or null for the
    /// renderer's blank. Checked against the texture when it is resolved, not here.
    font_solid: ?app.UiSolidPatch,
    map: core.ContentId,
    columns: u32,
    rows: u32,
    start_col: u32,
    start_row: u32,
    zoom: f32,
    player_size: f32,
    player_speed: f32,
    player_walk: core.ContentId,
    player_idle: core.ContentId,
    step_sound: core.ContentId,
    bump_sound: core.ContentId,
    chime_sound: core.ContentId,
    open_sound: core.ContentId,
    hum_sound: core.ContentId,
    title: []const u8,
    hint: []const u8,
    won: []const u8,
    lamp_label: []const u8,
    card_title: []const u8,
    name_label: []const u8,
    volume_label: []const u8,
    close_label: []const u8,
    walker_name: []const u8,

    const id = "room:settings.main";

    /// What the sample draws when its own package is missing or malformed.
    ///
    /// **Not a duplicate of the content, and deliberately unattractive.** Nothing here
    /// names an asset, so a run that falls back to it draws an empty hall and says why —
    /// which is a diagnosable failure rather than a sample that mysteriously looks wrong.
    const fallback: Settings = .{
        .sheet = .none,
        .font = .none,
        .font_solid = null,
        .map = .none,
        .columns = 4,
        .rows = 4,
        .start_col = 0,
        .start_row = 0,
        .zoom = 3,
        .player_size = 11,
        .player_speed = 74,
        .player_walk = .none,
        .player_idle = .none,
        .step_sound = .none,
        .bump_sound = .none,
        .chime_sound = .none,
        .open_sound = .none,
        .hum_sound = .none,
        .title = "",
        .hint = "",
        .won = "",
        .lamp_label = "lamps lit",
        .card_title = "",
        .name_label = "",
        .volume_label = "",
        .close_label = "",
        .walker_name = "",
    };

    fn read(engine: *app.Engine) Settings {
        const record = engine.store.lookup(core.ContentId.fromString(id)) orelse {
            log.err("'{s}' is not in any loaded package; there is no room to walk", .{id});
            return fallback;
        };
        const start = cellField(record, "start", .{ 0, 0 });

        return .{
            .sheet = idField(record, "sheet"),
            .font = idField(record, "font"),
            .font_solid = patchField(record, "font_solid"),
            .map = idField(record, "map"),
            .columns = @max(intField(record, "columns", 4), 1),
            .rows = @max(intField(record, "rows", 4), 1),
            .start_col = start[0],
            .start_row = start[1],
            .zoom = floatField(record, "zoom", fallback.zoom),
            .player_size = floatField(record, "player_size", fallback.player_size),
            .player_speed = floatField(record, "player_speed", fallback.player_speed),
            .player_walk = idField(record, "player_walk"),
            .player_idle = idField(record, "player_idle"),
            .step_sound = idField(record, "step_sound"),
            .bump_sound = idField(record, "bump_sound"),
            .chime_sound = idField(record, "chime_sound"),
            .open_sound = idField(record, "open_sound"),
            .hum_sound = idField(record, "hum_sound"),
            .title = stringField(record, "title", ""),
            .hint = stringField(record, "hint", ""),
            .won = stringField(record, "won", ""),
            .lamp_label = stringField(record, "lamp_label", fallback.lamp_label),
            .card_title = stringField(record, "card_title", ""),
            .name_label = stringField(record, "name_label", ""),
            .volume_label = stringField(record, "volume_label", ""),
            .close_label = stringField(record, "close_label", ""),
            .walker_name = stringField(record, "walker_name", ""),
        };
    }

    fn intField(record: data.store.Record, name: []const u8, fallback_value: u32) u32 {
        const index = record.schema.fieldIndex(name) orelse return fallback_value;
        const value = (record.fields.intAt(index) catch null) orelse return fallback_value;
        if (value < 0 or value > std.math.maxInt(u32)) return fallback_value;
        return @intCast(value);
    }

    /// A finite, positive number, or the fallback. A length, a speed and a zoom are all
    /// three of those, and zero and NaN are none of them — content is untrusted, including
    /// our own, and this is the sample answering for it at the boundary (CLAUDE.md §7).
    fn floatField(record: data.store.Record, name: []const u8, fallback_value: f32) f32 {
        const index = record.schema.fieldIndex(name) orelse return fallback_value;
        const value = (record.fields.floatAt(index) catch null) orelse return fallback_value;
        const narrowed: f32 = @floatCast(value);
        if (!std.math.isFinite(narrowed) or !(narrowed > 0)) return fallback_value;
        return narrowed;
    }

    fn boolField(record: data.store.Record, name: []const u8, fallback_value: bool) bool {
        const index = record.schema.fieldIndex(name) orelse return fallback_value;
        return (record.fields.boolAt(index) catch null) orelse fallback_value;
    }

    fn stringField(record: data.store.Record, name: []const u8, fallback_value: []const u8) []const u8 {
        const index = record.schema.fieldIndex(name) orelse return fallback_value;
        return (record.fields.stringAt(index) catch null) orelse fallback_value;
    }

    fn idField(record: data.store.Record, name: []const u8) core.ContentId {
        const index = record.schema.fieldIndex(name) orelse return .none;
        return (record.fields.idAt(index) catch null) orelse .none;
    }

    /// A `[x y width height]` patch of solid texels in the font's texture, or null.
    ///
    /// **Absent means the renderer's blank**, which is right for any font without one. A list
    /// that is not four whole, non-negative numbers is reported and ignored rather than half
    /// read; whether the patch lies inside the texture is decided against the texture as
    /// loaded (`app.uiSolidRegion`), which a record cannot see.
    fn patchField(record: data.store.Record, name: []const u8) ?app.UiSolidPatch {
        const index = record.schema.fieldIndex(name) orelse return null;
        const list = (record.fields.listAt(index) catch null) orelse return null;
        if (list.len != 4) return badPatch(name);
        var values: [4]u32 = undefined;
        for (&values, 0..) |*value, i| {
            const raw = (list.intAt(@intCast(i)) catch null) orelse return badPatch(name);
            if (raw < 0 or raw > std.math.maxInt(u32)) return badPatch(name);
            value.* = @intCast(raw);
        }
        return .{ .x = values[0], .y = values[1], .width = values[2], .height = values[3] };
    }

    fn badPatch(name: []const u8) ?app.UiSolidPatch {
        log.warn("'{s}' is not four whole numbers, x y width height; the UI's rectangles use the renderer's blank", .{name});
        return null;
    }

    /// A two-element `[u32]` — a column and a row, or a width and a height.
    ///
    /// A list shorter than two is content that means nothing rather than content that means
    /// zero, so the fallback is returned whole rather than half-filled.
    fn cellField(record: data.store.Record, name: []const u8, fallback_value: [2]u32) [2]u32 {
        const index = record.schema.fieldIndex(name) orelse return fallback_value;
        const list = (record.fields.listAt(index) catch null) orelse return fallback_value;
        if (list.len < 2) return fallback_value;
        var out = fallback_value;
        for (0..2) |i| {
            const value = (list.intAt(@intCast(i)) catch null) orelse return fallback_value;
            if (value < 0 or value > std.math.maxInt(u32)) return fallback_value;
            out[i] = @intCast(value);
        }
        return out;
    }
};

/// One frame of pointer, whoever produced it.
///
/// The device fills this in for a played run and `Script` fills it in for a scripted one,
/// and everything downstream — the kernel, the capture check, the walk command — reads only
/// this. A scripted click that took a shortcut past the kernel would prove nothing about
/// the click a person makes.
const Pointer = struct {
    /// Screen points, +Y down, the same space `render2d.ViewId.screen` draws in.
    at: core.math.Vec2 = .zero,
    pressed: bool = false,
    held: bool = false,
    released: bool = false,
};

/// What a scripted run does with the card.
///
/// **A capture check nobody performs is a capture check nobody has.** The room already
/// answers "can this hall be finished" without a person holding a key; capture is the same
/// kind of claim, so the autopilot opens the card, types into it, presses its empty half
/// and clicks its way out again — and the run reports what the card took and whether the
/// hall ever acted on any of it.
///
/// The frame numbers are a schedule and nothing more. They are spaced so that a control is
/// hot before it is pressed, and so the card is open long enough to type a name into it at
/// a character every other frame.
const Script = struct {
    /// The first visit, and how often one comes round again. Far enough apart that most of
    /// the run is a walk with no card on it at all.
    const first: u64 = 240;
    const period: u64 = 900;
    const length: u64 = 150;

    /// Where the pointer waits between presses: outside the window, which is where a
    /// pointer nobody is holding is.
    const parked: core.math.Vec2 = .init(-1, -1);

    const Aim = enum { name, surface, close };

    const presses = [_]struct { at: u64, aim: Aim }{
        // The name field, so what is typed next has somewhere to go.
        .{ .at = 12, .aim = .name },
        // The card's own empty half. Nothing there is a widget, which is the case a game
        // gets wrong first and the reason `Context.pointer_blocked` exists.
        .{ .at = 62, .aim = .surface },
        // And out again, through the button.
        .{ .at = 104, .aim = .close },
    };

    const clears_at: u64 = 18;
    const types_from: u64 = 20;
    const types_every: u64 = 2;

    /// How far into a visit `frame` is, or null when there is no visit on.
    fn phase(frame: u64) ?u64 {
        if (frame < first) return null;
        const f = (frame - first) % period;
        return if (f < length) f else null;
    }
};

/// What a scripted run does with the mod screen: one visit, between the card's first two.
///
/// It selects the first package that is a choice, looks at its conflicts, turns it off or on,
/// looks at the problems, reverts, and closes. So a scripted run changes a pending selection
/// and takes it back without saving, and every click it makes is one the hall must not also
/// act on. Each state is held for well over a second, so a capture of a windowed run can
/// find it.
const ScreenScript = struct {
    const first: u64 = 500;
    const length: u64 = 440;

    const Aim = enum { choice_row, conflicts, choice_toggle, problems, revert, close };

    const presses = [_]struct { at: u64, aim: Aim }{
        .{ .at = 12, .aim = .choice_row },
        .{ .at = 120, .aim = .conflicts },
        .{ .at = 220, .aim = .choice_toggle },
        .{ .at = 300, .aim = .problems },
        .{ .at = 380, .aim = .revert },
        .{ .at = 420, .aim = .close },
    };

    fn phase(frame: u64) ?u64 {
        if (frame < first or frame >= first + length) return null;
        return frame - first;
    }
};

/// The rectangle the next widget in a vertical region will occupy.
///
/// A cursor layout knows where a widget went by putting it there, so this is the same
/// arithmetic `Region.takeSize` is about to do. Only the script reads the result.
fn nextRow(remaining: core.math.Rect, line_height: f32) core.math.Rect {
    return .init(remaining.x, remaining.y, remaining.w, line_height);
}

/// A `render2d` font paired with the spacing the card lays it out with.
///
/// The **only** sanctioned way to build the kernel's metrics is `app.UiFont.metrics`, and
/// this is the sample's single producer of one, so the text the kernel measures and the
/// text the walker draws cannot be given different numbers (`ui.md` §8).
fn uiFontOf(font: render2d.BitmapFont) app.UiFont {
    return .{ .bitmap = .{ .font = font } };
}

/// What the card looks like **when no theme can be used**.
///
/// The card's look is content since M14: `room:ui.theme`, which states these same values
/// (ADR-0041). This stays as the fallback a theme that fails validation leaves in place — the
/// kernel has no style of its own, and `app` cannot reach `debug`'s — so a broken theme mod
/// costs a warning and the room's old look, never a failed frame (`mod-management.md` §10).
/// Warm and dim, like the hall.
fn cardStyle(font: app.UiFont) ui.Style {
    return .{
        .font = font.metrics(),
        .text_scale = 1.5,
        .line_height = 20,
        .padding = .init(10, 4),
        .spacing = 5,
        .separator_thickness = 1,

        .text = uiColor(255, 226, 180, 240),
        .text_dim = uiColor(150, 130, 110, 200),
        .surface = uiColor(10, 8, 6, 225),
        .control = uiColor(46, 38, 30, 235),
        .control_hot = uiColor(74, 60, 44, 245),
        .control_active = uiColor(110, 88, 60, 255),
        .accent = uiColor(255, 190, 110, 255),
    };
}

/// sRGB in, linear out — **above the seam, which is where the conversion belongs**.
///
/// `ui.Color` deliberately has no `srgb8` of its own: a second implementation of the
/// transfer function below the renderer is one that can silently disagree with it. So the
/// kernel takes linear light, and whoever writes a style converts here with the renderer's
/// own function.
fn uiColor(r: u8, g: u8, b: u8, a: u8) ui.Color {
    const c = render2d.Color.srgb8(r, g, b, a);
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
}

/// The one place that knows the map is upside down relative to the file that draws it.
///
/// Content places things by **column and row of the map as written**: row 0 is the first
/// row of `hall.grid`, which is the row at the top of the screen. The runtime grid is
/// Y-up with row 0 at the bottom — `asset.tilegrid` reverses once, at compile time, so the
/// map is not upside down on screen — and the world origin is the middle of the map,
/// because that is where this sample chose to put it.
///
/// Three coordinate conventions, and an author should meet exactly one of them. So the
/// conversion lives here, is used by everything that places anything, and is the only
/// arithmetic in the sample worth a test if the sample had one.
const Place = struct {
    /// The world-space centre of a span of cells whose **top-left** cell in the file is
    /// `(col, row)` and which covers `wide` by `tall` cells.
    fn of(map: *const Map, col: u32, row: u32, wide: u32, tall: u32) core.math.Vec2 {
        const w: f32 = @floatFromInt(@max(wide, 1));
        const h: f32 = @floatFromInt(@max(tall, 1));
        return .init(
            map.origin.x + (@as(f32, @floatFromInt(col)) + w / 2) * map.cell.x,
            // `height - row` is the top edge of the span counted from the bottom, and half
            // its height back down from there is its middle.
            map.origin.y + (@as(f32, @floatFromInt(map.height)) - @as(f32, @floatFromInt(row)) - h / 2) * map.cell.y,
        );
    }

    /// The world-space half-extents of a span of `wide` by `tall` cells.
    fn half(map: *const Map, wide: u32, tall: u32) core.math.Vec2 {
        return .init(
            @as(f32, @floatFromInt(@max(wide, 1))) * map.cell.x / 2,
            @as(f32, @floatFromInt(@max(tall, 1))) * map.cell.y / 2,
        );
    }
};

/// The map the room stands on: drawn by `render2d`, collided with by `physics2d`.
///
/// **The second sample to write this, and that is worth saying out loud.** Nothing in the
/// engine turns a `foundry:tilemap` into a drawable and a collider — `asset` reads the
/// records, the registry answers for the grid and the texture, and joining them is the
/// game's, by `tilemaps-and-collision.md` §11's design. That was a claim when one sample
/// had paid it. Two samples arriving at the same two hundred lines is the evidence that
/// every game will write them, which is an argument for the engine owning a
/// `render2d`-side helper that neither this sample nor that one should make on its own.
///
/// Every failure here is a log line and a smaller map, never a stopped frame.
const Map = struct {
    const Plane = struct {
        texture: asset.AssetHandle,
        grid: asset.AssetHandle,
        layer: render2d.TilemapLayer,
        /// The tileset's `solid` list, as the bitset `physics2d.Grid` wants. **Owned here,
        /// borrowed by the collision world**, which copies the descriptor and not the
        /// arrays — the rule that lets `physics2d` stay at L1 without learning what an
        /// asset is.
        solid: []u32,
        collision: physics2d.GridHandle,
    };

    planes: std.ArrayList(Plane) = .empty,
    width: u32 = 0,
    height: u32 = 0,
    origin: core.math.Vec2 = .zero,
    cell: core.math.Vec2 = .zero,

    fn center(self: *const Map) core.math.Vec2 {
        if (self.width == 0 or self.height == 0) return .zero;
        return .init(
            self.origin.x + @as(f32, @floatFromInt(self.width)) * self.cell.x / 2,
            self.origin.y + @as(f32, @floatFromInt(self.height)) * self.cell.y / 2,
        );
    }

    fn build(
        self: *Map,
        gpa: std.mem.Allocator,
        engine: *app.Engine,
        renderer: *render2d.Renderer,
        physics: *physics2d.World,
        id: core.ContentId,
    ) void {
        self.clear(gpa, engine, physics);
        if (id.isNone()) return;

        const record = engine.store.lookup(id) orelse {
            log.warn("no map '{f}' in any loaded package; there is nowhere to walk", .{id});
            return;
        };
        const map = asset.tilemap.readTilemap(record) catch |err| {
            log.warn("map '{f}' is not a map ({t})", .{ id, err });
            return;
        };
        const layers = asset.tilemap.layerIds(gpa, record) catch |err| {
            log.warn("map '{f}' layers could not be read ({t})", .{ id, err });
            return;
        };
        defer gpa.free(layers);

        self.width = map.width;
        self.height = map.height;
        self.cell = .init(map.cell_width, map.cell_height);
        // The middle of the map is the world origin. A property of this sample, not of
        // maps: `foundry:tilemap` says how big a map is and never where it sits.
        self.origin = .init(
            -@as(f32, @floatFromInt(map.width)) * self.cell.x / 2,
            -@as(f32, @floatFromInt(map.height)) * self.cell.y / 2,
        );

        for (layers) |layer_id| {
            const plane = self.readPlane(gpa, engine, renderer, physics, layer_id, map) orelse continue;
            self.planes.append(gpa, plane) catch {
                _ = physics.removeGrid(plane.collision);
                gpa.free(plane.solid);
                engine.assets.release(plane.texture);
                engine.assets.release(plane.grid);
                return;
            };
        }
        log.info("map '{f}': {d}x{d} cells of {d}x{d}, {d} layer(s)", .{
            id, map.width, map.height, self.cell.x, self.cell.y, self.planes.items.len,
        });
    }

    fn readPlane(
        self: *Map,
        gpa: std.mem.Allocator,
        engine: *app.Engine,
        renderer: *render2d.Renderer,
        physics: *physics2d.World,
        layer_id: core.ContentId,
        map: asset.tilemap.Tilemap,
    ) ?Plane {
        const layer_record = engine.store.lookup(layer_id) orelse {
            log.warn("map layer '{f}' is not in any loaded package; skipping it", .{layer_id});
            return null;
        };
        const layer = asset.tilemap.readLayer(layer_record) catch |err| {
            log.warn("map layer '{f}' could not be read ({t}); skipping it", .{ layer_id, err });
            return null;
        };
        const set_record = engine.store.lookup(layer.tileset) orelse {
            log.warn("layer '{f}' names tileset '{f}', which is not loaded", .{ layer_id, layer.tileset });
            return null;
        };
        const set = asset.tilemap.readTileset(set_record) catch |err| {
            log.warn("tileset '{f}' could not be read ({t})", .{ layer.tileset, err });
            return null;
        };

        const texture_asset = engine.assets.acquire(gpa, set.texture) catch |err| {
            log.warn("tileset texture '{f}' did not load ({t})", .{ set.texture, err });
            return null;
        };
        const grid_asset = engine.assets.acquire(gpa, layer.grid) catch |err| {
            log.warn("tile grid '{f}' did not load ({t})", .{ layer.grid, err });
            engine.assets.release(texture_asset);
            return null;
        };

        var solid: []u32 = &.{};
        var collision: physics2d.GridHandle = .none;
        var ok = false;
        defer if (!ok) {
            _ = physics.removeGrid(collision);
            gpa.free(solid);
            engine.assets.release(grid_asset);
            engine.assets.release(texture_asset);
        };

        const texture_payload = engine.assets.payloadOf(texture_asset) orelse return null;
        const region = renderer.textureRegion(texture_payload.asHandle(render2d.TextureHandle)) orelse {
            log.warn("tileset texture '{f}' is not a texture", .{set.texture});
            return null;
        };
        const grid_payload = engine.assets.payloadOf(grid_asset) orelse return null;
        const grid = asset.tilegrid.fromPayload(grid_payload);

        if (grid.width != map.width or grid.height != map.height) {
            log.warn("tile grid '{f}' is {d}x{d} but its map is {d}x{d}; skipping the layer", .{
                layer.grid, grid.width, grid.height, map.width, map.height,
            });
            return null;
        }

        // One `[]const u16`, borrowed twice, by two modules that cannot see each other.
        if (layer.collides) {
            solid = asset.tilemap.solidBitset(gpa, set_record) catch |err| {
                log.warn("tileset '{f}' solid list could not be read ({t})", .{ layer.tileset, err });
                return null;
            };
            collision = physics.addGrid(gpa, .{
                .origin = self.origin,
                .cell = self.cell,
                .width = grid.width,
                .height = grid.height,
                .tiles = grid.tiles,
                .solid = solid,
            }) catch |err| {
                log.warn("layer '{f}' could not be collided with ({t})", .{ layer_id, err });
                return null;
            };
        }

        ok = true;
        return .{
            .texture = texture_asset,
            .grid = grid_asset,
            .solid = solid,
            .collision = collision,
            .layer = .{
                .tiles = region,
                .tile_size = .{ .width = set.tile_width, .height = set.tile_height },
                .columns = set.columns,
                .map = grid.tiles,
                .width = grid.width,
                .height = grid.height,
                .origin = self.origin,
                .cell = self.cell,
                .empty = layer.empty,
                .layer = layer.order,
            },
        };
    }

    fn draw(self: *const Map, renderer: *render2d.Renderer) !void {
        for (self.planes.items) |plane| {
            renderer.drawTilemap(plane.layer) catch |err| switch (err) {
                error.InvalidTilemap, error.InvalidTexture => {},
                else => return err,
            };
        }
    }

    /// The grid leaves the collision world **before** its arrays are freed, because the
    /// world holds them by reference.
    fn clear(self: *Map, gpa: std.mem.Allocator, engine: *app.Engine, physics: *physics2d.World) void {
        for (self.planes.items) |plane| {
            _ = physics.removeGrid(plane.collision);
            gpa.free(plane.solid);
            engine.assets.release(plane.grid);
            engine.assets.release(plane.texture);
        }
        self.planes.clearRetainingCapacity();
        self.width = 0;
        self.height = 0;
        self.origin = .zero;
        self.cell = .zero;
    }

    fn deinit(self: *Map, gpa: std.mem.Allocator, engine: *app.Engine, physics: *physics2d.World) void {
        self.clear(gpa, engine, physics);
        self.planes.deinit(gpa);
    }
};

/// One animation clip, read out of a `room:clip` record.
///
/// A plain copy rather than a borrowed `Record`: a content reload frees the package bytes a
/// record reads from, and seven numbers is nothing to copy.
const Clip = struct {
    id: core.ContentId,
    columns: u32,
    rows: u32,
    first: u32,
    count: u32,
    hold: u32,
    loops: bool,

    fn duration(self: *const Clip) u64 {
        return @as(u64, self.hold) * @as(u64, self.count);
    }
};

/// Every clip the loaded packages define, resolved once per content generation.
///
/// Built by iterating the store rather than by naming the five the sample uses, so a
/// package that arrives later with a sixth resolves the moment something references it.
const Clips = struct {
    list: std.ArrayList(Clip) = .empty,

    /// A bare `clip` in a package named `room:content` is the schema `room:clip`.
    const schema_name = "room:clip";

    fn build(self: *Clips, gpa: std.mem.Allocator, engine: *app.Engine) void {
        self.list.clearRetainingCapacity();

        const schema_id = data.SchemaId.parse(schema_name) catch {
            log.err("'{s}' is not a valid schema id; nothing will animate", .{schema_name});
            return;
        };

        var it = engine.store.iterate(schema_id);
        while (it.next()) |record| {
            self.list.append(gpa, .{
                .id = record.id,
                .columns = @max(Settings.intField(record, "columns", 1), 1),
                .rows = @max(Settings.intField(record, "rows", 1), 1),
                .first = Settings.intField(record, "first", 0),
                .count = Settings.intField(record, "count", 1),
                .hold = Settings.intField(record, "hold", 6),
                .loops = Settings.boolField(record, "loops", true),
            }) catch |err| {
                log.warn("could not hold clip {f} ({t})", .{ record.id, err });
                return;
            };
        }
    }

    fn find(self: *const Clips, id: core.ContentId) ?*const Clip {
        if (id.isNone()) return null;
        for (self.list.items) |*clip| if (clip.id.eql(id)) return clip;
        return null;
    }

    fn deinit(self: *Clips, gpa: std.mem.Allocator) void {
        self.list.deinit(gpa);
    }
};

// -- what the room's entities are made of ------------------------------------------------
//
// **A game defines its own component types.** The engine owns none of these and will not
// until M7 chooses the mod-facing vocabulary (`tilemaps-and-collision.md` §11): a component
// name is a compatibility decision, and inventing the standard one before a game has said
// what belongs on it freezes a guess.

const Transform = struct {
    pub const component = "room:transform";
    x: f32 = 0,
    y: f32 = 0,
};

/// What a thing looks like. Width and height separately, because the door is two cells wide
/// and one tall and a single `size` would have made it square.
const Visual = struct {
    pub const component = "room:visual";
    width: f32 = 16,
    height: f32 = 16,
    cell: u32 = 0,
    tint: render2d.Color = .{},
    /// `render2d.Sprite.layer` is an `i16`; the content type list has `i32`, and narrowing
    /// at the draw call is cheaper than a type nobody else would want.
    layer: i32 = 0,
};

/// A box that collides, centred on the entity's transform.
///
/// It holds half-extents and **not** a `physics2d.BodyHandle`: a handle is runtime identity
/// that a save must never carry (I1), so what persists is the shape and the body is rebuilt
/// from it.
const Solid = struct {
    pub const component = "room:solid";
    half_x: f32 = 6,
    half_y: f32 = 6,
};

/// Where an entity is in a clip. All three fields are integers, which is the whole design
/// (`sprite-animation.md` §4): a float accumulator drifts, does not survive a save, and
/// makes "which frame at tick 700?" only nearly answerable.
const Animation = struct {
    pub const component = "room:animation";
    clip: core.ContentId = .none,
    elapsed_ticks: u32 = 0,
    frame: u32 = 0,
};

/// A lamp, and whether it is lit.
///
/// `source` is the record this was built from, and it is here so that a content reload can
/// rebuild every placement from content and still hand back the lamps that were already
/// lit. Progress is the player's; placement is content's; keeping them apart is what lets
/// somebody edit the level while walking around in it.
const Lamp = struct {
    pub const component = "room:lamp";
    source: core.ContentId = .none,
    dark: core.ContentId = .none,
    lit_clip: core.ContentId = .none,
    lit: bool = false,
};

/// The door. A marker with the one fact the sample needs about it.
const Doorway = struct {
    pub const component = "room:doorway";
    source: core.ContentId = .none,
};

/// Advances every animated entity by one tick and records which frame that lands on.
///
/// **A `scene` system, where walking could not be**: a system is handed the tick and the
/// delta and nothing else, precisely so a simulation cannot read a device
/// (`entity-storage.md` §7). Advancing a clip does not want to; driving a character does.
///
/// It reaches `render2d` for the arithmetic, and that is not a crossing: `frameAt` is four
/// integers in and one out, `scene` never sees it, and the *game* is what joins the two.
fn animationSystem(ctx: ?*anyopaque, world: *scene.World, tick: scene.Tick) void {
    _ = tick;
    const clips: *const Clips = @ptrCast(@alignCast(ctx orelse return));

    var it = world.queryOf(.{Animation});
    while (it.next()) |m| {
        const animation = m.get(Animation);
        // A clip that is not loaded holds its frame rather than resetting it: a package can
        // be edited between one tick and the next, and a lamp mid-glow should not blink.
        const clip = clips.find(animation.clip) orelse continue;

        const total = clip.duration();
        animation.elapsed_ticks = if (clip.loops and total > 0)
            @intCast((@as(u64, animation.elapsed_ticks) + 1) % total)
        else
            animation.elapsed_ticks +| 1;

        animation.frame = render2d.frameAt(animation.elapsed_ticks, clip.hold, clip.count, clip.loops);
    }
}

/// The room.
const Room = struct {
    gpa: std.mem.Allocator,
    renderer: render2d.Renderer,
    camera: render2d.Camera2D,
    settings: Settings,

    sheet_asset: asset.AssetHandle,
    font_asset: asset.AssetHandle,
    sheet: render2d.Region,
    font: render2d.BitmapFont,
    /// The region the UI's rectangles are drawn from when content declares a patch in the font,
    /// resolved again whenever content changes; null draws them from the renderer's blank.
    ui_solid: ?render2d.Region = null,
    /// The card's look, from `room:ui.theme` (ADR-0041), or null while no usable theme is
    /// loaded, when the card keeps `cardStyle`. Resolved again on every content change.
    theme: ?app.UiTheme = null,

    map: Map = .{},
    clips: Clips = .{},
    physics: physics2d.World = .empty,

    /// The world, and the schema registry it borrows.
    ///
    /// The registry is the sample's own rather than the engine's: hot reload builds a whole
    /// new content set with a whole new `data.Registry` and swaps it, so a world holding a
    /// pointer into the engine's would be holding a freed one.
    schemas: data.Registry,
    world: scene.World,
    transform: scene.ComponentType = .none,
    visual: scene.ComponentType = .none,
    solid: scene.ComponentType = .none,
    animation: scene.ComponentType = .none,
    lamp_type: scene.ComponentType = .none,
    doorway: scene.ComponentType = .none,

    player: ?scene.Entity = null,
    player_body: physics2d.BodyHandle = .none,
    /// Lamp trigger bodies, so a lamp can be found by walking into it rather than by
    /// measuring the distance to every one of them every tick. A trigger blocks nothing and
    /// reports overlap, which is exactly what a pickup is.
    lamp_bodies: std.ArrayList(physics2d.BodyHandle) = .empty,
    doors: std.ArrayList(Door) = .empty,

    lamps: u32 = 0,
    lit: u32 = 0,
    /// Where the way out is, in world space. Zero-sized when content names none.
    exit_at: core.math.Vec2 = .zero,
    exit_half: core.math.Vec2 = .zero,
    finished: bool = false,

    mixer: ?*audio.Mixer = null,
    /// The door's own note, panned by where the walker is standing relative to it. It stops
    /// when the door does, which is the sample's one piece of diegetic audio.
    hum: audio.VoiceHandle = .none,
    since_step: u64 = 0,
    sounds_played: u64 = 0,
    contacts: u64 = 0,

    // -- the card, and what it takes ----------------------------------------------------

    /// The kernel. Below the renderer and blind to it (ADR-0024): this describes a frame,
    /// and `hud` walks what it described into draw calls one function later.
    ui: ui.Context,
    /// The debug overlay's panels. Heap-allocated, because the built-in panels hold
    /// pointers into it and this struct is returned by value from `init`.
    overlay: *debug.Overlay,
    /// Whether the overlay is being described this frame. **The overlay declares no key**
    /// and the engine intercepts none, so the binding is the game's — F1 here, and content
    /// in a game that has a key map (`debug-overlay.md` §10.2).
    overlay_open: bool = false,
    /// Characters committed by the OS this frame. **Input is state; text is a stream** — a
    /// snapshot cannot tell two presses of a key from one held one, and a name typed from
    /// the snapshot would work in English and nowhere else.
    typed: [8]platform.event.TextInput = undefined,
    typed_len: usize = 0,

    /// The pointer this frame, from the device or from the script. **One value**, read by
    /// the kernel and by the game, so a scripted click cannot take a path a real one does
    /// not (`drivePointer`).
    pointer: Pointer = .{},

    card_open: bool = false,
    /// Set by the card's own close button and acted on **after** the frame it was clicked
    /// in. Closing the card inside the frame would clear the capture that click was
    /// consumed by, and the hall would then be handed the same click.
    close_requested: bool = false,

    /// What the card holds. **The values live here, in the game**, and the kernel keeps no
    /// copy of either that could drift from the one in use — which is the whole of the
    /// immediate-mode bargain (`ui/state.zig`).
    volume: f32 = 1,
    name: [24]u8 = undefined,
    name_len: usize = 0,
    /// Once somebody renames the walker, a content reload stops overwriting it.
    name_edited: bool = false,

    /// What the card took this frame, asked once after it was described and before the
    /// hall acts on anything.
    took_pointer: bool = false,
    took_keyboard: bool = false,
    /// What the hall did with what was left, so `auditCapture` can check the rule rather
    /// than the sample only obeying it.
    walked_from_pointer: bool = false,
    walked_from_keys: bool = false,

    /// Where a click told the walker to go, in world space. Cleared on arrival, when a key
    /// overrides it, and when the walker can get no closer.
    walk_to: ?core.math.Vec2 = null,

    /// What a scripted run has to say about capture.
    card_opens: u64 = 0,
    clicks_taken: u64 = 0,
    walk_commands: u64 = 0,
    capture_failures: u64 = 0,

    /// Rectangles the scripted pointer aims at, recorded as the card is described. A
    /// layout that is a cursor knows where a widget went only by placing it, so this is
    /// read a frame later — which is exact, because the card does not move.
    card_rect: core.math.Rect = .init(0, 0, 0, 0),
    name_rect: core.math.Rect = .init(0, 0, 0, 0),
    close_rect: core.math.Rect = .init(0, 0, 0, 0),

    // -- the mod screen (`mod-management.md` §11) ----------------------------------------

    /// **A context of its own, lent to the public table's host.** The screen is described
    /// through `FoundryApi_v3`, as a mod would describe it (I4), and a context holds one frame
    /// at a time, so it cannot share the card's.
    screen_ui: ui.Context,
    /// What the table reaches: the engine, the renderer, the screen's context, the mod set
    /// the room started from, and the grant to change it. Bound once the room has its final
    /// address, and never moved after.
    host: abi.Host = .{},
    screen: mods_screen.Screen,
    screen_open: bool = false,
    /// Whether the screen was described this frame, so a closed one's last answers about the
    /// pointer are not read as this frame's.
    screen_described: bool = false,
    screen_opens: u64 = 0,
    /// Where a player drops mods, as the host knows it and shows it: the last two parts of
    /// the path only, since the rest runs through a home directory.
    drop_path: [96]u8 = undefined,
    drop_path_len: usize = 0,

    autopilot: bool = false,
    /// How close the autopilot has ever got to what it is walking at, and how long since
    /// that improved. A walker that has stopped making progress is one wedged on a corner.
    best: f32 = std.math.floatMax(f32),
    stuck_ticks: u32 = 0,
    detour_ticks: u32 = 0,
    detour_sign: f32 = 1,
    /// What it was walking at last tick, so a change of mind can be noticed.
    auto_target: ?core.math.Vec2 = null,

    content_generation: u64 = 0,

    /// The application's preferences, borrowed. The room does not own them — an
    /// application's configuration is the application's (ADR-0031) — but it is where the
    /// two things a player changes actually happen.
    prefs: ?*Preferences = null,
    /// **Copies, not borrows.** These strings live in a package's bytes, which a reload
    /// frees; the sample outlives a reload by exactly as long as it takes `refresh` to
    /// notice.
    text: TextBuffers = .{},

    /// One door: the entity, and the body that makes it solid.
    const Door = struct {
        entity: scene.Entity,
        body: physics2d.BodyHandle,
    };

    const TextBuffers = struct {
        title: [128]u8 = undefined,
        title_len: usize = 0,
        hint: [128]u8 = undefined,
        hint_len: usize = 0,
        won: [256]u8 = undefined,
        won_len: usize = 0,
        label: [64]u8 = undefined,
        label_len: usize = 0,
        card_title: [64]u8 = undefined,
        card_title_len: usize = 0,
        name_label: [32]u8 = undefined,
        name_label_len: usize = 0,
        volume_label: [32]u8 = undefined,
        volume_label_len: usize = 0,
        close_label: [32]u8 = undefined,
        close_label_len: usize = 0,
    };

    const hud_margin: f32 = 16;
    const hud_padding: f32 = 10;

    /// Ticks between footfalls while walking. At 60 Hz this is a step every third of a
    /// second, which is a walk rather than a sprint.
    const step_interval: u64 = 20;

    /// How fast the camera closes on the walker, per second. Presentation, so it may read a
    /// wall-clock delta — which simulation may not (I9).
    const follow_rate: f32 = 9;

    /// Which layer lamp triggers are on, so the overlap query asks for them and nothing
    /// else. Plain integers rather than a registry of named layers, per `physics2d`.
    const lamp_layer: u32 = 1 << 1;

    fn init(gpa: std.mem.Allocator, device: *rhi.Device, jobs: core.Jobs) !Room {
        var renderer = try render2d.Renderer.init(gpa, device, .{
            .frames_in_flight = 2,
            .jobs = jobs,
        });
        errdefer renderer.deinit();

        // Until content arrives. Hoisted because the kernel needs metrics to exist before
        // a font does, and there must be exactly one place the two are paired (`ui.md` §8).
        const font: render2d.BitmapFont = .{
            .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} },
            .cell = .{ .width = 8, .height = 8 },
            .columns = 16,
            .glyph_count = 95,
        };

        return .{
            .gpa = gpa,
            .renderer = renderer,
            .camera = .{ .viewport = .init(0, 0, 1280, 720) },
            .settings = Settings.fallback,
            .sheet_asset = .none,
            .font_asset = .none,
            .sheet = .{ .texture = .none, .uv = .{}, .size_px = .{} },
            .font = font,
            .ui = .init(gpa, cardStyle(uiFontOf(font))),
            .screen_ui = .init(gpa, cardStyle(uiFontOf(font))),
            .screen = .init(gpa, @ptrCast(@alignCast(abi.TableOf(abi.Host).getApi(abi.api_version_3).?))),
            .overlay = try .init(gpa, .{}),
            // `World.init` needs the registry's final address and this struct is returned
            // by value, so both are built in `load`.
            .schemas = undefined,
            .world = undefined,
        };
    }

    /// Registers the two loaders, reads the settings record, and builds the room.
    ///
    /// **Separate from `init` because the loaders borrow `&self.renderer` and the mixer**,
    /// and a struct returned by value has not reached its final address yet.
    fn load(self: *Room, engine: *app.Engine) !void {
        const gpa = self.gpa;

        // The capability points up, the dependency points down (I6). `app` has neither
        // `render2d` nor `audio`, so both are handed up from the game.
        try engine.assets.registerLoader(gpa, render2d.textureLoader(&self.renderer));

        self.mixer = audio.Mixer.init(gpa, engine.platform, &engine.assets, .{}) catch |err| blk: {
            // A machine with no output device is a configuration, not a bug.
            log.warn("no audio device ({t}); the hall is silent", .{err});
            break :blk null;
        };
        if (self.mixer) |mixer| try engine.assets.registerLoader(gpa, mixer.soundLoader());

        self.readSettings(engine);
        self.sheet_asset = try engine.assets.acquire(gpa, self.settings.sheet);
        self.font_asset = try engine.assets.acquire(gpa, self.settings.font);
        self.deriveRegions(engine);
        self.resolveTheme(engine);

        self.map.build(gpa, engine, &self.renderer, &self.physics, self.settings.map);
        self.clips.build(gpa, engine);
        self.content_generation = engine.contentGeneration();

        self.schemas = .init(gpa, .default);
        self.world = .init(gpa, &self.schemas, .default);
        try self.registerTypes();

        try self.spawnPlayer();
        self.rebuildPlacements(engine);
        self.startHum();

        self.camera.zoom = self.settings.zoom;
        self.camera.center = self.playerAt() orelse self.map.center();
        self.clampToMap();
    }

    /// Lends the public table what the mod screen needs, and says where mods go.
    ///
    /// **The grant is given because this host has its own mod screen** (ADR-0040 decision 6).
    /// Consent to run native code is not part of it, and the room loads none.
    fn attachMods(self: *Room, engine: *app.Engine, mods: *app.ModSet) void {
        self.host = .{
            .engine = engine,
            .renderer = &self.renderer,
            .ui_context = &self.screen_ui,
            .mod_set = mods,
            .mods_write = .{ .ctx = self, .save_active_profile = saveActiveProfile },
        };
        self.host.bind();

        const root = app.mods.userRoot(self.gpa, engine.os) catch null;
        defer if (root) |r| self.gpa.free(r);
        const path = root orelse return;
        const leaf = std.fs.path.basename(path);
        const parent = std.fs.path.basename(std.fs.path.dirname(path) orelse "");
        const shown = std.fmt.bufPrint(&self.drop_path, ".../{s}/{s}", .{ parent, leaf }) catch return;
        self.drop_path_len = shown.len;
    }

    /// The grant's one callback: `mods_apply` has written the profile, and the settings now
    /// name it as the one the next start uses.
    fn saveActiveProfile(ctx: ?*anyopaque, key: u32) bool {
        const self: *Room = @ptrCast(@alignCast(ctx orelse return false));
        const prefs = self.prefs orelse return false;
        prefs.noteProfile(self.gpa, key);
        return true;
    }

    fn registerTypes(self: *Room) !void {
        self.transform = try self.world.registerComponent(scene.componentType(Transform));
        self.visual = try self.world.registerComponent(scene.componentType(Visual));
        self.solid = try self.world.registerComponent(scene.componentType(Solid));
        self.animation = try self.world.registerComponent(scene.componentType(Animation));
        self.lamp_type = try self.world.registerComponent(scene.componentType(Lamp));
        self.doorway = try self.world.registerComponent(scene.componentType(Doorway));

        _ = try self.world.registerSystem(.{
            .id = try data.contentId("room:system.animation"),
            .name = "room:system.animation",
            .update = animationSystem,
            .ctx = &self.clips,
        });
    }

    // -- content into a room --------------------------------------------------------------

    /// Destroys every lamp and door and builds them from content again, **keeping which
    /// lamps were lit**.
    ///
    /// Called at load and on every content reload. A reload is somebody editing the level
    /// while walking around in it, and the two things they expect are that the edit takes
    /// effect and that they do not start again — so placement comes from content and lit
    /// state is carried across by the record id that placed it.
    fn rebuildPlacements(self: *Room, engine: *app.Engine) void {
        var was_lit: std.ArrayList(core.ContentId) = .empty;
        defer was_lit.deinit(self.gpa);

        var lamps = self.world.queryOf(.{Lamp});
        while (lamps.next()) |m| {
            const lamp = m.get(Lamp);
            if (lamp.lit) was_lit.append(self.gpa, lamp.source) catch {};
        }

        self.clearPlacements();
        self.buildLamps(engine, was_lit.items);
        self.buildDoors(engine);
        self.readWayOut(engine);

        // Content may have removed the lamp that was holding the door shut.
        if (self.lamps > 0 and self.lit >= self.lamps) self.openDoors();
    }

    fn clearPlacements(self: *Room) void {
        for (self.lamp_bodies.items) |body| _ = self.physics.removeBody(self.gpa, body);
        self.lamp_bodies.clearRetainingCapacity();
        for (self.doors.items) |door| {
            _ = self.physics.removeBody(self.gpa, door.body);
            _ = self.world.destroy(door.entity);
        }
        self.doors.clearRetainingCapacity();

        var it = self.world.queryOf(.{Lamp});
        var doomed: std.ArrayList(scene.Entity) = .empty;
        defer doomed.deinit(self.gpa);
        while (it.next()) |m| doomed.append(self.gpa, m.entity) catch {};
        for (doomed.items) |entity| _ = self.world.destroy(entity);

        self.lamps = 0;
        self.lit = 0;
    }

    fn buildLamps(self: *Room, engine: *app.Engine, was_lit: []const core.ContentId) void {
        const schema_id = data.SchemaId.parse("room:lamp") catch return;

        // The store's iteration order is documented and stable, which is what makes a room
        // built twice from the same packages the same room (I9).
        var it = engine.store.iterate(schema_id);
        while (it.next()) |record| {
            const cell = Settings.cellField(record, "at", .{ 0, 0 });
            const radius = Settings.floatField(record, "radius", 11);
            const dark = Settings.idField(record, "dark");
            const lit_clip = Settings.idField(record, "lit");

            var lit = false;
            for (was_lit) |id| {
                if (id.eql(record.id)) lit = true;
            }

            const at = Place.of(&self.map, cell[0], cell[1], 1, 1);
            const entity = self.world.create() catch |err| {
                log.warn("could not place lamp {f} ({t})", .{ record.id, err });
                return;
            };

            var transform: Transform = .{ .x = at.x, .y = at.y };
            var visual: Visual = .{
                .width = self.map.cell.x,
                .height = self.map.cell.y,
                .cell = 0,
                .tint = .srgb8(255, 255, 255, 255),
                .layer = 0,
            };
            var lamp: Lamp = .{
                .source = record.id,
                .dark = dark,
                .lit_clip = lit_clip,
                .lit = lit,
            };
            var animation: Animation = .{ .clip = if (lit) lit_clip else dark };

            _ = self.world.addComponent(entity, self.transform, std.mem.asBytes(&transform)) catch {};
            _ = self.world.addComponent(entity, self.visual, std.mem.asBytes(&visual)) catch {};
            _ = self.world.addComponent(entity, self.lamp_type, std.mem.asBytes(&lamp)) catch {};
            _ = self.world.addComponent(entity, self.animation, std.mem.asBytes(&animation)) catch {};

            // A trigger, so it is found by walking into it and blocks nothing on the way.
            const body = self.physics.addBody(self.gpa, .{
                .shape = .{ .circle = radius },
                .position = at,
                .kind = .trigger,
                .layer = lamp_layer,
                // The entire coupling between `physics2d` and the rest of the engine.
                .user = entity.bits(),
            }) catch |err| {
                log.warn("lamp {f} could not be walked into ({t})", .{ record.id, err });
                continue;
            };
            self.lamp_bodies.append(self.gpa, body) catch {};

            self.lamps += 1;
            if (lit) self.lit += 1;
        }
        log.info("{d} lamp(s) in the hall, {d} already lit", .{ self.lamps, self.lit });
    }

    fn buildDoors(self: *Room, engine: *app.Engine) void {
        const schema_id = data.SchemaId.parse("room:door") catch return;

        var it = engine.store.iterate(schema_id);
        while (it.next()) |record| {
            const cell = Settings.cellField(record, "at", .{ 0, 0 });
            const span = Settings.cellField(record, "span", .{ 1, 1 });
            const clip = Settings.idField(record, "clip");

            const at = Place.of(&self.map, cell[0], cell[1], span[0], span[1]);
            const half = Place.half(&self.map, span[0], span[1]);

            const entity = self.world.create() catch continue;
            var transform: Transform = .{ .x = at.x, .y = at.y };
            var visual: Visual = .{
                .width = half.x * 2,
                .height = half.y * 2,
                .tint = .srgb8(255, 255, 255, 255),
                .layer = 1,
            };
            var body_shape: Solid = .{ .half_x = half.x, .half_y = half.y };
            var animation: Animation = .{ .clip = clip };
            var marker: Doorway = .{ .source = record.id };

            _ = self.world.addComponent(entity, self.transform, std.mem.asBytes(&transform)) catch {};
            _ = self.world.addComponent(entity, self.visual, std.mem.asBytes(&visual)) catch {};
            _ = self.world.addComponent(entity, self.solid, std.mem.asBytes(&body_shape)) catch {};
            _ = self.world.addComponent(entity, self.animation, std.mem.asBytes(&animation)) catch {};
            _ = self.world.addComponent(entity, self.doorway, std.mem.asBytes(&marker)) catch {};

            const body = self.physics.addBody(self.gpa, .{
                .shape = .{ .box = .init(half.x, half.y) },
                .position = at,
                .kind = .static,
                .user = entity.bits(),
            }) catch |err| {
                log.warn("door {f} could not be made solid ({t})", .{ record.id, err });
                _ = self.world.destroy(entity);
                continue;
            };
            self.doors.append(self.gpa, .{ .entity = entity, .body = body }) catch {};
        }
    }

    fn readWayOut(self: *Room, engine: *app.Engine) void {
        self.exit_half = .zero;
        const schema_id = data.SchemaId.parse("room:way_out") catch return;

        var it = engine.store.iterate(schema_id);
        // The first one. A second way out is content saying two things, and taking the
        // first is at least a rule somebody can predict.
        const record = it.next() orelse {
            log.warn("no way out in any loaded package; the hall cannot be finished", .{});
            return;
        };
        const cell = Settings.cellField(record, "at", .{ 0, 0 });
        const span = Settings.cellField(record, "span", .{ 1, 1 });
        self.exit_at = Place.of(&self.map, cell[0], cell[1], span[0], span[1]);
        self.exit_half = Place.half(&self.map, span[0], span[1]);
    }

    fn spawnPlayer(self: *Room) !void {
        const at = if (self.map.width > 0)
            Place.of(&self.map, self.settings.start_col, self.settings.start_row, 1, 1)
        else
            core.math.Vec2.zero;
        const half = self.settings.player_size / 2;

        var transform: Transform = .{ .x = at.x, .y = at.y };
        var visual: Visual = .{
            .width = self.map.cell.x,
            .height = self.map.cell.y,
            .tint = .srgb8(255, 255, 255, 255),
            .layer = 2,
        };
        var body_shape: Solid = .{ .half_x = half, .half_y = half };
        var animation: Animation = .{ .clip = self.settings.player_idle };

        const entity = try self.world.create();
        _ = try self.world.addComponent(entity, self.transform, std.mem.asBytes(&transform));
        _ = try self.world.addComponent(entity, self.visual, std.mem.asBytes(&visual));
        _ = try self.world.addComponent(entity, self.solid, std.mem.asBytes(&body_shape));
        _ = try self.world.addComponent(entity, self.animation, std.mem.asBytes(&animation));

        self.player_body = self.physics.addBody(self.gpa, .{
            .shape = .{ .box = .init(half, half) },
            .position = at,
            .kind = .movable,
            .user = entity.bits(),
        }) catch |err| {
            log.warn("the walker has no body ({t}); it will walk through walls", .{err});
            self.player = entity;
            return;
        };
        self.player = entity;
        self.settlePlayer();
    }

    /// Pushes the walker out of anything it is standing inside.
    ///
    /// Deliberately not part of moving: a body that *starts* overlapping is not something a
    /// sweep can fix, so "I am stuck in a wall" stays a state the game is told about rather
    /// than a teleport it never sees. The moment it matters is a content reload that turns
    /// the floor underfoot into a wall.
    fn settlePlayer(self: *Room) void {
        const entity = self.player orelse return;
        var hits: [4]physics2d.Hit = undefined;
        const result = (self.physics.resolveOverlaps(self.gpa, self.player_body, &hits) catch return) orelse return;
        self.writeBack(entity, result.position);
    }

    // -- the simulation -------------------------------------------------------------------

    fn step(self: *Room, s: app.Step) void {
        self.world.update(.{ .tick = s.tick, .delta = s.delta });
        self.walk(s);
        self.light();
        self.checkWayOut(s.tick);
    }

    /// Moves the walker, in the fixed step, against the map.
    ///
    /// **This is not a `scene` system, and it cannot be.** A system is handed the tick and
    /// the delta and nothing else, precisely so a simulation cannot read a device — and
    /// driving something is reading a device. So it is the game's code, running in the
    /// game's fixed step, reading the step's frozen input snapshot rather than the live one.
    fn walk(self: *Room, s: app.Step) void {
        const entity = self.player orelse return;

        var direction = if (self.autopilot) self.autoDirection() else blk: {
            var d: core.math.Vec2 = .zero;
            // **Held back while the card is taking typing.** In a name field "w" is a
            // letter and the arrows move a caret; a hall that walked on them anyway would
            // wander off while its owner was being renamed. `took_keyboard` was decided at
            // the top of the frame, before any of this ran (`command`).
            if (!self.took_keyboard) {
                const in = &s.input;
                // World space, so `w` is **+y**.
                if (in.isHeld(.a) or in.isHeld(.left)) d.x -= 1;
                if (in.isHeld(.d) or in.isHeld(.right)) d.x += 1;
                if (in.isHeld(.w) or in.isHeld(.up)) d.y += 1;
                if (in.isHeld(.s) or in.isHeld(.down)) d.y -= 1;
            }
            if (d.eql(.zero)) break :blk self.towardClick();
            self.walked_from_keys = true;
            // A hand on the keys outranks where a click was pointing.
            self.walk_to = null;
            break :blk d;
        };

        // Which clip plays is the game's decision, made every tick from what the game
        // already knows: one comparison, no state machine, and nothing in the engine that
        // had to be told about walking.
        const standing = direction.eql(.zero);
        self.play(entity, if (standing) self.settings.player_idle else self.settings.player_walk);
        if (standing) {
            // Primed, so the first footfall after standing lands on the tick the walker
            // starts moving rather than a third of a second into it.
            self.since_step = step_interval;
            return;
        }

        // **The simulation may cause a sound and may never observe one** (`audio.md` §8).
        self.since_step += 1;
        if (self.since_step >= step_interval) {
            self.since_step = 0;
            self.emit(self.settings.step_sound, .{ .gain = 0.35 });
        }

        direction = direction.normalize();
        const motion = direction.scale(self.settings.player_speed * s.delta.toSecondsF32());
        const started_at = self.playerAt() orelse core.math.Vec2.zero;
        var hits: [4]physics2d.Hit = undefined;
        const result = (self.physics.moveAndSlide(self.gpa, self.player_body, motion, &hits) catch |err| {
            log.warn("the walker could not move: {t}", .{err});
            return;
        }) orelse return;

        // A walk that is going nowhere gives up on where it was going. `moveAndSlide`
        // slides along what it meets, so a wall between the walker and a clicked point
        // usually resolves itself; a corner it cannot slide out of would otherwise leave
        // the walker pressing into stone until somebody clicked somewhere else.
        if (self.walk_to != null and result.position.sub(started_at).length() < motion.length() * 0.25) {
            self.walk_to = null;
        }

        if (result.total_hits > 0) {
            self.contacts += result.total_hits;
            // Only on the tick the contact starts, or walking along a wall is a drum roll.
            if (self.since_step == 0 or self.contacts == result.total_hits) {
                self.emit(self.settings.bump_sound, .{ .gain = 0.4 });
            }
        }
        self.writeBack(entity, result.position);
    }

    /// Lights whatever the walker is standing in.
    ///
    /// The query asks the collision world rather than measuring the distance to every lamp,
    /// which is the difference between a game and a loop over an array: the broadphase
    /// already knows what is near, the lamp's reach is content, and adding a hundred lamps
    /// costs the same tick.
    fn light(self: *Room) void {
        if (self.player_body.isNone()) return;
        const at = self.physics.body(self.player_body) orelse return;
        const half = at.shape.halfExtents();

        var hits: [8]physics2d.QueryHit = undefined;
        const found = self.physics.overlapShape(
            self.gpa,
            .{ .box = .init(half.x, half.y) },
            at.position,
            lamp_layer,
            &hits,
        ) catch return;

        for (hits[0..found.count]) |hit| {
            if (hit.isGrid()) continue;
            const entity = scene.Entity.fromBits(hit.user);
            const raw = self.world.getComponent(entity, self.lamp_type) orelse continue;
            const lamp: *Lamp = @ptrCast(@alignCast(raw.ptr));
            if (lamp.lit) continue;

            lamp.lit = true;
            self.lit += 1;
            self.play(entity, lamp.lit_clip);
            self.emit(self.settings.chime_sound, .{ .gain = 0.5 });
            log.info("a lamp catches: {d} of {d}", .{ self.lit, self.lamps });

            if (self.lit >= self.lamps and self.lamps > 0) {
                self.emit(self.settings.open_sound, .{ .gain = 0.8 });
                self.openDoors();
            }
        }
    }

    /// Takes every door out of the world.
    ///
    /// **One call removes the sprite and the collider both**, and that is the whole reason
    /// the door is an entity rather than a tile. A tile is a number in a grid that two
    /// subsystems are reading, and changing one means telling both; an entity that stops
    /// existing stops being drawn and stops being solid by the same act.
    fn openDoors(self: *Room) void {
        if (self.doors.items.len == 0) return;
        for (self.doors.items) |door| {
            _ = self.physics.removeBody(self.gpa, door.body);
            _ = self.world.destroy(door.entity);
        }
        log.info("the way out is open", .{});
        self.doors.clearRetainingCapacity();

        // The hum was the door's. Stopping it is the sample's one piece of audio that means
        // something rather than decorating something.
        if (self.mixer) |mixer| {
            if (!self.hum.isNone()) mixer.stop(self.hum);
            self.hum = .none;
        }
    }

    fn checkWayOut(self: *Room, tick: u64) void {
        if (self.finished or self.exit_half.x <= 0) return;
        const at = self.playerAt() orelse return;
        if (@abs(at.x - self.exit_at.x) > self.exit_half.x) return;
        if (@abs(at.y - self.exit_at.y) > self.exit_half.y) return;
        self.finished = true;
        // In ticks, because that is the clock the walk was measured against. A hall that
        // takes forty seconds of simulated time is a hall somebody spent forty seconds in,
        // whatever the frame rate was while they did.
        log.info("the walker steps out of the hall, after {d} tick(s)", .{tick});
    }

    /// Where the autopilot is going: the nearest unlit lamp, then the way out.
    ///
    /// **A scripted check, not an opponent.** It has no path-finding and does not need any:
    /// `moveAndSlide` slides along whatever it meets, which gets around a pillar most of the
    /// time, and the rest of the time this notices it has stopped making progress and
    /// strafes for a while. That is enough to answer the only question being asked — can
    /// the hall actually be finished — and anything cleverer would be a game AI in a sample
    /// that is not about one.
    fn autoDirection(self: *Room) core.math.Vec2 {
        const at = self.playerAt() orelse return .zero;
        const target = self.autoTarget() orelse return .zero;

        // **A new target invalidates the progress measurement against the old one.** The
        // walker arrives at a lamp with `best` near zero; if that carried over to the next
        // thing it walks at, nothing could ever be an improvement and it would spend the
        // rest of the run believing itself wedged.
        const changed = if (self.auto_target) |previous|
            @abs(previous.x - target.x) > 0.5 or @abs(previous.y - target.y) > 0.5
        else
            true;
        if (changed) {
            self.best = std.math.floatMax(f32);
            self.stuck_ticks = 0;
            self.detour_ticks = 0;
        }
        self.auto_target = target;

        const to = target.sub(at);
        const distance = to.length();
        if (distance < 0.5) return .zero;

        // Progress, or the lack of it. Reset whenever the target changes, because the first
        // measurement against a new one is always an improvement.
        if (distance < self.best - 0.5) {
            self.best = distance;
            self.stuck_ticks = 0;
        } else {
            self.stuck_ticks += 1;
        }
        if (self.stuck_ticks > 45 and self.detour_ticks == 0) {
            self.detour_ticks = 40;
            self.detour_sign = -self.detour_sign;
            self.stuck_ticks = 0;
        }

        const direct = to.scale(1 / distance);
        if (self.detour_ticks > 0) {
            self.detour_ticks -= 1;
            // Perpendicular, which in two dimensions is the whole of "go around it".
            return .init(-direct.y * self.detour_sign, direct.x * self.detour_sign);
        }
        return direct;
    }

    fn autoTarget(self: *Room) ?core.math.Vec2 {
        const at = self.playerAt() orelse return null;

        var best_at: ?core.math.Vec2 = null;
        var best_distance: f32 = std.math.floatMax(f32);
        var it = self.world.queryOf(.{ Lamp, Transform });
        while (it.next()) |m| {
            if (m.get(Lamp).lit) continue;
            const transform = m.get(Transform);
            const to: core.math.Vec2 = .init(transform.x - at.x, transform.y - at.y);
            const distance = to.length();
            if (distance < best_distance) {
                best_distance = distance;
                best_at = .init(transform.x, transform.y);
            }
        }
        if (best_at) |found| return found;
        if (self.exit_half.x > 0) return self.exit_at;
        return null;
    }

    fn play(self: *Room, entity: scene.Entity, clip: core.ContentId) void {
        const found = self.world.getComponent(entity, self.animation) orelse return;
        const animation: *Animation = @ptrCast(@alignCast(found.ptr));
        // Only when it is a different clip: a walk that reset its elapsed count every tick
        // it was still walking would hold frame zero forever.
        if (animation.clip.eql(clip)) return;
        animation.clip = clip;
        animation.elapsed_ticks = 0;
        animation.frame = 0;
    }

    /// Copies a body's position onto its entity's transform. One direction only: the body
    /// is authoritative while it is being moved, and the transform is what drawing reads.
    fn writeBack(self: *Room, entity: scene.Entity, at: core.math.Vec2) void {
        const found = self.world.getComponent(entity, self.transform) orelse return;
        const transform: *Transform = @ptrCast(@alignCast(found.ptr));
        transform.x = at.x;
        transform.y = at.y;
    }

    fn playerAt(self: *Room) ?core.math.Vec2 {
        const entity = self.player orelse return null;
        const found = self.world.getComponent(entity, self.transform) orelse return null;
        const transform: *const Transform = @ptrCast(@alignCast(found.ptr));
        return .init(transform.x, transform.y);
    }

    // -- audio ------------------------------------------------------------------------------

    fn startHum(self: *Room) void {
        const mixer = self.mixer orelse return;
        if (self.settings.hum_sound.isNone()) return;
        if (self.doors.items.len == 0) return;

        self.hum = mixer.play(self.settings.hum_sound, .{ .looping = true, .gain = 0.3 }) catch |err| {
            log.warn("the door's note did not start ({t})", .{err});
            return;
        };
        self.sounds_played += 1;
    }

    /// Starts a one-shot, or does nothing.
    ///
    /// **A sound that could not play is not a failure**: `play` refusing when every voice is
    /// busy is the design working — the mixer steals nothing and the game decides.
    fn emit(self: *Room, id: core.ContentId, params: audio.PlayParams) void {
        // A headless build has a device that never runs, so a command queued here would sit
        // in the ring until it filled and every one after it was refused.
        if (platform.backend == .null) return;
        const mixer = self.mixer orelse return;
        if (id.isNone()) return;
        _ = mixer.play(id, params) catch |err| {
            log.debug("sound {f} did not play: {t}", .{ id, err });
            return;
        };
        self.sounds_played += 1;
    }

    // -- the frame ---------------------------------------------------------------------------

    /// Everything outside the fixed step: the camera, and the mixer's frame.
    ///
    /// **Not simulation, and that is structural.** Where a camera looks and where a sound is
    /// panned are both derived from where the walker is *drawn*; `update` is a once-per-frame
    /// call by definition; and nothing in a simulation may read a mixer at all — `scene`
    /// cannot see `audio`, so none of this could be a system even if someone wanted it to be.
    fn present(self: *Room, engine: *app.Engine) void {
        const info = engine.windowInfo();
        const width: f32 = if (info) |i| @floatFromInt(i.logical_size.width) else 1280;
        const height: f32 = if (info) |i| @floatFromInt(i.logical_size.height) else 720;
        self.camera.viewport = .init(0, 0, width, height);

        // Eased rather than snapped, because a camera pinned to a walker makes the room
        // look like it is sliding and the walker like it is standing still. Exponential, so
        // the rate is the same whatever the frame time.
        if (self.playerAt()) |at| {
            const dt = engine.frameDelta().toSecondsF32();
            const t = 1 - @exp(-follow_rate * dt);
            self.camera.center = .init(
                self.camera.center.x + (at.x - self.camera.center.x) * t,
                self.camera.center.y + (at.y - self.camera.center.y) * t,
            );
            self.clampToMap();
        }

        const mixer = self.mixer orelse return;
        // Retirements come back here and nowhere else. Skip it and voices never return to
        // the free list.
        mixer.update();

        if (self.hum.isNone() or !mixer.isPlaying(self.hum)) return;
        const at = self.playerAt() orelse return;
        // The door is north of everything, so walking left of it moves its note right.
        const span = @max(1.0, @as(f32, @floatFromInt(self.map.width)) * self.map.cell.x * 0.35);
        var door_x: f32 = self.exit_at.x;
        if (self.doors.items.len > 0) {
            if (self.world.getComponent(self.doors.items[0].entity, self.transform)) |raw| {
                const transform: *const Transform = @ptrCast(@alignCast(raw.ptr));
                door_x = transform.x;
            }
        }
        mixer.setPan(self.hum, (door_x - at.x) / span);
    }

    /// Keeps the view inside the map.
    ///
    /// **Without this the hall has a visible edge**, and a room you can see the outside of
    /// is a rectangle of tiles rather than a place. Every game with hand-built levels does
    /// this and it costs ten lines; it is here because leaving it out is the single most
    /// noticeable way a room stops looking like one.
    ///
    /// An axis where the map is *narrower* than the view has no slack to take up, so it is
    /// centred rather than clamped — otherwise the two bounds cross and the camera snaps
    /// between them.
    fn clampToMap(self: *Room) void {
        if (self.map.width == 0 or self.map.height == 0) return;
        if (!(self.camera.zoom > 0)) return;

        const view: core.math.Vec2 = .init(
            self.camera.viewport.w / (2 * self.camera.zoom),
            self.camera.viewport.h / (2 * self.camera.zoom),
        );
        const half: core.math.Vec2 = .init(
            @as(f32, @floatFromInt(self.map.width)) * self.map.cell.x / 2,
            @as(f32, @floatFromInt(self.map.height)) * self.map.cell.y / 2,
        );
        const middle = self.map.center();

        self.camera.center.x = if (view.x >= half.x)
            middle.x
        else
            std.math.clamp(self.camera.center.x, middle.x - half.x + view.x, middle.x + half.x - view.x);
        self.camera.center.y = if (view.y >= half.y)
            middle.y
        else
            std.math.clamp(self.camera.center.y, middle.y - half.y + view.y, middle.y + half.y - view.y);
    }

    /// How dark the hall is, which is a function of how much of it is lit.
    ///
    /// The one piece of feedback that reaches the whole screen. Six lamps is not enough
    /// light to see by, and a room that visibly warms as they catch is the difference
    /// between a counter going up and something happening.
    fn clearColor(self: *const Room) [4]f32 {
        const share: f32 = if (self.lamps == 0) 1 else @as(f32, @floatFromInt(self.lit)) / @as(f32, @floatFromInt(self.lamps));
        const cold: [3]f32 = .{ 0.012, 0.014, 0.024 };
        const warm: [3]f32 = .{ 0.075, 0.055, 0.038 };
        return .{
            cold[0] + (warm[0] - cold[0]) * share,
            cold[1] + (warm[1] - cold[1]) * share,
            cold[2] + (warm[2] - cold[2]) * share,
            1,
        };
    }

    fn submit(self: *Room, engine: *app.Engine) !void {
        const scale: f32 = if (engine.windowInfo()) |i| i.scale else 1;
        try self.renderer.begin(.{ .camera = self.camera, .pixel_scale = scale });

        // The ground, before anything standing on it.
        try self.map.draw(&self.renderer);

        var it = self.world.queryOf(.{ Transform, Visual });
        while (it.next()) |m| {
            const transform = m.get(Transform);
            const visual = m.get(Visual);
            const cell = self.cellOf(visual, self.animationOf(m.entity));
            try self.renderer.drawSprite(.{
                .texture = cell.texture,
                .position = .init(transform.x, transform.y),
                .size = .init(visual.width, visual.height),
                .uv = cell.uv,
                .tint = visual.tint,
                .layer = @intCast(visual.layer),
            });
        }

        try self.sign();
        try self.nameplate();
        try self.hud(engine);
    }

    /// Which piece of the sheet an entity is showing.
    ///
    /// **This is `sprite-animation.md` §6's join, and it is three lines.** The entity side
    /// knows a clip id and a frame number and has never heard of a texture; the renderer
    /// side turns a grid position into a region and has never heard of an entity; the game
    /// is where they meet.
    fn cellOf(self: *const Room, visual: *const Visual, animation: ?*const Animation) render2d.Region {
        if (animation) |current| {
            if (self.clips.find(current.clip)) |clip| {
                return self.sheet.cell(clip.columns, clip.rows, clip.first +| current.frame);
            }
        }
        return self.sheet.cell(self.settings.columns, self.settings.rows, visual.cell);
    }

    fn animationOf(self: *Room, entity: scene.Entity) ?*const Animation {
        const found = self.world.getComponent(entity, self.animation) orelse return null;
        return @ptrCast(@alignCast(found.ptr));
    }

    /// The hall's name, in **world** units, over the rug the walker starts on.
    ///
    /// World-space text is a sign on a wall: it scrolls and scales with the camera and is
    /// part of the room rather than part of the interface.
    fn sign(self: *Room) !void {
        if (self.text.title_len == 0) return;
        const text = self.text.title[0..self.text.title_len];
        const options: render2d.TextOptions = .{ .position = .zero, .scale = 0.5 };
        const size = render2d.measureText(self.font, text, options);
        const at = Place.of(&self.map, self.settings.start_col, self.settings.start_row, 1, 1);
        try self.renderer.drawText(self.font, text, .{
            .position = .init(at.x - size.x / 2, at.y + self.map.cell.y * 2.2),
            .scale = 0.5,
            .tint = .srgb8(150, 160, 190, 190),
            .layer = 4,
        });
    }

    /// The only interface the room has: how many lamps are lit, and what to do about it.
    ///
    /// Screen space, so it does not move when the camera does — and there is nothing else on
    /// it. A frame-time readout would be the first thing that told a person this was a tech
    /// demo, which is precisely what this sample is here not to be.
    fn hud(self: *Room, engine: *app.Engine) !void {
        const info = engine.windowInfo();
        const width: f32 = if (info) |i| @floatFromInt(i.logical_size.width) else 1280;
        const height: f32 = if (info) |i| @floatFromInt(i.logical_size.height) else 720;

        try self.renderer.setView(.screen);
        defer self.renderer.setView(.world) catch {};

        // The counter and the hint sit where the mod screen does, so they give way to it.
        var buffer: [128]u8 = undefined;
        const counter = std.fmt.bufPrint(&buffer, "{d} of {d} {s}", .{
            self.lit, self.lamps, self.text.label[0..self.text.label_len],
        }) catch return;
        if (!self.screen_described) try self.panelled(counter, .init(hud_margin, hud_margin), 2, .srgb8(255, 214, 150, 235));

        if (self.text.hint_len > 0 and self.lit == 0 and !self.screen_described) {
            const hint = self.text.hint[0..self.text.hint_len];
            const size = render2d.measureText(self.font, hint, .{ .position = .zero, .scale = 1.5 });
            try self.panelled(
                hint,
                .init((width - size.x) / 2, height - size.y - hud_margin - hud_padding * 2),
                1.5,
                .srgb8(150, 155, 175, 210),
            );
        }

        // The card, **drawn**: one call, and the only line in the sample that knows the
        // kernel and the renderer are two different things. Above the room's own panels,
        // because it is over the hall and they are part of it.
        // The theme's font and atlas when there is one: the font the card was measured with is
        // the font it is drawn with (`ui.md` §8).
        const card_font = if (self.theme) |*theme| theme.font else uiFontOf(self.font);
        var card: app.UiDrawOptions = if (self.theme) |*theme| theme.drawOptions(2) else .{ .layer = 2 };
        card.solid = self.ui_solid;
        try app.drawUi(&self.ui.list, &self.renderer, card_font, .screen, card);

        // The screen, with the theme the host says its frame was described in: the font it
        // was measured with and the atlas its icons name (`abi.Host.completedUiTheme`).
        if (self.screen_described) {
            const used = self.host.completedUiTheme();
            const font = if (used) |theme| theme.font else uiFontOf(self.font);
            var options: app.UiDrawOptions = if (used) |theme| theme.drawOptions(3) else .{ .layer = 3 };
            options.solid = self.ui_solid;
            try app.drawUi(&self.screen_ui.list, &self.renderer, font, .screen, options);
        }

        if (self.finished and self.text.won_len > 0) {
            const won = self.text.won[0..self.text.won_len];
            const options: render2d.TextOptions = .{ .position = .zero, .scale = 3, .line_spacing = 8 };
            const size = render2d.measureText(self.font, won, options);
            try self.panelled(
                won,
                .init((width - size.x) / 2, (height - size.y) / 2),
                3,
                .srgb8(255, 236, 200, 255),
            );
        }
    }

    /// Text on a panel, so it stays legible over whatever it lands on. Drawn from the same
    /// atlas as the glyphs, so the panel costs no draw call of its own.
    fn panelled(
        self: *Room,
        text: []const u8,
        at: core.math.Vec2,
        scale: f32,
        tint: render2d.Color,
    ) !void {
        const options: render2d.TextOptions = .{ .position = at, .scale = scale, .line_spacing = 8 };
        const size = render2d.measureText(self.font, text, options);
        // The renderer's own white patch. The panel keeps working when a mod replaces the
        // sheet with one that has no white cell, because it never came from the sheet.
        const blank = self.renderer.blankRegion();
        try self.renderer.drawSprite(.{
            .texture = blank.texture,
            .uv = blank.uv,
            .position = .init(at.x - hud_padding, at.y - hud_padding),
            .size = .init(size.x + hud_padding * 2, size.y + hud_padding * 2),
            .origin = .init(0, 0),
            .tint = .srgb8(0, 0, 0, 165),
            .layer = 0,
        });
        try self.renderer.drawText(self.font, text, .{
            .position = at,
            .scale = scale,
            .line_spacing = 8,
            .tint = tint,
            .layer = 1,
        });
    }

    // -- the card -----------------------------------------------------------------------------

    /// Collects what the OS committed as text this frame.
    ///
    /// Separate from the input snapshot on purpose: **input is state and text is a
    /// stream.** A snapshot says which keys are down, which cannot tell two presses of a
    /// key from one held one, and cannot represent a dead key or an input method composing
    /// a character out of several (`platform.event.TextInput`).
    fn noteEvent(self: *Room, ev: platform.Event) void {
        switch (ev) {
            // The window half of a preference. Our own `setWindowSize` arrives here too,
            // which is why an echo of the size already resolved changes nothing.
            .window_resized => |resized| {
                if (self.prefs) |prefs| prefs.noteResize(resized.logical_size);
            },
            .text_input => |typed| {
                if (self.typed_len == self.typed.len) return;
                self.typed[self.typed_len] = typed;
                self.typed_len += 1;
            },
            else => {},
        }
    }

    /// The card, **described** — no renderer, no draw call, nothing on screen yet.
    ///
    /// The kernel resolves what the user is pointing at while there is still time for the
    /// hall to keep its hands off it, and leaves a draw list behind for `hud` to walk into
    /// the renderer later. Splitting the two is what `ui` sitting below the renderer buys
    /// (ADR-0024); this is the shape a game uses it in.
    fn describeUi(self: *Room, engine: *app.Engine) !void {
        const info = engine.windowInfo();
        const width: f32 = if (info) |i| @floatFromInt(i.logical_size.width) else 1280;
        const height: f32 = if (info) |i| @floatFromInt(i.logical_size.height) else 720;

        // Rebuilt from the font every frame rather than cached: a content reload can put a
        // different font underneath the sample between one frame and the next, and a style
        // is a value the kernel only ever reads.
        self.ui.style = if (self.theme) |*theme| theme.style else cardStyle(uiFontOf(self.font));
        self.ui.skin = if (self.theme) |*theme| theme.skin else null;

        self.pointer = self.drivePointer(engine);

        // One snapshot, two consumers, so the card and the hall cannot disagree about what
        // the user did this frame (I9). The mouse in it is overwritten with the pointer the
        // frame decided on, which for a played run is the same thing it already held and
        // for a scripted one is the script — so both go through this single path.
        var keys = engine.input;
        keys.mouse.position = self.pointer.at;
        platform.key.setButton(&keys.mouse.buttons_pressed, .left, self.pointer.pressed);
        platform.key.setButton(&keys.mouse.buttons_held, .left, self.pointer.held);
        platform.key.setButton(&keys.mouse.buttons_released, .left, self.pointer.released);

        const input: ui.Input = .{
            .keys = keys,
            .pointer = self.pointer.at,
            .wheel = engine.input.mouse.wheel,
            .text = self.typed[0..self.typed_len],
            .frame = engine.frame_index,
        };
        try self.describeCardFrame(input, width, height, engine);

        // **The mod screen, through the public table**, after the card and with the same
        // input, so both answer about the same frame before `command` asks either of them.
        self.screen_described = false;
        if (self.screen_open) {
            self.screen_ui.style = cardStyle(uiFontOf(self.font));
            self.screen_ui.skin = null;
            self.host.ui_input = input;
            self.screen.frame(.{ .w = width, .h = height }, self.drop_path[0..self.drop_path_len]);
            self.screen_described = true;
        }
    }

    /// The card's context, for one frame: the overlay when it is open, then the card.
    fn describeCardFrame(self: *Room, input: ui.Input, width: f32, height: f32, engine: *app.Engine) !void {
        self.ui.begin(input, .init(0, 0, width, height));
        defer self.ui.end();

        // **Described before the card and before `command` reads a key**, which is the same
        // order the sandbox uses and for the reason `ui.md` step 6 nailed down: capture is
        // advisory, so the game can only hold an input back if the overlay has already said
        // it wants one.
        //
        // The world, the renderer and the mixer are handed over because the engine owns
        // none of them. Everything else the panels show — the profile, the counters, the log
        // ring, the content store — the engine already has, and the room says nothing about
        // any of it.
        if (self.overlay_open) {
            try self.overlay.describe(&self.ui, engine, .{
                .world = &self.world,
                .renderer = &self.renderer,
                .mixer = self.mixer,
            });
        }

        // A frame that describes nothing wants nothing, and the hall keeps every input it
        // has. The card being closed is not a special case anywhere else in this file.
        if (!self.card_open) return;
        try self.describeCard(width, height);
    }

    /// Whether either context took the pointer or the keyboard this frame.
    fn uiWantsPointer(self: *Room) bool {
        return self.ui.wantsPointer() or (self.screen_described and self.screen_ui.wantsPointer());
    }

    fn uiWantsKeyboard(self: *Room) bool {
        return self.ui.wantsKeyboard() or (self.screen_described and self.screen_ui.wantsKeyboard());
    }

    /// Who is walking, how loud it is, and a way out of the card.
    ///
    /// **Deliberately the debug widget set and not a HUD.** The room's counter and its
    /// closing line are centred, scaled, hand-placed text, which is what a game's widget
    /// layer is for and what `ui.md` postpones; a card of rows and controls is what the set
    /// that exists today actually is. Building the counter out of labels would be
    /// pretending the second widget set had arrived.
    fn describeCard(self: *Room, width: f32, height: f32) !void {
        const style = self.ui.style;
        const id = ui.Id.root.child("card");

        const title = self.text.card_title[0..self.text.card_title_len];
        const name_label = self.text.name_label[0..self.text.name_label_len];
        const close_label = self.text.close_label[0..self.text.close_label_len];

        var volume_text: [48]u8 = undefined;
        const volume_label = std.fmt.bufPrint(&volume_text, "{s} {d:.2}", .{
            self.text.volume_label[0..self.text.volume_label_len],
            self.volume,
        }) catch self.text.volume_label[0..self.text.volume_label_len];

        // **A cursor layout does not size its container**, so whoever opens a panel adds
        // its contents up. Five rows and a separator between them.
        var widest: f32 = style.line_height * 8;
        for ([_][]const u8{ title, name_label, volume_label, close_label }) |line| {
            widest = @max(widest, style.font.measure(line, style.text_scale).x);
        }
        const rows: f32 = 5;
        const items: f32 = 6;
        const content = rows * style.line_height +
            (style.separator_thickness + style.spacing * 2) +
            (items - 1) * style.spacing;

        // Over the hall rather than in a corner, because a card tucked out of the way is
        // one a click never has to be held back from.
        const panel: core.math.Rect = .init(
            @round((width - (widest + style.padding.x * 3)) / 2),
            @round(height * 0.22),
            widest + style.padding.x * 3,
            content + style.padding.y * 2,
        );
        self.card_rect = panel;

        try ui.beginPanel(&self.ui, id, panel);
        try ui.label(&self.ui, title);
        try ui.separator(&self.ui);
        try ui.label(&self.ui, name_label);

        // Where the next widget will land, taken before it lands there. The scripted
        // pointer aims at this on a later frame, which is exact because the card does not
        // move; a person aims with their hand and never reads it.
        self.name_rect = nextRow(self.ui.region().remaining(), style.line_height);
        if (try ui.textField(&self.ui, self.ui.childId("name"), &self.name, &self.name_len)) {
            self.name_edited = true;
        }

        // A slider over a value the game already had. There is one volume, the card writes
        // it, and the mixer is told — so the number on screen and the number the ears hear
        // cannot be two different numbers.
        if (try ui.slider(&self.ui, self.ui.childId("volume"), volume_label, &self.volume, 0, 1)) {
            if (self.mixer) |mixer| mixer.setMasterGain(self.volume);
            // A drag reports every frame it moves. The preference records each one and
            // writes none of them until the hand stops.
            if (self.prefs) |prefs| prefs.noteVolume(self.volume);
        }

        self.close_rect = nextRow(self.ui.region().remaining(), style.line_height);
        // **Recorded, not acted on.** Closing the card here would clear the capture that
        // this very click was consumed by, and the hall would then be handed it as a place
        // to walk to — the "player who walked into a wall because they closed a panel" the
        // kernel's own comment warns about. So the button reports, and `command` acts once
        // the frame it belongs to is over.
        if (try ui.button(&self.ui, self.ui.childId("close"), close_label)) {
            self.close_requested = true;
        }
        try ui.endPanel(&self.ui);
    }

    /// What the game does with the input the card left it.
    ///
    /// **Every capture decision in this sample is in this function**, which is the point of
    /// it. Input becomes a *command* here — a place to walk to, a card to open — and
    /// nothing below reads a device, so there is exactly one place to get it wrong and
    /// exactly one place to check.
    fn command(self: *Room, engine: *app.Engine) void {
        self.took_pointer = self.uiWantsPointer();
        self.took_keyboard = self.uiWantsKeyboard();

        if (self.close_requested) {
            self.close_requested = false;
            self.closeCard();
        }
        if (self.screen.close_requested) {
            self.screen.close_requested = false;
            self.closeScreen();
        }

        const in = &engine.input;

        // **Escape is never held back.** A text field consumes characters and the keys that
        // edit them; it does not consume the way out, and a game that gave up its quit key
        // while a field had focus would be a game you could get stuck in a text box in.
        if (in.wasPressed(.escape)) {
            if (self.screen_open) self.closeScreen() else if (self.card_open) self.closeCard() else engine.requestQuit();
        }
        // F1 shows the overlay. Held back like tab, because the overlay has a filter box in
        // it and a function key is still a key a field could one day want — and because the
        // rule "the game decides what the overlay costs it" is the same rule either way.
        if (in.wasPressed(.f1) and !self.took_keyboard) {
            self.overlay_open = !self.overlay_open;
            log.info("debug overlay {s}", .{if (self.overlay_open) "shown" else "hidden"});
        }
        // Tab is held back, because tab is a key a field could want.
        if (in.wasPressed(.tab) and !self.took_keyboard) {
            if (self.card_open) self.closeCard() else self.openCard();
        }
        // M, likewise: an "m" typed into the screen's filter is a letter, not a way out.
        if (in.wasPressed(.m) and !self.took_keyboard) {
            if (self.screen_open) self.closeScreen() else self.openScreen();
        }

        if (!self.pointer.pressed) return;
        if (self.took_pointer) {
            self.clicks_taken += 1;
            return;
        }

        // Refreshed here rather than trusted from last frame, because a camera holding a
        // stale viewport puts `screenToWorld` out by half of whatever the window changed
        // by — and a click that lands somewhere else is worse than one that lands nowhere.
        const info = engine.windowInfo();
        self.camera.viewport = .init(
            0,
            0,
            if (info) |i| @floatFromInt(i.logical_size.width) else 1280,
            if (info) |i| @floatFromInt(i.logical_size.height) else 720,
        );

        // Click to go. The walker heads for the point and stops when it arrives, when a
        // hand lands on the keys, or when it can get no closer (`walk`).
        self.walk_to = self.camera.screenToWorld(self.pointer.at);
        self.walked_from_pointer = true;
        self.walk_commands += 1;
    }

    /// The rule, **checked rather than only obeyed**.
    ///
    /// It asks the kernel again at the end of the frame instead of trusting the answers
    /// `command` cached, so an edit that moved the question to the wrong place — asking
    /// before the card has been described, say — reports a line here rather than quietly
    /// walking the player into a wall. Nothing fires while the order above is right, which
    /// is exactly what it is here to assert.
    fn auditCapture(self: *Room) void {
        if (self.walked_from_pointer and self.uiWantsPointer()) {
            self.capture_failures += 1;
            log.err("the hall walked on a click the card had taken", .{});
        }
        if (self.walked_from_keys and self.uiWantsKeyboard()) {
            self.capture_failures += 1;
            log.err("the hall walked on keys the card was typing with", .{});
        }
        self.walked_from_pointer = false;
        self.walked_from_keys = false;
    }

    /// The card and the screen are never open together: each covers the hall, and one
    /// opening closes the other.
    fn openCard(self: *Room) void {
        if (self.screen_open) self.closeScreen();
        self.card_open = true;
        self.card_opens += 1;
    }

    fn openScreen(self: *Room) void {
        if (self.card_open) self.closeCard();
        self.screen_open = true;
        self.screen_opens += 1;
    }

    /// `closeCard`'s rule, for the screen's own context.
    fn closeScreen(self: *Room) void {
        self.screen_open = false;
        self.screen.close();
        self.screen_ui.clearInteraction();
    }

    /// Closing gives back the pointer and the keyboard in the same breath.
    ///
    /// Without `clearInteraction` a field that had focus when the card closed would still
    /// have it when the card came back, and a drag the card was closed in the middle of
    /// would still be active with nothing left to drag.
    fn closeCard(self: *Room) void {
        self.card_open = false;
        self.ui.clearInteraction();
    }

    /// Which way a clicked point is, or nothing when there is no point or it is reached.
    fn towardClick(self: *Room) core.math.Vec2 {
        const target = self.walk_to orelse return .zero;
        const at = self.playerAt() orelse return .zero;
        const to = target.sub(at);
        const distance = to.length();
        // Half a world unit, which is well inside the walker's own box: arrived means
        // arrived, and a target it can never be exactly on would jitter forever.
        if (distance < 0.5) {
            self.walk_to = null;
            return .zero;
        }
        return to.scale(1 / distance);
    }

    /// The pointer this frame: the device's, or the script's.
    ///
    /// **One value and one path.** The kernel and the game both read what this returns, so
    /// a scripted click cannot exercise a path a real one does not — the same rule
    /// `samples/sandbox` states about its scripted picks, kept here by construction rather
    /// than by care.
    fn drivePointer(self: *Room, engine: *app.Engine) Pointer {
        if (!self.autopilot) {
            const mouse = engine.input.mouse;
            return .{
                .at = mouse.position,
                .pressed = mouse.wasPressed(.left),
                .held = mouse.isHeld(.left),
                .released = mouse.wasReleased(.left),
            };
        }

        if (ScreenScript.phase(engine.frame_index)) |f| return self.driveScreen(f);

        const f = Script.phase(engine.frame_index) orelse {
            if (self.card_open) self.closeCard();
            return .{ .at = Script.parked };
        };

        if (f == 0 and !self.card_open) self.openCard();
        self.driveTyping(f);

        for (Script.presses) |press| {
            // Over the target for a moment either side of the press, because a widget is
            // hot only from the frame after the pointer arrives (`ui.Context.hot`) and a
            // click is a press *and* a release on the same control.
            if (f + 2 < press.at or f > press.at + 3) continue;
            return .{
                .at = self.aimAt(press.aim),
                .pressed = f == press.at,
                .held = f == press.at or f == press.at + 1,
                .released = f == press.at + 2,
            };
        }
        return .{ .at = Script.parked };
    }

    /// The screen's visit. It ends with the screen shut whatever became of the click on
    /// Close, so a failed click is a line in the log rather than a screen left over the hall.
    fn driveScreen(self: *Room, f: u64) Pointer {
        if (f == 0 and !self.screen_open) self.openScreen();
        if (f + 1 == ScreenScript.length and self.screen_open) {
            log.warn("the scripted visit to the mod screen did not close it; closing it", .{});
            self.closeScreen();
        }
        for (ScreenScript.presses) |press| {
            if (f + 2 < press.at or f > press.at + 3) continue;
            const at = self.screenAim(press.aim) orelse return .{ .at = Script.parked };
            return .{
                .at = at,
                .pressed = f == press.at,
                .held = f == press.at or f == press.at + 1,
                .released = f == press.at + 2,
            };
        }
        return .{ .at = Script.parked };
    }

    /// Just inside the left of what the screen recorded, half-way down its row. Nothing to
    /// aim at is a press not made: a room with no package that is a choice has nothing to
    /// turn off.
    fn screenAim(self: *const Room, aim: ScreenScript.Aim) ?core.math.Vec2 {
        const targets = self.screen.targets;
        const rect = switch (aim) {
            .choice_row => targets.choice_row,
            .conflicts => targets.tabs[1],
            .choice_toggle => targets.choice_toggle,
            .problems => targets.tabs[3],
            .revert => targets.revert,
            .close => targets.close,
        } orelse return null;
        return .init(rect.x + 8, rect.y + self.screen_ui.style.line_height / 2);
    }

    /// The middle of what the script is aiming at, from where the card last put it.
    fn aimAt(self: *const Room, aim: Script.Aim) core.math.Vec2 {
        const target: core.math.Rect = switch (aim) {
            .name => self.name_rect,
            .close => self.close_rect,
            // The card's own top edge. Nothing there is a widget, so a press on it is the
            // case `Context.pointer_blocked` exists for: the card is not a control and
            // still must not let a click through to the hall behind it.
            .surface => .init(self.card_rect.x, self.card_rect.y, self.card_rect.w, 4),
        };
        return .init(target.x + target.w / 2, target.y + target.h / 2);
    }

    /// The script typing the walker's name, one codepoint at a time.
    ///
    /// It clears the buffer first, which is the sample rewriting a field's storage under
    /// it — documented as allowed by `ui.textField`, and worth actually doing rather than
    /// only being told.
    fn driveTyping(self: *Room, f: u64) void {
        if (f == Script.clears_at) {
            self.name_len = 0;
            self.name_edited = false;
        }
        if (f < Script.types_from) return;
        if ((f - Script.types_from) % Script.types_every != 0) return;

        const wanted = (f - Script.types_from) / Script.types_every;
        const view = std.unicode.Utf8View.init(self.settings.walker_name) catch return;
        var it = view.iterator();
        var index: u64 = 0;
        while (it.nextCodepointSlice()) |slice| : (index += 1) {
            if (index != wanted) continue;
            // Through the same constructor the platform layer builds a real keystroke
            // with, so a scripted character is a character and not a shortcut past one.
            if (platform.event.TextInput.fromSlice(slice)) |typed| {
                self.typed[0] = typed;
                self.typed_len = 1;
            }
            return;
        }
    }

    /// The walker's name, over their head, in **world** units.
    ///
    /// This is what makes the text field's effect visible in the hall rather than only on
    /// the card: type a name and it is over the walker, on the same frame, with no second
    /// copy of the string anywhere between the two.
    fn nameplate(self: *Room) !void {
        if (self.name_len == 0) return;
        const at = self.playerAt() orelse return;
        const text = self.name[0..self.name_len];
        const size = render2d.measureText(self.font, text, .{ .position = .zero, .scale = 0.5 });
        try self.renderer.drawText(self.font, text, .{
            .position = .init(at.x - size.x / 2, at.y + self.settings.player_size),
            .scale = 0.5,
            .tint = .srgb8(210, 190, 160, 190),
            .layer = 4,
        });
    }

    // -- content reload -----------------------------------------------------------------------

    /// Rebuilds everything **derived** from content, if content has moved since last time.
    ///
    /// Called every frame, right after `beginFrame` — which is where a reload happens, so
    /// nothing gets to read a stale derivation. A handle follows a swap on its own; a
    /// `Region` cut from a texture and a string borrowed from a package's bytes do not, and
    /// this is the other half of that promise being kept by the caller.
    fn refresh(self: *Room, engine: *app.Engine) void {
        const generation = engine.contentGeneration();
        if (generation == self.content_generation) return;
        self.content_generation = generation;

        const previous = self.settings;
        self.readSettings(engine);
        self.reacquire(engine, &self.sheet_asset, previous.sheet, self.settings.sheet);
        self.reacquire(engine, &self.font_asset, previous.font, self.settings.font);
        self.deriveRegions(engine);
        self.resolveTheme(engine);

        self.map.build(self.gpa, engine, &self.renderer, &self.physics, self.settings.map);
        self.clips.build(self.gpa, engine);
        self.rebuildPlacements(engine);

        // The floor underfoot may now be a wall.
        self.settlePlayer();
        self.camera.zoom = self.settings.zoom;

        if (self.hum.isNone()) self.startHum();

        // A reload may have moved `room:config.main`. Whatever the player chose stays
        // chosen; everything else takes the new default at this frame boundary.
        if (self.prefs) |prefs| {
            prefs.resolve(engine);
            prefs.apply(engine, self.mixer);
            if (!prefs.volume.isUser()) self.volume = prefs.volume.value;
        }

        log.info("content reloaded: {d} of {d} lamps still lit", .{ self.lit, self.lamps });
    }

    fn readSettings(self: *Room, engine: *app.Engine) void {
        self.settings = Settings.read(engine);
        copyInto(&self.text.title, &self.text.title_len, self.settings.title);
        copyInto(&self.text.hint, &self.text.hint_len, self.settings.hint);
        copyInto(&self.text.won, &self.text.won_len, self.settings.won);
        copyInto(&self.text.label, &self.text.label_len, self.settings.lamp_label);
        copyInto(&self.text.card_title, &self.text.card_title_len, self.settings.card_title);
        copyInto(&self.text.name_label, &self.text.name_label_len, self.settings.name_label);
        copyInto(&self.text.volume_label, &self.text.volume_label_len, self.settings.volume_label);
        copyInto(&self.text.close_label, &self.text.close_label_len, self.settings.close_label);
        // Content names the walker until somebody renames them, and then it stops: a
        // reload that overwrote a name the player had typed would be the sample taking
        // something back that it had given away.
        if (!self.name_edited) copyInto(&self.name, &self.name_len, self.settings.walker_name);
    }

    fn copyInto(buffer: []u8, length: *usize, text: []const u8) void {
        length.* = @min(text.len, buffer.len);
        @memcpy(buffer[0..length.*], text[0..length.*]);
    }

    fn deriveRegions(self: *Room, engine: *app.Engine) void {
        if (self.renderer.textureRegion(self.textureOf(engine, self.sheet_asset))) |region| {
            self.sheet = region;
        }
        if (self.renderer.textureRegion(self.textureOf(engine, self.font_asset))) |region| {
            self.font.glyphs = region;
        }
        // From the font as it is now, every time content changes, so no region cut from a
        // replaced texture outlives it (`hardening.md` §8). A patch that does not fit the
        // texture is reported there and leaves the renderer's blank in use.
        self.ui_solid = if (self.settings.font_solid) |patch|
            app.uiSolidRegion(&self.renderer, self.font.glyphs.texture, patch)
        else
            null;
    }

    /// The card's look, from content. Resolved again whenever content changes, so a reload or
    /// a mod overriding `room:ui.theme` re-skins the card without a restart. A theme that
    /// cannot be used is one warning, and the card keeps `cardStyle`.
    fn resolveTheme(self: *Room, engine: *app.Engine) void {
        var diags: data.Diagnostics = .init(self.gpa, .default);
        defer diags.deinit(self.gpa);
        const fresh = app.resolveUiTheme(self.gpa, &engine.store, &engine.assets, &self.renderer, core.ContentId.fromString(theme_id), &diags) catch |err| blk: {
            log.warn("the ui theme could not be resolved ({t})", .{err});
            break :blk null;
        };
        for (diags.items.items) |d| log.warn("{s}", .{d.message});
        if (fresh != null) log.info("the card is drawn from {s}", .{theme_id});
        // The new theme first and then the old one released, so a texture both hold is not
        // unloaded and loaded again in between.
        self.ui.skin = null;
        if (self.theme) |*old| old.deinit(&engine.assets);
        self.theme = fresh;
    }

    fn reacquire(
        self: *Room,
        engine: *app.Engine,
        handle: *asset.AssetHandle,
        before: core.ContentId,
        after: core.ContentId,
    ) void {
        if (before.eql(after)) return;
        const fresh = engine.assets.acquire(self.gpa, after) catch |err| {
            log.warn("content now asks for {f}, which did not load ({t}); keeping the old one", .{ after, err });
            return;
        };
        engine.assets.release(handle.*);
        handle.* = fresh;
    }

    /// The registry holds a loader's product as one opaque word and never looks inside; the
    /// module that put a `TextureHandle` there is the one that may take it back out.
    fn textureOf(self: *Room, engine: *app.Engine, handle: asset.AssetHandle) render2d.TextureHandle {
        _ = self;
        const payload = engine.assets.payloadOf(handle) orelse return .none;
        return payload.asHandle(render2d.TextureHandle);
    }

    /// Teardown, strictly in reverse.
    ///
    /// **The mixer is shut down before the registry is torn down and deinitialised after**,
    /// which is `audio.md`'s three-call teardown: the loader has to go before `deinit`, and
    /// the mixer's asset references have to come back before the loader goes.
    fn deinit(self: *Room, engine: *app.Engine) void {
        // Before the collision world, because a plane's grid is registered in it and the
        // arrays that grid borrows are the plane's to free.
        self.map.deinit(self.gpa, engine, &self.physics);
        self.doors.deinit(self.gpa);
        self.lamp_bodies.deinit(self.gpa);
        self.physics.deinit(self.gpa);
        // The animation system holds a pointer to this and stops running when the world
        // below goes; nothing between here and there ticks.
        self.clips.deinit(self.gpa);

        // The host first: it holds the screen's theme and lends the screen's context.
        self.host.unbind();
        self.screen.deinit();
        self.screen_ui.deinit();

        self.ui.skin = null;
        if (self.theme) |*theme| theme.deinit(&engine.assets);
        self.theme = null;
        engine.assets.release(self.sheet_asset);
        engine.assets.release(self.font_asset);
        _ = engine.assets.unregisterLoader(self.gpa, asset.schemas.texture.id);
        // The same shape, with one extra step in the middle. `shutdown` closes the device
        // and hands back the asset reference every playing voice held; only then may the
        // loader go, or the registry would rightly report that the door's note is still
        // holding the sound it is unloading.
        if (self.mixer) |mixer| {
            mixer.shutdown();
            _ = engine.assets.unregisterLoader(self.gpa, asset.schemas.sound.id);
            mixer.deinit();
            self.mixer = null;
        }

        self.world.deinit();
        self.schemas.deinit(self.gpa);
        self.ui.deinit();
        self.overlay.deinit();
        self.renderer.deinit();
    }
};

/// How a failure that ended the run is described: before the frame loop it stopped the program
/// starting, and inside it, it stopped a program that was running.
fn stoppedAt(session: *const app.diagnostics.Session) []const u8 {
    return switch (session.stage) {
        .start, .discovery, .startup => "could not start",
        .running, .shutdown => "stopped",
    };
}

// -- tests -------------------------------------------------------------------------------

test "an M9-era preferences file keeps its window, volume and mods through the move to profiles" {
    const gpa = std.testing.allocator;
    const fixture = @embedFile("testdata/settings-v1.fset");

    // Every platform's user-data variable, pointed at a temporary directory.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = buf[0..try tmp.dir.realPath(std.testing.io, &buf)];
    const env = [_]platform.os.EnvVar{
        .{ .name = "HOME", .value = home },
        .{ .name = "XDG_DATA_HOME", .value = home },
        .{ .name = "APPDATA", .value = home },
    };
    var os = try platform.os.Os.init(gpa, .{ .env = &env, .app_name = app_name });
    defer os.deinit();
    const data_dir = try os.userDataDirAlloc(gpa);
    defer gpa.free(data_dir);
    try os.createDirPath(data_dir);
    const settings_path = try platform.os.joinPath(gpa, &.{ data_dir, app.settings.default_leaf });
    defer gpa.free(settings_path);
    try os.writeFile(settings_path, fixture);

    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);

    // The first start of this build: converted in memory, and the mods become "Default".
    {
        var prefs = try Preferences.open(gpa, os, false, false);
        defer prefs.deinit(gpa);
        prefs.resolveFrom(null);
        try std.testing.expectEqual(@as(u32, 1600), prefs.width.value);
        try std.testing.expectEqual(@as(u32, 900), prefs.height.value);
        try std.testing.expectEqual(@as(f32, 0.25), prefs.volume.value);
        try std.testing.expect(prefs.width.isUser() and prefs.volume.isUser());
        var mods = try app.ModSet.init(gpa, os, &.{}, .{ .required = &.{} }, &diags);
        defer mods.deinit();
        try prefs.attachProfiles(gpa, os, &mods);
        try std.testing.expectEqual(@as(?u32, 1), prefs.profile);
        // Version 1 kept them sorted, so the profile starts in content-id order.
        const want = [_][]const u8{ "brighter:lamps", "night:palette" };
        try std.testing.expectEqual(want.len, mods.pending().len);
        for (want, mods.pending()) |name, id| try std.testing.expectEqualStrings(name, mods.spelling(id).?);
        // The settings file is untouched until the player saves...
        const unsaved = try os.readFile(gpa, settings_path, 1 << 16);
        defer gpa.free(unsaved);
        try std.testing.expectEqualSlices(u8, fixture, unsaved);

        // ...and a save writes version 2, keeping version 1 beside it.
        prefs.file.touch();
        prefs.flush(gpa);
    }
    const saved = try os.readFile(gpa, settings_path, 1 << 16);
    defer gpa.free(saved);
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, saved[16..20], .little));
    const kept_path = try platform.os.joinPath(gpa, &.{ data_dir, app.settings.default_leaf ++ ".v1" });
    defer gpa.free(kept_path);
    const kept = try os.readFile(gpa, kept_path, 1 << 16);
    defer gpa.free(kept);
    try std.testing.expectEqualSlices(u8, fixture, kept);

    // The next start reads version 2, finds its profile by key, and creates nothing more.
    {
        var prefs = try Preferences.open(gpa, os, false, false);
        defer prefs.deinit(gpa);
        prefs.resolveFrom(null);
        try std.testing.expectEqual(@as(usize, 0), prefs.carried.ids.len);
        try std.testing.expectEqual(@as(?u32, 1), prefs.profile);
        try std.testing.expectEqual(@as(u32, 1600), prefs.width.value);
        try std.testing.expectEqual(@as(u32, 900), prefs.height.value);
        try std.testing.expectEqual(@as(f32, 0.25), prefs.volume.value);
        try std.testing.expect(prefs.width.isUser() and prefs.volume.isUser());
        var mods = try app.ModSet.init(gpa, os, &.{}, .{ .required = &.{} }, &diags);
        defer mods.deinit();
        try prefs.attachProfiles(gpa, os, &mods);
        try std.testing.expectEqual(@as(usize, 1), mods.profileList().len);
        // Version 1 kept them sorted, so the profile starts in content-id order.
        const want = [_][]const u8{ "brighter:lamps", "night:palette" };
        try std.testing.expectEqual(want.len, mods.pending().len);
        for (want, mods.pending()) |name, id| try std.testing.expectEqualStrings(name, mods.spelling(id).?);
    }
}

test "the room starts from a profile written before grants, and applying keeps that file aside" {
    const gpa = std.testing.allocator;
    const fixture = @embedFile("testdata/profile-v1.fset");

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = buf[0..try tmp.dir.realPath(std.testing.io, &buf)];
    const env = [_]platform.os.EnvVar{
        .{ .name = "HOME", .value = home },
        .{ .name = "XDG_DATA_HOME", .value = home },
        .{ .name = "APPDATA", .value = home },
    };
    var os = try platform.os.Os.init(gpa, .{ .env = &env, .app_name = app_name });
    defer os.deinit();
    const data_dir = try os.userDataDirAlloc(gpa);
    defer gpa.free(data_dir);
    const profile_dir = try platform.os.joinPath(gpa, &.{ data_dir, app.profiles.dir_name });
    defer gpa.free(profile_dir);
    try os.createDirPath(profile_dir);
    const profile_path = try platform.os.joinPath(gpa, &.{ profile_dir, "1.fset" });
    defer gpa.free(profile_path);
    try os.writeFile(profile_path, fixture);

    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    const want = [_][]const u8{ "rug:content", "gone:lamps", "night:content", "lamps:content" };
    for (0..2) |_| {
        var prefs = try Preferences.open(gpa, os, false, false);
        defer prefs.deinit(gpa);
        prefs.resolveFrom(null);
        var mods = try app.ModSet.init(gpa, os, &.{}, .{ .required = &.{} }, &diags);
        defer mods.deinit();
        try prefs.attachProfiles(gpa, os, &mods);
        try std.testing.expectEqual(@as(?u32, 1), prefs.profile);
        try std.testing.expectEqualStrings("Night run ✨", mods.profileList()[0].name);
        try std.testing.expectEqual(want.len, mods.pending().len);
        for (want, mods.pending()) |name, id| try std.testing.expectEqualStrings(name, mods.spelling(id).?);
        try std.testing.expect(mods.consented(core.ContentId.fromString("night:content"), 3));
        try mods.apply();
    }
    const kept_path = try platform.os.joinPath(gpa, &.{ profile_dir, "1.fset.v1" });
    defer gpa.free(kept_path);
    const kept = try os.readFile(gpa, kept_path, 1 << 16);
    defer gpa.free(kept);
    try std.testing.expectEqualSlices(u8, fixture, kept);
}

test "the mod screen, through the public table, changes the player's list by a click and takes it back" {
    const gpa = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = buf[0..try tmp.dir.realPath(std.testing.io, &buf)];
    var os = try platform.os.Os.init(gpa, .{ .env = &.{}, .app_name = app_name });
    defer os.deinit();
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);

    // A player whose list names two packages no longer installed: both are rows, both are
    // choices, and taking one off the list is a change a click makes.
    var mods = try app.ModSet.init(gpa, os, &.{}, .{ .required = &.{} }, &diags);
    defer mods.deinit();
    try mods.attachProfiles(try app.profiles.Store.open(gpa, os, home, false), null, .{
        .name = "Default",
        .enabled = &.{ "gone:lamps", "gone:rug" },
    });
    _ = try mods.start(&.{}, &diags);

    const font: render2d.BitmapFont = .{
        .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} },
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 95,
    };
    var context: ui.Context = .init(gpa, cardStyle(uiFontOf(font)));
    defer context.deinit();
    const Saves = struct {
        fn record(_: ?*anyopaque, _: u32) bool {
            return true;
        }
    };
    var host: abi.Host = .{
        .ui_context = &context,
        .mod_set = &mods,
        .mods_write = .{ .save_active_profile = Saves.record },
    };
    host.bind();
    defer host.unbind();

    var screen: mods_screen.Screen = .init(gpa, @ptrCast(@alignCast(abi.TableOf(abi.Host).getApi(abi.api_version_3).?)));
    defer screen.deinit();
    const viewport: abi.UiRect = .{ .w = 1280, .h = 720 };
    const Frame = struct {
        fn at(h: *abi.Host, s: *mods_screen.Screen, where: core.math.Vec2, phase: @TypeOf(.up)) void {
            h.ui_input = ui.Input.at(where, phase);
            s.frame(viewport, ".../mods");
        }
        fn middle(rect: ?abi.UiRect) !core.math.Vec2 {
            const r = rect orelse return error.TestUnexpectedResult;
            return .init(r.x + 8, r.y + 10);
        }
    };

    Frame.at(&host, &screen, .init(-1, -1), .up);
    try std.testing.expect(!context.wantsPointer());

    // A click on the first row's box: hot, pressed, released, and acted on after the frame.
    const toggle = try Frame.middle(screen.targets.choice_toggle);
    Frame.at(&host, &screen, toggle, .up);
    Frame.at(&host, &screen, toggle, .pressed);
    try std.testing.expect(context.wantsPointer());
    Frame.at(&host, &screen, toggle, .released);
    try std.testing.expectEqual(@as(usize, 1), mods.pending().len);
    try std.testing.expectEqualStrings("gone:rug", mods.spelling(mods.pending()[0]).?);
    try std.testing.expect(mods.changed());
    try std.testing.expectEqual(@as(u64, 1), screen.changes);

    // Revert, which the change enabled, takes it back without anything being saved.
    Frame.at(&host, &screen, .init(-1, -1), .up);
    const revert = try Frame.middle(screen.targets.revert);
    Frame.at(&host, &screen, revert, .up);
    Frame.at(&host, &screen, revert, .pressed);
    Frame.at(&host, &screen, revert, .released);
    try std.testing.expectEqual(@as(usize, 2), mods.pending().len);
    try std.testing.expect(!mods.changed());
    try std.testing.expectEqual(@as(u64, 1), screen.reverts);

    // And Close asks the room to close it, after the frame.
    const close = try Frame.middle(screen.targets.close);
    Frame.at(&host, &screen, close, .up);
    Frame.at(&host, &screen, close, .pressed);
    Frame.at(&host, &screen, close, .released);
    try std.testing.expect(screen.close_requested);
}

test {
    _ = mods_screen;
}
