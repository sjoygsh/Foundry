//! M48 Step 1: one table, a policy per mod (`public-api-v10.md` §3 and §14.2, ADR-0105).
//!
//! Two mods in one host with different grants and limits: each refusal, each hold and each way
//! one ends, and use counted from what v6's calls create and release. `policy_client.c` is the
//! same boundary from C.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const physics = @import("physics3d");
const platform = @import("platform");
const render = @import("render3d");
const scene = @import("scene");
const models = @import("model_content.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const api = abi.TableOf(abi.Host).v10;
const d3 = abi.public3d;
const none: abi.Mod = .none;

const zero: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 };
const q: d3.Quat = .{ .x = 0, .y = 0, .z = 0, .w = 1 };
const identity: d3.Mat4 = @bitCast(core.math.Mat4.identity);
const body_desc: d3.Body3DDesc = .{
    .shape = .{ .kind = 0, .radius = 1, .half_height = 0, .half_extents = zero },
    .pose = .{ .position = zero, .rotation = q },
    .kind = 1,
    .layer = 1,
    .mask = ~@as(u32, 0),
    .user = 0,
};
const character: d3.CharacterConfig = .{ .radius = 0.3, .height = 1.8, .max_slope = 0.7, .step_height = 0.2, .snap_distance = 0.1, .max_move = 1, .layer = 2, .mask = 1 };
const lamp: d3.Light3D = .{ .kind = 1, .color = .{ .x = 1, .y = 1, .z = 1 }, .intensity = 10, .range = 4, .inner_cone = 0, .outer_cone = 0.7, .position = zero, .rotation = q, .casts_shadow = 0, .reserved = @splat(0) };

const camera = @intFromEnum(mod.Grant.camera);
const pointer = @intFromEnum(mod.Grant.pointer);
const music = @intFromEnum(mod.Grant.music);

/// `a:mod` has the camera, music and small limits; `b:mod` the camera and pointer; anyone else
/// the default.
fn policyFor(_: ?*anyopaque, id: core.ContentId) abi.Policy {
    if (id.eql(models.id("a:mod"))) return .{
        .grants = .initMany(&.{ .camera, .music, .rumble }),
        .limits = .{ .instances = 3, .lights = 1, .bodies = 2, .characters = 1 },
    };
    if (id.eql(models.id("b:mod"))) return .{ .grants = .initMany(&.{ .camera, .pointer }) };
    return .{};
}

