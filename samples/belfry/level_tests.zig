//! The tower from the compiled package an install ships: its records against their own bounds,
//! against the collision they were placed in, and against a character and a navigation mesh.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const nav = @import("nav");
const physics = @import("physics3d");
const platform = @import("platform");
const render3d = @import("render3d");
const level_mod = @import("level.zig");
const settings_mod = @import("settings.zig");
const options = @import("belfry_test_options");
const ContentId = core.ContentId;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const List = settings_mod.List;
const testing = std.testing;
const gpa = testing.allocator;

/// The records whose readers are the body's and the game's own files, as this level needs them.
const Rules = struct {
    spawn: Vec3,
    spawn_yaw: f32,
    radius: f32,
    height: f32,
    max_slope: f32,
    step_height: f32,
    snap_distance: f32,
    walk_speed: f32,
    run_speed: f32,
    carry_speed: f32,
    gravity: f32,
    jump_speed: f32,
    accelerate: f32,
    air_accelerate: f32,
    turn_rate: f32,
    up_rate: f32,
    climb_speed: f32,
    shimmy_speed: f32,
    pull_up_seconds: f32,
    ledge_reach: f32,
    push_speed: f32,
    reach: f32,
    ring_seconds: f32,
    head_height: f32,
    collision: List(ContentId, 8),
    navigation: ContentId,

    pub fn valid(r: Rules) bool {
        inline for (std.meta.fields(Rules)) |f| if (f.type == f32 and !std.mem.eql(u8, f.name, "spawn_yaw") and !(@field(r, f.name) > 0)) return false;
        return r.character().valid() and r.head_height <= r.height and r.carry_speed <= r.walk_speed and r.walk_speed < r.run_speed and r.collision.len > 0;
    }
    fn character(r: Rules) physics.CharacterConfig {
        return .{ .radius = r.radius, .height = r.height, .max_slope = r.max_slope, .step_height = r.step_height, .snap_distance = r.snap_distance, .max_move = 1 };
    }
};
const Surface = struct {
    speed: f32,
    grip: f32,
    holds: bool,
    step: ContentId,
    land: ContentId,
    pub fn valid(s: Surface) bool {
        return s.speed > 0 and s.speed <= 4 and s.grip > 0 and s.grip <= 4;
    }
};
const Sexton = struct {
    model: ContentId,
    set: ContentId,
    machine: ContentId,
    waypoints: List(Vec3, 16),
    pause: f32,
    radius: f32,
    height: f32,
    speed: f32,
    chase_speed: f32,
    sight_range: f32,
    sight_angle: f32,
    lose_seconds: f32,
    catch_distance: f32,
    lamp: ContentId,
    pub fn valid(s: Sexton) bool {
        return s.waypoints.len > 1 and s.pause >= 0 and s.radius > 0 and s.height > 2 * s.radius and s.speed > 0 and s.chase_speed > s.speed and
            s.sight_range > 0 and s.sight_angle > 0 and s.sight_angle < std.math.pi and s.lose_seconds > 0 and s.catch_distance > s.radius;
    }
};
const Crab = struct {
    model: ContentId,
    position: Vec3,
    roam: f32,
    speed: f32,
    scatter_speed: f32,
    scare_distance: f32,
    pub fn valid(c: Crab) bool {
        return c.roam > 0 and c.speed > 0 and c.scatter_speed > c.speed and c.scare_distance > 0;
    }
};
const Tide = struct {
    start: f32,
    stages: List(struct { at: f32, level: f32, seconds: f32 }, 16),
    pub fn valid(t: Tide) bool {
        var until: f32 = 0;
        var level = t.start;
        for (t.stages.slice()) |s| {
            if (s.at < until or s.level <= level or !(s.seconds > 0)) return false;
            until = s.at + s.seconds;
            level = s.level;
        }
        return t.stages.len > 0;
    }
    fn at(t: Tide, seconds: f32) f32 {
        var level = t.start;
        for (t.stages.slice()) |s| {
            if (seconds < s.at) break;
            level += (s.level - level) * @min(1, (seconds - s.at) / s.seconds);
        }
        return level;
    }
};

