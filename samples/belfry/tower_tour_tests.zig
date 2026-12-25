//! Step 8's exit on the real tower (`docs/design/second3d.md` §16): one keeper, from the spawn and
//! by the verbs alone, does each of them on the package an install ships.
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const platform = @import("platform");
const body = @import("body.zig");
const climb = @import("climb.zig");
const level_mod = @import("level.zig");
const records = @import("body_records.zig");
const settings_mod = @import("settings.zig");
const state = @import("state.zig");
const tour_mod = @import("tour.zig");
const Events = @import("events.zig").Events;
const Kind = @import("events.zig").Event.Kind;
const Intent = @import("intent.zig").Intent;
const options = @import("belfry_test_options");
const Vec3 = core.math.Vec3;
const t = std.testing;
const gpa = t.allocator;
const dt: f32 = 1.0 / 60.0;

/// The compiled package, and what of it a tower is made from.
const Source = struct {
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    assets: asset.Registry,
    bytes: [2][]u8,
    held: asset.AssetHandle,
    triangle_surfaces: []u16,
    read: records.Records,
    block: level_mod.Block,
    lift: level_mod.Lift,
    rope: Vec3,

    fn init(self: *Source) !void {
        self.os = try platform.os.Os.init(gpa, .{});
        self.schemas = .init(gpa, .default);
        self.store = .init(gpa, .default);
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
        self.held = try self.assets.acquire(gpa, .fromString("belfry:models.tower.collision"));
        const g = self.geometry();
        self.triangle_surfaces = try gpa.alloc(u16, g.triangle_attributes.len);
        for (g.triangle_attributes, self.triangle_surfaces) |a, *s| s.* = asset.collision_mesh.surfaceIndex(a) orelse physics.mesh.no_surface;
        self.read = .read(&self.store, dt);
        self.block = settings_mod.readAll(level_mod.Block, 4, &self.store, "belfry:block").items[0];
        // At the skin itself and not clear of it, where the yard's floor once stopped it for good.
        self.block.position.y = self.block.half_extents.y + physics.contact_skin;
        self.lift = settings_mod.readAll(level_mod.Lift, 4, &self.store, "belfry:lift").items[0];
        self.rope = settings_mod.readAll(level_mod.Hoist, 2, &self.store, "belfry:hoist").items[0].rope;
    }
    fn deinit(self: *Source) void {
        gpa.free(self.triangle_surfaces);
        self.assets.release(self.held);
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.os.deinit();
    }
    fn geometry(self: *Source) *const asset.CollisionMesh {
        return asset.collision_mesh.fromPayload(self.assets.getIfLoader(self.held, asset.collisionMeshLoader()).?.payload);
    }
};

