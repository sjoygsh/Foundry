//! `second3d.md` §14.2's tests for M50 Step 2: arms in a rig, and hands holding points on hand-built
//! figures. No device, no asset and no allocator.

const std = @import("std");
const core = @import("core");

const hands_mod = @import("hands.zig");
const ik = @import("ik.zig");
const player_mod = @import("player.zig");
const pose_mod = @import("pose.zig");
const report_mod = @import("report.zig");
const rig_mod = @import("rig.zig");
const skeleton_mod = @import("skeleton.zig");

const Arm = hands_mod.Arm;
const Hands = hands_mod.Hands;
const Hold = hands_mod.Hold;
const Mat4 = core.math.Mat4;
const Pose = pose_mod.Pose;
const Quat = core.math.Quat;
const Rig = rig_mod.Rig;
const Skeleton = skeleton_mod.Skeleton;
const Transform = core.math.Transform;
const Vec3 = core.math.Vec3;

const no_parent = skeleton_mod.no_parent;
const t = std.testing;
const dt: f32 = 1.0 / 60.0;

// ---------------------------------------------------------------------------------------------
// Fixtures: a pelvis, a chest and two arms, the samples' lengths. Each wrist's own axes are turned,
// as a file's may be.

const pelvis = 0;
const chest = 1;
const shoulder_l = 2;
const elbow_l = 3;
const wrist_l = 4;
const shoulder_r = 5;
const elbow_r = 6;
const wrist_r = 7;
const joints = 8;

const parents = [_]u16{ no_parent, pelvis, chest, shoulder_l, elbow_l, chest, shoulder_r, elbow_r };
const odd: Quat = (Quat{ .x = 0.2, .y = 0.5, .z = -0.3, .w = 0.8 }).normalize();
const rest = [_]Transform{
    .{ .translation = .init(0, 0.9, 0) },
    .{ .translation = .init(0, 0.45, 0) },
    .{ .translation = .init(-0.25, 0, 0) },
    .{ .translation = .init(-0.05, -0.3, 0) },
    .{ .translation = .init(0, -0.21, -0.13), .rotation = odd },
    .{ .translation = .init(0.25, 0, 0) },
    .{ .translation = .init(0.05, -0.3, 0) },
    .{ .translation = .init(0, -0.21, -0.13), .rotation = odd },
};
const inverse_bind: [joints]Mat4 = @splat(Mat4.identity);
const skeleton: Skeleton = .{ .parents = &parents, .rest = &rest, .inverse_bind = &inverse_bind };

/// The fingers hang down and the palm faces ahead, said in the turned wrist's own frame.
const frame = hands_mod.gripFrame(odd.conjugate().rotate(.init(0, -1, 0)), odd.conjugate().rotate(Vec3.forward)).?;
const grip = odd.conjugate().rotate(.init(0, -0.08, -0.02));
const arms = [_]Arm{
    .{ .name = 1, .chain = .{ .root = shoulder_l, .middle = elbow_l, .end = wrist_l }, .grip = grip, .frame = frame, .label = "left" },
    .{ .name = 2, .chain = .{ .root = shoulder_r, .middle = elbow_r, .end = wrist_r }, .grip = grip, .frame = frame, .label = "right" },
};
const clips = [_]rig_mod.RigClip{.{ .name = 1, .clip = .{ .duration = 1, .tracks = &.{} } }};
const figure: Rig = .{ .skeleton = skeleton, .clips = &clips, .start = 1, .arms = &arms };

/// A clip's pose at a tick: both arms swinging a little, forward and out.
fn clipAt(tick: usize) [joints]Transform {
    var local = rest;
    const swing = 0.6 + 0.15 * @sin(@as(f32, @floatFromInt(tick)) * 0.13);
    local[shoulder_l].rotation = Quat.fromAxisAngle(.right, swing);
    local[shoulder_r].rotation = Quat.fromAxisAngle(.right, 1.2 - swing);
    return local;
}

fn palmIn(rig: Rig, local: *[joints]Transform, arm: usize) Vec3 {
    const a = rig.arms[arm];
    return ik.modelOf(rig.skeleton, .{ .local = local }, a.chain.end).mulPoint(a.grip);
}

