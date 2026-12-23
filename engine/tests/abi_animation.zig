//! M48 Step 8: mods' animators, and instances that follow them (`public-api-v10.md` §8). The exit
//! is C's: `fixtures/animator_client.c`'s figure walks by its machine, plants its foot on a step,
//! looks at a point, and goes on after a load as if there had been none.

const std = @import("std");
const abi = @import("abi");
const anim = @import("anim");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const physics = @import("physics3d");
const platform = @import("platform");
const render = @import("render3d");
const rhi = @import("rhi");
const scene = @import("scene");

const models = @import("model_content.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const id = models.id;
const Engine = app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device);
const Host = abi.HostOf(Engine);
const api = abi.TableOf(Host).v10;
const a = abi.animation_types;
const d3 = abi.public3d;
const Mat4 = core.math.Mat4;
const Str = abi.types.Str;
const Transform = core.math.Transform;
const Vec3 = core.math.Vec3;

const tick_seconds: f32 = 1.0 / 60.0;

const records =
    \\foundry:skeleton demo:rig { source "rig.fskel" }
    \\foundry:skeleton demo:peg.rig { source "peg.fskel" }
    \\foundry:animation demo:clips.idle { source "idle.fanim" }
    \\foundry:animation demo:clips.walk { source "walk.fanim" }
    \\foundry:animation demo:clips.peg { source "peg.fanim" }
    \\foundry:mesh demo:mesh { source "hero.fmesh" }
    \\foundry:mesh demo:peg.mesh { source "peg.fmesh" }
    \\foundry:material demo:skin { base_color { r 0.6 g 0.3 b 0.1 a 1 } }
    \\foundry:model demo:hero {
    \\    slots [ { name "main" material demo:skin } ]
    \\    parts [ { mesh demo:mesh submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } } ]
    \\    skeleton demo:rig
    \\    clips [ { name "idle" clip demo:clips.idle } { name "walk" clip demo:clips.walk } ]
    \\}
    \\foundry:model demo:peg {
    \\    slots [ { name "main" material demo:skin } ]
    \\    parts [ { mesh demo:peg.mesh submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } } ]
    \\    skeleton demo:peg.rig
    \\    clips [ { name "still" clip demo:clips.peg } ]
    \\}
    \\foundry:model demo:plain { slots [] parts [] }
    \\foundry:animation_set demo:set {
    \\    model demo:hero
    \\    start "idle"
    \\    motion_joint "pelvis"
    \\    clips [ { name "idle" loop false } { name "walk" motion true events [ { at 0.25 event demo:event.step } ] } ]
    \\    legs [ { name "only" hip "pelvis" knee "knee" foot "foot" max_drop 0.2 } ]
    \\    aims [ { name "head" joints [ { joint "head" weight 1 } ] limit 1 } ]
    \\}
    \\foundry:animation_set demo:set.peg { model demo:peg start "still" clips [] }
    \\foundry:animation_set demo:set.bad { model demo:hero start "nothing" clips [] }
    \\foundry:animation_machine demo:machine {
    \\    params [ { name "speed" } ]
    \\    layers [ { name "body" entry "standing"
    \\        states [ { name "standing" clip "idle" } { name "going" clip "walk" } ]
    \\        transitions [
    \\            { from "standing" to "going" fade 0.2 when [ { param "speed" at_least 0.5 } ] }
    \\            { from "going" to "standing" fade 0.2 when [ { param "speed" below 0.5 } ] }
    \\        ] } ]
    \\}
;

const late_set = "foundry:animation_set demo:set.late { model demo:hero start \"walk\" clips [] }\n";

/// A quad on the first joint, facing the camera.
fn mesh(comptime joint_count: usize) ![]u8 {
    const corners = [_]Vec3{ .init(-0.5, 0, 0), .init(0.5, 0, 0), .init(0.5, 1, 0), .init(-0.5, 1, 0) };
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    const joints = [_][4]u8{.{ 0, 255, 255, 255 }} ** 4;
    const weights = [_][4]f32{.{ 1, 0, 0, 0 }} ** 4;
    const box = try asset.Mesh.computeBounds(&corners);
    const boxes: [joint_count]@TypeOf(box) = @splat(box);
    return asset.mesh_file.write(t.allocator, .{ .vertex_count = 4, .bounds = box, .joint_bounds = &boxes, .streams = &.{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&corners) },
        .{ .semantic = .joints, .format = .uint8x4, .bytes = std.mem.sliceAsBytes(&joints) },
        .{ .semantic = .weights, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&weights) },
    }, .index_format = .uint16, .indices = std.mem.sliceAsBytes(&indices), .submeshes = &.{.{ .first_index = 0, .index_count = 6 }} });
}

fn installOwned(stack: *models.Stack, name: []const u8, bytes: []u8) !void {
    defer t.allocator.free(bytes);
    try stack.install(name, bytes);
}

