//! The belfry's host: everything between the engine and the game (`docs/design/second3d.md` §§3.3, 6, 7).
//!
//! **One frame, in this order:** content and words that changed are followed; the menus are described,
//! and answer with a `Command`; the command is carried out, or owed to the next tick; the ticks run,
//! each on one `Intent`; saves go out; the frame is drawn, between the last two ticks; sounds are placed;
//! and the controls and the pointer follow the phase, last, so that a press that changed it is not also
//! the first press of what it changed to.
//!
//! What is only shown or heard is `atmosphere.zig`'s, which is given copies and is read by nothing a tick
//! does: a run without it is the same run.
//!
//! **Mods' code comes last** (ADR-0114). The world has nobody in it until each question the start raised
//! has its answer: then `ModHost.open` runs what was allowed, and only then does the game begin (`begin`).
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const build_options = @import("build_options");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const render2d = @import("render2d");
const render3d = @import("render3d");
const scene = @import("scene");
const ui = @import("ui");
const atmosphere = @import("atmosphere.zig");
const camera_mod = @import("camera.zig");
const cast_mod = @import("cast.zig");
const controls = @import("controls.zig");
const game_mod = @import("game.zig");
const level_mod = @import("level.zig");
const ModHost = @import("mod_host.zig").ModHost;
const menus_mod = @import("menus.zig");
const packages_mod = @import("packages.zig");
const pad_script = @import("pad_script.zig");
const prefs_mod = @import("prefs.zig");
const save_screen = @import("save_screen.zig");
const screens_mod = @import("screens.zig");
const scripted = @import("scripted.zig");
const state = @import("state.zig");
const text_mod = @import("text.zig");
const tower_play = @import("testdata/tower_play.zig");
const Costs = @import("timing.zig").Costs;
const Meter = @import("timing.zig").Meter;
const Intent = @import("intent.zig").Intent;
const Navigation = @import("navigation.zig").Navigation;
const Outputs = @import("outputs.zig").Outputs;
const Parade = @import("parade.zig").Parade;
const Play = @import("play.zig").Play;
const game_records = @import("game_records.zig");
const Settings = @import("settings.zig").Settings;
const Game = game_mod.Game;

const Allocator = std.mem.Allocator;
const Vec2 = core.math.Vec2;
const log = core.log.scoped(.belfry);

const app_name = "foundry-belfry";

pub const Options = struct {
    sample_count: u32 = 4,
    shadows: bool = true,
    pub fn parse(self: *Options, arg: []const u8) bool {
        if (std.mem.eql(u8, arg, "--msaa=1")) self.sample_count = 1 else if (std.mem.eql(u8, arg, "--msaa=4")) self.sample_count = 4 else if (std.mem.eql(u8, arg, "--shadows=on")) self.shadows = true else if (std.mem.eql(u8, arg, "--shadows=off")) self.shadows = false else return false;
        return true;
    }
};

/// `FOUNDRY_BELFRY_PLAY`. The first two go through the screens by a virtual pad; the rest play the tower
/// to an ending from its script, beside a twin that is given the same inputs and must be the same game.
/// The `mods_` five are one player's five evenings, in this order and in one directory
/// (`scripts/m50/play_mods.py`): they choose three mods, play and save with them, turn them off, open
/// the save without them, and get them back.
const Script = enum {
    menus,
    saves,
    /// Loads slot 1, and before a tick runs saves it again, which must give the bytes it loaded: a save
    /// from another system (`second3d.md` §14.2).
    carried,
    win,
    caught,
    drowned,
    mods_choose,
    mods_play,
    mods_leave,
    mods_return,
    mods_back,

    fn byPad(self: Script) bool {
        return self.pad() != null;
    }
    fn pad(self: Script) ?[]const pad_script.Step {
        return switch (self) {
            .menus => &pad_script.menus_script,
            .saves => &pad_script.saves_script,
            .carried => &pad_script.carried_script,
            .mods_choose => &pad_script.mods_choose,
            .mods_play => &pad_script.mods_play,
            .mods_leave => &pad_script.mods_leave,
            .mods_return => &pad_script.mods_return,
            .mods_back => &pad_script.mods_back,
            .win, .caught, .drowned => null,
        };
    }
    fn steps(self: Script) *const scripted.Script {
        return switch (self) {
            .win => &tower_play.won,
            .caught => &tower_play.caught,
            .drowned => &tower_play.drowned,
            else => unreachable,
        };
    }
};