fn palm(local: *[joints]Transform, to_world: Mat4, arm: usize) Vec3 {
    return to_world.mulPoint(palmIn(figure, local, arm));
}

fn world(place: Vec3, yaw: f32) Mat4 {
    return Mat4.trs(place, Quat.fromAxisAngle(.up, yaw), .one);
}

/// Holds for `ticks` ticks over one still pose.
fn settle(hands: *Hands, clip: [joints]Transform, to_world: Mat4, holds: []const Hold, ticks: usize) [joints]Transform {
    var local = clip;
    for (0..ticks) |_| {
        local = clip;
        hands.reach(figure, .{ .local = &local }, to_world, holds, dt);
    }
    return local;
}

const bar_l: Vec3 = .init(-0.2, 1.5, -0.4);
const bar_r: Vec3 = .init(0.2, 1.5, -0.4);

// ---------------------------------------------------------------------------------------------

test "a rig's arms are refused by name" {
    try figure.validate();
    const chain = arms[0].chain;
    const nan = std.math.nan(f32);
    const Case = struct { arms: []const Arm, err: anyerror };
    const five = [_]Arm{
        .{ .name = 1, .chain = chain, .grip = grip }, .{ .name = 2, .chain = chain, .grip = grip },
        .{ .name = 3, .chain = chain, .grip = grip }, .{ .name = 4, .chain = chain, .grip = grip },
        .{ .name = 5, .chain = chain, .grip = grip },
    };
    const cases = [_]Case{
        .{ .arms = &five, .err = error.TooManyArms },
        .{ .arms = &.{.{ .name = 0, .chain = chain, .grip = grip }}, .err = error.UnnamedArm },
        .{ .arms = &.{ arms[0], arms[0] }, .err = error.DuplicateArm },
        .{ .arms = &.{.{ .name = 1, .chain = .{ .root = shoulder_l, .middle = elbow_r, .end = wrist_l }, .grip = grip }}, .err = error.NotAChain },
        .{ .arms = &.{.{ .name = 1, .chain = .{ .root = shoulder_l, .middle = elbow_l, .end = joints }, .grip = grip }}, .err = error.NotAChain },
        .{ .arms = &.{.{ .name = 1, .chain = chain, .grip = .init(0, nan, 0) }}, .err = error.InvalidGrip },
        .{ .arms = &.{.{ .name = 1, .chain = chain, .grip = grip, .frame = .{ .x = 1, .y = 1, .z = 0, .w = 1 } }}, .err = error.InvalidGrip },
    };
    for (cases) |case| {
        var bad = figure;
        bad.arms = case.arms;
        try t.expectError(case.err, bad.validate());
    }
    var full = figure;
    full.arms = five[0..4];
    try full.validate();

    try t.expect(hands_mod.gripFrame(Vec3.up, Vec3.up) == null);
    try t.expect(hands_mod.gripFrame(.zero, Vec3.forward) == null);
    try t.expect(hands_mod.gripFrame(.init(nan, 0, 0), Vec3.forward) == null);
    try t.expectEqual(Quat.identity, hands_mod.gripFrame(Vec3.up, Vec3.forward).?);
}

test "a hand with nothing to hold leaves the clip's pose alone, bit for bit" {
    var hands: Hands = .{};
    for ([_][]const Hold{ &.{}, &.{ .{}, .{} }, &.{.{ .rotation = .identity }}, &.{.{ .point = bar_l, .wanted = 0 }} }) |holds| {
        for (0..200) |tick| {
            const clip = clipAt(tick);
            const local = settle(&hands, clip, world(.init(2, 0, 1), 0.4), holds, 1);
            try t.expectEqualSlices(u8, std.mem.asBytes(&clip), std.mem.asBytes(&local));
        }
    }
}

