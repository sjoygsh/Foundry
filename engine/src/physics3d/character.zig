//! Capsule characters (`collision3d.md` §7). Caller owns velocity, gravity and time.
//!
//! **Everything vertical is along the character's own `up`** (`second3d.md` §4, ADR-0116):
//! walkable, horizontal, a step's rise, a snap, a ceiling, and the axis the capsule stands along.
//! It is the world's when the character is added, and only the game turns it (`setUp`).
const std = @import("std");
const core = @import("core");
const world = @import("world.zig");
const shape = @import("shape.zig");
const narrow = @import("narrow.zig");
const BodyHandle = @import("body.zig").BodyHandle;
const Vec3 = core.math.Vec3;
const Allocator = std.mem.Allocator;
const World = world.World;
const Hit = world.Hit;
const Motion = @import("body.zig").Motion;
const Quat = core.math.Quat;

pub const max_slide_iterations: u32 = 4;
pub const max_depenetration_iterations: u32 = 4;
pub const Characters = opaque {};
pub const CharacterHandle = core.Handle(Characters);
pub const CharacterConfig = struct {
    radius: f32,
    height: f32,
    max_slope: f32,
    step_height: f32,
    snap_distance: f32,
    max_move: f32,
    layer: u32 = 1,
    mask: u32 = ~@as(u32, 0),
    /// How another character's move pushes this one (`collision-extras.md` §8): a ratio in
    /// [0, 1], 0 for not at all.
    push: f32 = 0,

    pub fn valid(c: CharacterConfig) bool {
        return std.math.isFinite(c.push) and c.push >= 0 and c.push <= 1 and
            std.math.isFinite(c.radius) and c.radius > 0 and
            std.math.isFinite(c.height) and c.height >= 2 * c.radius and
            std.math.isFinite(c.max_slope) and c.max_slope > 0 and c.max_slope < std.math.pi / 2.0 and
            std.math.isFinite(c.step_height) and c.step_height >= 0 and c.step_height <= c.height - 2 * c.radius and
            std.math.isFinite(c.snap_distance) and c.snap_distance >= 0 and c.snap_distance <= c.height and
            std.math.isFinite(c.max_move) and c.max_move > 0;
    }
};
pub const Ground = struct {
    surface_normal: Vec3,
    body: BodyHandle,
    user: u64,
    triangle: u32,
    /// What the feet stand on (`collision-extras.md` §6): the triangle's surface, or its body's.
    surface: core.ContentId = .none,
};
pub const Character = struct {
    body: BodyHandle,
    config: CharacterConfig,
    ground: ?Ground = null,
    /// The ground body's `serial` when this character last took its motion, or first stood on
    /// it: a newer one is a move the character has not been carried by (§7).
    ground_serial: u32 = 0,
    /// The way this character stands, unit. Copied from its world when it is added, and turned by
    /// `World.setCharacterUp` alone.
    up: Vec3 = Vec3.up,
    /// The rotation from +Y to `up`, which stands the capsule along it.
    up_rotation: Quat = .identity,
};
/// What a move pushed last (§8): the body, a character's own where it was a character, and how
/// far it went.
pub const Pushed = struct {
    body: BodyHandle,
    distance: f32,
};
pub const CharacterMove = struct {
    feet: Vec3,
    grounded: bool = false,
    ground: ?Ground = null,
    ceiling: bool = false,
    walls: u32 = 0,
    stepped: f32 = 0,
    snapped: bool = false,
    depenetrated: bool = false,
    stuck: bool = false,
    /// How far the ground carried the feet before the move, and its turn about `up`, radians
    /// counter-clockwise seen from above (§7). Zero when nothing carried them.
    carried: Vec3 = .zero,
    carried_yaw: f32 = 0,
    pushed: ?Pushed = null,
    hit_count: u32 = 0,
    total_hits: u32 = 0,
};
pub const AddCharacterError = error{ OutOfMemory, InvalidCharacter, InvalidPose };
pub const MoveCharacterError = error{InvalidMove};
/// What `setUp` refuses: an up that is not a unit direction, a capsule turned out of the world's
/// coordinates, or one turned into something.
pub const SetCharacterUpError = error{ InvalidUp, InvalidPose, Blocked };

