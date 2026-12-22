//! M48 Step 5: a mod's particles and lights, and the look while it holds it
//! (`public-api-v10.md` §5, §6). The exit is C's, read back: its light casts only with the grant,
//! and its sky ends with its hold. **The readbacks prove something only on a real backend:**
//! `zig build abi-v10-test -Drhi=metal`.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const mod = @import("mod");
const render = @import("render3d");
const rhi = @import("rhi");

const models = @import("model_content.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const api = abi.TableOf(abi.Host).v10;
const d3 = abi.public3d;
const e = abi.effects_types;
const id = models.id;
const Mat4 = core.math.Mat4;
const look = @intFromEnum(mod.Grant.look);

const records =
    \\foundry:material demo:materials.spark { shading foundry:shading.particle  alpha_mode "blend" }
    \\foundry:particle_emitter demo:fx.sparks { material demo:materials.spark  capacity 64  rate 64  lifetime { min 1 max 1 }  speed { min 0 max 0 } }
    \\foundry:particle_emitter demo:fx.tiny { material demo:materials.spark  capacity 4  rate 4 }
    \\foundry:light demo:lights.lamp { kind "spot" color { r 1 g 0.8 b 0.6 } intensity 40 range 8 inner_cone 0.3 outer_cone 0.6 casts_shadow true source_radius 0.05 }
    \\foundry:light demo:lights.fill { kind "point" color { r 1 g 1 b 1 } intensity 10 range 4 }
    \\foundry:model demo:models.lamp {
    \\ slots [] parts []
    \\ lights [
    \\  { light demo:lights.lamp translation { x 0 y 2 z 0 } rotation { x 0 y 0 z 0 w 1 } }
    \\  { light demo:lights.fill translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } }
    \\ ]
    \\}
    \\foundry:model demo:models.dark { slots [] parts [] }
    \\foundry:environment demo:environments.dusk { kind "gradient" zenith { r 1 g 0.2 b 0.1 l 0.5 } horizon { r 1 g 0.2 b 0.1 l 0.5 } ground { r 1 g 0.2 b 0.1 l 0.5 } size 16 }
    \\foundry:environment demo:environments.night { kind "gradient" zenith { r 0 g 0.2 b 0.1 l 0.1 } horizon { r 0 g 0.2 b 0.1 l 0.1 } ground { r 0 g 0.2 b 0.1 l 0.1 } size 16 }
    \\foundry:environment demo:environments.broken { kind "faces" size 16 faces [ demo:models.dark demo:models.dark demo:models.dark demo:models.dark demo:models.dark demo:models.dark ] }
    \\foundry:tone demo:tones.fixed { curve "agx" exposure { ev100 3 } }
    \\foundry:tone demo:tones.auto { exposure { mode "auto" ev100 6 min_ev100 -4 max_ev100 12 speed_up 3 speed_down 1 } }
    \\foundry:tone demo:tones.plain { }
    \\foundry:tone demo:tones.broken { grade demo:models.dark }
;

/// `a:mod` may do everything here, within small limits; `b:mod` nothing.
fn policyFor(_: ?*anyopaque, who: core.ContentId) abi.Policy {
    return if (who.eql(id("a:mod"))) .{
        .grants = .initMany(&.{ .look, .shadows }),
        .limits = .{ .lights = 3, .casting_lights = 1, .emitters = 2, .particles = 100 },
    } else .{};
}

const Pixels = [models.target_size * models.target_size * 4]u8;

