//! `samples/sandbox` — the smallest thing that exercises the engine.
//!
//! It opens a window, logs input, runs the fixed-timestep loop, draws thousands of sprites
//! under a camera that pans, zooms and picks, survives being resized, and exits cleanly.
//!
//! The rendering is deliberately run on **both** backends rather than only where it is
//! visible. Under `-Drhi=null` the same command stream goes through the validation backend,
//! so the headless run is a continuous check that what Metal accepts also satisfies the ten
//! rules of `docs/design/rhi.md` §11 — which is exactly the cross-check M1 exists to
//! establish.
//!
//! It is also the reference for what a game's entry point looks like. A game lives in its
//! own repository and consumes Foundry as a dependency (ADR-0017), but its `main` is this
//! one: marshal the environment, configure, initialise, loop, tear down.
//!
//! **A sample is not a game.** When one starts wanting features rather than demonstrating
//! them, it has outgrown this repository.

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");

const app = @import("app");
const core = @import("core");
const asset = @import("asset");
const audio = @import("audio");
const data = @import("data");
// The in-process debug overlay, which a game opts into by importing it and by nothing
// else (ADR-0025). Nothing in the engine depends on it; this sample does.
const debug = @import("debug");
const physics2d = @import("physics2d");
const platform = @import("platform");
const render2d = @import("render2d");
const rhi = @import("rhi");
const scene = @import("scene");
// A game owns its overlay the same way it owns its world: `app` supplies the walker that
// turns a described frame into draw calls, and the widgets themselves are the game's to
// call. So the sample names `ui` directly, exactly as it names `scene` and `physics2d`.
const ui = @import("ui");
// Tier 2, which the sample opts into the same way it opts into the overlay: by naming it.
// The build supplies the real host when it has Lua and a do-nothing one when it does not,
// so nothing below ever asks which build this is (ADR-0029).
const scripting = @import("scripting");
// M16's connected demonstration, opted into at launch and never at build: the host half is
// this file's neighbour, and the shared markers it drives see only the public header.
const network = @import("connected.zig");

/// Routes Foundry's logging through the engine's sink. One line, in the root source file.
pub const std_options = app.std_options;

const log = core.log.scoped(.sandbox);

/// What the sample's keys do.
///
/// Logged once at startup and listed in the overlay's second panel, which is what the
/// scroll region and the filter field are demonstrated on: a list long enough to need
/// scrolling and worth filtering, made of strings that already existed.
const bindings = [_][]const u8{
    "wasd - walk the player",
    "arrows - pan the camera",
    "shift - pan faster",
    "right or middle drag - pan",
    "wheel - zoom about the cursor",
    "left click - pick a sprite",
    "c - follow the player again",
    "[ and ] - narrow or widen the text panel's paragraphs",
    "r - resize the window",
    "f5 - save the world",
    "f9 - load the world",
    "escape - quit",
};

