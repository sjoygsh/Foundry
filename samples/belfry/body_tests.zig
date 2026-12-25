//! The keeper's body on geometry made here (`docs/design/second3d.md` §16, Step 8), since the
//! level is content: each verb, each refusal, and the tour that does every verb.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const state = @import("state.zig");
const body = @import("body.zig");
const climb = @import("climb.zig");
const records = @import("body_records.zig");
const tour_mod = @import("tour.zig");
const Intent = @import("intent.zig").Intent;
const Events = @import("events.zig").Events;
const Kind = @import("events.zig").Event.Kind;
const Vec2 = core.math.Vec2;
const Vec3 = core.math.Vec3;
const Mode = state.Mode;
const t = std.testing;
const gpa = t.allocator;
pub const dt: f32 = 1.0 / 60.0;

const rules_text =
    \\belfry:rules belfry:rules.main {
    \\    spawn { x 0.0 y 0.0 z 0.0 }
    \\    radius 0.3  height 1.75
    \\    max_slope 0.7854  step_height 0.35  snap_distance 0.3
    \\    walk_speed 2.2  run_speed 4.6  carry_speed 1.4
    \\    gravity 14.0  jump_speed 4.6
    \\    accelerate 24.0  air_accelerate 6.0
    \\    turn_rate 10.0  up_rate 3.0
    \\    climb_speed 1.6  shimmy_speed 1.0  pull_up_seconds 0.7
    \\    ledge_reach 0.4  push_speed 1.1
    \\    reach 0.9  ring_seconds 2.0
    \\    head_height 1.6
    \\    collision []
    \\}
;
const others_text =
    \\belfry:surface belfry:surface.wet { grip 0.05 }
    \\belfry:surface belfry:surface.weed { speed 0.5 }
    \\belfry:surface belfry:surface.mussels { holds true }
    \\belfry:ladder belfry:ladder.test {
    \\    foot { x -10.0 y 0.0 z 0.0 }
    \\    height 4.0
    \\    facing 1.5707964
    \\}
    \\belfry:camera belfry:camera.main {
    \\    pivot_height 1.4  distance 3.4  shoulder 0.35  radius 0.2  nearest 0.6
    \\    lengthen_half_life 0.25  follow_half_life 0.05
    \\    pitch_min -1.2  pitch_max 0.9  fov 1.05
    \\}
;

/// One source under the sample's own schemas, compiled as a package and read back.
pub const Content = struct {
    schemas: data.Registry,
    store: data.Store,
    bytes: std.ArrayList(u8) = .empty,

    pub fn init(source: []const u8) !Content {
        var self: Content = .{ .schemas = .init(gpa, .default), .store = .init(gpa, .default) };
        errdefer self.deinit();
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        var package: data.Package = try .init(gpa, "belfry:content", 1, .default);
        defer package.deinit(gpa);
        for ([_][]const u8{ @embedFile("content/schemas.fdt"), source }) |text| {
            var document = try data.parser.parse(gpa, "test.fdt", text, .{ .namespace = "belfry" }, &diags);
            defer document.deinit(gpa);
            try package.addDocument(gpa, &document, &self.schemas, &diags);
        }
        try data.fpk.write(gpa, &package, &self.schemas, &self.bytes);
        _ = try self.store.add(gpa, "test", self.bytes.items, &self.schemas, &diags);
        return self;
    }
    pub fn deinit(self: *Content) void {
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        self.bytes.deinit(gpa);
    }
};

