//! v10's 3D bodies and what a query answers (`docs/design/public-api-v10.md` §7), exactly as
//! `foundry.h` states it.

const std = @import("std");
const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

/// `Shape3D.kind` past v6's sphere, capsule and box.
pub const hull: i32 = 3;
pub const mesh: i32 = 4;
pub const content: i32 = 5;

/// The most points a hull made from an array may have.
pub const max_hull_points: u32 = 64;

/// `FoundryBody3DDescEx`, 136 bytes.
pub const BodyDesc = extern struct {
    size: u32 = @sizeOf(BodyDesc),
    /// 0 static, 1 kinematic.
    kind: i32 = 0,
    shape: d3.Shape3D = std.mem.zeroes(d3.Shape3D),
    pose: d3.Pose3D = .{ .position = .{ .x = 0, .y = 0, .z = 0 }, .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 1 } },
    scale: d3.Vec3 = .{ .x = 1, .y = 1, .z = 1 },
    layer: u32 = 1,
    mask: u32 = ~@as(u32, 0),
    push: f32 = 0,
    reserved: u32 = 0,
    user: u64 = 0,
    surface: types.ContentId = .none,
    content: types.ContentId = .none,
    positions: ?[*]const d3.Vec3 = null,
    indices: ?[*]const u32 = null,
    position_count: u32 = 0,
    index_count: u32 = 0,
};

/// `FoundryBodyMove3D`, 16 bytes.
pub const BodyMove = extern struct {
    size: u32 = @sizeOf(BodyMove),
    pushed: u32 = 0,
    crushed: u32 = 0,
    crushed_total: u32 = 0,
};

/// `FoundryHit3DEx`, 80 bytes.
pub const Hit = extern struct {
    size: u32 = @sizeOf(Hit),
    triangle: u32 = 0,
    distance: f32 = 0,
    fraction: f32 = 0,
    point: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    normal: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    surface_normal: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    started_inside: types.Bool = 0,
    one_sided: types.Bool = 0,
    reserved: [2]u8 = @splat(0),
    body: d3.Body3D = .none,
    user: u64 = 0,
    surface: types.ContentId = .none,
};

/// `FoundryContact3D`, 64 bytes.
pub const Contact = extern struct {
    body: d3.Body3D = .none,
    user: u64 = 0,
    surface: types.ContentId = .none,
    point: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    normal: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    depth: f32 = 0,
    triangle: u32 = 0,
    one_sided: types.Bool = 0,
    reserved: [7]u8 = @splat(0),
};

/// `FoundryPhysics3DReport`, 96 bytes: `physics3d.Report` without the game's own timing.
pub const Report = extern struct {
    size: u32 = @sizeOf(Report),
    bodies_static: u32 = 0,
    bodies_kinematic: u32 = 0,
    characters: u32 = 0,
    meshes: u32 = 0,
    meshes_baked: u32 = 0,
    hulls: u32 = 0,
    hull_faces: u32 = 0,
    triangles: u64 = 0,
    tree_nodes: u32 = 0,
    tree_height: u32 = 0,
    /// Rays, casts, sweeps, overlaps, contacts and character moves, in `QueryKind`'s order.
    queries: [6]u32 = @splat(0),
    bodies_visited: u32 = 0,
    bodies_tested: u32 = 0,
    triangles_tested: u32 = 0,
    pairs_closed: u32 = 0,
    pairs_gjk: u32 = 0,
    refits: u32 = 0,
};

/// `FoundryCharacterConfigEx`, 40 bytes.
pub const CharacterConfig = extern struct {
    size: u32 = @sizeOf(CharacterConfig),
    push: f32 = 0,
    config: d3.CharacterConfig = std.mem.zeroes(d3.CharacterConfig),
};

/// `FoundryCharacterMoveEx`, 104 bytes.
pub const CharacterMove = extern struct {
    size: u32 = @sizeOf(CharacterMove),
    carried_yaw: f32 = 0,
    move: d3.CharacterMove = std.mem.zeroes(d3.CharacterMove),
    ground_surface: types.ContentId = .none,
    pushed_body: d3.Body3D = .none,
    pushed_distance: f32 = 0,
    carried: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
};

test "a report has a place for every kind of query" {
    try std.testing.expectEqual(@import("physics3d").report.query_kinds, @typeInfo(@FieldType(Report, "queries")).array.len);
}