fn id(name: []const u8) ContentId {
    return ContentId.fromString(name);
}

const surface_names = [_][]const u8{ "belfry:surface.stone", "belfry:surface.wet", "belfry:surface.weed", "belfry:surface.boards", "belfry:surface.mussels", "belfry:surface.iron" };

/// The compiled content, and a world holding the tower's collision.
const Fixture = struct {
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    assets: asset.Registry,
    bytes: [2][]u8,
    world: physics.World = .empty,
    tower: physics.BodyHandle = .none,
    held: asset.AssetHandle = .none,
    rules: Rules = undefined,

    fn init(self: *Fixture) !void {
        self.* = .{ .os = try platform.os.Os.init(gpa, .{}), .schemas = .init(gpa, .default), .store = .init(gpa, .default), .assets = undefined, .bytes = undefined };
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.nav_mesh.registerAll(gpa, &self.schemas);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        self.bytes[0] = try self.os.readFile(gpa, options.core_package, 16 << 20);
        _ = try self.store.add(gpa, "foundry:core", self.bytes[0], &self.schemas, &diags);
        self.bytes[1] = try self.os.readFile(gpa, options.package, 16 << 20);
        const package = try self.store.add(gpa, "belfry:content", self.bytes[1], &self.schemas, &diags);
        self.assets = .init(gpa, self.os, &self.store, .{});
        try self.assets.mount(gpa, package, options.generated);
        try self.assets.registerLoader(gpa, asset.collisionMeshLoader());
        self.rules = try settings_mod.lookup(Rules, &self.store, "belfry:rules", id("belfry:rules.main"));

        self.held = try self.assets.acquire(gpa, self.rules.collision.slice()[0]);
        const g = self.geometry();
        const surfaces = try gpa.alloc(u16, g.triangle_attributes.len);
        defer gpa.free(surfaces);
        for (g.triangle_attributes, surfaces) |a, *s| s.* = asset.collision_mesh.surfaceIndex(a) orelse physics.mesh.no_surface;
        const mesh = try self.world.addMeshWith(gpa, g.positions, g.indices, .{ .surfaces = g.surfaces, .triangle_surfaces = surfaces });
        self.tower = try self.world.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
    }
    fn geometry(self: *Fixture) *const asset.CollisionMesh {
        return asset.collision_mesh.fromPayload(self.assets.getIfLoader(self.held, asset.collisionMeshLoader()).?.payload);
    }
    fn deinit(self: *Fixture) void {
        self.world.deinit(gpa);
        self.assets.release(self.held);
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.os.deinit();
    }

    /// Whether the keeper's capsule stands clear with its feet here.
    fn fits(self: *Fixture, feet: Vec3) !bool {
        const r = self.rules;
        var out: [1]physics.Overlap = undefined;
        const found = try self.world.overlap(.{ .capsule = .{ .radius = r.radius, .half_height = r.height / 2 - r.radius } }, .at(feet.add(.init(0, r.height / 2 + 0.01, 0))), .{}, &out);
        return found.total == 0;
    }
    /// The floor under a point, looked for from knee height.
    fn below(self: *Fixture, at: Vec3) !?physics.RayHit {
        return self.world.raycast(at.add(.init(0, 0.5, 0)), .init(0, -1, 0), 2, .{});
    }
    /// The keeper fits here, on a floor at the height the record says.
    fn stands(self: *Fixture, feet: Vec3) !void {
        errdefer std.debug.print("at ({d:.3}, {d:.3}, {d:.3})\n", .{ feet.x, feet.y, feet.z });
        try testing.expect(try self.fits(feet));
        const floor = (try self.below(feet)) orelse return error.NoFloor;
        try testing.expectApproxEqAbs(feet.y, floor.point.y, 0.02);
    }
    fn all(self: *Fixture, comptime T: type, schema: []const u8, comptime count: usize) !settings_mod.All(T, 16) {
        const found = settings_mod.readAll(T, 16, &self.store, schema);
        try testing.expectEqual(count, found.len);
        return found;
    }
};

