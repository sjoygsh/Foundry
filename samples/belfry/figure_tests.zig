//! The keeper and the sextons from the compiled package, headless: every clip plays, feet that are down
//! stay down, and palms are where the hold is.
const std = @import("std");
const anim = @import("anim");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const platform = @import("platform");
const scene = @import("scene");
const figure = @import("figure.zig");
const state = @import("state.zig");
const options = @import("belfry_test_options");
const ContentId = core.ContentId;
const Figure = figure.Figure;
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const testing = std.testing;
const gpa = testing.allocator;
const dt: f32 = 1.0 / 60.0;

const sexton_parts: figure.Parts = .{
    .model = .fromString("belfry:models.sexton"),
    .set = .fromString("belfry:sexton.set"),
    .machine = .fromString("belfry:sexton.machine"),
};

/// The package as compiled, a world with one figure in it, and what steps them.
const Stage = struct {
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    base: []u8,
    bytes: []u8,
    assets: asset.Registry,
    rigs: asset.Rigs,
    world: scene.World,
    entity: scene.Entity,
    figure: Figure,

    fn init(self: *Stage, parts: figure.Parts) !void {
        self.os = try platform.os.Os.init(gpa, .{});
        self.schemas = .init(gpa, .default);
        try asset.schemas.registerAll(gpa, &self.schemas);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        self.store = .init(gpa, .default);
        self.base = try self.os.readFile(gpa, options.core_package, 16 * 1024 * 1024);
        _ = try self.store.add(gpa, "foundry:core", self.base, &self.schemas, &diags);
        self.bytes = try self.os.readFile(gpa, options.package, 64 * 1024 * 1024);
        const package = try self.store.add(gpa, "belfry:content", self.bytes, &self.schemas, &diags);
        self.assets = .init(gpa, self.os, &self.store, .{});
        try self.assets.mount(gpa, package, options.generated);
        self.rigs = .init(gpa, &self.assets);
        self.world = .init(gpa, &self.schemas, .default);
        _ = try self.world.enableAnimation();
        self.entity = try self.world.create();
        self.figure = try .init(&self.rigs, parts);
        try self.figure.attach(&self.world, self.entity);
    }

    fn deinit(self: *Stage) void {
        self.figure.deinit(&self.rigs);
        self.world.deinit();
        self.rigs.deinit();
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        gpa.free(self.bytes);
        gpa.free(self.base);
        self.os.deinit();
    }

    fn keeper(self: *Stage, k: state.Keeper, things: figure.Things) !void {
        self.figure.driveKeeper(&self.world, self.entity, &self.rigs, k, things, dt);
        _ = try scene.animation.advance(&self.world, scene.animation.rigSource(&self.rigs), dt, .{});
        self.figure.presentKeeper(&self.world, self.entity, &self.rigs, k, things, dt);
        try testing.expect(self.figure.skin().len == 19);
    }

    fn sexton(self: *Stage, s: state.Sexton, caught: bool) !void {
        self.figure.driveSexton(&self.world, self.entity, &self.rigs, s, caught, dt);
        _ = try scene.animation.advance(&self.world, scene.animation.rigSource(&self.rigs), dt, .{});
        self.figure.presentSexton(&self.world, self.entity, &self.rigs, s, null, null, dt);
        try testing.expect(self.figure.skin().len == 19);
    }

    fn playing(self: *Stage, name: []const u8) !void {
        const stack = scene.animation.stack(&self.world, self.entity).?;
        testing.expectEqual(anim.clipName(name), stack.layers[0].state) catch |err| {
            std.debug.print("expected the state '{s}'\n", .{name});
            return err;
        };
    }

    fn palm(self: *Stage, side: f32) Vec3 {
        return self.figure.grip(&self.rigs, if (side < 0) "left" else "right").?;
    }

    fn joint(self: *Stage, at: usize) Vec3 {
        const rig = self.rigs.get(self.figure.rig).?;
        return self.figure.to_world.mulPoint(anim.ik.positionOf(anim.ik.modelOf(rig.skeleton, .{ .local = self.figure.pose[0..self.figure.joint_count] }, @intCast(at))));
    }
};