fn centre(c: Character, feet: Vec3) Vec3 {
    return feet.add(c.up.scale(c.config.height * 0.5));
}
fn feetOf(w: *World, c: Character) Vec3 {
    return w.body(c.body).?.pose.position.sub(c.up.scale(c.config.height * 0.5));
}
/// The capsule's pose with its feet at `feet`, standing along its up.
fn poseAt(c: Character, feet: Vec3) shape.Pose {
    return .{ .position = centre(c, feet), .rotation = c.up_rotation };
}
fn convex(c: Character, feet: Vec3) shape.Convex {
    return .{ .core = .{ .segment = c.config.height * 0.5 - c.config.radius }, .radius = c.config.radius, .pose = poseAt(c, feet) };
}
fn validFeet(c: Character, feet: Vec3) bool {
    return shape.positionValid(feet) and shape.positionValid(centre(c, feet));
}

pub fn add(w: *World, gpa: Allocator, config: CharacterConfig, feet: Vec3, user: u64) AddCharacterError!CharacterHandle {
    if (!config.valid()) return error.InvalidCharacter;
    var c: Character = .{ .body = .none, .config = config, .up = w.up, .up_rotation = w.up_rotation };
    if (!validFeet(c, feet)) return error.InvalidPose;
    c.body = w.addBody(gpa, .{
        .shape = .{ .capsule = .{ .radius = config.radius, .half_height = config.height * 0.5 - config.radius } },
        .pose = poseAt(c, feet),
        .kind = .kinematic,
        .layer = config.layer,
        .mask = config.mask,
        .user = user,
    }) catch |err| return switch (err) {
        error.InvalidShape => error.InvalidCharacter,
        error.InvalidPose => error.InvalidPose,
        error.OutOfMemory => error.OutOfMemory,
    };
    errdefer _ = w.removeBody(gpa, c.body);
    return w.characters.add(gpa, c);
}
pub fn remove(w: *World, gpa: Allocator, handle: CharacterHandle) bool {
    const c = w.characters.get(handle) orelse return false;
    _ = w.removeBody(gpa, c.body);
    return w.characters.remove(handle);
}
pub fn setFeet(w: *World, gpa: Allocator, handle: CharacterHandle, feet: Vec3) error{InvalidPose}!bool {
    _ = gpa; // Unused, as World.setPose's is: the broadphase reserves when a body is added.
    const c = w.characters.get(handle) orelse return false;
    if (w.body(c.body) == null) return false;
    if (!validFeet(c.*, feet)) return error.InvalidPose;
    w.place(c.body, poseAt(c.*, feet));
    c.ground = null;
    return true;
}

/// Turns the way a character stands (`second3d.md` §4). The capsule pivots about its lower sphere's
/// centre, since in an inside corner that sphere already touches both faces: only the upper part
/// moves, and the feet go round with it. `up` must be unit, to `Quat`'s tolerance. False for a
/// stale handle, and a character that already stands along `up` is left exactly as it is.
///
/// `Blocked`, with nothing changed, when the turned capsule overlaps something. What it swept past
/// on the way is not asked, so a game turns it a bounded angle at a time.
///
/// The ground is settled again at once, so the next move steps and snaps as any other does: what it
/// stood on if that is still walkable, or else asked for. A carry still owed is kept for that move.
pub fn setUp(w: *World, handle: CharacterHandle, up: Vec3) SetCharacterUpError!bool {
    const unit = try world.unitUp(up);
    const stored = w.characters.get(handle) orelse return false;
    const standing = w.body(stored.body) orelse return false;
    // Turning by nothing must not round the pose, or a game that asks each tick would drift.
    if (unit.eql(stored.up) or up.eql(stored.up)) return true;
    var c = stored.*;
    const reach = c.config.height * 0.5 - c.config.radius;
    const pivot = standing.pose.position.sub(c.up.scale(reach));
    c.up = unit;
    c.up_rotation = world.rotationTo(unit);
    const feet = pivot.sub(unit.scale(c.config.radius));
    if (!validFeet(c, feet)) return error.InvalidPose;
    const turned = convex(c, feet);
    // A carrier that has moved since is judged where the character last stood on it: from where it
    // now is, a rising lift would block every turn and a sinking one would lose its rider.
    const owed: BodyHandle = if (owesCarry(w, c)) c.ground.?.body else .none;
    if (!owed.isNone() and w.overlapsWhereItWas(owed, turned)) return error.Blocked;
    if (w.controllerContact(turned, c.body, owed) != null) return error.Blocked;
    // A one-sided face the pivot is in front of is not a way through for the rest of the capsule.
    if (w.controllerContactFrom(turned, pivot, c.body, owed) != null) return error.Blocked;
    if (!standsOn(w, c, owed)) {
        c.ground = ground(w, c, feet, .none);
        // Another face of a carrier still owes the carry, as in `moveWith`.
        if (c.ground) |g| if (!g.body.eql(owed)) {
            c.ground_serial = w.body(g.body).?.serial;
        };
    }
    w.place(c.body, poseAt(c, feet));
    stored.* = c;
    return true;
}

