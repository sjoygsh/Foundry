//! The counterweight lift. It moves by `moveBody`, so a character standing on it is carried at its own
//! move, and it goes before everybody else in a tick: at a tick's end everyone stands where it is.
//!
//! **It stops rather than crushes.** Before it moves it asks who would be in the way, and with
//! anybody or a weight under it, or no headroom over a rider, it stays where it is and tries
//! again next tick.
const std = @import("std");
const core = @import("core");
const physics = @import("physics3d");
const state = @import("state.zig");
const records = @import("game_records.zig");
const game_mod = @import("game.zig");

const Vec3 = core.math.Vec3;
const Game = game_mod.Game;

/// The platform's middle.
pub fn position(record: *const records.Lift, lift: *const state.Lift) Vec3 {
    return record.position.add(.init(0, lift.height, 0));
}

/// The height of its floor.
pub fn floorOf(record: *const records.Lift, lift: *const state.Lift) f32 {
    return position(record, lift).y + record.half_extents.y;
}

/// The counterweight goes the other way. Drawn, and never solid.
pub fn counterweight(record: *const records.Lift, lift: *const state.Lift) ?Vec3 {
    const at = record.counterweight orelse return null;
    return at.sub(.init(0, lift.height, 0));
}

/// Whether a point `y` high at `at` is on the platform's floor, within `slack` of it.
pub fn onFloor(record: *const records.Lift, lift: *const state.Lift, at: Vec3, slack: f32) bool {
    const middle = position(record, lift);
    return @abs(at.x - middle.x) <= record.half_extents.x and @abs(at.z - middle.z) <= record.half_extents.z and
        @abs(at.y - floorOf(record, lift)) <= slack;
}

/// The stop whose floor is nearest a lever's height, the lower of two as near.
pub fn stopNear(record: *const records.Lift, lever: Vec3) u32 {
    const at = lever.y - record.position.y - record.half_extents.y;
    var best: u32 = 0;
    for (record.stops.slice(), 0..) |stop, i| {
        if (@abs(stop - at) < @abs(record.stops.items[best] - at)) best = @intCast(i);
    }
    return best;
}

/// One stop on, the way it last went, turning round at an end.
pub fn stopOn(record: *const records.Lift, lift: *const state.Lift) u32 {
    const last: u32 = @intCast(record.stops.len - 1);
    const at = @min(lift.target, last);
    if (last == 0) return 0;
    if (lift.up) return if (at < last) at + 1 else at - 1;
    return if (at > 0) at - 1 else 1;
}

pub fn send(lift: *state.Lift, stop: u32) void {
    if (stop != lift.target) lift.up = stop > lift.target;
    lift.target = stop;
}

/// Where it goes this tick with nothing in the way: toward its stop, gathering speed, and slowing so
/// as to halt there.
pub fn next(record: *const records.Lift, lift: *const state.Lift, dt: f32) struct { height: f32, speed: f32 } {
    const target = record.stops.items[@min(lift.target, record.stops.len - 1)];
    const left = target - lift.height;
    if (left == 0) return .{ .height = target, .speed = 0 };
    const way: f32 = if (left > 0) 1 else -1;
    const wanted = way * @min(record.speed, @sqrt(2 * record.accelerate * @abs(left)));
    const change = std.math.clamp(wanted - lift.speed, -record.accelerate * dt, record.accelerate * dt);
    const speed = lift.speed + change;
    const by = speed * dt;
    // The last of it. Called back to a stop it is too fast for, it runs past and returns.
    if (by * way >= @abs(left) and @abs(speed) <= 3 * record.accelerate * dt) return .{ .height = target, .speed = 0 };
    // Never past an end, whichever way it is still going.
    const height = std.math.clamp(lift.height + by, 0, record.rise);
    return .{ .height = height, .speed = if (height != lift.height + by) 0 else speed };
}