test "belfry: every record reads and is within its own bounds, and the host's config places its lights" {
    if (comptime !options.available) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const surfaces = try f.all(Surface, "belfry:surface", surface_names.len);
    for (surface_names) |name| try testing.expectEqual(std.mem.eql(u8, name, "belfry:surface.mussels"), surfaces.get(id(name)).?.holds);
    try testing.expect(surfaces.get(id("belfry:surface.wet")).?.grip < 0.5);
    _ = try f.all(level_mod.Ladder, "belfry:ladder", 2);
    _ = try f.all(level_mod.Ledge, "belfry:ledge", 4);
    const weights = try f.all(level_mod.Weight, "belfry:weight", 3);
    const hoists = try f.all(level_mod.Hoist, "belfry:hoist", 1);
    try testing.expectEqual(weights.len, hoists.items[0].places.len);
    _ = try f.all(level_mod.Block, "belfry:block", 1);
    _ = try f.all(level_mod.Lift, "belfry:lift", 1);
    const sextons = try f.all(Sexton, "belfry:sexton", 2);
    for (sextons.slice()) |s| _ = try settings_mod.lightRecord(&f.store, s.lamp);
    _ = try f.all(Crab, "belfry:crab", 3);

    // The tide's times, which the level's heights are built for (`second3d.md` §3.1).
    const tide = (try f.all(Tide, "belfry:tide", 1)).items[0];
    try testing.expect(tide.at(0) < -1);
    try testing.expect(tide.at(120) > -1 and tide.at(120) < -0.3);
    try testing.expect(tide.at(240) >= 0 and tide.at(240) < 0.3);
    try testing.expect(tide.at(360) > 0.5 and tide.at(360) < f.rules.head_height);
    try testing.expect(tide.at(540) > 6);

    const settings = try settings_mod.Settings.read(&f.store);
    try testing.expectEqual(settings.config.lights.len, settings.light_count);
    try testing.expect(settings.lights[0].kind == .directional and settings.lights[0].casts_shadow);
    // The sun is low: 5 to 25 degrees.
    const down = -settings.placedLights()[0].world.cols[2][1];
    try testing.expect(down < -@sin(5 * std.math.pi / 180.0) and down > -@sin(25 * std.math.pi / 180.0));
    const tone = try asset.tone.decodeTone(f.store.lookup(settings.config.tone.?).?.fields);
    try testing.expectEqual(asset.tone.ExposureMode.auto, tone.exposure.?.mode);
    _ = try asset.environment.decode(f.store.lookup(settings.config.environment.?).?.fields);
    for ([_]ContentId{ settings.config.level, settings.config.bell.model, settings.config.rope_model, settings.config.lever_model }) |model| try testing.expect(f.store.lookup(model) != null);
}

test "belfry: the collision names every surface, where the place says it is" {
    if (comptime !options.available) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const g = f.geometry();
    for (surface_names) |name| {
        const found = for (g.surfaces) |s| {
            if (s.eql(id(name))) break true;
        } else false;
        try testing.expect(found);
    }
    for ([_]struct { Vec3, []const u8 }{
        .{ .init(0, 0, 0.9), "belfry:surface.stone" }, .{ .init(0, -0.5, 8), "belfry:surface.boards" },
        .{ .init(-6, -1, 12), "belfry:surface.weed" }, .{ .init(5, -0.3, 8), "belfry:surface.wet" },
        .{ .init(2, 6, 0), "belfry:surface.boards" },  .{ .init(6.9, 11.7, 0), "belfry:surface.mussels" },
    }) |want| {
        const hit = (try f.below(want[0])) orelse return error.NoFloor;
        try testing.expect(hit.surface.eql(id(want[1])));
    }
}