test "a palm lands within 1 mm of its point, the hand as the clip has it or turned as asked" {
    const to_world = world(.init(3, 1, -2), 0.8);
    const turned = Quat.lookRotation(.init(0.3, -0.2, -1), .init(0.2, 1, 0.1)).?;
    for ([_]?Quat{ null, turned }) |rotation| {
        const clip = clipAt(3);
        const given: ?Quat = if (rotation) |r| Quat.fromAxisAngle(.up, 0.8).mul(r) else null;
        const holds = [_]Hold{
            .{ .point = to_world.mulPoint(bar_l), .rotation = given },
            .{ .point = to_world.mulPoint(bar_r), .rotation = given },
        };
        var hands: Hands = .{};
        var local = settle(&hands, clip, to_world, &holds, 40);
        var before = clip;
        for (arms, holds, 0..) |arm, hold, i| {
            try t.expectEqual(@as(f32, 1), hands.arms[i].weight);
            try t.expect(palm(&local, to_world, i).sub(hold.point.?).length() < 1e-3);
            const now = ik.modelRotation(skeleton, .{ .local = &local }, arm.chain.end);
            if (rotation) |r| {
                // −Z of the hand's frame is out of the palm, and +Y along the fingers.
                try t.expect(now.mul(arm.frame).approxEql(r, 1e-4));
                try t.expect(now.rotate(odd.conjugate().rotate(.init(0, -1, 0))).sub(r.rotate(Vec3.up)).length() < 1e-3);
            } else {
                try t.expect(now.approxEql(ik.modelRotation(skeleton, .{ .local = &before }, arm.chain.end), 1e-4));
            }
            // Only the arm's three rotations changed.
            for (local, clip) |a, b| try t.expect(a.translation.eql(b.translation) and a.scale.eql(b.scale));
        }
        for ([_]usize{ pelvis, chest }) |joint| try t.expectEqual(clip[joint], local[joint]);
    }
}

test "a figure drawn at another size holds the same point, its grip its own size" {
    const to_world = Mat4.trs(.init(1, 2, 3), Quat.fromAxisAngle(.up, -0.5), .init(2, 2, 2));
    const facing = Quat.lookRotation(.init(0, 0.1, -1), Vec3.up).?;
    const holds = [_]Hold{.{ .point = to_world.mulPoint(bar_l), .rotation = Quat.fromAxisAngle(.up, -0.5).mul(facing) }};
    var hands: Hands = .{};
    var local = settle(&hands, clipAt(0), to_world, &holds, 30);
    try t.expect(palm(&local, to_world, 0).sub(holds[0].point.?).length() < 1e-3);
    try t.expect(ik.modelRotation(skeleton, .{ .local = &local }, wrist_l).mul(frame).approxEql(facing, 1e-4));

    // And one whose skeleton carries the size, as a file in other units does.
    var scaled = figure;
    scaled.skeleton.root = Mat4.trs(.zero, Quat.fromAxisAngle(.right, 0.3), .init(0.5, 0.5, 0.5));
    const point = scaled.skeleton.root.mulPoint(bar_r);
    var other: Hands = .{};
    for (0..30) |tick| {
        local = clipAt(tick);
        other.reach(scaled, .{ .local = &local }, .identity, &.{ .{}, .{ .point = point } }, dt);
    }
    try t.expect(palmIn(scaled, &local, 1).sub(point).length() < 1e-3);
}

test "both palms stay on a moving bar, the wrists turning with it, while the clip moves under them" {
    var hands: Hands = .{};
    for (0..900) |tick| {
        const f: f32 = @floatFromInt(tick);
        const to_world = world(.init(f * 0.01, 0.2 * @sin(f * 0.05), 0), 0.3 * @sin(f * 0.02));
        // The bar swings in the world by more than the figure does, and rolls.
        const roll = Quat.fromAxisAngle(.forward, 0.25 * @sin(f * 0.07));
        const middle: Vec3 = .init(0.05 * @sin(f * 0.11), 1.5 + 0.08 * @sin(f * 0.09), -0.38);
        const yaw = Quat.fromAxisAngle(.up, 0.3 * @sin(f * 0.02));
        var holds: [2]Hold = undefined;
        for (&holds, [_]f32{ -0.2, 0.2 }) |*hold, x| hold.* = .{
            .point = to_world.mulPoint(middle.add(roll.rotate(.init(x, 0, 0)))),
            .rotation = yaw.mul(roll).mul(Quat.fromAxisAngle(.right, 0.4)),
        };
        var local = clipAt(tick);
        hands.reach(figure, .{ .local = &local }, to_world, &holds, dt);
        if (tick < 15) continue;
        for (holds, 0..) |hold, i| {
            try t.expectEqual(@as(f32, 1), hands.arms[i].weight);
            try t.expect(palm(&local, to_world, i).sub(hold.point.?).length() < 1e-3);
        }
    }
}

