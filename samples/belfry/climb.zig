//! Where the keeper can hold (`docs/design/second3d.md` §6): ledges found by queries, ladders by
//! their records, and the way off a ladder's top. Where the hands go is the figure's to find.
//! Everything here is a question. `body.zig` decides, and moves only through the controller.
const std = @import("std");
const core = @import("core");
const physics = @import("physics3d");
const records = @import("body_records.zig");
const Vec3 = core.math.Vec3;
const Quat = core.math.Quat;
const trig = core.math.trig;
const Rules = records.Rules;
const Ladder = records.Ladder;

/// Kept between the capsule and what it goes past, so that no query begins touching.
pub const clearance = 2 * physics.contact_skin;
/// How far below an edge its face is looked for, clear of the edge's own rounding.
const lip = 0.02;

// -- directions ------------------------------------------------------------------------

/// The way a yaw looks on level ground: 0 is -Z, and it grows to the left.
pub fn heading(yaw: f32) Vec3 {
    const sc = trig.sinCos(yaw);
    return .init(@floatCast(-sc[0]), 0, @floatCast(-sc[1]));
}

/// The frame a yaw makes about a tilted `up`: level ground's, leaned over by the shortest turn.
/// So on a wall the way that led into it leads up it, and no heading jumps as `up` turns.
pub fn frame(up: Vec3, yaw: f32) Quat {
    const sc = trig.sinCos(@as(f64, yaw) * 0.5);
    return physics.world.rotationTo(up).mul(.{ .x = 0, .y = @floatCast(sc[0]), .z = 0, .w = @floatCast(sc[1]) });
}

/// The yaw whose `frame` about `up` looks along `direction`. `direction` need not be unit.
pub fn yawOf(up: Vec3, direction: Vec3) f32 {
    const local = physics.world.rotationTo(up).conjugate().rotate(direction);
    return wrap(@floatCast(trig.atan2(-local.x, -local.z)));
}

pub fn wrap(angle: f32) f32 {
    return @mod(angle, 2 * std.math.pi);
}

/// `from` turned toward `to` the short way round, by `most` at the most.
pub fn turned(from: f32, to: f32, most: f32) f32 {
    const by = @mod(to - from + std.math.pi, 2 * std.math.pi) - std.math.pi;
    return wrap(from + std.math.clamp(by, -most, most));
}

/// `v` without its part along unit `up`.
pub fn flat(v: Vec3, up: Vec3) Vec3 {
    return v.sub(up.scale(v.dot(up)));
}

/// The right of somebody looking along level `direction`.
pub fn rightOf(direction: Vec3) Vec3 {
    return direction.cross(.up);
}

// -- ledges ----------------------------------------------------------------------------

pub const Ledge = struct {
    /// On the edge, straight ahead of the feet that asked.
    edge: Vec3,
    /// Level, out of the wall under the edge.
    normal: Vec3,
    /// Where the feet would stand on top, or null when the keeper does not fit there.
    stand: ?Vec3,
};

/// The edge ahead of a keeper with its feet at `feet`, between the middle of the body and
/// `ledge_reach` over the head. `into` is level and unit. The three queries are the design's: a
/// cast to the wall, a cast down beyond it, and an overlap to see that the keeper fits.
///
/// What moves of itself has no edge to catch, but for `block`: a hold is a place, and the place of
/// a lift's edge a tick from now is not in it.
pub fn findLedge(world: *physics.World, ignore: physics.BodyHandle, block: physics.BodyHandle, rules: Rules, feet: Vec3, into: Vec3) ?Ledge {
    const c = rules.character;
    const filter: physics.body.Filter = .{ .ignore = ignore };
    // A plate as tall as the span the hands search, so that a shelf's thin front is met too.
    const low = c.height * 0.5;
    const span = low + rules.ledge_reach;
    const thin = c.radius * 0.25;
    const across = c.radius + rules.ledge_reach;
    const plate = world.shapeCast(
        .{ .box = .{ .half_extents = .init(thin, span * 0.5, thin) } },
        .{ .position = feet.add(.init(0, low + span * 0.5, 0)), .rotation = frame(.up, yawOf(.up, into)) },
        into.scale(across),
        filter,
    ) catch return null;
    const wall = plate orelse return null;
    if (wall.started_inside or moves(world, wall.body, block)) return null;
    const beyond = wall.fraction * across + thin + c.radius * 0.5;
    const down = feel(
        world,
        feet.add(into.scale(beyond)).add(.init(0, c.height + rules.ledge_reach, 0)),
        .init(0, -1, 0),
        span,
        ignore,
    ) orelse return null;
    if (down.started_inside or moves(world, down.body, block) or down.surface_normal.y < @cos(c.max_slope)) return null;
    // The face just under that top says which way the edge runs. The plate may have met the top's
    // own edge at the same instant, whose face is not the wall's.
    const face = feel(world, .init(feet.x, down.point.y - lip, feet.z), into, beyond + c.radius, ignore) orelse return null;
    if (face.started_inside or @abs(face.surface_normal.y) > 0.5) return null;
    const normal = flat(face.surface_normal, .up).normalize();
    if (normal.dot(into) > -0.5) return null;
    const edge: Vec3 = .init(face.point.x, down.point.y, face.point.z);
    // A shallow shelf still holds feet whose middle is only just over it.
    const stand: ?Vec3 = for ([_]f32{ 1, 0.5, 0.2 }) |depth| {
        const at = edge.sub(normal.scale(c.radius * depth)).add(.init(0, clearance, 0));
        if (fits(world, ignore, c, at)) break at;
    } else null;
    return .{ .edge = edge, .normal = normal, .stand = stand };
}