/// Everything the tour goes past, all of it to the one floor at y 0.
pub const Place = struct {
    world: physics.World = .empty,
    body: body.Body,
    keeper: state.Keeper,
    events: Events = .{},
    block: physics.BodyHandle = .none,
    lift: physics.BodyHandle = .none,
    height: f32 = 0,
    /// Metres a second the lift goes.
    drive: f32 = 0,
    can_ring: bool = true,

    const rope: Vec3 = .init(0, 2, -8);
    const block_at: Vec3 = .init(6, 0.505, 14);
    const lift_at: Vec3 = .init(-6, 0.06, 14);

    pub fn init(self: *Place, read: records.Records) !void {
        self.* = .{ .body = .init(gpa), .keeper = undefined };
        errdefer self.deinit();
        self.body.use(&self.world, read);
        self.keeper = self.body.spawned().?;
        _ = try self.box(.init(0, -0.5, 0), .init(40, 0.5, 40), "");
        // A platform the ladder goes up, and one with an edge to hang from.
        _ = try self.box(.init(-12, 2, 0), .init(2, 2, 2), "");
        _ = try self.box(.init(12, 1.1, 0), .init(2, 1.1, 4), "");
        // Ground of two kinds, a hair above the floor.
        _ = try self.box(.init(0, 0, 8), .init(3, 0.02, 2), "belfry:surface.wet");
        _ = try self.box(.init(0, 0, 20), .init(3, 0.02, 2), "belfry:surface.weed");
        // What stops the block.
        _ = try self.box(.init(11, 1, 14), .init(0.5, 1, 2), "");
        try self.curve();
        self.block = try self.world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(0.5, 0.5, 0.5) } }, .pose = .at(block_at), .kind = .kinematic, .push = 1 });
        self.lift = try self.world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(1, 0.05, 1) } }, .pose = .at(lift_at), .kind = .kinematic });
        try self.body.rebuild(&self.world, &self.keeper);
    }
    pub fn deinit(self: *Place) void {
        self.body.deinit(&self.world);
        self.world.deinit(gpa);
    }
    fn box(self: *Place, centre: Vec3, half: Vec3, surface: []const u8) !physics.BodyHandle {
        return self.world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = half } }, .pose = .at(centre), .surface = if (surface.len == 0) .none else .fromString(surface) });
    }

    /// The buttress: a wall of radius 5 that starts flat at (-5, 0), is upright at (-10, 5), goes
    /// on to y 8, and bends over a radius of 1 onto a balcony at y 9. All mussels but the balcony.
    fn curve(self: *Place) !void {
        var profile: [40]Vec2 = undefined;
        var n: usize = 0;
        for (0..17) |i| {
            const sc = core.math.trig.sinCos(std.math.pi / 2.0 * @as(f64, @floatFromInt(i)) / 16.0);
            profile[n] = .init(@floatCast(-5 - 5 * sc[0]), @floatCast(5 - 5 * sc[1]));
            n += 1;
        }
        for (0..9) |i| {
            const sc = core.math.trig.sinCos(std.math.pi / 2.0 * @as(f64, @floatFromInt(i)) / 8.0);
            profile[n] = .init(@floatCast(-11 + sc[1]), @floatCast(8 + sc[0]));
            n += 1;
        }
        profile[n] = .init(-16, 9);
        n += 1;
        var positions: [80]Vec3 = undefined;
        var indices: [240]u32 = undefined;
        var surfaces: [80]u16 = undefined;
        for (profile[0..n], 0..) |p, i| {
            positions[2 * i] = .init(p.x, p.y, -24);
            positions[2 * i + 1] = .init(p.x, p.y, -16);
        }
        for (0..n - 1) |i| {
            const a: u32 = @intCast(2 * i);
            indices[6 * i ..][0..6].* = .{ a, a + 1, a + 3, a, a + 3, a + 2 };
            @memset(surfaces[2 * i ..][0..2], if (i == n - 2) physics.mesh.no_surface else 0);
        }
        const mesh = try self.world.addMeshWith(gpa, positions[0 .. 2 * n], indices[0 .. 6 * (n - 1)], .{
            .surfaces = &.{.fromString("belfry:surface.mussels")},
            .triangle_surfaces = surfaces[0 .. 2 * (n - 1)],
        });
        _ = try self.world.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
    }

    pub fn tick(self: *Place, intent: Intent) !void {
        self.events.clear();
        // The lift goes first, as the game's will, so the keeper owes it nothing after a tick.
        if (self.drive != 0) {
            self.height = std.math.clamp(self.height + self.drive * dt, 0, 3);
            _ = try self.world.moveBody(gpa, self.lift, .at(lift_at.add(.init(0, self.height, 0))), &.{});
        }
        const near = self.keeper.feet.sub(.init(rope.x, 0, rope.z)).length() < 1;
        try self.body.step(&self.world, &self.keeper, .{ .block = self.block, .rope = if (near) rope else null, .can_ring = self.can_ring }, intent, &self.events, dt);
        try t.expectEqual(@as(u32, 0), self.events.dropped);
        try t.expect(self.keeper.feet.isFinite());
    }
    pub fn run(self: *Place, ticks: usize, intent: Intent) !void {
        for (0..ticks) |_| try self.tick(intent);
    }
    /// The keeper put somewhere, looking along `yaw`, and settled on the ground.
    pub fn put(self: *Place, feet: Vec3, yaw: f32) !void {
        self.keeper = .{ .feet = feet, .yaw = climb.wrap(yaw), .look_yaw = climb.wrap(yaw) };
        try self.body.rebuild(&self.world, &self.keeper);
        try self.run(4, .{});
    }
    pub fn mode(self: *const Place) Mode {
        return @enumFromInt(self.keeper.mode);
    }
    fn heard(self: *const Place, kind: Kind) bool {
        for (self.events.slice()) |e| if (e.kind == kind) return true;
        return false;
    }
    pub fn until(self: *Place, ticks: usize, intent: Intent, want: Mode) !void {
        for (0..ticks) |_| {
            try self.tick(intent);
            if (self.mode() == want) return;
        }
        return error.NeverHappened;
    }

    /// Everything the next tick reads: the component's every field, and what else moves.
    pub fn hash(self: *Place) u64 {
        var h: std.hash.Fnv1a_64 = .init();
        tour_mod.hashKeeper(&h, &self.keeper);
        for ([_]physics.BodyHandle{ self.block, self.lift }) |b| h.update(std.mem.asBytes(&self.world.body(b).?.pose));
        h.update(std.mem.asBytes(&self.height));
        return h.final();
    }
    pub fn hidden(self: *Place) u64 {
        return tour_mod.hiddenOf(&self.world, self.body.character());
    }
    pub fn rebuild(self: *Place) !void {
        try self.body.rebuild(&self.world, &self.keeper);
    }
    /// What a save brings: the component, and every body where it was.
    pub fn copy(self: *Place, from: *Place) !void {
        self.keeper = from.keeper;
        self.height = from.height;
        _ = try self.world.setPose(gpa, self.block, from.world.body(from.block).?.pose);
        _ = try self.world.setPose(gpa, self.lift, from.world.body(from.lift).?.pose);
    }
};

