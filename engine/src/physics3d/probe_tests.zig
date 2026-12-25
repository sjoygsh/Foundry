//! What a character's ground probe answers where it meets a floor and a steep face at once
//! (`second3d.md`, Step 1's Resolution): the floor, whichever was added first.
const std = @import("std");
const core = @import("core");
const p = @import("root.zig");
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const t = std.testing;
const gpa = t.allocator;

const config: p.CharacterConfig = .{ .radius = 0.3, .height = 1.8, .max_slope = std.math.pi / 4.0, .step_height = 0.35, .snap_distance = 0.3, .max_move = 10 };
const skin = p.contact_skin;
const least = @cos(config.max_slope);

const Kind = enum { box, mesh };
const Order = enum { floor_first, steep_first };

/// A floor whose top is `floor_y`, from x = `from` on, and a face that leans back from it by `lean` radians through
/// (1, 0), as two boxes or as one mesh, in either order. No floor for a null `floor_y`.
const Corner = struct {
    world: p.World = .empty,
    lean: f32,

    fn init(kind: Kind, order: Order, floor_y: ?f32, lean: f32) !Corner {
        return initFrom(kind, order, floor_y, -5, lean);
    }

    fn initFrom(kind: Kind, order: Order, floor_y: ?f32, from: f32, lean: f32) !Corner {
        var self: Corner = .{ .lean = lean };
        errdefer self.world.deinit(gpa);
        switch (kind) {
            .box => for (0..2) |i| {
                if ((i == 0) == (order == .floor_first)) {
                    if (floor_y) |y| _ = try box(&self.world, .init((from + 5) * 0.5, y - 0.5, 0), .init((5 - from) * 0.5, 0.5, 5));
                } else {
                    const turn = Quat.fromAxisAngle(.init(0, 0, 1), -lean);
                    const centre = Vec3.init(1, 0, 0).sub(self.normal().scale(0.5));
                    _ = try self.world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(0.5, 5, 5) } }, .pose = .{ .position = centre, .rotation = turn } });
                }
            },
            .mesh => {
                const along = Vec3.init(@sin(lean), @cos(lean), 0).scale(4);
                const foot = Vec3.init(1, 0, 0);
                const y = floor_y orelse 0;
                const pts = [_]Vec3{
                    .init(from, y, -5),                   .init(5, y, -5),
                    .init(5, y, 5),                       .init(from, y, 5),
                    foot.sub(along).add(.init(0, 0, -5)), foot.add(along).add(.init(0, 0, -5)),
                    foot.add(along).add(.init(0, 0, 5)),  foot.sub(along).add(.init(0, 0, 5)),
                };
                const flat = [_]u32{ 0, 2, 1, 0, 3, 2 };
                const steep = [_]u32{ 4, 6, 5, 4, 7, 6 };
                const both = if (order == .floor_first) flat ++ steep else steep ++ flat;
                const mesh = try self.world.addMesh(gpa, &pts, if (floor_y == null) &steep else &both);
                _ = try self.world.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
            },
        }
        return self;
    }

    fn deinit(self: *Corner) void {
        self.world.deinit(gpa);
    }

    /// Out of the steep face.
    fn normal(self: Corner) Vec3 {
        return .init(-@cos(self.lean), @sin(self.lean), 0);
    }

    /// The feet of a character whose lower sphere is a skin from the steep face and from a floor at 0.
    fn touching(self: Corner) Vec3 {
        const n = self.normal();
        const reach = config.radius + skin;
        return .init(1 + (reach - reach * n.y) / n.x, skin, 0);
    }
};

fn box(w: *p.World, centre: Vec3, half: Vec3) !p.BodyHandle {
    return w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = half } }, .pose = .at(centre) });
}

fn step(w: *p.World, c: p.CharacterHandle, by: Vec3) !p.CharacterMove {
    return (try w.moveCharacter(gpa, c, by, &.{})).?;
}

/// What the ground probe of `c` answers from `feet`, `reach` down.
fn probe(w: *p.World, c: p.CharacterHandle, feet: Vec3, reach: f32) ?p.Hit {
    const capsule: p.shape.Convex = .{ .core = .{ .segment = config.height * 0.5 - config.radius }, .radius = config.radius, .pose = .at(feet.add(.init(0, config.height * 0.5, 0))) };
    return w.characterProbe(capsule, .init(0, -reach, 0), w.character(c).?.body, least);
}

test "probe: pressed into a corner that leans back, a character stands on the floor in either order" {
    for ([_]Kind{ .box, .mesh }) |kind| for ([_]Order{ .floor_first, .steep_first }) |order| {
        for ([_]f32{ 0.02, 0.1, 0.2, 0.4, 0.6, 0.75 }) |lean| for ([_]f32{ 0.003, 0.04, 0.3 }) |speed| {
            var f = try Corner.init(kind, order, 0, lean);
            defer f.deinit();
            const c = try f.world.addCharacter(gpa, config, .init(-0.5, 0.004, 0), 0);
            _ = try step(&f.world, c, .init(0, -0.01, 0));
            for (0..300) |i| {
                const aside: f32 = if (i % 100 < 50) 0.01 else -0.01;
                const m = try step(&f.world, c, .init(speed, -0.01, aside));
                try t.expect(!m.stuck);
                try t.expect(m.grounded);
            }
        };
    };
}