/// Whether what `c` stood on still carries it now that it has turned. The lower sphere has not
/// moved, so a ground that has not moved either, or owes a carry, need only be walkable still.
fn standsOn(w: *World, c: Character, owed: BodyHandle) bool {
    const g = c.ground orelse return false;
    if (g.surface_normal.dot(c.up) < @cos(c.config.max_slope)) return false;
    const b = w.body(g.body) orelse return false;
    return b.serial == c.ground_serial or !owed.isNone();
}

/// Whether the ground has moved, not merely been put elsewhere, since `c` was last carried by it.
fn owesCarry(w: *World, c: Character) bool {
    const g = c.ground orelse return false;
    const b = w.body(g.body) orelse return false;
    return b.serial != c.ground_serial and !std.meta.eql(b.motion.from, b.motion.to);
}

/// Whether a hit's face may be stood on, against `up`.
pub fn walkable(c: CharacterConfig, up: Vec3, hit: Hit) bool {
    return hit.surface_normal.dot(up) >= @cos(c.max_slope);
}
/// What a move does besides moving: carry first, push what it meets, ignore one more body.
pub const Options = struct {
    carry: bool = true,
    push: bool = true,
    /// A body every query of the move leaves out: the one moving this character (§7).
    ignore: BodyHandle = .none,
};
fn cast(w: *World, c: Character, feet: Vec3, by: Vec3, also: BodyHandle) ?Hit {
    return w.controllerCast(convex(c, feet), by, c.body, also, c.up, @cos(c.config.max_slope));
}
fn ground(w: *World, c: Character, feet: Vec3, also: BodyHandle) ?Ground {
    const h = groundCast(w, c, feet, c.up.scale(-2 * narrow.contact_skin), also) orelse return null;
    if (!walkable(c.config, c.up, h)) return null;
    return .{ .surface_normal = h.surface_normal, .body = h.body, .user = h.user, .triangle = h.triangle, .surface = h.surface };
}
fn groundCast(w: *World, c: Character, feet: Vec3, by: Vec3, also: BodyHandle) ?Hit {
    return w.controllerProbe(convex(c, feet), by, c.body, also, c.up, @cos(c.config.max_slope));
}

/// Where the carrier's last motion takes `feet` (§7): about the old origin by the motion's turn
/// about `up` alone, then by its translation. The turn is returned in radians.
fn carry(motion: Motion, up: Vec3, feet: Vec3) struct { feet: Vec3, yaw: f32 } {
    const turn = motion.to.rotation.mul(motion.from.rotation.conjugate());
    // The twist about up: the turn's vector part projected onto up, with its scalar part.
    var along = turn.x * up.x + turn.y * up.y + turn.z * up.z;
    var scalar = turn.w;
    if (scalar < 0) {
        along = -along;
        scalar = -scalar;
    }
    const norm = @sqrt(along * along + scalar * scalar);
    const twist: Quat = if (norm < 1e-6) .identity else .{ .x = up.x * along / norm, .y = up.y * along / norm, .z = up.z * along / norm, .w = scalar / norm };
    const yaw: f32 = if (norm < 1e-6) 0 else 2 * std.math.atan2(along, scalar);
    const moved = motion.from.position.add(twist.rotate(feet.sub(motion.from.position))).add(motion.to.position.sub(motion.from.position));
    return .{ .feet = moved, .yaw = yaw };
}

/// The character whose capsule is `body`, if one is.
pub fn characterOf(w: *World, body: BodyHandle) ?CharacterHandle {
    var it = w.characters.iterator();
    while (it.next()) |entry| if (entry.value.body.eql(body)) return entry.id;
    return null;
}