const Fixture = struct {
    stack: *models.Stack,
    geometry: render.Geometry,
    set: render.Instances,
    particles: render.Particles,
    host: abi.Host = .{},
    a: abi.Mod = .none,
    b: abi.Mod = .none,

    fn init() !*Fixture {
        const stack = try models.Stack.init(1);
        errdefer stack.deinit();
        try stack.write("content.fdt", records);
        try stack.build();
        const f = try t.allocator.create(Fixture);
        f.* = .{ .stack = stack, .geometry = undefined, .set = try .init(t.allocator, .default), .particles = try .init(t.allocator, &stack.renderer, &stack.content, .default) };
        f.geometry = .init(t.allocator, &stack.content, core.tasks.immediate, .{});
        f.set.geometry = &f.geometry;
        f.host = .{ .render3d_content = &stack.content, .render3d_instances = &f.set, .render3d_particles = &f.particles, .policy = .{ .of = &policyFor } };
        f.host.bind();
        f.a = try f.host.issueMod(id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(id("b:mod"), "b:mod");
        return f;
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.particles.deinit();
        f.set.deinit(&f.stack.content);
        f.geometry.deinit();
        f.stack.deinit();
        t.allocator.destroy(f);
    }

    fn view() render.FrameView {
        return .{
            .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 },
            .target_size = .{ .width = models.target_size, .height = models.target_size },
            .clear_color = .{ 0, 0, 1, 1 },
            .exposure_ev100 = 0.5,
        };
    }

    /// One frame as a host draws it, the held look over its own, after `own`, its one light.
    fn frame(f: *Fixture, own: ?render.Light, pixels: ?*Pixels) !render.Stats {
        var budget: core.tasks.Budget = .unlimited;
        f.geometry.pump(&budget);
        var given = view();
        f.host.applyLook(&given, 1.0 / 60.0);
        try f.particles.prepare(given, core.jobs.serial);
        try f.stack.renderer.begin(given);
        if (own) |light| try f.stack.renderer.addLight(light);
        try f.set.submit(&f.stack.content, &f.stack.renderer);
        try f.particles.draw();
        try f.stack.finish(pixels);
        try t.expectEqual(@as(usize, 0), f.stack.violations());
        return f.stack.renderer.frameStats();
    }

    fn load(f: *Fixture, loader: *abi.NativeLoaderOf(abi.Host), who: []const u8) !void {
        const name = try abi.libraryFileNameAlloc(t.allocator, "effects_client");
        defer t.allocator.free(name);
        const rel = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
        defer t.allocator.free(rel);
        const bytes = try f.stack.os.readFile(t.allocator, options.effects_client_path, 64 << 20);
        defer t.allocator.free(bytes);
        try f.stack.writeUnder(f.stack.out, rel, bytes);
        try loader.load(&.{.{ .id = id(who), .name = who, .base_dir = f.stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "effects_client" }}, &f.stack.diags);
        try t.expect(f.host.modId(loader.loaded.items[0].self) != null);
    }
};

/// Green, which no surface format moves.
fn green(pixels: *const Pixels, x: usize, y: usize) u8 {
    return pixels[(y * models.target_size + x) * 4 + 1];
}

