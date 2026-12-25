//! A pushed block and the ground it rests a skin above (`collision-extras.md` §8, `second3d.md`
//! Step 8): the ground is never what stops it, and a wall always is.
const std = @import("std");
const core = @import("core");
const p = @import("root.zig");
const Pose = p.Pose;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const t = std.testing;
const gpa = t.allocator;

const half: Vec3 = .init(0.6, 0.6, 0.6);
const gaps = [_]f32{ 0.001, p.contact_skin - 1e-4, p.contact_skin - 1e-6, p.contact_skin, p.contact_skin + 1e-6, p.contact_skin + 1e-5, p.contact_skin + 1e-4 };
/// One tick of a push at 0.9 metres a second.
const stride: f32 = 0.015;

const Ground = enum { box, mesh, hull };

/// Ground whose top is the plane y 0 of `pose`, 28 metres across.
fn lay(w: *p.World, kind: Ground, pose: Pose) !void {
    switch (kind) {
        .box => _ = try w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(14, 0.5, 14) } }, .pose = .{ .position = pose.apply(.init(0, -0.5, 0)), .rotation = pose.rotation } }),
        .hull => {
            var points: [8]Vec3 = undefined;
            for (&points, 0..) |*q, i| q.* = .init(if (i & 1 == 0) -14 else 14, if (i & 2 == 0) -1 else 0, if (i & 4 == 0) -14 else 14);
            _ = try w.addBody(gpa, .{ .shape = .{ .hull = try w.addHull(gpa, &points) }, .pose = pose });
        },
        .mesh => {
            // Uneven lines, as the belfry's yard has, where the block stuck for good.
            const lines = [_]f32{ -14, -11, -8, -6.75, -5.5, -4.5, -1.75, 0.9, 3, 6, 8, 10.5, 14 };
            var positions: [lines.len * lines.len]Vec3 = undefined;
            var indices: [(lines.len - 1) * (lines.len - 1) * 6]u32 = undefined;
            for (lines, 0..) |x, i| for (lines, 0..) |z, j| {
                positions[i * lines.len + j] = .init(x, 0, z);
            };
            var n: usize = 0;
            for (0..lines.len - 1) |i| for (0..lines.len - 1) |j| {
                const a: u32 = @intCast(i * lines.len + j);
                const b = a + @as(u32, lines.len);
                indices[n..][0..6].* = .{ a, a + 1, b + 1, a, b + 1, b };
                n += 6;
            };
            const mesh = try w.addMesh(gpa, &positions, &indices);
            _ = try w.addBody(gpa, .{ .shape = .{ .mesh = mesh }, .pose = pose });
        },
    }
}

/// Pushes the block as a character does, and answers how far it went.
fn pushFor(w: *p.World, block: p.BodyHandle, by: Vec3, ticks: usize) f32 {
    const from = w.body(block).?.pose.position;
    for (0..ticks) |_| {
        const fraction = if (w.pushCast(block, by, .none)) |stop| stop.fraction else 1;
        w.moveBodyAlone(block, w.body(block).?.pose.translated(by.scale(fraction)));
    }
    return w.body(block).?.pose.position.sub(from).length();
}

test "pushing: a block at the skin, or a hair either side of it, never sticks to its ground" {
    const tilts = [_]Quat{ .identity, Quat.fromAxisAngle(.right, 0.3), Quat.fromAxisAngle(.init(0, 0, 1), 0.2) };
    for (std.enums.values(Ground)) |kind| for (tilts, 0..) |tilt, turned| {
        // Off the origin, where an f32 is as coarse as it is in a level.
        const pose: Pose = .{ .position = .init(3, 1, -2), .rotation = tilt };
        for (gaps) |gap| for ([_]Vec3{ .right, .init(0, 0, 1), .init(0.8, 0, 0.6) }) |way| {
            var w: p.World = .empty;
            defer w.deinit(gpa);
            try lay(&w, kind, pose);
            const start = way.scale(-8).add(.init(0, half.y + gap, 0.5));
            const block = try w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = half } }, .pose = .{ .position = pose.apply(start), .rotation = tilt }, .kind = .kinematic, .push = 1 });
            const went = pushFor(&w, block, pose.applyDirection(way).scale(stride), 800);
            errdefer std.debug.print("{t}, tilt {d}, gap {d}, way {any}: stopped after {d} m\n", .{ kind, turned, gap, way, went });
            try t.expectApproxEqAbs(800 * stride, went, 0.01);
        };
    };
}

test "pushing: a wall stops a block however shallow the push into it is" {
    for (std.enums.values(Ground)) |kind| for ([_]f32{ 1.2, 0.1, 0.03, 0.01, 0.003, 0.001 }) |angle| {
        var w: p.World = .empty;
        defer w.deinit(gpa);
        try lay(&w, kind, .identity);
        // The wall is that ground stood on its side: its face is z 0, and the block is before it.
        try lay(&w, kind, .{ .position = .zero, .rotation = Quat.fromAxisAngle(.right, std.math.pi / 2.0) });
        const before = 0.02 * @min(1, angle * 50);
        const block = try w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = half } }, .pose = .at(.init(-6, half.y + p.contact_skin, half.z + p.contact_skin + before)), .kind = .kinematic, .push = 1 });
        const by = Vec3.init(@cos(angle), 0, -@sin(angle)).scale(stride);
        _ = pushFor(&w, block, by, 1000);
        const gap = w.body(block).?.pose.position.z - half.z;
        const stopped = pushFor(&w, block, by, 50);
        errdefer std.debug.print("{t}, angle {d}: gap {d}, and then {d} m more\n", .{ kind, angle, gap, stopped });
        try t.expectApproxEqAbs(p.contact_skin, gap, 3e-5);
        try t.expect(stopped < 0.05);
    };
}

test "pushing: a sheet met edge on stops a block, though its face lies along the push" {
    var w: p.World = .empty;
    defer w.deinit(gpa);
    const mesh = try w.addMesh(gpa, &.{ .init(0, 0, -2), .init(0, 0, 2), .init(4, 0, 0) }, &.{ 0, 1, 2 });
    _ = try w.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
    const block = try w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = half } }, .pose = .at(.init(-2, 0.1, 0)), .kind = .kinematic, .push = 1 });
    try t.expectApproxEqAbs(2 - half.x - p.contact_skin, pushFor(&w, block, .init(stride, 0, 0), 200), 3e-5);
}