const head = 4;
const foot_left = 15;
const foot_right = 18;

fn near(expected: Vec3, actual: Vec3, within: f32) !void {
    const off = expected.sub(actual).length();
    if (off <= within) return;
    std.debug.print("expected ({d:.4} {d:.4} {d:.4}), found ({d:.4} {d:.4} {d:.4}), {d:.4} m off\n", .{ expected.x, expected.y, expected.z, actual.x, actual.y, actual.z, off });
    return error.TooFar;
}

test "belfry: every clip of the keeper and a sexton plays against its rig" {
    if (comptime !options.available) return error.SkipZigTest;
    const wanted = [_]struct { parts: figure.Parts, names: []const []const u8 }{
        .{ .parts = .keeper, .names = &.{ "idle", "walk", "run", "turn", "jump", "fall", "land", "hang", "shimmy.l", "shimmy.r", "pull_up", "climb", "carry_idle", "carry_walk", "push", "haul", "wade", "move", "carry", "wading" } },
        .{ .parts = sexton_parts, .names = &.{ "idle", "walk", "run", "search", "catch", "move" } },
    };
    for (wanted) |each| {
        var stage: Stage = undefined;
        try stage.init(each.parts);
        defer stage.deinit();
        const clips = stage.figure.clips(&stage.rigs);
        try testing.expectEqual(each.names.len, clips.len);
        for (each.names) |name| {
            const index = for (clips, 0..) |clip, i| {
                if (std.mem.eql(u8, clip.label, name)) break i;
            } else return error.MissingClip;
            var ticks: f32 = 0;
            while (ticks < 200) : (ticks += 1) {
                try testing.expect(stage.figure.show(&stage.rigs, index, ticks * dt, .identity));
                try testing.expectEqual(@as(usize, 19), stage.figure.skin().len);
                for (0..19) |j| {
                    const at = stage.joint(j);
                    // A body, in one piece, on its own feet: nothing is under the ground or an arm's length away.
                    try testing.expect(at.isFinite() and at.y > 0.03 and at.y < 2.1);
                    try testing.expect(@abs(at.x) < 1 and @abs(at.z) < 1);
                }
                for (stage.figure.skin()) |m| try testing.expect(std.math.isFinite(m.determinant()));
            }
        }
        try testing.expect(!stage.figure.show(&stage.rigs, clips.len, 0, .identity));
    }
}

test "belfry: a machine reads every parameter it is told, and its set has every clip it plays" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    const machine = stage.rigs.getMachine(stage.figure.machine).?;
    for ([_][]const u8{ "speed", "grounded", "rise", "mode", "phase", "side", "load", "wading" }) |name| {
        try testing.expect(machine.index(anim.clipName(name)) != null);
    }
    const rig = stage.rigs.get(stage.figure.rig).?;
    try testing.expectEqual(@as(usize, 2), rig.legs.len);
    try testing.expectEqual(@as(usize, 2), rig.arms.len);
    try testing.expectEqual(@as(usize, 1), rig.aims.len);
    try stage.rigs.get(stage.figure.rig).?.validate();
    // The feet's speeds are the speeds the blends are placed by, or they slide.
    for ([_]struct { clip: []const u8, speed: f32 }{
        .{ .clip = "walk", .speed = 2.2 }, .{ .clip = "run", .speed = 4.6 }, .{ .clip = "carry_walk", .speed = 1.4 }, .{ .clip = "wade", .speed = 1.1 },
    }) |each| try testing.expectApproxEqAbs(each.speed, rig.motionSpeed(anim.clipName(each.clip)), 1e-3);
}

