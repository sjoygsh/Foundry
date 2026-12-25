//! M50's second playable 3D sample: a bell tower in a rising tide (`docs/design/second3d.md`).
//! The build grants no RHI import; rendering uses the same public renderers a game has.
//!
//! Host bootstrap: `--msaa=1|4`, `--shadows=on|off`, `FOUNDRY_BELFRY_FRAMES=<n>` (stop after that
//! many frames), `FOUNDRY_BELFRY_WORKERS=<n>`, `FOUNDRY_BELFRY_OVERLAY=1` (the debug overlay, also
//! F1) and `FOUNDRY_BELFRY_SAVE_DIR=<dir>`, which stands in for the player's own directory: mods,
//! saves and preferences are under it, and nothing of the player's is read or written.
//!
//! `FOUNDRY_BELFRY_CLIPS=<ticks>` plays every clip by the door, each for that many ticks.
//!
//! For now the camera goes round the tower: the arrows or a held mouse button turn it, W and S
//! move it nearer and further, and Q and E down and up.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const build_options = @import("build_options");
const core = @import("core");
const data = @import("data");
// The in-process debug overlay (ADR-0025): a game opts in by importing it.
const debug = @import("debug");
const platform = @import("platform");
const render2d = @import("render2d");
const render3d = @import("render3d");
const ui = @import("ui");
const level_mod = @import("level.zig");
const Parade = @import("parade.zig").Parade;
const packages_mod = @import("packages.zig");
const Costs = @import("timing.zig").Costs;
const Settings = @import("settings.zig").Settings;
const log = core.log.scoped(.belfry);
pub const std_options = app.std_options;

const app_name = "foundry-belfry";

const Options = struct {
    sample_count: u32 = 4,
    shadows: bool = true,
    fn parse(self: *Options, arg: []const u8) bool {
        if (std.mem.eql(u8, arg, "--msaa=1")) self.sample_count = 1 else if (std.mem.eql(u8, arg, "--msaa=4")) self.sample_count = 4 else if (std.mem.eql(u8, arg, "--shadows=on")) self.shadows = true else if (std.mem.eql(u8, arg, "--shadows=off")) self.shadows = false else return false;
        return true;
    }
};

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.next();
    var options: Options = .{};
    while (args.next()) |arg| if (!options.parse(arg)) {
        log.warn("usage: belfry [--msaa=1|4] [--shadows=on|off]", .{});
        std.process.exit(2);
    };
    const env = try app.environment(init.gpa, init);
    defer init.gpa.free(env);
    try run(init.gpa, env, options);
}

