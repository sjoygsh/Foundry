//! v10's navigation, call by call (`docs/design/public-api-v10.md` §14.2). The same from C, with
//! characters the mod moves, is `engine/tests/abi_nav.zig`'s.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const nav = @import("nav");
const scene = @import("scene");

const api = @import("api.zig");
const d3 = @import("public3d_types.zig");
const frame_types = @import("frame_types.zig");
const host_mod = @import("host.zig");
const n = @import("nav_types.zig");
const policy = @import("policy.zig");
const test_engine = @import("test_engine.zig");
const types = @import("types.zig");
const work_types = @import("work_types.zig");

const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const Host = host_mod.HostOf(test_engine.TestEngine);
const Manual = core.tasks.Manual;
const Mod = types.Mod;
const R = types.Result;
const v10 = api.TableOf(Host).v10;
const nan = std.math.nan(f32);
const dt: f32 = 1.0 / 60.0;

fn id(name: []const u8) core.ContentId {
    return .fromString(name);
}
fn v(x: f32, y: f32, z: f32) d3.Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// Twelve metres by six, and a ledge a metre up over its far three. Mud lies across the near half
/// of the way there, z 0 to 3; a ladder goes up at z 1 and a drop comes down at z 5.
const ground = [4]core.math.Vec3{ .init(0, 0, 0), .init(0, 0, 6), .init(12, 0, 6), .init(12, 0, 0) };
const ledge = [6]core.math.Vec3{ .init(9, 1, 0), .init(9, 1, 6), .init(12, 1, 6), .init(12, 1, 0), .init(9, 0, 0), .init(9, 0, 6) };
const quad = [6]u32{ 0, 1, 2, 0, 2, 3 };
const ledge_indices = quad ++ [6]u32{ 4, 5, 1, 4, 1, 0 };
const start = v(1, 0, 1.5);
const beyond_mud = v(8, 0, 1.5);
const on_ledge = v(11, 1, 3);
const near = v(0.5, 0.5, 0.5);

const agent_text = "agent_radius 0.3 agent_height 1.8 agent_climb 0.35 agent_slope 0.785398";

const Fixture = struct {
    engine: test_engine.TestEngine,
    host: Host = .{},
    manual: Manual,
    a: Mod = .none,
    b: Mod = .none,

    fn init(queue: u32) !*Fixture {
        const gpa = testing.allocator;
        const f = try gpa.create(Fixture);
        f.* = .{ .engine = try .init(gpa), .manual = try .init(gpa, queue) };
        f.engine.settle();
        f.host = .{ .engine = &f.engine, .tasks = f.manual.tasks(), .tasks_allocator = gpa, .calls_frames = true, .policy = .{ .of = &small } };
        f.host.bind();
        f.a = try f.host.issueMod(id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(id("b:mod"), "b:mod");

        try asset.schemas.registerAll(gpa, &f.engine.schemas);
        if (f.engine.schemas.find(asset.nav_mesh.nav_mesh.id) == null) try asset.nav_mesh.registerAll(gpa, &f.engine.schemas);
        try f.engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
        const mud = " { area demo:a.mud min { x 4 y -0.5 z 0 } max { x 6 y 0.5 z 3 } }";
        const corner = " { area demo:a.sand min { x 0 y -0.5 z 5 } max { x 1 y 0.5 z 6 } }";
        const package = try f.engine.loadPackage("demo:content", "foundry:collision_mesh demo:c.ground { source \"ground.fcol\" }\n" ++
            "foundry:collision_mesh demo:c.ledge { source \"ledge.fcol\" }\n" ++
            "foundry:collision_mesh demo:c.missing { source \"missing.fcol\" }\n" ++
            "foundry:nav_area demo:a.mud { cost 1 }\nfoundry:nav_area demo:a.sand { cost 1 }\nfoundry:nav_area demo:a.nowhere { cost 1 }\n" ++
            "foundry:nav_mesh demo:n.floor { sources [ demo:c.ground demo:c.missing demo:c.ledge ] " ++ agent_text ++ " volumes [" ++ mud ++ " ]\n" ++
            " links [ { kind \"ladder\" from { x 8 y 0 z 1 } to { x 10 y 1 z 1 } } { kind \"drop\" from { x 10 y 1 z 5 } to { x 8 y 0 z 5 } } { kind \"jump\" from { x 50 y 0 z 0 } to { x 51 y 0 z 0 } } ] }\n" ++
            "foundry:nav_mesh demo:n.other { sources [ demo:c.ground ] " ++ agent_text ++ " volumes [" ++ corner ++ mud ++ " ] }\n" ++
            "foundry:nav_mesh demo:n.empty { sources [ demo:c.missing ] " ++ agent_text ++ " }\n" ++
            "foundry:nav_mesh demo:n.wrong { sources [ demo:a.mud ] " ++ agent_text ++ " }\n");
        const floor = try asset.collision_mesh.write(gpa, &ground, &quad);
        defer gpa.free(floor);
        try f.engine.writeSource(package, "ground.fcol", floor);
        const upper = try asset.collision_mesh.write(gpa, &ledge, &ledge_indices);
        defer gpa.free(upper);
        try f.engine.writeSource(package, "ledge.fcol", upper);
        return f;
    }

    fn small(_: ?*anyopaque, who: core.ContentId) policy.Policy {
        return if (who.eql(id("a:mod"))) .{ .limits = .{ .nav_meshes = 2, .crowds = 2, .agents = 6 } } else .{};
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.engine.deinit();
        f.manual.deinit();
        testing.allocator.destroy(f);
    }

    /// A mesh of the caller's, built and on its tick.
    fn mesh(f: *Fixture, who: Mod, recipe: []const u8, boxes: []const n.Box) !n.Mesh {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        var out: n.Mesh = .none;
        try expectEqual(R.ok, v10.nav_mesh_build(who, id(recipe), boxes.ptr, @intCast(boxes.len), 1, &out));
        f.host.pump();
        try expectEqual(work_types.succeeded, (try stateOf(out)).state);
        return out;
    }

    fn system(f: *Fixture, who: Mod, ctx: ?*anyopaque, update: types.SystemUpdate) !void {
        const slot = f.host.openSystem(who, .{ .ctx = ctx, .update = update }) orelse return error.TestUnexpectedResult;
        defer f.host.closeSystem(slot);
        var world: scene.World = undefined; // never read: the ABI drops it
        Host.systemUpdate(slot, &world, .{ .tick = 0, .delta = .{ .ns = 1 } });
    }
};

fn stateOf(mesh: n.Mesh) !n.MeshState {
    var state: n.MeshState = .{};
    try expectEqual(R.ok, v10.nav_mesh_state(mesh, &state));
    return state;
}

fn box(at: d3.Vec3, half: d3.Vec3) n.Box {
    return .{ .half_extents = half, .pose = .{ .position = at, .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 1 } } };
}