test "abi_effects: a C mod's light casts only with the grant, and its sky ends with its hold" {
    for ([_][]const u8{ "a:mod", "b:mod" }, [_]bool{ true, false }) |who, granted| {
        const f = try Fixture.init();
        defer f.deinit();
        var loader = abi.NativeLoaderOf(abi.Host).init(t.allocator, &f.host);
        defer loader.deinit();
        try f.load(&loader, who);
        const item = &loader.loaded.items[0];
        const lamp = item.library.symbol(*const fn (abi.Bool) callconv(.c) R, "effects_client_lamp").?;
        const sky = item.library.symbol(*const fn (core.ContentId) callconv(.c) R, "effects_client_sky").?;
        const endSky = item.library.symbol(*const fn () callconv(.c) R, "effects_client_end_sky").?;
        const sparks = item.library.symbol(*const fn () callconv(.c) u32, "effects_client_sparks").?;
        const scope = f.host.enterCaller(item.self);
        defer scope.restore();

        // On the wall, where the lamp throws the small quad's shadow, and beside it.
        const shaded: [2]usize = .{ 16, 18 };
        const open: [2]usize = .{ 25, 18 };
        var plain: Pixels = undefined;
        try t.expectEqual(R.ok, lamp(0));
        try t.expectEqual(@as(u32, 0), (try f.frame(null, &plain)).shadow_tiles);
        if (rhi.backend != .null) try t.expect(green(&plain, shaded[0], shaded[1]) > 60);

        try t.expectEqual(if (granted) R.ok else R.refused, lamp(1));
        var cast: Pixels = undefined;
        const stats = try f.frame(null, &cast);
        try t.expectEqual(granted, stats.shadow_tiles != 0);
        try t.expectEqual(@as(u64, @intFromBool(granted)), f.host.used(item.self, .casting_lights));
        if (rhi.backend != .null) {
            if (granted) try t.expect(green(&cast, shaded[0], shaded[1]) < 10) else try t.expectEqualSlices(u8, &plain, &cast);
            try t.expectEqual(green(&plain, open[0], open[1]), green(&cast, open[0], open[1]));
        }

        try t.expectEqual(if (granted) R.ok else R.refused, sky(id("demo:environments.dusk")));
        var dusk: Pixels = undefined;
        _ = try f.frame(null, null); // asked for in one frame, and in force from the next
        const lit = try f.frame(null, &dusk);
        try t.expectEqual(granted, lit.sky_drawn);
        if (rhi.backend != .null) try t.expectEqual(granted, green(&dusk, 0, 0) != green(&cast, 0, 0));
        // Everything as it was before, the light on the wall included.
        try t.expectEqual(if (granted) R.ok else R.not_found, endSky());
        var after: Pixels = undefined;
        try t.expectEqual(@as(?core.ContentId, null), (try f.frame(null, &after)).environment);
        if (rhi.backend != .null) try t.expectEqualSlices(u8, &cast, &after);
        try t.expectEqual(@as(u32, 0), f.stack.content.environments.count());

        // Sixty-four a second, for half a second, on the host's tick.
        for (0..32) |i| try f.particles.step(i, 1.0 / 64.0, core.jobs.serial);
        try t.expectEqual(@as(u32, 32), sparks());
        f.host.refuseMod(item.self);
        try t.expectEqual(@as(u32, 0), f.particles.emitters.count() + f.set.lights.count());
    }
}

fn at(x: f32, y: f32, z: f32) d3.Mat4 {
    return @bitCast(Mat4.translation(.init(x, y, z)));
}