test "belfry: the keeper's state chooses what it plays" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    var k: state.Keeper = .{ .grounded = true };
    try stage.keeper(k, .{});
    try stage.playing("move");
    // Turning on the spot, and round past half a turn, which is a small turn still.
    k.yaw = 0.05;
    try stage.keeper(k, .{});
    try stage.playing("turn");
    try stage.keeper(k, .{});
    try stage.playing("move");
    // Across the far side, where a yaw goes from one end of its range to the other, is hardly a turn.
    k.yaw = 3.14;
    try stage.keeper(k, .{});
    for (0..20) |_| try stage.keeper(k, .{});
    k.yaw = -3.14;
    try stage.keeper(k, .{});
    try stage.playing("move");
    k.velocity = .init(0, 0, -4.6);
    for (0..30) |_| try stage.keeper(k, .{});
    try stage.playing("move");
    // Up, over the top, and down onto the ground.
    k.grounded = false;
    k.velocity.y = 4;
    try stage.keeper(k, .{});
    try stage.playing("jump");
    k.velocity.y = -2;
    k.air_ticks = 30;
    try stage.keeper(k, .{});
    try stage.playing("fall");
    k.grounded = true;
    k.air_ticks = 0;
    k.velocity = .zero;
    try stage.keeper(k, .{});
    try stage.playing("land");
    for (0..30) |_| try stage.keeper(k, .{});
    try stage.playing("move");
    // A stair down is not a fall.
    k.grounded = false;
    k.velocity.y = -0.5;
    k.air_ticks = 2;
    try stage.keeper(k, .{});
    try stage.playing("move");
    k = .{ .grounded = true, .carrying = 1 };
    try stage.keeper(k, .{});
    try stage.playing("carry");
    k.carrying = 0;
    try stage.keeper(k, .{ .water = 0.5 });
    try stage.playing("wade");
    try stage.keeper(k, .{ .water = 0.1 });
    try stage.playing("move");
    k.hold_normal = .init(0, 0, 1);
    k.hold_at = .init(0, 1.8, -0.35);
    for ([_]struct { mode: state.Mode, x: f32, name: []const u8 }{
        .{ .mode = .ladder, .x = 0, .name = "climb" },
        .{ .mode = .hang, .x = 0, .name = "hang" },
        .{ .mode = .hang, .x = 0.6, .name = "shimmy_right" },
        .{ .mode = .hang, .x = -0.6, .name = "shimmy_left" },
        .{ .mode = .pull_up, .x = 0, .name = "pull_up" },
        .{ .mode = .push, .x = 0, .name = "push" },
        .{ .mode = .ring, .x = 0, .name = "haul" },
        .{ .mode = .free, .x = 0, .name = "move" },
    }) |each| {
        k.mode = @intFromEnum(each.mode);
        k.velocity = .init(each.x, 0, 0);
        try stage.keeper(k, .{});
        try stage.playing(each.name);
    }
}

test "belfry: a figure whose body stops in one tick does not snap out of its stride" {
    if (comptime !options.available) return error.SkipZigTest;
    // From several places in a stride, since in some a stop hardly shows.
    for (0..6) |phase| {
        var stage: Stage = undefined;
        try stage.init(sexton_parts);
        defer stage.deinit();
        var s: state.Sexton = .{ .velocity = .init(1.2, 0, 0), .mode = @intFromEnum(state.SextonMode.walking) };
        for (0..60 + phase * 9) |_| try stage.sexton(s, false);
        s.velocity = .zero;
        const rig = stage.rigs.get(stage.figure.rig).?;
        var before = stage.figure.pose;
        for (0..30) |_| {
            try stage.sexton(s, false);
            const count = stage.figure.joint_count;
            for (0..count) |j| {
                const from = anim.ik.modelOf(rig.skeleton, .{ .local = before[0..count] }, @intCast(j)).mulPoint(.zero);
                const to = anim.ik.modelOf(rig.skeleton, .{ .local = stage.figure.pose[0..count] }, @intCast(j)).mulPoint(.zero);
                try testing.expect(to.sub(from).length() < 0.12);
            }
            before = stage.figure.pose;
        }
    }
}