pub fn run(gpa: Allocator, env: []const platform.os.EnvVar, options: Options) !void {
    const headless = platform.backend == .null;
    var os = try platform.os.Os.init(gpa, .{ .env = env, .app_name = app_name });
    defer os.deinit();
    const frame_budget = try number(u64, os, "FOUNDRY_BELFRY_FRAMES");
    if (frame_budget == 0) return error.InvalidNumber;
    const workers = try number(u16, os, "FOUNDRY_BELFRY_WORKERS");
    const save_dir = os.envVar("FOUNDRY_BELFRY_SAVE_DIR");
    const script: ?Script = if (os.envVar("FOUNDRY_BELFRY_PLAY")) |name| std.meta.stringToEnum(Script, name) orelse {
        log.err("FOUNDRY_BELFRY_PLAY='{s}' is no script; see main.zig", .{name});
        return error.InvalidPlayScript;
    } else null;
    if (script) |s| if (s.byPad() and save_dir == null) {
        // It saves over a slot and rebinds a button, and must not do either to a person's.
        log.err("FOUNDRY_BELFRY_PLAY={t} writes saves: name a folder for them in FOUNDRY_BELFRY_SAVE_DIR", .{s});
        return error.InvalidPlayScript;
    };
    // Headless, or a script, with no directory named keeps nothing, and sees none of the player's mods.
    const user_dir: ?[]u8 = if (save_dir) |dir| try gpa.dupe(u8, dir) else if (headless or script != null) null else os.userDataDirAlloc(gpa) catch |err| blk: {
        if (err == error.OutOfMemory) return err;
        log.warn("no user data directory ({t}); mods and saves are unavailable", .{err});
        break :blk null;
    };
    defer if (user_dir) |dir| gpa.free(dir);
    // A run nobody is watching leaves the player's files as it found them.
    const persist = user_dir != null and (save_dir != null or frame_budget == null);

    var prefs: prefs_mod.Preferences = if (user_dir) |dir| .{ .file = try prefs_mod.Preferences.openIn(gpa, os, dir, persist) } else .{};
    defer prefs.deinit(gpa);
    prefs.readStart();
    prefs.readLocale();

    // -- content, and what is asked before any of its code runs --
    const content_dir = try packages_mod.contentDir(gpa, os, build_options.bundle_layout);
    defer gpa.free(content_dir);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    const mods_dir = if (user_dir) |dir| try platform.os.joinPath(gpa, &.{ dir, "mods" }) else null;
    defer if (mods_dir) |dir| gpa.free(dir);
    // Installed package zero uses the ordinary discovery and resolution (I3).
    const roots = [_]app.mods.Root{ .{ .dir = content_dir, .origin = .installed }, .{ .dir = mods_dir orelse "", .origin = .user } };
    var mods = try app.ModSet.init(gpa, os, roots[0..if (mods_dir != null) @as(usize, 2) else 1], .{
        .required = &.{ try data.contentId("foundry:core"), try data.contentId("belfry:content") },
    }, &diags);
    defer mods.deinit();
    // With nowhere to keep profiles there are no mods to choose, and the belfry plays without.
    // An ending's script was made for the belfry as it is, and has none either.
    const chooses_mods = if (user_dir) |dir| attached: {
        if (script) |s| if (!s.byPad()) break :attached false;
        const store = app.profiles.Store.open(gpa, os, dir, persist) catch |err| {
            if (err == error.OutOfMemory) return err;
            log.warn("mods: no profiles ({t})", .{err});
            break :attached false;
        };
        try mods.attachProfiles(store, prefs.active_profile, .{ .name = "Default" });
        break :attached true;
    } else false;
    _ = try mods.start(&.{}, &diags);
    for (diags.items.items) |d| log.warn("content: {s}", .{d.message});
    const content_packages = try mods.contentPackages(gpa);
    defer gpa.free(content_packages);

    var engine = try app.Engine.init(gpa, .{
        .env = env,
        .app_name = app_name,
        .log_level = .info,
        .headless = headless,
        .workers = workers,
        .tick_rate_hz = 60,
        .profiler = true,
        .window = .{ .title = "belfry", .logical_width = 1280, .logical_height = 720, .surface = app.window_surface },
        .content_dir = content_dir,
        .content = content_packages,
        // The engine keeps bindings in the player's own directory, whatever SAVE_DIR says.
        .input = .{ .persist_bindings = frame_budget == null and script == null and save_dir == null },
        .locale = prefs.localeTag(),
    });
    defer engine.deinit();
    var settings = Settings.read(&engine.store) catch |err| {
        log.err("belfry:config.main is missing or invalid; the belfry cannot start", .{});
        return err;
    };
    prefs.resolve(&engine.store);
    try engine.setWindowTitle(settings.config.title);
    if (!headless) engine.setWindowSize(.{ .width = prefs.width.value, .height = prefs.height.value }) catch |err| {
        log.info("the window manager kept its own size ({t})", .{err});
    };
    const packages = try engine.packageSet(gpa);
    defer gpa.free(packages);

    // -- the renderers --
    var renderer = try render3d.Renderer.init(gpa, engine.gpu, .{
        .jobs = engine.jobs(),
        .sample_count = options.sample_count,
        .shadow_size = if (options.shadows) 2048 else 0,
        // The lamp room's glass is nearly clear, and its coloured shadows cost the M5 one frame in ten.
        .shadow_translucent = false,
    });
    defer renderer.deinit();
    var overlay = try render2d.Renderer.init(gpa, engine.gpu, .{ .jobs = engine.jobs() });
    defer overlay.deinit();
    try engine.assets.registerLoader(gpa, render2d.textureLoader(&overlay));
    defer _ = engine.assets.unregisterLoader(gpa, asset.schemas.texture.id);
    try engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
    try engine.assets.registerLoader(gpa, asset.skeletonLoader());
    try engine.assets.registerLoader(gpa, asset.animationLoader());
    var content = render3d.Content.init(gpa, &renderer, &engine.assets, .default);
    defer content.deinit();
    var panels = try screens_mod.Panels.init(gpa, engine);
    defer panels.deinit(engine);
    panels.open = os.envVar("FOUNDRY_BELFRY_OVERLAY") != null;
    var screens = screens_mod.Screens.init(gpa, &overlay);
    defer screens.deinit(engine);

    // -- the tower and the game --
    var level = level_mod.Level.init(&content, &engine.store, &settings) catch |err| {
        log.err("the level {f} did not load", .{settings.config.level});
        return err;
    };
    defer level.deinit(&content);
    var look = level_mod.Look.init(&content, &settings);
    defer look.deinit(&content);
    // Proofs: a run with none of it must be the same run, and one on a person's desk makes no noise.
    const bare = os.envVar("FOUNDRY_BELFRY_BARE") != null;
    var air: ?atmosphere.Atmosphere = if (bare) null else try .init(gpa, engine, &renderer, &content, &level);
    defer if (air) |*a| a.deinit(gpa, engine);
    var rigs = asset.Rigs.init(gpa, &engine.assets);
    defer rigs.deinit();
    var navigation = Navigation.init(gpa);
    defer navigation.deinit(engine.tasks());
    const dt = engine.step_delta.toSecondsF32();
    const play = try gpa.create(Play);
    defer gpa.destroy(play);
    try play.init(gpa, &engine.schemas, &rigs);
    defer play.deinit(&engine.assets);
    play.game.meshes = &navigation.meshes;
    var mods_ui = screens.kernel();
    defer mods_ui.deinit();
    // Components are registered while the world is empty: content's here, and a library's own in `open`.
    const mod_host = try gpa.create(ModHost);
    defer gpa.destroy(mod_host);
    try mod_host.init(gpa, .{
        .engine = engine,
        .world = &play.game.world,
        .collision = &play.game.collision,
        .collision_allocator = gpa,
        .content = &content,
        .renderer = &overlay,
        .ui = &mods_ui,
        .mixer = if (air) |*a| a.mixer else null,
        .music = if (air) |*a| (if (a.music.music) |*m| m else null) else null,
        .particles = if (air) |*a| &a.effects.particles else null,
        .rigs = &rigs,
        .animator_events = &play.fired,
    });
    defer mod_host.deinit();
    var cast: cast_mod.Cast = .{};
    defer cast.deinit(&content);

    // -- the screens and the saves --
    var slots: ?app.Slots = if (user_dir) |dir| app.Slots.init(engine.taskAllocator(), os, dir, .{ .tasks = engine.tasks(), .persist = persist }) catch |err| blk: {
        if (err == error.OutOfMemory) return err;
        log.warn("saves are unavailable ({t})", .{err});
        break :blk null;
    } else null;
    defer if (slots) |*s| s.deinit();
    var saver = save_screen.Saver.init(gpa);
    defer saver.deinit();
    var menus = menus_mod.Menus.init(gpa);
    defer menus.deinit(save_screen.Textures.of(&overlay));
    menus.options = prefs.options();
    var outputs: Outputs = .{};
    outputs.setWanted(prefs.output());
    outputs.refresh(engine.platform, if (air) |*a| a.mixer else null);

    // Proofs. A pad stays where it is attached; a twin is given each tick's input again.
    var pad: pad_script.Pad = .{};
    defer pad.detach(engine);
    var hand: ?pad_script.Script = null;
    var driver: ?scripted.Driver = null;
    var twin: ?Game = null;
    defer if (twin) |*g| g.deinit(&engine.assets);
    if (script) |s| if (s.byPad()) {
        hand = .{ .steps = s.pad().? };
        try pad.attach(engine);
        if (!headless and os.envVar(pad_script.allow_background) == null) log.warn("the pad is heard only while the window has the focus: set {s}=1 for a run nobody clicks", .{pad_script.allow_background});
    } else {
        driver = .init(s.steps());
        twin = try .init(gpa, &engine.schemas);
        twin.?.meshes = &navigation.meshes;
    };

    var parade: ?Parade = null;
    defer if (parade) |*p| p.deinit(&content, &rigs);
    if (try number(u32, os, "FOUNDRY_BELFRY_CLIPS")) |ticks| {
        if (ticks == 0) return error.InvalidNumber;
        parade = try .init(&content, &rigs, @as(f32, @floatFromInt(ticks)) * dt);
    }

    const costs = try gpa.create(Costs);
    defer gpa.destroy(costs);
    costs.* = .{};

    var host: Host = .{
        .gpa = gpa,
        .engine = engine,
        .prefs = &prefs,
        .mods = if (chooses_mods) &mods else null,
        .set = &mods,
        .mod_host = mod_host,
        .mods_ui = &mods_ui,
        .mods_dir = mods_dir orelse "",
        .packages = packages,
        .settings = &settings,
        .renderer = &renderer,
        .overlay = &overlay,
        .content = &content,
        .screens = &screens,
        .panels = &panels,
        .level = &level,
        .look = &look,
        .air = if (air) |*a| a else null,
        .muted = os.envVar("FOUNDRY_BELFRY_MUTE") != null,
        .rigs = &rigs,
        .navigation = &navigation,
        .play = play,
        .cast = &cast,
        .slots = if (slots) |*s| s else null,
        .saver = &saver,
        .menus = &menus,
        .outputs = &outputs,
        .parade = if (parade) |*p| p else null,
        .pad = &pad,
        .hand = if (hand) |*h| h else null,
        .compares = script == .carried,
        .driver = if (driver) |*d| d else null,
        .twin = if (twin) |*t| t else null,
        .arena = .init(gpa),
        .arena_of_script = .init(gpa),
        .dt = dt,
        .content_generation = engine.contentGeneration(),
        .feel = .read(&engine.store),
        .orbit = if (parade != null) Parade.orbit() else .{},
    };
    defer host.arena.deinit();
    defer host.arena_of_script.deinit();
    host.window_sizes = try prefs_mod.windowSizes(host.arena.allocator(), &engine.store);
    host.setVolumes();
    // The first picture is where its targets and its pipeline are made, which costs several times a later one's: it
    // is taken here, of the first frame, and thrown away, so that no save pays for it.
    if (slots != null) host.warming = if (renderer.requestCapture(save_picture)) |_| true else |_| false;
    // Nothing of a mod's runs until every question has an answer.
    if (host.mods) |set| host.asking = try menus.startQuestions(set);
    if (!host.asking) try host.begin();
    _ = controls.syncContexts(&engine.actions, false);

    // Headless with neither a budget nor a script would run for ever.
    const limit: ?u64 = frame_budget orelse if (headless and script == null) @as(u64, 120) else null;
    if (headless) engine.platform.setClockStep(engine.step_delta);
    const uneven = try number(u64, os, "FOUNDRY_BELFRY_UNEVEN");
    var meter: Meter = .{ .os = engine.os };
    if (!headless) play.game.meter = &meter;
    var pace_next: u64 = 0;
    while (!engine.shouldQuit()) {
        // Frames of no tick, one or several, as a busy computer's are, and the same for the same number.
        if (headless) if (uneven) |seed| {
            const halves: i64 = ([_]i64{ 0, 0, 1, 2, 2, 3, 6, 12 })[@intCast(std.hash.int(seed +% engine.frame_index *% 0x9E3779B97F4A7C15) % 8)];
            engine.platform.setClockStep(.{ .ns = @divTrunc(engine.step_delta.ns * halves, 2) });
        };
        const started = if (!headless) engine.os.monotonicNanos() else 0;
        const drew = try host.frame();
        if (engine.profiler()) |recorder| costs.add(recorder);
        if (play.game.meter) |m| costs.take(m);
        if (!drew) {
            host.skipped += 1;
            engine.os.sleep(engine.step_delta);
            pace_next = 0;
        } else if (!headless) {
            const budget: u64 = @intCast(engine.step_delta.ns);
            pace_next = if (pace_next == 0) started + budget else pace_next + budget;
            const now = engine.os.monotonicNanos();
            if (now < pace_next) engine.os.sleep(.fromNanos(@intCast(pace_next - now))) else if (now - pace_next > 250 * core.time.ns_per_ms) pace_next = now;
        }
        if (limit) |n| if (engine.frame_index >= n) break;
        if (host.scriptOver()) break;
    }
    // A save the player asked for is written before anything goes.
    if (host.slots) |s| saver.finish(s);
    prefs.flush(gpa);

    costs.report();
    if (parade) |*p| p.report(&rigs);
    const stats = renderer.frameStats();
    log.info("stopped after {d} frames ({d} skipped), {d} ticks; {d} draws, {d} lights, {d} casting locally into {d} tiles, {d} dropped", .{
        engine.frame_index, host.skipped, engine.stepper.tick, stats.draws, stats.lights, stats.shadow_local_lights, stats.shadow_tiles, stats.shadow_lights_dropped,
    });
    const ev = look.ev_range orelse .{ 0, 0 };
    log.info("look: {d} frames drew the sky; EV100 {d:.2} to {d:.2}", .{ look.sky_frames, ev[0], ev[1] });
    if (air) |*a| a.report();
    if (script) |s| try host.verdict(s);
}