/// The first thing met from `from` along unit `direction`. Null for nothing, and for a query out of
/// the world.
pub fn feel(world: *physics.World, from: Vec3, direction: Vec3, distance: f32, ignore: physics.BodyHandle) ?physics.RayHit {
    return world.raycast(from, direction, distance, .{ .ignore = ignore }) catch null;
}

/// Where the feet are while hanging from `edge`: the top of the head level with it.
pub fn hangFeet(rules: Rules, edge: Vec3, normal: Vec3) Vec3 {
    return edge.add(normal.scale(rules.character.radius + clearance)).sub(.init(0, rules.character.height, 0));
}

/// Whether an upright keeper at `feet` overlaps nothing.
pub fn fits(world: *physics.World, ignore: physics.BodyHandle, c: physics.CharacterConfig, feet: Vec3) bool {
    const found = world.overlap(capsule(c), .at(feet.add(.init(0, c.height * 0.5, 0))), .{ .ignore = ignore }, &.{}) catch return false;
    return found.total == 0;
}

fn capsule(c: physics.CharacterConfig) physics.Shape {
    return .{ .capsule = .{ .radius = c.radius, .half_height = c.height * 0.5 - c.radius } };
}

/// A lift, or a sexton's head: a character's body is kinematic too.
fn moves(world: *physics.World, body: physics.BodyHandle, block: physics.BodyHandle) bool {
    return !body.eql(block) and (world.body(body) orelse return true).kind == .kinematic;
}

// -- ladders ---------------------------------------------------------------------------

/// Where a climber's feet are at the ladder's foot.
pub fn ladderLine(l: Ladder) Vec3 {
    return l.foot.sub(heading(l.facing).scale(l.standoff));
}

/// The nearest ladder that `use` takes hold of from `feet`. A tie goes to the lower content ID.
pub fn ladderInReach(all: []const Ladder, rules: Rules, feet: Vec3) ?Ladder {
    var best: ?Ladder = null;
    var best_distance = rules.reach;
    for (all) |l| {
        const along = feet.y - l.foot.y;
        if (along < -rules.character.step_height or along > l.height + rules.character.step_height) continue;
        const distance = flat(ladderLine(l).sub(feet), .up).length();
        if (distance > rules.reach or (best != null and distance >= best_distance)) continue;
        best = l;
        best_distance = distance;
    }
    return best;
}

/// The ladder a keeper walking along `direction` walks into: in front of it, facing it.
pub fn ladderWalkedInto(all: []const Ladder, rules: Rules, feet: Vec3, direction: Vec3) ?Ladder {
    const c = rules.character;
    for (all) |l| {
        const along = feet.y - l.foot.y;
        // Not from its top, or stepping off would take hold of it again.
        if (along < -c.step_height or along > l.height - c.step_height) continue;
        const ahead = heading(l.facing);
        if (direction.dot(ahead) < 0.7) continue;
        const off = feet.sub(ladderLine(l));
        if (@abs(off.dot(rightOf(ahead))) > l.width * 0.5) continue;
        if (@abs(off.dot(ahead)) > c.radius) continue;
        return l;
    }
    return null;
}

pub const Landing = struct { edge: Vec3, normal: Vec3 };

/// The way off a ladder's top: over it, or else back or to a side, onto the nearest ground the
/// keeper fits on and can cross to. As an edge to pull up over, which is how it is then done.
pub fn ladderTop(world: *physics.World, ignore: physics.BodyHandle, rules: Rules, l: Ladder) ?Landing {
    const c = rules.character;
    const filter: physics.body.Filter = .{ .ignore = ignore };
    const line = ladderLine(l).add(.init(0, l.height, 0));
    const ahead = heading(l.facing);
    const right = rightOf(ahead);
    const middle: Vec3 = .init(0, c.height * 0.5, 0);
    const drop = 2 * c.step_height + clearance;
    for ([_]Vec3{ ahead, ahead.neg(), right, right.neg() }) |direction| {
        for (2..6) |radii| {
            const far = c.radius * @as(f32, @floatFromInt(radii));
            const over = line.add(direction.scale(far)).add(.init(0, c.step_height + clearance, 0));
            const hit = (world.shapeCast(capsule(c), .at(over.add(middle)), .init(0, -drop, 0), filter) catch continue) orelse continue;
            if (hit.started_inside or hit.surface_normal.y < @cos(c.max_slope)) continue;
            const feet = over.sub(.init(0, drop * hit.fraction, 0));
            // From the ladder at whichever is higher, its top or the floor.
            const from: Vec3 = .init(line.x, @max(line.y, feet.y) + clearance, line.z);
            const crossing = world.shapeCast(capsule(c), .at(from.add(middle)), direction.scale(far), filter) catch continue;
            if (crossing != null) continue;
            return .{ .edge = feet.sub(direction.scale(c.radius)), .normal = direction.neg() };
        }
    }
    return null;
}