test "belfry: a sexton walks, searches where it lost the keeper, and catches" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(sexton_parts);
    defer stage.deinit();
    var s: state.Sexton = .{ .velocity = .init(1.2, 0, 0), .mode = @intFromEnum(state.SextonMode.walking) };
    try stage.sexton(s, false);
    try stage.playing("move");
    s.mode = @intFromEnum(state.SextonMode.searching);
    try stage.sexton(s, false);
    try stage.playing("move");
    s.velocity = .zero;
    // Its pose comes to rest a few ticks after it does.
    for (0..8) |_| try stage.sexton(s, false);
    try stage.playing("search");
    try stage.sexton(s, true);
    try stage.playing("catch");
    try stage.sexton(s, false);
    try stage.playing("move");
    const rig = stage.rigs.get(stage.figure.rig).?;
    for ([_][]const u8{ "walk", "run" }, [_]f32{ 1.2, 3.6 }) |name, speed| {
        try testing.expectApproxEqAbs(speed, rig.motionSpeed(anim.clipName(name)), 1e-3);
        try testing.expectEqual(@as(usize, 2), rig.find(anim.clipName(name)).?.contacts.len);
    }
    // The flame is out in front of it, to its right and at about the height of its belt.
    for (0..40) |_| try stage.sexton(.{ .feet = .init(3, 6, 1), .yaw = 0 }, false);
    const flame = stage.figure.grip(&stage.rigs, "lamp").?;
    try near(.init(3.30, 6.945, 0.66), flame, 0.06);
}

test "belfry: a foot that is down goes back as fast as the body goes on, and is held where it landed" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    const rig = stage.rigs.get(stage.figure.rig).?;
    // One stretch a lap for each foot, about as long as the clip was made with.
    for ([_]struct { clip: []const u8, down: f32 }{
        .{ .clip = "walk", .down = 0.52 }, .{ .clip = "run", .down = 0.30 },  .{ .clip = "carry_walk", .down = 0.58 },
        .{ .clip = "push", .down = 0.65 }, .{ .clip = "wade", .down = 0.55 },
    }) |each| {
        const contacts = rig.find(anim.clipName(each.clip)).?.contacts;
        try testing.expectEqual(@as(usize, 2), contacts.len);
        for (contacts) |contact| {
            const length = contact.to - contact.from + @as(f32, if (contact.to < contact.from) 1 else 0);
            try testing.expectApproxEqAbs(each.down, length, 0.13);
        }
    }

    var world: physics.World = .{};
    defer world.deinit(gpa);
    _ = try world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(50, 0.5, 50) } }, .pose = .at(.init(0, 1.5, 0)) });
    for ([_]f32{ 2.2, 4.6 }) |speed| {
        stage.figure.reset();
        var k: state.Keeper = .{ .grounded = true, .feet = .init(0, 2, 0), .velocity = .init(0, 0, -speed) };
        var before: [2]Vec3 = undefined;
        var was: [2]bool = @splat(false);
        var held: u32 = 0;
        for (0..180) |tick| {
            k.feet.z -= speed * dt;
            try stage.keeper(k, .{ .ground = .{ .world = &world, .mask = 1 } });
            for ([_]usize{ foot_left, foot_right }, 0..) |j, i| {
                const at = stage.joint(j);
                const locked = stage.figure.feet.legs[i].locked >= 1 and stage.figure.feet.legs[i].contact >= 1;
                // It does not slide or sink while it is held, and it is held on the ground.
                if (tick > 60 and locked and was[i]) {
                    held += 1;
                    try testing.expect(at.sub(before[i]).length() < 0.0005);
                    try testing.expect(at.y > 2.075 and at.y < 2.1);
                }
                was[i] = locked;
                before[i] = at;
            }
        }
        try testing.expect(held > 20);
    }
}

/// The rung a palm is nearest, along the ladder.
fn nearestRung(ladder: figure.Ladder, palm: Vec3) f32 {
    return ladder.foot.y + @round((palm.y - ladder.foot.y) / ladder.rung) * ladder.rung;
}