pub fn testRecords() !records.Records {
    var content: Content = try .init(rules_text ++ "\n" ++ others_text);
    defer content.deinit();
    return .read(&content.store, dt);
}

fn place(self: *Place) !void {
    try self.init(try testRecords());
}

const ahead: Intent = .{ .move = .init(0, 1) };
const back: Intent = .{ .move = .init(0, -1) };
const west = std.math.pi / 2.0; // Toward -X.
const east = -std.math.pi / 2.0;
const south = std.math.pi;

fn with(base: Intent, change: anytype) Intent {
    var out = base;
    inline for (@typeInfo(@TypeOf(change)).@"struct".fields) |f| @field(out, f.name) = @field(change, f.name);
    return out;
}

// -- records ---------------------------------------------------------------------------

test "belfry: the body's records are read whole, and a wrong one is refused" {
    const read = try testRecords();
    try t.expectEqual(@as(f32, 4.6), read.rules.?.run_speed);
    try t.expectEqual(@as(f32, 0.75), read.rules.?.stride);
    try t.expectEqual(@as(usize, 3), read.surface_count);
    // By ascending content ID, whatever order they were written in.
    for (read.surfaces[0..2], read.surfaces[1..3]) |a, b| try t.expect(a.id.hash < b.id.hash);
    try t.expect(read.surface(.fromString("belfry:surface.mussels")).holds);
    try t.expectEqual(@as(f32, 1), read.surface(.fromString("belfry:surface.unknown")).speed);
    try t.expectEqual(@as(f32, 0.35), read.ladder(.fromString("belfry:ladder.test")).?.standoff);
    try t.expectEqual(@as(f32, 3.4), read.camera.?.distance);

    const bad = [_][2][]const u8{
        .{ "walk_speed 2.2", "walk_speed -1.0" }, .{ "height 1.75", "height 0.5" }, .{ "gravity 14.0", "gravity 0.0" },
        .{ "up_rate 3.0", "up_rate 900.0" },      .{ "x 0.0 y", "x 90000.0 y" },
    };
    for (bad) |change| {
        const text = try std.mem.replaceOwned(u8, gpa, rules_text, change[0], change[1]);
        defer gpa.free(text);
        try t.expect(!std.mem.eql(u8, text, rules_text));
        var content: Content = try .init(text);
        defer content.deinit();
        const got = records.Records.read(&content.store, dt);
        try t.expect(got.rules == null);
        // A body without rules stands still, and nothing fails.
        var p: Place = .{ .body = .init(gpa), .keeper = .{} };
        defer p.deinit();
        p.body.use(&p.world, got);
        try p.body.step(&p.world, &p.keeper, .{}, ahead, &p.events, dt);
        try t.expectEqualDeep(state.Keeper{}, p.keeper);
    }
    for ([_][2][]const u8{ .{ "nearest 0.6", "nearest 9.0" }, .{ "pitch_min -1.2", "pitch_min 1.0" }, .{ "height 4.0", "height 0.0" }, .{ "grip 0.05", "grip -1.0" } }, 0..) |change, i| {
        const text = try std.mem.replaceOwned(u8, gpa, others_text, change[0], change[1]);
        defer gpa.free(text);
        var content: Content = try .init(text);
        defer content.deinit();
        const got = records.Records.read(&content.store, dt);
        try t.expectEqual(i < 2, got.camera == null);
        try t.expectEqual(@as(usize, if (i == 2) 0 else 1), got.ladder_count);
        try t.expectEqual(@as(usize, if (i == 3) 2 else 3), got.surface_count);
    }
}

test "belfry: the package's own camera is usable" {
    const source = @embedFile("content/camera.fdt");
    var content: Content = try .init(source);
    defer content.deinit();
    try t.expect(records.Records.read(&content.store, dt).camera != null);
}

// -- walking ---------------------------------------------------------------------------