/// A pelvis a metre up, a knee a little forward, a foot 5 cm above the floor at rest, and a head.
/// `walk` carries the pelvis 0.6 m forward over half a second, lifting the foot 15 cm between.
fn figure() !*models.Stack {
    const stack = try models.Stack.init(1);
    errdefer stack.deinit();
    try installFigure(stack);
    try stack.build();
    return stack;
}

/// `figure`'s files, for a package with more in it.
pub fn installFigure(stack: *models.Stack) !void {
    const parents = [_]u16{ asset.skeleton.no_parent, 0, 1, 0 };
    const rest = [_]Transform{
        .{ .translation = .init(0, 1, 0) },
        .{ .translation = .init(0, -0.5, -0.05) },
        .{ .translation = .init(0, -0.45, 0.05) },
        .{ .translation = .init(0, 0.6, 0) },
    };
    const binds: [4]Mat4 = @splat(.identity);
    const names = [_][]const u8{ "pelvis", "knee", "foot", "head" };
    try installOwned(stack, "rig.fskel", try asset.skeleton.write(t.allocator, .{ .parents = &parents, .rest = &rest, .inverse_bind = &binds, .names = &names }));
    try installOwned(stack, "peg.fskel", try asset.skeleton.write(t.allocator, .{ .parents = parents[0..1], .rest = rest[0..1], .inverse_bind = binds[0..1], .names = names[0..1] }));
    try installOwned(stack, "idle.fanim", try asset.animation.write(t.allocator, .{ .duration = 1, .joint_count = 4, .tracks = &.{} }));
    try installOwned(stack, "peg.fanim", try asset.animation.write(t.allocator, .{ .duration = 1, .joint_count = 1, .tracks = &.{} }));
    const ends = [_]f32{ 0, 0.5 };
    const pelvis = [_]f32{ 0, 1, 0, 0, 1, -0.6 };
    const thirds = [_]f32{ 0, 0.25, 0.5 };
    const foot = [_]f32{ 0, -0.45, 0.05, 0, -0.3, 0.05, 0, -0.45, 0.05 };
    try installOwned(stack, "walk.fanim", try asset.animation.write(t.allocator, .{ .duration = 0.5, .joint_count = 4, .tracks = &.{
        .{ .joint = 0, .path = .translation, .times = &ends, .values = &pelvis },
        .{ .joint = 2, .path = .translation, .times = &thirds, .values = &foot },
    } }));
    try installOwned(stack, "hero.fmesh", try mesh(4));
    try installOwned(stack, "peg.fmesh", try mesh(1));
    try stack.write("figure.fdt", records);
}

/// One figure followed by a mod, and no more: `a:mod`'s.
fn policyFor(_: ?*anyopaque, who: core.ContentId) abi.Policy {
    return if (who.eql(id("a:mod"))) .{ .limits = .{ .animated_instances = 1, .instances = 5 } } else .{};
}