test "belfry: palms are on rungs all the way up a ladder and down, whatever its spacing or facing" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    for ([_]figure.Ladder{
        .{ .foot = .init(-3.6, 0, 1), .height = 6, .facing = std.math.pi / 2.0 },
        .{ .foot = .init(2, 12, -3), .height = 6, .facing = 0, .rung = 0.26 },
    }) |ladder| {
        stage.figure.reset();
        const turn = Quat.fromAxisAngle(.up, ladder.facing);
        const right = turn.rotate(.right);
        var k: state.Keeper = .{ .mode = @intFromEnum(state.Mode.ladder), .yaw = ladder.facing, .along = 0.4 };
        var on: [2]u32 = .{ 0, 0 };
        for (0..560) |tick| {
            // Up at a climb's pace, a rest partway through a reach, down, and a rest.
            const speed: f32 = if (tick < 200) 1.1 else if (tick < 260) 0 else if (tick < 500) -0.9 else 0;
            k.along = @max(0, k.along + speed * dt);
            k.velocity = .init(0, speed, 0);
            k.feet = ladder.foot.add(.init(0, k.along, 0)).sub(turn.rotate(.forward).scale(0.35));
            try stage.keeper(k, .{ .ladder = ladder });
            // A hand between rungs as the body stops or starts is swept to its new place, at 4 m/s.
            const swept = tick < 20 or (tick >= 200 and tick < 210) or (tick >= 260 and tick < 270) or (tick >= 500 and tick < 510);
            if (swept) continue;
            var both: u32 = 0;
            for ([_]f32{ -1, 1 }, &on) |side, *count| {
                const palm = stage.palm(side);
                const rung = ladder.foot.add(.init(0, nearestRung(ladder, palm) - ladder.foot.y, 0)).add(right.scale(side * 0.17));
                const hold = stage.figure.holds[if (side < 0) 0 else 1].point.?;
                try testing.expect(!stage.figure.hands.arms[if (side < 0) 0 else 1].beyond);
                try near(hold, palm, 0.001);
                if (rung.sub(palm).length() > 0.001) continue;
                count.* += 1;
                both += 1;
            }
            // One hand is always on, and both once it has rested long enough to finish a reach.
            try testing.expect(both >= 1);
            if ((tick >= 230 and tick < 260) or tick >= 530) try testing.expectEqual(@as(u32, 2), both);
        }
        for (on) |count| try testing.expect(count > 250);
    }
}

test "belfry: the climb and the shimmies have their hands where the holds are, before any correction" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    // Each hand's hold, from the state, against the clip's own palm at the phase the state gives.
    const ladder: figure.Ladder = .{ .foot = .init(0, 0, -0.35), .height = 9, .facing = 0 };
    for (0..60) |i| {
        const along = 1 + @as(f32, @floatFromInt(i)) * 0.017;
        const clips = [_]struct { name: []const u8, k: state.Keeper, things: figure.Things }{
            .{ .name = "climb", .k = .{ .mode = 1, .along = along, .feet = .init(0, along, 0) }, .things = .{ .ladder = ladder } },
            .{ .name = "shimmy.r", .k = .{ .mode = 2, .hold_at = .init(along, 1.8, -0.35), .hold_normal = .init(0, 0, 1), .feet = .init(along, 0, 0), .velocity = .init(0.6, 0, 0) }, .things = .{} },
            .{ .name = "shimmy.l", .k = .{ .mode = 2, .hold_at = .init(-along, 1.8, -0.35), .hold_normal = .init(0, 0, 1), .feet = .init(-along, 0, 0), .velocity = .init(-0.6, 0, 0) }, .things = .{} },
        };
        for (clips) |each| {
            stage.figure.reset();
            var k = each.k;
            try stage.keeper(k, each.things);
            // A second tick a little further on is a body that moves.
            const by: f32 = if (k.velocity.x < 0) -0.002 else 0.002;
            if (k.mode == 1) {
                k.along += by;
                k.feet.y += by;
            } else {
                k.hold_at.x += by;
                k.feet.x += by;
            }
            try stage.keeper(k, each.things);
            const stack = scene.animation.stack(&stage.world, stage.entity).?;
            const rig = stage.rigs.get(stage.figure.rig).?;
            const player = stack.players[0];
            const entry = rig.find(anim.clipName(each.name)).?;
            try testing.expectEqual(entry.name, player.channels[player.newest].clip);
            const seconds: f32 = @floatCast(player.seconds(rig.*, player.newest));
            const holds = stage.figure.holds;
            const at = stage.figure.to_world;
            const index = (@intFromPtr(entry) - @intFromPtr(rig.clips.ptr)) / @sizeOf(anim.RigClip);
            try testing.expect(stage.figure.show(&stage.rigs, index, seconds, at));
            for ([_]f32{ -1, 1 }, 0..) |side, arm| try near(holds[arm].point.?, stage.palm(side), 0.03);
        }
    }
}