/// Pushes what `h` hit, if it is pushable (§8), by the horizontal part of `remaining` into it,
/// times its ratio. Horizontal is `up`'s, the pusher's; a pushed character then moves under its own
/// up, so its walls, steps and slopes are the ones it would meet itself. Returns what it pushed, or
/// null for something that is not pushable.
fn push(w: *World, pusher: BodyHandle, up: Vec3, h: Hit, remaining: Vec3) ?Pushed {
    const flat = horizontal(h.normal, up);
    if (flat.lengthSquared() < 1e-12) return null;
    const into = flat.normalize().scale(-1);
    const amount = horizontal(remaining, up).dot(into);
    if (amount <= 0) return null;
    if (characterOf(w, h.body)) |other| {
        const ratio = w.characters.get(other).?.config.push;
        if (ratio == 0) return null;
        const before = w.body(h.body).?.pose.position;
        _ = moveWith(w, other, into.scale(amount * ratio), &.{}, .{ .carry = false, .push = false, .ignore = pusher }) catch return null;
        return .{ .body = h.body, .distance = w.body(h.body).?.pose.position.sub(before).length() };
    }
    const b = w.body(h.body) orelse return null;
    if (b.push == 0 or b.kind != .kinematic) return null;
    const by = into.scale(amount * b.push);
    const fraction = if (w.pushCast(h.body, by, pusher)) |stop| stop.fraction else 1;
    const moved = by.scale(fraction);
    w.moveBodyAlone(h.body, b.pose.translated(moved));
    return .{ .body = h.body, .distance = moved.length() };
}
fn record(r: *CharacterMove, out: []Hit, h: Hit) void {
    if (r.hit_count < out.len) {
        out[r.hit_count] = h;
        r.hit_count += 1;
    }
    r.total_hits += 1;
}
/// `v` with its part along `up` taken out.
fn horizontal(v: Vec3, up: Vec3) Vec3 {
    return v.sub(up.scale(v.dot(up)));
}
fn project(v: Vec3, n: Vec3) Vec3 {
    return v.sub(n.scale(@min(0, v.dot(n))));
}

pub fn move(w: *World, gpa: Allocator, handle: CharacterHandle, displacement: Vec3, hits: []Hit) MoveCharacterError!?CharacterMove {
    _ = gpa; // All steady-state controller work is allocation-free.
    return moveWith(w, handle, displacement, hits, .{});
}