test "belfry: the keeper fits at the spawn, at each ladder's foot and top, on each ledge, and on the lift all the way up" {
    if (comptime !options.available) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const r = f.rules;
    try testing.expect(try f.fits(r.spawn));
    try testing.expectApproxEqAbs(r.spawn.y, (try f.below(r.spawn)).?.point.y, 0.02);
    for ((try f.all(level_mod.Ladder, "belfry:ladder", 2)).slice()) |l| {
        try f.stands(l.feet(0));
        // Clear at every height, and a step ahead of the top is floor.
        for (0..61) |i| try testing.expect(try f.fits(l.feet(l.height * @as(f32, @floatFromInt(i)) / 60)));
        try f.stands(l.feet(l.height).add(l.ahead().scale(l.standoff + r.radius + 0.1)));
    }
    for ((try f.all(level_mod.Ledge, "belfry:ledge", 4)).slice()) |l| {
        const middle = l.from.add(l.to).scale(0.5);
        // The side it is hung from is the one with nothing under the edge.
        const along = l.to.sub(l.from).normalize();
        var out: Vec3 = along.cross(.up);
        if ((try f.world.raycast(middle.add(out.scale(0.1)).add(.init(0, 0.1, 0)), .init(0, -1, 0), 0.5, .{})) != null) out = out.neg();
        for ([_]f32{ 0.4, 0.5 }) |back| try f.stands(middle.sub(out.scale(back)));
        // Hanging beneath it, hands at the edge.
        try testing.expect(try f.fits(middle.add(out.scale(r.radius + 0.05)).sub(.init(0, r.height + 0.05, 0))));
    }
    const lift = (try f.all(level_mod.Lift, "belfry:lift", 1)).items[0];
    const on = lift.position.add(.init(0, lift.half_extents.y, 0));
    for (0..181) |i| {
        const rise = lift.rise * @as(f32, @floatFromInt(i)) / 180;
        // In each corner of the platform, and the platform and its counterweight themselves.
        for ([_][2]f32{ .{ -1, -1 }, .{ -1, 1 }, .{ 1, -1 }, .{ 1, 1 } }) |c| {
            const x = c[0] * (lift.half_extents.x - r.radius);
            // To the south the edge itself is clear, or a floor would catch somebody rising there.
            const z = if (c[1] > 0) lift.half_extents.z else -(lift.half_extents.z - r.radius);
            try testing.expect(try f.fits(on.add(.init(x, rise, z))));
        }
        var out: [1]physics.Overlap = undefined;
        try testing.expectEqual(@as(u32, 0), (try f.world.overlap(.{ .box = .{ .half_extents = lift.half_extents } }, .at(lift.position.add(.init(0, rise, 0))), .{}, &out)).total);
        try testing.expectEqual(@as(u32, 0), (try f.world.overlap(.{ .box = .{ .half_extents = .init(0.15, 0.5, 0.25) } }, .at(lift.counterweight.?.sub(.init(0, rise, 0))), .{}, &out)).total);
    }
    // It is level with the floors at either end, and there is a floor to step off to.
    for ([_]f32{ 0, 6, 12, 18 }) |y| try f.stands(.init(on.x, y, on.z + lift.half_extents.z + 0.32 + r.radius));
}