test "belfry: palms are on the edge hung from, along it and through the pull-up" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    // A north wall, and one the keeper faces along +X. The body hangs a height a body might choose.
    for ([_]struct { normal: Vec3, yaw: f32, drop: f32 }{
        .{ .normal = .init(0, 0, 1), .yaw = 0, .drop = 1.8 },
        .{ .normal = .init(-1, 0, 0), .yaw = -std.math.pi / 2.0, .drop = 1.72 },
    }) |wall| {
        stage.figure.reset();
        const right = Vec3.up.cross(wall.normal);
        var k: state.Keeper = .{ .mode = @intFromEnum(state.Mode.hang), .yaw = wall.yaw, .hold_normal = wall.normal };
        var s: f32 = 0;
        for (0..300) |tick| {
            const speed: f32 = if (tick < 40) 0 else if (tick < 140) 0.7 else if (tick < 240) -0.7 else 0;
            s += speed * dt;
            k.velocity = right.scale(speed);
            k.hold_at = Vec3.init(1, 7.9, -4).add(right.scale(s));
            k.feet = k.hold_at.add(wall.normal.scale(0.33)).sub(.init(0, wall.drop, 0));
            try stage.keeper(k, .{});
            if (tick < 20 or (tick >= 40 and tick < 50) or (tick >= 140 and tick < 150) or (tick >= 240 and tick < 250)) continue;
            var on: u32 = 0;
            for ([_]f32{ -1, 1 }, 0..) |side, arm| {
                const palm = stage.palm(side);
                try near(stage.figure.holds[arm].point.?, palm, 0.001);
                // On the edge's own line: no higher, and no nearer the wall.
                const off = palm.sub(k.hold_at);
                if (off.sub(right.scale(off.dot(right))).length() <= 0.001) on += 1;
                try testing.expect(off.dot(right) * side > 0);
            }
            try testing.expect(on >= 1);
            if (speed == 0 and (tick < 40 or tick > 265)) try testing.expectEqual(@as(u32, 2), on);
        }
        // Up past the edge and over it. The hands keep it until the body is above.
        k.mode = @intFromEnum(state.Mode.pull_up);
        k.velocity = .zero;
        const from = k.feet;
        for (0..54) |tick| {
            k.mode_ticks = @intCast(tick);
            const u = @as(f32, @floatFromInt(tick)) / 54;
            k.feet = from.add(.init(0, wall.drop * @min(1, u / 0.62), 0)).sub(wall.normal.scale(0.6 * @max(0, u - 0.62) / 0.38));
            try stage.keeper(k, .{});
            for ([_]f32{ -1, 1 }, 0..) |side, arm| {
                const hand = stage.figure.hands.arms[arm];
                if (u > 0.12 and hand.weight >= 1 and !hand.beyond and stage.figure.holds[arm].point != null) try near(stage.figure.holds[arm].point.?, stage.palm(side), 0.001);
                if (u > 0.05 and u < 0.35) try testing.expect(hand.weight >= 1);
                // Over the top, it is let go of on purpose, and not because it got too far away.
                if (u > 0.62) try testing.expect(stage.figure.holds[arm].point == null);
            }
        }
        for (stage.figure.hands.arms[0..2]) |hand| try testing.expectEqual(@as(f32, 0), hand.weight);
    }
}

