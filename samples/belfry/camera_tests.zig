//! The boom in the body tests' own place (`docs/design/second3d.md` §16, Step 8).
const std = @import("std");
const core = @import("core");
const physics = @import("physics3d");
const state = @import("state.zig");
const camera = @import("camera.zig");
const tests = @import("body_tests.zig");
const Place = tests.Place;
const Vec3 = core.math.Vec3;
const t = std.testing;
const dt = tests.dt;

const Rig = struct {
    p: Place,
    cam: camera.Camera = .{},

    fn init(self: *Rig) !void {
        const read = try tests.testRecords();
        self.* = .{ .p = undefined };
        try self.p.init(read);
        self.cam.use(read.camera);
    }
    fn deinit(self: *Rig) void {
        self.p.deinit();
    }
    fn shoot(self: *Rig, view: camera.View, step: f32) !camera.Shot {
        const size = self.p.body.records.rules.?.character;
        const shot = self.cam.frame(&self.p.world, self.p.body.solid(&self.p.world), size, view, step);
        try t.expect(shot.position.isFinite() and shot.rotation.isUnit());
        // Outside every solid, whatever it is near.
        const found = try self.p.world.overlap(.{ .sphere = .{ .radius = 0.19 } }, .at(shot.position), .{ .ignore = self.p.body.solid(&self.p.world) }, &.{});
        try t.expectEqual(@as(u32, 0), found.total);
        if (!shot.inside_keeper) try t.expect(gap(view, size, shot.position) > size.radius);
        return shot;
    }
};

fn gap(view: camera.View, size: physics.CharacterConfig, point: Vec3) f32 {
    const along = std.math.clamp(point.sub(view.feet).dot(view.up), size.radius, size.height - size.radius);
    return point.sub(view.feet.add(view.up.scale(along))).length();
}

test "belfry: the camera stands behind the shoulder and looks the way the stick steers" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.p.put(.init(0, 0.005, 0), 0);
    const shot = try rig.shoot(.of(&rig.p.keeper), 0);
    try t.expectApproxEqAbs(@as(f32, 3.4), shot.position.z, 1e-3);
    try t.expectApproxEqAbs(@as(f32, 0.35), shot.position.x, 1e-3);
    try t.expectApproxEqAbs(@as(f32, 1.405), shot.position.y, 1e-2);
    try t.expect(shot.rotation.rotate(.forward).sub(.forward).length() < 1e-5);
    try t.expectEqual(@as(f32, 1.05), shot.fov);
}

test "belfry: a wall shortens the boom at once, and it lengthens by its half life" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    // The platform's side is at x -10, behind a keeper looking along +X.
    try rig.p.put(.init(-5, 0.005, 1), -std.math.pi / 2.0);
    var view: camera.View = .of(&rig.p.keeper);
    _ = try rig.shoot(view, 0);
    try t.expectApproxEqAbs(@as(f32, 3.4), rig.cam.boom, 1e-3);
    view.feet.x = -9;
    rig.cam.feet = view.feet;
    const near = try rig.shoot(view, dt);
    try t.expect(near.position.x > -9.8 and near.position.x < -9.7);
    const short = rig.cam.boom;
    view.feet.x = -5;
    rig.cam.feet = view.feet;
    for (0..15) |_| _ = try rig.shoot(view, dt); // A quarter of a second, one half life.
    try t.expectApproxEqAbs(short + (3.4 - short) * 0.5, rig.cam.boom, 0.01);
    // The same time in other steps is the same length.
    var other = rig;
    other.cam.boom = short;
    for (0..60) |_| _ = other.cam.frame(&rig.p.world, rig.p.body.solid(&rig.p.world), rig.p.body.records.rules.?.character, view, dt / 4);
    try t.expectApproxEqAbs(rig.cam.boom, other.cam.boom, 1e-3);
}