test "belfry: walking, running, carrying and jumping go at their records' speeds" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(0, 0.005, 0), 0);
    try p.run(60, ahead);
    try t.expectApproxEqAbs(@as(f32, 2.2), p.keeper.velocity.length(), 1e-3);
    try t.expect(p.keeper.feet.z < -1.5 and p.keeper.grounded);
    try p.put(.init(0, 0.005, 4), 0);
    var steps: u32 = 0;
    for (0..60) |_| {
        try p.tick(with(ahead, .{ .run = true }));
        if (p.heard(.step)) steps += 1;
    }
    try t.expectApproxEqAbs(@as(f32, 4.6), p.keeper.velocity.length(), 1e-3);
    try t.expect(steps >= 4 and steps <= 6);

    // The stick steers from the look, and the body turns to face the way it goes.
    try p.put(.init(0, 0.005, 0), 0);
    try p.tick(.{ .look_yaw = west });
    try p.run(40, ahead);
    try t.expect(p.keeper.feet.x < -1 and @abs(p.keeper.feet.z) < 0.01);
    try t.expectApproxEqAbs(@as(f32, west), p.keeper.yaw, 1e-3);

    // A jump, no second one in the air, some steering, and a landing.
    try p.put(.init(0, 0.005, 0), 0);
    try p.tick(.{ .jump = true });
    try t.expect(p.heard(.jump) and !p.keeper.grounded);
    var highest: f32 = 0;
    var landed = false;
    for (0..60) |_| {
        const before = p.keeper.velocity.y;
        try p.tick(with(ahead, .{ .jump = true }));
        if (landed) break;
        try t.expect(p.keeper.velocity.y <= before or p.keeper.grounded);
        highest = @max(highest, p.keeper.feet.y);
        if (p.heard(.land)) landed = true;
    }
    try t.expect(landed and highest > 0.6 and highest < 0.8);

    // With a weight: a slow walk, no run, no jump.
    try p.put(.init(0, 0.005, 0), 0);
    p.keeper.carrying = 1;
    try p.run(30, with(ahead, .{ .run = true, .jump = true }));
    try t.expectApproxEqAbs(@as(f32, 1.4), p.keeper.velocity.length(), 1e-3);
    try t.expect(p.keeper.grounded);
}

test "belfry: a surface's speed and grip change the walk, a tick behind" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(0, 0.03, 20.5), 0);
    try t.expect(p.keeper.surface.eql(.fromString("belfry:surface.weed")));
    try p.run(30, ahead);
    try t.expectApproxEqAbs(@as(f32, 1.1), p.keeper.velocity.length(), 1e-3);
    // Wet stone: slow to start, and it slides on when the stick is let go.
    try p.put(.init(0, 0.03, 9.8), 0);
    try p.run(30, ahead);
    const slow = p.keeper.velocity.length();
    try t.expect(slow > 0.4 and slow < 0.8);
    const from = p.keeper.feet.z;
    try p.run(15, .{});
    try t.expect(from - p.keeper.feet.z > 0.05);
    // Dry floor stops the same walk at once.
    try p.put(.init(0, 0.005, 0), 0);
    try p.run(30, ahead);
    try p.run(8, .{});
    try t.expectEqual(@as(f32, 0), p.keeper.velocity.length());
}

test "belfry: a wall takes the speed that went into it" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    // The ledge's front, from the side the stick is not held strongly enough to climb.
    try p.put(.init(9, 0.005, 0), east);
    try p.run(60, with(ahead, .{ .run = true }));
    try t.expect(p.keeper.velocity.length() < 0.05 and p.keeper.grounded);
    try t.expectApproxEqAbs(@as(f32, 9.7), p.keeper.feet.x, 0.02);
}

test "belfry: a lift carries the keeper, who can jump from it" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(Place.lift_at.add(.init(0, 0.06, 0)), 0);
    p.drive = 1;
    for (0..180) |_| {
        try p.tick(.{});
        try t.expect(p.keeper.grounded);
        try t.expectApproxEqAbs(p.height + 0.115, p.keeper.feet.y, 0.01);
    }
    p.drive = -1;
    try p.run(60, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.y < 2.2);
    try p.tick(.{ .jump = true });
    try t.expect(!p.keeper.grounded and p.keeper.velocity.y > 4);
}

// -- the curved wall -------------------------------------------------------------------

/// Up the curved wall from the floor onto the balcony, by the stick held ahead alone.
fn upTheWall(p: *Place) !f32 {
    var most: f32 = 0;
    for (0..1200) |_| {
        const before = p.keeper.up;
        try p.tick(ahead);
        // Never faster than the record says.
        const turn = std.math.acos(std.math.clamp(before.dot(p.keeper.up), -1, 1));
        try t.expect(turn <= 3.0 * dt + 1e-3);
        most = @max(most, p.keeper.up.x);
        if (p.keeper.feet.y > 8.9 and p.keeper.feet.x < -12.5 and p.keeper.up.eql(.up)) return most;
    }
    return error.NeverArrived;
}

test "belfry: the keeper walks up a holding wall, over its top and is upright again" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(-3, 0.005, -20), west);
    try t.expect(try upTheWall(&p) > 0.999);
    try t.expect(p.keeper.grounded and @abs(p.keeper.feet.z + 20) < 0.05);
}