test "the elbow bends the way the clip has it, and a straight arm's down and back" {
    // The clip's elbow, out to one side and then to the other, for one hold.
    for ([_]f32{ 1, -1 }) |side| {
        var clip = rest;
        clip[elbow_l].translation = .init(side * 0.08, -0.29, 0);
        clip[wrist_l].translation = .init(-side * 0.08, -0.23, 0);
        var hands: Hands = .{};
        const point: Vec3 = .init(-0.25, 1.0, -0.2);
        var local = settle(&hands, clip, .identity, &.{.{ .point = point }}, 30);
        try t.expect(palm(&local, .identity, 0).sub(point).length() < 1e-3);
        const elbow = ik.positionOf(ik.modelOf(skeleton, .{ .local = &local }, elbow_l));
        try t.expect(side * (elbow.x + 0.25) > 0.02);
    }
    var clip = rest;
    clip[elbow_l].translation = .init(0, 0, -0.3);
    clip[wrist_l].translation = .init(0, 0, -0.25);
    var hands: Hands = .{};
    var local = settle(&hands, clip, .identity, &.{.{ .point = .init(-0.25, 1.35, -0.45) }}, 30);
    const elbow = ik.positionOf(ik.modelOf(skeleton, .{ .local = &local }, elbow_l));
    try t.expect(elbow.y < 1.3);
}

/// The palm's largest move in one tick, over a script of holds on a still clip.
fn largestStep(hands: *Hands, last: *Vec3, hold: Hold, ticks: usize) f32 {
    var most: f32 = 0;
    for (0..ticks) |_| {
        var local = clipAt(0);
        hands.reach(figure, .{ .local = &local }, .identity, &.{hold}, dt);
        const now = palm(&local, .identity, 0);
        most = @max(most, now.sub(last.*).length());
        last.* = now;
    }
    return most;
}

test "taking hold, a new point, a point out of reach and letting go never jump the palm" {
    // 7 m/s: `reach_speed` and what a fade over an arm's length adds.
    const limit = 7 * dt;
    var hands: Hands = .{};
    var clip = clipAt(0);
    const free = palm(&clip, .identity, 0);
    var last = free;
    try t.expect(largestStep(&hands, &last, .{ .point = bar_l }, 20) < limit);
    try t.expect(last.sub(bar_l).length() < 1e-3);
    // The next rung, 35 cm away, with the hand turned over: more than one tick's move, all of it swept.
    const rung: Vec3 = .init(-0.3, 1.2, -0.3);
    const over = Quat.fromAxisAngle(.right, -0.9);
    try t.expect(largestStep(&hands, &last, .{ .point = rung, .rotation = over }, 1) < limit);
    try t.expect(last.sub(rung).length() > 0.1);
    try t.expect(largestStep(&hands, &last, .{ .point = rung, .rotation = over }, 30) < limit);
    try t.expect(last.sub(rung).length() < 1e-3);
    // Out of reach all at once: it lets go, and ends as the clip has it.
    try t.expect(largestStep(&hands, &last, .{ .point = .init(-0.3, 4, -3) }, 40) < limit);
    try t.expect(hands.arms[0].beyond);
    try t.expectEqual(@as(f32, 0), hands.arms[0].weight);
    try t.expectEqual(free, last);
    // Back, and then let go of.
    try t.expect(largestStep(&hands, &last, .{ .point = bar_l }, 20) < limit);
    try t.expect(!hands.arms[0].beyond);
    try t.expect(last.sub(bar_l).length() < 1e-3);
    try t.expect(largestStep(&hands, &last, .{}, 1) < limit);
    try t.expectApproxEqAbs(1 - dt / hands_mod.fade, hands.arms[0].weight, 1e-6);
    try t.expect(largestStep(&hands, &last, .{}, 20) < limit);
    try t.expectEqual(free, last);
    // Drawn slowly past the arm's length, as a figure walking away from a door.
    try t.expect(largestStep(&hands, &last, .{ .point = bar_l }, 20) < limit);
    var i: f32 = 0;
    while (i < 60) : (i += 1) try t.expect(largestStep(&hands, &last, .{ .point = bar_l.add(.init(0, 0, -0.02 * i)) }, 1) < limit);
    try t.expectEqual(@as(f32, 0), hands.arms[0].weight);
}

