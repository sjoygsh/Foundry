//! v10's 3D bodies, characters and queries, call by call (`docs/design/public-api-v10.md` §14.2).
//! The same from C, with the game's own character, is `engine/tests/abi_bodies.zig`'s.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const physics = @import("physics3d");

const api = @import("api.zig");
const b = @import("body_types.zig");
const d3 = @import("public3d_types.zig");
const host_mod = @import("host.zig");
const policy = @import("policy.zig");
const scene = @import("scene");
const test_engine = @import("test_engine.zig");
const types = @import("types.zig");

const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;
const Host = host_mod.HostOf(test_engine.TestEngine);
const R = types.Result;
const v10 = api.TableOf(Host).v10;
const nan = std.math.nan(f32);

fn id(name: []const u8) core.ContentId {
    return .fromString(name);
}
fn v(x: f32, y: f32, z: f32) d3.Vec3 {
    return .{ .x = x, .y = y, .z = z };
}
fn at(x: f32, y: f32, z: f32) d3.Pose3D {
    return .{ .position = v(x, y, z), .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 1 } };
}

const tetrahedron = [4]d3.Vec3{ v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), v(0, 0, 1) };
/// Two triangles in the ground plane, facing up.
const square = [4]d3.Vec3{ v(-1, 0, -1), v(-1, 0, 1), v(1, 0, 1), v(1, 0, -1) };
const square_indices = [6]u32{ 0, 1, 2, 0, 2, 3 };
const square_bytes: u64 = 4 * 12 + 6 * 4;
const everything: d3.Filter3D = .{ .mask = ~@as(u32, 0), .reserved = 0, .ignore = .none };

fn sphereShape(radius: f32) d3.Shape3D {
    return .{ .kind = 0, .radius = radius, .half_height = 0, .half_extents = v(0, 0, 0) };
}
fn boxShape(x: f32, y: f32, z: f32) d3.Shape3D {
    return .{ .kind = 2, .radius = 0, .half_height = 0, .half_extents = v(x, y, z) };
}
fn kindOnly(kind: i32) d3.Shape3D {
    return .{ .kind = kind, .radius = 0, .half_height = 0, .half_extents = v(0, 0, 0) };
}
fn hullDesc() b.BodyDesc {
    return .{ .shape = kindOnly(b.hull), .positions = &tetrahedron, .position_count = 4 };
}
fn meshDesc() b.BodyDesc {
    return .{ .shape = kindOnly(b.mesh), .positions = &square, .position_count = 4, .indices = &square_indices, .index_count = 6 };
}
fn contentDesc(name: []const u8) b.BodyDesc {
    return .{ .shape = kindOnly(b.content), .content = id(name) };
}