const Fixture = struct {
    stack: *models.Stack,
    collision: physics.World = .{},
    set: render.Instances,
    host: abi.Host = .{},
    a: abi.Mod = .none,
    b: abi.Mod = .none,

    fn init() !*Fixture {
        const stack = try models.recordStack();
        errdefer stack.deinit();
        const f = try t.allocator.create(Fixture);
        errdefer t.allocator.destroy(f);
        f.* = .{ .stack = stack, .set = try .init(t.allocator, .default) };
        f.host = .{
            .render3d_content = &stack.content,
            .render3d_instances = &f.set,
            .collision3d = &f.collision,
            .collision3d_allocator = t.allocator,
            .policy = .{ .of = &policyFor },
        };
        f.host.bind();
        f.a = try f.host.issueMod(models.id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(models.id("b:mod"), "b:mod");
        return f;
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.collision.deinit(t.allocator);
        f.set.deinit(&f.stack.content);
        f.stack.deinit();
        t.allocator.destroy(f);
    }

    /// One call, made as `who`'s code would make it.
    fn acquire(f: *Fixture, who: abi.Mod, grant: u32) R {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        return api.mod_hold_acquire(who, grant);
    }

    fn release(f: *Fixture, who: abi.Mod, grant: u32) R {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        return api.mod_hold_release(who, grant);
    }

    fn limits(f: *Fixture, who: abi.Mod) !abi.policy.ModLimits {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        var out: abi.policy.ModLimits = .{};
        try t.expectEqual(R.ok, api.mod_limits(who, &out));
        return out;
    }
};

test "two mods in one host have different grants, and an ungranted one is refused" {
    const f = try Fixture.init();
    defer f.deinit();
    const c = try f.host.issueMod(models.id("c:mod"), "c:mod");

    for (std.enums.values(mod.Grant)) |grant| {
        for ([_]abi.Mod{ f.a, f.b, c }, [_][]const u8{ "a:mod", "b:mod", "c:mod" }) |who, name| {
            const scope = f.host.enterCaller(who);
            defer scope.restore();
            const expected = policyFor(null, models.id(name)).grants.contains(grant);
            var got: abi.Bool = 9;
            try t.expectEqual(R.ok, api.mod_granted(who, @intFromEnum(grant), &got));
            try t.expectEqual(@as(abi.Bool, @intFromBool(expected)), got);
            const answer = api.mod_hold_acquire(who, @intFromEnum(grant));
            if (!grant.isHeld()) {
                try t.expectEqual(R.invalid_argument, answer);
            } else {
                try t.expectEqual(if (expected) R.ok else R.refused, answer);
                if (expected) try t.expectEqual(R.ok, api.mod_hold_release(who, @intFromEnum(grant)));
            }
        }
    }
}

test "a mod answers for itself alone, and the application's client is nobody's mod" {
    const f = try Fixture.init();
    defer f.deinit();
    f.host.client_policy = .{ .grants = .initMany(&.{.look}), .limits = .{ .jobs = 9 } };
    const look = @intFromEnum(mod.Grant.look);
    var out: abi.Bool = 9;
    var limits: abi.policy.ModLimits = .{};

    // With no mod running, a mod's identity is not the asker, and a zero one is.
    try t.expectEqual(R.refused, api.mod_granted(f.a, camera, &out));
    try t.expectEqual(R.refused, api.mod_hold_acquire(f.a, camera));
    try t.expectEqual(R.refused, api.mod_limits(f.a, &limits));
    try t.expectEqual(R.ok, api.mod_granted(none, look, &out));
    try t.expectEqual(@as(abi.Bool, 1), out);
    try t.expectEqual(R.ok, api.mod_limits(none, &limits));
    try t.expectEqual(@as(u64, 9), limits.jobs.limit);
    try t.expectEqual(R.ok, api.mod_hold_acquire(none, look));
    try t.expect(f.host.holder(.look).?.isNone());

    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    // While b runs it cannot ask as a, nor as the client.
    try t.expectEqual(R.refused, api.mod_granted(f.a, camera, &out));
    try t.expectEqual(R.refused, api.mod_hold_acquire(f.a, camera));
    try t.expectEqual(R.refused, api.mod_hold_release(none, look));
    try t.expectEqual(R.refused, api.mod_granted(none, look, &out));
    try t.expect(f.host.holder(.look) != null);
}

test "a hold has one holder, and every way it ends gives it back" {
    const f = try Fixture.init();
    defer f.deinit();

    try t.expectEqual(R.ok, f.acquire(f.a, camera));
    try t.expectEqual(R.ok, f.acquire(f.a, camera));
    try t.expectEqual(R.refused, f.acquire(f.b, camera));
    // Only the holder can release it.
    try t.expectEqual(R.not_found, f.release(f.b, camera));
    try t.expect(f.host.hasHold(f.a, .camera));
    try t.expectEqual(R.ok, f.release(f.a, camera));
    try t.expectEqual(R.not_found, f.release(f.a, camera));
    try t.expectEqual(R.ok, f.acquire(f.b, camera));

    // The host takes it back: the holder finds out, and someone else can have it.
    f.host.endHold(.camera);
    try t.expect(!f.host.hasHold(f.b, .camera));
    try t.expectEqual(R.ok, f.acquire(f.a, camera));

    // Holds are separate, and a refused mod leaves none of its own and all of the others'.
    try t.expectEqual(R.ok, f.acquire(f.a, music));
    try t.expectEqual(R.ok, f.acquire(f.b, pointer));
    f.host.refuseMod(f.a);
    try t.expect(f.host.holder(.camera) == null and f.host.holder(.music) == null);
    try t.expect(f.host.hasHold(f.b, .pointer));
    try t.expectEqual(R.ok, f.acquire(f.b, camera));

    // Its old identity has nothing left to ask with.
    var out: abi.Bool = 9;
    try t.expectEqual(R.invalid_handle, api.mod_granted(f.a, camera, &out));

    f.host.unbind();
    for (std.enums.values(mod.Grant)) |grant| try t.expect(f.host.holder(grant) == null);
}

test "use counts what a mod owns now, whichever version made it, and releasing makes room" {
    const f = try Fixture.init();
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();

    var instances: [4]d3.Instance = undefined;
    // v6 never stops at a's limit of three: a frozen call accepts what it always did.
    for (&instances) |*i| try t.expectEqual(R.ok, api.render3d_instance_create(f.a, models.id("demo:models.pair"), &identity, i));
    var lights: [2]d3.Light = undefined;
    for (&lights) |*l| try t.expectEqual(R.ok, api.render3d_light_create(f.a, &lamp, l));
    var bodies: [2]d3.Body3D = undefined;
    for (&bodies) |*b| try t.expectEqual(R.ok, api.physics3d_body_create(f.a, &body_desc, b));
    var walker: d3.Character = .none;
    try t.expectEqual(R.ok, api.physics3d_character_create(f.a, &character, .{ .x = 9, .y = 0, .z = 0 }, 0, &walker));

    var now = try f.limits(f.a);
    try t.expectEqual(abi.policy.Limit{ .limit = 3, .used = 4 }, now.instances);
    try t.expectEqual(abi.policy.Limit{ .limit = 1, .used = 2 }, now.lights);
    try t.expectEqual(abi.policy.Limit{ .limit = 2, .used = 2 }, now.bodies);
    // The character's own backing body is the controller's, not one the mod made.
    try t.expectEqual(abi.policy.Limit{ .limit = 1, .used = 1 }, now.characters);
    try t.expectEqual(@as(u64, 0), now.casting_lights.used);
    // None of it is b's.
    const other = try f.limits(f.b);
    try t.expectEqual(abi.policy.Limit{ .limit = 512, .used = 0 }, other.instances);
    try t.expectEqual(abi.policy.Limit{ .limit = 128, .used = 0 }, other.bodies);

    // What a v10 call asks before it creates.
    try t.expect(!f.host.hasRoom(f.a, .bodies, 1));
    try t.expect(!f.host.hasRoom(f.a, .characters, 1));
    try t.expect(f.host.hasRoom(f.b, .bodies, 128));
    try t.expect(!f.host.hasRoom(f.b, .bodies, 129));
    try t.expect(!f.host.hasRoom(f.b, .bodies, std.math.maxInt(u64)));
    try t.expectEqual(R.ok, api.physics3d_body_destroy(bodies[0]));
    try t.expect(f.host.hasRoom(f.a, .bodies, 1));
    try t.expect(!f.host.hasRoom(f.a, .bodies, 2));

    // Over the limit, one release is not yet room.
    try t.expectEqual(R.ok, api.render3d_instance_destroy(instances[0]));
    try t.expect(!f.host.hasRoom(f.a, .instances, 1));
    try t.expectEqual(R.ok, api.render3d_instance_destroy(instances[2]));
    try t.expect(f.host.hasRoom(f.a, .instances, 1));
    for (lights) |l| try t.expectEqual(R.ok, api.render3d_light_destroy(l));
    try t.expectEqual(R.ok, api.physics3d_character_destroy(walker));
    now = try f.limits(f.a);
    try t.expectEqual(@as(u64, 2), now.instances.used);
    try t.expectEqual(@as(u64, 0), now.lights.used + now.characters.used);

    // A body the host removed under it is not the mod's any more, slot or no slot.
    _ = f.collision.removeBody(t.allocator, bodies[1].unwrap(physics.BodyHandle));
    try t.expectEqual(@as(u64, 0), f.host.used(f.a, .bodies));
}

test "the host says which game it is and what the last frame drew, or that it does not say" {
    const f = try Fixture.init();
    defer f.deinit();
    var info: abi.policy.HostInfo = .{};
    try t.expectEqual(R.unavailable, api.host_info(&info));
    f.host.info = .{ .application = models.id("demo:game"), .application_version = 4, .renderer = .vulkan, .has_window = true };
    info.size = 8;
    try t.expectEqual(R.invalid_argument, api.host_info(&info));
    info = .{};
    try t.expectEqual(R.ok, api.host_info(&info));
    try t.expect(info.application.eql(models.id("demo:game")));
    try t.expectEqual(@as(u32, 4), info.application_version);
    try t.expectEqual(abi.policy.renderer_vulkan, info.renderer);
    try t.expectEqual(@as(abi.Bool, 1), info.has_window);
    try t.expectEqual(@as(u32, @intCast(app.version.minor)), info.foundry_minor);

    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        var instance: d3.Instance = .none;
        try t.expectEqual(R.ok, api.render3d_instance_create(f.a, models.id("demo:models.pair"), &identity, &instance));
    }
    try f.stack.begin();
    try f.set.submit(&f.stack.content, &f.stack.renderer);
    try f.stack.finish(null);
    var stats: abi.policy.Render3DStats = .{};
    try t.expectEqual(R.ok, api.render3d_stats(&stats));
    const drawn = f.stack.renderer.frameStats();
    try t.expectEqual(@as(u32, 1), stats.instances);
    try t.expectEqual(drawn.draws, stats.draws);
    try t.expectEqual(drawn.triangles, stats.triangles);
    try t.expectEqual(drawn.culled, stats.culled);
    try t.expect(stats.draws + stats.culled > 0);
    stats.size = 0;
    try t.expectEqual(R.invalid_argument, api.render3d_stats(&stats));
}