test "belfry: palms are on a weight's sides, the block's face and the rope" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    // Carrying, at a walk, round a corner and up a wall.
    for ([_]figure.Weight{ .{ .radius = 0.16, .height = 0.3 }, .{ .radius = 0.24, .height = 0.4 } }) |weight| {
        stage.figure.reset();
        var k: state.Keeper = .{ .grounded = true, .carrying = 2, .up = Vec3.init(-0.4, 1, 0.2).normalize() };
        for (0..120) |tick| {
            k.yaw += 0.02;
            k.velocity = figure.orientation(k.up, k.yaw).rotate(.init(0, 0, -1.4));
            k.feet = k.feet.add(k.velocity.scale(dt));
            try stage.keeper(k, .{ .weight = weight });
            if (tick < 20) continue;
            const drawn = stage.figure.carried(weight);
            for ([_]f32{ -1, 1 }) |side| {
                try near(drawn.mulPoint(.init(side * weight.radius, weight.height / 2, 0)), stage.palm(side), 0.001);
            }
        }
    }
    // The block's face, from the south and from the east, and one too low to push at the chest.
    for ([_]struct { block: figure.Block, feet: Vec3, yaw: f32, axis: enum { x, z }, face: f32 }{
        .{ .block = .{ .position = .init(-6, 0.6, 2), .half_extents = .init(0.6, 0.6, 0.6) }, .feet = .init(-5.9, 0, 2.94), .yaw = 0, .axis = .z, .face = 2.6 },
        .{ .block = .{ .position = .init(-6, 0.6, 2), .half_extents = .init(0.6, 0.6, 0.6) }, .feet = .init(-5.06, 0, 2), .yaw = std.math.pi / 2.0, .axis = .x, .face = -5.4 },
        .{ .block = .{ .position = .init(0, 0.5, 0), .half_extents = .init(0.5, 0.5, 0.5) }, .feet = .init(0, 0, 0.82), .yaw = 0, .axis = .z, .face = 0.5 },
    }) |each| {
        stage.figure.reset();
        const k: state.Keeper = .{ .mode = @intFromEnum(state.Mode.push), .grounded = true, .feet = each.feet, .yaw = each.yaw };
        for (0..30) |_| try stage.keeper(k, .{ .block = each.block });
        for ([_]f32{ -1, 1 }, 0..) |side, arm| {
            const palm = stage.palm(side);
            try near(stage.figure.holds[arm].point.?, palm, 0.001);
            try testing.expectApproxEqAbs(each.face, if (each.axis == .z) palm.z else palm.x, 0.001);
            try testing.expect(palm.y < each.block.position.y + each.block.half_extents.y);
        }
    }
    // The rope, hand over hand, all through a haul.
    stage.figure.reset();
    const rope: Vec3 = .init(0.5, 23, -1);
    var k: state.Keeper = .{ .mode = @intFromEnum(state.Mode.ring), .grounded = true, .feet = .init(0.5, 18, -0.64) };
    for (0..180) |tick| {
        k.mode_ticks = @intCast(tick);
        try stage.keeper(k, .{ .rope = rope });
        if (tick < 20) continue;
        for ([_]f32{ -1, 1 }) |side| {
            const palm = stage.palm(side);
            try near(.init(rope.x, palm.y, rope.z), palm, 0.001);
        }
        try testing.expectApproxEqAbs(@as(f32, 0.2), stage.palm(1).y - stage.palm(-1).y, 0.001);
    }
}

test "belfry: a hold out of reach is let go of, and nothing held changes nothing" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    var k: state.Keeper = .{ .mode = @intFromEnum(state.Mode.ring), .grounded = true };
    for (0..30) |_| try stage.keeper(k, .{ .rope = .init(0, 9, -3) });
    for (stage.figure.hands.arms[0..2]) |hand| {
        try testing.expect(hand.beyond);
        try testing.expectEqual(@as(f32, 0), hand.weight);
    }
    // A state nothing should have still draws a keeper: no such mode, an edge with no wall, a ladder of no rungs.
    for ([_]state.Keeper{
        .{ .mode = 77 },
        .{ .mode = @intFromEnum(state.Mode.hang) },
        .{ .mode = @intFromEnum(state.Mode.ladder), .along = std.math.nan(f32) },
        .{ .mode = @intFromEnum(state.Mode.ladder), .along = 3 },
        .{ .velocity = .init(std.math.inf(f32), 0, 0) },
        .{ .up = .init(std.math.nan(f32), 0, 0) },
    }) |bad| {
        try stage.keeper(bad, .{ .ladder = .{ .foot = .zero, .height = 1, .facing = 0, .rung = 0 } });
        for (stage.figure.skin()) |m| try testing.expect(std.math.isFinite(m.determinant()));
    }
    k = .{ .grounded = true };
    for (0..60) |_| try stage.keeper(k, .{});
    try testing.expectApproxEqAbs(@as(f32, 0.80), stage.palm(-1).y, 0.08);
}

