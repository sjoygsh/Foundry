//! A character's own up (`second3d.md` §4, ADR-0116, M50 Step 1). The game here is what a sample
//! would be: it turns the character toward the normal of the wall it walks into, a bounded angle a
//! tick, and turns its heading with it.
const std = @import("std");
const core = @import("core");
const p = @import("root.zig");
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const t = std.testing;
const gpa = t.allocator;

const config: p.CharacterConfig = .{ .radius = 0.3, .height = 1.8, .max_slope = std.math.pi / 4.0, .step_height = 0.35, .snap_distance = 0.3, .max_move = 10 };
const down = Vec3.init(0, -1, 0);
const skin = p.contact_skin;

fn box(w: *p.World, centre: Vec3, half: Vec3, kind: p.BodyKind) !p.BodyHandle {
    return w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = half } }, .pose = .at(centre), .kind = kind });
}

fn feetOf(w: *p.World, c: p.CharacterHandle) Vec3 {
    const held = w.character(c).?;
    return w.body(held.body).?.pose.position.sub(held.up.scale(held.config.height * 0.5));
}

fn step(w: *p.World, c: p.CharacterHandle, by: Vec3) !p.CharacterMove {
    return (try w.moveCharacter(gpa, c, by, &.{})).?;
}

/// The inside of a room, x and y from −4 to 4: a box a side, or one mesh of four quads.
fn room(w: *p.World, meshed: bool) !void {
    if (meshed) {
        const corners = [_]Vec3{
            .init(-4, -4, -4), .init(4, -4, -4), .init(4, 4, -4), .init(-4, 4, -4),
            .init(-4, -4, 4),  .init(4, -4, 4),  .init(4, 4, 4),  .init(-4, 4, 4),
        };
        var indices: [24]u32 = undefined;
        for (0..4) |i| {
            const a: u32 = @intCast(i);
            const b: u32 = (a + 1) % 4;
            indices[i * 6 ..][0..6].* = .{ a, a + 4, b + 4, a, b + 4, b };
        }
        _ = try w.addBody(gpa, .{ .shape = .{ .mesh = try w.addMesh(gpa, &corners, &indices) } });
        return;
    }
    _ = try box(w, .init(0, -4.5, 0), .init(5, 0.5, 4), .static);
    _ = try box(w, .init(0, 4.5, 0), .init(5, 0.5, 4), .static);
    _ = try box(w, .init(-4.5, 0, 0), .init(0.5, 5, 4), .static);
    _ = try box(w, .init(4.5, 0, 0), .init(0.5, 5, 4), .static);
}

/// A game that walks on what it walks into.
const Climber = struct {
    world: *p.World,
    character: p.CharacterHandle,
    heading: Vec3,
    target: Vec3 = .up,
    ticks: u32 = 0,
    airborne: u32 = 0,
    hash: u64 = 0xcbf29ce484222325,

    const turn_per_tick = std.math.pi / 30.0;

    fn tick(self: *Climber) !p.CharacterMove {
        const up = self.world.character(self.character).?.up;
        var hits: [8]p.Hit = undefined;
        const by = self.heading.scale(0.04).add(up.scale(-0.01));
        const m = (try self.world.moveCharacter(gpa, self.character, by, &hits)).?;
        try t.expect(!m.stuck);
        self.ticks += 1;
        if (!m.grounded) self.airborne += 1;
        for (hits[0..m.hit_count]) |h| {
            if (h.normal.dot(self.heading) < -0.9) self.target = h.surface_normal;
        }
        if (!up.eql(self.target)) {
            const angle = std.math.acos(std.math.clamp(up.dot(self.target), -1, 1));
            const turn = Quat.fromAxisAngle(up.cross(self.target).normalize(), @min(angle, turn_per_tick));
            const next = if (angle <= turn_per_tick) self.target else turn.rotate(up);
            try t.expect(try self.world.setCharacterUp(self.character, next));
            self.heading = turn.rotate(self.heading).normalize();
        }
        const held = self.world.character(self.character).?;
        const pose = self.world.body(held.body).?.pose;
        // The sphere it stands on never leaves the room's surface, in a corner or between them.
        const sphere = pose.position.sub(held.up.scale(config.height * 0.5 - config.radius));
        try t.expectApproxEqAbs(4 - config.radius, @max(@abs(sphere.x), @abs(sphere.y)), 2 * skin);
        self.hash = core.id.fnv1a64(std.mem.asBytes(&[_]u64{ self.hash, core.id.fnv1a64(std.mem.asBytes(&pose)) }));
        return m;
    }

    /// Walks until it stands along `up`, on the face that faces that way.
    fn until(self: *Climber, up: Vec3) !void {
        for (0..400) |_| {
            const m = try self.tick();
            const now = self.world.character(self.character).?.up;
            if (now.eql(self.target) and now.sub(up).length() < 1e-5) {
                const settled = try self.tick();
                try t.expect(settled.grounded and settled.ground.?.surface_normal.dot(up) > 0.999);
                // Its feet are on that face, a skin off it and no more.
                try t.expectApproxEqAbs(@as(f32, 4), -settled.feet.dot(up), 2 * skin);
                return;
            }
            _ = m;
        }
        return error.NeverArrived;
    }
};