/// One tick of every lift.
pub fn step(game: *Game, things: *const game_mod.Things, dt: f32) !void {
    for (things.lifts[0..game.records.lifts.len], game.records.lifts.slice(), 0..) |found, *record, slot| {
        const lift = found orelse continue;
        const body = game.lifts[slot];
        if (body.isNone()) continue;
        const was = lift.speed;
        const to = next(record, lift, dt);
        if (to.height == lift.height) {
            lift.speed = 0;
        } else if (blocked(game, things, record, lift, body, to.height)) {
            lift.speed = 0;
        } else {
            const old_floor = floorOf(record, lift);
            const before = lift.*;
            lift.height = to.height;
            lift.speed = to.speed;
            const pose: physics.Pose = .at(position(record, lift));
            _ = game.collision.moveBody(game.gpa, body, pose, &.{}) catch {
                lift.* = before;
                lift.speed = 0;
                continue;
            };
            const new_floor = floorOf(record, lift);
            for (things.weights[0..game.records.weights.len]) |w| if (w) |weight| {
                if (weight.on_lift and weight.place == @intFromEnum(state.Place.lying) and rides(record, &before, weight.feet, old_floor)) weight.feet.y = new_floor;
            };
        }
        if (was == 0 and lift.speed != 0) game.events.add(.{ .kind = .lift_start, .position = position(record, lift), .slot = @intCast(slot) });
        if (was != 0 and lift.speed == 0) game.events.add(.{ .kind = .lift_stop, .position = position(record, lift), .slot = @intCast(slot) });
    }
}

/// How far a riding weight may be from the floor it rides: it is put on it exactly.
const ride_slack: f32 = 0.05;

fn rides(record: *const records.Lift, lift: *const state.Lift, feet: Vec3, floor: f32) bool {
    return onFloor(record, lift, feet, ride_slack) and @abs(feet.y - floor) <= ride_slack;
}

/// Whether anything that can be hurt is in the way of the platform going to `height`.
fn blocked(game: *Game, things: *const game_mod.Things, record: *const records.Lift, lift: *const state.Lift, body: physics.BodyHandle, height: f32) bool {
    const floor = floorOf(record, lift);
    const middle = record.position.add(.init(0, height, 0));
    const half = record.half_extents;
    const shape: physics.Shape = .{ .box = .{ .half_extents = half } };
    var found: [32]physics.Overlap = undefined;
    const n = game.collision.overlap(shape, .at(middle), .{ .ignore = body }, &found) catch return true;
    // More than can be looked at is more than a lift should move among.
    if (n.total > n.count) return true;
    for (found[0..n.count]) |hit| {
        const b = game.collision.body(hit.body) orelse continue;
        // The shaft itself is content's to keep clear.
        if (b.kind != .kinematic) continue;
        if (b.shape != .capsule or b.pose.position.y < floor) return true;
    }
    for (things.weights[0..game.records.weights.len], game.records.weights.slice()) |w, *what| if (w) |weight| {
        if (weight.place != @intFromEnum(state.Place.lying) or weight.on_lift or weight.feet.y >= floor) continue;
        const dx = @max(0, @abs(weight.feet.x - middle.x) - half.x);
        const dz = @max(0, @abs(weight.feet.z - middle.z) - half.z);
        if (dx * dx + dz * dz >= what.radius * what.radius) continue;
        if (weight.feet.y + what.height > middle.y - half.y and weight.feet.y < middle.y + half.y) return true;
    };
    if (height <= lift.height) return false;
    // Going up, each rider needs the room above.
    var riders = game.collision.characters.iterator();
    while (riders.next()) |entry| {
        const b = game.collision.body(entry.value.body) orelse continue;
        const feet = b.pose.position.sub(entry.value.up.scale(entry.value.config.height / 2));
        if (!onFloor(record, lift, feet, entry.value.config.radius)) continue;
        var above: [16]physics.Contact = undefined;
        // To where the new floor would have them, and not by this tick's rise: pressed against a
        // ceiling they are held off the floor, and the floor would creep up through them.
        const by: Vec3 = .init(0, @max(height - lift.height, middle.y + half.y - feet.y), 0);
        const m = game.collision.contacts(b.shape, b.pose.translated(by), .{ .ignore = entry.value.body }, &above) catch return true;
        for (above[0..m.count]) |c| {
            if (c.body.eql(body)) continue;
            if (c.normal.y < -0.5) return true;
        }
    }
    return false;
}