test "belfry: a wall that does not hold is not walked up, and one jumped from is left upright" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    // The same wall with its surface no longer holding.
    var bare = p.body.records;
    for (bare.surfaces[0..bare.surface_count]) |*s| s.holds = false;
    p.body.use(&p.world, bare);
    try p.put(.init(-3, 0.005, -20), west);
    try p.run(400, ahead);
    try t.expect(p.keeper.up.eql(.up) and p.keeper.feet.y < 2.5);

    p.body.use(&p.world, try testRecords());
    try p.put(.init(-3, 0.005, -20), west);
    for (0..600) |_| {
        try p.tick(ahead);
        if (p.keeper.feet.y > 6) break;
    }
    try t.expect(p.keeper.up.x > 0.99);
    // Sideways along it, and still held when the stick rests.
    const z = p.keeper.feet.z;
    try p.run(30, .{ .move = .init(1, 0) });
    try t.expect(p.keeper.feet.z < z - 0.5 and p.keeper.feet.y > 5.9);
    try p.run(10, .{});
    const rest = p.keeper.feet;
    try p.run(60, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.sub(rest).length() < 0.05);
    // A jump off it falls along the world's down, and lands standing.
    try p.tick(.{ .jump = true });
    for (0..200) |_| {
        try p.tick(.{});
        if (p.keeper.grounded and p.keeper.up.eql(.up)) break;
    }
    try t.expect(p.keeper.grounded and p.keeper.up.eql(.up) and p.keeper.feet.y < 1.5);
}

test "belfry: an up that is blocked changes nothing until there is room" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    // A holding slope of half a radian, and a post just where the head would lean.
    const lean: core.math.Quat = .fromAxisAngle(.init(0, 0, 1), -0.5);
    const normal = lean.rotate(.up);
    const middle: Vec3 = .init(20, 3, 20);
    _ = try p.world.addBody(gpa, .{
        .shape = .{ .box = .{ .half_extents = .init(2, 0.5, 2) } },
        .pose = .{ .position = middle, .rotation = lean },
        .surface = .fromString("belfry:surface.mussels"),
    });
    const feet = middle.add(normal.scale(0.5)).add(.init(0, 0.06, 0));
    const post = try p.box(feet.add(.init(0.42, 1.4, 0)), .init(0.1, 0.05, 0.5), "");
    p.keeper = .{ .feet = feet };
    try p.body.rebuild(&p.world, &p.keeper);
    try p.run(30, .{});
    try t.expect(p.keeper.grounded and p.keeper.surface.eql(.fromString("belfry:surface.mussels")));
    const stopped = p.keeper.up;
    try t.expect(stopped.sub(normal).length() > 0.2);
    try p.run(20, .{});
    try t.expectEqualDeep(stopped, p.keeper.up);
    try t.expectEqualDeep(stopped, p.world.character(p.body.character()).?.up);
    _ = p.world.removeBody(gpa, post);
    try p.run(30, .{});
    try t.expect(p.keeper.up.sub(normal).length() < 1e-4);
}

// -- ladders ---------------------------------------------------------------------------

test "belfry: a ladder is walked into, climbed, stepped off at its top and climbed down" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(-8, 0.005, 0), west);
    try p.until(120, ahead, .ladder);
    try t.expect(p.keeper.hold.eql(.fromString("belfry:ladder.test")));
    var rungs: u32 = 0;
    for (0..60) |_| {
        try p.tick(ahead);
        if (p.heard(.rung)) rungs += 1;
    }
    try t.expect(rungs >= 4 and rungs <= 6);
    // The stick at rest holds on.
    const along = p.keeper.along;
    try p.run(30, .{});
    try t.expectEqual(along, p.keeper.along);
    try t.expect(p.mode() == .ladder);
    try p.until(200, ahead, .pull_up);
    try p.until(60, ahead, .free);
    try p.run(10, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.y > 3.99 and p.keeper.feet.x < -10.2);
    // From the top it is taken with use alone, and left at the foot by climbing down.
    try p.run(3, back);
    try t.expect(p.mode() == .free);
    try p.tick(.{ .use = true });
    try t.expect(p.mode() == .ladder);
    try p.run(60, .{});
    try t.expectApproxEqAbs(@as(f32, 4), p.keeper.along, 0.02);
    try p.until(300, back, .free);
    try t.expect(p.keeper.grounded and p.keeper.feet.y < 0.05);
}

test "belfry: a ladder is not walked into from its top, nor left through what stands at its edge" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    const all = p.body.records.ladders[0..p.body.records.ladder_count];
    const rules = p.body.records.rules.?;
    const line = climb.ladderLine(all[0]);
    const facing = climb.heading(all[0].facing);
    try t.expect(climb.ladderWalkedInto(all, rules, line.add(.init(0, 2, 0)), facing) != null);
    try t.expect(climb.ladderWalkedInto(all, rules, line.add(.init(0, 3.9, 0)), facing) == null);
    // The floor beyond a thin fence is there and is clear, and there is no way to it.
    const top = climb.ladderTop(&p.world, .none, rules, all[0]).?;
    try t.expect(top.normal.dot(facing) < -0.99);
    const fence = try p.box(.init(-10.05, 5, 0), .init(0.02, 1, 2), "");
    try t.expect(climb.ladderTop(&p.world, .none, rules, all[0]) == null);
    try p.put(.init(-9.4, 0.005, 0), west);
    try p.tick(.{ .use = true });
    try p.run(300, ahead);
    try t.expect(p.mode() == .ladder);
    try t.expectApproxEqAbs(@as(f32, 4), p.keeper.along, 0.02);
    _ = p.world.removeBody(gpa, fence);
    try p.run(2, ahead);
    try t.expect(p.mode() == .pull_up);
}