/// A game with animation, as `sandbox3d` ticks and draws one.
const Game = struct {
    stack: *models.Stack,
    engine: *Engine,
    rigs: asset.Rigs,
    world: scene.World,
    collision: physics.World = .{},
    set: render.Instances,
    fired: [16]scene.animation.Fired = undefined,
    events: scene.animation.Events = undefined,
    host: Host = undefined,
    ticks: u64 = 0,

    fn init() !*Game {
        const stack = try figure();
        errdefer stack.deinit();
        const engine = try Engine.init(t.allocator, .{ .headless = true, .hot_reload = false, .log_capture = null });
        errdefer engine.deinit();
        const counts = [_]@import("data").Field{ .{ .name = "ticks", .type = .u32 }, .{ .name = "steps", .type = .u32 } };
        _ = try engine.schemas.register(t.allocator, .{ .id = .fromStringUnchecked("t:figure"), .version = 1, .fields = &counts });
        const g = try t.allocator.create(Game);
        g.* = .{ .stack = stack, .engine = engine, .rigs = .init(t.allocator, &stack.assets), .world = .init(t.allocator, &engine.schemas, .default), .set = try .init(t.allocator, .default) };
        g.events = .{ .buffer = &g.fired };
        _ = try g.world.enableHierarchy();
        _ = try g.world.enableAnimation();
        // As a game's: before any mod's, so what a mod moves is not in the world transforms yet.
        _ = try g.world.registerSystem(scene.hierarchy.system());
        // A floor, and from z = -1.4 on a step ten centimetres up.
        const slab: physics.Shape = .{ .box = .{ .half_extents = .init(5, 0.5, 5) } };
        _ = try g.collision.addBody(t.allocator, .{ .shape = slab, .pose = .{ .position = .init(0, -0.5, 0), .rotation = .identity } });
        _ = try g.collision.addBody(t.allocator, .{ .shape = slab, .pose = .{ .position = .init(0, -0.4, -6.4), .rotation = .identity } });
        g.host = .{
            .engine = engine,
            .world = &g.world,
            .collision3d = &g.collision,
            .collision3d_allocator = t.allocator,
            .render3d_content = &stack.content,
            .render3d_instances = &g.set,
            .rigs = &g.rigs,
            .animator_events = &g.events,
            .policy = .{ .of = &policyFor },
        };
        g.host.bind();
        return g;
    }

    fn deinit(g: *Game) void {
        g.host.unbind();
        g.set.deinit(&g.stack.content);
        g.world.deinit();
        g.collision.deinit(t.allocator);
        g.rigs.deinit();
        g.engine.deinit();
        g.stack.deinit();
        t.allocator.destroy(g);
    }

    fn tick(g: *Game) !void {
        g.host.pump();
        g.events = .{ .buffer = &g.fired };
        _ = try scene.animation.advance(&g.world, scene.animation.rigSource(&g.rigs), tick_seconds, .{ .events = &g.events });
        g.world.update(.{ .tick = g.ticks, .delta = .{ .ns = 16_666_667 } });
        g.ticks += 1;
    }

    /// A frame, and how many skinned draws were in it.
    fn frame(g: *Game, alpha: f32) !u32 {
        g.host.prepareFrame(alpha);
        try g.stack.begin();
        try g.set.submit(&g.stack.content, &g.stack.renderer);
        try g.stack.finish(null);
        try t.expectEqual(@as(usize, 0), g.stack.violations());
        const stats = g.stack.renderer.frameStats();
        try t.expectEqual(@as(u32, 0), stats.instances_refused);
        return stats.skinned_draws;
    }

    fn load(g: *Game, loader: *abi.NativeLoaderOf(Host)) !void {
        const name = try abi.libraryFileNameAlloc(t.allocator, "animator_client");
        defer t.allocator.free(name);
        const rel = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
        defer t.allocator.free(rel);
        const bytes = try g.stack.os.readFile(t.allocator, options.animator_client_path, 64 << 20);
        defer t.allocator.free(bytes);
        try g.stack.writeUnder(g.stack.out, rel, bytes);
        try loader.load(&.{.{ .id = id("a:mod"), .name = "a:mod", .base_dir = g.stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "animator_client" }}, &g.stack.diags);
        try t.expect(g.host.modId(loader.loaded.items[0].self) != null);
    }

    fn drawn(g: *Game, instance: d3.Instance) *const @TypeOf(g.set.instances.getConst(.none).?.*) {
        return g.set.instances.getConst(instance.unwrap(render.InstanceHandle)).?;
    }

    /// The one entity with an animator.
    fn walker(g: *Game) scene.Entity {
        var query = g.world.query(&.{g.world.animation.?.animator});
        return query.next().?;
    }

    fn spawn(set: []const u8, machine: []const u8) !abi.Entity {
        var entity: abi.Entity = .none;
        try t.expectEqual(R.ok, api.world_create_entity(&entity));
        try t.expectEqual(R.ok, api.animator_add(entity, id(set), if (machine.len == 0) .none else id(machine)));
        return entity;
    }
};

const Ran = struct { report: [5]u32, place: Mat4, animator: scene.animation.Animator, steps: [2]u32 };

/// Runs a client to `until`, saving at `save_at`; or from a save, on from there.
fn walk(from: ?[]const u8, until: usize, save_at: usize, saved: ?*std.ArrayList(u8)) !Ran {
    const g = try Game.init();
    defer g.deinit();
    var loader = abi.NativeLoaderOf(Host).init(t.allocator, &g.host);
    defer loader.deinit();
    try g.load(&loader);
    const item = &loader.loaded.items[0];
    if (from) |bytes| {
        const summary = try g.world.load(bytes, .default);
        try t.expectEqual(@as(u32, 1), summary.entities);
    }
    var seen: u32 = 0;
    for (if (from == null) 0 else save_at..until) |i| {
        if (i == save_at) if (saved) |out| try g.world.save(out);
        try g.tick();
        // It starts at the camera, too near to be seen, so what is counted is what it is posed in.
        _ = try g.frame(0.5);
        seen += @intFromBool(g.set.instances.getConst(g.host.animation.follows.items[0].instance).?.palette.len == 4);
    }
    // Posed on every frame, the first after its making or a load included.
    try t.expectEqual(@as(u32, @intCast(until - (if (from == null) 0 else save_at))), seen);

    const entity = g.walker();
    const shown = g.set.instances.getConst(g.host.animation.follows.items[0].instance).?;
    g.host.prepareFrame(1);
    try t.expectEqual(@as(usize, 4), shown.palette.len);
    const foot = Mat4.mul(shown.pose_world, shown.palette[2]).cols[3];
    const head = Mat4.mul(shown.pose_world, shown.palette[3]);
    if (until == 200) {
        // On the step: ten centimetres up, and the sole's own five.
        try t.expectApproxEqAbs(@as(f32, 0.15), foot[1], 0.005);
        const eye: Vec3 = .init(head.cols[3][0], head.cols[3][1], head.cols[3][2]);
        const to_sight = Vec3.init(1, 1.6, -4).sub(eye).normalize();
        const ahead = Vec3.init(-head.cols[2][0], -head.cols[2][1], -head.cols[2][2]).normalize();
        try t.expect(to_sight.dot(ahead) > 0.999);
    }
    const component = g.world.findComponent(.fromStringUnchecked("t:figure")).?;
    const out: Ran = .{
        .report = item.library.symbol(*const [5]u32, "animator_client_report").?.*,
        .place = scene.hierarchy.worldOf(&g.world, entity).?,
        .animator = scene.animation.animatorOf(&g.world, entity).?.*,
        .steps = std.mem.bytesToValue([2]u32, g.world.getComponent(entity, component).?),
    };
    loader.shutdown();
    return out;
}