test "belfry: weights, crabs and the block stand on the yard's ground and the tower's floors" {
    if (comptime !options.available) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    for ((try f.all(level_mod.Weight, "belfry:weight", 3)).slice()) |w| try f.stands(w.position);
    for ((try f.all(Crab, "belfry:crab", 3)).slice()) |c| try testing.expectApproxEqAbs(c.position.y, (try f.below(c.position)).?.point.y, 0.05);
    // The block slides from where it stands to the wall, on level ground, and is then the step.
    const block = (try f.all(level_mod.Block, "belfry:block", 1)).items[0];
    var out: [1]physics.Overlap = undefined;
    const shape: physics.Shape = .{ .box = .{ .half_extents = block.half_extents } };
    var x = block.position.x;
    while (x < -5.91) : (x += 0.1) {
        try testing.expectEqual(@as(u32, 0), (try f.world.overlap(shape, .at(.init(x, block.position.y, block.position.z)), .{}, &out)).total);
        try testing.expectApproxEqAbs(block.position.y - block.half_extents.y, (try f.below(.init(x, 0, block.position.z))).?.point.y, 0.01);
    }
    // 1.9 above the block, as the ledges on the stair are above one another.
    try testing.expectApproxEqAbs(@as(f32, 1.9), (try f.below(.init(-4.9, 3.1, 2.5))).?.point.y - 2 * block.half_extents.y, 0.01);
}

/// A game no cleverer than the record asks for: ahead is where the keeper last went, laid along the
/// ground it stands on, and its up turns toward that ground at the rules' rate while it holds.
fn walkUp(f: *Fixture, speed: f32, from: Vec3) !u32 {
    const dt: f32 = 1.0 / 60.0;
    const r = f.rules;
    const c = try f.world.addCharacter(gpa, r.character(), from, 0);
    defer _ = f.world.removeCharacter(gpa, c);
    var heading: Vec3 = .init(-1, 0, 0);
    var airborne: u32 = 0;
    var feet = from;
    var held = false;
    for (0..2400) |tick| {
        const up = f.world.character(c).?.up;
        heading = heading.sub(up.scale(heading.dot(up))).normalize();
        const m = (try f.world.moveCharacter(gpa, c, heading.scale(speed * dt).sub(up.scale(0.02)), &.{})).?;
        try testing.expect(!m.stuck);
        feet = m.feet;
        if (!m.grounded) airborne += 1;
        var want: Vec3 = .up;
        if (m.ground) |g| if (g.surface.eql(id("belfry:surface.mussels"))) {
            want = g.surface_normal;
            held = true;
        };
        const angle = std.math.acos(std.math.clamp(up.dot(want), -1, 1));
        // No facet turns it by more than its up can follow in two ticks, at a run or a walk.
        try testing.expect(angle <= 2 * r.up_rate * dt);
        const step = r.up_rate * dt;
        if (angle > 1e-5) {
            const next = if (angle <= step) want else Quat.fromAxisAngle(up.cross(want), step).rotate(up);
            _ = try f.world.setCharacterUp(c, next);
            heading = Quat.fromAxisAngle(up.cross(want), @min(angle, step)).rotate(heading);
        }
        if (feet.x < 5.5 and feet.y > 11.9) {
            errdefer std.debug.print("arrived at ({d:.3}, {d:.3}, {d:.3}) after {d} ticks, {d} airborne\n", .{ feet.x, feet.y, feet.z, tick, airborne });
            try testing.expect(held and m.grounded);
            try testing.expect(f.world.character(c).?.up.y > 0.999);
            try testing.expectApproxEqAbs(@as(f32, 12), feet.y, 0.03);
            return airborne;
        }
    }
    std.debug.print("ended at ({d:.3}, {d:.3}, {d:.3}), {d} airborne\n", .{ feet.x, feet.y, feet.z, airborne });
    return error.NeverArrived;
}

test "belfry: a keeper whose up follows the mussels walks and runs up the buttress to the balcony, and never leaves it" {
    if (comptime !options.available) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    // Down the middle, near an edge, and from the yard's far side of the curve.
    for ([_]f32{ f.rules.walk_speed, f.rules.run_speed }) |speed| for ([_]f32{ 0, 1.2, -1.2 }) |z| {
        try testing.expectEqual(@as(u32, 0), try walkUp(&f, speed, .init(13.4, 0.01, z)));
    };
}

