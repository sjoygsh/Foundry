//! M48 Step 6's exit (`public-api-v10.md` §7): a C mod's platform carries the game's own
//! character, and its hits name surfaces. Each call's refusals are `abi/body_tests.zig`'s.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const physics = @import("physics3d");

const models = @import("model_content.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const id = models.id;
const Vec3 = core.math.Vec3;

test "abi_bodies: a C mod's platform carries the player, turn and all, and its hits name surfaces" {
    const stack = try models.recordStack();
    defer stack.deinit();
    var world: physics.World = .{};
    defer world.deinit(t.allocator);
    var host: abi.Host = .{ .collision3d = &world, .collision3d_allocator = t.allocator };
    host.bind();
    defer host.unbind();
    var loader = abi.NativeLoaderOf(abi.Host).init(t.allocator, &host);
    defer loader.deinit();
    const name = try abi.libraryFileNameAlloc(t.allocator, "bodies_client");
    defer t.allocator.free(name);
    const rel = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
    defer t.allocator.free(rel);
    const bytes = try stack.os.readFile(t.allocator, options.bodies_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try stack.writeUnder(stack.out, rel, bytes);
    try loader.load(&.{.{ .id = id("a:mod"), .name = "a:mod", .base_dir = stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "bodies_client" }}, &stack.diags);
    const item = &loader.loaded.items[0];
    try t.expect(host.modId(item.self) != null);
    const step = item.library.symbol(*const fn (f32, f32) callconv(.c) u32, "bodies_client_step").?;
    const under = item.library.symbol(*const fn (f32, f32, *core.ContentId) callconv(.c) R, "bodies_client_under").?;
    const scope = host.enterCaller(item.self);
    defer scope.restore();

    // The game's character, not the mod's, a metre from the platform's middle.
    const config: physics.CharacterConfig = .{ .radius = 0.3, .height = 1.8, .max_slope = 0.8, .step_height = 0.2, .snap_distance = 0.1, .max_move = 1, .layer = 2, .mask = 1 };
    const player = try physics.character.add(&world, t.allocator, config, .init(0, 0.3, 1), 7);
    const down = Vec3.init(0, -0.1, 0);
    _ = try physics.character.move(&world, t.allocator, player, down, &.{});

    // Twenty ticks: two metres east, and a turn of 0.8 about its own middle.
    const half: f32 = 0.02;
    var feet: Vec3 = undefined;
    var turned: f32 = 0;
    for (0..20) |_| {
        try t.expectEqual(@as(u32, 0), step(@sin(half), @cos(half)));
        const moved = (try physics.character.move(&world, t.allocator, player, down, &.{})).?;
        try t.expect(moved.grounded);
        feet = moved.feet;
        turned += moved.carried_yaw;
    }
    try t.expectApproxEqAbs(@as(f32, 0.8), turned, 1e-3);
    try t.expectApproxEqAbs(2 + @sin(@as(f32, 0.8)), feet.x, 1e-2);
    try t.expectApproxEqAbs(@cos(0.8), feet.z, 1e-2);

    var surface: core.ContentId = .none;
    try t.expectEqual(R.ok, under(2, 0, &surface));
    try t.expect(surface.eql(id("demo:surface.steel")));
    try t.expectEqual(R.ok, under(20, 0, &surface));
    try t.expect(surface.eql(id("demo:surface.stone")));
    try t.expectEqual(R.ok, under(30, 0, &surface));
    try t.expect(surface.eql(id("demo:surface.grass")));
    try t.expectEqual(R.not_found, under(40, 0, &surface));

    // One on the ground in its way, against a wall of the game's, is crushed and reported.
    _ = try world.addBody(t.allocator, .{ .shape = .{ .box = .{ .half_extents = .init(0.5, 5, 5) } }, .pose = .at(.init(6.5, 0, 0)) });
    _ = try physics.character.add(&world, t.allocator, config, .init(5.6, -0.9, 0), 8);
    var crushed: u32 = 0;
    for (0..20) |_| crushed = @max(crushed, step(0, 1));
    try t.expectEqual(@as(u32, 1), crushed);

    // Refused, it leaves the game's own and nothing else: no body, no hull and no mesh.
    host.refuseMod(item.self);
    try t.expectEqual([3]u32{ 3, 0, 0 }, .{ world.bodyCount(), world.hullCount(), world.meshCount() });
}