/// How far toward +Z a path strays, and what it answered.
fn strays(mesh: n.Mesh, desc: n.PathDesc) !struct { f32, n.Path } {
    var corners: [16]n.Corner = undefined;
    var path: n.Path = .{};
    try expectEqual(R.ok, v10.nav_path(mesh, &desc, &corners, corners.len, &path));
    var most: f32 = desc.from.z;
    for (corners[0..path.count]) |corner| most = @max(most, corner.point.z);
    return .{ most, path };
}

const Order = enum { immediate, forward, reverse, only_when_due, full_queue, pool };

/// A mod's system: two meshes asked for on the first tick, a crowd put on the first to come and
/// moved to the second, and its agent walked over them.
const Walker = struct {
    who: Mod,
    tick: u32 = 0,
    meshes: [2]n.Mesh = @splat(.none),
    crowd: n.Crowd = .none,
    agent: n.Agent = .none,
    seen: [8][2]u32 = undefined,
    wrong: u32 = 0,

    fn ok(self: *Walker, result: R) void {
        if (result != .ok) self.wrong += 1;
    }

    fn update(ctx: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
        const self: *Walker = @ptrCast(@alignCast(ctx.?));
        defer self.tick += 1;
        if (self.tick == 0) {
            self.ok(v10.nav_mesh_build(self.who, id("demo:n.floor"), null, 0, 5, &self.meshes[0]));
            self.ok(v10.nav_mesh_build(self.who, id("demo:n.other"), null, 0, 2, &self.meshes[1]));
        }
        for (self.meshes, 0..) |mesh, i| {
            var state: n.MeshState = .{};
            self.ok(v10.nav_mesh_state(mesh, &state));
            if (self.tick < self.seen.len) self.seen[self.tick][i] = state.state;
        }
        if (self.tick == 2) {
            self.ok(v10.nav_crowd_create(self.who, self.meshes[1], &.{ .max_agents = 2 }, &self.crowd));
            self.ok(v10.nav_crowd_add(self.crowd, &.{}, start, &self.agent));
            self.ok(v10.nav_crowd_set_target(self.crowd, self.agent, on_ledge));
        }
        if (self.tick == 5) self.ok(v10.nav_crowd_set_mesh(self.crowd, self.meshes[0]));
        if (self.tick >= 2) self.ok(v10.nav_crowd_step(self.crowd, dt));
    }
};

test "a system has a mesh on exactly its tick, in every completion order, and its crowd walks the same way" {
    var first: ?u64 = null;
    for (std.enums.values(Order)) |order| {
        const f = try Fixture.init(if (order == .full_queue) 0 else 4);
        defer f.deinit();
        const pool = try f.engine.os.startBackground(testing.allocator, .{ .count = 2 });
        defer pool.deinit();
        switch (order) {
            .immediate => f.host.tasks = core.tasks.immediate,
            .pool => f.host.tasks = pool.tasks(),
            else => {},
        }
        defer f.host.navigation.releaseOwner(&f.host, null);

        var walker: Walker = .{ .who = f.a };
        for (0..900) |_| {
            f.host.pump();
            try f.system(f.a, &walker, Walker.update);
            switch (order) {
                .forward => f.manual.runAll(),
                .reverse => while (f.manual.pending() > 0) f.manual.runLast(),
                else => {},
            }
        }
        try expectEqual(@as(u32, 0), walker.wrong);
        for (walker.seen, 0..) |seen, tick| {
            try expectEqual(if (tick < 5) work_types.pending else work_types.succeeded, seen[0]);
            try expectEqual(if (tick < 2) work_types.pending else work_types.succeeded, seen[1]);
        }
        switch (order) {
            .immediate, .forward, .reverse => try expectEqual(@as(u64, 0), f.host.waitsOf(f.a)),
            .only_when_due, .full_queue => try expectEqual(@as(u64, 2), f.host.waitsOf(f.a)),
            .pool => {},
        }
        // Up the ladder, whichever thread built the floor.
        const crowd = &f.host.navigation.crowds[0].crowd;
        const agent = crowd.agent(walker.agent.unwrap(nav.AgentHandle)).?;
        try expectEqual(nav.AgentState.arrived, agent.state);
        try testing.expectApproxEqAbs(@as(f32, 1), agent.position.y, 0.1);
        const hash = crowd.hash();
        if (first) |want| try expectEqual(want, hash) else first = hash;
    }
}