const save_picture: render3d.Extent2D = .{ .width = save_screen.picture_width, .height = save_screen.picture_height };

/// What `run` made, for the frames. Borrowed, but for what a frame keeps to itself.
const Host = struct {
    gpa: Allocator,
    engine: *app.Engine,
    prefs: *prefs_mod.Preferences,
    /// What the player may choose from, or null where nothing would be kept.
    mods: ?*app.ModSet,
    /// What this run started with, either way.
    set: *app.ModSet,
    mod_host: *ModHost,
    /// Mods' own screen, under the belfry's.
    mods_ui: *ui.Context,
    /// The ticks mods' systems have run, which is what those are numbered by.
    mod_ticks: u64 = 0,
    mods_dir: []const u8,
    packages: []const save_screen.Package,
    settings: *Settings,
    renderer: *render3d.Renderer,
    overlay: *render2d.Renderer,
    content: *render3d.Content,
    screens: *screens_mod.Screens,
    panels: *screens_mod.Panels,
    level: *level_mod.Level,
    look: *level_mod.Look,
    air: ?*atmosphere.Atmosphere,
    muted: bool,
    rigs: *asset.Rigs,
    navigation: *Navigation,
    play: *Play,
    cast: *cast_mod.Cast,
    slots: ?*app.Slots,
    saver: *save_screen.Saver,
    menus: *menus_mod.Menus,
    outputs: *Outputs,
    parade: ?*Parade,

    pad: *pad_script.Pad,
    hand: ?*pad_script.Script,
    /// A load is saved again at once, and `same_bytes` says how that went.
    compares: bool = false,
    same_bytes: bool = false,
    driver: ?*scripted.Driver,
    twin: ?*Game,
    /// The first tick at which the twin was another game.
    parted_at: ?u64 = null,
    twin_ticks: u64 = 0,

    /// For what lasts as long as the run.
    arena: std.heap.ArenaAllocator,
    arena_of_script: std.heap.ArenaAllocator,
    /// One tick, in seconds.
    dt: f32,
    content_generation: u64,
    feel: controls.Feel,
    window_sizes: []const platform.Size = &.{},
    guard: controls.Guard = .{},
    device: controls.LastDevice = .{},
    camera: camera_mod.Camera = .{},
    cuts: u32 = 0,
    heard_cuts: u32 = 0,
    /// The last frame's camera, for the ears.
    looking: core.math.Quat = .identity,
    orbit: level_mod.Orbit,
    typed: [16]platform.event.TextInput = undefined,
    typed_len: usize = 0,
    last_ns: u64 = 0,
    /// The last frame's whole length, and the buffers of music that have run short so far.
    gap_ns: u64 = 0,
    short: u32 = 0,
    /// The picture nobody asked for is on its way.
    warming: bool = false,

    asking: bool = false,
    /// The questions are answered, and there is a game.
    begun: bool = false,
    /// A menu's choice, for exactly one tick.
    owed: @import("intent.zig").Action = .none,
    /// A save read and waiting for the first navigation mesh.
    loading: ?app.saves.Slot = null,
    autosave: bool = false,
    was: state.Phase = .title,

    skipped: u64 = 0,
    events_dropped: u64 = 0,
    unbound: u32 = 0,
    cut_words: u32 = 0,
    quit_by_menu: bool = false,

    /// Whether it was drawn.
    fn frame(self: *Host) !bool {
        const engine = self.engine;
        const play = self.play;
        if (self.hand) |hand| try hand.frame(engine, self.pad, .{
            .ctx = &self.screens.ctx,
            .menus = self.menus,
            .play = play,
            .saving = self.saver.busy(),
            .save_failure = self.saver.failure,
            .set = self.set,
            .mod_host = self.mod_host,
            .mods_ui = self.mods_ui,
            .store = &engine.store,
            .arena = self.arena_of_script.allocator(),
        });
        _ = self.arena_of_script.reset(.retain_capacity);
        engine.beginFrame();
        if (engine.contentGeneration() != self.content_generation) try self.contentChanged();
        self.navigation.pump();

        var lost_focus = false;
        self.typed_len = 0;
        while (engine.nextEvent()) |event| switch (event) {
            .window_resized => |resized| self.prefs.noteResize(resized.logical_size),
            .window_focus_lost => lost_focus = true,
            .audio_outputs_changed => self.outputs.refresh(engine.platform, self.mixer()),
            .text_input => |typed| if (self.typed_len < self.typed.len) {
                self.typed[self.typed_len] = typed;
                self.typed_len += 1;
            },
            else => {},
        };
        const info = engine.windowInfo();
        const logical = self.logicalSize();
        const scale: f32 = if (info) |i| i.scale else 1;
        self.screens.follow(engine, scale);

        const now = engine.os.monotonicNanos();
        // A script's frames take a tick each, so that two runs of one draw the same.
        const seconds: f32 = if (self.byScript() or self.last_ns == 0) self.dt else @min(0.1, @as(f32, @floatFromInt(now -| self.last_ns)) / 1e9);
        self.gap_ns = if (self.last_ns == 0) 0 else now -| self.last_ns;
        self.last_ns = now;

        // -- the screens --
        const actions = engine.actionFrame();
        // A mod's text field takes the keys while somebody types in it. A script's window may have the focus
        // while a person types elsewhere, and hears none of it.
        engine.setInputBlocked(.{ .keyboard = controls.keyboardTaken(self.byScript(), self.modsTurn() and self.mods_ui.wantsKeyboard(), &engine.input) });
        self.guard.update(actions);
        self.device.note(&engine.input);
        if (actions.state(controls.ids.panels).pressed or engine.input.wasPressed(.f1)) self.panels.open = !self.panels.open;
        const phase = play.phase();
        const command = try self.describe(actions, logical, seconds);
        try self.carryOut(command, logical);
        // A person who looked away is not caught meanwhile. A script's window may never have the focus.
        if (lost_focus and phase == .playing and !self.byScript() and self.owed == .none) self.owed = .pause;

        // -- the ticks --
        var simulated: f32 = 0;
        if (self.loading != null and self.navigation.settled()) try self.finishLoad();
        while (engine.nextStep()) |step| {
            simulated += self.dt;
            try self.tick(&step);
        }
        if (self.autosave) try self.takeAutosave();
        if (self.warming) {
            var taken = self.renderer.takeCapture(self.gpa);
            if (taken == .picture) taken.picture.image.deinit(self.gpa);
            self.warming = taken == .pending;
        } else if (self.slots) |slots| if (self.saver.wantsPicture() or self.saver.busy()) {
            var taken = self.renderer.takeCapture(self.gpa);
            defer if (taken == .picture) taken.picture.image.deinit(self.gpa);
            self.saver.update(slots, taken);
        };

        // -- the picture --
        const extent: render3d.Extent2D = if (info) |i| .{ .width = i.pixel_size.width, .height = i.pixel_size.height } else .{ .width = logical.width, .height = logical.height };
        const physics_report = play.game.collision.report();
        try self.panels.describe(engine, logical, self.overlay, .{ .world = &play.game.world, .world3d = self.renderer, .mixer = self.mixer(), .physics = &physics_report });
        const drew = !extent.isEmpty() and drawn: {
            self.draw(extent, logical, scale, simulated, seconds) catch |err| {
                if (!app.Engine.frameSkippable(err)) return err;
                break :drawn false;
            };
            break :drawn true;
        };
        if (drew) self.look.noteFrame(self.renderer.frameStats());
        self.listen(seconds);
        self.prefs.tick(self.gpa);
        engine.endFrame();

        // -- the controls, for the next frame --
        const after = play.phase();
        if (after == .caught and self.was == .playing) self.feel.rumble.play(engine);
        // No tick runs in a menu, so no mod would let go of what it holds.
        if (after != .playing and self.was == .playing) self.mod_host.takeBack();
        self.was = after;
        const playing = after == .playing and !self.asking;
        if (controls.syncContexts(&engine.actions, playing)) self.guard.arm(engine.inputMap(), &engine.input);
        // A mod that holds the pointer says what it does, until the next menu.
        if (!playing or self.mod_host.host.holder(.pointer) == null) self.capturePointer(playing and !self.byScript());
        return drew;
    }

    fn byScript(self: *const Host) bool {
        return self.hand != null or self.driver != null;
    }

    fn contentChanged(self: *Host) !void {
        const engine = self.engine;
        self.content_generation = engine.contentGeneration();
        const store = &engine.store;
        if (Settings.read(store)) |fresh| {
            self.settings.* = fresh;
        } else |err| log.warn("belfry:config.main is no longer usable ({t}); keeping what it said", .{err});
        self.prefs.resolve(store);
        self.menus.options = self.prefs.options();
        self.feel = .read(store);
        self.window_sizes = try prefs_mod.windowSizes(self.arena.allocator(), store);
        if (level_mod.Level.init(self.content, store, self.settings)) |fresh| {
            self.level.deinit(self.content);
            self.level.* = fresh;
        } else |err| log.warn("the level did not load again ({t}); keeping the one there was", .{err});
        self.look.deinit(self.content);
        self.look.* = .init(self.content, self.settings);
        try self.rigs.contentChanged();
        if (self.begun) try self.readGame();
        // After the level, whose lifts the sounds follow.
        if (self.air) |air| {
            var seen: Seen = .of(&self.play.after);
            try air.contentChanged(self.gpa, engine, self.level, &seen.view());
            self.setVolumes();
        }
    }

    /// The game from the store, at its beginning and wherever content changes.
    fn readGame(self: *Host) !void {
        const engine = self.engine;
        const store = &engine.store;
        try self.play.refresh(store, &engine.assets, self.dt);
        if (self.twin) |twin| try twin.refresh(store, &engine.assets, self.dt);
        self.camera.use(self.play.game.body.records.camera);
        self.cast.deinit(self.content);
        self.cast.* = .init(self.content, store, &self.play.game.records);
        if (self.play.game.records.rules) |r| self.navigation.request(engine.tasks(), store, &engine.assets, r.navigation);
    }

    /// Every mod's code has its answer, or there is none to ask about: what was allowed runs, and then
    /// there is a world for it to find.
    fn begin(self: *Host) !void {
        self.asking = false;
        self.mod_host.open(self.set) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Nothing ran, and nothing will: a question that got no answer is a refusal.
            error.Unanswered => log.err("mods: a question was left without an answer, so no mod's code runs", .{}),
        };
        self.begun = true;
        try self.readGame();
        if (self.play.game.records.rules == null) return error.NoContent;
        log.info("content: '{s}'; {d} weights, {d} sextons, {d} lights; {d} model(s) missing", .{
            self.settings.config.title, self.level.weights.len, self.play.sexton_count, self.settings.light_count, self.level.missing,
        });
        try self.openChosenSave();
    }

    // -- the screens ----------------------------------------------------------------------

    fn view(self: *Host, logical: platform.Size) !menus_mod.View {
        const engine = self.engine;
        const a = engine.frameAllocator();
        const t: text_mod.Text = .{ .arena = a, .strings = engine.strings() };
        const locales = engine.strings().locales;
        const languages = try a.alloc([]const u8, locales.len + 1);
        languages[0] = try t.word("options.language_system");
        var language: usize = 0;
        for (locales, languages[1..], 1..) |*l, *name, i| {
            name.* = l.name;
            if (std.ascii.eqlIgnoreCase(l.tag, engine.localePreference())) language = i;
        }
        const names = try a.create([platform.audio.max_outputs + 1][]const u8);
        const outputs = self.outputs.names(try t.word("options.system_default"), names);
        return .{
            .phase = self.play.phase(),
            .size = .init(@floatFromInt(logical.width), @floatFromInt(logical.height)),
            .strings = engine.strings(),
            .store = &engine.store,
            .content_generation = engine.contentGeneration(),
            .string_generation = engine.stringGeneration(),
            .diags = try self.frameDiags(),
            .snapshot = &engine.input,
            .map = engine.inputMap(),
            .labels = engine.inputSources().labels,
            .device = self.device,
            .hud = self.play.hud(self.level, self.dt),
            .place = self.play.place(),
            .slots = self.slots,
            .saver = self.saver,
            .textures = .of(self.overlay),
            .packages = self.packages,
            .mods = self.mods,
            .mods_dir = self.mods_dir,
            .outputs = outputs,
            .output = self.outputs.position(self.mixer()),
            .languages = languages,
            .language = language,
            .window_sizes = self.window_sizes,
            .window_size = logical,
        };
    }

    fn frameDiags(self: *Host) !*data.Diagnostics {
        const a = self.engine.frameAllocator();
        const diags = try a.create(data.Diagnostics);
        diags.* = .init(a, .default);
        return diags;
    }

    fn describe(self: *Host, actions: anytype, logical: platform.Size, seconds: f32) !menus_mod.Command {
        const engine = self.engine;
        const ctx = &self.screens.ctx;
        self.screens.dress();
        const typed = self.typed[0..self.typed_len];
        const paste: []const u8 = if (ctx.wantsKeyboard() and ui.Shortcuts.native.pastePressed(&engine.input))
            engine.platform.getClipboard(try engine.frameAllocator().alloc(u8, platform.max_clipboard_bytes))
        else
            "";
        const in: ui.Input = .{
            .keys = if (self.byScript()) .{} else engine.input,
            // A captured pointer has no position, and a mouse resting on the window must not steer a script.
            .pointer = if (engine.input.mouse.captured or self.byScript()) .init(-1, -1) else engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            .text = typed,
            .frame = engine.frame_index,
            .dt = seconds,
            .nav = controls.menuNav(actions, &engine.input, &self.guard, ctx.wantsKeyboard(), typed.len != 0),
            .paste = paste,
        };
        const shown = try self.view(logical);
        const command = try self.menus.frame(ctx, in, shown);
        for (shown.diags.items.items) |d| log.warn("{s}", .{d.message});
        const report = self.menus.report;
        if (!report.clean() and self.unbound + self.cut_words == 0) log.warn("layout {?t}: {d} missing, {d} unused, {d} cut, most '{s}'", .{ report.layout, report.missing, report.unused, report.overflowing, report.widest orelse "" });
        self.unbound += report.missing + report.unused;
        self.cut_words += report.overflowing;
        if (ctx.copied()) |copied|
            engine.platform.setClipboard(copied) catch |err| log.info("not copied ({t})", .{err});
        return command;
    }

    fn carryOut(self: *Host, command: menus_mod.Command, logical: platform.Size) HostError!void {
        const engine = self.engine;
        // A slider says so as it moves, and would rattle.
        if (command != .none and command != .options) if (self.air) |air| air.sounds.click();
        switch (command) {
            .none => {},
            .play => self.owed = .play,
            .pause => self.owed = .pause,
            .resume_game => self.owed = .unpause,
            .restart => self.owed = .restart,
            .to_title => self.owed = .title,
            .quit => {
                self.quit_by_menu = true;
                engine.requestQuit();
            },
            .save => |s| self.startSave(s.key, s.label) catch |err| {
                if (err == error.OutOfMemory) return err;
                try self.menus.saveFailed(try self.view(logical), err);
            },
            .load => |key| if (self.menus.saves.takeSlot()) |slot| {
                if (self.loading) |*old| old.deinit();
                self.loading = slot;
                log.info("loading slot {d}", .{key});
            },
            .mods_applied => |a| {
                self.prefs.noteStart(a.profile, a.slot);
                self.prefs.flush(self.gpa);
            },
            .questions_done => if (!self.begun) try self.begin(),
            .options => {
                self.prefs.noteOptions(self.menus.options);
                self.setVolumes();
            },
            .output => |at| if (self.outputs.choose(self.mixer(), at)) self.prefs.noteOutput(self.outputs.wantedName()),
            .language => |at| self.chooseLanguage(at),
            .window_size => |size| {
                engine.setWindowSize(size) catch |err| log.info("the window manager kept its own size ({t})", .{err});
                self.prefs.noteResize(size);
            },
            .rebind => |change| {
                var kept = change;
                const saved = app.rebinding.save(self.gpa, engine, &kept) catch |err| {
                    log.warn("controls: the new bindings were refused, or not saved ({t})", .{err});
                    return;
                };
                log.info("controls: {d} action(s) rebound, bindings {t}", .{ engine.bindings().slice().len, saved });
            },
        }
    }

    /// The save the player chose with the mods this start has.
    fn openChosenSave(self: *Host) HostError!void {
        const key = self.prefs.takeSlot() orelse return;
        const logical = self.logicalSize();
        try self.carryOut(try self.menus.openSave(try self.view(logical), key), logical);
    }

    fn logicalSize(self: *const Host) platform.Size {
        return if (self.engine.windowInfo()) |i| i.logical_size else .{ .width = self.prefs.width.value, .height = self.prefs.height.value };
    }

    fn chooseLanguage(self: *Host, at: usize) void {
        const locales = self.engine.strings().locales;
        if (at > locales.len) return;
        // Choosing replaces what the tag is borrowed from.
        var buffer: [64]u8 = undefined;
        const tag = if (at == 0) "" else locales[at - 1].tag;
        if (tag.len > buffer.len) return;
        @memcpy(buffer[0..tag.len], tag);
        const kept = buffer[0..tag.len];
        self.engine.setLocale(kept) catch |err| {
            log.warn("language: '{s}' could not be chosen ({t})", .{ kept, err });
            return;
        };
        self.prefs.noteLocale(kept);
    }

    // -- a tick ---------------------------------------------------------------------------

    fn tick(self: *Host, step: *const app.Step) !void {
        if (!self.begun) return;
        const engine = self.engine;
        const play = self.play;
        var intent: Intent = .{};
        // Before its first mesh a game would run with sextons that cannot walk.
        const settled = self.navigation.settled();
        if (self.driver) |driver| {
            if (settled) intent = driver.next(&play.game);
        } else {
            if (play.phase() == .playing) {
                intent = controls.intentOf(step.actions, .{
                    .feel = self.feel,
                    .sensitivity = self.menus.options.sensitivity,
                    .invert = self.menus.options.invert,
                    .captured = step.tick_input.mouse.captured,
                });
                self.guard.apply(step.actions, &intent);
            }
            if (settled or self.owed != .play) {
                intent.action = self.owed;
                self.owed = .none;
            }
        }
        intent.navigation = self.navigation.takeOwed();
        // Decided once, so that what a mod's job promised for a tick is there in a tick that runs its systems.
        const mods_run = play.phase() == .playing and intent.action == .none;
        if (mods_run) self.mod_host.beginTick();
        {
            const scope = engine.beginScope("belfry.tick");
            defer scope.end();
            try play.tick(intent, self.dt);
        }
        if (mods_run) {
            const scope = engine.beginScope("belfry.mods");
            defer scope.end();
            play.game.world.update(.{ .tick = self.mod_ticks, .delta = engine.step_delta });
            self.mod_ticks += 1;
        }
        {
            const scope = engine.beginScope("belfry.figures");
            defer scope.end();
            try play.pose(self.dt);
        }
        if (self.parade) |p| p.step(self.rigs, self.dt);
        const events = &play.game.events;
        if (self.air) |air| {
            self.noticeJump(air);
            var seen: Seen = .of(&play.after);
            air.tick(events.slice(), &seen.view(), self.dt, engine.jobs());
        }
        self.events_dropped += events.dropped;
        events.dropped = 0;
        for (events.slice()) |event| if (event.kind == .fit_weight and play.phase() == .playing) {
            self.autosave = true;
        };
        if (self.twin) |twin| if (self.parted_at == null) {
            try twin.step(intent, self.dt);
            self.twin_ticks += 1;
            if (twin.hashTick() != play.game.hashTick()) self.parted_at = play.after.rules.tick;
        };
    }

    // -- what is only seen or heard ----------------------------------------------------------

    fn mixer(self: *const Host) @FieldType(atmosphere.Atmosphere, "mixer") {
        return if (self.air) |air| air.mixer else null;
    }

    fn setVolumes(self: *Host) void {
        const o = &self.menus.options;
        if (self.air) |air| air.setVolumes(if (self.muted) 0 else o.volume, o.music, o.effects);
    }

    /// A load or a new game: what was sounding belongs to the one before.
    fn noticeJump(self: *Host, air: *atmosphere.Atmosphere) void {
        if (self.play.cuts == self.heard_cuts) return;
        self.heard_cuts = self.play.cuts;
        air.jumped();
    }

    fn listen(self: *Host, seconds: f32) void {
        const engine = self.engine;
        const air = self.air orelse return;
        const scope = engine.beginScope("audio");
        defer scope.end();
        self.noticeJump(air);
        var seen: Seen = .of(&self.play.after);
        air.listen(&self.play.game.collision, game_mod.level_layer, self.looking, &seen.view(), seconds);
        if (air.mixer) |m| if (m.underruns() != self.short) {
            log.info("the music ran short of {d} buffer(s) by frame {d}, which came {d} ms after the one before", .{ m.underruns() - self.short, engine.frame_index, self.gap_ns / 1_000_000 });
            self.short = m.underruns();
        };
        // The null device has no thread: a frame's worth is mixed here, so that voices end.
        if (comptime platform.backend == .null) if (air.mixer) |m| {
            _ = engine.platform.stepAudio(m.device, 48_000 / 60) catch |err| log.warn("the null device did not step ({t})", .{err});
        };
    }

    // -- saving and loading ---------------------------------------------------------------

    fn startSave(self: *Host, key: u32, label: []const u8) !void {
        if (self.saver.waiting != null) return error.Busy;
        const scope = self.engine.beginScope("belfry.save");
        defer scope.end();
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(self.gpa);
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        try self.play.save(try self.mod_host.extras(arena.allocator()), &bytes);
        // A save rebuilds the game that made it, so its twin is rebuilt on the same tick.
        if (self.twin) |twin| try twin.rebuild();
        try self.saver.start(key, .{
            .label = label,
            .place = self.play.place().key(),
            .ticks_played = self.play.after.rules.tick,
            .packages = self.packages,
        }, bytes.items);
        self.renderer.requestCapture(save_picture) catch |err| {
            log.info("this save has no picture ({t})", .{err});
        };
    }

    /// When a weight is fitted, between ticks. One that has to wait is tried again next frame.
    fn takeAutosave(self: *Host) !void {
        if (self.slots == null or self.play.phase() != .playing) {
            self.autosave = false;
            return;
        }
        if (self.saver.waiting != null) return;
        self.autosave = false;
        self.startSave(app.saves.autosave_key, "") catch |err| {
            if (err == error.OutOfMemory) return err;
            log.warn("no autosave ({t})", .{err});
        };
    }

    fn finishLoad(self: *Host) !void {
        var slot = self.loading.?;
        self.loading = null;
        defer slot.deinit();
        var saved: scene.save.Saved = .init(self.gpa);
        defer saved.deinit();
        // The save screen has already asked about a save made with other mods.
        const other = try self.madeWithOthers(slot.save);
        self.play.load(slot.save, &saved, .{ .other_content = other }) catch |err| {
            if (err == error.OutOfMemory) return err;
            return self.menus.saveFailed(try self.view(self.logicalSize()), err);
        };
        _ = try self.mod_host.loaded(&saved);
        if (self.compares) try self.saveAgain(slot.save);
        // It was saved from a pause, and is loaded to be played.
        self.owed = if (self.play.phase() == .paused) .unpause else .none;
        self.autosave = false;
    }

    fn saveAgain(self: *Host, loaded: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var again: std.ArrayList(u8) = .empty;
        defer again.deinit(self.gpa);
        try self.play.save(try self.mod_host.extras(arena.allocator()), &again);
        self.same_bytes = std.mem.eql(u8, loaded, again.items);
        log.info("the save of {d} bytes, {x}, saved again as {d}, {x}", .{ loaded.len, std.hash.Wyhash.hash(0, loaded), again.items.len, std.hash.Wyhash.hash(0, again.items) });
    }

    fn madeWithOthers(self: *Host, bytes: []const u8) !bool {
        const listed = scene.save.readPackages(self.gpa, bytes, .default) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return false; // `load` says why.
        };
        var kept = listed;
        defer kept.deinit();
        const packages = kept.packages orelse return true;
        var n: usize = 0;
        for (packages) |p| {
            if (!p.loaded) continue;
            if (n == self.packages.len or !p.id.eql(self.packages[n].id) or p.version != self.packages[n].version) return true;
            n += 1;
        }
        return n != self.packages.len;
    }

    // -- drawing --------------------------------------------------------------------------

    fn shot(self: *Host, alpha: f32, simulated: f32, seconds: f32) struct { camera: render3d.Camera, hide_keeper: bool } {
        const play = self.play;
        const body = if (play.game.body.records.rules) |r| r.character else null;
        if (self.parade != null or play.phase() == .title or body == null) {
            // The title goes slowly round the tower.
            if (self.parade == null) self.orbit.move(seconds * 0.04, 0, 0, 0);
            self.camera.cut();
            return .{ .camera = self.orbit.camera(), .hide_keeper = false };
        }
        if (play.cuts != self.cuts) self.camera.cut();
        self.cuts = play.cuts;
        // A paused game's camera stands still with it.
        const by = if (play.phase() == .paused) 0 else if (self.byScript()) simulated else seconds;
        const s = self.camera.frame(&play.game.collision, play.game.keeperBody(), body.?, play.view(alpha), by);
        return .{
            .camera = .{ .position = s.position, .rotation = s.rotation, .vertical_fov = s.fov, .near = 0.08, .far = 200 },
            .hide_keeper = s.inside_keeper,
        };
    }

    fn draw(self: *Host, extent: render3d.Extent2D, logical: platform.Size, scale: f32, simulated: f32, seconds: f32) !void {
        const renderer = self.renderer;
        const content = self.content;
        const play = self.play;
        const alpha = self.engine.alpha();
        var seen = self.shot(alpha, simulated, seconds);
        try self.overlay.begin(.{
            .camera = .{ .viewport = .init(0, 0, @floatFromInt(logical.width), @floatFromInt(logical.height)) },
            .pixel_scale = scale,
        });
        try self.overlay.setView(.screen);
        const held = try self.modsFrame(seen.camera, extent, logical, alpha, seconds);
        // Whoever has the camera sees the keeper.
        if (self.mod_host.host.heldCamera() != null) seen.hide_keeper = false;
        seen.camera = held;
        var frame_view = self.look.view(renderer, content, self.settings, seen.camera, extent, simulated);
        self.mod_host.applyLook(&frame_view, seconds);
        self.looking = seen.camera.rotation;
        var places = play.places(self.level, alpha);
        var copies: Seen = .of(&play.after);
        copies.rules.water = play.water(alpha);
        const shown = copies.view();
        if (self.air) |air| {
            air.prepare(frame_view, &shown, seconds, self.engine.jobs());
            air.effects.place(&shown, self.dt, &places);
        }
        try renderer.begin(frame_view);
        for (self.settings.placedLights(), 0..) |light, i| try renderer.addLight(if (self.air) |air| air.effects.burning(light, i) else light);
        try self.cast.addLights(renderer, play, alpha, if (self.air) |air| &air.effects else null, self.settings.placedLights().len);
        try self.level.draw(content, self.settings, &places);
        if (self.parade) |p| try p.draw(content) else try self.cast.draw(content, play, alpha, seen.hide_keeper);
        try self.mod_host.submit(renderer);
        if (self.air) |air| try air.draw(&shown);

        try self.screens.draw(&self.menus.images(self.screens.atlas()));
        try self.panels.draw(self.engine, self.overlay);
        try self.engine.renderScene(.{}, renderer, self.overlay);
    }

    /// Mods draw and are pressed while the game is played, and never in a menu.
    fn modsTurn(self: *const Host) bool {
        return self.begun and self.play.phase() == .playing;
    }

    /// Mods' 2D and their screen, under the belfry's own, and the camera to draw with. Tab, Shift-Tab and
    /// Enter, or the d-pad's down, up and right, go through their controls: play uses none of the six.
    fn modsFrame(self: *Host, camera: render3d.Camera, pixels: render3d.Extent2D, logical: platform.Size, alpha: f32, seconds: f32) !render3d.Camera {
        const engine = self.engine;
        const ctx = self.mods_ui;
        const turn = self.modsTurn();
        const size: Vec2 = .init(@floatFromInt(logical.width), @floatFromInt(logical.height));
        const in = &engine.input;
        const shift = in.modifiers.shift;
        const free = !self.byScript() and !(self.panels.open and self.panels.ctx.wantsKeyboard());
        const nav: ui.Nav = if (!turn) .{} else .{
            .next = (free and in.wasPressed(.tab) and !shift) or padPressed(in, .dpad_down),
            .previous = (free and in.wasPressed(.tab) and shift) or padPressed(in, .dpad_up),
            .accept = (free and in.wasPressed(.enter)) or padPressed(in, .dpad_right),
        };
        self.screens.dressAs(ctx);
        ctx.begin(.{
            .keys = if (turn and free) in.* else .{},
            .pointer = if (!turn or in.mouse.captured or self.byScript()) .init(-1, -1) else in.mouse.position,
            .wheel = if (turn) in.mouse.wheel else .zero,
            .text = if (turn and free) self.typed[0..self.typed_len] else &.{},
            .frame = engine.frame_index,
            .dt = seconds,
            .nav = nav,
        }, .init(0, 0, size.x, size.y));
        const seen = blk: {
            const scope = engine.beginScope("belfry.mod_frames");
            defer scope.end();
            break :blk self.mod_host.frame(.{ .camera = camera, .pixels = pixels, .size = size, .dt = seconds, .alpha = alpha, .turn = turn });
        };
        ctx.end();
        try self.screens.drawFor(ctx);
        // A mod may have drawn through a view of its own.
        try self.overlay.setView(.screen);
        return seen;
    }

    fn capturePointer(self: *Host, want: bool) void {
        if (self.engine.input.mouse.captured == want) return;
        self.engine.setPointerCapture(want) catch |err| {
            if (want and self.engine.frame_index % 600 == 0) log.info("the pointer is not captured ({t}); the arrows look", .{err});
        };
    }

    // -- proofs ---------------------------------------------------------------------------

    fn scriptOver(self: *const Host) bool {
        if (self.hand) |h| return h.failed != null;
        // Long enough past the end for its screen to be drawn.
        if (self.driver) |d| return d.done;
        return false;
    }

    /// A script's result, and the process's.
    fn verdict(self: *Host, script: Script) !void {
        var wrong = false;
        if (self.hand) |h| {
            log.info("play '{t}': {d} of {d} steps in {d} frames", .{ script, h.at, h.steps.len, h.frames });
            if (h.failed) |why| {
                log.err("play '{t}' failed at step {d}, {any}: {s}", .{ script, h.at, h.steps[@min(h.at, h.steps.len - 1)], why });
                wrong = true;
            } else if (h.at != h.steps.len or !self.quit_by_menu) {
                log.err("play '{t}' stopped before it quit through the menu", .{script});
                wrong = true;
            }
        }
        if (self.compares and !self.same_bytes) {
            log.err("play '{t}': the save was not saved again as the same bytes", .{script});
            wrong = true;
        }
        if (self.driver) |d| {
            const k = &self.play.after.keeper;
            log.info("play '{t}': {t} at tick {d}, hash {x}; {d} of {d} steps; {d} ticks the same in a twin", .{ script, self.play.phase(), self.play.after.rules.tick, self.play.game.hashTick(), d.at, d.script.steps.len, self.twin_ticks });
            if (!d.succeeded()) {
                log.err("play '{t}' failed ({?t}) at step {d}, feet {d:.2} {d:.2} {d:.2}", .{ script, d.failure, d.at, k.feet.x, k.feet.y, k.feet.z });
                wrong = true;
            }
            if (self.parted_at) |at| {
                log.err("play '{t}': the twin was another game from tick {d}", .{ script, at });
                wrong = true;
            }
        }
        const words = self.engine.strings().report();
        if (words.missing + words.arguments != 0 or self.unbound != 0 or self.cut_words != 0) {
            log.err("play '{t}': {d} word(s) and {d} argument(s) missing, {d} node(s) unbound, {d} cut", .{ script, words.missing, words.arguments, self.unbound, self.cut_words });
            wrong = true;
        }
        if (self.events_dropped != 0) {
            log.err("play '{t}': {d} event(s) did not fit a tick", .{ script, self.events_dropped });
            wrong = true;
        }
        if (wrong) return error.PlayScriptFailed;
        log.info("play '{t}': done", .{script});
    }
};