const Tower = struct {
    source: *Source,
    world: physics.World = .empty,
    body: body.Body,
    keeper: state.Keeper = undefined,
    events: Events = .{},
    block: physics.BodyHandle = .none,
    lift: physics.BodyHandle = .none,
    /// Metres over the lift's lowest place, and metres a second it goes.
    height: f32 = 0,
    drive: f32 = 0,

    pub fn init(self: *Tower, source: *Source) !void {
        self.* = .{ .source = source, .body = .init(gpa) };
        errdefer self.deinit();
        const g = source.geometry();
        const mesh = try self.world.addMeshWith(gpa, g.positions, g.indices, .{ .surfaces = g.surfaces, .triangle_surfaces = source.triangle_surfaces });
        _ = try self.world.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
        self.block = try self.world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = source.block.half_extents } }, .pose = .at(source.block.position), .kind = .kinematic, .push = 1 });
        self.lift = try self.world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = source.lift.half_extents } }, .pose = .at(source.lift.position), .kind = .kinematic });
        self.body.use(&self.world, source.read);
        self.keeper = self.body.spawned().?;
        try self.body.rebuild(&self.world, &self.keeper);
    }
    pub fn deinit(self: *Tower) void {
        self.body.deinit(&self.world);
        self.world.deinit(gpa);
    }
    pub fn tick(self: *Tower, intent: Intent) !void {
        self.events.clear();
        if (self.drive != 0) {
            self.height = std.math.clamp(self.height + self.drive * dt, 0, self.source.lift.rise);
            _ = try self.world.moveBody(gpa, self.lift, .at(self.source.lift.position.add(.init(0, self.height, 0))), &.{});
        }
        const rope = self.source.rope;
        const to_rope = rope.sub(self.keeper.feet);
        const near = to_rope.y > 0 and to_rope.y < 2 and climb.flat(to_rope, .up).length() < self.source.read.rules.?.reach;
        try self.body.step(&self.world, &self.keeper, .{ .block = self.block, .rope = if (near) rope else null, .can_ring = true }, intent, &self.events, dt);
        try t.expectEqual(@as(u32, 0), self.events.dropped);
        try t.expect(self.keeper.feet.isFinite());
    }
    pub fn mode(self: *const Tower) state.Mode {
        return @enumFromInt(self.keeper.mode);
    }
    pub fn hash(self: *Tower) u64 {
        var h: std.hash.Fnv1a_64 = .init();
        tour_mod.hashKeeper(&h, &self.keeper);
        for ([_]physics.BodyHandle{ self.block, self.lift }) |b| h.update(std.mem.asBytes(&self.world.body(b).?.pose));
        h.update(std.mem.asBytes(&self.height));
        return h.final();
    }
    pub fn hidden(self: *Tower) u64 {
        return tour_mod.hiddenOf(&self.world, self.body.character());
    }
    pub fn rebuild(self: *Tower) !void {
        try self.body.rebuild(&self.world, &self.keeper);
    }
    pub fn copy(self: *Tower, from: *Tower) !void {
        self.keeper = from.keeper;
        self.height = from.height;
        _ = try self.world.setPose(gpa, self.block, from.world.body(from.block).?.pose);
        _ = try self.world.setPose(gpa, self.lift, from.world.body(from.lift).?.pose);
    }

    /// The feet are at this height, on something.
    fn at(self: *const Tower, y: f32) !void {
        errdefer std.debug.print("feet {any}, mode {t}\n", .{ self.keeper.feet, self.mode() });
        try t.expect(self.keeper.grounded);
        try t.expectApproxEqAbs(y, self.keeper.feet.y, 0.03);
    }
};

const Tour = tour_mod.Tour(Tower);
const ahead: Intent = .{ .move = .init(0, 1) };
const jump: Intent = .{ .move = .init(0, 1), .jump = true };
const run: Intent = .{ .run = true };
const north: f32 = 0;
const west = std.math.pi / 2.0;
const east = -std.math.pi / 2.0;

/// A jump at the edge ahead, caught, gone along to the left and pulled up over.
fn ledge(self: *Tour, y: f32) !void {
    const start = self.p.keeper.feet;
    try self.tick(jump);
    try self.until(ahead, .hang);
    try self.run(20, .{ .move = .init(-1, 0) });
    try t.expect(climb.flat(self.p.keeper.feet.sub(start), .up).length() > 0.2);
    try self.tick(.{ .jump = true });
    try self.until(.{}, .free);
    try self.run(5, .{});
    try self.p.at(y);
}
fn ladder(self: *Tour, y: f32) !void {
    try self.look(north);
    try self.until(ahead, .ladder);
    try self.until(ahead, .pull_up);
    try self.until(ahead, .free);
    try self.run(5, .{});
    try self.p.at(y);
}