test "abi_effects: emitters are refused, limited, run on the host's tick and are their owner's" {
    const f = try Fixture.init();
    defer f.deinit();
    const here = at(0, 0, -3);
    var bad = here;
    bad.elements[12] = std.math.nan(f32);
    var mine: [2]e.Emitter = @splat(.none);
    var theirs: e.Emitter = .none;
    {
        const other = f.host.enterCaller(f.b);
        defer other.restore();
        try t.expectEqual(R.ok, api.particles_create(f.b, id("demo:fx.sparks"), &here, 0, &theirs));
    }
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const out = &mine[0];
    try t.expectEqual(R.refused, api.particles_create(f.b, id("demo:fx.sparks"), &here, 0, out));
    try t.expectEqual(R.invalid_handle, api.particles_create(.none, id("demo:fx.sparks"), &here, 0, out));
    try t.expectEqual(R.not_found, api.particles_create(f.a, id("demo:fx.absent"), &here, 0, out));
    try t.expectEqual(R.invalid_argument, api.particles_create(f.a, id("demo:materials.spark"), &here, 0, out));
    try t.expectEqual(R.invalid_argument, api.particles_create(f.a, id("demo:fx.sparks"), &bad, 0, out));
    try t.expectEqual(R.invalid_argument, api.particles_create(f.a, id("demo:fx.sparks"), null, 0, out));
    try t.expectEqual(R.ok, api.particles_create(f.a, id("demo:fx.sparks"), &here, 0, out));
    // Sixty-four each: two pass the hundred particles, though not the two emitters.
    try t.expectEqual(R.limit, api.particles_create(f.a, id("demo:fx.sparks"), &here, 1, &mine[1]));
    // A third that would fit among the particles is one emitter too many.
    try t.expectEqual(R.ok, api.particles_create(f.a, id("demo:fx.tiny"), &here, 1, &mine[1]));
    var third: e.Emitter = .none;
    try t.expectEqual(R.limit, api.particles_create(f.a, id("demo:fx.tiny"), &here, 2, &third));
    try t.expectEqual(R.ok, api.particles_destroy(mine[1]));
    try t.expectEqual([2]u64{ 1, 64 }, .{ f.host.used(f.a, .emitters), f.host.used(f.a, .particles) });

    for ([_]R{ api.particles_play(theirs), api.particles_stop(theirs), api.particles_clear(theirs), api.particles_destroy(theirs), api.particles_set_transform(theirs, &here) }) |answer| try t.expectEqual(R.refused, answer);
    var count: u32 = 9;
    try t.expectEqual(R.refused, api.particles_count(theirs, &count));
    try t.expectEqual(R.invalid_argument, api.particles_set_transform(mine[0], &bad));

    const step = struct {
        fn run(set: *render.Particles, from: usize, to: usize) !void {
            for (from..to) |i| try set.step(i, 1.0 / 64.0, core.jobs.serial);
        }
    }.run;
    try step(&f.particles, 0, 16);
    try t.expectEqual(R.ok, api.particles_count(mine[0], &count));
    try t.expectEqual(@as(u32, 16), count);
    try t.expectEqual(@as(u32, 32), (try f.frame(null, null)).particles);
    try t.expectEqual(R.ok, api.particles_stop(mine[0]));
    try step(&f.particles, 16, 24);
    try t.expectEqual(R.ok, api.particles_count(mine[0], &count));
    try t.expectEqual(@as(u32, 16), count);
    try t.expectEqual(R.ok, api.particles_clear(mine[0]));
    try step(&f.particles, 24, 25);
    try t.expectEqual(R.ok, api.particles_count(mine[0], &count));
    try t.expectEqual(@as(u32, 0), count);
    try t.expectEqual(R.ok, api.particles_play(mine[0]));
    try step(&f.particles, 25, 29);
    try t.expectEqual(R.ok, api.particles_count(mine[0], &count));
    try t.expectEqual(@as(u32, 4), count);
    const moved = at(1, 2, -5);
    try t.expectEqual(R.ok, api.particles_set_transform(mine[0], &moved));
    const handle = mine[0].unwrap(render.ParticleEmitterHandle);
    try t.expectEqual(@as(f32, -5), f.particles.emitters.getConst(handle).?.transform.cols[3][2]);

    // The other mod's goes on, and this one's room comes back.
    try t.expectEqual(R.ok, api.particles_destroy(mine[0]));
    try t.expectEqual(R.invalid_handle, api.particles_destroy(mine[0]));
    try t.expectEqual(R.invalid_handle, api.particles_count(mine[0], &count));
    try t.expectEqual(@as(u64, 0), f.host.used(f.a, .particles));
    try t.expectEqual(R.ok, api.particles_create(f.a, id("demo:fx.sparks"), &here, 1, &mine[1]));
    try t.expectEqual(@as(u32, 29), f.particles.liveCount(theirs.unwrap(render.ParticleEmitterHandle)).?);
    f.host.render3d_particles = null;
    try t.expectEqual(R.unavailable, api.particles_count(mine[1], &count));
    f.host.render3d_particles = &f.particles;
}

const point: e.LightDesc = .{ .intensity = 10, .range = 4 };