test "belfry: a ladder is dropped from, jumped from, and refused with a weight or from behind" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(-9.4, 0.005, 0), west);
    try p.tick(.{ .use = true });
    try p.run(90, ahead);
    try t.expect(p.keeper.feet.y > 1.5);
    try p.tick(with(ahead, .{ .drop = true }));
    try t.expect(p.mode() == .free and p.heard(.let_go));
    // A stick still held ahead does not take hold again on the way down.
    while (!p.keeper.grounded) {
        try p.tick(ahead);
        try t.expect(p.mode() != .ladder or p.keeper.feet.y < 0.05);
    }
    try p.put(.init(-9.4, 0.005, 0), west);
    try p.tick(.{ .use = true });
    try p.run(90, ahead);
    try p.tick(.{ .jump = true });
    try t.expect(p.mode() == .free and p.keeper.velocity.x > 2);
    try p.run(60, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.x > -9.0);

    // Walked past it is not taken, nor with the back to it, nor with a weight, nor out of reach.
    try p.put(.init(-9.6, 0.005, 1), 0);
    try p.run(50, ahead);
    try t.expect(p.mode() == .free and p.keeper.feet.z < 0);
    try p.put(.init(-9.6, 0.005, 0), west);
    try p.run(10, back);
    try t.expect(p.mode() == .free);
    try p.put(.init(-9, 0.005, 0), west);
    p.keeper.carrying = 2;
    for (0..60) |_| {
        try p.tick(with(ahead, .{ .use = true }));
        try t.expect(p.mode() == .free and p.keeper.feet.y < 0.05 and !p.heard(.grab));
    }
    // Nor beside it, walking at the same wall.
    try p.put(.init(-9, 0.005, 0.6), west);
    try p.run(60, ahead);
    try t.expect(p.mode() == .free and p.keeper.feet.y < 0.05);
    try p.put(.init(-8, 0.005, 0), west);
    try p.tick(.{ .use = true });
    try t.expect(p.mode() == .free);
}

// -- ledges ----------------------------------------------------------------------------

/// From the floor under the ledge, hanging from it.
fn hangThere(p: *Place, z: f32) !void {
    try p.put(.init(9.5, 0.005, z), east);
    try p.tick(with(ahead, .{ .jump = true }));
    try p.until(40, ahead, .hang);
    try p.run(20, .{});
}

test "belfry: a ledge is jumped to, hung from, gone along and pulled up on" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try hangThere(&p, 0);
    try t.expect(p.mode() == .hang);
    try t.expectApproxEqAbs(@as(f32, 0.45), p.keeper.feet.y, 0.01);
    try t.expectApproxEqAbs(@as(f32, 2.2), p.keeper.hold_at.y, 1e-3);
    try t.expectApproxEqAbs(@as(f32, 10), p.keeper.hold_at.x, 1e-3);
    // Along to the right, which is +Z facing +X, and no further than the edge.
    const height = p.keeper.feet.y;
    try p.run(60, .{ .move = .init(1, 0) });
    try t.expectApproxEqAbs(@as(f32, 1), p.keeper.feet.z, 0.05);
    try t.expectApproxEqAbs(@as(f32, 1), p.keeper.velocity.z, 1e-2);
    try p.run(300, .{ .move = .init(1, 0) });
    try t.expect(p.mode() == .hang and p.keeper.feet.z > 3.5 and p.keeper.feet.z < 3.65);
    try t.expectEqual(@as(f32, 0), p.keeper.velocity.length());
    try t.expectApproxEqAbs(height, p.keeper.feet.y, 1e-3);
    // Up and over. The feet never go through the box.
    try p.tick(.{ .jump = true });
    try t.expect(p.mode() == .pull_up);
    var ticks: u32 = 1;
    while (p.mode() == .pull_up) : (ticks += 1) {
        try p.tick(.{});
        try t.expect(p.keeper.feet.x < 9.72 or p.keeper.feet.y > 2.2);
    }
    try t.expect(ticks > 30 and ticks < 60);
    try p.run(10, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.y > 2.2 and p.keeper.feet.x > 10.2);
}

test "belfry: a ledge held from the jump pulls up after a while, and is dropped and jumped from" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(9.5, 0.005, 0), east);
    try p.tick(with(ahead, .{ .jump = true }));
    try p.until(40, ahead, .hang);
    try p.run(20, ahead);
    try t.expect(p.mode() == .hang);
    try p.until(40, ahead, .pull_up);

    try hangThere(&p, 0);
    try p.tick(with(ahead, .{ .drop = true }));
    try t.expect(p.mode() == .free and p.keeper.let_go);
    while (!p.keeper.grounded) {
        try p.tick(ahead);
        try t.expect(p.mode() == .free);
    }
    try hangThere(&p, 0);
    try p.tick(with(back, .{ .jump = true }));
    try t.expect(p.mode() == .free and p.keeper.velocity.x < -2 and p.keeper.velocity.y > 4);
    // One that goes away lets the keeper go.
    try hangThere(&p, 0);
    p.keeper.hold_at.y = 5;
    try p.tick(.{});
    try t.expect(p.mode() == .free);
}

