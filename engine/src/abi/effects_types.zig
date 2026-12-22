//! v10's particles and lights (`docs/design/public-api-v10.md` §5, §6), exactly as `foundry.h`
//! states them.

const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

pub const Emitter = types.Opaque("particle emitter");

/// `FoundryLight3DDesc`, 72 bytes: v6's light, and what M39 to M41 added.
pub const LightDesc = extern struct {
    size: u32 = @sizeOf(LightDesc),
    /// 0 directional, 1 point, 2 spot.
    kind: i32 = 1,
    color: d3.Vec3 = .{ .x = 1, .y = 1, .z = 1 },
    intensity: f32 = 0,
    range: f32 = 0,
    inner_cone: f32 = 0,
    outer_cone: f32 = 0,
    position: d3.Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    rotation: d3.Quat = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
    source_radius: f32 = 0,
    casts_shadow: types.Bool = 0,
    reserved: [3]u8 = @splat(0),
};