test "abi_effects: a light may leave out the cone it has not got, and casts by grant and by limit" {
    const f = try Fixture.init();
    defer f.deinit();
    var light: [4]d3.Light = @splat(.none);
    var casting = point;
    casting.casts_shadow = 1;
    {
        const other = f.host.enterCaller(f.b);
        defer other.restore();
        try t.expectEqual(R.refused, api.render3d_light_create_ex(f.b, &casting, &light[3]));
        try t.expectEqual(R.ok, api.render3d_light_create_ex(f.b, &point, &light[3]));
        try t.expectEqual(R.refused, api.render3d_light_set_ex(light[3], &casting));
    }
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();

    var bad: [8]e.LightDesc = @splat(point);
    bad[0].size = 64;
    bad[1].kind = 3;
    bad[2].kind = 2; // a spot, and no cone
    bad[3].intensity = std.math.nan(f32);
    bad[4].source_radius = -1;
    bad[5].source_radius = 4; // as large as its reach
    bad[6].reserved[1] = 1;
    bad[7].rotation.w = 0;
    for (&bad) |*desc| try t.expectEqual(R.invalid_argument, api.render3d_light_create_ex(f.a, desc, &light[0]));
    try t.expectEqual(R.refused, api.render3d_light_set_ex(light[3], &point));

    var soft = casting;
    soft.source_radius = 0.2;
    soft.inner_cone = std.math.nan(f32); // a point has none, so it is not read
    try t.expectEqual(R.ok, api.render3d_light_create_ex(f.a, &soft, &light[0]));
    const kept = f.set.lightValue(light[0].unwrap(render.InstanceLightHandle)).?;
    try t.expect(kept.casts_shadow and kept.source_radius == 0.2);
    try t.expectEqual(R.limit, api.render3d_light_create_ex(f.a, &casting, &light[1]));
    try t.expectEqual(R.ok, api.render3d_light_create_ex(f.a, &point, &light[1]));
    try t.expectEqual(R.limit, api.render3d_light_set_ex(light[1], &casting));
    // The one that already casts may be changed and go on casting.
    try t.expectEqual(R.ok, api.render3d_light_set_ex(light[0], &casting));
    // v6's call still changes it, and v6's light cannot cast.
    const old: d3.Light3D = .{ .kind = 1, .color = point.color, .intensity = 5, .range = 4, .inner_cone = 0, .outer_cone = 0.7, .position = point.position, .rotation = point.rotation, .casts_shadow = 0, .reserved = @splat(0) };
    try t.expectEqual(R.ok, api.render3d_light_set(light[0], &old));
    try t.expectEqual(@as(u64, 0), f.host.used(f.a, .casting_lights));
    try t.expectEqual(R.ok, api.render3d_light_set_ex(light[1], &casting));
    try t.expectEqual(R.ok, api.render3d_light_create_ex(f.a, &point, &light[2]));
    try t.expectEqual(R.limit, api.render3d_light_create_ex(f.a, &point, &light[2]));
    try t.expectEqual(R.ok, api.render3d_light_destroy(light[2]));

    // One directional light casts in a frame. The host's came first, so this one only lights.
    var sun = casting;
    sun.kind = 0;
    sun.range = 0;
    try t.expectEqual(R.ok, api.render3d_light_set_ex(light[1], &sun));
    var stats = try f.frame(null, null);
    try t.expectEqual([2]u32{ 3, 0 }, .{ stats.lights, stats.instance_shadows_dropped });
    try t.expect(stats.shadow_cascades != 0);
    stats = try f.frame(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = .identity }, null);
    try t.expectEqual([2]u32{ 4, 1 }, .{ stats.lights, stats.instance_shadows_dropped });
    var public: abi.policy.Render3DStats = .{};
    try t.expectEqual(R.ok, api.render3d_stats(&public));
    try t.expectEqual(@as(u32, 1), public.shadow_lights_dropped);
}

