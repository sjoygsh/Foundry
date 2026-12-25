//! Rays against boxes and hulls, beside the exact answer (`collision3d.md` §5, `second3d.md` Step 8).
//!
//! A convex body is where several half-spaces meet, so where a line enters it is the last of the
//! planes it enters by. That is worked here in f64, and shares nothing with GJK.
const std = @import("std");
const core = @import("core");
const p = @import("root.zig");
const D3 = @import("wide.zig").D3;
const Pcg32 = core.rng.Pcg32;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const t = std.testing;
const gpa = t.allocator;

test "a ray that lands on a box a hair inside it is answered by the face it met" {
    // Found by the bell tower's keeper going along a ledge: the last step landed 1e-6 m inside,
    // where the way from the box to the point is rounding, and it was the box's face reversed.
    var w: p.World = .empty;
    defer w.deinit(gpa);
    _ = try w.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(2, 1.1, 4) } }, .pose = .at(.init(12, 1.1, 0)) });
    var z: f32 = -3.9;
    while (z < 3.9) : (z += 0.0011) {
        for ([_]f32{ 9.69, 9.3, 8.77 }) |x| {
            const hit = (try w.raycast(.init(x, 2.18, z), .right, 0.3 + 10 - x, .{})).?;
            try t.expectEqualDeep(Vec3.init(-1, 0, 0), hit.surface_normal);
            try t.expect(hit.normal.x < -0.999 and !hit.started_inside);
            try t.expectApproxEqAbs(10 - x, hit.distance, 2e-5);
        }
    }
}

const Exact = union(enum) {
    miss,
    /// Too near an edge, or too nearly along a face, for f32 to be held to an answer.
    unsure,
    hit: struct { distance: f64, plane: usize, slope: f64 },
};

/// Where the ray enters the planes' common inside, `margin` metres clear of every other answer.
fn enter(planes: []const p.HullPlane, pose: p.Pose, origin: Vec3, direction: Vec3, reach: f64) Exact {
    const margin = 2e-3;
    var last: f64 = -std.math.inf(f64);
    var before: f64 = -std.math.inf(f64);
    var leave: f64 = std.math.inf(f64);
    var at: usize = 0;
    var slope: f64 = 0;
    const o = D3.of(origin).sub(D3.of(pose.position));
    for (planes, 0..) |plane, i| {
        const n = D3.of(pose.applyDirection(plane.normal));
        const height = n.dot(o) - plane.offset;
        const closing = n.dot(D3.of(direction));
        if (@abs(closing) < 0.02) {
            // Along the whole ray it may yet cross.
            if (@abs(height) < 0.02 * reach + 0.1) return .unsure;
            if (height > 0) return .miss;
            continue;
        }
        const crossing = -height / closing;
        if (closing < 0) {
            if (crossing > last) {
                before = last;
                last = crossing;
                at = i;
                slope = -closing;
            } else before = @max(before, crossing);
        } else leave = @min(leave, crossing);
    }
    // Enough beyond the entry that no rounding of a slanting plane reaches it.
    const room = margin / 0.02;
    if (last > leave + room) return .miss;
    if (last > leave - room or last < room or last - before < room) return .unsure;
    if (last > reach + margin) return .miss;
    if (last > reach - margin) return .unsure;
    return .{ .hit = .{ .distance = last, .plane = at, .slope = slope } };
}

fn spread(rng: *Pcg32, reach: f32) Vec3 {
    return .init((rng.float01() * 2 - 1) * reach, (rng.float01() * 2 - 1) * reach, (rng.float01() * 2 - 1) * reach);
}

test "rays against boxes and hulls, turned and not, answer what their planes do" {
    var rng = Pcg32.init(0x8E17, 8);
    var hits: u32 = 0;
    var misses: u32 = 0;
    for (0..400) |round| {
        var w: p.World = .empty;
        defer w.deinit(gpa);
        const half: Vec3 = .init(0.2 + 3 * rng.float01(), 0.2 + 3 * rng.float01(), 0.2 + 3 * rng.float01());
        const pose: p.Pose = .{
            .position = spread(&rng, 15),
            .rotation = if (round % 4 < 2) .identity else Quat.fromAxisAngle(spread(&rng, 1).add(.init(0, 1.1, 0)), 6 * rng.float01()),
        };
        var planes: std.ArrayList(p.HullPlane) = .empty;
        defer planes.deinit(gpa);
        const shape: p.Shape = if (round % 2 == 0) blk: {
            for ([_]Vec3{ .right, .up, .init(0, 0, 1) }, [_]f32{ half.x, half.y, half.z }) |axis, offset| {
                try planes.append(gpa, .{ .normal = axis, .offset = offset });
                try planes.append(gpa, .{ .normal = axis.neg(), .offset = offset });
            }
            break :blk .{ .box = .{ .half_extents = half } };
        } else blk: {
            var points: [14]Vec3 = undefined;
            for (&points) |*point| point.* = spread(&rng, 1).mul(half);
            const hull = try w.addHull(gpa, &points);
            try planes.appendSlice(gpa, w.hullFaces(hull).?);
            break :blk .{ .hull = hull };
        };
        _ = try w.addBody(gpa, .{ .shape = shape, .pose = pose });
        for (0..300) |i| {
            const target = pose.apply(spread(&rng, 1.2).mul(half));
            var origin = target.add(spread(&rng, 12));
            // A third go straight along an axis, as a game's do.
            if (i % 3 == 0) origin = target.add(([_]Vec3{ .right, .up, .init(0, 0, 1) })[i / 3 % 3].scale(if (i % 2 == 0) 9 else -9));
            const direction = target.sub(origin).normalize();
            const reach: f32 = 14;
            const got = try w.raycast(origin, direction, reach, .{});
            errdefer std.debug.print("round {d} ray {d}: from {any} along {any}\ngot {any}\n", .{ round, i, origin, direction, got });
            switch (enter(planes.items, pose, origin, direction, reach)) {
                .unsure => {},
                .miss => {
                    try t.expect(got == null);
                    misses += 1;
                },
                .hit => |want| {
                    const hit = got orelse return error.Missed;
                    try t.expect(!hit.started_inside);
                    // A slanting ray stops a tolerance short of the plane, which is further along it.
                    try t.expectApproxEqAbs(want.distance, hit.distance, 5e-5 / want.slope + 5e-5);
                    const face = pose.applyDirection(planes.items[want.plane].normal);
                    try t.expect(hit.surface_normal.dot(face) > 0.9999);
                    try t.expect(hit.normal.dot(direction) < 0);
                    hits += 1;
                },
            }
        }
    }
    try t.expect(hits > 40_000 and misses > 10_000);
}