test "a C mod reads its policy, holds the camera, and leaves nothing held when it stops" {
    const f = try Fixture.init();
    defer f.deinit();
    f.host.info = .{ .application = models.id("demo:game"), .application_version = 4, .renderer = .metal, .has_window = true };
    f.host.refuseMod(f.a);

    const name = try abi.libraryFileNameAlloc(t.allocator, "policy_client");
    defer t.allocator.free(name);
    const relative = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
    defer t.allocator.free(relative);
    const bytes = try f.stack.os.readFile(t.allocator, options.policy_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try f.stack.writeUnder(f.stack.out, relative, bytes);

    var loader = abi.NativeLoaderOf(abi.Host).init(t.allocator, &f.host);
    defer loader.deinit();
    try loader.load(&.{.{ .id = models.id("a:mod"), .name = "a:mod", .base_dir = f.stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "policy_client" }}, &f.stack.diags);
    try t.expectEqual(@as(usize, 1), loader.loaded.items.len);
    const self = loader.loaded.items[0].self;
    // Loaded means its init answered FOUNDRY_OK: every check in it passed.
    try t.expect(f.host.modId(self) != null);
    try t.expect(f.host.hasHold(self, .camera));
    try t.expectEqual(R.refused, f.acquire(f.b, camera));

    // It has no shutdown callback and never released it.
    loader.shutdown();
    try t.expect(f.host.holder(.camera) == null);
    try t.expectEqual(R.ok, f.acquire(f.b, camera));
}

test "a C mod's jobs run on the real pool, reach their tick, and end before its shutdown" {
    const f = try Fixture.init();
    defer f.deinit();
    f.host.refuseMod(f.a);
    const pool = try f.stack.os.startBackground(t.allocator, .{ .count = 1 });
    defer pool.deinit();
    f.host.tasks = pool.tasks();
    f.host.tasks_allocator = t.allocator;
    var schemas: data.Registry = .init(t.allocator, .default);
    defer schemas.deinit(t.allocator);
    var world: scene.World = .init(t.allocator, &schemas, .default);
    defer world.deinit();
    f.host.world = &world;

    const name = try abi.libraryFileNameAlloc(t.allocator, "job_client");
    defer t.allocator.free(name);
    const relative = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
    defer t.allocator.free(relative);
    const bytes = try f.stack.os.readFile(t.allocator, options.job_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try f.stack.writeUnder(f.stack.out, relative, bytes);

    var loader = abi.NativeLoaderOf(abi.Host).init(t.allocator, &f.host);
    defer loader.deinit();
    try loader.load(&.{.{ .id = models.id("a:mod"), .name = "a:mod", .base_dir = f.stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "job_client" }}, &f.stack.diags);
    try t.expectEqual(@as(usize, 1), loader.loaded.items.len);
    const item = &loader.loaded.items[0];
    try t.expect(f.host.modId(item.self) != null);
    const report = item.library.symbol(*const [4]u32, "job_client_report").?;

    for (0..3) |tick| {
        f.host.pump();
        world.update(.{ .tick = tick, .delta = .{ .ns = 16_666_667 } });
    }
    // The first tick after init, and 1² + … + 10².
    try t.expectEqual([4]u32{ 3, 1, 385, 0 }, report.*);

    loader.shutdown();
    try t.expectEqual(@as(u32, 1), report[3]);
    try t.expectEqual(@as(u64, 0), f.host.used(item.self, .jobs));
}

test "the camera's holder places it, badly placed is refused, and the host's comes back" {
    const f = try Fixture.init();
    defer f.deinit();
    var view: d3.Camera3D = .{ .position = .{ .x = 1, .y = 2, .z = 3 }, .rotation = q, .fov_y = 1, .near = 0.1, .far = 100, .width = 0, .height = 0 };
    const As = struct {
        fn set(fx: *Fixture, who: abi.Mod, camera_in: ?*const d3.Camera3D) R {
            const scope = fx.host.enterCaller(who);
            defer scope.restore();
            return api.render3d_camera_set(who, camera_in);
        }
    };
    try t.expectEqual(R.refused, As.set(f, f.a, &view));
    try t.expectEqual(R.ok, f.acquire(f.a, camera));
    // Held, and not yet placed: the host's own still draws.
    try t.expect(f.host.heldCamera() == null);
    try t.expectEqual(R.refused, As.set(f, f.b, &view));
    try t.expectEqual(R.invalid_argument, As.set(f, f.a, null));
    try t.expectEqual(R.ok, As.set(f, f.a, &view));

    const nan = std.math.nan(f32);
    var bad = [_]d3.Camera3D{view} ** 6;
    bad[0].position.y = nan;
    bad[1].rotation.w = 2;
    bad[2].fov_y = nan;
    bad[3].fov_y = 4;
    bad[4].near = 0;
    bad[5].far = 0.05;
    for (&bad) |*b| try t.expectEqual(R.invalid_argument, As.set(f, f.a, b));
    // A refused camera leaves the last good one.
    const held = f.host.heldCamera().?;
    try t.expectEqual(@as(f32, 2), held.position.y);
    try t.expectEqual(@as(f32, 100), held.far);

    try t.expectEqual(R.ok, f.release(f.a, camera));
    try t.expect(f.host.heldCamera() == null);
    // The next holder does not inherit it.
    try t.expectEqual(R.ok, f.acquire(f.b, camera));
    try t.expect(f.host.heldCamera() == null);
}