test "abi_animation: a C mod's figure walks by its machine, stands on a step and survives a save" {
    var saved: std.ArrayList(u8) = .empty;
    defer saved.deinit(t.allocator);
    const whole = try walk(null, 200, 60, &saved);
    // Two hundred ticks, one figure, and nothing amiss.
    try t.expectEqual([2]u32{ 200, 1 }, whole.report[0..2].*);
    try t.expectEqual([2]u32{ 0, 0 }, whole.report[3..5].*);
    // It stopped a little past two metres, a step for each 0.6 m of the way.
    try t.expect(whole.place.cols[3][2] < -2 and whole.place.cols[3][2] > -2.4);
    try t.expectEqual([2]u32{ 200, 4 }, whole.steps);

    // Loaded where it was mid-stride, by a mod that only looked for its own component.
    const rest = try walk(saved.items, 200, 60, null);
    try t.expectEqual([2]u32{ 140, 0 }, rest.report[0..2].*);
    try t.expectEqual([2]u32{ 0, 0 }, rest.report[3..5].*);
    try t.expectEqual(whole.steps, rest.steps);
    try t.expectEqual(whole.place, rest.place);
    try t.expectEqual(whole.animator, rest.animator);
}

test "abi_animation: an animator is added, played by hand and asked, and each mistake has its answer" {
    const g = try Game.init();
    defer g.deinit();
    const me = try g.host.issueMod(id("a:mod"), "a:mod");
    var entity: abi.Entity = .none;
    try t.expectEqual(R.refused, api.animator_add(entity, id("demo:set"), .none));
    const scope = g.host.enterCaller(me);
    defer scope.restore();

    try t.expectEqual(R.ok, api.world_create_entity(&entity));
    try t.expectEqual(R.invalid_argument, api.animator_add(entity, .none, .none));
    try t.expectEqual(R.invalid_handle, api.animator_add(.none, id("demo:set"), .none));
    try t.expectEqual(R.not_found, api.animator_add(entity, id("demo:gone"), .none));
    try t.expectEqual(R.not_found, api.animator_add(entity, id("demo:set"), id("demo:gone")));
    try t.expectEqual(R.invalid_argument, api.animator_add(entity, id("demo:set.bad"), .none));
    try t.expectEqual(@as(usize, 0), g.host.animation.held.items.len);
    var state: a.State = .{};
    try t.expectEqual(R.not_found, api.animator_state(entity, 0, &state));
    try t.expectEqual(R.ok, api.animator_add(entity, id("demo:set"), .none));
    try t.expectEqual(R.already_exists, api.animator_add(entity, id("demo:set"), .none));

    // Playing the set's start already, before any tick.
    try t.expectEqual(R.ok, api.animator_state(entity, 0, &state));
    try t.expectEqualStrings("idle", state.clip.bytes().?);
    try t.expectEqual(@as(u32, 1), state.layers);
    try t.expectEqual([2]u8{ 1, 0 }, .{ state.resolved, state.finished });
    try t.expect(state.set.eql(id("demo:set")) and state.machine.isNone());
    try t.expectEqual(@as(u64, 0), state.state.len);
    try t.expectEqual([2]f32{ 1, 1 }, .{ state.speed, state.weight });
    try t.expectEqual(R.not_found, api.animator_state(entity, 1, &state));
    try t.expectEqual(R.invalid_argument, api.animator_state(entity, 3, &state));
    try t.expectEqual(R.invalid_argument, api.animator_state(entity, 0, null));
    state.size = 4;
    try t.expectEqual(R.invalid_argument, api.animator_state(entity, 0, &state));
    state = .{};
    for (0..70) |_| try g.tick();
    try t.expectEqual(R.ok, api.animator_state(entity, 0, &state));
    try t.expect(state.fraction == 1 and state.finished == 1);

    var play: a.Play = .{ .clip = .from("walk"), .speed = 2 };
    try t.expectEqual(R.ok, api.animator_play(entity, &play));
    try t.expectEqual(R.ok, api.animator_state(entity, 0, &state));
    try t.expectEqual([2]f32{ 0, 2 }, .{ state.fraction, state.speed });
    try t.expectEqual(R.ok, api.animator_seek(entity, 0.75));
    // Taken up where it is, at the speed asked for now.
    play.phase = a.keep;
    play.speed = 0.5;
    try t.expectEqual(R.ok, api.animator_play(entity, &play));
    try t.expectEqual(R.ok, api.animator_state(entity, 0, &state));
    try t.expectEqual([2]f32{ 0.75, 0.5 }, .{ state.fraction, state.speed });
    for ([_]a.Play{
        .{ .clip = .from("walk"), .size = 8 },
        .{ .clip = .from("walk"), .phase = 2 },
        .{ .clip = .from("walk"), .fade = -1 },
        .{ .clip = .from("walk"), .speed = a.max_speed + 1 },
        .{ .clip = .from("walk"), .speed = std.math.nan(f32) },
        .{ .clip = .{ .ptr = null, .len = 3 } },
    }) |bad| try t.expectEqual(R.invalid_argument, api.animator_play(entity, &bad));
    try t.expectEqual(R.not_found, api.animator_play(entity, &.{ .clip = .from("run") }));
    try t.expectEqual(R.invalid_argument, api.animator_play(entity, null));
    for ([_]f32{ -0.1, 1.1, std.math.nan(f32) }) |bad| try t.expectEqual(R.invalid_argument, api.animator_seek(entity, bad));
    try t.expectEqual(R.invalid_argument, api.animator_set_speed(entity, std.math.inf(f32)));

    // Its event and its move, on the tick that made them.
    try t.expectEqual(R.ok, api.animator_set_speed(entity, 1));
    try t.expectEqual(R.ok, api.animator_seek(entity, 0.24));
    var heard: [2]abi.ContentId = @splat(.none);
    var count: u32 = 9;
    var wish: a.RootMotion = .{};
    try g.tick();
    try t.expectEqual(R.ok, api.animator_events(entity, &heard, 2, &count));
    try t.expect(count == 1 and heard[0].eql(id("demo:event.step")));
    try t.expectEqual(R.ok, api.animator_events(entity, null, 0, &count));
    try t.expectEqual(@as(u32, 1), count);
    try t.expectEqual(R.invalid_argument, api.animator_events(entity, null, 1, &count));
    try t.expectEqual(R.invalid_argument, api.animator_events(entity, &heard, 2, null));
    try t.expectEqual(R.ok, api.animator_root_motion(entity, &wish));
    try t.expectApproxEqAbs(@as(f32, -1.2 * tick_seconds), wish.translation.z, 1e-5);
    wish.size = 0;
    try t.expectEqual(R.invalid_argument, api.animator_root_motion(entity, &wish));
    try t.expectEqual(R.ok, api.animator_set_speed(entity, 0));
    try g.tick();
    try t.expectEqual(R.ok, api.animator_events(entity, &heard, 2, &count));
    try t.expectEqual(@as(u32, 0), count);

    // Another's events are not this one's, and a set with no moves has none to ask for.
    const peg = try Game.spawn("demo:set.peg", "");
    wish = .{};
    try t.expectEqual(R.not_found, api.animator_root_motion(peg, &wish));
    try t.expectEqual(R.ok, api.animator_set_speed(entity, 1));
    try t.expectEqual(R.ok, api.animator_seek(entity, 0.24));
    try g.tick();
    try t.expectEqual(R.ok, api.animator_events(peg, &heard, 2, &count));
    try t.expectEqual(@as(u32, 0), count);
    // Nor has a figure without a machine a parameter.
    var value: f32 = 0;
    try t.expectEqual(R.not_found, api.animator_param_get(entity, .from("speed"), &value));
    try t.expectEqual(R.not_found, api.animator_param_set(entity, .from("speed"), 1));

    // With one, it is the machine that plays.
    const steered = try Game.spawn("demo:set", "demo:machine");
    try g.tick();
    play = .{ .clip = .from("walk") };
    try t.expectEqual([3]R{ .refused, .refused, .refused }, .{ api.animator_play(steered, &play), api.animator_seek(steered, 0), api.animator_set_speed(steered, 1) });
    try t.expectEqual(R.not_found, api.animator_param_set(steered, .from("haste"), 1));
    try t.expectEqual(R.not_found, api.animator_param_get(steered, .from("haste"), &value));
    try t.expectEqual(R.invalid_argument, api.animator_param_set(steered, .from("speed"), std.math.nan(f32)));
    try t.expectEqual(R.invalid_argument, api.animator_param_get(steered, .from("speed"), null));
    try t.expectEqual(R.ok, api.animator_param_set(steered, .from("speed"), 0.75));
    try t.expectEqual(R.ok, api.animator_param_get(steered, .from("speed"), &value));
    try t.expectEqual(@as(f32, 0.75), value);
    for (0..3) |_| try g.tick();
    try t.expectEqual(R.ok, api.animator_state(steered, 0, &state));
    try t.expectEqualStrings("going", state.state.bytes().?);
    try t.expect(state.ticks > 0 and state.machine.eql(id("demo:machine")));

    // What no animator names any more is let go of.
    try t.expectEqual(@as(usize, 3), g.host.animation.held.items.len);
    for ([_]abi.Entity{ entity, peg, steered }) |each| try t.expectEqual(R.ok, api.world_destroy_entity(each));
    try g.tick();
    try t.expectEqual(@as(usize, 0), g.host.animation.held.items.len);
    try t.expectEqual(R.invalid_handle, api.animator_state(entity, 0, &state));

    g.host.animator_events = null;
    const last = try Game.spawn("demo:set", "");
    try t.expectEqual(R.unavailable, api.animator_events(last, &heard, 2, &count));
    const rigs = g.host.rigs;
    g.host.rigs = null;
    try t.expectEqual(R.unavailable, api.animator_state(last, 0, &state));
    try t.expectEqual(R.unavailable, api.animator_add(last, id("demo:set"), .none));
    g.host.rigs = rigs;
}

