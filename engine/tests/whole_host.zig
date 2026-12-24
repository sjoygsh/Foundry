//! A host that lends the table everything it can, over one compiled package: what a mod is attacked
//! from and a client is toured through (`public-api-v10.md` §14.2). Null platform, stepped audio,
//! the selected device, and the real background pool.
//!
//! Ticks and frames run in the order `foundry.h` and `host.zig` ask of a host.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const physics = @import("physics3d");
const platform = @import("platform");
const render = @import("render3d");
const render2d = @import("render2d");
const rhi = @import("rhi");
const scene = @import("scene");
const ui = @import("ui");

const animation = @import("abi_animation.zig");
const models = @import("model_content.zig");
const sequencing = @import("music_sequencing.zig");

const gpa = std.testing.allocator;
const id = models.id;
const Vec3 = core.math.Vec3;

pub const Engine = app.EngineOf(platform.null_backend.Platform, rhi.Device);
pub const Mixer = audio.MixerOf(platform.null_backend.Platform);
pub const Music = audio.MusicOf(Mixer);
pub const Host = abi.HostWithMixer(Engine, Mixer);
pub const Camera = render.Camera;
pub const api = abi.TableOf(Host).v10;

pub const viewport: core.math.Rect = .init(0, 0, 640, 360);
const tick_ns = 16_666_667;
const tick_seconds: f32 = 1.0 / 60.0;
const buffer_frames = 800;

const everything =
    \\foundry:material demo:materials.spark { shading foundry:shading.particle  alpha_mode "blend" }
    \\foundry:particle_emitter demo:fx.sparks { material demo:materials.spark  capacity 64  rate 64  lifetime { min 1 max 1 }  speed { min 0 max 1 } }
    \\foundry:light demo:lights.lamp { kind "spot" color { r 1 g 0.8 b 0.6 } intensity 40 range 8 inner_cone 0.3 outer_cone 0.6 casts_shadow true source_radius 0.05 }
    \\foundry:model demo:models.lamp { slots [] parts [] lights [ { light demo:lights.lamp translation { x 0 y 2 z 0 } rotation { x 0 y 0 z 0 w 1 } } ] }
    \\foundry:environment demo:environments.dusk { kind "gradient" zenith { r 1 g 0.2 b 0.1 l 0.5 } horizon { r 1 g 0.2 b 0.1 l 0.5 } ground { r 1 g 0.2 b 0.1 l 0.5 } size 16 }
    \\foundry:tone demo:tones.auto { exposure { mode "auto" ev100 6 min_ev100 -4 max_ev100 12 speed_up 3 speed_down 1 } }
    \\
    \\foundry:collision_mesh demo:c.yard { source "yard.fcol" }
    \\foundry:nav_area demo:a.mud { cost 4 }
    \\foundry:nav_mesh demo:nav.yard { sources [ demo:c.yard ]
    \\    agent_radius 0.3 agent_height 1.8 agent_climb 0.35 agent_slope 0.785398
    \\    volumes [ { area demo:a.mud min { x 1 y 0 z 1 } max { x 2 y 1 z 2 } } ]
    \\    links [ { kind "drop" from { x 1 y 0 z 1 } to { x 3 y 0 z 1 } } ] }
    \\
    \\foundry:audio_bus demo:bus.master { }
    \\foundry:audio_bus demo:bus.world { parent demo:bus.master gain 0.5 effects [ demo:fx.muffle ] }
    \\foundry:audio_bus demo:bus.music { parent demo:bus.master }
    \\foundry:audio_filter demo:fx.muffle { shape "lowpass" frequency 800 }
    \\foundry:audio_filter demo:fx.open { shape "lowpass" frequency 8000 }
    \\foundry:audio_attenuation demo:att.near { min_distance 1 max_distance 20 }
    \\foundry:sound demo:sound.hum { source "hum.wav" bus demo:bus.world }
    \\foundry:sound demo:sound.tune { source "tune.wav" bus demo:bus.music }
    \\foundry:sound demo:sound.sting { source "sting.wav" bus demo:bus.music }
    \\foundry:music_playlist demo:music.calm { tracks [ demo:sound.tune ] crossfade 0.01 resume true }
    \\foundry:music_playlist demo:music.chase { tracks [ demo:sound.tune ] crossfade 0.01 gain 0.5 }
    \\foundry:music_stinger demo:music.caught { sound demo:sound.sting duck 0.5 }
    \\
    \\foundry:locale demo:locale.en { tag "en" name "English" decimal "." group "," plural [ { category "one" rule "i = 1 and v = 0" } ] }
    \\foundry:locale demo:locale.ka { tag "ka" name "ქართული" decimal "," group "." fonts [ demo:fonts.georgian ] plural [ { category "one" rule "n = 1" } ] }
    \\foundry:string_table demo:strings.en { domain demo:words locale "en" base true messages [
    \\    { key "lamps" text "{n, plural, one {A} other {AA}}" } { key "more" text "More" } ] }
    \\foundry:string_table demo:strings.ka { domain demo:words locale "ka" messages [ { key "more" text "აბა" } ] }
    \\foundry:ui_layout demo:layouts.panel { strings demo:words root "panel" focus "more" nodes [
    \\    { name "panel" kind "stack" anchor "top_left" width 300 align "stretch" }
    \\    { name "title" parent "panel" kind "label" text "@title" }
    \\    { name "more" parent "panel" kind "button" text "#more" }
    \\    { name "bright" parent "panel" kind "slider" text "A" min 0 max 1 step 0.25 }
    \\    { name "loud" parent "panel" kind "checkbox" text "B" }
    \\    { name "hue" parent "panel" kind "dropdown" }
    \\    { name "who" parent "panel" kind "text_field" text "B" }
    \\    { name "done" parent "panel" kind "progress" }
    \\    { name "rows" parent "panel" kind "repeat" }
    \\    { name "row" parent "rows" kind "button" text "@row" }
    \\ ] }
    \\
    \\foundry:input_context demo:context.play { priority 10 }
    \\foundry:input_context demo:context.menu { priority 20 blocks true }
    \\foundry:input_action demo:action.jump { kind "button" contexts [ demo:context.play ] bindings [ { source "key.space" } { source "pad.south" } ] }
    \\foundry:input_action demo:action.use { kind "button" contexts [ demo:context.play ] bindings [ { source "key.e" } ] }
    \\foundry:input_action demo:action.move { kind "vector" contexts [ demo:context.play ] bindings [ { source "pad.left_stick" } ] }
    \\
