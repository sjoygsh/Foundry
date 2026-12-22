//! v10's navigation meshes, paths and crowds (`docs/design/public-api-v10.md` §7), exactly as
//! `foundry.h` states them. `agreement.zig` and `agreement.c` hold both to the same layout.

const std = @import("std");
const nav = @import("nav");

const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Vec3 = d3.Vec3;

pub const Mesh = types.Opaque("navigation mesh");
pub const Crowd = types.Opaque("crowd");
pub const Agent = types.Opaque("agent");

/// The most boxes a mod may add to a recipe.
pub const max_boxes: u32 = 256;
/// Every area a mesh may have, and unmarked floor.
pub const max_areas: u32 = nav.max_areas;

/// How a corner is left: on foot, or by a link of one kind. A link's number is its kind's and one.
pub const walk: u32 = 0;
pub const jump: u32 = 1;
pub const drop: u32 = 2;
pub const ladder: u32 = 3;

const zero: Vec3 = .{ .x = 0, .y = 0, .z = 0 };

/// `FoundryNavBox`, 40 bytes.
pub const Box = extern struct {
    half_extents: Vec3,
    pose: d3.Pose3D,
};

/// `FoundryNavMeshState`, 40 bytes.
pub const MeshState = extern struct {
    size: u32 = @sizeOf(MeshState),
    /// `work_types.pending`, `succeeded` or `failed`.
    state: u32 = 0,
    result: i32 = 0,
    sources: u32 = 0,
    sources_omitted: u32 = 0,
    polygons: u32 = 0,
    islands: u32 = 0,
    links: u32 = 0,
    links_unattached: u32 = 0,
    regions_skipped: u32 = 0,
};

/// `FoundryNavAreaCost`, 16 bytes.
pub const AreaCost = extern struct {
    area: ContentId = .none,
    scale: f32 = 1,
    reserved: u32 = 0,
};

/// `FoundryNavFilter`, 16 bytes.
pub const Filter = extern struct {
    areas: ?[*]const AreaCost = null,
    area_count: u32 = 0,
    /// Bit `jump`, `drop` or `ladder` set excludes that kind.
    excluded_links: u32 = 0,
};

/// `FoundryNavLocation`, 32 bytes.
pub const Location = extern struct {
    size: u32 = @sizeOf(Location),
    polygon: u32 = 0,
    point: Vec3 = zero,
    reserved: u32 = 0,
    area: ContentId = .none,
};

/// `FoundryNavPathDesc`, 56 bytes.
pub const PathDesc = extern struct {
    size: u32 = @sizeOf(PathDesc),
    from: Vec3 = zero,
    to: Vec3 = zero,
    extent: Vec3 = .{ .x = 0.5, .y = 2, .z = 0.5 },
    filter: Filter = .{},
};

/// `FoundryNavCorner`, 32 bytes.
pub const Corner = extern struct {
    point: Vec3 = zero,
    by: u32 = walk,
    land: Vec3 = zero,
    arc: f32 = 0,
};

/// `FoundryNavPath`, 28 bytes.
pub const Path = extern struct {
    size: u32 = @sizeOf(Path),
    count: u32 = 0,
    total: u32 = 0,
    complete: Bool = 0,
    reserved: [3]u8 = @splat(0),
    end: Vec3 = zero,
};

/// `FoundryNavCrowdDesc`, 24 bytes.
pub const CrowdDesc = extern struct {
    size: u32 = @sizeOf(CrowdDesc),
    max_agents: u32 = 16,
    max_searches_per_step: u32 = 8,
    max_nodes: u32 = nav.search.default_query_nodes,
    blocked_ticks: u32 = 60,
    horizon: f32 = 1.5,
};

/// `FoundryNavAgentDesc`, 56 bytes.
pub const AgentDesc = extern struct {
    size: u32 = @sizeOf(AgentDesc),
    radius: f32 = 0.3,
    height: f32 = 1.8,
    speed: f32 = 1.4,
    acceleration: f32 = 8,
    arrival_radius: f32 = 0.25,
    replan_ticks: u32 = 15,
    target_extent: Vec3 = .{ .x = 0.5, .y = 2, .z = 0.5 },
    filter: Filter = .{},
};

/// `FoundryNavWish`, 52 bytes.
pub const Wish = extern struct {
    size: u32 = @sizeOf(Wish),
    /// `nav.AgentState`'s number.
    state: u32 = 0,
    displacement: Vec3 = zero,
    on_link: Bool = 0,
    complete: Bool = 0,
    reserved: [2]u8 = @splat(0),
    position: Vec3 = zero,
    velocity: Vec3 = zero,
    link_t: f32 = 0,
};

pub const state_count = @typeInfo(nav.AgentState).@"enum".fields.len;

/// `FoundryNavCrowdReport`, 48 bytes.
pub const CrowdReport = extern struct {
    size: u32 = @sizeOf(CrowdReport),
    agents: u32 = 0,
    agents_in: [state_count]u32 = @splat(0),
    searches_last_step: u32 = 0,
    searches_most: u32 = 0,
    searches_total: u64 = 0,
};

test "the numbers the header gives link kinds and agent states are nav's" {
    try std.testing.expectEqual(jump, @as(u32, @intFromEnum(nav.LinkKind.jump)) + 1);
    try std.testing.expectEqual(drop, @as(u32, @intFromEnum(nav.LinkKind.drop)) + 1);
    try std.testing.expectEqual(ladder, @as(u32, @intFromEnum(nav.LinkKind.ladder)) + 1);
    const names = [_][]const u8{ "idle", "walking", "on_link", "arrived", "blocked", "off_mesh" };
    try std.testing.expectEqual(names.len, state_count);
    for (names, 0..) |name, i| try std.testing.expectEqualStrings(name, @tagName(@as(nav.AgentState, @enumFromInt(i))));
}