test "a mesh to look at comes when it is done: no system sees it and no crowd walks on it" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var mesh: n.Mesh = .none;
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, id("demo:n.floor"), null, 0, 0, &mesh));
    try expectEqual(work_types.pending, (try stateOf(mesh)).state);
    var at: n.Location = .{};
    try expectEqual(R.refused, v10.nav_locate(mesh, start, near, &at));
    f.manual.runAll();
    const state = try stateOf(mesh);
    try expectEqual(work_types.succeeded, state.state);
    // The ground and the ledge; the recipe's third source has no file, and its jump no floor.
    try expectEqual([4]u32{ 2, 1, 2, 1 }, .{ state.sources, state.sources_omitted, state.links, state.links_unattached });
    try expect(state.polygons > 2);
    try expectEqual(@as(u32, 2), state.islands);
    try expectEqual(R.ok, v10.nav_locate(mesh, start, near, &at));

    const Look = struct {
        mesh: n.Mesh,
        got: [4]R = @splat(.ok),
        fn update(ctx: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            var seen: n.MeshState = .{};
            var found: n.Location = .{};
            var path: n.Path = .{};
            self.got = .{
                v10.nav_mesh_state(self.mesh, &seen),
                v10.nav_locate(self.mesh, start, near, &found),
                v10.nav_path(self.mesh, &.{ .from = start, .to = beyond_mud }, null, 0, &path),
                v10.nav_mesh_destroy(self.mesh),
            };
        }
    };
    var look: Look = .{ .mesh = mesh };
    try f.system(f.a, &look, Look.update);
    try expectEqual([4]R{ .refused, .refused, .refused, .refused }, look.got);

    var crowd: n.Crowd = .none;
    try expectEqual(R.refused, v10.nav_crowd_create(f.a, mesh, &.{ .max_agents = 1 }, &crowd));
    const real = try f.mesh(f.a, "demo:n.floor", &.{});
    try expectEqual(R.ok, v10.nav_crowd_create(f.a, real, &.{ .max_agents = 1 }, &crowd));
    try expectEqual(R.refused, v10.nav_crowd_set_mesh(crowd, mesh));
    // Pending is refused as much as presentation is.
    try expectEqual(R.ok, v10.nav_mesh_destroy(mesh));
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, id("demo:n.floor"), null, 0, 2, &mesh));
    try expectEqual(R.refused, v10.nav_crowd_set_mesh(crowd, mesh));
}

test "a mesh to look at that found no room is offered again when it is asked for" {
    const f = try Fixture.init(1);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var meshes: [2]n.Mesh = @splat(.none);
    for (&meshes) |*mesh| try expectEqual(R.ok, v10.nav_mesh_build(f.a, id("demo:n.other"), null, 0, 0, mesh));
    f.manual.runAll();
    try expectEqual(work_types.succeeded, (try stateOf(meshes[0])).state);
    try expectEqual(work_types.pending, (try stateOf(meshes[1])).state);
    try expectEqual(@as(u32, 1), f.manual.pending());
    f.manual.runAll();
    try expectEqual(work_types.succeeded, (try stateOf(meshes[1])).state);
}

test "a frame callback builds and asks for what it looks at, and touches no tick's mesh" {
    const f = try Fixture.init(4);
    defer f.deinit();
    f.host.tasks = core.tasks.immediate;
    const Draw = struct {
        who: Mod,
        ticks: n.Mesh,
        got: [6]R = @splat(.internal),
        fn run(ctx: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            var mine: n.Mesh = .none;
            var path: n.Path = .{};
            const want: n.PathDesc = .{ .from = start, .to = beyond_mud };
            self.got = .{
                v10.nav_mesh_build(self.who, id("demo:n.floor"), null, 0, 1, &mine),
                v10.nav_mesh_destroy(self.ticks),
                v10.nav_path(self.ticks, &want, null, 0, &path),
                v10.nav_mesh_build(self.who, id("demo:n.floor"), null, 0, 0, &mine),
                v10.nav_path(mine, &want, null, 0, &path),
                v10.nav_mesh_destroy(mine),
            };
        }
    };
    var draw: Draw = .{ .who = f.a, .ticks = try f.mesh(f.a, "demo:n.floor", &.{}) };
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try expectEqual(R.ok, v10.frame_callback_register(f.a, &.{ .ctx = &draw, .run = Draw.run }));
    }
    f.host.frame(.{});
    try expectEqual([6]R{ .refused, .refused, .ok, .ok, .ok, .ok }, draw.got);
}