/// `move`, with what it does besides moving chosen (`Options`). A character pushed by a body or
/// by another character moves with no carry and no push of its own, ignoring what moves it: one
/// level deep (§8). Its carry is left for its own move.
pub fn moveWith(w: *World, handle: CharacterHandle, displacement: Vec3, hits: []Hit, options: Options) MoveCharacterError!?CharacterMove {
    const also = options.ignore;
    const stored = w.characters.get(handle) orelse return null;
    if (w.body(stored.body) == null) return null;
    const c = stored.*;
    const up = c.up;
    // f64 avoids overflow turning a finite, huge displacement or limit into infinity.
    const dx: f64 = displacement.x;
    const dy: f64 = displacement.y;
    const dz: f64 = displacement.z;
    const limit: f64 = c.config.max_move;
    if (!displacement.isFinite() or dx * dx + dy * dy + dz * dz > limit * limit) return error.InvalidMove;
    const original = feetOf(w, c);
    if (!validFeet(c, original.add(displacement))) return error.InvalidMove;
    w.counted(.move);
    var r: CharacterMove = .{ .feet = original };
    var iteration: u32 = 0;
    // The carry (§7): through the ground body's motion, if it has moved since this character
    // was last carried, swept and slid ignoring the carrier.
    if (options.carry) if (c.ground) |g| if (w.body(g.body)) |carrier| if (carrier.serial != stored.ground_serial) {
        const carried = carry(carrier.motion, up, r.feet);
        var remaining = carried.feet.sub(r.feet);
        var slides: u32 = 0;
        while (slides < max_slide_iterations and remaining.lengthSquared() > 1e-12) : (slides += 1) {
            const h = cast(w, c, r.feet, remaining, g.body) orelse {
                r.feet = r.feet.add(remaining);
                break;
            };
            r.feet = r.feet.add(remaining.scale(h.fraction));
            remaining = project(remaining.scale(1 - h.fraction), h.normal);
        }
        if (!validFeet(c, r.feet)) return error.InvalidMove;
        r.carried = r.feet.sub(original);
        r.carried_yaw = carried.yaw;
    };
    // A scan that finds nothing is the answer; only running out of iterations needs another.
    var clear = false;
    while (iteration < max_depenetration_iterations) : (iteration += 1) {
        const contact = w.controllerContact(convex(c, r.feet), c.body, also) orelse {
            clear = true;
            break;
        };
        r.feet = r.feet.add(contact.normal.scale(contact.depth + narrow.contact_skin));
        if (!validFeet(c, r.feet)) return error.InvalidMove;
        r.depenetrated = true;
    }
    // The ground under the final feet, kept when the snap check already asked for it.
    var probed: ??Ground = null;
    if (!clear and w.controllerContact(convex(c, r.feet), c.body, also) != null) {
        r.stuck = true;
    } else {
        const start = r.feet;
        var remaining = displacement;
        iteration = 0;
        var pushed_once: BodyHandle = .none;
        while (iteration < max_slide_iterations and remaining.lengthSquared() > 1e-12) : (iteration += 1) {
            const h = cast(w, c, r.feet, remaining, also) orelse {
                r.feet = r.feet.add(remaining);
                break;
            };
            record(&r, hits, h);
            // A pushable thing is pushed first, once a move, and the slide is cast again
            // against it where it now is (§8).
            if (options.push and !h.body.eql(pushed_once)) if (push(w, c.body, up, h, remaining.scale(1 - h.fraction))) |p| {
                pushed_once = h.body;
                r.pushed = p;
                r.feet = r.feet.add(remaining.scale(h.fraction));
                remaining = remaining.scale(1 - h.fraction);
                continue;
            };
            r.feet = r.feet.add(remaining.scale(h.fraction)); // Cast already includes skin.
            remaining = remaining.scale(1 - h.fraction);
            if (h.surface_normal.dot(up) < 0 and remaining.dot(up) > 0) {
                r.ceiling = true;
                remaining = horizontal(remaining, up);
            }
            // A contact whose own normal is walkable supports the feet, even where the face
            // it touches is a wall: the top edge of a drop, met from above. Its tiny horizontal
            // part is not a wall's direction, and treating it as one stops a walk off the edge.
            if (walkable(c.config, up, h) or h.normal.dot(up) >= @cos(c.config.max_slope)) {
                remaining = project(remaining, h.normal);
            } else {
                r.walls += 1;
                const flat = horizontal(h.normal, up).normalize();
                const lateral = project(horizontal(remaining, up), flat);
                const requested_y = remaining.dot(up);
                const vertical = if (requested_y < 0) project(up.scale(requested_y), h.normal) else up.scale(requested_y);
                remaining = lateral.add(vertical);
                // Along up it may fall less than asked, never more, and never rise past what was asked.
                const now_y = remaining.dot(up);
                remaining = remaining.add(up.scale(@min(now_y, @max(0, requested_y)) - now_y));
            }
        }
        // A jumping move neither steps nor snaps. Speculative step casts record hits only
        // when accepted; discarded candidates cannot affect observable movement reports.
        if (c.ground != null and displacement.dot(up) <= 0 and r.walls > 0 and c.config.step_height > 0 and horizontal(displacement, up).lengthSquared() > 0) {
            const rise = up.scale(c.config.step_height);
            const lifted = cast(w, c, start, rise, also);
            var candidate_feet = start.add(rise.scale(if (lifted) |h| h.fraction else 1));
            const forward = horizontal(displacement, up);
            const across = cast(w, c, candidate_feet, forward, also);
            candidate_feet = candidate_feet.add(forward.scale(if (across) |h| h.fraction else 1));
            const down = up.scale(-(candidate_feet.sub(start).dot(up) + c.config.snap_distance));
            if (groundCast(w, c, candidate_feet, down, also)) |landing| {
                candidate_feet = candidate_feet.add(down.scale(landing.fraction));
                const gain = candidate_feet.sub(start).dot(up);
                if (walkable(c.config, up, landing) and landing.point.sub(start).dot(up) <= c.config.step_height + narrow.cast_tolerance and
                    gain > 0 and gain <= c.config.step_height + narrow.cast_tolerance and
                    horizontal(candidate_feet.sub(start), up).dot(forward) > horizontal(r.feet.sub(start), up).dot(forward))
                {
                    r.feet = candidate_feet;
                    r.stepped = gain;
                    if (lifted) |h| record(&r, hits, h);
                    if (across) |h| record(&r, hits, h);
                    record(&r, hits, landing);
                }
            }
        }
        if (c.ground != null and displacement.dot(up) <= 0 and c.config.snap_distance > 0) {
            probed = ground(w, c, r.feet, also);
            if (probed.? == null) {
                const down = up.scale(-c.config.snap_distance);
                if (groundCast(w, c, r.feet, down, also)) |h| {
                    if (walkable(c.config, up, h)) {
                        r.feet = r.feet.add(down.scale(h.fraction));
                        r.snapped = true;
                        record(&r, hits, h);
                        probed = null; // The feet moved.
                    }
                }
            }
        }
    }
    if (!validFeet(c, r.feet)) return error.InvalidMove;
    r.ground = if (r.stuck) null else probed orelse ground(w, c, r.feet, also);
    r.grounded = r.ground != null;
    w.place(c.body, poseAt(c, r.feet));
    // A carry taken, or new ground, is up to date with its body's serial. A pushed character
    // that stays on its ground keeps the carry it is owed for its own move.
    if (r.ground) |g| {
        const same = if (c.ground) |old| old.body.eql(g.body) else false;
        if (options.carry or !same) stored.ground_serial = w.body(g.body).?.serial;
    }
    stored.ground = r.ground;
    return r;
}