/// Up the wall, over the ceiling, down the far wall and home, then all of it backwards.
fn roundTheRoom(meshed: bool) !u64 {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    try room(&w, meshed);
    const c = try w.addCharacter(gpa, config, .init(0, -4 + skin, 0), 0);
    try t.expect((try step(&w, c, .zero)).grounded);
    var game: Climber = .{ .world = &w, .character = c, .heading = .init(1, 0, 0) };
    const minus_x = Vec3.init(-1, 0, 0);
    const plus_x = Vec3.init(1, 0, 0);
    // From the floor up the wall and back.
    try game.until(minus_x);
    for (0..40) |_| _ = try game.tick();
    try t.expect(feetOf(&w, c).y > -2.5);
    game.heading = game.heading.scale(-1);
    try game.until(.up);
    try t.expect(game.heading.x < -0.999);
    // The other way round, by the ceiling, and back again.
    for ([_]Vec3{ plus_x, down, minus_x, .up }) |up| try game.until(up);
    game.heading = game.heading.scale(-1);
    for ([_]Vec3{ minus_x, down, plus_x, .up }) |up| try game.until(up);
    // A ground probe in a corner may meet the steep face first, as it may at +Y, so a few ticks of
    // a turn say it is on nothing. None is on a face, and none lets the sphere go.
    try t.expect(game.airborne * 20 < game.ticks);
    return game.hash;
}

test "character up: walks from a floor up a wall, under the ceiling, and back, twice the same" {
    for ([_]bool{ false, true }) |meshed| {
        const first = try roundTheRoom(meshed);
        try t.expectEqual(first, try roundTheRoom(meshed));
    }
}

test "character up: a turn pivots about the lower sphere, and asks for the ground at once" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    _ = try box(&w, .init(0, -0.5, 0), .init(5, 0.5, 5), .static);
    const wall = try box(&w, .init(1.5, 2, 0), .init(0.5, 3, 5), .static);
    const c = try w.addCharacter(gpa, config, .init(1 - config.radius - skin, skin, 0), 0);
    _ = try step(&w, c, .zero);
    const lower = feetOf(&w, c).add(.init(0, config.radius, 0));
    try t.expect(try w.setCharacterUp(c, .init(-1, 0, 0)));
    const held = w.character(c).?;
    try t.expect(feetOf(&w, c).add(held.up.scale(config.radius)).sub(lower).length() < 1e-6);
    try t.expect(held.ground.?.body.eql(wall));
    // The capsule stands along it: its axis is the body's own Y.
    try t.expect(w.body(held.body).?.pose.rotation.rotate(.up).sub(held.up).length() < 1e-6);
}