test "a path goes round what it is told to, climbs what it may, and says how much of it there is" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const mesh = try f.mesh(f.a, "demo:n.floor", &.{});
    const mud = id("demo:a.mud");

    var at: n.Location = .{};
    try expectEqual(R.ok, v10.nav_locate(mesh, v(5, 0.2, 1.5), near, &at));
    try expect(at.area.eql(mud));
    try testing.expectApproxEqAbs(@as(f32, 0), at.point.y, 0.06);
    try expectEqual(R.ok, v10.nav_locate(mesh, start, near, &at));
    try expect(at.area.isNone());
    try expectEqual(R.not_found, v10.nav_locate(mesh, v(-3, 0, 0), near, &at));

    // Straight over the mud; round it when it is dear, and when it is forbidden.
    var desc: n.PathDesc = .{ .from = start, .to = beyond_mud, .extent = near };
    const straight = try strays(mesh, desc);
    try expect(straight[0] < 1.6 and straight[1].complete == 1);
    for ([_]f32{ 40, 0 }) |scale| {
        desc.filter = .{ .areas = &[_]n.AreaCost{.{ .area = mud, .scale = scale }}, .area_count = 1 };
        const round = try strays(mesh, desc);
        try expect(round[0] > 2.9 and round[1].complete == 1);
    }
    // An area this mesh has none of changes nothing.
    desc.filter = .{ .areas = &[_]n.AreaCost{.{ .area = id("demo:a.nowhere"), .scale = 0 }}, .area_count = 1 };
    try expectEqual(straight, try strays(mesh, desc));

    // Up by the ladder, whose corner says so.
    desc = .{ .from = start, .to = on_ledge, .extent = near };
    var corners: [16]n.Corner = undefined;
    var path: n.Path = .{};
    try expectEqual(R.ok, v10.nav_path(mesh, &desc, &corners, corners.len, &path));
    try expect(path.complete == 1 and path.count == path.total and path.count >= 2);
    const foot = for (corners[0..path.count]) |corner| {
        if (corner.by != n.walk) break corner;
    } else return error.TestUnexpectedResult;
    try expectEqual(n.ladder, foot.by);
    try testing.expectApproxEqAbs(@as(f32, 8), foot.point.x, 0.05);
    try testing.expectApproxEqAbs(@as(f32, 10), foot.land.x, 0.05);
    try testing.expectApproxEqAbs(@as(f32, 1), foot.land.y, 0.06);
    try testing.expectApproxEqAbs(on_ledge.x, corners[path.count - 1].point.x, 1e-4);

    // The start of it, for less room, and none of it.
    var one: [2]n.Corner = @splat(.{ .arc = 77 });
    var short: n.Path = .{};
    try expectEqual(R.ok, v10.nav_path(mesh, &desc, &one, 1, &short));
    try expectEqual([2]u32{ 1, path.total }, .{ short.count, short.total });
    try expectEqual(corners[0], one[0]);
    try expectEqual(@as(f32, 77), one[1].arc);
    try expectEqual(R.ok, v10.nav_path(mesh, &desc, null, 0, &short));
    try expectEqual([2]u32{ 0, path.total }, .{ short.count, short.total });

    // With no ladder it gets as near as it can. The drop goes down alone.
    desc.filter.excluded_links = 1 << n.ladder;
    const below = try strays(mesh, desc);
    try expectEqual(@as(types.Bool, 0), below[1].complete);
    try testing.expectApproxEqAbs(@as(f32, 0), below[1].end.y, 0.06);
    desc = .{ .from = on_ledge, .to = start, .extent = near, .filter = .{ .excluded_links = 1 << n.ladder } };
    try expectEqual(@as(types.Bool, 1), (try strays(mesh, desc))[1].complete);
    desc.filter.excluded_links = 1 << n.drop;
    try expectEqual(@as(types.Bool, 0), (try strays(mesh, desc))[1].complete);
}

test "a mod's own boxes shut a way, where they stand and as they are turned" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    // Across the whole floor, but for a quarter turn that leaves it along it.
    var wall = box(v(3, 1, 3), v(3.2, 1, 0.2));
    const half: f32 = @sqrt(0.5);
    const along = try f.mesh(f.a, "demo:n.other", &.{wall});
    wall.pose.rotation = .{ .x = 0, .y = half, .z = 0, .w = half };
    const across = try f.mesh(f.a, "demo:n.other", &.{wall});
    const desc: n.PathDesc = .{ .from = start, .to = beyond_mud, .extent = near };
    try expectEqual(@as(types.Bool, 1), (try strays(along, desc))[1].complete);
    try expectEqual(@as(types.Bool, 0), (try strays(across, desc))[1].complete);
    try expectEqual(@as(u32, 2), (try stateOf(across)).sources);
}

test "what an agent is told of areas follows it to a mesh that numbers them otherwise" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const meshes = [2]n.Mesh{ try f.mesh(f.a, "demo:n.floor", &.{}), try f.mesh(f.a, "demo:n.other", &.{}) };
    const mud = id("demo:a.mud");
    const numbered = &f.host.navigation.meshes;
    try expect(numbered[0].area_ids[0].eql(mud) and numbered[1].area_ids[1].eql(mud));

    const Go = struct {
        /// The furthest toward +Z an agent goes on its way past the mud.
        fn stray(crowd: n.Crowd, agent: n.Agent, to: d3.Vec3) !f32 {
            try expectEqual(R.ok, v10.nav_crowd_set_target(crowd, agent, to));
            var most: f32 = 0;
            for (0..900) |_| {
                try expectEqual(R.ok, v10.nav_crowd_step(crowd, dt));
                var wish: n.Wish = .{};
                try expectEqual(R.ok, v10.nav_crowd_wish(crowd, agent, &wish));
                most = @max(most, wish.position.z);
                if (wish.state == @intFromEnum(nav.AgentState.arrived)) return most;
            }
            return error.TestUnexpectedResult;
        }
    };
    var crowd: n.Crowd = .none;
    var agent: n.Agent = .none;
    try expectEqual(R.ok, v10.nav_crowd_create(f.a, meshes[0], &.{ .max_agents = 2 }, &crowd));
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{ .speed = 4 }, start, &agent));
    try expect(try Go.stray(crowd, agent, beyond_mud) < 2);
    try expectEqual(R.ok, v10.nav_crowd_set_area_cost(crowd, agent, mud, 0));
    try expect(try Go.stray(crowd, agent, start) > 2.9);
    try expectEqual(R.ok, v10.nav_crowd_set_mesh(crowd, meshes[1]));
    try expect(try Go.stray(crowd, agent, beyond_mud) > 2.9);
    try expectEqual(R.ok, v10.nav_crowd_set_area_cost(crowd, agent, mud, 1));
    try expect(try Go.stray(crowd, agent, start) < 2);

    // One added in the same slot starts with its own, and one given a filter has it.
    try expectEqual(R.ok, v10.nav_crowd_set_area_cost(crowd, agent, mud, 0));
    try expectEqual(R.ok, v10.nav_crowd_remove(crowd, agent));
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{ .speed = 4 }, start, &agent));
    try expectEqual(R.ok, v10.nav_crowd_set_mesh(crowd, meshes[1]));
    try expect(try Go.stray(crowd, agent, beyond_mud) < 2);
    try expectEqual(R.ok, v10.nav_crowd_remove(crowd, agent));
    const costs = [_]n.AreaCost{.{ .area = mud, .scale = 0 }};
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{ .speed = 4, .filter = .{ .areas = &costs, .area_count = 1 } }, start, &agent));
    try expect(try Go.stray(crowd, agent, beyond_mud) > 2.9);

    // Floor no volume marks has a cost too, and an area forgotten is one too many.
    try expectEqual(R.ok, v10.nav_crowd_set_area_cost(crowd, agent, .none, 2));
    try expectEqual(@as(f32, 2), f.host.navigation.crowds[0].crowd.agents[0].params.filter.area_scale[0]);
}