fn run(gpa: std.mem.Allocator, env: []const platform.os.EnvVar, options: Options) !void {
    const headless = platform.backend == .null;
    var os = try platform.os.Os.init(gpa, .{ .env = env, .app_name = app_name });
    defer os.deinit();
    const frame_budget = try number(u64, os, "FOUNDRY_BELFRY_FRAMES");
    if (frame_budget == 0) return error.InvalidNumber;
    const workers = try number(u16, os, "FOUNDRY_BELFRY_WORKERS");
    // Headless with no directory named keeps nothing, and sees none of the player's mods.
    const user_dir: ?[]u8 = if (os.envVar("FOUNDRY_BELFRY_SAVE_DIR")) |dir| try gpa.dupe(u8, dir) else if (headless) null else os.userDataDirAlloc(gpa) catch |err| blk: {
        if (err == error.OutOfMemory) return err;
        log.warn("no user data directory ({t}); mods and saves are unavailable", .{err});
        break :blk null;
    };
    defer if (user_dir) |dir| gpa.free(dir);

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
    // MODS: the player's profile, what it allows, and the questions asked before any code loads.
    _ = try mods.start(&.{}, &diags);
    for (diags.items.items) |d| log.warn("content: {s}", .{d.message});
    const packages = try mods.contentPackages(gpa);
    defer gpa.free(packages);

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
        .content = packages,
        // A run nobody is watching leaves the player's bindings as it found them.
        .input = .{ .persist_bindings = frame_budget == null and os.envVar("FOUNDRY_BELFRY_SAVE_DIR") == null },
    });
    defer engine.deinit();
    const settings = Settings.read(&engine.store) catch |err| {
        log.err("belfry:config.main is missing or invalid; the belfry cannot start", .{});
        return err;
    };
    try engine.setWindowTitle(settings.config.title);
    if (!headless) engine.setWindowSize(.{ .width = settings.config.window_width, .height = settings.config.window_height }) catch |err| {
        log.info("the window manager kept its own size ({t})", .{err});
    };

    var renderer = try render3d.Renderer.init(gpa, engine.gpu, .{
        .jobs = engine.jobs(),
        .sample_count = options.sample_count,
        .shadow_size = if (options.shadows) 2048 else 0,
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
    var panels = try Panels.init(gpa, engine);
    defer panels.deinit(engine);
    panels.open = os.envVar("FOUNDRY_BELFRY_OVERLAY") != null;

    var level = level_mod.Level.init(&content, &engine.store, &settings) catch |err| {
        log.err("the level {f} did not load", .{settings.config.level});
        return err;
    };
    defer level.deinit(&content);
    var look = level_mod.Look.init(&content, &settings);
    defer look.deinit(&content);
    var places = level.atRest();
    var orbit: level_mod.Orbit = .{};
    var rigs = asset.Rigs.init(gpa, &engine.assets);
    defer rigs.deinit();
    var parade: ?Parade = null;
    defer if (parade) |*p| p.deinit(&content, &rigs);
    if (try number(u32, os, "FOUNDRY_BELFRY_CLIPS")) |ticks| {
        if (ticks == 0) return error.InvalidNumber;
        parade = try .init(&content, &rigs, @as(f32, @floatFromInt(ticks)) * engine.step_delta.toSecondsF32());
        orbit = Parade.orbit();
    }
    // GAME: the world, its bodies and the navigation mesh. FIGURES: the keeper, sextons and crabs.
    // SOUND: the mixer. SCREENS: the theme, layouts, preferences and save slots.

    const costs = try gpa.create(Costs);
    defer gpa.destroy(costs);
    costs.* = .{};
    log.info("content: '{s}'; {d} weights, {d} lights; {d} model(s) missing", .{ settings.config.title, level.weights.len, settings.light_count, level.missing });

    // Headless with no budget would run for ever.
    const limit: ?u64 = frame_budget orelse if (headless) @as(u64, 120) else null;
    if (headless) engine.platform.setClockStep(engine.step_delta);
    var skipped: u64 = 0;
    var pace_next: u64 = 0;
    while (!engine.shouldQuit()) {
        const started = if (!headless) engine.os.monotonicNanos() else 0;
        engine.beginFrame();
        while (engine.nextEvent()) |_| {}
        const info = engine.windowInfo();
        const logical: platform.Size = if (info) |i| i.logical_size else .{ .width = settings.config.window_width, .height = settings.config.window_height };
        if (engine.input.wasPressed(.f1)) panels.open = !panels.open;
        // SCREENS: describe this frame's screen here, and turn its answer into `Intent.action`.

        var dt: f32 = 0;
        while (engine.nextStep()) |step| {
            const scope = engine.beginScope("belfry.tick");
            defer scope.end();
            const seconds = step.delta.toSecondsF32();
            dt += seconds;
            steer(&orbit, &engine.input, seconds);
            if (parade) |*p| p.step(&rigs, seconds);
            // GAME: one `Intent` in, one tick, its `Events` out to sound, particles and screens.
        }
        // GAME: fill `places` from the state. CAMERA: replace `orbit.camera()`.
        places = level.atRest();

        const extent: render3d.Extent2D = if (info) |i| .{ .width = i.pixel_size.width, .height = i.pixel_size.height } else .{ .width = logical.width, .height = logical.height };
        try panels.describe(engine, logical, &overlay, &renderer);
        const drew = !extent.isEmpty() and drawn: {
            draw(engine, &renderer, &content, &overlay, &panels, &level, &look, &settings, &places, if (parade) |*p| p else null, orbit.camera(), extent, logical, if (info) |i| i.scale else 1, dt) catch |err| {
                if (!app.Engine.frameSkippable(err)) return err;
                break :drawn false;
            };
            break :drawn true;
        };
        if (drew) look.noteFrame(renderer.frameStats());
        // SOUND: place the listener and update the mixer here, inside a scope named "audio".
        engine.endFrame();
        if (engine.profiler()) |recorder| costs.add(recorder);
        if (!drew) {
            skipped += 1;
            engine.os.sleep(engine.step_delta);
            pace_next = 0;
        } else if (!headless) {
            const budget: u64 = @intCast(engine.step_delta.ns);
            pace_next = if (pace_next == 0) started + budget else pace_next + budget;
            const now = engine.os.monotonicNanos();
            if (now < pace_next) engine.os.sleep(.fromNanos(@intCast(pace_next - now))) else if (now - pace_next > 250 * core.time.ns_per_ms) pace_next = now;
        }
        if (limit) |n| if (engine.frame_index >= n) break;
    }
    costs.report();
    if (parade) |*p| p.report(&rigs);
    const stats = renderer.frameStats();
    log.info("stopped after {d} frames ({d} skipped), {d} ticks; {d} draws, {d} lights, {d} casting locally into {d} tiles, {d} dropped", .{
        engine.frame_index, skipped, engine.stepper.tick, stats.draws, stats.lights, stats.shadow_local_lights, stats.shadow_tiles, stats.shadow_lights_dropped,
    });
    const ev = look.ev_range orelse .{ 0, 0 };
    log.info("look: {d} frames drew the sky; EV100 {d:.2} to {d:.2}", .{ look.sky_frames, ev[0], ev[1] });
}

/// A bounded number from the environment, or null when it is not set.
fn number(comptime T: type, os: *platform.os.Os, name: []const u8) !?T {
    const text = os.envVar(name) orelse return null;
    return std.fmt.parseInt(T, text, 10) catch {
        log.err("{s}='{s}' is not a number it can use", .{ name, text });
        return error.InvalidNumber;
    };
}

fn steer(orbit: *level_mod.Orbit, input: *const platform.InputSnapshot, dt: f32) void {
    const axis = struct {
        fn of(in: *const platform.InputSnapshot, less: platform.Key, more: platform.Key) f32 {
            return @as(f32, @floatFromInt(@intFromBool(in.isHeld(more)))) - @as(f32, @floatFromInt(@intFromBool(in.isHeld(less))));
        }
    }.of;
    orbit.move(axis(input, .left, .right) * dt, axis(input, .down, .up) * dt, axis(input, .q, .e) * 6 * dt, axis(input, .w, .s) * 12 * dt);
    if (input.mouse.isHeld(.left)) orbit.move(-input.mouse.motion.x * 0.004, -input.mouse.motion.y * 0.004, 0, 0);
}

fn draw(engine: *app.Engine, renderer: *render3d.Renderer, content: *render3d.Content, overlay: *render2d.Renderer, panels: *Panels, level: *const level_mod.Level, look: *level_mod.Look, settings: *const Settings, places: *const level_mod.Places, parade: ?*Parade, camera: render3d.Camera, extent: render3d.Extent2D, logical: platform.Size, scale: f32, dt: f32) !void {
    try renderer.begin(look.view(renderer, content, settings, camera, extent, dt));
    for (settings.placedLights()) |light| try renderer.addLight(light);
    try level.draw(content, settings, places);
    if (parade) |p| try p.draw(content);
    // FIGURES, and what they light: draw them here. So are the water and the particles.
    try overlay.begin(.{
        .camera = .{ .viewport = .init(0, 0, @floatFromInt(logical.width), @floatFromInt(logical.height)) },
        .pixel_scale = scale,
    });
    try overlay.setView(.screen);
    // SCREENS: `app.drawUi` of the frame's screen, on layer 0, under the panels.
    try panels.draw(engine, overlay);
    try engine.renderScene(.{}, renderer, overlay);
}

/// The debug overlay, in a kernel of its own and the engine's plain font.
const Panels = struct {
    overlay: *debug.Overlay,
    ctx: ui.Context,
    font_asset: asset.AssetHandle,
    open: bool = false,

    fn init(gpa: std.mem.Allocator, engine: *app.Engine) !Panels {
        const overlay = try debug.Overlay.init(gpa, .{});
        return .{
            .overlay = overlay,
            .ctx = .init(gpa, style(.{ .bitmap = .{ .font = plain() } })),
            .font_asset = engine.assets.acquire(gpa, core.ContentId.fromString("foundry:fonts.debug")) catch |err| blk: {
                log.warn("the debug font is unavailable ({t})", .{err});
                break :blk .none;
            },
        };
    }
    fn deinit(self: *Panels, engine: *app.Engine) void {
        if (!self.font_asset.isNone()) engine.assets.release(self.font_asset);
        self.ctx.deinit();
        self.overlay.deinit();
    }

    fn font(self: *const Panels, engine: *app.Engine, renderer: *render2d.Renderer) app.UiFont {
        var out = plain();
        if (engine.assets.payloadOf(self.font_asset)) |payload| {
            if (renderer.textureRegion(payload.asHandle(render2d.TextureHandle))) |glyphs| out.glyphs = glyphs;
        }
        return .{ .bitmap = .{ .font = out } };
    }

    fn describe(self: *Panels, engine: *app.Engine, size: platform.Size, renderer: *render2d.Renderer, world: *const render3d.Renderer) !void {
        if (!self.open) return;
        self.ctx.style = style(self.font(engine, renderer));
        self.ctx.begin(.{
            .keys = engine.input,
            .pointer = if (engine.input.mouse.captured) .init(-1, -1) else engine.input.mouse.position,
            .wheel = engine.input.mouse.wheel,
            .frame = engine.frame_index,
        }, .init(0, 0, @floatFromInt(size.width), @floatFromInt(size.height)));
        defer self.ctx.end();
        // GAME: its world, mixer, navigation, animation and physics reports join these.
        try self.overlay.describe(&self.ctx, engine, .{ .renderer = renderer, .world3d = world });
    }
    fn draw(self: *Panels, engine: *app.Engine, renderer: *render2d.Renderer) !void {
        if (self.open) try app.drawUi(&self.ctx.list, renderer, self.font(engine, renderer), .screen, .{ .layer = 1 });
    }

    /// `foundry:fonts.debug`'s glyph layout, before its texture is resident.
    fn plain() render2d.BitmapFont {
        return .{ .glyphs = .{ .texture = .none, .uv = .{}, .size_px = .{} }, .cell = .{ .width = 8, .height = 8 }, .columns = 16, .glyph_count = 95 };
    }
    fn style(f: app.UiFont) ui.Style {
        return .{
            .font = f.metrics(),
            .text_scale = 1,
            .line_height = 14,
            .padding = .init(6, 4),
            .spacing = 3,
            .separator_thickness = 1,
            .text = .linear(0.5, 0.83, 1, 1),
            .text_dim = .linear(0.19, 0.3, 0.4, 1),
            .surface = .linear(0, 0, 0, 0.67),
            .control = .linear(0.013, 0.021, 0.038, 0.86),
            .control_hot = .linear(0.032, 0.061, 0.115, 0.92),
            .control_active = .linear(0.08, 0.155, 0.283, 1),
            .accent = .linear(0.188, 0.578, 1, 1),
        };
    }
};

test {
    _ = @import("state.zig");
    _ = @import("events.zig");
    _ = @import("intent.zig");
    _ = @import("figure.zig");
    _ = @import("settings.zig");
    _ = @import("packages.zig");
    _ = @import("timing.zig");
    _ = @import("level.zig");
    _ = @import("parade.zig");
    _ = @import("level_tests.zig");
    _ = @import("body_records.zig");
    _ = @import("body.zig");
    _ = @import("climb.zig");
    _ = @import("camera.zig");
    _ = @import("body_tests.zig");
    _ = @import("camera_tests.zig");
    _ = @import("tower_tour_tests.zig");
    _ = @import("game_records.zig");
    _ = @import("tide.zig");
    _ = @import("lift.zig");
    _ = @import("weights.zig");
    _ = @import("sextons.zig");
    _ = @import("crabs.zig");
    _ = @import("game.zig");
    _ = @import("world_save.zig");
    _ = @import("scripted.zig");
    _ = @import("game_tests.zig");
    _ = @import("tower_tests.zig");
}