const Fixture = struct {
    engine: test_engine.TestEngine,
    world: physics.World = .{},
    host: Host = .{},
    a: types.Mod = .none,
    b: types.Mod = .none,

    fn init() !*Fixture {
        const f = try testing.allocator.create(Fixture);
        f.* = .{ .engine = try .init(testing.allocator) };
        f.engine.settle();
        f.host = .{ .engine = &f.engine, .collision3d = &f.world, .collision3d_allocator = testing.allocator, .policy = .{ .of = &small } };
        f.host.bind();
        f.a = try f.host.issueMod(id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(id("b:mod"), "b:mod");
        return f;
    }

    fn small(_: ?*anyopaque, _: core.ContentId) policy.Policy {
        return .{ .limits = .{ .bodies = 3, .characters = 1, .geometry_bytes = square_bytes * 2 } };
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.world.deinit(testing.allocator);
        f.engine.deinit();
        testing.allocator.destroy(f);
    }

    /// Two compiled shapes, as `author` would have left them.
    fn content(f: *Fixture) !void {
        const gpa = testing.allocator;
        try asset.schemas.registerAll(gpa, &f.engine.schemas);
        try f.engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
        try f.engine.assets.registerLoader(gpa, asset.collisionHullLoader());
        const package = try f.engine.loadPackage("demo:content",
            \\foundry:collision_mesh demo:c.ground { source "ground.fcol" }
            \\foundry:collision_hull demo:c.rock { source "rock.fhul" }
            \\foundry:collision_hull demo:c.missing { source "missing.fhul" }
            \\foundry:tone demo:c.tone { }
        );
        const positions: []const core.math.Vec3 = @ptrCast(&square);
        // The second triangle is grass, and solid from above alone.
        const ground = try asset.collision_mesh.writeWith(gpa, positions, &square_indices, .{
            .surfaces = &.{id("demo:s.grass")},
            .triangle_attributes = &.{ asset.collision_mesh.plain_attribute, asset.collision_mesh.one_sided_bit },
        });
        defer gpa.free(ground);
        try f.engine.writeSource(package, "ground.fcol", ground);
        const rock = try asset.collision_hull.write(gpa, @ptrCast(&tetrahedron));
        defer gpa.free(rock);
        try f.engine.writeSource(package, "rock.fhul", rock);
    }

    fn body(f: *Fixture, who: types.Mod, desc: b.BodyDesc) !d3.Body3D {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        var out: d3.Body3D = .none;
        try expectEqual(R.ok, v10.physics3d_body_create_ex(who, &desc, &out));
        return out;
    }
};

test "a body is refused for every way its shape can be wrong, and nothing is left in the world" {
    const f = try Fixture.init();
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var out: d3.Body3D = .none;

    var many: [65]d3.Vec3 = undefined;
    for (&many, 0..) |*p, i| p.* = v(@floatFromInt(i % 5), @floatFromInt(i / 5 % 5), @floatFromInt(i / 25));
    var wrong: [27]b.BodyDesc = @splat(.{ .shape = sphereShape(1) });
    wrong[0].size -= 8;
    wrong[1].reserved = 1;
    wrong[2].kind = 2;
    wrong[3].shape.radius = nan;
    wrong[4].pose.rotation.w = 0;
    wrong[5].pose.position.x = nan;
    wrong[6].scale = v(2, 2, 2); // a sphere says its own size
    wrong[7].push = 0.5; // a static one cannot be pushed
    wrong[8].kind = 1;
    wrong[8].push = nan;
    wrong[9].positions = &tetrahedron;
    wrong[10].content = id("demo:c.rock");
    wrong[11].shape.kind = 6;
    for (wrong[12..16]) |*d| d.* = hullDesc();
    wrong[12].position_count = 3;
    wrong[13].positions = null;
    wrong[14].index_count = 3;
    wrong[15].shape.half_height = nan;
    for (wrong[16..25]) |*d| d.* = meshDesc();
    wrong[16].kind = 1; // a mesh does not move
    wrong[17].index_count = 5;
    wrong[18].indices = null;
    wrong[19].position_count = 3; // the last index is past it
    wrong[20].scale = v(0, 1, 1);
    wrong[21].scale = v(1, 101, 1);
    wrong[22].scale = v(1, nan, 1);
    wrong[23].content = id("demo:c.rock");
    wrong[24].shape.radius = 1;
    wrong[25] = .{ .shape = kindOnly(b.content) }; // names nothing
    wrong[26] = contentDesc("demo:c.rock");
    wrong[26].position_count = 1;
    for (&wrong, 0..) |*d, i| {
        errdefer std.debug.print("description {d}\n", .{i});
        try expectEqual(R.invalid_argument, v10.physics3d_body_create_ex(f.a, d, &out));
    }
    var crowded = hullDesc();
    crowded.positions = &many;
    crowded.position_count = 65;
    try expectEqual(R.limit, v10.physics3d_body_create_ex(f.a, &crowded, &out));
    crowded.position_count = 64;
    try expectEqual(R.ok, v10.physics3d_body_create_ex(f.a, &crowded, &out));
    try expectEqual(R.ok, v10.physics3d_body_destroy(out));
    // More bytes than it may have, by counts alone: the array is never read.
    var huge = meshDesc();
    huge.index_count = std.math.maxInt(u32);
    try expectEqual(R.limit, v10.physics3d_body_create_ex(f.a, &huge, &out));

    const fine: b.BodyDesc = .{ .shape = sphereShape(1) };
    try expectEqual(R.refused, v10.physics3d_body_create_ex(f.b, &fine, &out));
    try expectEqual(R.invalid_handle, v10.physics3d_body_create_ex(.none, &fine, &out));
    try expectEqual(R.invalid_argument, v10.physics3d_body_create_ex(f.a, null, &out));
    try expectEqual(R.invalid_argument, v10.physics3d_body_create_ex(f.a, &fine, null));
    try expectEqual([3]u32{ 0, 0, 0 }, .{ f.world.bodyCount(), f.world.hullCount(), f.world.meshCount() });
}

test "a body limit and a byte limit are reached, and give back what goes" {
    const f = try Fixture.init();
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var out: d3.Body3D = .none;
    const one = try f.body(f.a, meshDesc());
    _ = try f.body(f.a, meshDesc());
    try expectEqual(square_bytes * 2, f.host.used(f.a, .geometry_bytes));
    try expectEqual(R.limit, v10.physics3d_body_create_ex(f.a, &meshDesc(), &out));
    // The other mod has its own.
    _ = try f.body(f.b, meshDesc());
    try expectEqual(R.ok, v10.physics3d_body_destroy(one));
    try expectEqual(@as(u32, 2), f.world.meshCount());
    const again = try f.body(f.a, meshDesc());
    _ = try f.body(f.a, .{ .shape = sphereShape(1) });
    try expectEqual(R.limit, v10.physics3d_body_create_ex(f.a, &.{ .shape = sphereShape(1) }, &out));
    // The host takes one away itself. Its mesh counts until the slot is used again, and goes then.
    try expect(f.world.removeBody(testing.allocator, again.unwrap(physics.BodyHandle)));
    try expectEqual(square_bytes * 2, f.host.used(f.a, .geometry_bytes));
    _ = try f.body(f.a, .{ .shape = sphereShape(1) });
    try expectEqual(square_bytes, f.host.used(f.a, .geometry_bytes));
    f.host.refuseMod(f.a);
    f.host.refuseMod(f.b);
    try expectEqual([2]u32{ 0, 0 }, .{ f.world.bodyCount(), f.world.meshCount() });
}

test "a compiled shape is shared, keeps its triangles' surfaces and sides, and goes with its last body" {
    const f = try Fixture.init();
    defer f.deinit();
    try f.content();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var out: d3.Body3D = .none;
    try expectEqual(R.not_found, v10.physics3d_body_create_ex(f.a, &contentDesc("demo:c.absent"), &out));
    try expectEqual(R.invalid_argument, v10.physics3d_body_create_ex(f.a, &contentDesc("demo:c.tone"), &out));
    try expectEqual(R.not_found, v10.physics3d_body_create_ex(f.a, &contentDesc("demo:c.missing"), &out));
    var moving = contentDesc("demo:c.ground");
    moving.kind = 1;
    try expectEqual(R.invalid_argument, v10.physics3d_body_create_ex(f.a, &moving, &out));
    try expectEqual(@as(u32, 0), f.world.meshCount());

    var desc = contentDesc("demo:c.ground");
    desc.surface = id("demo:s.dirt");
    desc.user = 5;
    const ground = try f.body(f.a, desc);
    desc.pose = at(10, 0, 0);
    desc.scale = v(2, 1, 2);
    const wide = try f.body(f.a, desc);
    try expectEqual([2]u32{ 2, 1 }, .{ f.world.bodyCount(), f.world.meshCount() });
    // Compiled content is not the mod's own geometry.
    try expectEqual(@as(u64, 0), f.host.used(f.a, .geometry_bytes));
    const handle = f.engine.assets.find(id("demo:c.ground")).?;
    try expectEqual(@as(?u32, 0), f.engine.assets.refCount(handle));

    // The first triangle has no surface, so its body's answers. The second is grass, from above.
    var hit: b.Hit = .{};
    var found: types.Bool = 0;
    const down = v(0, -1, 0);
    try expectEqual(R.ok, v10.physics3d_raycast_ex(v(-0.5, 4, 0.5), down, 8, &everything, &hit, &found));
    try expect(found == 1 and hit.surface.eql(id("demo:s.dirt")) and hit.one_sided == 0 and hit.triangle == 0);
    try expectEqual([2]f32{ 4, 0.5 }, .{ hit.distance, hit.fraction });
    try expect(hit.body.eql(ground) and hit.user == 5 and hit.size == 80);
    try expectEqual(R.ok, v10.physics3d_raycast_ex(v(0.5, 4, -0.5), down, 8, &everything, &hit, &found));
    try expect(found == 1 and hit.surface.eql(id("demo:s.grass")) and hit.one_sided == 1 and hit.triangle == 1);
    try expectEqual(R.ok, v10.physics3d_raycast_ex(v(0.5, -4, -0.5), v(0, 1, 0), 8, &everything, &hit, &found));
    try expect(found == 0 and hit.surface.isNone() and hit.size == 80);
    // Twice as wide, where the other ends.
    try expectEqual(R.ok, v10.physics3d_raycast_ex(v(8.5, 4, 0.5), down, 8, &everything, &hit, &found));
    try expect(found == 1 and hit.body.eql(wide));

    var got: b.BodyDesc = .{};
    try expectEqual(R.ok, v10.physics3d_body_get_ex(wide, &got));
    try expect(got.shape.kind == b.content and got.content.eql(id("demo:c.ground")) and got.surface.eql(id("demo:s.dirt")));
    try expectEqual([2]u32{ 4, 6 }, .{ got.position_count, got.index_count });
    try expect(got.scale.x == 2 and got.positions == null);

    try expectEqual(R.ok, v10.physics3d_body_destroy(ground));
    try expectEqual(@as(u32, 1), f.world.meshCount());
    try expectEqual(R.ok, v10.physics3d_body_destroy(wide));
    try expectEqual(@as(u32, 0), f.world.meshCount());
    // A hull moves, and two mods share one.
    var rock = contentDesc("demo:c.rock");
    rock.kind = 1;
    _ = try f.body(f.a, rock);
    _ = try f.body(f.b, rock);
    try expectEqual(@as(u32, 1), f.world.hullCount());
    f.host.refuseMod(f.a);
    try expectEqual(@as(u32, 1), f.world.hullCount());
    f.host.refuseMod(f.b);
    try expectEqual(@as(u32, 0), f.world.hullCount());
}

test "a body answers for itself, and only its owner changes its scale, its push and its place" {
    const f = try Fixture.init();
    defer f.deinit();
    const theirs = try f.body(f.b, .{ .shape = sphereShape(1), .kind = 1, .pose = at(50, 0, 0) });
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var desc = hullDesc();
    desc.kind = 1;
    desc.push = 0.25;
    desc.layer = 4;
    desc.mask = 6;
    desc.user = 9;
    desc.surface = id("demo:s.stone");
    const mine = try f.body(f.a, desc);
    var got: b.BodyDesc = .{};
    try expectEqual(R.ok, v10.physics3d_body_get_ex(mine, &got));
    var expected = desc;
    expected.positions = null;
    try testing.expectEqualDeep(expected, got);
    got.size = 8;
    try expectEqual(R.invalid_argument, v10.physics3d_body_get_ex(mine, &got));
    got.size = @sizeOf(b.BodyDesc);
    try expectEqual(R.ok, v10.physics3d_body_get_ex(theirs, &got));
    try expect(got.shape.kind == 0 and got.shape.radius == 1);
    try expectEqual(R.invalid_handle, v10.physics3d_body_get_ex(.none, &got));

    const place = at(0, 1, 0);
    var moved: b.BodyMove = .{};
    try expectEqual(R.refused, v10.physics3d_body_set_scale(theirs, v(1, 1, 1)));
    try expectEqual(R.refused, v10.physics3d_body_set_push(theirs, 1));
    try expectEqual(R.refused, v10.physics3d_body_move(theirs, &place, null, 0, &moved));
    try expectEqual(R.ok, v10.physics3d_body_set_scale(mine, v(2, 3, 4)));
    for ([_]d3.Vec3{ v(0, 1, 1), v(1, nan, 1), v(1, 1, 200) }) |bad| try expectEqual(R.invalid_argument, v10.physics3d_body_set_scale(mine, bad));
    try expectEqual(R.ok, v10.physics3d_body_set_push(mine, 1));
    for ([_]f32{ -0.1, 1.1, nan }) |bad| try expectEqual(R.invalid_argument, v10.physics3d_body_set_push(mine, bad));
    const kept = f.world.body(mine.unwrap(physics.BodyHandle)).?;
    try expect(kept.scale.y == 3 and kept.push == 1);

    try expectEqual(R.invalid_argument, v10.physics3d_body_move(mine, null, null, 0, &moved));
    try expectEqual(R.invalid_argument, v10.physics3d_body_move(mine, &place, null, 1, &moved));
    try expectEqual(R.invalid_argument, v10.physics3d_body_move(mine, &at(nan, 0, 0), null, 0, &moved));
    moved.size = 0;
    try expectEqual(R.invalid_argument, v10.physics3d_body_move(mine, &place, null, 0, &moved));
    moved.size = @sizeOf(b.BodyMove);
    var crushed: [1]d3.Character = @splat(.none);
    try expectEqual(R.limit, v10.physics3d_body_move(mine, &place, &crushed, 4097, &moved));
    try expectEqual(@as(f32, 0), kept.pose.position.y);
    try expectEqual(R.ok, v10.physics3d_body_move(mine, &place, null, 0, &moved));
    try expectEqual(@as(f32, 1), kept.pose.position.y);
    const wall = try f.body(f.a, .{ .shape = sphereShape(1), .pose = at(-50, 0, 0) });
    try expectEqual(R.invalid_argument, v10.physics3d_body_move(wall, &place, null, 0, &moved));
    try expectEqual(R.ok, v10.physics3d_body_destroy(mine));
    try expectEqual(R.invalid_handle, v10.physics3d_body_move(mine, &place, null, 0, &moved));
    try expectEqual(R.invalid_handle, v10.physics3d_body_set_scale(mine, v(1, 1, 1)));
    try expectEqual(R.invalid_handle, v10.physics3d_body_set_push(mine, 0));
}

const walker: b.CharacterConfig = .{ .config = .{ .radius = 0.3, .height = 1.8, .max_slope = 0.8, .step_height = 0.2, .snap_distance = 0.1, .max_move = 1, .layer = 2, .mask = 3 } };

test "a character is limited, says what it stands on and what carried it, and pushes and is pushed" {
    const f = try Fixture.init();
    defer f.deinit();
    var floor: b.BodyDesc = .{ .shape = boxShape(5, 0.5, 5), .kind = 1, .surface = id("demo:s.steel") };
    const platform = try f.body(f.a, floor);
    floor.push = 0;
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var mine: d3.Character = .none;
    var other: d3.Character = .none;
    var bad = walker;
    bad.push = nan;
    try expectEqual(R.invalid_argument, v10.physics3d_character_create_ex(f.a, &bad, v(0, 1, 0), 0, &mine));
    bad = walker;
    bad.size = 0;
    try expectEqual(R.invalid_argument, v10.physics3d_character_create_ex(f.a, &bad, v(0, 1, 0), 0, &mine));
    try expectEqual(R.refused, v10.physics3d_character_create_ex(f.b, &walker, v(0, 1, 0), 0, &mine));
    try expectEqual(R.invalid_argument, v10.physics3d_character_create_ex(f.a, &walker, v(0, 1, 0), 0, null));
    try expectEqual(R.ok, v10.physics3d_character_create_ex(f.a, &walker, v(0, 0.55, 0), 3, &mine));
    try expectEqual(R.limit, v10.physics3d_character_create_ex(f.a, &walker, v(2, 1, 0), 0, &other));

    var moved: b.CharacterMove = .{};
    try expectEqual(R.ok, v10.physics3d_character_move_ex(mine, v(0, -0.1, 0), &moved));
    try expect(moved.move.grounded == 1 and moved.ground_surface.eql(id("demo:s.steel")) and moved.pushed_body.isNone());
    var went: b.BodyMove = .{};
    try expectEqual(R.ok, v10.physics3d_body_move(platform, &at(0.25, 0, 0), null, 0, &went));
    try expectEqual([2]u32{ 0, 0 }, .{ went.pushed, went.crushed_total });
    try expectEqual(R.ok, v10.physics3d_character_move_ex(mine, v(0, -0.1, 0), &moved));
    try testing.expectApproxEqAbs(@as(f32, 0.25), moved.carried.x, 1e-5);

    // A box half as far as it walks, and then the other mod's character, wholly.
    const box = try f.body(f.a, .{ .shape = boxShape(0.3, 0.3, 0.3), .kind = 1, .pose = at(1, 0.9, 0), .push = 0.5 });
    try expectEqual(R.ok, v10.physics3d_character_move_ex(mine, v(0.8, 0, 0), &moved));
    try expect(moved.pushed_body.eql(box) and moved.pushed_distance > 0.1);
    {
        const inner = f.host.enterCaller(f.b);
        defer inner.restore();
        var soft = walker;
        soft.push = 1;
        try expectEqual(R.ok, v10.physics3d_character_create_ex(f.b, &soft, v(-1, 0.52, 0), 0, &other));
        try expectEqual(R.refused, v10.physics3d_character_move_ex(mine, v(0, 0, 0), &moved));
    }
    for (0..3) |_| try expectEqual(R.ok, v10.physics3d_character_move_ex(mine, v(-0.9, 0, 0), &moved));
    var theirs: d3.Body3D = .none;
    try expectEqual(R.ok, v10.physics3d_character_body(other, &theirs));
    try expect(moved.pushed_body.eql(theirs));

    try expectEqual(R.invalid_argument, v10.physics3d_character_move_ex(mine, v(nan, 0, 0), &moved));
    moved.size = 0;
    try expectEqual(R.invalid_argument, v10.physics3d_character_move_ex(mine, v(0, 0, 0), &moved));
    moved.size = @sizeOf(b.CharacterMove);
    // Its backing body stays the controller's.
    var backing: d3.Body3D = .none;
    try expectEqual(R.ok, v10.physics3d_character_body(mine, &backing));
    try expectEqual(R.refused, v10.physics3d_body_move(backing, &at(0, 9, 0), null, 0, &went));
    try expectEqual(R.refused, v10.physics3d_body_set_push(backing, 1));
    try expectEqual(R.ok, v10.physics3d_character_destroy(mine));
    try expectEqual(R.invalid_handle, v10.physics3d_character_move_ex(mine, v(0, 0, 0), &moved));
    try expectEqual(R.ok, v10.physics3d_character_create_ex(f.a, &walker, v(3, 0.6, 3), 0, &mine));
}

test "casts, sweeps and contacts name what they meet, and refuse what is not a question" {
    const f = try Fixture.init();
    defer f.deinit();
    const wall = try f.body(f.a, .{ .shape = boxShape(0.5, 5, 5), .pose = at(5, 0, 0), .surface = id("demo:s.brick"), .user = 8 });
    const floor = try f.body(f.a, .{ .shape = kindOnly(b.mesh), .positions = &square, .position_count = 4, .indices = &square_indices, .index_count = 6, .pose = at(0, -9, 0), .surface = id("demo:s.dirt") });
    const ball = sphereShape(0.5);
    const start = at(0, 0, 0);
    var hit: b.Hit = .{};
    var found: types.Bool = 0;
    try expectEqual(R.ok, v10.physics3d_shape_cast_ex(&ball, &start, v(8, 0, 0), &everything, &hit, &found));
    try expect(found == 1 and hit.body.eql(wall) and hit.user == 8 and hit.surface.eql(id("demo:s.brick")) and hit.one_sided == 0);
    try testing.expectApproxEqAbs(@as(f32, 4), hit.distance, 1e-2); // short by the contact skin
    try testing.expectApproxEqAbs(@as(f32, 0.5), hit.fraction, 2e-3);

    // A long box that would pass beside the wall, but turns into it.
    const plank = boxShape(3, 0.1, 0.1);
    var along: d3.Pose3D = at(3, 0, 0);
    const half = @sqrt(@as(f32, 0.5));
    along.rotation = .{ .x = 0, .y = half, .z = 0, .w = half };
    try expectEqual(R.ok, v10.physics3d_shape_sweep(&plank, &along, &at(3, 0, 0.5), &everything, &hit, &found));
    try expect(found == 1 and hit.body.eql(wall) and hit.fraction > 0.1 and hit.fraction < 0.9);
    try testing.expectApproxEqAbs(hit.fraction * 0.5, hit.distance, 1e-5);
    const stays: d3.Pose3D = .{ .position = v(3, 0, 0.5), .rotation = along.rotation };
    try expectEqual(R.ok, v10.physics3d_shape_sweep(&plank, &along, &stays, &everything, &hit, &found));
    try expectEqual(@as(types.Bool, 0), found);

    var contacts: [4]b.Contact = @splat(.{});
    var count: u32 = 0;
    var total: u32 = 0;
    try expectEqual(R.ok, v10.physics3d_contacts(&ball, &at(4.25, 0, 0), &everything, &contacts, 4, &count, &total));
    try expectEqual([2]u32{ 1, 1 }, .{ count, total });
    try expect(contacts[0].body.eql(wall) and contacts[0].surface.eql(id("demo:s.brick")) and contacts[0].user == 8);
    try testing.expectApproxEqAbs(@as(f32, 0.25), contacts[0].depth, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -1), contacts[0].normal.x, 1e-4);
    // On both triangles, with room for one.
    try expectEqual(R.ok, v10.physics3d_contacts(&ball, &at(0, -8.75, 0), &everything, &contacts, 1, &count, &total));
    try expectEqual([2]u32{ 1, 2 }, .{ count, total });
    try expect(contacts[0].body.eql(floor) and contacts[0].surface.eql(id("demo:s.dirt")));
    try expectEqual(R.limit, v10.physics3d_contacts(&ball, &start, &everything, &contacts, 4097, &count, &total));
    try expectEqual(R.invalid_argument, v10.physics3d_contacts(&ball, &start, &everything, null, 1, &count, &total));
    try expectEqual(R.invalid_argument, v10.physics3d_contacts(&sphereShape(nan), &start, &everything, &contacts, 4, &count, &total));

    var stale = everything;
    stale.ignore = .{ .bits = 0x5_0000_0005 };
    var unclean = everything;
    unclean.reserved = 1;
    try expectEqual(R.invalid_handle, v10.physics3d_raycast_ex(v(0, 0, 0), v(1, 0, 0), 8, &stale, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_raycast_ex(v(0, 0, 0), v(1, 0, 0), 8, &unclean, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_raycast_ex(v(0, 0, 0), v(2, 0, 0), 8, &everything, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_raycast_ex(v(nan, 0, 0), v(1, 0, 0), 8, &everything, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_shape_cast_ex(&ball, &start, v(nan, 0, 0), &everything, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_shape_cast_ex(&kindOnly(b.hull), &start, v(1, 0, 0), &everything, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_shape_sweep(&ball, &start, &at(nan, 0, 0), &everything, &hit, &found));
    var aside = everything;
    aside.ignore = wall;
    try expectEqual(R.ok, v10.physics3d_raycast_ex(v(0, 0, 0), v(1, 0, 0), 8, &aside, &hit, &found));
    try expectEqual(@as(types.Bool, 0), found);
    hit.size = 0;
    try expectEqual(R.invalid_argument, v10.physics3d_raycast_ex(v(0, 0, 0), v(1, 0, 0), 8, &everything, &hit, &found));
    try expectEqual(R.invalid_argument, v10.physics3d_shape_cast_ex(&ball, &start, v(1, 0, 0), &everything, &hit, &found));
}

test "a mod learns which way is up, its feet follow, and a system may not read the report" {
    const f = try Fixture.init();
    defer f.deinit();
    _ = try f.body(f.a, hullDesc());
    _ = try f.body(f.a, meshDesc());
    var up: d3.Vec3 = undefined;
    try expectEqual(R.ok, v10.physics3d_world_up(&up));
    try expectEqual([3]f32{ 0, 1, 0 }, .{ up.x, up.y, up.z });
    try f.world.setUp(.init(1, 0, 0));
    try expectEqual(R.ok, v10.physics3d_world_up(&up));
    try expectEqual([3]f32{ 1, 0, 0 }, .{ up.x, up.y, up.z });
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var mine: d3.Character = .none;
    try expectEqual(R.ok, v10.physics3d_character_create_ex(f.a, &walker, v(3, 4, 5), 0, &mine));
    var feet: d3.Vec3 = undefined;
    try expectEqual(R.ok, v10.physics3d_character_feet(mine, &feet));
    try testing.expectApproxEqAbs(@as(f32, 3), feet.x, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 4), feet.y, 1e-5);
    // They are along the character's own up, which its host may turn (M50 Step 1): about the lower
    // sphere's centre, so from (3, 4, 5) by a radius along each.
    try testing.expect(try f.world.setCharacterUp(mine.unwrap(physics.CharacterHandle), .init(0, 0, 1)));
    try expectEqual(R.ok, v10.physics3d_character_feet(mine, &feet));
    try testing.expectApproxEqAbs(3 + walker.config.radius, feet.x, 1e-5);
    try testing.expectApproxEqAbs(5 - walker.config.radius, feet.z, 1e-5);

    _ = f.world.takeCounters();
    var hit: b.Hit = .{};
    var found: types.Bool = 0;
    try expectEqual(R.ok, v10.physics3d_raycast_ex(v(0, 9, 0), v(0, 1, 0), 1, &everything, &hit, &found));
    var report: b.Report = .{};
    try expectEqual(R.ok, v10.physics3d_report(&report));
    try expectEqual([5]u32{ 2, 1, 1, 1, 1 }, .{ report.bodies_static, report.bodies_kinematic, report.characters, report.meshes, report.hulls });
    try expectEqual([2]u64{ 2, 4 }, [2]u64{ report.triangles, report.hull_faces });
    try expectEqual([6]u32{ 1, 0, 0, 0, 0, 0 }, report.queries);
    report.size = 0;
    try expectEqual(R.invalid_argument, v10.physics3d_report(&report));

    const Ask = struct {
        var got: R = .ok;
        fn update(_: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
            var out: b.Report = .{};
            got = v10.physics3d_report(&out);
        }
    };
    const slot = f.host.openSystem(f.a, .{ .ctx = null, .update = Ask.update }) orelse return error.TestUnexpectedResult;
    defer f.host.closeSystem(slot);
    var world: scene.World = undefined; // never read: the ABI drops it
    Host.systemUpdate(slot, &world, .{ .tick = 0, .delta = .{ .ns = 1 } });
    try expectEqual(R.refused, Ask.got);
}