test "an agent is walked, stopped, placed and seen, and the crowd says what it did" {
    const f = try Fixture.init(4);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const mesh = try f.mesh(f.a, "demo:n.other", &.{});
    var crowd: n.Crowd = .none;
    try expectEqual(R.ok, v10.nav_crowd_create(f.a, mesh, &.{ .max_agents = 3 }, &crowd));
    var agent: n.Agent = .none;
    var player: n.Agent = .none;
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{}, start, &agent));
    // The player, as one with no target, is walked round.
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{}, v(2.5, 0, 1.5), &player));
    try expectEqual(R.ok, v10.nav_crowd_set_target(crowd, agent, v(4, 0, 1.5)));
    var wish: n.Wish = .{};
    var nearest: f32 = 9;
    for (0..240) |_| {
        try expectEqual(R.ok, v10.nav_crowd_step(crowd, dt));
        try expectEqual(R.ok, v10.nav_crowd_wish(crowd, agent, &wish));
        nearest = @min(nearest, std.math.hypot(wish.position.x - 2.5, wish.position.z - 1.5));
    }
    try expect(nearest > 0.55);
    try expectEqual(@as(u32, @intFromEnum(nav.AgentState.arrived)), wish.state);
    try expectEqual(@as(types.Bool, 1), wish.complete);

    // Faster, and the wish is the step it took.
    try expectEqual(R.ok, v10.nav_crowd_set_target(crowd, agent, v(8, 0, 4)));
    try expectEqual(R.ok, v10.nav_crowd_set_speed(crowd, agent, 3));
    for (0..40) |_| try expectEqual(R.ok, v10.nav_crowd_step(crowd, dt));
    try expectEqual(R.ok, v10.nav_crowd_wish(crowd, agent, &wish));
    try testing.expectApproxEqAbs(@as(f32, 3), std.math.hypot(wish.velocity.x, wish.velocity.z), 0.05);
    try testing.expectApproxEqAbs(wish.velocity.x * dt, wish.displacement.x, 1e-3);
    // Its body was held where it was.
    try expectEqual(R.ok, v10.nav_crowd_place(crowd, agent, v(1, 0, 3)));
    try expectEqual(R.ok, v10.nav_crowd_wish(crowd, agent, &wish));
    try testing.expectApproxEqAbs(@as(f32, 1), wish.position.x, 1e-4);
    try expectEqual(R.ok, v10.nav_crowd_place(crowd, player, v(50, 0, 50)));
    try expectEqual(R.ok, v10.nav_crowd_clear_target(crowd, agent));
    try expectEqual(R.ok, v10.nav_crowd_step(crowd, dt));

    var report: n.CrowdReport = .{};
    try expectEqual(R.ok, v10.nav_crowd_report(crowd, &report));
    try expectEqual(@as(u32, 2), report.agents);
    try expectEqual([6]u32{ 1, 0, 0, 0, 0, 1 }, report.agents_in);
    try expect(report.searches_total >= 2 and report.searches_most == 1 and report.searches_last_step == 0);
}