;

/// Every ID the package declares, right kind or wrong for whatever is asked of it.
pub const ids = [_][]const u8{
    "demo:hero",              "demo:set",            "demo:set.peg",         "demo:set.bad",    "demo:machine",     "demo:models.pair",
    "demo:materials.crate",   "demo:textures.crate", "demo:materials.spark", "demo:fx.sparks",  "demo:lights.lamp", "demo:models.lamp",
    "demo:environments.dusk", "demo:tones.auto",     "demo:c.yard",          "demo:a.mud",      "demo:nav.yard",    "demo:bus.master",
    "demo:bus.world",         "demo:fx.muffle",      "demo:fx.open",         "demo:att.near",   "demo:sound.hum",   "demo:sound.tune",
    "demo:music.calm",        "demo:music.chase",    "demo:music.caught",    "demo:fonts.body", "demo:words",       "demo:layouts.panel",
    "demo:context.play",      "demo:context.menu",   "demo:action.jump",     "demo:action.use", "demo:action.move", "demo:meshes.gone",
    "demo:nothing",           "foundry:shading.lit", "demo:models.no_slot",  "demo:event.step", "demo:locale.ka",   "demo:clips.walk",
};

pub const words = [_][]const u8{
    "",      "en",   "ka",   "lamps", "more", "title", "bright", "loud", "hue",   "who",       "done",  "rows",      "row",
    "n",     "idle", "walk", "speed", "head", "only",  "panel",  "A",    "AB\nC", "key.space", "key.w", "pad.south", "pad.left_stick",
    "none",
    "აბა",
    "going",
};

/// Content a call of this name can use. The rest of the package is what it cannot.
pub fn fitting(call: []const u8) []const []const u8 {
    for (contents) |row| if (std.mem.startsWith(u8, call, row[0])) return row[1];
    return &ids;
}

pub fn fittingWords(call: []const u8) []const []const u8 {
    for (sayings) |row| if (std.mem.startsWith(u8, call, row[0])) return row[1];
    return &words;
}