test "character up: the move right after a turn steps, and one right after a turn snaps" {
    // On a wall whose face is x = 0, standing along −X, with a ledge 0.25 out of it from y = 3 up.
    for ([_]bool{ true, false }) |stepping| {
        var w: p.World = .empty;
        defer w.deinit(gpa);
        _ = try box(&w, .init(0.5, 0, 0), .init(0.5, 10, 5), .static);
        _ = try box(&w, .init(-0.125, 5, 0), .init(0.125, 2, 5), .static);
        const minus_x = Vec3.init(-1, 0, 0);
        // Leaning by a little first, so that the turn to −X is a turn.
        const from: Vec3 = if (stepping) .init(-skin, 2.5, 0) else .init(-0.25 - skin, 3.5, 0);
        const c = try w.addCharacter(gpa, config, .init(-3, 0, 0), 0);
        try t.expect(try w.setCharacterUp(c, Quat.fromAxisAngle(.init(0, 0, 1), 0.1).rotate(minus_x)));
        try t.expect(try w.setCharacterFeet(gpa, c, from.add(.init(-0.01, 0, 0))));
        try t.expect(w.character(c).?.ground == null);
        // Teleporting forgot the ground, and only the turn has asked since.
        try t.expect(try w.setCharacterUp(c, minus_x));
        try t.expect(try w.setCharacterFeet(gpa, c, from));
        try t.expect(try w.setCharacterUp(c, Quat.fromAxisAngle(.init(0, 0, 1), if (stepping) 0.02 else -0.02).rotate(minus_x)));
        const m = try step(&w, c, .init(0, if (stepping) 0.6 else -1.2, 0));
        if (stepping) {
            try t.expect(m.stepped > 0.2 and m.feet.x < -0.24 and m.grounded);
        } else {
            try t.expect(m.snapped and m.feet.x > -0.05 and m.grounded);
        }
    }
}

/// Every byte a turn may write.
fn bytesOf(w: *p.World, c: p.CharacterHandle) [@sizeOf(p.Character) + @sizeOf(p.Body)]u8 {
    var out: [@sizeOf(p.Character) + @sizeOf(p.Body)]u8 = undefined;
    const held = w.character(c).?;
    @memcpy(out[0..@sizeOf(p.Character)], std.mem.asBytes(held));
    @memcpy(out[@sizeOf(p.Character)..], std.mem.asBytes(w.body(held.body).?));
    return out;
}

test "character up: a turn into something is blocked, and leaves every byte as it was" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    _ = try box(&w, .init(0, -0.5, 0), .init(5, 0.5, 5), .static);
    const post = try box(&w, .init(-1.2, 1, 0), .init(0.2, 1, 0.2), .static);
    const c = try w.addCharacter(gpa, config, .init(0, skin, 0), 0);
    try t.expect((try step(&w, c, .zero)).grounded);
    const before = bytesOf(&w, c);
    try t.expectError(error.Blocked, w.setCharacterUp(c, .init(-1, 0, 0)));
    // Straight down would stand it in the floor.
    try t.expectError(error.Blocked, w.setCharacterUp(c, down));
    try t.expectEqualSlices(u8, &before, &bytesOf(&w, c));
    // A bit left of the post there is room, and a post its mask does not see is no obstacle.
    try t.expect(try w.setCharacterUp(c, Vec3.init(-1, 0, 1).normalize()));
    try t.expect(try w.setCharacterUp(c, .up));
    try t.expect(w.setFilter(post, 2, 0));
    try t.expect(try w.setCharacterUp(c, .init(-1, 0, 0)));
}

test "character up: a one-sided wall is not turned through from its front" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    // A wall at x = 0.4 that faces −X, met from that side alone.
    const pts = [_]Vec3{ .init(0.4, -3, -3), .init(0.4, 3, -3), .init(0.4, 3, 3), .init(0.4, -3, 3) };
    const mesh = try w.addMeshWith(gpa, &pts, &.{ 0, 2, 1, 0, 3, 2 }, .{ .one_sided = &.{ true, true } });
    _ = try w.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
    const c = try w.addCharacter(gpa, config, .zero, 0);
    try t.expect((try step(&w, c, .init(1, 0, 0))).walls > 0);
    try t.expectError(error.Blocked, w.setCharacterUp(c, .init(1, 0, 0)));
    // From behind it is not there, for a turn as for a move, until the capsule's centre is through:
    // it would then be thrown out of the front.
    try t.expect(try w.setCharacterFeet(gpa, c, .init(0.8, 0, 0)));
    try t.expect(try w.setCharacterUp(c, .init(-0.6, 0.8, 0)));
    try t.expectError(error.Blocked, w.setCharacterUp(c, .init(-1, 0, 0)));
}