test "what a mod may own is counted, and a mesh let go early counts until its tick" {
    const f = try Fixture.init(8);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const Use = struct {
        fn of(fx: *Fixture) [3]u64 {
            return .{ fx.host.used(fx.a, .nav_meshes), fx.host.used(fx.a, .crowds), fx.host.used(fx.a, .agents) };
        }
    };
    const floor = id("demo:n.other");
    var meshes: [3]n.Mesh = @splat(.none);
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, floor, null, 0, 1, &meshes[0]));
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, floor, null, 0, 3, &meshes[1]));
    try expectEqual(R.limit, v10.nav_mesh_build(f.a, floor, null, 0, 3, &meshes[2]));
    f.host.pump();
    // Finished by a thread or not, the second holds its place until the third tick.
    try expectEqual(R.ok, v10.nav_mesh_destroy(meshes[1]));
    try expectEqual(R.invalid_handle, v10.nav_mesh_destroy(meshes[1]));
    f.manual.runAll();
    f.host.pump();
    try expectEqual([3]u64{ 2, 0, 0 }, Use.of(f));
    try expectEqual(R.limit, v10.nav_mesh_build(f.a, floor, null, 0, 3, &meshes[2]));
    f.host.pump();
    try expectEqual([3]u64{ 1, 0, 0 }, Use.of(f));
    // Nor does it tell a thread's speed by going at once when it happens to be finished.
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, floor, null, 0, 2, &meshes[2]));
    f.manual.runAll();
    try expectEqual(R.ok, v10.nav_mesh_destroy(meshes[2]));
    try expectEqual([3]u64{ 2, 0, 0 }, Use.of(f));
    f.host.pump();
    try expectEqual([3]u64{ 2, 0, 0 }, Use.of(f));
    f.host.pump();
    try expectEqual([3]u64{ 1, 0, 0 }, Use.of(f));
    // One nobody has begun even by its tick stops counting on it all the same, and is freed later.
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, floor, null, 0, 1, &meshes[2]));
    try expectEqual(R.ok, v10.nav_mesh_destroy(meshes[2]));
    f.host.pump();
    try expectEqual([3]u64{ 1, 0, 0 }, Use.of(f));
    try expect(f.host.navigation.meshes[1].active);
    f.manual.runAll();
    f.host.pump();
    try expect(!f.host.navigation.meshes[1].active);
    // For presentation, it goes when it is done.
    try expectEqual(R.ok, v10.nav_mesh_build(f.a, floor, null, 0, 0, &meshes[2]));
    try expectEqual(R.ok, v10.nav_mesh_destroy(meshes[2]));
    try expectEqual([3]u64{ 2, 0, 0 }, Use.of(f));
    f.manual.runAll();
    f.host.pump();
    try expectEqual([3]u64{ 1, 0, 0 }, Use.of(f));

    var crowds: [3]n.Crowd = @splat(.none);
    try expectEqual(R.limit, v10.nav_crowd_create(f.a, meshes[0], &.{ .max_agents = 7 }, &crowds[0]));
    try expectEqual(R.ok, v10.nav_crowd_create(f.a, meshes[0], &.{ .max_agents = 1 }, &crowds[0]));
    try expectEqual(R.limit, v10.nav_crowd_create(f.a, meshes[0], &.{ .max_agents = 6 }, &crowds[1]));
    try expectEqual(R.ok, v10.nav_crowd_create(f.a, meshes[0], &.{ .max_agents = 2 }, &crowds[1]));
    try expectEqual(R.limit, v10.nav_crowd_create(f.a, meshes[0], &.{ .max_agents = 1 }, &crowds[2]));
    try expectEqual([3]u64{ 1, 2, 3 }, Use.of(f));
    var agent: n.Agent = .none;
    try expectEqual(R.ok, v10.nav_crowd_add(crowds[0], &.{}, start, &agent));
    try expectEqual(R.limit, v10.nav_crowd_add(crowds[0], &.{}, start, &agent));

    // Not from under a crowd, and then yes.
    try expectEqual(R.refused, v10.nav_mesh_destroy(meshes[0]));
    try expectEqual(R.ok, v10.nav_crowd_destroy(crowds[0]));
    try expectEqual(R.refused, v10.nav_mesh_destroy(meshes[0]));
    try expectEqual(R.ok, v10.nav_crowd_destroy(crowds[1]));
    try expectEqual(R.ok, v10.nav_mesh_destroy(meshes[0]));
    try expectEqual([3]u64{ 0, 0, 0 }, Use.of(f));
}