test "belfry: an edge with no room on it, with a weight, or with no push toward it is refused" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    const jump = with(ahead, .{ .jump = true });
    const lid = try p.box(.init(12, 3.3, 0), .init(2, 0.1, 4), "");
    try p.put(.init(9.5, 0.005, 0), east);
    try p.tick(jump);
    try p.run(30, ahead);
    try t.expect(p.mode() == .free);
    _ = p.world.removeBody(gpa, lid);
    try p.put(.init(9.5, 0.005, 0), east);
    try p.tick(jump);
    try p.run(30, .{});
    try t.expect(p.mode() == .free);
    try p.put(.init(9.5, 0.005, 0), east);
    p.keeper.carrying = 1;
    p.keeper.grounded = false;
    p.keeper.velocity.y = 4;
    for (0..30) |_| {
        try p.tick(ahead);
        try t.expect(p.mode() == .free and !p.heard(.grab));
    }
    try p.put(.init(9.5, 0.005, 0), east);
    try p.tick(jump);
    try p.run(30, .{ .move = .init(0, 0.2) });
    try t.expect(p.mode() == .free);
}

test "belfry: the edge of a lift is not caught, moving or still" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    // Where the edge was is saved, and that it moves is not: so whatever can move is refused.
    for ([_]f32{ 0, 0.5, -0.5 }) |going| {
        p.height = 2;
        p.drive = 0;
        try p.tick(.{});
        _ = try p.world.setPose(gpa, p.lift, .at(Place.lift_at.add(.init(0, 2, 0))));
        try p.put(.init(-7.4, 0.005, 14), east);
        p.drive = going;
        try p.tick(with(ahead, .{ .jump = true }));
        for (0..50) |_| {
            try p.tick(ahead);
            try t.expect(p.mode() == .free);
        }
    }
}

test "belfry: an edge too low to hang from is pulled up on at once" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    // A step under the ledge, as the block makes: hanging would put the feet inside it.
    _ = try p.box(.init(9.3, 0.45, 0), .init(0.7, 0.45, 1), "");
    try p.put(.init(9.4, 0.905, 0), east);
    try p.tick(with(ahead, .{ .jump = true }));
    try p.until(20, ahead, .pull_up);
    try p.until(60, .{}, .free);
    try p.run(10, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.y > 2.2);
}

// -- the block and the rope ------------------------------------------------------------

test "belfry: the block is pushed at its own pace, until a wall, and not with a weight" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    try p.put(.init(4.6, 0.005, 14), east);
    try p.until(60, ahead, .push);
    var scrapes: u32 = 0;
    const from = p.world.body(p.block).?.pose.position.x;
    for (0..60) |_| {
        try p.tick(ahead);
        try t.expect(p.mode() == .push);
        if (p.heard(.scrape)) scrapes += 1;
    }
    try t.expectApproxEqAbs(@as(f32, 1.1), p.world.body(p.block).?.pose.position.x - from, 0.1);
    try t.expect(scrapes >= 1);
    try p.tick(with(ahead, .{ .drop = true }));
    try t.expect(p.mode() == .free);
    try p.run(400, ahead);
    try t.expect(p.world.body(p.block).?.pose.position.x < 10.01);
    try p.tick(.{});
    try t.expect(p.mode() == .free);
    const stopped = p.world.body(p.block).?.pose;
    try p.put(.init(10, 0.005, 12.5), south);
    p.keeper.carrying = 1;
    try p.run(60, ahead);
    try t.expect(p.mode() == .free);
    try t.expectEqualDeep(stopped, p.world.body(p.block).?.pose);
}

test "belfry: the rope is hauled on while nothing else is asked, and only when it would ring" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    const by = Place.rope.add(.init(0, -1.995, 0.8));
    p.can_ring = false;
    try p.put(by, 0);
    try p.tick(.{ .use = true });
    try t.expect(p.mode() == .free);
    p.can_ring = true;
    try p.tick(.{ .use = true });
    // Up to the rope before the first haul.
    for (0..60) |_| {
        if (p.keeper.mode_ticks > 0) break;
        try t.expect(!p.heard(.haul));
        try p.tick(.{});
    }
    try t.expectApproxEqAbs(@as(f32, 0.36), p.keeper.feet.z + 8, 0.03);
    var hauls: u32 = @intFromBool(p.heard(.haul));
    for (0..119) |_| {
        try p.tick(.{});
        try t.expect(p.mode() == .ring);
        if (p.heard(.haul)) hauls += 1;
    }
    try t.expectEqual(@as(u32, 120), p.keeper.mode_ticks);
    try t.expectEqual(@as(u32, 2), hauls);
    try p.tick(ahead);
    try t.expect(p.mode() == .free);
    // And no longer once it would not.
    try p.put(by, 0);
    try p.tick(.{ .use = true });
    try p.run(30, .{});
    try t.expect(p.mode() == .ring);
    p.can_ring = false;
    try p.tick(.{});
    try t.expect(p.mode() == .free);
}

// -- what a save may hold --------------------------------------------------------------