test "abi_animation: a figure whose set does not build stands still until its content does" {
    const g = try Game.init();
    defer g.deinit();
    const me = try g.host.issueMod(id("a:mod"), "a:mod");
    const scope = g.host.enterCaller(me);
    defer scope.restore();
    // As a load would leave it: the world does not ask whether there is such a set.
    const entity = try g.world.create();
    var animator: scene.animation.Animator = .{ .set = id("demo:set.late") };
    _ = try g.world.addComponent(entity, g.world.animation.?.animator, std.mem.asBytes(&animator));
    const it: abi.Entity = .wrap(entity);
    var state: a.State = .{ .layers = 7 };
    try g.tick();
    try t.expectEqual(R.ok, api.animator_state(it, 0, &state));
    try t.expect(state.resolved == 0 and state.layers == 0);
    try t.expect(state.set.eql(id("demo:set.late")));
    try t.expectEqual(R.not_found, api.animator_play(it, &.{ .clip = .from("walk") }));

    try g.stack.write("late.fdt", late_set);
    try g.stack.reload();
    try g.rigs.contentChanged();
    // Not tried again for nothing: only when the content has moved.
    try g.tick();
    try t.expect(g.host.animation.held.items[0].failed);
    g.engine.content_generation += 1;
    try g.tick();
    try t.expectEqual(R.ok, api.animator_state(it, 0, &state));
    try t.expectEqual(@as(abi.Bool, 1), state.resolved);
    try t.expectEqualStrings("walk", state.clip.bytes().?);
}