test "character up: what is not a direction is refused, and a stale handle is false" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    _ = try box(&w, .init(0, -0.5, 0), .init(5, 0.5, 5), .static);
    const c = try w.addCharacter(gpa, config, .init(0, skin, 0), 0);
    _ = try step(&w, c, .zero);
    const before = bytesOf(&w, c);
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for ([_]Vec3{ .zero, .init(0, 2, 0), .init(nan, 1, 0), .init(0, inf, 0), .init(0, -inf, 0), .init(std.math.floatMax(f32), 0, 0) }) |up| {
        try t.expectError(error.InvalidUp, w.setCharacterUp(c, up));
    }
    // Nor is one that turns the capsule out of the world.
    const edge = try w.addCharacter(gpa, config, .init(p.max_coordinate - 0.5, 3, 0), 0);
    try t.expectError(error.InvalidPose, w.setCharacterUp(edge, .init(1, 0, 0)));
    try t.expectEqualSlices(u8, &before, &bytesOf(&w, c));
    // Nearly unit is normalised, as the world's is.
    try t.expect(try w.setCharacterUp(c, .init(0.0001, 1.0001, 0)));
    try t.expectApproxEqAbs(@as(f32, 1), w.character(c).?.up.length(), 1e-6);
    try t.expect(w.removeCharacter(gpa, c));
    try t.expect(!try w.setCharacterUp(c, .up));
}

test "character up: the up it already has, however often it is given, moves nothing by any bit" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    const c = try w.addCharacter(gpa, config, .zero, 0);
    for (0..50) |i| {
        const f: f32 = @floatFromInt(i);
        const up = Vec3.init(@sin(f), @cos(f), 0.3 * f).normalize();
        try t.expect(try w.setCharacterFeet(gpa, c, .init(0.137 * f, 1.71 * f, -0.93 * f)));
        try t.expect(try w.setCharacterUp(c, up));
        const before = bytesOf(&w, c);
        try t.expect(try w.setCharacterUp(c, up));
        try t.expect(try w.setCharacterUp(c, w.character(c).?.up));
        try t.expectEqualSlices(u8, &before, &bytesOf(&w, c));
    }
}

test "character up: a new character stands along its world's, and the world's still waits for none" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    const minus_x = Vec3.init(-1, 0, 0);
    try w.setUp(minus_x);
    const c = try w.addCharacter(gpa, config, .zero, 0);
    try t.expectEqual(minus_x, w.character(c).?.up);
    try t.expect(try w.setCharacterUp(c, .up));
    try t.expectEqual(minus_x, w.up);
    try t.expectError(error.CharactersPresent, w.setUp(.up));
}

test "character up: a tilted rider is carried by a moving, turning body, about its own up" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    // A slab standing on edge. The rider stands on its −X face, along −X.
    const minus_x = Vec3.init(-1, 0, 0);
    const slab = try box(&w, .init(0.1, 0, 0), .init(0.1, 3, 3), .kinematic);
    const c = try w.addCharacter(gpa, config, .init(-3, 0, 0), 0);
    try t.expect(try w.setCharacterUp(c, minus_x));
    try t.expect(try w.setCharacterFeet(gpa, c, .init(-0.05, 2, 0)));
    for (0..8) |_| _ = try step(&w, c, .init(0.01, 0, 0));
    try t.expect(w.character(c).?.ground.?.body.eql(slab));
    var yaw: f32 = 0;
    const ticks = 60;
    for (1..ticks + 1) |i| {
        const f = @as(f32, @floatFromInt(i)) / ticks;
        // A quarter turn about −X, while it goes 1.5 m out along −X, faster than a snap reaches.
        const pose: p.Pose = .{ .position = .init(0.1 - 1.5 * f, 0, 0), .rotation = Quat.fromAxisAngle(minus_x, f * std.math.pi / 2.0) };
        _ = (try w.moveBody(gpa, slab, pose, &.{})).?;
        const m = try step(&w, c, .init(0.01, 0, 0));
        try t.expect(m.grounded and m.ground.?.body.eql(slab));
        yaw += m.carried_yaw;
    }
    try t.expectApproxEqAbs(@as(f32, std.math.pi / 2.0), yaw, 1e-3);
    // Counter-clockwise about −X takes +y to −z.
    const feet = feetOf(&w, c);
    try t.expectApproxEqAbs(@as(f32, -1.5), feet.x, 2 * skin);
    try t.expectApproxEqAbs(@as(f32, 0), feet.y, 1e-3);
    try t.expectApproxEqAbs(@as(f32, -2), feet.z, 1e-3);
}