/// By the start of a call's name; the first that matches. An empty one is no ID at all.
const Row = struct { []const u8, []const []const u8 };
const contents = [_]Row{
    .{ "nav_mesh_build", &.{"demo:nav.yard"} },
    .{ "nav_crowd_set_area_cost", &.{"demo:a.mud"} },
    .{ "animator_add", &.{ "demo:set", "demo:machine", "" } },
    .{ "render3d_instance_create_ex", &.{ "demo:hero", "demo:models.pair", "demo:models.lamp" } },
    .{ "render3d_instance", &.{ "demo:materials.crate", "" } },
    .{ "runtime_material", &.{ "foundry:shading.lit", "" } },
    .{ "particles", &.{"demo:fx.sparks"} },
    .{ "frame_environment", &.{ "demo:environments.dusk", "" } },
    .{ "frame_tone", &.{ "demo:tones.auto", "" } },
    .{ "physics3d", &.{ "", "demo:c.yard" } },
    .{ "audio_bus", &.{ "demo:bus.world", "demo:bus.music" } },
    .{ "audio_effect", &.{ "demo:bus.world", "demo:fx.open" } },
    .{ "audio", &.{ "demo:sound.hum", "demo:sound.sting" } },
    .{ "music_stinger", &.{"demo:music.caught"} },
    .{ "music", &.{ "demo:music.calm", "demo:music.chase" } },
    .{ "render_", &.{"demo:fonts.body"} },
    .{ "string_format", &.{"demo:words"} },
    .{ "ui_screen_open", &.{"demo:layouts.panel"} },
    .{ "input_context", &.{ "demo:context.menu", "demo:context.play" } },
    .{ "input_binding", &.{ "demo:action.jump", "demo:action.use" } },
    .{ "asset", &.{ "demo:textures.crate", "demo:sound.hum" } },
};
const sayings = [_]Row{
    .{ "animator_param", &.{"speed"} },
    .{ "animator_play", &.{ "walk", "idle" } },
    .{ "render3d_instance_aim", &.{ "look", "head" } },
    .{ "string_format", &.{ "more", "lamps", "n" } },
    .{ "locale_choose", &.{ "en", "ka" } },
    .{ "ui_screen", &.{ "title", "more", "bright", "loud", "hue", "who", "done", "rows", "row" } },
    .{ "input_binding", &.{ "key.w", "key.space", "pad.south" } },
};