fn at(x: f32, y: f32, z: f32) d3.Mat4 {
    return @bitCast(Mat4.translation(.init(x, y, z)));
}

test "abi_animation: an instance follows a figure between ticks, within its limits, until it goes" {
    const g = try Game.init();
    defer g.deinit();
    const me = try g.host.issueMod(id("a:mod"), "a:mod");
    const other = try g.host.issueMod(id("b:mod"), "b:mod");
    const own = at(0, 0, -5);
    var theirs: d3.Instance = .none;
    {
        const scope = g.host.enterCaller(other);
        defer scope.restore();
        try t.expectEqual(R.ok, api.render3d_instance_create_ex(other, id("demo:hero"), &own, &theirs));
    }
    const scope = g.host.enterCaller(me);
    defer scope.restore();
    var hero: d3.Instance = .none;
    var second: d3.Instance = .none;
    var plain: d3.Instance = .none;
    var peg: d3.Instance = .none;
    var bad = own;
    bad.elements[12] = std.math.nan(f32);
    try t.expectEqual(R.unsupported, api.render3d_instance_create(me, id("demo:hero"), &own, &hero));
    try t.expectEqual(R.refused, api.render3d_instance_create_ex(other, id("demo:hero"), &own, &hero));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_ex(me, id("demo:hero"), &bad, &hero));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_ex(me, .none, &own, &hero));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_ex(me, id("demo:hero"), &own, null));
    try t.expectEqual(R.not_found, api.render3d_instance_create_ex(me, id("demo:gone"), &own, &hero));
    for ([_]*d3.Instance{ &hero, &second }) |out| try t.expectEqual(R.ok, api.render3d_instance_create_ex(me, id("demo:hero"), &own, out));
    try t.expectEqual(R.ok, api.render3d_instance_create_ex(me, id("demo:plain"), &own, &plain));
    try t.expectEqual(R.ok, api.render3d_instance_create_ex(me, id("demo:peg"), &own, &peg));
    var spare: d3.Instance = .none;
    try t.expectEqual(R.ok, api.render3d_instance_create_ex(me, id("demo:plain"), &own, &spare));
    try t.expectEqual(R.limit, api.render3d_instance_create_ex(me, id("demo:plain"), &own, &spare));

    var nobody: abi.Entity = .none;
    try t.expectEqual(R.ok, api.world_create_entity(&nobody));
    const entity = try Game.spawn("demo:set", "");
    const follow = api.render3d_instance_follow;
    try t.expectEqual(R.not_found, follow(me, hero, nobody));
    try t.expectEqual(R.invalid_handle, follow(me, .none, entity));
    try t.expectEqual(R.invalid_handle, follow(me, hero, .{ .bits = entity.bits + 100 }));
    try t.expectEqual(R.refused, follow(me, theirs, entity));
    try t.expectEqual(R.refused, follow(other, hero, entity));
    try t.expectEqual(R.unsupported, follow(me, plain, entity));
    try t.expectEqual(R.invalid_argument, follow(me, peg, entity));

    // Before it follows anybody there is nothing to stand or turn.
    var probes: [2]a.Probe = @splat(.{});
    var count: u32 = 9;
    const ground: a.Ground = .{ .hit = 1, .normal = .{ .x = 0, .y = 2, .z = 0 }, .point = .{ .x = 0, .y = 0.1, .z = -5 } };
    const sight: d3.Vec3 = .{ .x = 3, .y = 1.6, .z = -8 };
    try t.expectEqual(R.not_found, api.render3d_instance_foot_probes(hero, &probes, 2, &count));
    try t.expectEqual(R.not_found, api.render3d_instance_feet(hero, &.{ground}, 1, 0));
    try t.expectEqual(R.not_found, api.render3d_instance_aim(hero, .from("head"), &sight));
    try t.expectEqual(@as(u32, 0), try g.frame(1));

    try t.expectEqual(R.ok, follow(me, hero, entity));
    try t.expectEqual(R.limit, follow(me, second, entity));
    // Again is not a second one.
    try t.expectEqual(R.ok, follow(me, hero, entity));
    try t.expectEqual(@as(u64, 1), g.host.used(me, .animated_instances));
    // No transform: the instance's own world alone, and drawn before any tick.
    try t.expectEqual(@as(u32, 1), try g.frame(1));
    try t.expectEqual(@as(f32, -5), g.drawn(hero).pose_world.cols[3][2]);

    // Where the entity is, the instance's own within it, part of the way between two ticks.
    var pose: d3.Transform = @bitCast(Transform.identity);
    for ([_]f32{ 1, 2 }) |x| {
        pose.translation.x = x;
        if (x == 1) {
            const types = g.world.hierarchy.?.types;
            _ = try g.world.addComponent(entity.unwrap(scene.Entity), types.transform, null);
        }
        try t.expectEqual(R.ok, api.world_transform_set(entity, &pose));
        try g.tick();
        _ = try g.frame(1);
        try t.expectEqual([2]f32{ x, -5 }, .{ g.drawn(hero).pose_world.cols[3][0], g.drawn(hero).pose_world.cols[3][2] });
    }
    for ([_]f32{ 0, 0.25, 1, 2, std.math.nan(f32) }, [_]f32{ 1, 1.25, 2, 2, 2 }) |alpha, x| {
        _ = try g.frame(alpha);
        try t.expectApproxEqAbs(x, g.drawn(hero).pose_world.cols[3][0], 1e-6);
    }
    // A clip is between two ticks as well: the foot is lifted through a quarter of the lap.
    try t.expectEqual(R.ok, api.animator_play(entity, &.{ .clip = .from("walk") }));
    try g.tick();
    try g.tick();
    var feet: [3]f32 = undefined;
    for ([_]f32{ 0, 0.5, 1 }, &feet) |alpha, *y| {
        _ = try g.frame(alpha);
        y.* = g.drawn(hero).palette[2].cols[3][1];
    }
    try t.expect(feet[2] > feet[0] + 0.005);
    try t.expectApproxEqAbs((feet[0] + feet[2]) / 2, feet[1], 1e-5);
    // Followed afresh, there is nothing behind it to sweep from.
    pose.translation.x = 9;
    try t.expectEqual(R.ok, api.world_transform_set(entity, &pose));
    try t.expectEqual(R.ok, follow(me, hero, entity));
    try g.tick();
    _ = try g.frame(0);
    try t.expectEqual(@as(f32, 9), g.drawn(hero).pose_world.cols[3][0]);

    // Its leg, where the entity is now.
    try t.expectEqual(R.ok, api.animator_play(entity, &.{ .clip = .from("idle") }));
    pose.translation.x = 4;
    try t.expectEqual(R.ok, api.world_transform_set(entity, &pose));
    try t.expectEqual(R.ok, api.render3d_instance_foot_probes(hero, &probes, 2, &count));
    try t.expectEqual(@as(u32, 1), count);
    try t.expectApproxEqAbs(@as(f32, 4), probes[0].origin.x, 1e-5);
    try t.expectApproxEqAbs(@as(f32, -5), probes[0].origin.z, 1e-5);
    try t.expect(probes[0].direction.y < -0.99 and probes[0].distance > 0);
    try t.expectEqual(R.ok, api.render3d_instance_foot_probes(hero, null, 0, &count));
    try t.expectEqual(@as(u32, 1), count);
    try t.expectEqual(R.invalid_argument, api.render3d_instance_foot_probes(hero, null, 1, &count));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_foot_probes(hero, &probes, 2, null));

    const feetOf = api.render3d_instance_feet;
    var wrong: [4]a.Ground = @splat(ground);
    wrong[0].normal.y = 0;
    wrong[1].point.x = std.math.nan(f32);
    wrong[2].normal.x = std.math.inf(f32);
    wrong[3].reserved[1] = 1;
    for (&wrong) |*each| try t.expectEqual(R.invalid_argument, feetOf(hero, each[0..1].ptr, 1, 0));
    try t.expectEqual(R.invalid_argument, feetOf(hero, &.{ ground, ground }, 2, 0));
    try t.expectEqual(R.invalid_argument, feetOf(hero, null, 1, 0));
    // A leg over nothing need say nothing else that makes sense.
    wrong[1].hit = 0;
    try t.expectEqual(R.ok, feetOf(hero, wrong[1..2].ptr, 1, 0));
    try t.expectEqual(R.not_found, api.render3d_instance_aim(hero, .from("tail"), &sight));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_aim(hero, .from("head"), &.{ .x = std.math.nan(f32), .y = 0, .z = 0 }));

    const settle = struct {
        fn run(game: *Game, instance: d3.Instance) ![2]f32 {
            for (0..120) |_| try game.tick();
            _ = try game.frame(1);
            const palette = game.drawn(instance).palette;
            return .{ palette[2].cols[3][1], palette[3].cols[2][0] };
        }
    }.run;
    try t.expectEqual(R.ok, feetOf(hero, &.{ground}, 1, 1));
    try t.expect(g.host.animation.follows.items[0].hold);
    try t.expectEqual(R.ok, api.render3d_instance_aim(hero, .from("head"), &sight));
    const stood = try settle(g, hero);
    try t.expectApproxEqAbs(@as(f32, 0.15), stood[0], 0.005);
    try t.expect(@abs(stood[1]) > 0.1);
    // Both cleared, it is as its clip has it again.
    try t.expectEqual(R.ok, feetOf(hero, null, 0, 1));
    try t.expectEqual(R.ok, api.render3d_instance_aim(hero, .from("head"), null));
    // By and by: a tick later it still stands most of the way up.
    try g.tick();
    _ = try g.frame(1);
    try t.expect(g.drawn(hero).palette[2].cols[3][1] > 0.1);
    const eased = try settle(g, hero);
    try t.expectApproxEqAbs(@as(f32, 0.05), eased[0], 1e-4);
    try t.expectApproxEqAbs(@as(f32, 0), eased[1], 1e-4);

    // Stopped by hand, by its entity's end, and by its own; each gives the room back.
    try t.expectEqual(R.ok, follow(me, hero, .none));
    try t.expectEqual(R.ok, follow(me, hero, .none));
    try t.expectEqual(@as(u64, 0), g.host.used(me, .animated_instances));
    try t.expectEqual(@as(u32, 0), try g.frame(1));
    const brief = try Game.spawn("demo:set", "");
    try t.expectEqual(R.ok, follow(me, second, brief));
    try g.tick();
    try t.expectEqual(@as(u32, 1), try g.frame(1));
    try t.expectEqual(R.ok, api.world_destroy_entity(brief));
    try t.expectEqual(@as(u32, 0), try g.frame(1));
    try t.expectEqual(R.ok, follow(me, second, entity));
    try t.expectEqual(R.ok, api.render3d_instance_destroy(second));
    try t.expectEqual(@as(u64, 0), g.host.used(me, .animated_instances));
    try t.expectEqual(R.ok, follow(me, hero, entity));
    try g.tick();
    try t.expectEqual(@as(usize, 1), g.host.animation.follows.items.len);
    try t.expectEqual(@as(u32, 1), try g.frame(1));

    // With no rigs lent there is nothing to follow with. A mod that is gone follows nobody.
    const rigs = g.host.rigs;
    g.host.rigs = null;
    try t.expectEqual(R.unavailable, follow(me, hero, entity));
    try t.expectEqual(R.unavailable, api.render3d_instance_feet(hero, null, 0, 0));
    g.host.rigs = rigs;
    g.host.refuseMod(me);
    try t.expectEqual(@as(usize, 0), g.host.animation.follows.items.len);
}