test "character up: a turn between a lift's move and its rider's keeps the carry owed" {
    for ([_]f32{ 0.05, -0.05 }) |rise| {
        var w: p.World = .empty;
        defer w.deinit(gpa);
        const lift = try box(&w, .init(0, -0.5, 0), .init(3, 0.5, 3), .kinematic);
        const c = try w.addCharacter(gpa, config, .init(0, 0.01, 0), 0);
        for (0..4) |_| _ = try step(&w, c, .init(0, -0.01, 0));
        for (1..21) |i| {
            _ = (try w.moveBody(gpa, lift, w.body(lift).?.pose.translated(.init(0, rise, 0)), &.{})).?;
            const lean = 0.02 * @as(f32, @floatFromInt(i));
            try t.expect(try w.setCharacterUp(c, .init(@sin(lean), @cos(lean), 0)));
            const m = try step(&w, c, .zero);
            try t.expectApproxEqAbs(rise, m.carried.y, 1e-5);
            try t.expect(m.grounded);
        }
        // Standing where the lift was does not let it turn into the lift.
        _ = (try w.moveBody(gpa, lift, w.body(lift).?.pose.translated(.init(0, rise, 0)), &.{})).?;
        const before = bytesOf(&w, c);
        try t.expectError(error.Blocked, w.setCharacterUp(c, down));
        try t.expectEqualSlices(u8, &before, &bytesOf(&w, c));
    }
}

test "character up: a turn onto a wall that has moved before is owed none of it" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    _ = try box(&w, .init(0, -0.5, 0), .init(5, 0.5, 5), .static);
    const wall = try box(&w, .init(1.5, 2, 3), .init(0.5, 3, 5), .kinematic);
    const c = try w.addCharacter(gpa, config, .init(1 - config.radius - skin, skin, 0), 0);
    _ = try step(&w, c, .zero);
    // It slides past the character, which stands on the floor.
    _ = (try w.moveBody(gpa, wall, .at(.init(1.5, 2, 0)), &.{})).?;
    try t.expect(try w.setCharacterUp(c, .init(-1, 0, 0)));
    try t.expect(w.character(c).?.ground.?.body.eql(wall));
    try t.expectEqual(Vec3.zero, (try step(&w, c, .zero)).carried);
}

test "character up: a ground put elsewhere is not kept by a turn" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    const slab = try box(&w, .init(0, -0.5, 0), .init(5, 0.5, 5), .static);
    const c = try w.addCharacter(gpa, config, .init(0, skin, 0), 0);
    try t.expect((try step(&w, c, .zero)).grounded);
    try t.expect(try w.setPose(gpa, slab, .at(.init(0, -5, 0))));
    try t.expect(try w.setCharacterUp(c, .init(@sin(0.1), @cos(0.1), 0)));
    try t.expect(w.character(c).?.ground == null);
}

test "character up: a cast on a box's edge picks the face its own up can stand on" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    // The edge along y between a +X face and a +Z face, met 50 degrees round from +Z:
    // nearer the +X face, but within the 60 degrees this one walks on.
    _ = try box(&w, .init(-0.5, 0, -0.5), .init(0.5, 5, 0.5), .static);
    const round: f32 = 50.0 * std.math.pi / 180.0;
    const c = try w.addCharacter(gpa, config, .init(3, 0, 1), 0);
    try t.expect(try w.setCharacterUp(c, .init(0, 0, 1)));
    try t.expect(try w.setCharacterFeet(gpa, c, .init((config.radius + skin) * @sin(round), 0, 0.5)));
    const pose = w.body(w.character(c).?.body).?.pose;
    const capsule: p.shape.Convex = .{ .core = .{ .segment = 0.6 }, .radius = 0.3, .pose = pose };
    const h = w.characterCast(capsule, .init(0, 0, -1), w.character(c).?.body, @cos(std.math.pi / 3.0)).?;
    try t.expect(h.normal.x > h.normal.z);
    try t.expect(h.surface_normal.z > 0.99);
}