test "abi_effects: a model's lights are made where its instance is, all or none" {
    const f = try Fixture.init();
    defer f.deinit();
    const world = at(5, 0, -1);
    var lights: [3]d3.Light = @splat(.none);
    var count: u32 = 9;
    var theirs: d3.Instance = .none;
    {
        // Without the grant they are made, and none casts.
        const other = f.host.enterCaller(f.b);
        defer other.restore();
        try t.expectEqual(R.ok, api.render3d_instance_create(f.b, id("demo:models.lamp"), &world, &theirs));
        try t.expectEqual(R.ok, api.render3d_model_lights_create(f.b, theirs, &lights, 3, &count));
        try t.expectEqual(@as(u32, 2), count);
        try t.expectEqual([2]u64{ 2, 0 }, .{ f.host.used(f.b, .lights), f.host.used(f.b, .casting_lights) });
        for (lights[0..2]) |light| try t.expectEqual(R.ok, api.render3d_light_destroy(light));
    }
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var lamp: d3.Instance = .none;
    var dark: d3.Instance = .none;
    try t.expectEqual(R.ok, api.render3d_instance_create(f.a, id("demo:models.lamp"), &world, &lamp));
    try t.expectEqual(R.ok, api.render3d_instance_create(f.a, id("demo:models.dark"), &world, &dark));
    try t.expectEqual(R.refused, api.render3d_model_lights_create(f.a, theirs, &lights, 3, &count));
    try t.expectEqual(R.invalid_handle, api.render3d_model_lights_create(f.a, .none, &lights, 3, &count));
    try t.expectEqual(R.invalid_argument, api.render3d_model_lights_create(f.a, lamp, null, 3, &count));
    try t.expectEqual(R.ok, api.render3d_model_lights_create(f.a, dark, null, 0, &count));
    try t.expectEqual(@as(u32, 0), count);
    try t.expectEqual(R.limit, api.render3d_model_lights_create(f.a, lamp, null, 0, &count));
    try t.expectEqual(@as(u32, 2), count);
    try t.expectEqual(R.limit, api.render3d_model_lights_create(f.a, lamp, &lights, 1, &count));
    try t.expectEqual(@as(u32, 0), f.set.lights.count());

    try t.expectEqual(R.ok, api.render3d_model_lights_create(f.a, lamp, &lights, 3, &count));
    const spot = f.set.lightValue(lights[0].unwrap(render.InstanceLightHandle)).?;
    try t.expectEqual([4]f32{ 5, 2, -1, 1 }, spot.world.cols[3]);
    try t.expect(spot.kind == .spot and spot.casts_shadow and spot.source_radius == 0.05);
    // Three is its limit: one more fits, and two do not.
    try t.expectEqual(R.limit, api.render3d_model_lights_create(f.a, lamp, &lights, 3, &count));
    for (lights[0..2]) |light| try t.expectEqual(R.ok, api.render3d_light_destroy(light));

    // The set itself has room for one: the first is made, and goes again.
    f.set.limits.max_lights = 1;
    try t.expectEqual(R.limit, api.render3d_model_lights_create(f.a, lamp, &lights, 3, &count));
    try t.expectEqual(@as(u32, 0), f.set.lights.count());
    f.set.limits.max_lights = 8;
    var flat = world;
    flat.elements[8] = 0;
    flat.elements[9] = 0;
    flat.elements[10] = 0;
    try t.expectEqual(R.ok, api.render3d_instance_set_world(lamp, &flat));
    try t.expectEqual(R.invalid_argument, api.render3d_model_lights_create(f.a, lamp, &lights, 3, &count));
    try t.expectEqual(@as(u32, 0), f.set.lights.count());
}