test "a hand turns no faster than its limit, and its palm stays on the point while it does" {
    var hands: Hands = .{};
    _ = settle(&hands, clipAt(0), .identity, &.{.{ .point = bar_l, .rotation = .identity }}, 20);
    const start = hands.arms[0].turn;
    const wanted = Quat.fromAxisAngle(.right, 1.2);
    var local = settle(&hands, clipAt(0), .identity, &.{.{ .point = bar_l, .rotation = wanted }}, 1);
    const moved = 2 * std.math.acos(@min(1, @abs(start.dot(hands.arms[0].turn))));
    try t.expectApproxEqAbs(hands_mod.turn_speed * dt, moved, 1e-3);
    try t.expect(palm(&local, .identity, 0).sub(bar_l).length() < 1e-3);
    local = settle(&hands, clipAt(0), .identity, &.{.{ .point = bar_l, .rotation = wanted }}, 20);
    try t.expect(ik.modelRotation(skeleton, .{ .local = &local }, wrist_l).mul(frame).approxEql(wanted, 1e-4));
}

fn expectSound(local: *const [joints]Transform) !void {
    for (local) |joint| try t.expect(joint.translation.isFinite() and joint.rotation.isUnit());
}

test "points no arm can hold, and values that are not numbers, leave a sound pose" {
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const clip = clipAt(0);
    var posed = clip;
    const at_shoulder = ik.positionOf(ik.modelOf(skeleton, .{ .local = &posed }, shoulder_l));
    // The wrist would have to be in the shoulder.
    const inside = at_shoulder.add(palm(&posed, .identity, 0).sub(ik.positionOf(ik.modelOf(skeleton, .{ .local = &posed }, wrist_l))));
    const holds = [_]Hold{
        .{ .point = inside },
        .{ .point = .init(nan, 0, 0) },
        .{ .point = .init(0, inf, 0) },
        .{ .point = .init(1e38, 1e38, 1e38) },
        .{ .point = bar_l, .wanted = nan },
    };
    for (holds) |hold| {
        // Never taken hold of,
        var hands: Hands = .{};
        var local = settle(&hands, clip, .identity, &.{hold}, 5);
        try t.expectEqualSlices(u8, std.mem.asBytes(&clip), std.mem.asBytes(&local));
        // and let go of when it was.
        _ = settle(&hands, clip, .identity, &.{.{ .point = bar_l }}, 20);
        for (0..20) |_| {
            local = settle(&hands, clip, .identity, &.{hold}, 1);
            try expectSound(&local);
        }
        try t.expectEqualSlices(u8, std.mem.asBytes(&clip), std.mem.asBytes(&local));
    }
    // The point at the shoulder itself is within reach once the grip is taken off, or lets go.
    var near: Hands = .{};
    var local = settle(&near, clip, .identity, &.{.{ .point = at_shoulder }}, 20);
    try expectSound(&local);
    if (near.arms[0].weight == 1) try t.expect(palm(&local, .identity, 0).sub(at_shoulder).length() < 1e-3);

    // A rotation that is none is as none given.
    for ([_]Quat{ .{ .x = nan }, .{ .x = 0, .y = 0, .z = 0, .w = 0 }, .{ .x = 3, .w = 3 } }) |rotation| {
        var plain: Hands = .{};
        var odd_one: Hands = .{};
        const a = settle(&plain, clip, .identity, &.{.{ .point = bar_l }}, 10);
        const b = settle(&odd_one, clip, .identity, &.{.{ .point = bar_l, .rotation = rotation }}, 10);
        try t.expectEqualSlices(u8, std.mem.asBytes(&a), std.mem.asBytes(&b));
    }

    // A bone of no length: the clip's pose, held before or not.
    for ([_]usize{ elbow_l, wrist_l }) |joint| {
        var short = clip;
        short[joint].translation = .zero;
        var hands: Hands = .{};
        for ([_]bool{ false, true }) |held| {
            if (held) _ = settle(&hands, clip, .identity, &.{.{ .point = bar_l }}, 20);
            local = settle(&hands, short, .identity, &.{.{ .point = bar_l }}, 1);
            try t.expectEqualSlices(u8, std.mem.asBytes(&short), std.mem.asBytes(&local));
        }
    }

    // A state, a transform or a time that is not a number.
    var broken: Hands = .{};
    broken.arms[0] = .{ .at = .init(nan, 0, 0), .turn = .{ .w = nan }, .weight = 1 };
    local = settle(&broken, clip, .identity, &.{.{}}, 1);
    try t.expectEqualSlices(u8, std.mem.asBytes(&clip), std.mem.asBytes(&local));
    broken.arms[0].weight = nan;
    local = settle(&broken, clip, .identity, &.{.{ .point = bar_l }}, 20);
    try t.expect(palm(&local, .identity, 0).sub(bar_l).length() < 1e-3);
    const kept = broken;
    local = settle(&broken, clip, Mat4.scaling(.zero), &.{.{}}, 1);
    try t.expectEqualSlices(u8, std.mem.asBytes(&clip), std.mem.asBytes(&local));
    try t.expectEqual(kept, broken);
    for ([_]f32{ nan, -1, 0 }) |time| {
        local = clip;
        broken.reach(figure, .{ .local = &local }, .identity, &.{.{}}, time);
        try t.expectEqual(kept.arms[0].weight, broken.arms[0].weight);
    }
}