/// **What loads, and in what order — the mod set's answer, not this sample's.**
///
/// The sample names two things: the package it cannot run without (`foundry:core`, package
/// zero) and the package it *is*. Both are required, so neither is ever a player's choice.
/// Everything else comes from the roots it grants, and the order from the manifests those
/// packages carry and the order the player saved (ADR-0027, ADR-0040). `app.ModSet` finds,
/// resolves and remembers all of it, so a mod screen asks the same object startup did.
///
/// **`FOUNDRY_SANDBOX_PACKAGES` is a list of content ids**, not of filenames — enable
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
    scripts: *scripting.Host,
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
        .required = &.{ try data.contentId("foundry:core"), try data.contentId("sandbox:content") },
    }, &diags);
    errdefer mods.deinit();

    // **What the player enabled**: their active profile, named by the preferences read
    // before anything was discovered — which is why §4 puts settings ahead of discovery.
    try prefs.attachProfiles(gpa, os, &mods);
    for (mods.pending()) |id| log.info("enabling '{s}' (profile {?d})", .{ mods.spelling(id).?, mods.savedProfile() });

    var extra: std.ArrayList(core.ContentId) = .empty;
    defer extra.deinit(gpa);
    if (envValue(env, "FOUNDRY_SANDBOX_PACKAGES")) |text| {
        var it = std.mem.splitScalar(u8, text, ',');
        while (it.next()) |raw| {
            const name = std.mem.trim(u8, raw, " ");
            if (name.len == 0) continue;
            const id = data.contentId(name) catch {
                log.warn("FOUNDRY_SANDBOX_PACKAGES: '{s}' is not a content id", .{name});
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
        // A package that carries a script is noted here, while the set that owns its
        // strings is alive. Its base goes to the content loader; the script host receives
        // identity only and reaches source through the mounted public asset path.
        scripts.note(entry);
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

// ---------------------------------------------------------------------------------------
// What the player chose, and where it is kept.

/// The directory this application's user data lives under, inside the OS's per-user
/// location. **Bootstrap identity**: chosen by the build, seen by players and mod authors on
/// disk, and not something a content record may move (ADR-0031). The room has its own, and
/// the two never share a file — that separation is part of what §12 asks to be shown.
const app_name = "foundry-sandbox";

/// The product's own version, which is not the engine's and not the ABI's (§4). A game
/// states its own; this is the sample stating the one its release description carries.
const product_version = "0.9.0";

/// The window size and the master volume, resolved out of the three layers §4 names: this
/// sample's own fallback, the `sandbox:config.main` record its package carries, and
/// `settings.fset` in the user's data directory.
///
/// The sandbox has no volume slider and is not getting one — M9 adds no gameplay and no
/// settings UI (`distribution.md` §2). It still *applies* a resolved volume, because
/// applying a setting and offering a control for it are different things. What it persists
/// is the window size, which a player changes by dragging an edge.
///
/// `app.settings.File` owns what is the same for every application. What is here is this
/// sample's: which fields exist, what counts as usable, and where a value goes.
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

    /// This application's own settings schema — not content, not merged, no manifest
    /// (ADR-0031). The spelling differs from the room's, which is what keeps the two
    /// samples' files from ever being read as each other's.
    ///
    /// **Version 2 (M14):** the enabled packages left for a profile of their own, in the
    /// player's order, and the active profile's key arrived (ADR-0040).
    const schema: data.Schema = .{
        .id = data.SchemaId.parse("sandbox:preferences") catch unreachable,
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

    const record_id = "sandbox:config.main";

    const fallback_width: u32 = 1280;
    const fallback_height: u32 = 720;
    const fallback_volume: f32 = 1;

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

    /// Resolves every value the player has not already chosen in this session. A field
    /// whose origin is already `.user` is left alone: a content reload may move a default
    /// and may not move a choice (§5).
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

    fn apply(self: *Preferences, engine: *app.Engine, mixer: ?*audio.Mixer) void {
        if (mixer) |m| m.setMasterGain(self.volume.value);

        const info = engine.windowInfo() orelse return;
        if (info.logical_size.width == self.width.value and info.logical_size.height == self.height.value) return;
        engine.setWindowSize(.{ .width = self.width.value, .height = self.height.value }) catch |err| {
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

    /// What gets written: the player's own choices, and nothing else. A value still coming
    /// from content is left absent, because writing it back would freeze it — the package
    /// that supplied it could never change it again.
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
/// `sandbox:config.main`, so a package loaded after this one can change it (`vulkan.md` §9).
///
/// The engine supplies no icon and decodes none for a window. The sample registers a loader for
/// its own kind, as a mod adding an asset kind would (I6), decodes the PNG with Foundry's own
/// decoder, lends the pixels to the window for one call and releases the image. Every failure
/// is the package's or the window system's, so it is reported and the window keeps its default.
const WindowIcon = struct {
    const schema = data.SchemaId.parse("sandbox:icon") catch unreachable;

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

/// The null platform backend has no window and no way to deliver a quit event, so a
/// headless run bounds itself instead of hanging forever. Overridable so that a windowed
/// run can also be bounded, which is what makes this usable as an automated check.
const default_headless_frames: u64 = 600;

/// What this build is, for the head of a session's log (`distribution.md` §4).
///
/// Assembled by the application, because none of it is the engine's to know: the ABI's
/// version is not a product version, and a header that guessed would be wrong on the one
/// build somebody asks about.
fn buildIdentity() app.diagnostics.Build {
    return .{
        .application = "Foundry Sandbox",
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

    // **Offline unless told otherwise, and never insecurely.** The only arguments the
    // sandbox takes choose a connected mode and name the operator's credentials for it.
    var arguments = try init.minimal.args.iterateAllocator(gpa);
    defer arguments.deinit();
    var argv: std.ArrayList([]const u8) = .empty;
    defer {
        for (argv.items) |arg| gpa.free(arg);
        argv.deinit(gpa);
    }
    while (arguments.next()) |arg| try argv.append(gpa, try gpa.dupe(u8, arg));
    const launch = network.parseArgs(argv.items) catch |err| {
        var buffer: [1024]u8 = undefined;
        var out = if (err == error.Help) std.Io.File.stdout().writer(init.io, &buffer) else std.Io.File.stderr().writer(init.io, &buffer);
        out.interface.writeAll(network.usage) catch {};
        out.interface.flush() catch {};
        // A mistyped command line is the operator's to fix, not a crash to trace.
        std.process.exit(if (err == error.Help) 0 else 2);
    };

    // Zig 0.16 hands the environment to the entry point rather than exposing it
    // ambiently, and Foundry keeps it that way on purpose: configuration read from the
    // air is a hidden input (I9).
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
    // machine running it (I9). `FOUNDRY_SANDBOX_DIAGNOSTICS` opts one back in, which is how a
    // scripted run can demonstrate the thing at all.
    const budgeted = envValue(env, "FOUNDRY_SANDBOX_FRAMES") != null or platform.backend == .null;
    const keep = !budgeted or envValue(env, "FOUNDRY_SANDBOX_DIAGNOSTICS") != null;
    const session = try app.diagnostics.Session.open(gpa, os, buildIdentity(), .{ .enabled = keep });
    defer session.deinit();
    if (session.logPath()) |leaf| {
        // **Relative, deliberately.** The absolute path runs through this user's home
        // directory, and this line is captured into the very file it names — §10 says a log
        // does not collect home paths, and the easiest way to keep that true is not to
        // write one. Where `logs/` lives is in the shipping guide.
        log.info("this session's log: {s}/{s}", .{ app.diagnostics.dir_name, leaf });
    }

    run(gpa, env, os, session, launch) catch |err| {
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
    launch: network.Launch,
) !void {
    // The backend is a compile-time property of the build, so the sample can ask what it
    // was built against rather than discovering it by failing.
    const headless = platform.backend == .null;

    // **Discovery happens before the engine exists**, which is not an accident of ordering:
    // finding out what is installed must not require deciding what to load, because what to
    // load is the answer (`public-abi.md` §13, phase 1). So the sample opens its own `Os`,
    // asks where content lives, discovers, resolves — and only then builds an engine, which
    // is handed both the directory and the order so the two cannot disagree.
    session.setStage(.discovery);
    const content_dir = try installedContentDir(gpa, discovery_os);
    defer gpa.free(content_dir);

    // Declared before discovery, because it is discovery that finds the scripts — and
    // torn down after the world is built, which is why its `defer` is registered below
    // rather than here. Deferred teardown runs in reverse, and the world has to outlive
    // the scripts that were registered into it (`scripting.md` §10).
    // **Before discovery**, because the set of packages a player enabled is one of the
    // things kept here (`distribution.md` §4, startup order). A budgeted run reads them and
    // never writes them; a headless one does neither.
    const budgeted = envValue(env, "FOUNDRY_SANDBOX_FRAMES") != null or headless;
    var prefs = try Preferences.open(gpa, discovery_os, headless, budgeted);
    defer prefs.deinit(gpa);

    var scripts: scripting.Host = .{};
    // Keep the deterministic headless bar independent of ambient user state, while an
    // explicit package-list input still makes an outside-tree user script runnable under
    // the null backend. Windowed runs always consider the user's `mods/` directory.
    const include_user_packages = !headless or envValue(env, "FOUNDRY_SANDBOX_PACKAGES") != null;
    var mods = try openMods(
        gpa,
        discovery_os,
        content_dir,
        env,
        &prefs,
        include_user_packages,
        &scripts,
        session,
    );
    defer mods.deinit();
    // Borrowed from the set, which outlives the engine's copy of them.
    const packages = try mods.contentPackages(gpa);
    defer gpa.free(packages);

    // **Two counted allocators, and the split is the report.** The engine does not wrap
    // the allocator it was handed — it does not own it — so counting it is the caller's
    // choice to make and the caller's to name (`debug-overlay.md` §5). Everything the
    // engine allocates goes through the first of these, including the engine struct
    // itself, and everything this sample allocates goes through the second.
    var engine_memory = core.mem.Counted.init("engine", gpa);
    var sample_memory = core.mem.Counted.init("sample", gpa);

    var engine = try app.Engine.init(engine_memory.allocator(), .{
        .env = env,
        .app_name = "foundry-sandbox",
        .log_level = .debug,
        .headless = headless,
        // **Off for a headless run**, which is not a performance decision. The null
        // platform's clock advances per *reading*, so a profiler reading it changes how
        // much simulated time each frame carries and therefore how many steps a fixed
        // frame count produces. The headless run is the deterministic one, so it does not
        // get an observer that moves the thing it observes. A windowed build reads a real
        // monotonic clock, where a reading costs time but does not create it.
        .profiler = !headless,
        .workers = workersFrom(env),
        .tick_rate_hz = 60,
        .window = .{
            .title = "Foundry Sandbox",
            .logical_width = 1280,
            .logical_height = 720,
            .surface = app.window_surface,
        },
        .content_dir = content_dir,
        .content = packages,
    });
    defer engine.deinit();
    _ = try engine.registerMemory(&engine_memory);
    _ = try engine.registerMemory(&sample_memory);

    // The renderer and its sprites, created once and torn down explicitly before the engine
    // and its device. `Renderer.deinit` retires its GPU objects without idling; the RHI keeps
    // them through any work still in flight (ADR-0035).
    var field = try SpriteField.init(sample_memory.allocator(), engine.gpu, engine.jobs());
    defer field.deinit(engine);
    field.prefs = &prefs;
    try field.load(engine);

    // §4 step 4: the built-in fallback, then the package's own record, then whatever the
    // player saved — resolved once content is loaded, and applied through the interfaces
    // that already existed, before the first ordinary frame.
    prefs.resolve(engine);
    prefs.apply(engine, field.mixer);
    WindowIcon.apply(engine);
    log.info("window {d}x{d} ({t}), volume {d:.2} ({t})", .{
        prefs.width.value,
        prefs.height.value,
        prefs.width.origin,
        prefs.volume.value,
        prefs.volume.origin,
    });

    // **Last to start and first to stop.** Scripts need the world the field just built,
    // and the world has to outlive the systems registered into it — so this `defer` is
    // registered after the field's and therefore runs before it.
    defer scripts.deinit();
    scripts.start(sample_memory.allocator(), engine, &field.world, &field.storages);
    field.scripts = &scripts;
    field.resumeSave(engine);

    // **Connected, if the command line asked.** After the scripts, so a table they bound is
    // the one networking joins, and torn down before them for the same reason.
    var connected: ?*network.Connected = null;
    if (launch.mode != .offline) {
        const until: ?u32 = if (envValue(env, "FOUNDRY_SANDBOX_NET_UNTIL_DEPARTED")) |text|
            std.fmt.parseInt(u32, text, 10) catch null
        else
            null;
        connected = try network.Connected.open(
            sample_memory.allocator(),
            discovery_os,
            engine,
            &field.renderer,
            hudStyle(field.uiFont()),
            launch,
            mods.loaded().?.order,
            .{
                .plan = envValue(env, "FOUNDRY_SANDBOX_NET_PLAN"),
                .until_departed = until,
                .ballast = if (envValue(env, "FOUNDRY_SANDBOX_NET_BALLAST")) |text| std.fmt.parseInt(u32, text, 10) catch 0 else 0,
                .measure = envValue(env, "FOUNDRY_SANDBOX_NET_MEASURE") != null,
            },
            &scripts,
            headless,
        );
    }
    defer if (connected) |cn| cn.close();
    field.connected = connected;
    // **Headless pacing, as host policy.** The null clock moves a fixed amount per reading,
    // and a frame reads it once; a connected run makes that amount one fixed step, and the
    // loop below sleeps one step of real time a frame, so a headless server ticks at its
    // rate in real time — still exactly reproducible, never a busy loop.
    if (comptime platform.backend == .null) {
        if (connected != null) engine.platform.setClockStep(engine.step_delta);
    }

    field.pick_every = everyFrames(engine, "FOUNDRY_SANDBOX_PICK_EVERY");
    field.walk_every = everyFrames(engine, "FOUNDRY_SANDBOX_WALK");

    const frame_limit = frameLimit(engine, headless);

    if (headless) {
        log.info("headless build ({t} backend): running {d} frames", .{ platform.backend, frame_limit.? });
    } else {
        const info = engine.windowInfo().?;
        log.info("window: {d}x{d} points, {d}x{d} pixels, scale {d:.2}", .{
            info.logical_size.width, info.logical_size.height,
            info.pixel_size.width,   info.pixel_size.height,
            info.scale,
        });
        const caps = engine.gpu.capabilities();
        log.info("gpu: '{t}' backend, surface {t}, {d} bind groups, {d} inline bytes", .{
            rhi.backend, caps.surface_format, caps.max_bind_groups, caps.max_inline_constant_bytes,
        });
        if (engine.nativeSurface()) |surface| {
            if (!surface.isNone()) {
                // The seam: `platform` produced it, `rhi` consumed it, and neither knows
                // what the other's library is.
                log.info("native surface ready: {t}", .{surface.kind});
            } else {
                log.info("no native surface; the clear goes to an offscreen target", .{});
            }
        }
        // One list, logged here and — because the console reads the log ring — listed in
        // the overlay for free. Two copies of a key map is how a sample ends up documenting
        // a binding it no longer has, and now there is not even a second reader.
        for (bindings) |line| log.info("{s}", .{line});
        if (field.save_path) |path| {
            log.info("f5 and f9 use '{s}'", .{path});
        }
    }

    var reported_tick: u64 = 0;
    // The next frame's start in real time, for a paced headless connected run.
    var pace_next: u64 = 0;
    var size_index: usize = 0;
    const auto_resize_every = everyFrames(engine, "FOUNDRY_SANDBOX_RESIZE_EVERY");

    session.setStage(.running);
    // `FOUNDRY_SANDBOX_FRAME_FAULT`, read once. Frames skipped for want of an image are counted,
    // so a run that was minimised says so at exit.
    const frame_fault = frameFault(engine);
    var skipped_frames: u64 = 0;

    while (!engine.shouldQuit()) {
        engine.beginFrame();

        // Immediately after `beginFrame`, which is where a hot reload happens. Anything the
        // sample derived from content is derived again here, before the frame reads it.
        field.refresh(engine);

        field.typed_len = 0;
        while (engine.nextEvent()) |ev| {
            field.noteEvent(ev);
            report(ev);
        }

        // **Before the simulation reads a key, not after.** The overlay has a filter box in
        // it, and a frame that walked the player and then discovered the keyboard had been
        // taken would have walked them anyway. `describeUi` draws nothing; it decides what
        // the user is pointing at and typing into, which is what everything below needs to
        // know before it acts.
        {
            // **The game times what the game owns**, and this is the first of four such
            // scopes. The engine's spans are the frame's skeleton; nothing inside one of
            // these is measured by a subsystem timing itself, because `scene` and
            // `physics2d` cannot read a clock at all (`debug-overlay.md` §4.1).
            var s = engine.beginScope("describe ui");
            defer s.end();
            try field.describeUi(engine);
            try field.describeTextPanel(engine);
        }
        if (connected) |cn| {
            cn.frame();
            if (cn.wantsQuit()) engine.requestQuit();
        }

        var simulate = engine.beginScope("simulate");
        while (engine.nextStep()) |step| {
            // The only place simulation happens. It reads `step.input`, never the device.
            if (step.input.wasPressed(.escape)) engine.requestQuit();

            // And the world advances here, once per fixed step, for the same reason.
            // Nested one deep inside `simulate`, so a frame that ran several steps shows
            // several of these and the sum is visibly the parent's.
            var stepped = engine.beginScope("step");
            field.step(step);
            if (connected) |cn| cn.step(&step.input, !field.wantsKeyboard());
            stepped.end();

            // Once per second of *simulation* time, not wall-clock time.
            if (step.tick - reported_tick >= 60) {
                reported_tick = step.tick;
                log.debug("tick {d}, frame {d}, sim {d}ms, alpha {d:.2}", .{
                    step.tick,
                    engine.frame_index,
                    step.elapsed.toMillis(),
                    engine.alpha(),
                });
            }
        }
        simulate.end();
        if (connected) |cn| cn.flush();

        // Resizing, deliberately **outside** the step loop: which shape a window is is a
        // presentation concern, not simulation, and a simulation step that resized a window
        // would be reaching outside the world it is meant to be computing. It reads the
        // frame's input snapshot, which is the same value every step of this frame saw, so
        // it cannot disagree with them (I9).
        if (!headless) {
            // `r` is a letter before it is a binding: while the overlay's filter box has
            // the keyboard, typing one must not resize the window.
            const advance = (engine.input.wasPressed(.r) and !field.wantsKeyboard()) or blk: {
                const every = auto_resize_every orelse break :blk false;
                break :blk engine.frame_index > 0 and engine.frame_index % every == 0;
            };
            if (advance) {
                size_index = (size_index + 1) % size_cycle.len;
                requestResize(engine, size_cycle[size_index]);
            }
        }

        // Rendering, in two halves that are deliberately different jobs. The game builds
        // a draw list; the engine owns the frame and the pass. What it draws is whatever
        // the last simulation step left in the world — no interpolation between the two
        // most recent transforms yet, which is what `engine.alpha()` is for and what the
        // world now finally has the two states to make possible.
        field.control(engine);
        {
            var s = engine.beginScope("audio");
            defer s.end();
            field.audioFrame();
        }
        {
            // The draw list, built by the game. What the engine does with it afterwards is
            // `render.prepare` and `render.record`, which are the engine's own spans — so
            // the profile separates "deciding what to draw" from "drawing it", which are
            // the two answers a person needs to tell apart.
            var s = engine.beginScope("submit");
            defer s.end();
            try field.submit(engine);
        }

        armFrameFault(engine, frame_fault);
        var skipped = false;
        engine.renderFrame(.{ .label = "sprites", .clear = clearColor(engine) }, &field.renderer) catch |err| {
            // Only an image that is not there this frame — minimised, occluded, or every one
            // still in flight — is skipped, and counted. Anything else ends the run, and the
            // session records a failure rather than a clean exit (ADR-0035).
            if (!app.Engine.frameSkippable(err)) {
                log.err("frame {d} failed: {t}", .{ engine.frame_index, err });
                return err;
            }
            skipped_frames += 1;
            skipped = true;
        };
        if (!skipped) field.tallyText();

        engine.endFrame();

        // Once a second of wall-clock frames, report what the batcher actually did. A
        // batch count you cannot see is a batch count you cannot tune, which is why M2's
        // roadmap entry asks for statistics at all.
        if (engine.frame_index % 120 == 0) {
            const stats = field.renderer.frameStats();
            log.debug("frame {d}: {d} sprites ({d} glyphs, {d} tiles), {d} batches, {d} draw calls, {d} KiB of vertices, {d:.1}ms/frame, zoom {d:.2}", .{
                engine.frame_index,
                stats.sprites,
                stats.glyphs,
                // The number `tilemaps-and-collision.md` §10 names as the trigger for ever
                // caching a tilemap. Visible from the day there is one to count.
                stats.tiles,
                stats.batches,
                stats.draw_calls,
                stats.vertex_bytes / 1024,
                engine.frameDelta().toSecondsF32() * 1000,
                field.camera.zoom,
            });
            reportProfile(engine);
        }

        // A windowed Metal build is paced by the display: the layer has vsync enabled, so
        // acquiring the next drawable blocks. The null backend has no swapchain to wait on
        // and would otherwise spin as fast as the CPU allows, so that path keeps the crude
        // yield. Still deliberately not inside `Engine` — pacing is renderer policy.
        if (!headless and rhi.backend == .null) engine.os.sleep(.fromMillis(2));
        // A connected headless run is paced to real time, one fixed step a frame, because the
        // peers on its sockets are: without it the synthetic clock would run the server's
        // ticks as fast as the CPU allows and call it a network (`networking.md` §9).
        if (headless and connected != null) {
            // To an absolute schedule, so the sleep's overshoot does not accumulate into a
            // slower tick rate; a long stall is not repaid by a burst of catching up.
            const now = discovery_os.monotonicNanos();
            const step_ns: u64 = @intCast(engine.step_delta.ns);
            pace_next = if (pace_next == 0) now + step_ns else pace_next + step_ns;
            if (pace_next > now) {
                engine.os.sleep(.fromNanos(@intCast(pace_next - now)));
            } else if (now - pace_next > 250 * std.time.ns_per_ms) {
                pace_next = now;
            }
        }

        // A skipped frame presented nothing, so nothing waited for the display. A minimised
        // Vulkan window reports an unavailable surface at once, and without this the loop ran
        // over 500 frames a second on a whole core (`vulkan.md`, Step 9). One simulation step,
        // slept after the frame's own work, keeps input, audio and the fixed step moving at a
        // little under the rate a presenting frame gives them.
        if (skipped) engine.os.sleep(engine.step_delta);

        // A change that has stopped changing gets written. Never inside the frame that
        // made it, so a drag costs one write rather than one per frame.
        prefs.tick(gpa);

        // Once a frame, and outside the log lock: `drainSession` copies under it and this
        // writes after it, so a slow disk never stalls a thread that is trying to log (§10).
        session.drain();

        if (frame_limit) |limit| {
            if (engine.frame_index >= limit) break;
        }
    }

    // A normal shutdown, which is the other moment §6 names. A fatal exit reaches none of
    // this, deliberately: there is nothing trustworthy to write from a broken process.
    session.setStage(.shutdown);
    prefs.flush(gpa);

    // On the way out, so a scripted run leaves a save behind for the next one to read.
    // That is the only honest check that a world survives a *restart* rather than a round
    // trip through memory in one process.
    if (field.save_path) |path| {
        field.reportAnimation("saved");
        field.saveWorld(engine, path);
    }

    // The number that says collision happened rather than compiled. A scripted walk that
    // reports zero contacts has driven through the walls, and the map is 12x10 with a solid
    // border — there is nowhere to walk that does not eventually reach one.
    if (field.player) |entity| {
        const at = field.playerAt() orelse core.math.Vec2.zero;
        // The animation reported the same way and for the same reason: a run nobody
        // watched should say whether the clip actually advanced, and a `frame 0` after
        // three hundred ticks of walking is a system that was registered and never ran.
        const showing = field.animationOf(entity);
        log.info("player finished at ({d:.1}, {d:.1}) with {d} contact(s), on frame {d} of {f} after {d} tick(s)", .{
            at.x,
            at.y,
            field.contacts,
            if (showing) |a| a.frame else 0,
            if (showing) |a| a.clip else core.ContentId.none,
            if (showing) |a| a.elapsed_ticks else 0,
        });
    }

    if (skipped_frames > 0) log.info("{d} frame(s) skipped: no presentation image", .{skipped_frames});
    const t = field.text;
    if (t.frames == 0) log.info("text: no panel drawn", .{}) else log.info("text: {d} frames of the text panel, {d} glyphs drawn in all, {d} rasterized, {d} of them after the first {d} frames, at most {d} page(s), {d} dropped", .{ t.frames, t.glyphs, t.rasterized, t.late_rasterized, TextPanel.warm_frames, t.pages, t.dropped });
    // `game-ui.md` §12: the swept title is one raster at every scale, so a run nobody typed
    // into, at one window scale, rasterizes nothing once warm.
    if (budgeted and t.late_rasterized != 0 and !field.panel.disturbed) {
        log.err("text: {d} glyph(s) rasterized after warm-up; the swept title should need none", .{t.late_rasterized});
        return error.TextNotFlat;
    }
    // `text.md` §10: a dropped glyph is a page count too small for the panel's text.
    if (t.frames != 0 and (t.glyphs == 0 or t.dropped != 0)) {
        log.err("text: the panel drew {d} glyphs and dropped {d}", .{ t.glyphs, t.dropped });
        return error.TextDropped;
    }
    log.info("clean exit after {d} frames, {d} ticks, {d}ms simulated, {d} sound(s) started", .{
        engine.frame_index,
        engine.stepper.tick,
        engine.elapsed().toMillis(),
        field.sounds_played,
    });
    summariseResources(engine);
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

/// A handful of `info` lines at exit: what memory was held, and what the frames cost.
///
/// At `info` rather than `debug` on purpose. `core.log.compiled_level` drops `debug` in a
/// release build, and a release build is exactly the one whose numbers are worth reading —
/// a profile that only exists in the mode where everything is slow is a profile of the
/// wrong program.
fn summariseResources(engine: *app.Engine) void {
    // Memory first, and **not** behind the profiler: counting allocations and timing a
    // frame are separate opt-ins, and a headless run that reports its memory while
    // declining to profile itself is exactly the combination this sample uses.
    var it_mem = engine.memory();
    while (it_mem.next()) |counter| {
        log.info("memory '{s}': {d} KiB live, {d} KiB peak, {d} allocations, {d} frees, {d} refused", .{
            counter.name,
            counter.live_bytes / 1024,
            counter.peak_bytes / 1024,
            counter.allocations,
            counter.frees,
            counter.failures,
        });
    }
    log.info("frame arena peak: {d} bytes", .{engine.frameArenaHighWater()});

    const recorder = engine.profiler() orelse return;

    var totals: [240]i64 = undefined;
    var scratch: [240]i64 = undefined;
    var count: usize = 0;
    var it = recorder.frames();
    while (it.next()) |frame| : (count += 1) {
        if (count == totals.len) break;
        totals[count] = frame.total_ns;
    }
    if (count == 0) return;
    const summary = core.profile.summarise(totals[0..count], &scratch);

    log.info("last {d} frames: median {d:.2}ms, p95 {d:.2}ms, max {d:.2}ms", .{
        summary.count,
        millis(summary.median_ns),
        millis(summary.p95_ns),
        millis(summary.max_ns),
    });

    // The most recent frame's spans, largest first, which is the order a person reads a
    // profile in. Three, because the fourth is never the answer.
    const frame = recorder.latest() orelse return;
    var top: [3]core.profile.Span = @splat(.{ .name = core.profile.unnamed, .depth = 0, .begin_ns = 0, .end_ns = 0 });
    for (frame.spans) |s| {
        // Depth 0 only: a nested span's time is already inside its parent's, and a list
        // that mixed the two would double-count and read as though the frame took twice
        // as long as it did.
        if (s.depth != 0) continue;
        var carry = s;
        for (&top) |*slot| {
            if (carry.durationNs() > slot.durationNs()) {
                const displaced = slot.*;
                slot.* = carry;
                carry = displaced;
            }
        }
    }
    log.info("frame {d} at {d:.2}ms went mostly to: {s} {d:.2}ms, {s} {d:.2}ms, {s} {d:.2}ms", .{
        frame.index,
        millis(frame.total_ns),
        recorder.nameOf(top[0].name),
        millis(@intCast(top[0].durationNs())),
        recorder.nameOf(top[1].name),
        millis(@intCast(top[1].durationNs())),
        recorder.nameOf(top[2].name),
        millis(@intCast(top[2].durationNs())),
    });

    // **Every span's median**, which is what M12 measures stages by (`jobs-and-threading.md`
    // §8): the lines above are one frame, and a stage's cost is a distribution. One line per
    // span, so a script can read them back. A summary that cannot allocate at exit says less.
    const medians = core.profile.spanMedians(recorder, engine.gpa) catch return;
    defer engine.gpa.free(medians);
    for (medians) |m| {
        log.info("span '{s}': median {d:.3}ms over {d} of {d} frames", .{
            recorder.nameOf(m.name),
            millis(m.median_ns),
            m.frames,
            recorder.frameCount(),
        });
    }
}

/// Nanoseconds as milliseconds, for display only. Never fed back into anything: statistics
/// are outputs, and a simulation that read one would stop being reproducible (I9).
fn millis(ns: i64) f32 {
    return @as(f32, @floatFromInt(ns)) / @as(f32, @floatFromInt(core.time.ns_per_ms));
}

/// Everything the sample draws with, read from content rather than written here.
///
/// **This is the sample's half of I3.** The sandbox ships its own package —
/// `samples/sandbox/content/`, compiled to `sandbox.fpk` — loaded after Foundry's package
/// zero through the same call, with no privileged path either way. A game does exactly
/// this, which is what makes the sample worth having as a reference (ADR-0017).
///
/// Nothing here is a path. The record names two asset ids and the registry answers; the
/// sample cannot ask what is at a path even if it wanted to (ADR-0021).
const Settings = struct {
    sprites: u32,
    grid: u32,
    /// Borrowed from the package's own bytes, which the engine keeps for its lifetime.
    banner: []const u8,
    sheet: core.ContentId,
    font: core.ContentId,
    /// Where the font's texture keeps solid texels for the UI's rectangles, or null for the
    /// renderer's blank. Checked against the texture when it is resolved, not here.
    font_solid: ?app.UiSolidPatch,
    /// The map to draw under the field. `.none` draws no map, which is what a package
    /// without one means and not a reason to stop.
    map: core.ContentId,
    /// The player's box, one side in world units, and how fast it walks in world units
    /// per second.
    ///
    /// **Gameplay numbers come from content; appearance is generated.** The field's 4000
    /// sprites get their size and colour from a seeded generator, and the player is drawn
    /// the same way; what a record owns is the two numbers a person would tune, which is
    /// the line I5 draws.
    player_size: f32,
    player_speed: f32,
    /// Which clip the player plays while moving and while standing still, and which one
    /// the field plays.
    ///
    /// **The choice of clip is content, not only the clip itself.** A package placed after
    /// this one can retime the walk, reskin it onto another sheet, or point the player at
    /// an entirely different animation, and no code here learns that it happened — which
    /// is the whole of what §7 claims sprite animation exposes to Tier 1.
    player_walk: core.ContentId,
    player_idle: core.ContentId,
    field_clip: core.ContentId,
    /// What the sample plays: a tick while walking, a thud on a contact, and a loop that
    /// never stops. Ids, so a package after this one can replace any of them with its own
    /// `.wav` and no code here learns that it happened.
    step_sound: core.ContentId,
    bump_sound: core.ContentId,
    hum_sound: core.ContentId,
    /// The scalable font the text panel is drawn in (`text.md` §10), or `.none` for no panel.
    text_font: core.ContentId,

    /// Where the record is, and the only content id spelled in this file. Everything else
    /// the sample draws is reached through it.
    const id = "sandbox:settings.main";

    const fallback: Settings = .{
        .sprites = 4000,
        .grid = 4,
        .banner = "",
        .sheet = .none,
        .font = .none,
        .font_solid = null,
        .map = .none,
        .player_size = 12,
        .player_speed = 84,
        .player_walk = .none,
        .player_idle = .none,
        .field_clip = .none,
        .step_sound = .none,
        .bump_sound = .none,
        .hum_sound = .none,
        .text_font = .none,
    };

    /// Reads the record, falling back field by field.
    ///
    /// **Content is untrusted, including our own** (CLAUDE.md §5). A package that a mod has
    /// replaced can be missing, malformed or a different shape, and none of that is a
    /// reason for a sample to crash — so every read has an answer and a bad one is a log
    /// line, not an assertion.
    fn read(engine: *app.Engine) Settings {
        const record = engine.store.lookup(core.ContentId.fromString(id)) orelse {
            log.err("'{s}' is not in any loaded package; drawing defaults", .{id});
            return fallback;
        };

        return .{
            .sprites = intField(record, "sprites", fallback.sprites),
            .grid = intField(record, "grid", fallback.grid),
            .banner = stringField(record, "banner", fallback.banner),
            .sheet = idField(record, "sheet"),
            .font = idField(record, "font"),
            .font_solid = patchField(record, "font_solid"),
            .map = idField(record, "map"),
            .player_size = floatField(record, "player_size", fallback.player_size),
            .player_speed = floatField(record, "player_speed", fallback.player_speed),
            .player_walk = idField(record, "player_walk"),
            .player_idle = idField(record, "player_idle"),
            .field_clip = idField(record, "field_clip"),
            .step_sound = idField(record, "step_sound"),
            .bump_sound = idField(record, "bump_sound"),
            .hum_sound = idField(record, "hum_sound"),
            .text_font = idField(record, "text_font"),
        };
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

    fn intField(record: data.store.Record, name: []const u8, fallback_value: u32) u32 {
        const index = record.schema.fieldIndex(name) orelse return fallback_value;
        const value = (record.fields.intAt(index) catch null) orelse return fallback_value;
        if (value < 0 or value > std.math.maxInt(u32)) return fallback_value;
        return @intCast(value);
    }

    /// A finite, positive number, or the fallback.
    ///
    /// Both callers want a length or a speed, and zero and NaN are neither. `physics2d`
    /// would refuse a degenerate shape anyway — this is the sample answering for its own
    /// content before handing it down, which is what "validated, never asserted" means at
    /// the place the value enters the program.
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
};

/// What the text panel cost over a run: frames, glyphs of every kind, and what the glyph
/// pages rasterized and dropped.
const TextTally = struct {
    frames: u64 = 0,
    glyphs: u64 = 0,
    rasterized: u64 = 0,
    dropped: u64 = 0,
    pages: u32 = 0,
    /// Rasterized after the first `TextPanel.warm_frames` frames.
    late_rasterized: u64 = 0,
};

/// The text panel's UI (`game-ui.md` §12): a Latin-1 paragraph in three alignments at a width
/// `[` and `]` change, six rows of notes, and a title drawn from distance glyphs whose scale
/// `ui.animate` sweeps every frame, so one raster serves every scale.
const TextPanel = struct {
    ui: ui.Context = undefined,
    /// The face the kernel measures with and the walker draws with, rebuilt each frame from
    /// the window's scale. Held here because the style's measurer points at it.
    face: app.UiFace = undefined,
    has_face: bool = false,
    /// The clipboard's text on the frame the paste chord is pressed.
    paste: []u8 = &.{},
    notes: [512]u8 = undefined,
    notes_len: usize = 0,
    /// The paragraphs' wrap width, in points.
    wrap: f32 = 300,
    /// Which way the title's scale is going.
    growing: bool = true,
    /// Something a person did that rasterizes glyphs after warm-up legitimately: text typed
    /// or pasted, or the window's scale changed.
    disturbed: bool = false,
    scale: f32 = 0,
    timed: bool = false,
    placed: bool = false,

    /// The frames the panel may rasterize in: the first second at 60 Hz.
    const warm_frames: u64 = 60;
    const min_wrap: f32 = 120;
    const max_wrap: f32 = 520;
    /// The title's scale sweeps between these, over `sweep_seconds` each way.
    const title_small: f32 = 1;
    const title_large: f32 = 4.5;
    const sweep_seconds: f32 = 1.5;
    const paragraph =
        "Voix ambigu\u{eb} d'un coeur qui, au z\u{e9}phyr, pr\u{e9}f\u{e8}re les jattes de kiwis. " ++
        "The quick brown fox jumps over the lazy dog, and \u{c5}ngstr\u{f6}m measures the gap.";
};

/// The map the sample draws beneath its sprites.
///
/// **This is §11's "the game wires them", written out.** Nothing in the engine turns a
/// `foundry:tilemap` into a drawable or into a collider: `asset` reads the records, the
/// registry answers for the grid and the texture, and this joins them into the
/// `render2d.TilemapLayer` that `drawTilemap` takes **and** the `physics2d.Grid` that
/// `addGrid` takes. One `[]const u16`, borrowed twice, by two modules that cannot see each
/// other — §11's diagram, written out in the only place it can be.
///
/// Which layers collide is content's answer, not this file's: `collides true` on the layer
/// record. A decoration layer over the same grid simply does not say it.
///
/// Every failure here is a log line and a smaller map, never a stopped frame. Content is
/// untrusted, including our own (CLAUDE.md §5), and a sample that refused to start because
/// a mod renamed a tileset would be a bad reference for a game.
const Map = struct {
    /// One drawable plane, holding open the two assets its layer borrows from.
    ///
    /// The `[]const u16` inside `layer` lives in the grid asset's payload and the region
    /// was cut from the texture's, so both handles have to outlive the layer — which is the
    /// same rule as the sheet region, one level up.
    const Plane = struct {
        texture: asset.AssetHandle,
        grid: asset.AssetHandle,
        layer: render2d.TilemapLayer,
        /// The tileset's `solid` list, as the bitset `physics2d.Grid` wants.
        ///
        /// **Owned here, borrowed by the collision world.** `addGrid` copies the descriptor
        /// and not the arrays, so whoever loaded them keeps them alive — which is what lets
        /// `physics2d` stay at L1 without ever learning what an asset is.
        solid: []u32,
        /// The static geometry this layer contributed, or none when it does not collide.
        collision: physics2d.GridHandle,
    };

    planes: std.ArrayList(Plane) = .empty,
    /// Cells, and where cell (0,0)'s corner sits. Enough to say where the middle is, which
    /// is where the sample puts the player.
    width: u32 = 0,
    height: u32 = 0,
    origin: core.math.Vec2 = .zero,
    cell: core.math.Vec2 = .zero,

    /// The middle of the map in world units, or the world origin when there is no map.
    fn center(self: *const Map) core.math.Vec2 {
        if (self.width == 0 or self.height == 0) return .zero;
        return .init(
            self.origin.x + @as(f32, @floatFromInt(self.width)) * self.cell.x / 2,
            self.origin.y + @as(f32, @floatFromInt(self.height)) * self.cell.y / 2,
        );
    }

    /// Reads `id` and everything it names, replacing whatever was here.
    ///
    /// **Where the map goes is the game's decision, not the content's.** `foundry:tilemap`
    /// says how big a map is and how big a cell is; it does not say where the map sits,
    /// because a world holds many maps in many places and one of them being at the origin
    /// is a property of this sample rather than of maps. The sandbox centres it, so the
    /// camera starts looking at it.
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
            log.warn("no map '{f}' in any loaded package; drawing none", .{id});
            return;
        };
        const map = asset.tilemap.readTilemap(record) catch |err| {
            log.warn("map '{f}' is not a map ({t}); drawing none", .{ id, err });
            return;
        };
        const layers = asset.tilemap.layerIds(gpa, record) catch |err| {
            log.warn("map '{f}' layers could not be read ({t}); drawing none", .{ id, err });
            return;
        };
        defer gpa.free(layers);

        self.width = map.width;
        self.height = map.height;
        self.cell = .init(map.cell_width, map.cell_height);
        self.origin = .init(
            -@as(f32, @floatFromInt(map.width)) * self.cell.x / 2,
            -@as(f32, @floatFromInt(map.height)) * self.cell.y / 2,
        );

        var solid_layers: usize = 0;
        for (layers) |layer_id| {
            const plane = self.readPlane(gpa, engine, renderer, physics, layer_id, map) orelse continue;
            if (!plane.collision.isNone()) solid_layers += 1;
            self.planes.append(gpa, plane) catch {
                _ = physics.removeGrid(plane.collision);
                gpa.free(plane.solid);
                engine.assets.release(plane.texture);
                engine.assets.release(plane.grid);
                log.warn("out of memory building map '{f}'; drawing {d} of its layers", .{ id, self.planes.items.len });
                return;
            };
        }
        log.info("map '{f}': {d}x{d} cells of {d}x{d}, {d} layer(s) drawn, {d} of them solid", .{
            id,          map.width,             map.height,   self.cell.x,
            self.cell.y, self.planes.items.len, solid_layers,
        });
    }

    /// One layer, or null with a reason logged. Acquires nothing it does not return.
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
            log.warn("map layer '{f}' names tileset '{f}', which is not loaded; skipping it", .{ layer_id, layer.tileset });
            return null;
        };
        const set = asset.tilemap.readTileset(set_record) catch |err| {
            log.warn("tileset '{f}' could not be read ({t}); skipping its layer", .{ layer.tileset, err });
            return null;
        };

        // Two acquisitions, and the only two: the art and the numbers. Both are content
        // ids and neither is a path — the sample could not ask for a path if it wanted to
        // (ADR-0021).
        const texture_asset = engine.assets.acquire(engine.gpa, set.texture) catch |err| {
            log.warn("tileset texture '{f}' did not load ({t}); skipping its layer", .{ set.texture, err });
            return null;
        };
        const grid_asset = engine.assets.acquire(engine.gpa, layer.grid) catch |err| {
            log.warn("tile grid '{f}' did not load ({t}); skipping its layer", .{ layer.grid, err });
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
            log.warn("tileset texture '{f}' is not a texture; skipping its layer", .{set.texture});
            return null;
        };
        const grid_payload = engine.assets.payloadOf(grid_asset) orelse return null;
        const grid = asset.tilegrid.fromPayload(grid_payload);

        // The map says how many cells there are and the grid asset says how many it has.
        // Two files can disagree, and drawing the smaller of the two would quietly hide it.
        if (grid.width != map.width or grid.height != map.height) {
            log.warn("tile grid '{f}' is {d}x{d} but its map is {d}x{d}; skipping the layer", .{
                layer.grid, grid.width, grid.height, map.width, map.height,
            });
            return null;
        }

        // The other consumer of the very same slice. Nothing is copied and nothing is
        // converted: `render2d` is handed `grid.tiles` and so is `physics2d`, and the only
        // thing this code contributes is agreeing about where cell (0,0) is.
        if (layer.collides) {
            solid = asset.tilemap.solidBitset(gpa, set_record) catch |err| {
                log.warn("tileset '{f}' solid list could not be read ({t}); its layer will not collide", .{ layer.tileset, err });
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
                log.warn("map layer '{f}' could not be collided with ({t}); skipping it", .{ layer_id, err });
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

    /// Draws every plane, in the order content put them in.
    fn draw(self: *const Map, renderer: *render2d.Renderer) !void {
        for (self.planes.items) |plane| {
            renderer.drawTilemap(plane.layer) catch |err| switch (err) {
                // A layer content made undrawable. Said once at build time is enough; this
                // is the frame path and it keeps drawing the rest.
                error.InvalidTilemap, error.InvalidTexture => {},
                else => return err,
            };
        }
    }

    /// Gives back everything a plane borrowed, in the order it was taken.
    ///
    /// The grid leaves the collision world **before** its arrays are freed, because the
    /// world holds them by reference: a map removed from content and left in the world is a
    /// slice into memory nobody owns any more.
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

/// One animation clip, read out of a `sandbox:clip` record.
///
/// A plain copy rather than a borrowed `Record`, for the reason the banner string is a
/// copy: a content reload frees the package bytes a record reads from, and this outlives a
/// reload by exactly as long as it takes `refresh` to notice. Seven numbers is nothing to
/// copy, and copying is the difference between a rebuild and a use-after-free.
const Clip = struct {
    id: core.ContentId,
    columns: u32,
    rows: u32,
    first: u32,
    count: u32,
    hold: u32,
    loops: bool,

    /// How long one pass takes, widened because `hold * count` comes from a file.
    fn duration(self: *const Clip) u64 {
        return @as(u64, self.hold) * @as(u64, self.count);
    }
};

/// Every clip the loaded packages define, resolved once per content generation.
///
/// **Built by iterating the store rather than by naming the clips the sample uses**, so a
/// component carrying an id from a save, or from a package that arrived after this build,
/// still resolves. A mod adding `sandbox:clip.sprint` gets a clip that works the moment
/// something references it.
///
/// The lookup is a linear scan, and that is honest for three clips rather than a decision
/// worth defending: a real game's table is a map keyed by id, and swapping this for one
/// changes nothing above it.
const Clips = struct {
    list: std.ArrayList(Clip) = .empty,

    /// The sample's own schema, in its own package's namespace. A bare `clip` in a package
    /// named `sandbox:content` is the schema `sandbox:clip` (`content-schemas.md` §4).
    const schema_name = "sandbox:clip";

    fn build(self: *Clips, gpa: std.mem.Allocator, engine: *app.Engine) void {
        self.list.clearRetainingCapacity();

        const schema_id = data.SchemaId.parse(schema_name) catch {
            log.err("'{s}' is not a valid schema id; nothing will animate", .{schema_name});
            return;
        };

        // The store's iteration order is documented and stable (`content-schemas.md` §6),
        // which is what lets the field below pick a clip by index and get the same field
        // twice (I9).
        var it = engine.store.iterate(schema_id);
        while (it.next()) |record| {
            const clip: Clip = .{
                .id = record.id,
                // Clamped at read time rather than at draw time. `Region.cell` answers a
                // zero grid with an empty region, which is right for an index past the
                // last cell — that is a clip running off its sheet and it should show —
                // but a `columns 0` would make every frame of the clip invisible, which
                // says nothing about which number is wrong.
                .columns = @max(Settings.intField(record, "columns", 1), 1),
                .rows = @max(Settings.intField(record, "rows", 1), 1),
                .first = Settings.intField(record, "first", 0),
                .count = Settings.intField(record, "count", 1),
                .hold = Settings.intField(record, "hold", 6),
                .loops = Settings.boolField(record, "loops", true),
            };
            self.list.append(gpa, clip) catch |err| {
                log.warn("could not hold clip {f} ({t}); stopping at {d}", .{ record.id, err, self.list.items.len });
                return;
            };
        }
        log.info("{d} clip(s) loaded", .{self.list.items.len});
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

/// What the sandbox's entities are made of.
///
/// **A game defines its own component types**, and these are the sample's. They are
/// declared here rather than in the engine because `CLAUDE.md` I5 says so: the engine
/// provides mechanisms and content provides specifics, and "a thing that orbits a point" is
/// a specific if anything is.
///
/// Each is an ordinary Zig struct with a name. `scene.componentType` derives the schema, the
/// deserializer and the constructor from it — and produces the same registration data a mod
/// would fill in through the C ABI (ADR-0010), which is why registering one looks like
/// nothing special.
const Orbit = struct {
    pub const component = "sandbox:orbit";
    home_x: f32 = 0,
    home_y: f32 = 0,
    radius: f32 = 0,
    speed: f32 = 0,
    phase: f32 = 0,
    spin: f32 = 0,
};

/// Where a thing is. Written by the orbit system every tick, read by the draw code.
const Transform = struct {
    pub const component = "sandbox:transform";
    x: f32 = 0,
    y: f32 = 0,
    rotation: f32 = 0,
};

/// What it looks like. `render2d.Color` derives as an inline struct, which is the shape
/// `content-schemas.md` §3 prefers over a colour type — four named values with no identity
/// of their own.
const Visual = struct {
    pub const component = "sandbox:visual";
    size: f32 = 16,
    cell: u32 = 0,
    tint: render2d.Color = .{},
    additive: bool = false,
    /// `render2d.Sprite.layer` is an `i16`; the content type list has `i32`, and narrowing
    /// at the draw call is cheaper than a type nobody else would want.
    layer: i32 = 0,
};

/// A box that collides, centred on the entity's transform.
///
/// **The engine defines no `foundry:collider`, deliberately** — M5 adds no engine-owned
/// component types at all (`tilemaps-and-collision.md` §11). A component name is a
/// compatibility decision (`CLAUDE.md` §7), M7 is when the mod-facing vocabulary is chosen,
/// and inventing the standard collider before one game has said what belongs on it would
/// freeze a guess. So the sample defines its own, exactly as it defines `sandbox:transform`.
///
/// It holds half-extents and **not** a `physics2d.BodyHandle`: a handle is a runtime
/// identity that a save must never carry (I1), so what persists is the shape and the body
/// is rebuilt from it on load.
const Collider = struct {
    pub const component = "sandbox:collider";
    half_x: f32 = 6,
    half_y: f32 = 6,
};

/// Where an entity is in a clip.
///
/// **All three fields are integers, and that is the whole design** (`sprite-animation.md`
/// §4). A float accumulator drifts, so two things started together fall visibly out of
/// step; it does not survive a save, reloading to a value that is nearly the same and
/// selecting a frame that is sometimes not; and it makes "which frame at tick 700?" only
/// *nearly* answerable, which is I9's promise broken in the way that is right in nineteen
/// tests out of twenty. `elapsed_ticks` is exact, `frame` is a pure function of it, and
/// the reload check in `main` is what holds this claim rather than this comment.
///
/// `elapsed_ticks` rather than a start tick, because pausing and restarting are then
/// ordinary arithmetic instead of fixups, and because four bytes beats eight in a save.
const Animation = struct {
    pub const component = "sandbox:animation";
    /// The clip being played, **by content id and never by a handle or an index** — this
    /// is serialized, and a runtime identity in a save file is what I1 and ADR-0021 refuse
    /// (`entity-storage.md` §8). It is also what makes a mod's new clip playable by a save
    /// written before that mod existed.
    clip: core.ContentId = .none,
    elapsed_ticks: u32 = 0,
    /// Which frame of the clip is showing, written by the system and read by the draw
    /// code. Clip-relative, so the sheet cell is `clip.first + frame`.
    ///
    /// Cached so drawing does not repeat the arithmetic for an entity that did not tick —
    /// and **not** a `render2d.Region`, because a `Region` carries a `TextureHandle` and
    /// this is serialized. The same rule as the clip id, reached by the same argument.
    frame: u32 = 0,
};

/// Advances every orbiting entity's transform. **The sandbox's whole simulation.**
///
/// It reads no clock and no input, because `scene` cannot: it is handed the tick, and the
/// angle is a function of the tick number and the fixed delta. That makes the field's motion
/// reproducible by construction rather than by care (I9) — the same run produces the same
/// positions, on any machine fast or slow.
fn orbitSystem(_: ?*anyopaque, world: *scene.World, tick: scene.Tick) void {
    const seconds = @as(f32, @floatFromInt(tick.tick)) * tick.delta.toSecondsF32();

    // **Split across the engine's workers.** Each entity's transform is written from its own
    // orbit and the tick, and from nothing another entity's chunk writes, so every split —
    // `serial` included — leaves the same bytes (ADR-0036, `jobs-and-threading.md` §6.1).
    const orbits = world.queryOf(.{ Orbit, Transform });
    orbits.forChunks(world.jobs(), orbit_grain, seconds, orbitChunk);
}

/// Entities per chunk of the orbit system's split.
///
/// At M12's baseline a step cost about 19 µs per thousand orbiting entities — an order of
/// magnitude above the few microseconds a split costs to hand out — so a chunk this size is
/// worth a worker, and the sandbox's own four thousand already make four chunks. M12's exit
/// measurement kept it: nine workers cut `step` by a third here and about 2.5× at 50,000.
const orbit_grain = 1024;

const OrbitQuery = scene.query.TypedQuery(.{ Orbit, Transform });

fn orbitChunk(seconds: f32, part: *OrbitQuery.Part) void {
    while (part.next()) |m| {
        const orbit = m.get(Orbit);
        const transform = m.get(Transform);
        const angle = orbit.phase + seconds * orbit.speed;
        transform.x = orbit.home_x + @cos(angle) * orbit.radius;
        transform.y = orbit.home_y + @sin(angle) * orbit.radius;
        transform.rotation = angle * orbit.spin;
    }
}

/// `FOUNDRY_SANDBOX_WORKERS`, when set: how many worker threads the engine starts, `0` for
/// none. For measuring a run against itself on fewer cores (`jobs-and-threading.md` §8);
/// unset, the engine chooses. It changes how fast the sandbox runs and never what it computes.
fn workersFrom(env: anytype) ?u16 {
    const text = envValue(env, "FOUNDRY_SANDBOX_WORKERS") orelse return null;
    return std.fmt.parseInt(u16, text, 10) catch {
        log.warn("FOUNDRY_SANDBOX_WORKERS='{s}' is not a thread count; the engine chooses", .{text});
        return null;
    };
}

/// Advances every animated entity by one tick and records which frame that lands on.
///
/// **This one is a `scene` system where `walk` could not be**, and the difference is the
/// whole of `entity-storage.md` §7: a system is handed the tick and the delta and nothing
/// else, so it cannot read a device — and advancing a clip does not want to. Driving a
/// character does, which is why that is the game's own function and this is not.
///
/// It reaches `render2d` for the arithmetic, and that is not a layering violation nor even
/// a crossing: `frameAt` is four integers in and one out, `scene` never sees it, and the
/// *game* is what joins the two (`sprite-animation.md` §6). Both modules are L3 and the
/// build graph would refuse the import in either direction.
///
/// Its context is the clip table, resolved once per content generation. Nothing here reads
/// the store: content is resolved by the game, on the frame content changed, and handed to
/// the simulation as plain numbers.
fn animationSystem(ctx: ?*anyopaque, world: *scene.World, tick: scene.Tick) void {
    _ = tick;
    const clips: *const Clips = @ptrCast(@alignCast(ctx orelse return));

    var it = world.queryOf(.{Animation});
    while (it.next()) |m| {
        const animation = m.get(Animation);
        // A clip that is not loaded holds its frame rather than resetting it. Content is
        // untrusted, including our own: a package can be edited between one tick and the
        // next, and the sprite that was mid-walk should not blink to frame zero and back.
        const clip = clips.find(animation.clip) orelse continue;

        // A looping clip wraps its own elapsed count, which keeps the number small in a
        // save and means it can run for as long as anybody leaves it running. A one-shot
        // saturates instead, because wrapping it would replay it.
        const total = clip.duration();
        animation.elapsed_ticks = if (clip.loops and total > 0)
            @intCast((@as(u64, animation.elapsed_ticks) + 1) % total)
        else
            animation.elapsed_ticks +| 1;

        animation.frame = render2d.frameAt(
            animation.elapsed_ticks,
            clip.hold,
            clip.count,
            clip.loops,
        );
    }
}

/// A field of sprites, which is the thing M2 exists to make possible.
///
/// Every sprite's parameters come from one seeded generator run once at startup, so the
/// same build draws the same field every time (I9). The animation is a pure function of
/// simulated time, so it is reproducible too.
///
/// The camera lives here rather than in `render2d` because **which key pans is input
/// policy, and policy belongs to the game.** `render2d` owns the camera *maths* — the
/// projection, `screenToWorld`, `panByScreen`, `zoomAround` — and could not own the
/// bindings even if that were wanted, because it does not depend on `platform` and the
/// build graph would refuse the import (I7).
const SpriteField = struct {
    gpa: std.mem.Allocator,
    renderer: render2d.Renderer,
    settings: Settings,

    /// The two assets, held as **asset** handles rather than texture handles.
    ///
    /// What the registry gave out is what it takes back, and holding the asset handle is
    /// what keeps the reference count honest. The texture handle is derived from it where
    /// it is needed, which is also how hot reload will get to swap one without this struct
    /// noticing (step 10).
    sheet_asset: asset.AssetHandle,
    font_asset: asset.AssetHandle,
    /// The text panel's scalable font, `.none` when content names none or it did not load.
    text_font_asset: asset.AssetHandle = .none,
    /// What the text panel's face drew over the run, for the exit line and its check.
    text: TextTally = .{},

    /// The sheet's grid, as a region. Cells come from `Region.sub`, which cuts in the
    /// *region's* pixel space — so this code is identical whether the sheet is standalone
    /// or packed into something larger later.
    sheet: render2d.Region,
    font: render2d.BitmapFont,
    /// The region the UI's rectangles are drawn from when content declares a patch in the font,
    /// resolved again whenever content changes; null draws them from the renderer's blank.
    ui_solid: ?render2d.Region = null,

    /// The map, rebuilt whenever content changes. Empty when the settings record names
    /// none, which is a package without a map rather than a failure.
    map: Map = .{},

    /// Every clip the packages define, rebuilt with the map and for the same reason.
    ///
    /// The animation system holds a pointer to this, which is why it lives here rather
    /// than being passed down: a system's context is set at registration and the table has
    /// to outlive every tick that reads it. Its *contents* are replaced on a reload; its
    /// address is not.
    clips: Clips = .{},

    /// **The collision world is the game's, not the engine's.**
    ///
    /// `app` does not own one and is not going to: `physics2d` has no time in it and
    /// integrates nothing (`tilemaps-and-collision.md` §2), so *when* to move a body and
    /// what to do about what it hit is gameplay, and an engine that owned that would be an
    /// engine you fight. The sample runs it inside its own fixed step.
    physics: physics2d.World = .empty,
    /// The driven body. Held here rather than on the entity, because a body handle is
    /// runtime identity and a save carries none (I1) — `adoptPlayer` rebuilds it.
    player_body: physics2d.BodyHandle = .none,
    /// The entity that body belongs to, found by asking the world who has a collider.
    player: ?scene.Entity = null,
    /// Whether the camera is chasing the player. Any manual pan drops it; `C` picks it
    /// back up. Two ways to move a view is one too many unless one of them yields.
    follow: bool = true,
    /// Ticks per leg of a scripted square walk, or null to be driven by the keyboard.
    ///
    /// Same rationale as `FOUNDRY_SANDBOX_PICK_EVERY`: collision that can only be exercised
    /// by a person holding a key is collision that is checked when somebody remembers to.
    walk_every: ?u64 = null,
    /// Contacts the player has accumulated, so a headless run reports a number that says
    /// whether it ever actually hit anything.
    contacts: u64 = 0,

    /// The mixer, and the one voice the sample keeps a handle to.
    ///
    /// **Optional, because a machine with no output device is a configuration rather than
    /// a failure** (`audio.md` §9). A sample that refused to start on a build machine with
    /// no sound card would be a bad reference for a game.
    mixer: ?*audio.Mixer = null,
    /// The ambience, panned by where the player is. `.none` when the package names no
    /// hum, which is a package without one rather than a failure.
    hum: audio.VoiceHandle = .none,
    /// Ticks since the last footstep. **Simulation state, so it counts ticks and not
    /// seconds** (I9) — and it is a cause of sound, never a reading of one.
    since_step: u64 = 0,
    /// Sounds started, so a headless run reports a number that says whether the sample
    /// ever asked for one. It cannot report what was *heard*: nothing above the device
    /// may observe where a sound got to (`audio.md` §8).
    sounds_played: u64 = 0,

    /// **The world, and the schema registry it borrows.**
    ///
    /// The registry is the sample's own rather than the engine's, and that is not an
    /// oversight: hot reload builds a whole new content set with a whole new `data.Registry`
    /// and swaps it (`app-and-frame-loop.md` §8), so a world holding a pointer into the
    /// engine's would be holding a freed one the moment somebody saved a file. Component
    /// schemas are declared by code and outlive any reload, which is exactly the difference.
    schemas: data.Registry,
    world: scene.World,
    /// What the world's systems split their work with: the engine's workers, from `load` on
    /// (ADR-0036). Handed to every world this field builds, including one rebuilt for a load.
    jobs: core.Jobs = core.jobs.serial,
    /// The Tier 2 host, so a world rebuild can tell it the world it was activated in is
    /// gone. Borrowed and outlived by `main`.
    scripts: ?*scripting.Host = null,
    /// The connected demonstration, when the command line asked for one.
    connected: ?*network.Connected = null,
    orbit: scene.ComponentType = .none,
    transform: scene.ComponentType = .none,
    visual: scene.ComponentType = .none,
    collider: scene.ComponentType = .none,
    animation: scene.ComponentType = .none,
    /// How many entities the field currently has, kept for the log lines that used to
    /// report the seed count.
    population: u32 = 0,

    /// The content generation this was last built against.
    ///
    /// Hot reload swaps what a handle points at, so the handles above survive; what does
    /// not survive is anything *derived* — the regions, and every string borrowed from a
    /// The application's preferences, borrowed. The field does not own them — an
    /// application's configuration is the application's (ADR-0031) — but the window it
    /// draws into is where a resize happens.
    prefs: ?*Preferences = null,

    /// package's bytes. Comparing this to `engine.contentGeneration()` is how the sample
    /// knows to derive them again.
    content_generation: u64 = 0,
    /// **A copy, not a borrow.** The record's string lives in the package's bytes, which a
    /// reload frees; a sample holding one across a reload would be reading freed memory
    /// between the swap and the next refresh. Copy what you keep.
    banner_buf: [256]u8 = undefined,
    banner_len: usize = 0,

    /// Driven by input, so it is state rather than something recomputed per frame.
    camera: render2d.Camera2D,
    /// Which sprite was last clicked. Presentation only: nothing in the simulation reads
    /// it. A handle rather than an index, so a stale one fails cleanly — the field can be
    /// rebuilt under a selection by a content reload (I1).
    selected: ?scene.Entity = null,
    /// Pick at the window's centre every N frames, or null to only pick on a click.
    /// Same rationale as `FOUNDRY_SANDBOX_RESIZE_EVERY`: a windowed path that cannot be
    /// scripted is a path that only gets checked when someone remembers to check it.
    pick_every: ?u64 = null,

    /// Where F5 writes and F9 reads, from `FOUNDRY_SANDBOX_SAVE`.
    ///
    /// Borrowed from the environment, which outlives the field. When it is set the sample
    /// also saves on the way out, so one scripted run writes a world and the next reads it
    /// — which is the only honest way to check that a save survives a *restart* rather
    /// than merely a round trip in memory.
    save_path: ?[]const u8 = null,
    /// Each package's own storage, the encounter's script state among them (`saves.md` §6,
    /// §7). Owned by the field, beside the world it is saved with, and lent to the script
    /// host's table; a build without Lua still carries a save's script state through it.
    storages: scene.Storages,
    /// How the last loaded save's packages differ from this run's, and the arena its lists
    /// live in until the next load.
    report: scene.PackageReport = .{ .known = false },
    report_arena: std.heap.ArenaAllocator,

    /// The debug overlay's kernel: what the user was pointing at a frame ago, the widget
    /// ids it has seen, and the draw list this frame described. Described in `describeUi`
    /// at the top of the frame and walked into the renderer in `hud`.
    ui: ui.Context,
    /// The panels, and the sample's own among them. Heap-allocated because the built-in
    /// panels hold pointers into it, which is also why it survives this struct being
    /// returned by value from `init`.
    overlay: *debug.Overlay,
    /// Characters the OS committed this frame, drained from the frame's events.
    typed: [8]platform.event.TextInput = undefined,
    typed_len: usize = 0,
    /// The text panel's kernel (`game-ui.md` §12): its paragraphs, notes and magnified title,
    /// measured and drawn in the panel's scalable face. A second context beside the overlay's,
    /// so the overlay keeps its bitmap font; it takes the keyboard only while the overlay does
    /// not want it.
    panel: TextPanel = .{},

    /// Screen points. The HUD is placed in the same units the mouse is reported in, which
    /// is what the screen view buys.
    const hud_margin: f32 = 12;

    /// Zoom limits, in pixels per world unit. Policy, and therefore the sample's: the
    /// camera itself refuses only zooms that are not numbers.
    const min_zoom: f32 = 0.05;
    const max_zoom: f32 = 24;

    /// Ticks between footsteps while walking. At 60 Hz this is a step every third of a
    /// second, which is a walk rather than a sprint.
    const step_interval: u64 = 20;

    /// Keyboard pan speed in **screen points per second**, so it feels the same whatever
    /// the zoom. Panning in world units per second crawls when zoomed out.
    const pan_speed: f32 = 700;
    const fast_pan_speed: f32 = 2400;

    /// A bound on a save this sample will read. Untrusted input is bounded at the
    /// boundary: `readFile` insists on a number, and this is the sample's.
    const max_save_bytes: usize = 64 * 1024 * 1024;

    /// The renderer and nothing else. Content arrives in `load`, which needs this struct
    /// to already be where it is going to live.
    fn init(gpa: std.mem.Allocator, device: *rhi.Device, jobs: core.Jobs) !SpriteField {
        var renderer = try render2d.Renderer.init(gpa, device, .{
            .frames_in_flight = 2,
            .jobs = jobs,
        });
        errdefer renderer.deinit();

        // Named once because the overlay's style is built from it: the metrics the kernel
        // measures with and the font the walker draws with must be the same value, which
        // is the whole reason `app.UiFont` exists (`ui.md` §8).
        const font: render2d.BitmapFont = .{
            .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} },
            .cell = .{ .width = 8, .height = 8 },
            .columns = 16,
            .glyph_count = 95,
        };

        return .{
            .gpa = gpa,
            .renderer = renderer,
            .settings = Settings.fallback,
            .sheet_asset = .none,
            .font_asset = .none,
            .sheet = .{ .texture = .none, .uv = .{}, .size_px = .{} },
            .font = font,
            .ui = .init(gpa, hudStyle(uiFontOf(font))),
            .panel = .{ .ui = .init(gpa, hudStyle(uiFontOf(font))), .paste = try gpa.alloc(u8, platform.max_clipboard_bytes) },
            .overlay = try .init(gpa, .{}),
            // Both are placeholders: `World.init` needs the registry's final address, and
            // this struct is returned by value, so the world is built in `load`.
            .schemas = undefined,
            .world = undefined,
            .storages = .init(gpa),
            .report_arena = .init(gpa),
            .camera = .{ .viewport = .init(0, 0, 1280, 720) },
        };
    }

    /// Registers the texture loader, reads the settings record, and acquires what it names.
    ///
    /// **Separate from `init` because the loader borrows `&self.renderer`**, and a renderer
    /// returned by value has not reached its final address yet. Registering against a
    /// pointer into a temporary is a bug that would work for a while.
    ///
    /// This is also the whole of what a game does with the asset system: hand up the loader
    /// that knows what a texture is, then ask for content ids. It never names a file.
    fn load(self: *SpriteField, engine: *app.Engine) !void {
        const gpa = self.gpa;

        // The capability points up, the dependency points down (I6). `app` has no
        // `render2d`, so the engine could not have done this itself — and a mod adding an
        // asset kind the engine has never heard of makes exactly this call.
        try engine.assets.registerLoader(engine.gpa, render2d.textureLoader(&self.renderer));

        // The mixer opens the device and registers its own loader the same way, for the
        // same reason: `app` has neither `render2d` nor `audio`, so both capabilities are
        // handed up from the game (I6). It is also why the engine gains no dependency on
        // a mixer it does not own.
        self.mixer = audio.Mixer.init(gpa, engine.platform, &engine.assets, .{}) catch |err| blk: {
            // Reported and carried on, because a machine with no output device is a
            // configuration and not a bug (`audio.md` §9).
            log.warn("no audio device ({t}); the sandbox runs silent", .{err});
            break :blk null;
        };
        if (self.mixer) |mixer| try engine.assets.registerLoader(engine.gpa, mixer.soundLoader());

        self.readSettings(engine);

        self.sheet_asset = try engine.assets.acquire(engine.gpa, self.settings.sheet);
        self.font_asset = try engine.assets.acquire(engine.gpa, self.settings.font);
        if (!self.settings.text_font.isNone()) {
            self.text_font_asset = engine.assets.acquire(engine.gpa, self.settings.text_font) catch |err| blk: {
                log.warn("the text panel's font {f} did not load ({t}); no panel", .{ self.settings.text_font, err });
                break :blk .none;
            };
        }
        self.font = .{
            .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} },
            .cell = .{ .width = 8, .height = 8 },
            .columns = 16,
            .first_codepoint = ' ',
            .glyph_count = 95,
        };
        self.deriveRegions(engine);
        self.map.build(gpa, engine, &self.renderer, &self.physics, self.settings.map);
        self.clips.build(gpa, engine);
        self.content_generation = engine.contentGeneration();

        // The world, and the three component types the sample defines. Registration happens
        // before any entity exists, which `scene` insists on: storage is allocated per type,
        // and a type arriving later would have no data for what is already there.
        self.schemas = .init(gpa, .default);
        self.world = .init(gpa, &self.schemas, .default);
        self.jobs = engine.jobs();
        self.world.setJobs(self.jobs);
        try self.registerTypes();
        // And the types the loaded packages declare in content, `sandbox:lit` among them
        // (`saves.md` §6): the world's registry takes a copy of each schema.
        const declared = try scene.record_component.registerFromStore(&self.world, &engine.store, &engine.schemas);
        if (declared != 0) log.info("{d} component type(s) declared in content", .{declared});
        self.save_path = engine.os.envVar("FOUNDRY_SANDBOX_SAVE");

        const count = spriteCount(engine, self.settings.sprites);
        log.info("content: sheet {d}x{d}, glyphs {d}x{d}, {d} sprites, grid {d}", .{
            self.sheet.size_px.width,       self.sheet.size_px.height,
            self.font.glyphs.size_px.width, self.font.glyphs.size_px.height,
            count,                          self.settings.grid,
        });

        // The field it always builds. A save named by `FOUNDRY_SANDBOX_LOAD` replaces it once
        // the scripts are running (`resume`), because a script's state is taken after the
        // world it describes, and a script must be running to take it (`saves.md` §6).
        try self.populate(count);

        // This leaves an entity with a collider in the world; this is what gives it a body.
        self.adoptPlayer();

        // Last, because it wants the settings the record named and the map the player
        // stands in the middle of.
        self.startHum();

        // The sample's own panel, registered here rather than in `init` for the reason the
        // texture loader is: it holds `self`, and a struct returned by value has not reached
        // its final address yet.
        _ = try self.overlay.addPanel(.{
            .id = ui.Id.root.child("sandbox"),
            .title = "sandbox",
            .ctx = self,
            .describe = describePanel,
            .open = true,
        });
    }

    /// The sample's controls, as a panel of the overlay's.
    ///
    /// **This is `addPanel`'s whole point, demonstrated rather than asserted.** The five
    /// built-in panels register through this same call and get nothing this one does not, so
    /// the path a game takes today — and a mod at M7 — is the path the engine is already on
    /// (ADR-0025, I3). Nothing about this panel is a special case anywhere in `debug`.
    fn describePanel(ctx: ?*anyopaque, view: *debug.View) anyerror!void {
        const self: *SpriteField = @ptrCast(@alignCast(ctx.?));

        const at = self.playerAt() orelse core.math.Vec2.zero;
        try view.line("player ({d:.0}, {d:.0})  {d} contacts  frame {d}", .{
            at.x,
            at.y,
            self.contacts,
            if (self.player) |e| (if (self.animationOf(e)) |a| a.frame else 0) else 0,
        });

        // The flag lives here, in the sample, and the kernel holds no copy of it — which is
        // the immediate-mode bargain and the reason a debug toggle cannot drift from the
        // thing it toggles. `control` may clear it later in the same frame when the camera
        // is dragged, and the box will say so on the next one.
        if (try ui.checkbox(view.ui, view.ui.childId("follow"), "follow player", &self.follow)) {
            log.info("camera {s} the player", .{
                if (self.follow) "is following" else "no longer follows",
            });
        }

        // A slider over a value the sample already had, rather than one invented for it:
        // dragging this is the same zoom the wheel changes, and the two never disagree
        // because there is only one of them.
        _ = try ui.slider(
            view.ui,
            view.ui.childId("zoom"),
            view.text("zoom {d:.2}", .{self.camera.zoom}),
            &self.camera.zoom,
            min_zoom,
            max_zoom,
        );
    }

    /// Starts the looping ambience, or leaves the sample quiet.
    ///
    /// Nothing here is a reason to stop: no mixer, no hum in the package, or no free voice
    /// each mean one fewer sound, and a sample that refused to run over any of them would
    /// be a bad reference.
    fn startHum(self: *SpriteField) void {
        const mixer = self.mixer orelse return;
        if (self.settings.hum_sound.isNone()) return;

        self.hum = mixer.play(self.settings.hum_sound, .{ .looping = true, .gain = 0.4 }) catch |err| {
            log.warn("the ambience did not start ({t})", .{err});
            return;
        };
        self.sounds_played += 1;
    }

    /// Starts a one-shot, or does nothing.
    ///
    /// **A sound that could not play is not a failure**: `play` refusing when every voice
    /// is busy is the design working — the mixer steals nothing and the game decides
    /// (`audio.md` §11) — and what this sample decides is that a footstep it could not
    /// afford is a footstep nobody misses.
    fn emit(self: *SpriteField, id: core.ContentId, params: audio.PlayParams) void {
        // **A headless build has a device that never runs**, so a command queued here
        // would sit in the ring until it filled and every one after it was refused. That
        // is the mixer behaving correctly and the sample asking for something pointless;
        // not asking is the honest version. The ambience still starts, so a headless run
        // still decodes a `.wav` through the real path.
        if (platform.backend == .null) return;
        const mixer = self.mixer orelse return;
        if (id.isNone()) return;
        _ = mixer.play(id, params) catch |err| {
            // Debug, because a footstep losing a race for the last voice would otherwise
            // write sixty log lines a second.
            log.debug("sound {f} did not play: {t}", .{ id, err });
            return;
        };
        self.sounds_played += 1;
    }

    /// The mixer's frame: retire what finished, and put the ambience where the player is.
    ///
    /// **Not in the fixed step, and that is structural.** Where a sound is panned is
    /// presentation, derived from where the player is drawn; `update` is a once-per-frame
    /// call by definition (`audio.md` §7); and nothing in a simulation may read a mixer at
    /// all — `scene` cannot see `audio`, so nothing here could be a system even if someone
    /// wanted it to be (§8).
    fn audioFrame(self: *SpriteField) void {
        const mixer = self.mixer orelse return;
        // Retirements come back here and nowhere else. Skip it and voices never return to
        // the free list, which is a loud failure the moment the pool runs out rather than
        // a slow leak — the right way round.
        mixer.update();

        if (self.hum.isNone() or !mixer.isPlaying(self.hum)) return;
        const at = self.playerAt() orelse return;

        // The ambience sits at the middle of the map, so walking left moves it right.
        // Half the map's width is the whole pan range; the mixer clamps the rest.
        const centre = self.map.center();
        const span = @max(1.0, @as(f32, @floatFromInt(self.map.width)) * self.map.cell.x * 0.5);
        mixer.setPan(self.hum, (centre.x - at.x) / span);
    }

    /// The component types and systems this sample defines.
    ///
    /// Its own file would be the game's; here it is three structs and one function. Split
    /// out because a load rebuilds the world, and registration is refused once a world has
    /// entities — so this is the part that has to happen again and `populate` is the part
    /// that must not.
    fn registerTypes(self: *SpriteField) !void {
        self.orbit = try self.world.registerComponent(scene.componentType(Orbit));
        self.transform = try self.world.registerComponent(scene.componentType(Transform));
        self.visual = try self.world.registerComponent(scene.componentType(Visual));
        self.collider = try self.world.registerComponent(scene.componentType(Collider));
        self.animation = try self.world.registerComponent(scene.componentType(Animation));
        _ = try self.world.registerSystem(.{
            .id = try data.contentId("sandbox:system.orbit"),
            .name = "sandbox:system.orbit",
            .update = &orbitSystem,
        });
        // Registered after the orbit, which is also the order they run in. Nothing here
        // depends on that — one writes a transform and the other a frame index — but the
        // order is a property of the registration rather than of the data, which is what
        // `entity-storage.md` §7 asks systems to be.
        _ = try self.world.registerSystem(.{
            .id = try data.contentId("sandbox:system.animation"),
            .name = "sandbox:system.animation",
            .ctx = &self.clips,
            .update = &animationSystem,
        });
    }

    /// Writes the world to `path`, with the packages it was written under and each one's
    /// storage, a script's state among them (`saves.md` §3).
    ///
    /// **`scene` cannot open a file**, so it produces bytes and the sample writes them.
    /// That is the same split `data` lives under and it is why every test of the save
    /// format is hermetic.
    fn saveWorld(self: *SpriteField, engine: *app.Engine, path: []const u8) void {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(self.gpa);
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        if (self.scripts) |scripts| scripts.stateIntoStorage();
        const packages = engine.packageSet(arena.allocator()) catch |err| {
            log.warn("could not gather the package set: {t}", .{err});
            return;
        };
        const extras = self.storages.extras(arena.allocator(), packages) catch |err| {
            log.warn("could not gather the storage: {t}", .{err});
            return;
        };
        self.world.saveWith(extras, &bytes) catch |err| {
            log.warn("could not build a save: {t}", .{err});
            return;
        };
        engine.os.writeFile(path, bytes.items) catch |err| {
            log.warn("could not write '{s}': {t}", .{ path, err });
            return;
        };
        log.info("saved {d} entities, {d} packages and {d} storage records to '{s}' ({d} bytes)", .{
            self.world.entityCount(), packages.len, extras.storage.len, path, bytes.items.len,
        });
    }

    /// Replaces the world's entities with the ones in `path`. False if nothing was loaded,
    /// in which case the world is as it was.
    ///
    /// **Over the live world** (`World.loadOver`): the types and systems stay registered,
    /// the scripts' among them, so the encounter keeps running. The file is validated whole
    /// before anything is destroyed, so a refused save leaves what is on screen alone. Then
    /// each package's storage, and each script's state, comes from the save.
    fn loadWorld(self: *SpriteField, engine: *app.Engine, path: []const u8) bool {
        const bytes = engine.os.readFile(self.gpa, path, max_save_bytes) catch |err| {
            if (err != error.FileNotFound) log.warn("could not read '{s}': {t}", .{ path, err });
            return false;
        };
        defer self.gpa.free(bytes);

        var saved: scene.save.Saved = .init(self.gpa);
        defer saved.deinit();
        const summary = self.world.loadOver(bytes, .default, &saved) catch |err| {
            if (err == error.OutOfMemory) @panic("sandbox: a save ran out of memory partway through");
            log.warn("'{s}' was refused: {t}", .{ path, err });
            return false;
        };
        self.population = summary.entities;
        self.selected = null;
        log.info("loaded {d} entities and {d} components from '{s}'{s}", .{
            summary.entities,
            summary.components,
            path,
            if (summary.skipped_types == 0) "" else " (some component types were skipped)",
        });

        self.reportBeacons();

        _ = self.report_arena.reset(.retain_capacity);
        const restored = self.storages.restore(&saved);
        self.report = blk: {
            const current = engine.packageSet(self.report_arena.allocator()) catch break :blk .{ .known = false };
            break :blk scene.save.compare(self.report_arena.allocator(), self.storages.lastRestored(), current) catch .{ .known = false };
        };
        if (self.scripts) |scripts| scripts.abiReport(&self.report);
        if (!self.report.known) {
            log.info("the save does not say which packages it was written under", .{});
        } else if (self.report.same()) {
            log.info("the save was written under exactly this run's packages", .{});
        } else {
            for (self.report.missing) |m| log.info("the save was written with {s} {d}, which is missing now", .{ m.package.name, m.package.version });
            for (self.report.added) |p| log.info("{s} {d} is loaded now and was not in the save", .{ p.name, p.version });
            for (self.report.changed) |c| log.info("{s} was version {d} in the save and is {d} now", .{ c.package.name, c.saved_version, c.package.version });
        }
        log.info("storage: {d} filled, {d} migrated, {d} started empty, {d} kept for packages not loaded", .{ restored.filled, restored.migrated, restored.reset, restored.kept });
        if (self.scripts) |scripts| scripts.stateFromStorage();
        return true;
    }

    /// Each beacon the save brought back lit, as its `sandbox:lit` says: the stamp the
    /// encounter wrote through binding 2, read through the layout the engine gave the type
    /// (`saves.md` §6). The engine's tick starts again at every launch, so the stamp is the
    /// encounter's own clock, which its saved state carries on from.
    fn reportBeacons(self: *SpriteField) void {
        const lit = self.world.findComponent(data.SchemaId.fromStringUnchecked("sandbox:lit")) orelse return;
        const info = self.world.componentInfo(lit) orelse return;
        const layout = scene.layout.layoutOf(info) orelse return;
        var it = self.world.query(&.{lit});
        while (it.next()) |e| {
            const bytes = self.world.getComponent(e, lit) orelse continue;
            const order = std.mem.readInt(u32, bytes[layout.offsets[0]..][0..4], .little);
            const at = std.mem.readInt(u64, bytes[layout.offsets[1]..][0..8], .little);
            if (order != 0) log.info("beacon {d} came back lit at {d}", .{ order, at });
        }
    }

    /// `FOUNDRY_SANDBOX_LOAD`'s save, once the scripts are running: over the field `load`
    /// built, which stays if the save is absent or refused — a missing save is a first run.
    fn resumeSave(self: *SpriteField, engine: *app.Engine) void {
        const path = engine.os.envVar("FOUNDRY_SANDBOX_LOAD") orelse return;
        if (!self.loadWorld(engine, path)) return;
        self.adoptPlayer();
        self.reportAnimation("resumed");
    }

    /// What the player is showing, for the log line either side of a save.
    ///
    /// **`sprite-animation.md` §10 step 3's check, at the sample's scale.** The suite holds
    /// the claim properly — `engine/tests/sprite_animation.zig` compares the actual UVs
    /// across a reload and then runs both worlds four hundred ticks further — and this is
    /// the same fact where a person can see it: run once with a save path, run again with a
    /// load path, and the two lines say the same clip, the same elapsed count and the same
    /// frame.
    fn reportAnimation(self: *SpriteField, what: []const u8) void {
        const entity = self.player orelse return;
        const animation = self.animationOf(entity) orelse return;
        log.info("player {s} on frame {d} of {f}, {d} tick(s) in", .{
            what,
            animation.frame,
            animation.clip,
            animation.elapsed_ticks,
        });
    }

    /// One fixed simulation step. The game translates `app`'s step into `scene`'s tick.
    ///
    /// The two are deliberately different types. `app.Step` carries the frame's input
    /// snapshot and the elapsed total; a system is entitled to the tick number and the fixed
    /// delta and nothing else, which is what makes a simulation reproducible and what stops
    /// it reading a device (`entity-storage.md` §7).
    fn step(self: *SpriteField, s: app.Step) void {
        // **Before the world's update, and outside any callback** — which is the only place
        // a script's code may be replaced (`scripting.md` §12). The engine has already
        // re-read anything that changed on disk by the time a frame's steps run, so saving
        // an edit to `content/sandbox/scripts/encounter.lua` is all it takes.
        if (self.scripts) |scripts| scripts.poll();
        self.world.update(.{ .tick = s.tick, .delta = s.delta });
        self.walk(s);
    }

    /// Moves the player, in the fixed step, against the map.
    ///
    /// **This is not a `scene` system, and it cannot be.** A system is handed the tick and
    /// the delta and nothing else, precisely so a simulation cannot read a device
    /// (`entity-storage.md` §7) — and driving something is reading a device. So it is the
    /// game's code, running in the game's fixed step, reading the step's frozen input
    /// snapshot rather than the live one (I9).
    ///
    /// The whole of the collision call is three lines in the middle: a vector in, a
    /// position and a list of contacts out. There is no velocity, no acceleration and no
    /// `dt` anywhere below this function, which is what ADR-0022's "collision, not
    /// dynamics" buys — how it feels to walk stays here, where it can be tuned.
    fn walk(self: *SpriteField, s: app.Step) void {
        const entity = self.player orelse return;

        var direction: core.math.Vec2 = .zero;
        if (self.walk_every) |legs| {
            // A square circuit, a pure function of the tick, so a run nobody is watching
            // still drives the player into walls — and into the same walls every time.
            direction = switch ((s.tick / legs) % 4) {
                0 => .init(1, 0),
                1 => .init(0, 1),
                2 => .init(-1, 0),
                else => .init(0, -1),
            };
        } else if (!self.wantsKeyboard()) {
            // Held back while the overlay's filter box is taking typing: "w" is a letter
            // in a text field, and a sample that walked on it anyway would be the bug
            // `ui.Context.wantsKeyboard` exists to prevent. Answerable here because the
            // overlay was described at the top of the frame, before this step ran.
            const in = &s.input;
            // World space, so `w` is **+y**. The camera's pan two functions down uses the
            // opposite sign for the same key, because it moves in screen space, which is
            // Y-down. The two disagreeing is correct and is worth saying out loud.
            if (in.isHeld(.a)) direction.x -= 1;
            if (in.isHeld(.d)) direction.x += 1;
            if (in.isHeld(.w)) direction.y += 1;
            if (in.isHeld(.s)) direction.y -= 1;
        }
        // Which clip plays is the game's decision, made every tick from what the game
        // already knows. That is the whole of `sprite-animation.md` §8's "transitions are
        // game policy built on this" at the sample's scale: one comparison, no state
        // machine, and nothing in the engine that had to be told about walking.
        const standing = direction.eql(.zero);
        self.play(entity, if (standing) self.settings.player_idle else self.settings.player_walk);
        if (standing) {
            // Primed, so the first step after standing still lands on the tick the player
            // starts moving rather than a third of a second into it.
            self.since_step = step_interval;
            return;
        }

        // **The simulation may cause a sound and may never observe one** (`audio.md` §8).
        // This is the causing half: a count of ticks, in the fixed step, deciding to emit.
        // Nothing below reads back where any sound has got to, and nothing could.
        self.since_step += 1;
        if (self.since_step >= step_interval) {
            self.since_step = 0;
            self.emit(self.settings.step_sound, .{ .gain = 0.5 });
        }

        const motion = direction.normalize().scale(self.settings.player_speed * s.delta.toSecondsF32());
        var hits: [4]physics2d.Hit = undefined;
        const result = (self.physics.moveAndSlide(self.gpa, self.player_body, motion, &hits) catch |err| {
            log.warn("the player could not move: {t}", .{err});
            return;
        }) orelse return;

        if (result.total_hits > 0) self.emit(self.settings.bump_sound, .{ .gain = 0.55 });
        self.contacts += result.total_hits;
        self.writeBack(entity, result.position);
    }

    /// Rebuilds everything **derived** from content, if content has moved since last time.
    ///
    /// **Called every frame, right after `beginFrame`** — which is where a reload happens,
    /// so nothing gets to read a stale derivation. `assets.md` §4 promises that a handle
    /// follows a swap on its own, and it does; a `Region` cut from a texture and a string
    /// borrowed from a package's bytes are not handles, and this is the other half of that
    /// promise being kept by the caller.
    ///
    /// Nothing here can fail the frame. A content edit that names a missing asset keeps
    /// what was working and says so, which is the same bargain `§6` rule 2 makes one layer
    /// down.
    fn refresh(self: *SpriteField, engine: *app.Engine) void {
        const generation = engine.contentGeneration();
        if (generation == self.content_generation) return;
        self.content_generation = generation;

        const previous = self.settings;
        self.readSettings(engine);

        // Only if the record now names a *different* asset. An asset whose bytes changed
        // keeps its handle, which is the whole point of holding one.
        reacquire(engine, &self.sheet_asset, previous.sheet, self.settings.sheet);
        reacquire(engine, &self.font_asset, previous.font, self.settings.font);
        if (!self.text_font_asset.isNone() and !self.settings.text_font.isNone()) {
            reacquire(engine, &self.text_font_asset, previous.text_font, self.settings.text_font);
        }
        self.deriveRegions(engine);
        // Rebuilt rather than patched. Everything in a plane is *derived* — a region cut
        // from a texture, a slice into a grid's payload — and a reload is exactly the event
        // that invalidates derived things (`assets.md` §6).
        self.map.build(self.gpa, engine, &self.renderer, &self.physics, self.settings.map);
        // Rebuilt for the map's reason: a `Clip` is a copy of numbers a package owns, and
        // a reload frees the bytes they were read from. Entities keep their `clip` ids and
        // their elapsed counts across it, so retiming a clip in a file changes the speed of
        // an animation that is already playing without restarting it.
        self.clips.build(self.gpa, engine);
        // A package placed after this one can point the ambience at a different `.wav`.
        // Only a *different id* restarts it: a hum whose bytes changed keeps its handle
        // and its position, which is the whole point of the reload rule holding one layer
        // down (`assets.md` §6).
        if (!self.settings.hum_sound.eql(previous.hum_sound)) {
            if (self.mixer) |mixer| mixer.stop(self.hum);
            self.hum = .none;
            self.startHum();
        }
        // The map that just replaced the old one may have put a wall where the player was
        // standing. A sweep cannot undo that — the time of impact is behind it — so this is
        // the call that can (`tilemaps-and-collision.md` §6).
        self.settlePlayer();

        if (self.settings.sprites != previous.sprites) {
            const count = spriteCount(engine, self.settings.sprites);
            if (count != self.population) {
                self.populate(count) catch |err| {
                    log.warn("could not resize the field to {d} ({t}); keeping {d}", .{
                        count, err, self.population,
                    });
                    return;
                };
                // The selection referred to an entity that no longer exists. Clearing it is
                // tidiness rather than safety — a stale handle already resolves to nothing.
                self.selected = null;
                // `populate` destroyed and remade the player along with everything else.
                self.adoptPlayer();
            }
        }
        // A reload may have moved `sandbox:config.main`. Whatever the player chose stays
        // chosen; everything else takes the new default at this frame boundary.
        if (self.prefs) |prefs| {
            prefs.resolve(engine);
            prefs.apply(engine, self.mixer);
        }

        log.info("content changed: {d} sprites, grid {d}", .{ self.population, self.settings.grid });
    }

    fn readSettings(self: *SpriteField, engine: *app.Engine) void {
        self.settings = Settings.read(engine);
        const text = self.settings.banner;
        self.banner_len = @min(text.len, self.banner_buf.len);
        @memcpy(self.banner_buf[0..self.banner_len], text[0..self.banner_len]);
    }

    /// The regions the drawing code cuts from, re-derived from whatever the handles point
    /// at now.
    fn deriveRegions(self: *SpriteField, engine: *app.Engine) void {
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

    /// Swaps one asset handle for another when content renamed what it points at.
    ///
    /// Takes no `self`: the registry's memory is the *engine's*, so the allocator this
    /// passes is the engine's too, and once that was true there was nothing of the
    /// sample's left to reach for.
    fn reacquire(
        engine: *app.Engine,
        handle: *asset.AssetHandle,
        before: core.ContentId,
        after: core.ContentId,
    ) void {
        if (before.eql(after)) return;
        const fresh = engine.assets.acquire(engine.gpa, after) catch |err| {
            log.warn("content now asks for {f}, which did not load ({t}); keeping the old one", .{ after, err });
            return;
        };
        engine.assets.release(handle.*);
        handle.* = fresh;
    }

    /// The texture behind an asset handle.
    ///
    /// The registry holds a loader's product as one opaque word and never looks inside; the
    /// module that put a `TextureHandle` there is the one that may take it back out.
    fn textureOf(self: *SpriteField, engine: *app.Engine, handle: asset.AssetHandle) render2d.TextureHandle {
        _ = self;
        const payload = engine.assets.payloadOf(handle) orelse return .none;
        return payload.asHandle(render2d.TextureHandle);
    }

    /// Rebuilds the field: every entity destroyed, `count` fresh ones created.
    ///
    /// The parameters come from one seeded generator run here, exactly as they did when
    /// this was an array of seeds — the difference is where they land. They used to be a
    /// struct the draw code indexed; they are now three components on an entity, and the
    /// motion that used to be recomputed from `seconds` at every draw is a system that runs
    /// once per tick.
    fn populate(self: *SpriteField, count: u32) !void {
        // Destroy first, and all of it: `populate` is also the reload path, so it has to
        // leave nothing of the previous field behind. `destroy` clears every component
        // store, so this is the whole of it.
        var old_entities: std.ArrayList(scene.Entity) = .empty;
        defer old_entities.deinit(self.gpa);
        {
            var it = self.world.query(&.{self.transform});
            while (it.next()) |e| try old_entities.append(self.gpa, e);
        }
        for (old_entities.items) |e| _ = self.world.destroy(e);

        // Explicit seed and stream, never the clock: the same build draws the same field
        // on every run, which is what makes a visual difference mean something.
        var rng: core.rng.Pcg32 = .init(0x5EED_5A11_D0_1234, 1);
        for (0..count) |index| {
            const entity = try self.world.create();
            const cell = rng.below(16);

            var orbit: Orbit = .{
                .home_x = (rng.float01() - 0.5) * 1400,
                .home_y = (rng.float01() - 0.5) * 900,
                .radius = 10 + rng.float01() * 90,
                .speed = 0.2 + rng.float01() * 1.1,
                .phase = rng.float01() * std.math.tau,
                .spin = (rng.float01() - 0.5) * 2.0,
            };
            var visual: Visual = .{
                .size = 14 + rng.float01() * 26,
                .cell = cell,
                .tint = .srgb8(255, 255, 255, 160 + @as(u8, @intCast(rng.below(96)))),
                // A tenth of them additive, so both pipelines are on screen and a
                // regression in either is visible rather than theoretical.
                .additive = rng.below(10) == 0,
                .layer = 0,
            };
            // Four layers, so the sort is doing real work rather than sorting a constant.
            // Additive sprites ride on top, where they belong.
            visual.layer = if (visual.additive) 3 else @intCast(index % 3);

            // **The phase is per-entity state; the clip is not.** Four thousand sprites
            // share one `sandbox:clip.drift` record and each starts somewhere else in it,
            // which is exactly the split the component exists to express — and the reason
            // `elapsed_ticks` is on the entity rather than the clip being duplicated.
            //
            // From the same seeded generator as everything else above, so the field looks
            // identical on every run (I9).
            var animation: Animation = .{ .clip = self.settings.field_clip };
            if (self.clips.find(self.settings.field_clip)) |clip| {
                const total = clip.duration();
                if (total > 0) animation.elapsed_ticks = @intCast(rng.below(@intCast(@min(total, std.math.maxInt(u32)))));
            }

            _ = try self.world.addComponent(entity, self.orbit, std.mem.asBytes(&orbit));
            _ = try self.world.addComponent(entity, self.visual, std.mem.asBytes(&visual));
            _ = try self.world.addComponent(entity, self.animation, std.mem.asBytes(&animation));
            // Zeroed until the first tick runs the system. The order the components are
            // added in is the order the stores hold them, and drawing iterates the
            // transform store, so this is also the draw order.
            _ = try self.world.addComponent(entity, self.transform, null);
        }
        self.population = count;

        // One step's worth, so the field has positions before the first frame draws it
        // rather than a frame of everything at the origin.
        self.world.update(.{ .tick = 0, .delta = .fromMillis(0) });

        // And the one entity a person drives. Created last so the field's rebuild cannot
        // destroy it; given a body by `adoptPlayer`, which every caller of this reaches.
        try self.spawnPlayer();
    }

    /// Creates the driven entity in the middle of the map.
    ///
    /// Three ordinary components and no special case: it is a `Transform` and a `Visual`
    /// like the other four thousand, plus a `Collider`, and *having a collider* is the
    /// whole of what makes it the player. Its appearance is chosen here because every
    /// sprite's appearance is chosen here; its size and speed come from content, because
    /// those are the numbers somebody would tune.
    fn spawnPlayer(self: *SpriteField) !void {
        const half = self.settings.player_size / 2;
        const at = self.map.center();

        var collider: Collider = .{ .half_x = half, .half_y = half };
        var transform: Transform = .{ .x = at.x, .y = at.y };
        var visual: Visual = .{
            .size = self.settings.player_size,
            .cell = 0,
            .tint = .srgb8(255, 240, 170, 255),
            // Above the field's three layers and its additive fourth, so the thing being
            // driven is never lost behind the thing being stress-tested.
            .layer = 5,
        };

        // Standing still until something drives it. Which clip plays is `walk`'s decision
        // every tick, and a still pose is a clip like any other rather than a fifth state
        // for the absence of one.
        var animation: Animation = .{ .clip = self.settings.player_idle };

        const entity = try self.world.create();
        _ = try self.world.addComponent(entity, self.collider, std.mem.asBytes(&collider));
        _ = try self.world.addComponent(entity, self.visual, std.mem.asBytes(&visual));
        _ = try self.world.addComponent(entity, self.animation, std.mem.asBytes(&animation));
        _ = try self.world.addComponent(entity, self.transform, std.mem.asBytes(&transform));
    }

    /// Finds whoever has a collider and gives them a body in the collision world.
    ///
    /// **Separate from spawning because a save brings the entity back and not the body.**
    /// A `BodyHandle` is runtime identity, which I1 forbids serializing, so the durable
    /// record of "this thing collides" is the `Collider` component and the body is derived
    /// from it — on a fresh spawn, on a load, and on a repopulate alike.
    ///
    /// Nothing here can fail the frame. A sample with no body walks through walls and says
    /// so, which is a worse sample and not a stopped one.
    fn adoptPlayer(self: *SpriteField) void {
        if (!self.player_body.isNone()) {
            _ = self.physics.removeBody(self.gpa, self.player_body);
            self.player_body = .none;
        }
        self.player = null;

        // A world can arrive without one: a save written before this sample had a player
        // loads perfectly well and simply has nothing to drive. Making one is friendlier
        // than refusing, and it is the same call a fresh world takes.
        var probe = self.world.queryOf(.{ Collider, Transform });
        if (probe.next() == null) {
            log.info("nothing in the world has a collider; spawning a player", .{});
            self.spawnPlayer() catch |err| {
                log.warn("could not spawn a player ({t}); there is nobody to drive", .{err});
                return;
            };
        }

        var it = self.world.queryOf(.{ Collider, Transform });
        const found = it.next() orelse return;
        const collider = found.get(Collider);
        const transform = found.get(Transform);

        self.player_body = self.physics.addBody(self.gpa, .{
            .shape = .{ .box = .init(collider.half_x, collider.half_y) },
            .position = .init(transform.x, transform.y),
            .kind = .movable,
            // The entire coupling between `physics2d` and the rest of the engine: an opaque
            // `u64` the module never interprets, holding the entity this body is
            // (`tilemaps-and-collision.md` §2). It is how a contact names something.
            .user = found.entity.bits(),
        }) catch |err| {
            log.warn("the player could not be given a body ({t}); it will walk through walls", .{err});
            return;
        };
        self.player = found.entity;
        self.settlePlayer();
    }

    /// Pushes the player out of anything it is standing inside, and moves the entity with it.
    ///
    /// The other half of §6, and deliberately not part of moving: a body that *starts*
    /// overlapping is not something a sweep can fix, so "I am stuck in a wall" stays a
    /// state the game is told about rather than a teleport it never sees. The moment it
    /// matters is a content reload that turns the floor underfoot into a wall.
    fn settlePlayer(self: *SpriteField) void {
        const entity = self.player orelse return;
        var hits: [4]physics2d.Hit = undefined;
        const result = (self.physics.resolveOverlaps(self.gpa, self.player_body, &hits) catch |err| {
            log.warn("the player could not be settled: {t}", .{err});
            return;
        }) orelse return;

        self.writeBack(entity, result.position);
        if (result.started_inside) {
            log.info("the player was inside {d} solid thing(s); pushed out to ({d:.1}, {d:.1})", .{
                result.total_hits, result.position.x, result.position.y,
            });
        }
    }

    /// Copies a body's position onto its entity's transform.
    ///
    /// One direction only, and that is the arrangement rather than a shortcut: the body is
    /// authoritative while it is being moved, and the transform is what everything else —
    /// drawing, picking, saving — reads. A second writer would be two truths.
    /// Points an entity at a clip, restarting it only when it is a different one.
    ///
    /// The "only when different" is what makes this callable every tick: a walk that reset
    /// its elapsed count on every frame it was still walking would hold frame zero forever
    /// and look like an animation that does not play.
    fn play(self: *SpriteField, entity: scene.Entity, clip: core.ContentId) void {
        const found = self.world.getComponent(entity, self.animation) orelse return;
        const animation: *Animation = @ptrCast(@alignCast(found.ptr));
        if (animation.clip.eql(clip)) return;
        animation.clip = clip;
        animation.elapsed_ticks = 0;
        animation.frame = 0;
    }

    fn writeBack(self: *SpriteField, entity: scene.Entity, at: core.math.Vec2) void {
        const bytes = self.world.getComponent(entity, self.transform) orelse return;
        const transform: *Transform = @ptrCast(@alignCast(bytes.ptr));
        transform.x = at.x;
        transform.y = at.y;
    }

    /// Where the player is, for the camera and the readout.
    fn playerAt(self: *SpriteField) ?core.math.Vec2 {
        const body = self.physics.body(self.player_body) orelse return null;
        return body.position;
    }

    /// **The asset loader goes back before the renderer does.**
    ///
    /// `unregisterLoader` hands every texture this renderer made back to it while it still
    /// exists. Without it the engine's registry would unload through a `*Renderer` that had
    /// already been torn down — a teardown-order bug the compiler cannot see, and the
    /// reason that call exists.
    fn deinit(self: *SpriteField, engine: *app.Engine) void {
        // Before the collision world, because a plane's grid is registered in it and the
        // arrays that grid borrows are the plane's to free.
        self.map.deinit(self.gpa, engine, &self.physics);
        self.physics.deinit(self.gpa);
        // After the world, in effect: the system holding a pointer to this stops running
        // when `world.deinit` below runs, and nothing between here and there ticks.
        self.clips.deinit(self.gpa);
        engine.assets.release(self.sheet_asset);
        engine.assets.release(self.font_asset);
        if (!self.text_font_asset.isNone()) engine.assets.release(self.text_font_asset);
        _ = engine.assets.unregisterLoader(engine.gpa, asset.schemas.texture.id);
        // The same shape as the texture loader above, with one extra step in the middle.
        // `shutdown` closes the device and hands back the asset reference every playing
        // voice held; only then may the loader go, or the registry would rightly report
        // that the ambience is still holding the sound it is unloading.
        if (self.mixer) |mixer| {
            mixer.shutdown();
            _ = engine.assets.unregisterLoader(engine.gpa, asset.schemas.sound.id);
            mixer.deinit();
            self.mixer = null;
        }

        self.world.deinit();
        self.schemas.deinit(self.gpa);
        self.storages.deinit();
        self.report_arena.deinit();
        self.ui.deinit();
        self.panel.ui.deinit();
        self.gpa.free(self.panel.paste);
        self.overlay.deinit();
        self.renderer.deinit();
    }

    /// What one sprite looks like right now.
    ///
    /// **One definition, used by both drawing and picking.** Two would agree until the
    /// day one of them changed, and the symptom would be clicks landing next to sprites
    /// rather than on them — which is exactly the sort of bug that gets blamed on the
    /// maths instead of on the duplication.
    fn spriteOf(
        self: *const SpriteField,
        transform: *const Transform,
        visual: *const Visual,
        animation: ?*const Animation,
    ) render2d.Sprite {
        const cell = self.cellOf(visual, animation);

        return .{
            .texture = cell.texture,
            .position = .init(transform.x, transform.y),
            .size = .init(visual.size, visual.size),
            .uv = cell.uv,
            .rotation = transform.rotation,
            .tint = visual.tint,
            .blend = if (visual.additive) .additive else .alpha,
            .layer = @intCast(visual.layer),
        };
    }

    /// Which piece of the sheet an entity is showing.
    ///
    /// **This is `sprite-animation.md` §6's join, and it is three lines.** The entity side
    /// knows a clip id and a frame number and has never heard of a texture; the renderer
    /// side turns a grid position into a region and has never heard of an entity; the game
    /// is where they meet, in the same function that already turned a transform and a
    /// visual into a sprite. Neither module gained a dependency, and the layering would
    /// have refused one in either direction — both are L3 (I7).
    ///
    /// `Region.cell` cuts in the *sheet's* pixel space rather than the atlas's, which is
    /// why none of this changes if the sheet is packed into something larger later.
    ///
    /// An entity with no animation, or one naming a clip no package defines, falls back to
    /// the cell its `Visual` was authored with. That is what keeps the four thousand
    /// drawable while a mid-run content edit is halfway through replacing their clip.
    fn cellOf(self: *const SpriteField, visual: *const Visual, animation: ?*const Animation) render2d.Region {
        if (animation) |current| {
            if (self.clips.find(current.clip)) |clip| {
                // Saturating: a clip whose `first + count` runs past its sheet is a content
                // mistake, and `Region.cell` answers an out-of-range index with an empty
                // region rather than with a neighbouring sprite's pixels.
                return self.sheet.cell(clip.columns, clip.rows, clip.first +| current.frame);
            }
        }
        const grid = @max(self.settings.grid, 1);
        return self.sheet.cell(grid, grid, visual.cell);
    }

    /// The animation on an entity, or null when it has none.
    fn animationOf(self: *SpriteField, entity: scene.Entity) ?*const Animation {
        const found = self.world.getComponent(entity, self.animation) orelse return null;
        return @ptrCast(@alignCast(found.ptr));
    }

    /// The sprite for one entity, or null if it is not one of the field's.
    ///
    /// Used by the selection, which holds an entity rather than an index and therefore has
    /// to ask. A stale handle answers null, which is exactly the behaviour that makes
    /// holding one safe across a content reload.
    fn spriteFor(self: *SpriteField, entity: scene.Entity) ?render2d.Sprite {
        const transform = self.world.getComponent(entity, self.transform) orelse return null;
        const visual = self.world.getComponent(entity, self.visual) orelse return null;
        return self.spriteOf(
            @ptrCast(@alignCast(transform.ptr)),
            @ptrCast(@alignCast(visual.ptr)),
            self.animationOf(entity),
        );
    }

    /// Camera control and picking — the sample's input policy, and the half of "a 2D
    /// camera with pan and zoom" that is not maths.
    ///
    /// Outside the fixed step, like resizing and for the same reason: where the camera
    /// is looking is presentation, not simulation. That is also why it may use
    /// `frameDelta` — a wall-clock number that simulation is forbidden to touch (I9).
    fn control(self: *SpriteField, engine: *app.Engine) void {
        const info = engine.windowInfo();
        const width: f32 = if (info) |i| @floatFromInt(i.logical_size.width) else 1280;
        const height: f32 = if (info) |i| @floatFromInt(i.logical_size.height) else 720;

        // Refreshed every frame, not just on resize: a camera holding a stale viewport
        // puts `screenToWorld` out by half the difference, and picking then misses by a
        // margin that grows the more the window has changed.
        self.camera.viewport = .init(0, 0, width, height);

        const in = &engine.input;
        const dt = engine.frameDelta().toSecondsF32();

        // **What a game holds back is the bindings a keyboard types.** A text field
        // consumes characters and the keys that edit them — letters and the arrows — and
        // consumes neither escape nor a function key, so the save and load bindings below
        // stay live while the filter box has focus and the recentre and the pan do not.
        const ui_wants_keyboard = self.wantsKeyboard();

        if (in.wasPressed(.c) and !ui_wants_keyboard) {
            self.follow = true;
            self.camera.center = self.playerAt() orelse .zero;
            self.camera.zoom = 1;
            self.selected = null;
            log.info("camera recentred, and following the player again", .{});
        }

        // The whole world to a file and back, through the same path a scripted run uses.
        if (self.save_path) |path| {
            if (in.wasPressed(.f5)) self.saveWorld(engine, path);
            if (in.wasPressed(.f9)) {
                // A refused save changed nothing. A loaded one replaced every entity, and the
                // body that was pointing at the old player has to be made again.
                if (self.loadWorld(engine, path)) {
                    self.adoptPlayer();
                    self.reportAnimation("resumed");
                }
            }
        }

        // Screen-space pan, on the **arrows**. WASD used to do this too and now drives the
        // player: two things cannot answer to the same key, and once there is something to
        // drive, driving it is what those four keys mean in a top-down game.
        //
        // Up moves the view up, which is *negative* screen Y, because screen space is
        // Y-down and `panByScreen` speaks screen space. `walk` uses the opposite sign for
        // the same intent, in world space, and that is not a mistake in either.
        var direction: core.math.Vec2 = .zero;
        if (!ui_wants_keyboard) {
            if (in.isHeld(.left)) direction.x -= 1;
            if (in.isHeld(.right)) direction.x += 1;
            if (in.isHeld(.up)) direction.y -= 1;
            if (in.isHeld(.down)) direction.y += 1;
        }
        if (!direction.eql(.zero)) {
            const speed = if (in.modifiers.shift) fast_pan_speed else pan_speed;
            self.pan(direction.normalize().scale(speed * dt));
            self.follow = false;
        }

        // Drag to pan. The negation is the difference between moving the camera and
        // moving the content: dragging right should bring what is on the left into view.
        if (in.mouse.isHeld(.right) or in.mouse.isHeld(.middle)) {
            if (!in.mouse.motion.eql(.zero)) self.follow = false;
            self.pan(in.mouse.motion.neg());
        }

        // **The overlay gets first refusal on the pointer.** It was described at the top of
        // the frame, so this is answerable now rather than one frame late, and without it a
        // click on the panel would toggle the checkbox *and* pick whatever sprite happened
        // to be behind it. Capture is advisory by design (`ui.Context.wantsPointer`): the
        // kernel does not sit between the game and `platform`, so it is the game that
        // decides which of its own inputs to hold back.
        const ui_wants_pointer = self.ui.wantsPointer() or self.panel.ui.wantsPointer();

        // A drag already in progress is deliberately **not** gated. It began outside the
        // panel, and a pan that stopped halfway across the screen because the cursor passed
        // over the overlay would be a worse bug than the one this prevents.
        if (in.mouse.wheel.y != 0 and !ui_wants_pointer) {
            // Multiplicative, so one notch feels the same at any zoom. Additive steps
            // are glacial when zoomed out and violent when zoomed in.
            const wanted = std.math.clamp(
                self.camera.zoom * @exp(in.mouse.wheel.y * 0.15),
                min_zoom,
                max_zoom,
            );
            self.camera.zoomAround(in.mouse.position, wanted) catch |err| {
                log.warn("zoom refused: {t}", .{err});
            };
        }

        // The camera follows what is being driven, unless something above said not to.
        // Applied here rather than when the player moves, because where a camera looks is
        // presentation and belongs outside the fixed step — and because it must land after
        // the zoom, which reads the centre it is zooming about.
        if (self.follow) {
            if (self.playerAt()) |at| self.camera.center = at;
        }

        // A left click, or the scripted stand-in for one. Same code path either way,
        // which is the point: a check that exercises a *different* path proves nothing
        // about the one a person uses.
        const clicked_at: ?core.math.Vec2 = if (in.mouse.wasPressed(.left) and !ui_wants_pointer)
            in.mouse.position
        else if (self.pick_every) |every|
            if (engine.frame_index > 0 and engine.frame_index % every == 0)
                core.math.Vec2.init(width / 2, height / 2)
            else
                null
        else
            null;

        if (clicked_at) |at| {
            const world = self.camera.screenToWorld(at);
            self.selected = self.pick(world);
            if (self.selected) |entity| {
                log.info("picked entity {d}#{d} of {d} at world ({d:.1}, {d:.1}), zoom {d:.2}", .{
                    entity.index, entity.generation, self.population,
                    world.x,      world.y,           self.camera.zoom,
                });
            } else {
                log.info("nothing at world ({d:.1}, {d:.1})", .{ world.x, world.y });
            }
        }
    }

    /// A pan that reports rather than asserts. Only unusable numbers can be refused, and
    /// those arrive from devices and config files, so this is the "invalid input" case
    /// rather than the "programmer error" one (`CLAUDE.md` §7).
    fn pan(self: *SpriteField, delta: core.math.Vec2) void {
        self.camera.panByScreen(delta) catch |err| log.warn("pan refused: {t}", .{err});
    }

    /// Which sprite is under a world point, or none.
    ///
    /// A linear scan, deliberately. The renderer keeps no sprite list to search — a
    /// sprite becomes vertices the moment it is drawn — so picking is the game's loop
    /// over the game's own objects. A spatial index belongs with the thing that owns
    /// positions, which is M4's world, not M2's renderer.
    fn pick(self: *SpriteField, world: core.math.Vec2) ?scene.Entity {
        var best: ?scene.Entity = null;
        var best_layer: i16 = 0;

        var it = self.world.queryOf(.{ Transform, Visual });
        while (it.next()) |m| {
            // The same sprite `submit` drew, animation and all: picking has to hit-test
            // what is on screen, and an animated sprite's cell is what is on screen.
            const sprite = self.spriteOf(m.get(Transform), m.get(Visual), self.animationOf(m.entity));
            // World space, so `.up` — the sample's picking is of world sprites.
            if (!render2d.containsPoint(sprite, world, .up)) continue;
            // Later in the draw order wins, and the draw order is `(layer, submission
            // index)` — the batcher's own sort key. So "topmost" means the same thing to
            // the pick as it does to the GPU, rather than being a second guess at it.
            //
            // This scan and the one in `submit` name the same components in the same order,
            // which is what keeps "later in the draw order" true: the query's order is a
            // property of how it is written (`entity-storage.md` §5).
            if (best == null or sprite.layer >= best_layer) {
                best = m.entity;
                best_layer = sprite.layer;
            }
        }
        return best;
    }

    /// Builds this frame's draw list. This is the game's half of rendering, and it never
    /// sees a command buffer or a render pass: `app.Engine.renderFrame` owns those.
    fn submit(self: *SpriteField, engine: *app.Engine) !void {
        const scale: f32 = if (engine.windowInfo()) |i| i.scale else 1;

        try self.renderer.begin(.{ .camera = self.camera, .pixel_scale = scale });

        // The ground, before anything standing on it. Which is *under* which is the sort
        // layer's business — the map's layers carry their own `order` from content — and
        // submitting first only settles ties.
        try self.map.draw(&self.renderer);

        var it = self.world.queryOf(.{ Transform, Visual });
        while (it.next()) |m| {
            // Asked for per entity rather than named in the query, because an animation is
            // **optional**: a query naming it would silently stop drawing anything that
            // does not have one, which for a sample that spawns un-animated entities is a
            // regression that looks like a content bug.
            try self.renderer.drawSprite(self.spriteOf(m.get(Transform), m.get(Visual), self.animationOf(m.entity)));
        }

        if (self.selected) |entity| {
            if (self.spriteFor(entity)) |sprite| {
                try self.outline(sprite);
                try self.label(entity, sprite);
            }
        }

        try self.banner();
        try self.textPanel(engine, scale);
        if (self.connected) |cn| try cn.draw(engine, &self.renderer, self.uiFont(), self.ui_solid);
        try self.hud();
        try self.drawPanel(engine);
    }

    /// Collects what the OS committed as text this frame.
    ///
    /// Separate from the input snapshot on purpose: **input is state and text is a
    /// stream.** A snapshot says which keys are down, which cannot distinguish two presses
    /// of the same key in one frame, and cannot represent a dead key or an input method
    /// composing a character out of several (`platform.event.TextInput`). A field that read
    /// the snapshot would work in English and fail everywhere else.
    fn noteEvent(self: *SpriteField, ev: platform.Event) void {
        switch (ev) {
            // The one preference this sample lets a person change. Our own `setWindowSize`
            // arrives here too, which is why an echo of the resolved size changes nothing.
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

    /// The debug overlay, **described** — no renderer, no draw call, nothing on screen yet.
    ///
    /// Called at the top of the frame, before `control` reads the pointer, and that order
    /// is the point rather than a convenience. The kernel resolves what the user is
    /// pointing at while there is still time for the game to keep its hands off it; the
    /// draw list it leaves behind is walked into the renderer later, in `hud`, when there
    /// is a frame to draw into. Splitting the two is what `ui` being below the renderer
    /// buys (ADR-0024), and this is the shape a game uses it in.
    fn describeUi(self: *SpriteField, engine: *app.Engine) !void {
        const info = engine.windowInfo();
        const width: f32 = if (info) |i| @floatFromInt(i.logical_size.width) else 1280;
        const height: f32 = if (info) |i| @floatFromInt(i.logical_size.height) else 720;

        // Rebuilt from the font every frame rather than cached. A content reload can put a
        // different font underneath the sample between one frame and the next, and a style
        // is a value the kernel only ever reads — so the cheap thing is also the correct
        // one.
        self.ui.style = hudStyle(self.uiFont());

        // The input the simulation saw, in the units the pointer is reported in. One
        // snapshot, two consumers, so the UI and the world cannot disagree about what the
        // user did this frame (I9).
        self.ui.begin(.{
            .keys = engine.input,
            .pointer = engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            // Text is the exception: it is a *stream*, and a snapshot cannot carry it — two
            // presses of the same key in one frame are two characters and one held key. So
            // it is collected from the frame's events instead (`noteEvent`).
            .text = self.typed[0..self.typed_len],
            .frame = engine.frame_index,
        }, .init(0, 0, width, height));
        defer self.ui.end();

        // **The overlay, in one call.** Everything this used to build by hand — the frame
        // profile, the memory counters, the log console — is `debug`'s now, and the sample
        // is a consumer of it exactly as a game in its own repository would be (ADR-0025).
        // What is left here is the sample's own panel, registered through the same
        // `addPanel` a mod uses at M7.
        //
        // The world, the renderer and the mixer are handed over because the engine owns
        // none of them; the store, the assets and the profiler are not, because it does.
        try self.overlay.describe(&self.ui, engine, .{
            .world = &self.world,
            .renderer = &self.renderer,
            .mixer = self.mixer,
        });
    }

    /// The overlay, **drawn**: one call, and the only line in the sample that knows the UI
    /// and the renderer are two different things.
    ///
    /// `ViewId.screen` because the kernel's rectangles are in screen points with the origin
    /// at the top-left, which is exactly what that view is. Nothing here converts a
    /// coordinate, and nothing here mentions a colour, a font size or a margin: those were
    /// all decided in `describeUi`, where they are style rather than drawing.
    fn hud(self: *SpriteField) !void {
        try app.drawUi(&self.ui.list, &self.renderer, self.uiFont(), .screen, .{ .solid = self.ui_solid });
    }

    /// The font, paired with the spacing it is laid out with. **One value**, so the metrics
    /// the kernel measures with and the font the walker draws with cannot be given
    /// different numbers (`ui.md` §8).
    ///
    /// Line spacing is zero because the overlay no longer draws multi-line strings: the gap
    /// between rows is the region's, which is what moving the statistics into widgets
    /// actually changed.
    fn uiFont(self: *const SpriteField) app.UiFont {
        return uiFontOf(self.font);
    }

    /// Text at the world origin, in **world** units.
    ///
    /// It scrolls and scales with the camera, because that is what world-space text is
    /// for: a sign on a wall, a name over a character. Contrast `label`, which is
    /// deliberately the other kind. On-screen statistics are a third kind again — they
    /// belong in a screen-space pass, which M2's last step is about.
    fn banner(self: *SpriteField) !void {
        if (self.banner_len == 0) return;
        try self.renderer.drawText(self.font, self.banner_buf[0..self.banner_len], .{
            .position = .init(-56, 120),
            .scale = 2,
            .line_spacing = 4,
            .tint = .srgb8(120, 200, 255, 220),
            .layer = 4,
        });
    }

    /// Counts what the last frame's text cost the glyph pages, when the panel is drawn.
    fn tallyText(self: *SpriteField) void {
        if (self.text_font_asset.isNone()) return;
        const stats = self.renderer.frameStats();
        self.text.frames += 1;
        self.text.glyphs += stats.glyphs;
        self.text.rasterized += stats.glyphs_rasterized;
        // After warm-up, a raster is a size or a glyph the run had not drawn before: the
        // swept title must not make one (`game-ui.md` §12).
        if (self.text.frames > TextPanel.warm_frames) self.text.late_rasterized += stats.glyphs_rasterized;
        self.text.dropped += stats.glyphs_dropped;
        self.text.pages = @max(self.text.pages, stats.glyph_pages_used);
    }

    /// Whether either kernel holds the keyboard: the overlay's filter box or the panel's notes.
    /// A key a field types is not a binding (`ui.Context.wantsKeyboard`).
    fn wantsKeyboard(self: *const SpriteField) bool {
        return self.ui.wantsKeyboard() or self.panel.ui.wantsKeyboard();
    }

    /// The text panel's UI (`game-ui.md` §12), described after the overlay's, so a key the
    /// overlay's filter box holds is not also typed into the notes. Its face is the panel's
    /// font at 16 points, so it measures and draws as the panel's own lines do.
    fn describeTextPanel(self: *SpriteField, engine: *app.Engine) !void {
        const p = &self.panel;
        p.has_face = false;
        if (self.text_font_asset.isNone()) return;
        if (render2d.resolveFont(&engine.assets, self.text_font_asset) == null) return;
        const info = engine.windowInfo();
        const width: f32 = if (info) |i| @floatFromInt(i.logical_size.width) else 1280;
        const height: f32 = if (info) |i| @floatFromInt(i.logical_size.height) else 720;
        const scale: f32 = if (info) |i| i.scale else 1;
        if (p.scale != 0 and p.scale != scale) p.disturbed = true;
        p.scale = scale;
        if (!self.ui.wantsKeyboard() and (self.typed_len != 0 or engine.input.wasPressed(.v))) p.disturbed = true;
        p.face = .{
            .assets = &engine.assets,
            .face = .{ .font = self.text_font_asset, .pixel_size = @intFromFloat(std.math.clamp(@round(16 * scale), 4, 256)) },
            .pixel_scale = scale,
        };
        p.has_face = true;
        // Timed when the panel first draws, which is when `render2d` makes the title's fields.
        if (!p.timed) {
            p.timed = true;
            self.timeDistanceGlyphs(engine);
        }
        var style = hudStyle(uiFontOf(self.font));
        style.font = (app.UiFont{ .face = &p.face }).metrics();
        style.text_scale = 1;
        style.line_height = 24;
        p.ui.style = style;

        // Motion by the frame's own time; a headless run's frames are a 60 Hz second each, so
        // the sweep is the same whatever the machine.
        const dt: f32 = if (platform.backend == .null) 1.0 / 60.0 else @min(0.1, engine.frameDelta().toSecondsF32());
        const overlay_keys = self.ui.wantsKeyboard();
        const keys: platform.InputSnapshot = if (overlay_keys) .{} else engine.input;
        p.ui.begin(.{
            .keys = keys,
            .pointer = engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            .text = if (overlay_keys) &.{} else self.typed[0..self.typed_len],
            .frame = engine.frame_index,
            .dt = dt,
            .paste = if (overlay_keys) "" else app.uiPaste(engine.platform, &keys, .native, p.paste),
        }, .init(0, 0, width, height));
        defer {
            p.ui.end();
            app.uiCopy(engine.platform, &p.ui);
        }

        // `[` and `]` narrow and widen the paragraphs; the arrows already pan the camera.
        if (!self.wantsKeyboard()) {
            if (engine.input.wasPressed(.left_bracket)) p.wrap = @max(TextPanel.min_wrap, p.wrap - 20);
            if (engine.input.wasPressed(.right_bracket)) p.wrap = @min(TextPanel.max_wrap, p.wrap + 20);
        }

        const root = ui.Id.root.child("text panel");
        const column: core.math.Rect = .init(width - TextPanel.max_wrap - 40, 16, TextPanel.max_wrap + 24, height - 32);
        try p.ui.beginRegion(column, .vertical, 6, root);
        defer _ = p.ui.endRegion();

        // The title: its scale swept every frame, drawn from distance glyphs at one raster.
        const sweep = root.child("title");
        const target = if (p.growing) TextPanel.title_large else TextPanel.title_small;
        const at = p.ui.animateFrom(sweep, TextPanel.title_small, target, TextPanel.sweep_seconds, .in_out_cubic);
        if (at == target) p.growing = !p.growing;
        const plain = p.ui.list.distance;
        p.ui.list.distance = true;
        p.ui.style.text_scale = at;
        p.ui.style.line_height = 24 * TextPanel.title_large;
        try ui.label(&p.ui, "Foundry");
        p.ui.style = style;
        p.ui.list.distance = plain;

        // The paragraph, in each alignment, at the width the brackets set.
        for ([_]ui.TextAlignment{ .left, .center, .right }) |alignment| {
            const size = style.font.measureIn(TextPanel.paragraph, style.text_scale, .{ .width = p.wrap, .alignment = alignment });
            const row = p.ui.region().take(size.y);
            try ui.paragraphIn(&p.ui, TextPanel.paragraph, .init(row.x, row.y, p.wrap, size.y), alignment);
        }

        // Notes: six rows with selection, the clipboard and undo.
        const notes = p.ui.region().take(ui.widget.textAreaHeight(p.ui.style, 6));
        _ = try ui.textAreaIn(&p.ui, root.child("notes"), &p.notes, &p.notes_len, notes);
        // Where the notes are, once, for a script that types into them as a person does.
        if (!p.placed) {
            p.placed = true;
            log.info("text panel: notes at ({d:.0}, {d:.0}), {d:.0} by {d:.0} points, at scale {d:.2}", .{ notes.x, notes.y, notes.w, notes.h, scale });
        }
    }

    /// One 48-px distance glyph's generation, timed for each of the title's letters
    /// (`game-ui.md` §13.2: at most 0.5 ms on the M5), as `render2d` makes one on a miss, on
    /// the panel's first frame, when it does.
    fn timeDistanceGlyphs(self: *SpriteField, engine: *app.Engine) void {
        if (self.text_font_asset.isNone()) return;
        const font = (render2d.resolveFont(&engine.assets, self.text_font_asset) orelse return).font;
        const scale = render2d.text.FaceMetrics.of(font, asset.raster.distance_size).scale;
        const rounds = 8;
        var times: [rounds * 7]i64 = undefined;
        var scratch: [rounds * 7]i64 = undefined;
        var count: usize = 0;
        var out: [256 * 256]u8 = undefined;
        for (0..rounds) |_| for ("Foundry") |c| {
            const glyph = font.glyphFor(c);
            const placement = asset.raster.placeDistance(font.glyph(glyph), scale);
            if (placement.texels() == 0 or placement.texels() > out.len) continue;
            const start = engine.os.monotonicNanos();
            asset.raster.distanceField(self.gpa, font.outline(glyph), scale, placement, out[0..placement.texels()]) catch return;
            times[count] = @intCast(engine.os.monotonicNanos() - start);
            count += 1;
        };
        if (count == 0) return;
        const summary = core.profile.summarise(times[0..count], &scratch);
        log.info("cost distance glyph (one {d}-px field generated, game-ui.md \u{a7}13.2): {d} fields, median {d:.4}ms p95 {d:.4}ms; budget 0.50ms", .{ asset.raster.distance_size, summary.count, millis(summary.median_ns), millis(summary.p95_ns) });
    }

    /// The panel's draw list, walked in its face.
    fn drawPanel(self: *SpriteField, engine: *app.Engine) !void {
        _ = engine;
        if (!self.panel.has_face) return;
        try app.drawUi(&self.panel.ui.list, &self.renderer, .{ .face = &self.panel.face }, .screen, .{ .solid = self.ui_solid, .layer = std.math.maxInt(i16) - 1 });
    }

    /// Scalable text, in screen space (`text.md` §10): one font at five sizes, pairs its
    /// kerning closes, Latin-1's accents, and a character it has no glyph for, which draws
    /// its `.notdef`.
    ///
    /// Each size is in points and rasterized at that times the window's scale, drawn at a
    /// point a display pixel over the scale, so a glyph lands one texel to one pixel on any
    /// display. The panel sits at the bottom left, under the overlay's panels.
    fn textPanel(self: *SpriteField, engine: *app.Engine, scale: f32) !void {
        if (self.text_font_asset.isNone()) return;
        const sizes = [_]f32{ 12, 16, 24, 36, 64 };
        const lines = [_][]const u8{
            "12  Sphinx of black quartz, judge my vow",
            "16  AV To Wa Yo LT -- kerned pairs",
            "24  \u{e0}\u{e9}\u{ee}\u{f5}\u{fc} \u{c6}\u{d8}\u{df} \u{bf}\u{a1} \u{a9}\u{b5}",
            "36  missing: \u{4e2d}",
            "64  AV To Wa",
        };
        try self.renderer.setView(.screen);
        const font = render2d.resolveFont(&engine.assets, self.text_font_asset) orelse return;
        var y = self.camera.viewport.h - 16;
        var i: usize = sizes.len;
        while (i > 0) {
            i -= 1;
            const pixels: u16 = @intFromFloat(std.math.clamp(@round(sizes[i] * scale), 4, 256));
            const face: render2d.Face = .{ .font = self.text_font_asset, .pixel_size = pixels };
            const options: render2d.TextOptions = .{
                .position = .zero,
                .scale = 1 / scale,
                .tint = .srgb8(236, 236, 240, 255),
                .layer = std.math.maxInt(i16) - 1,
            };
            const size = render2d.measureFace(.one(font.font), face, lines[i], options);
            y -= size.y + 4;
            var at = options;
            at.position = .init(16, @round(y));
            try self.renderer.drawFaceText(&engine.assets, face, lines[i], at);
        }
        try self.renderer.setView(.world);
    }

    /// The selected sprite's index, drawn above it at a **constant size on screen**.
    ///
    /// Dividing the scale by the zoom is the same trick the outline uses for its
    /// thickness, and for the same reason: a label that shrank to nothing when zoomed out
    /// would stop being a label. `measureText` centres it, and it runs the layout the
    /// drawing runs, so the two cannot disagree about how wide the number is.
    fn label(self: *SpriteField, entity: scene.Entity, sprite: render2d.Sprite) !void {
        var buffer: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "#{d}", .{entity.index}) catch return;

        const options: render2d.TextOptions = .{
            .position = .zero,
            .scale = 1.5 / self.camera.zoom,
            .tint = .srgb8(255, 236, 120, 255),
            .layer = std.math.maxInt(i16),
        };
        const size = render2d.measureText(self.font, text, options);

        try self.renderer.drawText(self.font, text, .{
            .position = .init(
                sprite.position.x - size.x / 2,
                sprite.position.y + sprite.size.y / 2 + size.y + 4 / self.camera.zoom,
            ),
            .scale = options.scale,
            .tint = options.tint,
            .layer = options.layer,
        });
    }

    /// Four thin quads around a sprite, so that picking is visibly working rather than
    /// only logged.
    fn outline(self: *SpriteField, sprite: render2d.Sprite) !void {
        // Two points wide on screen whatever the zoom: a fixed world thickness is
        // invisible when zoomed out and a slab when zoomed in.
        const thickness = 2 / self.camera.zoom;
        const half_w = sprite.size.x / 2;
        const half_h = sprite.size.y / 2;
        const c = @cos(sprite.rotation);
        const s = @sin(sprite.rotation);

        const edges = [4]struct { offset: core.math.Vec2, size: core.math.Vec2 }{
            .{ .offset = .init(0, half_h), .size = .init(sprite.size.x + thickness, thickness) },
            .{ .offset = .init(0, -half_h), .size = .init(sprite.size.x + thickness, thickness) },
            .{ .offset = .init(-half_w, 0), .size = .init(thickness, sprite.size.y + thickness) },
            .{ .offset = .init(half_w, 0), .size = .init(thickness, sprite.size.y + thickness) },
        };

        const blank = self.renderer.blankRegion();
        for (edges) |edge| {
            try self.renderer.drawSprite(.{
                .texture = blank.texture,
                .uv = blank.uv,
                // The offset turns with the sprite, so the box stays around it rather
                // than beside it.
                .position = .init(
                    sprite.position.x + (edge.offset.x * c - edge.offset.y * s),
                    sprite.position.y + (edge.offset.x * s + edge.offset.y * c),
                ),
                .size = edge.size,
                .rotation = sprite.rotation,
                .tint = .srgb8(255, 236, 120, 255),
                // Above everything, including the additive layer.
                .layer = std.math.maxInt(i16),
            });
        }
    }
};

/// A `render2d` font paired with the spacing the overlay lays it out with.
///
/// The **only** sanctioned way to build the kernel's metrics is `app.UiFont.metrics`, and
/// this is the sample's single producer of one, so there is one place where the overlay's
/// text arithmetic is decided. `engine/tests/ui_text.zig` is what stops the two sides of
/// that conversion drifting apart.
fn uiFontOf(font: render2d.BitmapFont) app.UiFont {
    return .{ .bitmap = .{ .font = font } };
}

/// What the debug overlay looks like.
///
/// **All of it is data the sample owns.** The kernel contains no colour, no metric and no
/// string of its own (ADR-0024), which is what lets a game hand it a theme built from
/// content later without any of this changing shape. A debug overlay's theme being written
/// here, in the game, is that rule working rather than an exception to it.
fn hudStyle(font: app.UiFont) ui.Style {
    return .{
        .font = font.metrics(),
        .text_scale = 2,
        .line_height = 22,
        .padding = .init(8, 6),
        .spacing = 4,
        .separator_thickness = 1,

        .text = uiColor(190, 235, 255, 255),
        .text_dim = uiColor(120, 150, 170, 255),
        .surface = uiColor(0, 0, 0, 150),
        .control = uiColor(30, 40, 55, 220),
        .control_hot = uiColor(50, 70, 95, 235),
        .control_active = uiColor(80, 110, 145, 255),
        .accent = uiColor(120, 200, 255, 255),
    };
}

/// sRGB in, linear out — **above the seam, which is where the conversion belongs**.
///
/// `ui.Color` deliberately has no `srgb8` of its own: duplicating the transfer function
/// below the renderer would be a second implementation that can silently disagree with it
/// (`ui/style.zig`). So the kernel takes linear light, and whoever writes a style in the
/// numbers a colour picker produces converts here, with the renderer's own function.
fn uiColor(r: u8, g: u8, b: u8, a: u8) ui.Color {
    const c = render2d.Color.srgb8(r, g, b, a);
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
}

/// The background, which drifts slowly so that a frozen frame is obvious at a glance.
///
/// Linear values, because the surface is an `_srgb` format and the GPU encodes on write.
/// A clear colour written in sRGB numbers is the same mistake as a tint written in them.
fn clearColor(engine: *app.Engine) [4]f32 {
    const seconds = @as(f32, @floatFromInt(engine.elapsed().toMillis())) / 1000.0;
    const t = 0.5 + 0.5 * @sin(seconds * 0.25);
    return .{ 0.012 + 0.010 * t, 0.016 + 0.012 * t, 0.030 + 0.018 * t, 1.0 };
}

/// How many sprites to draw. Overridable, because "thousands at a stable frame rate" is
/// M2's exit criterion and a number you cannot change is a number you cannot test.
/// How many sprites to draw: what the content says, unless the environment overrides it.
///
/// Content is the answer and the variable is the override, not the other way round. The
/// variable stays because a scripted run wants to vary the load without editing content,
/// which is the same reason `FOUNDRY_SANDBOX_RESIZE_EVERY` exists.
fn spriteCount(engine: *app.Engine, from_content: u32) u32 {
    const text = engine.os.envVar("FOUNDRY_SANDBOX_SPRITES") orelse return from_content;
    return std.fmt.parseInt(u32, text, 10) catch |err| {
        log.warn("FOUNDRY_SANDBOX_SPRITES='{s}' is not a count ({t}); using {d}", .{ text, err, from_content });
        return from_content;
    };
}

const size_cycle = [_]platform.Size{
    .{ .width = 1280, .height = 720 },
    .{ .width = 900, .height = 900 },
    .{ .width = 1400, .height = 500 },
    .{ .width = 640, .height = 480 },
};

/// Asks for a new window size, and carries on if the answer is no.
///
/// A window manager may decline — a tiling compositor will — and a size read from a config
/// file may be nonsense. Neither is a programmer error, so both are reported at `warn` and
/// the frame continues (`CLAUDE.md` §7).
fn requestResize(engine: *app.Engine, size: platform.Size) void {
    engine.setWindowSize(size) catch |err| {
        log.warn("resize to {d}x{d} refused: {t}", .{ size.width, size.height, err });
        return;
    };
    log.info("requested {d}x{d}; watch for the resized event", .{ size.width, size.height });
}

/// A "do this every N frames" knob, or null when it is unset or zero.
///
/// Same rationale as `FOUNDRY_SANDBOX_FRAMES`, and read the same way: a windowed run that
/// cannot be scripted can only be checked by a person remembering to check it, and the
/// resize path is precisely the one that went unverified for two sessions because of that.
/// `FOUNDRY_SANDBOX_RESIZE_EVERY` drives the resize cycle; `FOUNDRY_SANDBOX_PICK_EVERY`
/// picks at the window centre, taking exactly the path a click takes;
/// `FOUNDRY_SANDBOX_WALK` gives the player a leg length in **ticks** and walks it in a
/// square, which is how a headless run collides with anything at all.
fn everyFrames(engine: *app.Engine, name: []const u8) ?u64 {
    const raw = engine.os.envVar(name) orelse return null;
    const n = std.fmt.parseInt(u64, std.mem.trim(u8, raw, " "), 10) catch {
        log.warn("{s}='{s}' is not a number; ignoring", .{ name, raw });
        return null;
    };
    return if (n == 0) null else n;
}

/// How many frames to run before stopping, or null to run until asked to quit.
///
/// Reads `FOUNDRY_SANDBOX_FRAMES` through the engine's own environment plumbing rather
/// than from the air — which is both the rule (I9) and a demonstration of it.
fn frameLimit(engine: *app.Engine, headless: bool) ?u64 {
    if (engine.os.envVar("FOUNDRY_SANDBOX_FRAMES")) |raw| {
        if (std.fmt.parseInt(u64, std.mem.trim(u8, raw, " "), 10)) |n| {
            return n;
        } else |_| {
            // Bad external input: reported and ignored, never asserted on.
            log.warn("FOUNDRY_SANDBOX_FRAMES='{s}' is not a number; ignoring", .{raw});
        }
    }
    return if (headless) default_headless_frames else null;
}

/// Logs where the last frame went, one line, alongside the batcher's numbers.
///
/// The panel shows the same thing and is the point of the profiler; this is here because a
/// log line survives a run nobody was watching, and because the first check that a profile
/// is *plausible* is reading one — a `render.acquire` that is not most of a vsynced frame
/// would mean the spans are in the wrong places.
fn reportProfile(engine: *app.Engine) void {
    const recorder = engine.profiler() orelse return;
    const frame = recorder.latest() orelse return;

    var line: [512]u8 = undefined;
    var at: usize = 0;
    for (frame.spans) |s| {
        const written = std.fmt.bufPrint(line[at..], "{s}{s} {d:.2}", .{
            if (at == 0) "" else "  ",
            recorder.nameOf(s.name),
            @as(f32, @floatFromInt(s.durationNs())) / @as(f32, @floatFromInt(core.time.ns_per_ms)),
        }) catch break;
        at += written.len;
    }
    log.debug("frame {d} spent {d:.2}ms: {s}", .{
        frame.index,
        @as(f32, @floatFromInt(frame.total_ns)) / @as(f32, @floatFromInt(core.time.ns_per_ms)),
        line[0..at],
    });
}

/// Logs what happened, which is the whole of M0's "responds to input".
fn report(ev: platform.Event) void {
    switch (ev) {
        .quit_requested => log.info("quit requested", .{}),
        .window_closed => log.info("window closed", .{}),
        .window_resized => |e| log.info("resized: {d}x{d} points, {d}x{d} pixels, scale {d:.2}", .{
            e.logical_size.width, e.logical_size.height,
            e.pixel_size.width,   e.pixel_size.height,
            e.scale,
        }),
        .window_focus_gained => log.debug("focus gained", .{}),
        .window_focus_lost => log.debug("focus lost", .{}),

        // Keys are physical positions: `.q` is the top-left letter key whatever the
        // layout prints on it. Characters come from `text_input` instead.
        .key_down => |e| if (!e.repeat) log.info("key down: {s}{s}", .{ e.key.name(), modifierSuffix(e.modifiers) }),
        .key_up => |e| log.debug("key up: {s}", .{e.key.name()}),
        .text_input => |e| log.info("text: '{s}'", .{e.text()}),

        .mouse_button_down => |e| log.info("mouse down: {s} at ({d:.0}, {d:.0})", .{
            e.button.name(), e.position.x, e.position.y,
        }),
        .mouse_button_up => |e| log.debug("mouse up: {s}", .{e.button.name()}),
        .mouse_wheel => |e| log.info("wheel: ({d:.2}, {d:.2})", .{ e.delta.x, e.delta.y }),
        // Every frame it moves, so it stays at trace.
        .mouse_moved => |e| log.trace("mouse at ({d:.0}, {d:.0})", .{ e.position.x, e.position.y }),

        // Pads by slot: buttons by position, so `south` is the same place on every pad.
        .gamepad_added => |e| log.info("gamepad {d} connected: {t}", .{ e.pad.index, e.kind }),
        .gamepad_removed => |e| log.info("gamepad {d} disconnected", .{e.pad.index}),
        .gamepad_button_down => |e| log.info("gamepad {d} down: {s}", .{ e.pad.index, e.button.name() }),
        .gamepad_button_up => |e| log.debug("gamepad {d} up: {s}", .{ e.pad.index, e.button.name() }),
        // Every frame a stick moves, so it stays at trace.
        .gamepad_axis => |e| log.trace("gamepad {d} {s}: {d:.3}", .{ e.pad.index, e.axis.name(), e.value }),

        // Outputs by count, never by name: a name is often a person's (`input.md` §5).
        .audio_outputs_changed => log.info("audio outputs changed", .{}),
        .audio_output_lost => log.info("audio output lost; following the default", .{}),
        // The engine reads them again itself (`app.Engine.setLocale`).
        .locales_changed => log.info("preferred languages changed", .{}),
    }
}

fn modifierSuffix(mods: platform.Modifiers) []const u8 {
    if (mods.eql(.none)) return "";
    if (mods.super) return " +super";
    if (mods.ctrl) return " +ctrl";
    if (mods.alt) return " +alt";
    if (mods.shift) return " +shift";
    return "";
}

/// How a failure that ended the run is described: before the frame loop it stopped the program
/// starting, and inside it, it stopped a program that was running.
fn stoppedAt(session: *const app.diagnostics.Session) []const u8 {
    return switch (session.stage) {
        .start, .discovery, .startup => "could not start",
        .running, .shutdown => "stopped",
    };
}

/// `FOUNDRY_SANDBOX_FRAME_FAULT=<frame>:<outcome>` fails that frame's image acquisition on the
/// validation backend, so each outcome a real device reports can be watched end to end: a
/// skipped frame for `surface_unavailable`, and a failed session for `surface_lost` or
/// `device_lost`. Metal cannot be told to fail, so there it is refused with a warning.
const FrameFault = struct {
    frame: u64,
    outcome: Outcome,

    const Outcome = enum { surface_unavailable, surface_lost, device_lost };
};

fn frameFault(engine: *app.Engine) ?FrameFault {
    const raw = engine.os.envVar("FOUNDRY_SANDBOX_FRAME_FAULT") orelse return null;
    const text = std.mem.trim(u8, raw, " ");
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return badFrameFault(raw);
    const frame = std.fmt.parseInt(u64, text[0..colon], 10) catch return badFrameFault(raw);
    const outcome = std.meta.stringToEnum(FrameFault.Outcome, text[colon + 1 ..]) orelse return badFrameFault(raw);
    if (rhi.backend != .null) {
        log.warn("FOUNDRY_SANDBOX_FRAME_FAULT needs the validation backend; ignoring", .{});
        return null;
    }
    return .{ .frame = frame, .outcome = outcome };
}

fn badFrameFault(raw: []const u8) ?FrameFault {
    log.warn("FOUNDRY_SANDBOX_FRAME_FAULT='{s}' is not <frame>:<surface_unavailable|surface_lost|device_lost>; ignoring", .{raw});
    return null;
}

/// Arms the fault on the frame it names, as the device's next acquisition.
fn armFrameFault(engine: *app.Engine, fault: ?FrameFault) void {
    const f = fault orelse return;
    if (engine.frame_index != f.frame) return;
    if (rhi.backend == .null) {
        engine.gpu.faults.begin_frame = switch (f.outcome) {
            .surface_unavailable => error.SurfaceUnavailable,
            .surface_lost => error.SurfaceLost,
            .device_lost => error.DeviceLost,
        };
    }
}

// -- tests -------------------------------------------------------------------------------

test {
    // The connected host's command line, credential file and plan parsers.
    _ = network;
}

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
        try std.testing.expectEqual(@as(f32, 0.5), prefs.volume.value);
        try std.testing.expect(prefs.volume.isUser());
        // The window was never resized under version 1, and still has no preference.
        try std.testing.expect(!prefs.width.isUser() and !prefs.height.isUser());
        var mods = try app.ModSet.init(gpa, os, &.{}, .{ .required = &.{} }, &diags);
        defer mods.deinit();
        try prefs.attachProfiles(gpa, os, &mods);
        try std.testing.expectEqual(@as(?u32, 1), prefs.profile);
        try std.testing.expectEqual(@as(usize, 1), mods.pending().len);
        try std.testing.expectEqualStrings("wisp:content", mods.spelling(mods.pending()[0]).?);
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
        try std.testing.expectEqual(@as(f32, 0.5), prefs.volume.value);
        try std.testing.expect(prefs.volume.isUser());
        // The window was never resized under version 1, and still has no preference.
        try std.testing.expect(!prefs.width.isUser() and !prefs.height.isUser());
        var mods = try app.ModSet.init(gpa, os, &.{}, .{ .required = &.{} }, &diags);
        defer mods.deinit();
        try prefs.attachProfiles(gpa, os, &mods);
        try std.testing.expectEqual(@as(usize, 1), mods.profileList().len);
        try std.testing.expectEqual(@as(usize, 1), mods.pending().len);
        try std.testing.expectEqualStrings("wisp:content", mods.spelling(mods.pending()[0]).?);
    }
}