test "belfry: a figure stands along its own up and turns about it" {
    if (comptime !options.available) return error.SkipZigTest;
    // Upright, a yaw is the camera's and every record's: 0 looks along -Z, and a quarter turn along -X.
    try near(.init(0, 0, -1), figure.orientation(.up, 0).rotate(.forward), 1e-6);
    try near(.init(-1, 0, 0), figure.orientation(.up, std.math.pi / 2.0).rotate(.forward), 1e-6);
    for ([_]Vec3{ .init(1, 0, 0), .init(-0.6, 0.8, 0), .init(0, 0, 1), .init(0, -1, 0) }) |up| {
        for ([_]f32{ 0, 1, 4 }) |yaw| {
            const turn = figure.orientation(up, yaw);
            try near(up, turn.rotate(.up), 1e-5);
            // Turning on is about that up.
            try near(Quat.fromAxisAngle(up, 0.5).rotate(turn.rotate(.forward)), figure.orientation(up, yaw + 0.5).rotate(.forward), 1e-5);
        }
    }
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    const k: state.Keeper = .{ .grounded = true, .feet = .init(5, 8, 0), .up = .init(1, 0, 0), .yaw = 0.7 };
    for (0..10) |_| try stage.keeper(k, .{});
    try testing.expectApproxEqAbs(@as(f32, 5 + 1.56), stage.joint(head).x, 0.03);
    try testing.expectApproxEqAbs(@as(f32, 5.08), stage.joint(foot_left).x, 0.02);
}

test "belfry: a loaded animator and the one that saved it are the same from there on" {
    if (comptime !options.available) return error.SkipZigTest;
    var saver: Stage = undefined;
    try saver.init(.keeper);
    defer saver.deinit();
    var loader: Stage = undefined;
    try loader.init(.keeper);
    defer loader.deinit();
    var k: state.Keeper = .{ .grounded = true };
    // Turning on the spot, which is what the tick before is needed for.
    for (0..50) |_| {
        k.yaw += 0.04;
        try saver.keeper(k, .{});
    }
    try saver.playing("turn");
    saver.figure.forget();
    loader.figure.reset();
    scene.animation.animatorOf(&loader.world, loader.entity).?.* = scene.animation.animatorOf(&saver.world, saver.entity).?.*;
    // A save's animator is kept by `attach`.
    try loader.figure.attach(&loader.world, loader.entity);
    for (0..120) |tick| {
        if (tick < 40) k.yaw += 0.04;
        k.velocity = .init(0, 0, if (tick > 60) -2.2 else 0);
        try saver.keeper(k, .{});
        try loader.keeper(k, .{});
        const a = scene.animation.animatorOf(&saver.world, saver.entity).?;
        const b = scene.animation.animatorOf(&loader.world, loader.entity).?;
        try testing.expectEqualSlices(u8, std.mem.asBytes(a.constStack()), std.mem.asBytes(b.constStack()));
    }
    for (0..19) |j| try near(saver.joint(j), loader.joint(j), 1e-5);
}

test "belfry: a figure whose set or machine is missing says so and is not drawn" {
    if (comptime !options.available) return error.SkipZigTest;
    var stage: Stage = undefined;
    try stage.init(.keeper);
    defer stage.deinit();
    for ([_]figure.Parts{
        .{ .model = figure.Parts.keeper.model, .set = .fromString("belfry:no.set"), .machine = figure.Parts.keeper.machine },
        .{ .model = figure.Parts.keeper.model, .set = figure.Parts.keeper.set, .machine = .fromString("belfry:no.machine") },
    }) |parts| {
        var bad: Figure = try .init(&stage.rigs, parts);
        defer bad.deinit(&stage.rigs);
        const entity = try stage.world.create();
        try bad.attach(&stage.world, entity);
        bad.driveKeeper(&stage.world, entity, &stage.rigs, .{}, .{}, dt);
        _ = try scene.animation.advance(&stage.world, scene.animation.rigSource(&stage.rigs), dt, .{});
        bad.presentKeeper(&stage.world, entity, &stage.rigs, .{}, .{}, dt);
        try testing.expectEqual(@as(usize, 0), bad.skin().len);
        try testing.expect(bad.grip(&stage.rigs, "left") == null);
    }
}