test "every refusal of the navigation calls" {
    const f = try Fixture.init(4);
    defer f.deinit();
    f.host.tasks = core.tasks.immediate;
    const theirs = try f.mesh(f.a, "demo:n.other", &.{});
    var their_crowd: n.Crowd = .none;
    var their_agent: n.Agent = .none;
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try expectEqual(R.ok, v10.nav_crowd_create(f.a, theirs, &.{ .max_agents = 1 }, &their_crowd));
        try expectEqual(R.ok, v10.nav_crowd_add(their_crowd, &.{}, start, &their_agent));
    }
    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    const mesh = try f.mesh(f.b, "demo:n.other", &.{});
    var out: n.Mesh = .none;
    const floor = id("demo:n.other");

    // Building.
    try expectEqual(R.refused, v10.nav_mesh_build(f.a, floor, null, 0, 1, &out));
    try expectEqual(R.invalid_argument, v10.nav_mesh_build(f.b, floor, null, 1, 1, &out));
    try expectEqual(R.invalid_argument, v10.nav_mesh_build(f.b, .none, null, 0, 1, &out));
    try expectEqual(R.not_found, v10.nav_mesh_build(f.b, id("demo:n.nothing"), null, 0, 1, &out));
    try expectEqual(R.invalid_argument, v10.nav_mesh_build(f.b, id("demo:a.mud"), null, 0, 1, &out));
    try expectEqual(R.invalid_argument, v10.nav_mesh_build(f.b, id("demo:n.wrong"), null, 0, 1, &out));
    const many: [257]n.Box = @splat(box(v(0, 0, 0), v(1, 1, 1)));
    try expectEqual(R.limit, v10.nav_mesh_build(f.b, floor, &many, 257, 1, &out));
    var boxes: [6]n.Box = @splat(box(v(0, 0, 0), v(1, 1, 1)));
    boxes[0].half_extents.y = 0;
    boxes[1].half_extents.x = nan;
    boxes[2].half_extents.z = 9000;
    boxes[3].pose.position.x = 9000;
    boxes[4].pose.rotation.w = 0;
    boxes[5].pose.position.z = nan;
    for (&boxes) |*wrong| try expectEqual(R.invalid_argument, v10.nav_mesh_build(f.b, floor, @ptrCast(wrong), 1, 1, &out));
    try expect(out.isNone());
    // Nothing left to build from is the build's to say.
    try expectEqual(R.ok, v10.nav_mesh_build(f.b, id("demo:n.empty"), null, 0, 1, &out));
    f.host.pump();
    const empty = try stateOf(out);
    try expectEqual(work_types.failed, empty.state);
    try expectEqual(@intFromEnum(R.invalid_argument), empty.result);
    try expectEqual([3]u32{ 0, 1, 0 }, .{ empty.sources, empty.sources_omitted, empty.polygons });
    var at: n.Location = .{};
    try expectEqual(R.refused, v10.nav_locate(out, start, near, &at));
    try expectEqual(R.ok, v10.nav_mesh_destroy(out));

    // Another mod's, a stale one, and the sizes.
    var state: n.MeshState = .{};
    var path: n.Path = .{};
    const desc: n.PathDesc = .{ .from = start, .to = beyond_mud };
    for ([_]n.Mesh{ theirs, out }, [_]R{ .refused, .invalid_handle }) |wrong, want| {
        try expectEqual(want, v10.nav_mesh_state(wrong, &state));
        try expectEqual(want, v10.nav_locate(wrong, start, near, &at));
        try expectEqual(want, v10.nav_path(wrong, &desc, null, 0, &path));
        try expectEqual(want, v10.nav_mesh_destroy(wrong));
        var crowd: n.Crowd = .none;
        try expectEqual(want, v10.nav_crowd_create(f.b, wrong, &.{}, &crowd));
    }
    state.size = 8;
    at.size = 8;
    path.size = 8;
    try expectEqual(R.invalid_argument, v10.nav_mesh_state(mesh, &state));
    try expectEqual(R.invalid_argument, v10.nav_locate(mesh, start, near, &at));
    try expectEqual(R.invalid_argument, v10.nav_path(mesh, &desc, null, 0, &path));
    at = .{};
    path = .{};
    try expectEqual(R.invalid_argument, v10.nav_locate(mesh, v(nan, 0, 0), near, &at));
    try expectEqual(R.invalid_argument, v10.nav_locate(mesh, start, v(1, -1, 1), &at));
    try expectEqual(R.invalid_argument, v10.nav_locate(mesh, start, v(1, nan, 1), &at));

    // Paths, whose filter an agent's shares.
    const mud = id("demo:a.mud");
    const ten: [10]n.AreaCost = @splat(.{ .area = mud });
    const Case = struct { n.PathDesc, R };
    const base: n.PathDesc = .{ .from = start, .to = beyond_mud };
    var cases: [14]Case = @splat(.{ base, .invalid_argument });
    cases[0][0].size = 8;
    cases[1][0].from.x = nan;
    cases[2][0].to.z = nan;
    cases[3][0].extent.y = -1;
    cases[4][0].filter.area_count = 1;
    cases[5][0].filter.excluded_links = 1;
    cases[6][0].filter.excluded_links = 1 << 4;
    cases[7][0].filter = .{ .areas = &[_]n.AreaCost{.{ .area = mud, .scale = 0.5 }}, .area_count = 1 };
    cases[8][0].filter = .{ .areas = &[_]n.AreaCost{.{ .area = mud, .scale = nan }}, .area_count = 1 };
    cases[9][0].filter = .{ .areas = &[_]n.AreaCost{.{ .area = mud, .reserved = 1 }}, .area_count = 1 };
    cases[10][0].filter = .{ .areas = &[_]n.AreaCost{.{ .area = floor }}, .area_count = 1 };
    cases[11] = .{ .{ .from = start, .to = beyond_mud, .filter = .{ .areas = &ten, .area_count = 10 } }, .limit };
    cases[12] = .{ .{ .from = start, .to = beyond_mud, .filter = .{ .areas = &[_]n.AreaCost{.{ .area = id("demo:a.nothing") }}, .area_count = 1 } }, .not_found };
    cases[13] = .{ .{ .from = start, .to = v(-20, 0, 0) }, .not_found };
    for (cases) |case| try expectEqual(case[1], v10.nav_path(mesh, &case[0], null, 0, &path));
    try expectEqual(R.not_found, v10.nav_path(mesh, &.{ .from = v(-20, 0, 0), .to = start }, null, 0, &path));
    try expectEqual(R.invalid_argument, v10.nav_path(mesh, &desc, null, 1, &path));

    // Crowds.
    var crowd: n.Crowd = .none;
    var options: [6]n.CrowdDesc = @splat(.{ .max_agents = 2 });
    options[0].size = 8;
    options[1].max_agents = 0;
    options[2].max_searches_per_step = 0;
    options[3].max_nodes = 0;
    options[4].max_nodes = 65_537;
    options[5].horizon = nan;
    for (options) |wrong| try expectEqual(R.invalid_argument, v10.nav_crowd_create(f.b, mesh, &wrong, &crowd));
    try expectEqual(R.refused, v10.nav_crowd_create(f.a, mesh, &.{ .max_agents = 2 }, &crowd));
    try expectEqual(R.ok, v10.nav_crowd_create(f.b, mesh, &.{ .max_agents = 2 }, &crowd));
    try expectEqual(R.refused, v10.nav_crowd_set_mesh(crowd, theirs));
    try expectEqual(R.invalid_handle, v10.nav_crowd_set_mesh(crowd, out));

    var agent: n.Agent = .none;
    var agents: [9]n.AgentDesc = @splat(.{});
    agents[0].size = 8;
    agents[1].radius = 0;
    agents[2].height = nan;
    agents[3].speed = 0;
    agents[4].acceleration = -1;
    agents[5].arrival_radius = 0;
    agents[6].replan_ticks = 0;
    agents[7].target_extent.x = -1;
    agents[8].filter.excluded_links = 1;
    for (agents) |wrong| try expectEqual(R.invalid_argument, v10.nav_crowd_add(crowd, &wrong, start, &agent));
    try expectEqual(R.invalid_argument, v10.nav_crowd_add(crowd, &.{}, v(nan, 0, 0), &agent));
    var gone: n.Agent = .none;
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{}, start, &gone));
    try expectEqual(R.ok, v10.nav_crowd_remove(crowd, gone));
    try expectEqual(R.ok, v10.nav_crowd_add(crowd, &.{}, start, &agent));

    var report: n.CrowdReport = .{};
    var wish: n.Wish = .{};
    for ([_]n.Crowd{ their_crowd, .{ .bits = crowd.bits +% (1 << 32) } }, [_]n.Agent{ their_agent, agent }, [_]R{ .refused, .invalid_handle }) |c, a, want| {
        try expectEqual(want, v10.nav_crowd_add(c, &.{}, start, &gone));
        try expectEqual(want, v10.nav_crowd_step(c, dt));
        try expectEqual(want, v10.nav_crowd_report(c, &report));
        try expectEqual(want, v10.nav_crowd_set_mesh(c, mesh));
        try expectEqual(want, v10.nav_crowd_remove(c, a));
        try expectEqual(want, v10.nav_crowd_wish(c, a, &wish));
        try expectEqual(want, v10.nav_crowd_destroy(c));
    }
    try expectEqual(R.invalid_handle, v10.nav_crowd_remove(crowd, gone));
    try expectEqual(R.invalid_handle, v10.nav_crowd_set_target(crowd, gone, start));
    try expectEqual(R.invalid_handle, v10.nav_crowd_clear_target(crowd, gone));
    try expectEqual(R.invalid_handle, v10.nav_crowd_set_speed(crowd, gone, 1));
    try expectEqual(R.invalid_handle, v10.nav_crowd_set_area_cost(crowd, gone, mud, 1));
    try expectEqual(R.invalid_handle, v10.nav_crowd_place(crowd, gone, start));
    try expectEqual(R.invalid_handle, v10.nav_crowd_wish(crowd, gone, &wish));

    try expectEqual(R.invalid_argument, v10.nav_crowd_set_target(crowd, agent, v(0, nan, 0)));
    try expectEqual(R.invalid_argument, v10.nav_crowd_set_speed(crowd, agent, 0));
    try expectEqual(R.invalid_argument, v10.nav_crowd_place(crowd, agent, v(0, nan, 0)));
    try expectEqual(R.invalid_argument, v10.nav_crowd_set_area_cost(crowd, agent, mud, 0.5));
    try expectEqual(R.not_found, v10.nav_crowd_set_area_cost(crowd, agent, id("demo:a.nothing"), 1));
    try expectEqual(R.invalid_argument, v10.nav_crowd_set_area_cost(crowd, agent, floor, 1));
    for ([_]f32{ 0, -1, nan, 1.5, std.math.inf(f32) }) |wrong| try expectEqual(R.invalid_argument, v10.nav_crowd_step(crowd, wrong));
    wish.size = 8;
    report.size = 8;
    try expectEqual(R.invalid_argument, v10.nav_crowd_wish(crowd, agent, &wish));
    try expectEqual(R.invalid_argument, v10.nav_crowd_report(crowd, &report));
}

