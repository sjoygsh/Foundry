//! The v10 policy and host values (`docs/design/public-api-v10.md` §3), exactly as `foundry.h`
//! states them. `agreement.zig` and `agreement.c` hold both languages to the same layout.
//!
//! **Each begins with its own size,** which the caller fills in (§12). A later version can then
//! append a field, and a size this build does not know is refused rather than half-filled.

const std = @import("std");
const types = @import("types.zig");
const policy = @import("policy.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;

/// `FoundryLimit`, 16 bytes: how much of one thing a mod may own, and how much it does.
pub const Limit = extern struct {
    limit: u64 = 0,
    used: u64 = 0,
};

/// `FoundryModLimits`, 312 bytes, in `policy.Limits`' order.
pub const ModLimits = extern struct {
    size: u32 = @sizeOf(ModLimits),
    reserved: u32 = 0,
    instances: Limit = .{},
    lights: Limit = .{},
    casting_lights: Limit = .{},
    bodies: Limit = .{},
    characters: Limit = .{},
    geometry_bytes: Limit = .{},
    meshes: Limit = .{},
    textures: Limit = .{},
    materials: Limit = .{},
    particles: Limit = .{},
    emitters: Limit = .{},
    nav_meshes: Limit = .{},
    crowds: Limit = .{},
    agents: Limit = .{},
    animated_instances: Limit = .{},
    voices: Limit = .{},
    screens: Limit = .{},
    jobs: Limit = .{},
    job_bytes: Limit = .{},
};

pub const os_other: u32 = 0;
pub const os_macos: u32 = 1;
pub const os_windows: u32 = 2;
pub const os_linux: u32 = 3;

pub const renderer_none: u32 = 0;
pub const renderer_metal: u32 = 1;
pub const renderer_vulkan: u32 = 2;

/// `FoundryHostInfo`, 48 bytes. Which game, which Foundry, and nothing about whose machine
/// (ADR-0108).
pub const HostInfo = extern struct {
    size: u32 = @sizeOf(HostInfo),
    application_version: u32 = 0,
    application: ContentId = .none,
    foundry_major: u32 = 0,
    foundry_minor: u32 = 0,
    foundry_patch: u32 = 0,
    os: u32 = os_other,
    renderer: u32 = renderer_none,
    has_window: Bool = 0,
    reserved: [11]u8 = @splat(0),
};

/// `FoundryRender3DStats`, 48 bytes: the last completed frame's counts, never its times.
pub const Render3DStats = extern struct {
    size: u32 = @sizeOf(Render3DStats),
    /// Every mod's and the host's retained instances, drawn or not.
    instances: u32 = 0,
    draws: u32 = 0,
    triangles: u32 = 0,
    culled: u32 = 0,
    lights: u32 = 0,
    shadow_draws: u32 = 0,
    shadow_tiles: u32 = 0,
    shadow_lights_dropped: u32 = 0,
    particles: u32 = 0,
    particles_dropped: u32 = 0,
    reserved: u32 = 0,
};

test "the limits that cross are the limits a policy has, in the same order" {
    const crossing = @typeInfo(ModLimits).@"struct".fields[2..];
    const kept = @typeInfo(policy.Limits).@"struct".fields;
    try std.testing.expectEqual(kept.len, crossing.len);
    inline for (kept, crossing) |k, c| try std.testing.expectEqualStrings(k.name, c.name);
}