test "belfry: a keeper no body can be made from is refused, and leaves none" {
    var p: Place = undefined;
    try place(&p);
    defer p.deinit();
    const nan = std.math.nan(f32);
    for ([_]state.Keeper{
        .{ .feet = .init(nan, 0, 0) }, .{ .feet = .init(0, 9000, 0) }, .{ .up = .zero },
        .{ .up = .init(0, 2, 0) },     .{ .look_yaw = nan },           .{ .velocity = .init(0, nan, 0) },
    }) |bad| {
        try t.expectError(error.InvalidKeeper, p.body.rebuild(&p.world, &bad));
        try t.expect(p.body.character().isNone());
        try t.expectEqual(@as(u32, 0), p.world.characters.count());
    }
    // An unknown mode is a free keeper, and a hold on nothing lets go.
    try p.put(.zero, 0);
    p.keeper.mode = 77;
    try p.run(3, ahead);
    try t.expect(p.keeper.velocity.z < 0);
    p.keeper.mode = @intFromEnum(Mode.ladder);
    p.keeper.hold = .fromString("belfry:ladder.gone");
    try p.tick(.{});
    try t.expect(p.mode() == .free);
    // Not a number from a stick is no stick.
    try p.run(3, .{ .move = .init(nan, 1), .look_yaw = nan, .look_pitch = nan });
}

// -- the tour --------------------------------------------------------------------------

const Tour = tour_mod.Tour(Place);

/// Every verb there is, from one floor.
fn everything(self: *Tour) !void {
    const p = self.p;
    const run_there: Intent = .{ .run = true };
    // Up the ladder, down it, and off it by a jump and a drop.
    try self.go(-8, 0, .{});
    try self.look(west);
    try self.until(ahead, .ladder);
    try self.until(ahead, .pull_up);
    try self.until(ahead, .free);
    try self.run(10, .{});
    try self.tick(.{ .use = true });
    try self.run(50, .{});
    try self.run(80, back);
    try self.tick(with(back, .{ .jump = true }));
    try self.run(60, .{});
    try self.go(-9.4, 0, .{});
    try self.tick(.{ .use = true });
    try self.run(60, ahead);
    try self.tick(.{ .drop = true });
    try self.run(40, .{});
    // Over wet stone at a run, sliding.
    try self.go(0, 12, run_there);
    try self.look(0);
    try self.run(50, with(ahead, .{ .run = true }));
    try self.run(30, .{});
    // The ledge: caught, gone along, pulled up on, and jumped down from.
    try self.go(9.3, 0, run_there);
    try self.look(east);
    try self.tick(with(ahead, .{ .jump = true }));
    try self.until(ahead, .hang);
    try self.run(60, .{ .move = .init(-1, 0) });
    try self.tick(.{ .jump = true });
    try self.until(.{}, .free);
    try self.run(20, .{});
    try self.run(15, back);
    try self.tick(with(back, .{ .jump = true }));
    try self.run(60, .{});
    // The block, and the weed on the way to it.
    try self.go(0, 22.5, run_there);
    try self.go(0, 17, .{});
    try self.go(4.4, 14, .{});
    try self.look(east);
    try self.until(ahead, .push);
    try self.run(90, ahead);
    // The lift, up and part of the way down, with a weight for part of it.
    try self.go(4, 17, .{});
    try self.go(-6, 14, .{});
    p.drive = 1;
    try self.run(120, .{});
    try self.run(20, .{ .move = .init(0.4, 0) });
    p.drive = -1;
    try self.run(200, .{});
    p.drive = 0;
    // The rope.
    try self.go(-3, 3, run_there);
    try self.go(0, -7.4, run_there);
    try self.tick(.{ .use = true });
    try self.run(130, .{});
    // The curved wall: up it, along it, off it; then up it again and onto the balcony.
    try self.go(-3, -20, run_there);
    try self.look(west);
    for (0..600) |_| {
        try self.tick(ahead);
        if (p.keeper.feet.y > 6) break;
    }
    try self.run(30, .{ .move = .init(-1, 0.2) });
    try self.tick(.{ .jump = true });
    try self.run(140, .{});
    try self.go(-4, -20, .{});
    try self.look(west);
    for (0..1200) |_| {
        try self.tick(ahead);
        if (p.keeper.feet.y > 8.9 and p.keeper.feet.x < -13) break;
    } else return error.NeverArrived;
    try self.run(30, .{});
}

test "belfry: a tour does every verb, replays exactly, and is the same after a rebuild at any tick" {
    const read = try testRecords();
    var first: Place = undefined;
    try first.init(read);
    defer first.deinit();
    var tour: Tour = .{ .p = &first };
    defer tour.deinit();
    try everything(&tour);
    for (tour.seen) |mode| try t.expect(mode);
    for ([_]Kind{ .step, .jump, .land, .rung, .grab, .pull_up, .let_go, .scrape, .haul }) |kind| try t.expect(tour.kinds.contains(kind));
    try t.expect(first.keeper.up.eql(.up) and first.keeper.feet.y > 8.9);

    try tour.proveReplay(read);
    try tour.proveRebuild(read, 25);
}
