//! v10's animators and followed instances (`docs/design/public-api-v10.md` §8), exactly as
//! `foundry.h` states them. `agreement.zig` and `agreement.c` hold both to the same layout.

const anim = @import("anim");

const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Str = types.Str;
const Vec3 = d3.Vec3;

pub const max_layers: u32 = anim.max_layers;
pub const max_legs: u32 = anim.max_legs;
pub const max_speed: f32 = anim.max_speed;

pub const restart: u32 = 0;
pub const keep: u32 = 1;

const zero: Vec3 = .{ .x = 0, .y = 0, .z = 0 };

/// `FoundryAnimatorPlay`, 32 bytes.
pub const Play = extern struct {
    size: u32 = @sizeOf(Play),
    /// `restart` or `keep`.
    phase: u32 = restart,
    clip: Str = .empty,
    fade: f32 = 0,
    speed: f32 = 1,
};

/// `FoundryAnimatorState`, 80 bytes.
pub const State = extern struct {
    size: u32 = @sizeOf(State),
    layers: u32 = 0,
    set: ContentId = .none,
    machine: ContentId = .none,
    clip: Str = .empty,
    state: Str = .empty,
    ticks: u64 = 0,
    fraction: f32 = 0,
    speed: f32 = 0,
    weight: f32 = 0,
    resolved: Bool = types.boolOut(false),
    finished: Bool = types.boolOut(false),
    reserved: [2]u8 = @splat(0),
};

/// `FoundryRootMotion`, 20 bytes.
pub const RootMotion = extern struct {
    size: u32 = @sizeOf(RootMotion),
    translation: Vec3 = zero,
    yaw: f32 = 0,
};

/// `FoundryFootProbe`, 28 bytes.
pub const Probe = extern struct {
    origin: Vec3 = zero,
    direction: Vec3 = zero,
    distance: f32 = 0,
};

/// `FoundryFootGround`, 28 bytes.
pub const Ground = extern struct {
    point: Vec3 = zero,
    normal: Vec3 = zero,
    hit: Bool = types.boolOut(false),
    reserved: [3]u8 = @splat(0),
};