test "character up: a climber pushes a crate up its wall" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    _ = try box(&w, .init(0.5, 0, 0), .init(0.5, 10, 5), .static);
    const crate = try box(&w, .init(-0.51, 2, 0), .init(0.5, 0.5, 0.5), .kinematic);
    try t.expect(try w.setPush(crate, 1));
    const c = try w.addCharacter(gpa, config, .init(-3, 0, 0), 0);
    try t.expect(try w.setCharacterUp(c, .init(-1, 0, 0)));
    try t.expect(try w.setCharacterFeet(gpa, c, .init(-skin, 1, 0)));
    _ = try step(&w, c, .zero);
    for (0..10) |_| _ = try step(&w, c, .init(0.003, 0.1, 0));
    // Up is a way along the ground to one who stands along −X, so it is a way to push.
    try t.expectApproxEqAbs(@as(f32, 2.8), w.body(crate).?.pose.position.y, 2 * skin);
    try t.expectApproxEqAbs(@as(f32, 2), feetOf(&w, c).y, 2 * skin);
}

test "character up: turning onto another face of a moving crate keeps the carry owed" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    // On the crate's edge at the origin, 40 degrees round from its top toward its +X side.
    const crate = try box(&w, .init(-0.5, -0.5, 0), .init(0.5, 0.5, 2), .kinematic);
    const round: f32 = 40.0 * std.math.pi / 180.0;
    const sphere = Vec3.init(@sin(round), @cos(round), 0).scale(config.radius + skin);
    const c = try w.addCharacter(gpa, config, sphere.sub(.init(0, config.radius, 0)), 0);
    try t.expect((try step(&w, c, .zero)).ground.?.surface_normal.y > 0.99);
    _ = (try w.moveBody(gpa, crate, w.body(crate).?.pose.translated(.init(0, 0, 0.05)), &.{})).?;
    // Sixty degrees over, its side can be stood on and its top cannot.
    try t.expect(try w.setCharacterUp(c, .init(@sin(std.math.pi / 3.0), @cos(std.math.pi / 3.0), 0)));
    try t.expect(w.character(c).?.ground.?.surface_normal.x > 0.99);
    try t.expectApproxEqAbs(@as(f32, 0.05), (try step(&w, c, .zero)).carried.z, 1e-5);
}

test "character up: two characters disagree about up, and one pushes the other under its own" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    // A floor, and a wall whose face is x = 2. One stands on each.
    _ = try box(&w, .init(0, -0.5, 0), .init(5, 0.5, 5), .static);
    const wall = try box(&w, .init(2.5, 5, 0), .init(0.5, 5, 5), .static);
    var shoved = config;
    shoved.push = 1;
    const walker = try w.addCharacter(gpa, config, .init(0.5, skin, -0.7), 0);
    const clinger = try w.addCharacter(gpa, shoved, .init(0, 3, 0), 1);
    try t.expect(try w.setCharacterUp(clinger, .init(-1, 0, 0)));
    try t.expect(try w.setCharacterFeet(gpa, clinger, .init(2 - skin, 1.2, 0)));
    try t.expect((try step(&w, clinger, .init(0.005, 0, 0))).ground.?.body.eql(wall));
    try t.expect((try step(&w, walker, .zero)).grounded);
    const before = feetOf(&w, clinger);
    var pushed: u32 = 0;
    for (0..20) |_| {
        const m = try step(&w, walker, .init(0, -0.003, 0.05));
        try t.expect(m.grounded);
        if (m.pushed) |what| {
            try t.expect(what.body.eql(w.character(clinger).?.body));
            pushed += 1;
        }
        // The pushed one still stands on the wall: pushed under the walker's up it would have
        // no ground there, and fall from it at its next move.
        try t.expect(w.character(clinger).?.ground.?.body.eql(wall));
    }
    try t.expect(pushed > 5);
    const after = feetOf(&w, clinger);
    try t.expect(after.z - before.z > 0.3);
    try t.expectApproxEqAbs(before.x, after.x, 1e-3);
    try t.expectEqual(Vec3.up, w.character(walker).?.up);
    try t.expectEqual(Vec3.init(-1, 0, 0), w.character(clinger).?.up);
}