test "belfry: a follower left behind in a wall does not take the camera into it" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.p.put(.init(-9.6, 0.005, 1), std.math.pi / 2.0);
    _ = try rig.shoot(.of(&rig.p.keeper), 0);
    rig.cam.feet.x = -11;
    const shot = try rig.shoot(.of(&rig.p.keeper), 0.001);
    try t.expect(shot.position.x > -10);
    // Nor through a wall thin enough to be clear of on its other side.
    _ = try rig.p.world.addBody(std.testing.allocator, .{ .shape = .{ .box = .{ .half_extents = .init(0.05, 3, 3) } }, .pose = .at(.init(20, 0, 0)) });
    try rig.p.put(.init(20.36, 0.005, 0), 0);
    rig.cam.cut();
    _ = try rig.shoot(.of(&rig.p.keeper), 0);
    rig.cam.feet.x = 19.2;
    try t.expect((try rig.shoot(.of(&rig.p.keeper), 0.001)).position.x > 20);
}

test "belfry: with its back to a wall the camera goes over the keeper, never into them" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.p.put(.init(-9.69, 0.005, 1), -std.math.pi / 2.0);
    var pitch: f32 = -1.2;
    while (pitch <= 0.9) : (pitch += 0.1) {
        rig.p.keeper.look_pitch = pitch;
        rig.cam.cut();
        const shot = try rig.shoot(.of(&rig.p.keeper), dt);
        try t.expect(!shot.inside_keeper);
        // Nearer than the record allows, it is over the head and not at the ear.
        if (rig.cam.boom < 0.6) try t.expect(shot.position.y > 1.75);
        if (@abs(pitch) < 0.05) try t.expect(rig.cam.boom < 0.6);
    }
}

test "belfry: the camera is steady and clear all the way up the curved wall" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.p.put(.init(-3, 0.005, -20), std.math.pi / 2.0);
    var last: ?camera.Shot = null;
    var before = rig.p.keeper;
    for (0..700) |_| {
        try rig.p.tick(.{ .move = .init(0, 1) });
        for ([_]f32{ 0.5, 1 }) |alpha| {
            const shot = try rig.shoot(camera.between(&before, &rig.p.keeper, alpha), dt / 2);
            if (last) |l| {
                // No frame turns the picture more than a few degrees.
                try t.expect(@abs(l.rotation.dot(shot.rotation)) > @cos(@as(f32, 0.04)));
            }
            last = shot;
            // The keeper is ahead of the camera.
            const to = rig.p.keeper.feet.add(rig.p.keeper.up).sub(shot.position);
            try t.expect(to.normalize().dot(shot.rotation.rotate(.forward)) > 0.5);
        }
        before = rig.p.keeper;
        if (before.feet.y > 8.9 and before.feet.x < -13) break;
    } else return error.NeverArrived;
}

test "belfry: a frame between two ticks goes the short way round, and nothing in a tick reads it" {
    const a: state.Keeper = .{ .yaw = 0.1, .look_yaw = 6.2 };
    const b: state.Keeper = .{ .yaw = 6.2, .look_yaw = 0.1, .feet = .init(1, 0, 0), .up = .init(1, 0, 0) };
    const half = camera.between(&a, &b, 0.5);
    // Both cross 0 between 6.2 and 0.1. The long way round would be half of 6.3.
    for ([_]f32{ half.yaw, half.look_yaw }) |yaw| try t.expectApproxEqAbs(@as(f32, 0), @sin(yaw), 0.02);
    for ([_]f32{ half.yaw, half.look_yaw }) |yaw| try t.expect(@cos(yaw) > 0.99);
    try t.expectApproxEqAbs(@as(f32, 0.5), half.feet.x, 1e-6);
    try t.expectApproxEqAbs(@as(f32, 1), half.up.length(), 1e-6);
    try t.expectEqualDeep(camera.View.of(&a), camera.between(&a, &a, 0.3));
    // Without its record there is still a picture.
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    rig.cam.use(null);
    const hash = rig.p.hash();
    _ = rig.cam.frame(&rig.p.world, rig.p.body.solid(&rig.p.world), rig.p.body.records.rules.?.character, half, dt);
    try t.expectEqual(hash, rig.p.hash());
}