pub const Whole = struct {
    stack: *models.Stack,
    path: []u8,
    env: [3]platform.os.EnvVar,
    engine: *Engine,
    renderer: render2d.Renderer,
    camera: render2d.Camera2D = .{ .viewport = viewport },
    context: ui.Context,
    rigs: asset.Rigs,
    world: scene.World,
    collision: physics.World = .{},
    geometry: render.Geometry,
    set: render.Instances,
    particles: render.Particles,
    mixer: *Mixer,
    music: Music,
    sources: app.InputSources,
    fired: [16]scene.animation.Fired = undefined,
    events: scene.animation.Events = undefined,
    host: Host = .{},
    ticks: u64 = 0,
    /// Run in each frame between the mods' turn and its end, and what it is for.
    drawn_2d: usize = 0,
    ui_commands: usize = 0,
    stats: render.Stats = undefined,
    /// Where the next frame is read back to, if anywhere.
    pixels: ?*models.Pixels = null,
    /// Every sample heard, both channels, if anywhere is given for them.
    heard: ?*std.ArrayList(f32) = null,

    pub fn init(policy: ?abi.PolicySource) !*Whole {
        const stack = try models.Stack.init(1);
        errdefer stack.deinit();
        try models.installRecords(stack);
        try animation.installFigure(stack);
        try stack.write("everything.fdt", everything);
        inline for (.{ .{ "hum.wav", 48_000, 7 }, .{ "tune.wav", 96_000, 90 }, .{ "sting.wav", 2_000, 0 } }) |sound| {
            const wav = try sequencing.wavBytes(gpa, sound[1], sound[2]);
            defer gpa.free(wav);
            try stack.install(sound[0], wav);
        }
        inline for (.{ .{ "fonts/body.ttf", asset.sfnt_fixture.basic() }, .{ "fonts/georgian.ttf", asset.sfnt_fixture.georgian() } }) |face| {
            const ttf = try asset.sfnt_fixture.build(gpa, face[1]);
            defer gpa.free(ttf);
            try stack.write(face[0], ttf);
        }
        const ground = [4]Vec3{ .init(0, 0, 0), .init(0, 0, 6), .init(12, 0, 6), .init(12, 0, 0) };
        const yard = try asset.collision_mesh.write(gpa, &ground, &.{ 0, 1, 2, 0, 2, 3 });
        defer gpa.free(yard);
        try stack.install("yard.fcol", yard);
        errdefer for (stack.diags.items.items) |d| std.debug.print("{s}\n", .{d.message});
        try stack.build();
        try stack.writeUnder(stack.out, "demo.fpk", stack.bytes.items);

        const w = try gpa.create(Whole);
        errdefer gpa.destroy(w);
        w.* = .{
            .stack = stack,
            .path = try platform.os.joinPath(gpa, &.{ stack.out, "user" }),
            .env = undefined,
            .engine = undefined,
            .renderer = undefined,
            .context = undefined,
            .rigs = .init(gpa, &stack.assets),
            .world = undefined,
            .geometry = undefined,
            .set = try .init(gpa, .default),
            .particles = try .init(gpa, &stack.renderer, &stack.content, .default),
            .mixer = undefined,
            .music = undefined,
            .sources = undefined,
        };
        for (&w.env, [_][]const u8{ "HOME", "XDG_DATA_HOME", "APPDATA" }) |*slot, name| slot.* = .{ .name = name, .value = w.path };
        const engine = try Engine.init(gpa, .{
            .headless = true,
            .hot_reload = false,
            .env = &w.env,
            .app_name = "whole-host",
            .content_dir = stack.out,
            .content = &.{.{ .file = "demo.fpk", .root = "." }},
            .background_workers = 2,
            .log_capture = null,
        });
        w.engine = engine;
        w.renderer = try .init(gpa, engine.gpu, .{ .quads_per_buffer = 64 });
        try engine.assets.registerLoader(gpa, render2d.textureLoader(&w.renderer));
        engine.assets.registerLoader(gpa, asset.collisionMeshLoader()) catch |err| if (err != error.DuplicateLoader) return err;
        w.context = .init(gpa, .{
            .font = .{ .cell = .init(8, 8) },
            .line_height = 14,
            .padding = .init(4, 4),
            .spacing = 2,
            .text = .white,
            .text_dim = .white,
            .surface = .black,
            .control = .white,
            .control_hot = .white,
            .control_active = .white,
            .accent = .white,
        });
        w.world = .init(gpa, &engine.schemas, .default);
        _ = try w.world.enableHierarchy();
        _ = try w.world.enableAnimation();
        _ = try w.world.registerSystem(scene.hierarchy.system());
        w.geometry = .init(gpa, &stack.content, engine.tasks(), .{});
        w.set.geometry = &w.geometry;
        w.mixer = try .init(gpa, engine.platform, &engine.assets, .{ .channels = 2, .sample_rate = 48_000, .buffer_frames = buffer_frames, .voices = 24 });
        try engine.assets.registerLoader(gpa, w.mixer.soundLoader());
        try w.mixer.useMix(id("demo:bus.master"));
        w.music = .init(gpa, w.mixer, &engine.assets, .{});
        w.sources = engine.inputSources();
        w.events = .{ .buffer = &w.fired };
        _ = try w.collision.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(20, 0.5, 20) } }, .pose = .at(.init(0, -0.5, 0)), .layer = 1, .mask = ~@as(u32, 0), .user = 999 });
        try engine.actions.enable(id("demo:context.play"));
        try engine.setLocale("en");
        w.host = .{
            .engine = engine,
            .world = &w.world,
            .renderer = &w.renderer,
            .camera = &w.camera,
            .render3d_content = &stack.content,
            .render3d_instances = &w.set,
            .render3d_particles = &w.particles,
            .collision3d = &w.collision,
            .collision3d_allocator = gpa,
            .ui_context = &w.context,
            .ui_input = .{},
            .input = &w.sources,
            .mixer = w.mixer,
            .music = &w.music,
            .tasks = engine.tasks(),
            .tasks_allocator = gpa,
            .rigs = &w.rigs,
            .animator_events = &w.events,
            .calls_frames = true,
            .info = engine.hostInfo(id("demo:content")),
            .policy = policy,
        };
        w.host.bind();
        return w;
    }

    pub fn deinit(w: *Whole) void {
        w.host.unbind();
        w.music.deinit();
        w.mixer.shutdown();
        w.context.deinit();
        w.particles.deinit();
        w.set.deinit(&w.stack.content);
        w.geometry.deinit();
        w.rigs.deinit();
        w.world.deinit();
        w.collision.deinit(gpa);
        _ = w.engine.assets.unregisterLoader(gpa, asset.schemas.texture.id);
        _ = w.engine.assets.unregisterLoader(gpa, asset.schemas.sound.id);
        w.renderer.deinit();
        w.mixer.deinit();
        w.engine.deinit();
        w.stack.deinit();
        gpa.free(w.path);
        gpa.destroy(w);
    }

    /// One tick and one frame of a game, mods' turns in both.
    pub fn frame(w: *Whole) !void {
        w.engine.beginFrame();
        while (w.engine.nextStep()) |_| {}
        try w.tick();
        try w.draw();
        w.engine.endFrame();
    }

    pub fn tick(w: *Whole) !void {
        w.host.pump();
        w.events = .{ .buffer = &w.fired };
        _ = try scene.animation.advance(&w.world, scene.animation.rigSource(&w.rigs), tick_seconds, .{ .events = &w.events });
        w.world.update(.{ .tick = w.ticks, .delta = .{ .ns = tick_ns } });
        try w.particles.step(w.ticks, tick_seconds, core.jobs.serial);
        w.ticks += 1;
    }

    pub fn draw(w: *Whole) !void {
        w.context.begin(.{}, viewport);
        try w.renderer.begin(.{ .camera = w.camera });
        w.host.frame(.{ .extent = .{ .x = viewport.w, .y = viewport.h }, .delta = tick_seconds, .alpha = 0.5 });
        w.context.end();
        w.drawn_2d = w.renderer.batcher.items.items.len;
        w.ui_commands = w.context.list.commands.items.len;

        var budget: core.tasks.Budget = .unlimited;
        w.geometry.pump(&budget);
        w.host.prepareFrame(0.5);
        var view: render.FrameView = .{
            .camera = w.host.heldCamera() orelse .{ .position = .init(0, 1, 3), .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 50 },
            .target_size = .{ .width = models.target_size, .height = models.target_size },
            .clear_color = .{ 0, 0, 1, 1 },
            .exposure_ev100 = 0.5,
        };
        w.host.applyLook(&view, tick_seconds);
        try w.particles.prepare(view, core.jobs.serial);
        try w.stack.renderer.begin(view);
        try w.set.submit(&w.stack.content, &w.stack.renderer);
        try w.particles.draw();
        try w.stack.finish(w.pixels);
        try std.testing.expectEqual(@as(usize, 0), w.stack.violations());
        w.stats = w.stack.renderer.frameStats();

        const samples = try w.engine.platform.stepAudio(w.mixer.device, buffer_frames);
        for (samples) |sample| try std.testing.expect(std.math.isFinite(sample));
        if (w.heard) |heard| try heard.appendSlice(gpa, samples);
        w.mixer.update();
        w.music.update();
    }

    /// Copies a built library into the package's own directory, for the real loader to open.
    pub fn stage(w: *Whole, built: []const u8, native: []const u8) !void {
        const name = try abi.libraryFileNameAlloc(gpa, native);
        defer gpa.free(name);
        const rel = try std.fmt.allocPrint(gpa, "native/{s}", .{name});
        defer gpa.free(rel);
        const bytes = try w.stack.os.readFile(gpa, built, 64 << 20);
        defer gpa.free(bytes);
        try w.stack.writeUnder(w.stack.out, rel, bytes);
    }

    /// Loads a staged library as `who`, and says whether its init was accepted.
    pub fn load(w: *Whole, loader: *abi.NativeLoaderOf(Host), who: []const u8, native: []const u8) !bool {
        try loader.load(&.{.{ .id = id(who), .name = who, .base_dir = w.stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = native }}, &w.stack.diags);
        return w.host.modId(loader.loaded.getLast().self) != null;
    }
};

test "abi_hostile: a host with everything lent runs, and gives everything back" {
    const w = try Whole.init(null);
    defer w.deinit();
    for (0..3) |_| try w.frame();
    // Nothing of this host's is missing: only these groups are not lent to a mod here.
    inline for (.{ "engine", "world", "renderer", "camera", "render3d_content", "render3d_instances", "render3d_particles", "collision3d", "ui_context", "input", "mixer", "music", "tasks", "rigs", "animator_events", "info" }) |name| {
        try std.testing.expect(@field(w.host, name) != null);
    }
}