/// Whether polygon `to` is reachable from `from`.
fn joined(m: *const nav.Mesh, from: u32, to: u32) !bool {
    const seen = try gpa.alloc(bool, m.polygons.len);
    defer gpa.free(seen);
    @memset(seen, false);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, from);
    seen[from] = true;
    while (stack.pop()) |p| {
        if (p == to) return true;
        for (m.polygons[p].neighbours[0..m.polygons[p].count]) |q| {
            if (q == nav.none_polygon or seen[q]) continue;
            seen[q] = true;
            try stack.append(gpa, q);
        }
    }
    return false;
}

test "belfry: the navigation mesh joins each sexton's waypoints, and the ground floor to the yard and its crabs" {
    if (comptime !options.available) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var recipe = try app.NavRecipe.read(gpa, &f.store, &f.assets, f.rules.navigation);
    defer recipe.deinit(gpa, &f.assets);
    try testing.expectEqual(@as(u32, 0), recipe.omitted);
    var m = try nav.buildWith(gpa, recipe.config, recipe.sources.items, recipe.features());
    defer m.deinit(gpa);
    const near: Vec3 = .init(0.1, 0.2, 0.1);
    const sextons = try f.all(Sexton, "belfry:sexton", 2);
    var starts: [2]u32 = undefined;
    for (sextons.slice(), &starts) |s, *start| {
        start.* = (m.locate(s.waypoints.slice()[0], near) orelse return error.WaypointNotOnMesh).polygon;
        for (s.waypoints.slice()) |w| {
            try f.stands(w);
            const at = m.locate(w, near) orelse return error.WaypointNotOnMesh;
            try testing.expect(try joined(&m, start.*, at.polygon));
        }
    }
    // Neither sexton walks to the other's floor: a ladder is not a floor.
    try testing.expect(!try joined(&m, starts[0], starts[1]));
    const ground = starts[sextons.find(id("belfry:sexton.ground")).?];
    for ((try f.all(Crab, "belfry:crab", 3)).slice()) |c| {
        const at = m.locate(c.position, near) orelse return error.CrabNotOnMesh;
        try testing.expect(try joined(&m, ground, at.polygon));
    }
}

test "belfry: every model draws, a missing one is counted, and places move what they name" {
    if (comptime !options.available) return error.SkipZigTest;
    const engine = try app.Engine.init(gpa, .{ .headless = true, .workers = 0, .content_dir = options.generated, .content = &.{
        .{ .base_dir = std.fs.path.dirname(options.core_package).?, .file = std.fs.path.basename(options.core_package), .root = "core-assets" },
        .{ .base_dir = std.fs.path.dirname(options.package).?, .file = std.fs.path.basename(options.package), .root = "belfry-assets" },
    } });
    defer engine.deinit();
    var renderer = try render3d.Renderer.init(gpa, engine.gpu, .{ .cull = false });
    defer renderer.deinit();
    var content = render3d.Content.init(gpa, &renderer, &engine.assets, .default);
    defer content.deinit();
    var settings = try settings_mod.Settings.read(&engine.store);
    settings.config.rope_model = id("belfry:models.nothing");
    var level = try level_mod.Level.init(&content, &engine.store, &settings);
    defer level.deinit(&content);
    try testing.expectEqual(@as(u32, 1), level.missing);
    const places = level.atRest();
    for (level.weights.slice(), places.weights[0..level.weights.len]) |w, p| try testing.expect(w.position.eql(p.feet));
    try renderer.begin(.{ .camera = (level_mod.Orbit{}).camera(), .target_size = .{ .width = 64, .height = 64 } });
    for (settings.placedLights()) |light| try renderer.addLight(light);
    try level.draw(&content, &settings, &places);
    // Every material of the tower, and at least one draw for each of the eleven props.
    try testing.expect(renderer.draws.items.len > 11 + 10);
}