/// Named, since a save opened at the start is a command that `begin` carries out.
const HostError = anyerror;

fn padPressed(in: *const platform.InputSnapshot, button: platform.GamepadButton) bool {
    for (&in.gamepads) |*pad| if (pad.wasPressed(button)) return true;
    return false;
}

/// A tick's state as `atmosphere.zig` sees it: copies, without the slots that are empty.
const Seen = struct {
    keeper: state.Keeper,
    rules: state.Rules,
    lifts: [game_records.max_lifts]state.Lift = undefined,
    lift_count: usize = 0,
    sextons: [game_records.max_sextons]state.Sexton = undefined,
    sexton_count: usize = 0,

    fn of(s: *const @FieldType(Play, "after")) Seen {
        var out: Seen = .{ .keeper = s.keeper, .rules = s.rules };
        for (s.lifts) |lift| if (lift) |l| {
            out.lifts[out.lift_count] = l;
            out.lift_count += 1;
        };
        for (s.sextons) |sexton| if (sexton) |x| {
            out.sextons[out.sexton_count] = x;
            out.sexton_count += 1;
        };
        return out;
    }
    fn view(self: *const Seen) atmosphere.View {
        return .{ .keeper = self.keeper, .rules = self.rules, .lifts = self.lifts[0..self.lift_count], .sextons = self.sextons[0..self.sexton_count] };
    }
};

/// A bounded number from the environment, or null when it is not set.
fn number(comptime T: type, os: *platform.os.Os, name: []const u8) !?T {
    const text = os.envVar(name) orelse return null;
    return std.fmt.parseInt(T, text, 10) catch {
        log.err("{s}='{s}' is not a number it can use", .{ name, text });
        return error.InvalidNumber;
    };
}