test "a tenth area is one too many for an agent" {
    var costs: @import("navigation.zig").Costs = .{};
    for (0..nav.max_areas) |i| try expect(costs.set(.{ .hash = i + 1 }, 2));
    try expect(costs.set(.{ .hash = 1 }, 3));
    try expect(!costs.set(.{ .hash = 99 }, 2));
    try expectEqual(@as(f32, 3), costs.scales[0]);
}

test "a mod that is refused takes its meshes and crowds with it, building or not, and no one else's" {
    const f = try Fixture.init(4);
    defer f.deinit();
    for ([_]Mod{ f.a, f.b }) |who| {
        const mesh = try f.mesh(who, "demo:n.other", &.{});
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        var out: n.Mesh = .none;
        try expectEqual(R.ok, v10.nav_mesh_build(who, id("demo:n.other"), null, 0, 9, &out));
        var crowd: n.Crowd = .none;
        try expectEqual(R.ok, v10.nav_crowd_create(who, mesh, &.{ .max_agents = 2 }, &crowd));
    }
    f.host.refuseMod(f.a);
    const b = f.host.navigation.used(f.b, 0);
    try expectEqual([3]u64{ 2, 1, 2 }, .{ b.meshes, b.crowds, b.agents });
    var alive: u32 = 0;
    for (&f.host.navigation.meshes) |*slot| alive += @intFromBool(slot.active);
    for (&f.host.navigation.crowds) |*slot| alive += @intFromBool(slot.active);
    try expectEqual(@as(u32, 3), alive);
}

test "with no pool or no engine there is no navigation" {
    const f = try Fixture.init(1);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var out: n.Mesh = .none;
    f.host.tasks = null;
    try expectEqual(R.unavailable, v10.nav_mesh_build(f.a, id("demo:n.other"), null, 0, 1, &out));
    f.host.tasks = f.manual.tasks();
    f.host.engine = null;
    try expectEqual(R.unavailable, v10.nav_mesh_build(f.a, id("demo:n.other"), null, 0, 1, &out));
    f.host.engine = &f.engine;
}