test "abi_effects: the look needs its hold, replaces only when ready, and leaves nothing behind" {
    var manual: core.tasks.Manual = try .init(t.allocator, 16);
    defer manual.deinit();
    const f = try Fixture.init();
    defer f.deinit();
    f.stack.assets.tasks = manual.tasks();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const dusk = id("demo:environments.dusk");
    const night = id("demo:environments.night");
    try t.expectEqual(R.refused, api.frame_environment_set(f.a, dusk));
    try t.expectEqual(R.refused, api.frame_tone_set(f.a, id("demo:tones.fixed")));
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, look));
    try t.expectEqual(R.refused, api.frame_environment_set(f.b, dusk));
    try t.expectEqual(R.not_found, api.frame_environment_set(f.a, id("demo:environments.absent")));
    try t.expectEqual(R.invalid_argument, api.frame_environment_set(f.a, id("demo:tones.fixed")));
    try t.expectEqual(R.not_found, api.frame_tone_set(f.a, id("demo:tones.absent")));
    try t.expectEqual(R.invalid_argument, api.frame_tone_set(f.a, dusk));

    // The host's own sky until the choice is ready, and the first until the second is.
    try t.expectEqual(R.ok, api.frame_environment_set(f.a, dusk));
    try t.expectEqual(null, (try f.frame(null, null)).environment);
    manual.runAll();
    try t.expect((try f.frame(null, null)).environment.?.eql(dusk));
    try t.expectEqual(R.ok, api.frame_environment_set(f.a, night));
    try t.expect((try f.frame(null, null)).environment.?.eql(dusk));
    manual.runAll();
    try t.expect((try f.frame(null, null)).environment.?.eql(night));
    try t.expectEqual(@as(u32, 1), f.stack.content.environments.count());
    // One whose faces are not textures gives the host its own back; so does zero.
    try t.expectEqual(R.ok, api.frame_environment_set(f.a, id("demo:environments.broken")));
    try t.expectEqual(null, (try f.frame(null, null)).environment);
    try t.expectEqual(R.ok, api.frame_environment_set(f.a, dusk));
    _ = try f.frame(null, null);
    manual.runAll();
    try t.expect((try f.frame(null, null)).environment.?.eql(dusk));
    try t.expectEqual(R.ok, api.frame_environment_set(f.a, .none));
    try t.expectEqual(null, (try f.frame(null, null)).environment);
    try t.expectEqual(@as(u32, 0), f.stack.content.environments.count());

    // Tones: a fixed exposure, one with none, one whose grade is no grade, and the host's.
    var ev: f32 = 0;
    try t.expectEqual(R.ok, api.frame_tone_set(f.a, id("demo:tones.fixed")));
    try t.expect((try f.frame(null, null)).tone.?.eql(id("demo:tones.fixed")));
    try t.expectEqual(R.ok, api.frame_exposure(&ev));
    try t.expectEqual(@as(f32, 3), ev);
    try t.expectEqual(R.ok, api.frame_tone_set(f.a, id("demo:tones.plain")));
    try t.expectEqual(@as(?f32, 0.5), (try f.frame(null, null)).exposure_ev100);
    try t.expectEqual(R.ok, api.frame_tone_set(f.a, id("demo:tones.broken")));
    try t.expectEqual(null, (try f.frame(null, null)).tone);

    // An automatic one starts where the picture is, not at its record's 6, and then follows it.
    try t.expectEqual(R.ok, api.frame_tone_set(f.a, id("demo:tones.auto")));
    try t.expectEqual(@as(?f32, 0.5), (try f.frame(null, null)).exposure_ev100);
    for (0..20) |_| _ = try f.frame(null, null);
    if (rhi.backend != .null) try t.expect(f.stack.renderer.frameStats().exposure_ev100.? != 0.5);

    // Ended by the host, with one still on its way.
    try t.expectEqual(R.ok, api.frame_environment_set(f.a, night));
    _ = try f.frame(null, null);
    f.host.endHold(.look);
    const after = try f.frame(null, null);
    try t.expectEqual([2]?core.ContentId{ null, null }, [2]?core.ContentId{ after.environment, after.tone });
    try t.expectEqual(@as(?f32, 0.5), after.exposure_ev100);
    try t.expectEqual(R.refused, api.frame_tone_set(f.a, id("demo:tones.fixed")));
    manual.runAll();
    _ = try f.frame(null, null);
    try t.expectEqual(@as(u32, 0), f.stack.content.environments.count() + f.stack.content.tones.count());

    // Taken again, nothing of the last hold comes back.
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, look));
    try t.expectEqual(null, (try f.frame(null, null)).environment);

    // A frame without an exposure has none to tell, and a system may not ask at all.
    try f.stack.begin();
    try f.stack.finish(null);
    try t.expectEqual(R.not_found, api.frame_exposure(&ev));
    const Ask = struct {
        var got: R = .ok;
        fn update(_: ?*anyopaque, _: ?*const abi.Step) callconv(.c) void {
            var out: f32 = 0;
            got = api.frame_exposure(&out);
        }
    };
    const slot = f.host.openSystem(f.a, .{ .ctx = null, .update = Ask.update }) orelse return error.TestUnexpectedResult;
    defer f.host.closeSystem(slot);
    var world: @import("scene").World = undefined; // never read: the ABI drops it
    abi.Host.systemUpdate(slot, &world, .{ .tick = 0, .delta = .{ .ns = 1 } });
    try t.expectEqual(R.refused, Ask.got);
}