test "probe: a steep face alone holds nobody" {
    for ([_]Kind{ .box, .mesh }) |kind| {
        var f = try Corner.init(kind, .steep_first, null, 0.2);
        defer f.deinit();
        const c = try f.world.addCharacter(gpa, config, .init(0.6, 2, 0), 0);
        var touched = false;
        for (0..60) |_| {
            const m = try step(&f.world, c, .init(0.04, -0.01, 0));
            touched = touched or m.walls > 0;
            try t.expect(!m.grounded);
        }
        try t.expect(touched);
    }
}

test "probe: a floor below a steep contact, by a centimetre or a tenth of a millimetre, is not chosen" {
    for ([_]Kind{ .box, .mesh }) |kind| for ([_]Order{ .floor_first, .steep_first }) |order| {
        for ([_]f32{ 0.01, 0.0001 }) |gap| {
            var f = try Corner.init(kind, order, -gap, 0.2);
            defer f.deinit();
            const c = try f.world.addCharacter(gpa, config, .init(-3, 0, 0), 0);
            // The steep face is met first, and a floor behind it holds nobody, near or far.
            const at = f.touching();
            for ([_]f32{ 2 * skin, config.snap_distance }) |reach| {
                const h = probe(&f.world, c, at, reach).?;
                try t.expect(h.surface_normal.y < least and h.fraction * reach < 1e-5);
            }
            try t.expect(try f.world.setCharacterFeet(gpa, c, at));
            try t.expect(!(try step(&f.world, c, .zero)).grounded);
            // Clear of the steep face a snap's reach does choose it.
            const clear = probe(&f.world, c, .init(0, skin, 0), config.snap_distance).?;
            try t.expect(clear.surface_normal.y > 0.999);
            try t.expectApproxEqAbs(gap, clear.fraction * config.snap_distance, 2e-5);
        }
    };
}

test "probe: a step up and a snap down both land where a floor meets a steep face" {
    for ([_]Kind{ .box, .mesh }) |kind| for ([_]Order{ .floor_first, .steep_first }) |order| {
        // The corner on top of a step, its riser at x = 0 and the floor before it 0.34 m lower, so
        // that the lower sphere meets the riser's face and not its edge. The mesh has no riser of
        // its own, so a box is one for it, 2 cm before its edge.
        {
            var f = try Corner.initFrom(kind, order, 0, if (kind == .mesh) 0.02 else 0, 0.2);
            defer f.deinit();
            _ = try box(&f.world, .init(-2.5, -0.84, 0), .init(2.5, 0.5, 5));
            if (kind == .mesh) _ = try box(&f.world, .init(0.05, -0.171, 0), .init(0.05, 0.17, 5));
            const at = f.touching();
            const c = try f.world.addCharacter(gpa, config, .init(-0.5, -0.34 + skin, 0), 0);
            try t.expect((try step(&f.world, c, .zero)).grounded);
            const m = try step(&f.world, c, .init(at.x + 0.5, 0, 0));
            try t.expect(m.grounded and m.stepped > 0.33);
            try t.expect(m.feet.sub(at).length() < 2e-5);
        }
        // Off a ledge 0.2 m up, to the corner under it.
        {
            var f = try Corner.init(kind, order, 0, 0.2);
            defer f.deinit();
            _ = try box(&f.world, .init(-2, -0.3, 0), .init(1.5, 0.5, 5));
            const at = f.touching();
            const c = try f.world.addCharacter(gpa, config, .init(-1, 0.2 + skin, 0), 0);
            try t.expect((try step(&f.world, c, .zero)).grounded);
            const m = try step(&f.world, c, .init(at.x + 1, 0, 0));
            try t.expect(m.snapped and m.grounded);
            try t.expect(m.feet.sub(at).length() < 2e-5);
        }
    };
}

/// Every pose of a character pushed about a corner for 1,200 ticks, hashed.
fn replay(order: Order) !u64 {
    var f = try Corner.init(.box, order, 0, 0.2);
    defer f.deinit();
    const c = try f.world.addCharacter(gpa, config, .init(-0.5, skin, 0), 0);
    var hash: u64 = 0;
    for (0..1200) |i| {
        const k: f32 = @floatFromInt(i);
        const m = try step(&f.world, c, .init(0.03 + 0.03 * @sin(k * 0.05), -0.01, 0.02 * @cos(k * 0.03)));
        try t.expect(m.grounded);
        hash = core.id.fnv1a64(std.mem.asBytes(&[_]u64{ hash, core.id.fnv1a64(std.mem.asBytes(&m.feet)) }));
    }
    return hash;
}

test "probe: 1,200 ticks in a corner replay byte for byte" {
    for ([_]Order{ .floor_first, .steep_first }) |order| try t.expectEqual(try replay(order), try replay(order));
}