fn everything(self: *Tour) !void {
    const p = self.p;
    const source = p.source;
    // Across the wet yard and the weed, round the block, and the block to the wall.
    try self.go(-5, 11, run);
    try self.go(-9.6, 6, run);
    try self.go(-9.6, 2.5, .{});
    try self.look(east);
    try self.until(ahead, .push);
    try self.run(220, ahead);
    const block = p.world.body(p.block).?.pose.position;
    try t.expectApproxEqAbs(-5.3 - source.block.half_extents.x, block.x, 0.03);
    // Onto it, to the sill over it, and in at the window.
    try self.run(10, .{});
    try self.tick(jump);
    try self.until(ahead, .pull_up);
    try self.until(ahead, .free);
    try self.run(5, .{});
    try p.at(block.y + source.block.half_extents.y);
    try ledge(self, 3.1);
    try self.go(-4.9, 2.5, .{});
    try self.go(-3.3, 2.5, .{});
    try self.run(60, .{});
    try p.at(0);
    // The loft, and the three steps of its stair, while the lift goes up to wait.
    try self.go(-3.42, 1.4, .{});
    p.drive = source.lift.speed;
    try ladder(self, 6);
    try self.go(-1, -0.7, .{});
    try self.look(north);
    for ([_]f32{ 7.9, 9.8, 11.7 }) |y| try ledge(self, y);
    try self.go(1.1, -3.5, .{});
    try p.at(12);
    // The chamber, the bell, and down again on the lift.
    try self.go(1.1, -1, .{});
    try self.go(-3.42, 1.4, .{});
    try ladder(self, 18);
    try self.go(source.rope.x, source.rope.z + 1.2, .{});
    try self.tick(.{ .use = true });
    try t.expect(p.mode() == .ring);
    try self.run(200, .{});
    try self.go(3.1, -1, .{});
    try t.expectEqual(source.lift.rise, p.height);
    try self.go(source.lift.position.x, source.lift.position.z, .{});
    p.drive = -source.lift.speed;
    try self.run(300, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.y < 13.5 and p.keeper.feet.y > 11);
    try t.expectApproxEqAbs(source.lift.position.x, p.keeper.feet.x, 0.2);
    // A few steps about on it while it goes.
    try self.run(20, .{ .move = .init(0.4, 0) });
    try self.run(620, .{});
    p.drive = 0;
    try p.at(0);
    // Out at the door and up the buttress, off it once and then over it onto the balcony.
    try self.go(3, 0, run);
    try self.go(0, 3, run);
    try self.go(0, 6.5, run);
    try self.go(6, 5, run);
    try self.go(13.4, 0.4, run);
    try self.look(west);
    for (0..600) |_| {
        try self.tick(ahead);
        if (p.keeper.feet.y > 4) break;
    } else return error.NeverArrived;
    try t.expect(p.keeper.up.y < 0.3);
    try self.tick(.{ .jump = true });
    try self.run(120, .{});
    try t.expect(p.keeper.grounded and p.keeper.feet.y < 2);
    try self.go(13.4, 0, .{});
    try self.look(west);
    for (0..1200) |_| {
        try self.tick(ahead);
        if (p.keeper.feet.y > 11.9 and p.keeper.feet.x < 5.5) break;
    } else return error.NeverArrived;
    try self.run(20, .{});
    try t.expect(p.keeper.up.eql(.up));
    try p.at(12);
    // The balcony's weight, in at the door, down the stair's last step and up it again.
    try self.go(5.2, -2, .{});
    p.keeper.carrying = 1;
    try self.go(5.2, 0, .{});
    try self.go(2.8, 0, .{});
    try self.go(1.1, -1, .{});
    try self.go(1.1, -3.5, .{});
    try self.go(-0.5, -3.5, .{});
    try p.at(11.7);
    try self.go(1.1, -3.5, .{});
    try p.at(12);
    p.keeper.carrying = 0;
    try self.run(10, .{});
}

test "belfry: a tour of the tower does every verb where it is meant, replays exactly, and is the same after a rebuild at any tick" {
    if (comptime !options.available) return error.SkipZigTest;
    var source: Source = undefined;
    try source.init();
    defer source.deinit();
    var first: Tower = undefined;
    try first.init(&source);
    defer first.deinit();
    var tour: Tour = .{ .p = &first };
    defer tour.deinit();
    try everything(&tour);
    for (tour.seen) |mode| try t.expect(mode);
    for ([_]Kind{ .step, .jump, .land, .rung, .grab, .pull_up, .scrape, .haul }) |kind| try t.expect(tour.kinds.contains(kind));
    try tour.proveReplay(&source);
    try tour.proveRebuild(&source, 250);
}