test "belfry lift: it gathers speed, slows, and halts exactly at each stop" {
    const t = std.testing;
    var record: records.Lift = .{ .model = .none, .position = .init(0, 1, 0), .half_extents = .init(1, 0.1, 1), .rise = 6, .speed = 1.5, .accelerate = 1, .levers = .{}, .counterweight_model = .none, .counterweight = .init(3, 7, 0), .stops = .{ .items = @splat(0), .len = 3 } };
    record.stops.items[1] = 2;
    record.stops.items[2] = 6;
    var lift: state.Lift = .{ .target = 2 };
    const dt: f32 = 1.0 / 60.0;
    var last: f32 = 0;
    var fastest: f32 = 0;
    var ticks: u32 = 0;
    while (lift.height != 6) : (ticks += 1) {
        const to = next(&record, &lift, dt);
        try t.expect(to.height > last and @abs(to.speed - lift.speed) <= record.accelerate * dt * 1.5 or to.height == 6);
        lift.height = to.height;
        lift.speed = to.speed;
        last = lift.height;
        fastest = @max(fastest, lift.speed);
        try t.expect(ticks < 1000);
    }
    try t.expectEqual(@as(f32, 0), lift.speed);
    try t.expectEqual(@as(f32, 1.5), fastest);
    // 6 m at 1.5 m/s, and the time to reach it and to lose it again.
    try t.expectApproxEqAbs(@as(f32, 5.5 * 60), @as(f32, @floatFromInt(ticks)), 12);
    try t.expectEqual(@as(f32, 1), counterweight(&record, &lift).?.y);
    // Sent back half way, it slows before it turns, and never leaves its run.
    lift = .{ .up = true, .target = 0, .height = 3, .speed = 1.5 };
    var highest: f32 = 0;
    for (0..1000) |_| {
        const to = next(&record, &lift, dt);
        lift.height = to.height;
        lift.speed = to.speed;
        highest = @max(highest, lift.height);
    }
    try t.expect(highest > 3.5 and highest < 6);
    try t.expectEqual(@as(f32, 0), lift.height);
    // Called to a stop it is about to pass at full speed: past it, and back, with never a jolt.
    lift = .{ .target = 1, .height = 1.9, .speed = 1.5 };
    highest = 0;
    for (0..1000) |_| {
        const to = next(&record, &lift, dt);
        try t.expect(@abs(to.speed - lift.speed) <= 4.01 * record.accelerate * dt);
        lift.height = to.height;
        lift.speed = to.speed;
        highest = @max(highest, lift.height);
    }
    try t.expect(highest > 2.5);
    try t.expectEqual(@as(f32, 2), lift.height);
}

test "belfry lift: a lever calls it to its own floor, and a rider sends it on, turning at an end" {
    const t = std.testing;
    var record: records.Lift = .{ .model = .none, .position = .init(0, -0.1, 0), .half_extents = .init(1, 0.1, 1), .rise = 18, .speed = 1, .accelerate = 1, .levers = .{}, .counterweight_model = .none, .counterweight = null, .stops = .{} };
    for ([_]f32{ 0, 6, 12, 18 }) |stop| try record.stops.push(stop);
    for ([_]f32{ 1, 7, 13, 19, 3, -5, 90 }, [_]u32{ 0, 1, 2, 3, 0, 0, 3 }) |y, stop| {
        try t.expectEqual(stop, stopNear(&record, .init(2, y, 0)));
    }
    var lift: state.Lift = .{};
    for ([_]u32{ 1, 2, 3, 2, 1, 0, 1 }) |stop| {
        send(&lift, stopOn(&record, &lift));
        try t.expectEqual(stop, lift.target);
    }
    send(&lift, 0);
    try t.expect(!lift.up);
    record.stops.len = 1;
    try t.expectEqual(@as(u32, 0), stopOn(&record, &lift));
}