fn replay() u64 {
    var hands: Hands = .{};
    var hash: u64 = 0xcbf29ce484222325;
    for (0..1200) |tick| {
        const f: f32 = @floatFromInt(tick);
        const to_world = world(.init(f * 0.01, 0, 0), f * 0.003);
        const rung = @floor(f / 25) * 0.05;
        const reached = Vec3.init(-0.2, 1.3 + @mod(rung, 0.4), -0.35);
        const holds = [_]Hold{
            .{ .point = if (tick % 200 < 150) to_world.mulPoint(reached) else null },
            .{ .point = to_world.mulPoint(.init(0.2, 1.5, -0.3 - 0.3 * @sin(f * 0.02))), .rotation = Quat.fromAxisAngle(.right, @sin(f * 0.05)) },
        };
        var local = clipAt(tick);
        hands.reach(figure, .{ .local = &local }, to_world, &holds, dt);
        for (std.mem.asBytes(&local)) |byte| hash = (hash ^ byte) *% 0x100000001b3;
        for (hands.arms[0..2]) |state| {
            for (std.mem.asBytes(&state.at) ++ std.mem.asBytes(&state.turn) ++ std.mem.asBytes(&state.weight)) |byte| hash = (hash ^ byte) *% 0x100000001b3;
        }
    }
    return hash;
}

test "1200 ticks of hands taking hold, sweeping and letting go replay byte for byte" {
    try t.expectEqual(replay(), replay());
}

test "report: a figure's arms are added to its own row, by name" {
    var hands: Hands = .{};
    var local = clipAt(0);
    // The left palm held where it is, the right asked for something across the room.
    const holds = [_]Hold{ .{ .point = palm(&local, .identity, 0) }, .{ .point = .init(0, 0, -50) } };
    _ = settle(&hands, clipAt(0), .identity, &holds, 20);
    const row_of = struct {
        fn add(report: *report_mod.Report, name: []const u8) void {
            const step: player_mod.Step = .{};
            report.add(&.{}, figure, name, &step);
        }
    };
    var report: report_mod.Report = .{};
    // With no row open, nothing is written.
    report.addHands(figure, &hands);
    row_of.add(&report, "keeper");
    report.addHands(figure, &hands);
    const row = &report.rows[0];
    try t.expectEqual(@as(u8, figure.arms.len), row.arm_count);
    for (figure.arms, row.arms[0..figure.arms.len]) |arm, *shown| try t.expectEqualStrings(arm.label, shown.label());
    try t.expectEqual(@as(f32, 1), row.arms[0].weight);
    try t.expect(!row.arms[0].beyond);
    try t.expectEqual(@as(f32, 0), row.arms[1].weight);
    try t.expect(row.arms[1].beyond);
    // A full report counts the figure and must not write into the last row it kept.
    for (1..report_mod.max_rows) |_| row_of.add(&report, "other");
    row_of.add(&report, "one too many");
    report.addHands(figure, &hands);
    try t.expectEqual(@as(u8, 0), report.rows[report_mod.max_rows - 1].arm_count);
}
