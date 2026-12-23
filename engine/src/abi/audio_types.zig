//! v10's sound, mix and music (`docs/design/public-api-v10.md` §9), exactly as `foundry.h`
//! states them. `agreement.zig` and `agreement.c` hold both to the same layout.

const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Vec3 = d3.Vec3;

/// The sound record's own priority.
pub const priority_default: i32 = -1;

pub const fade_envelope: u32 = 0;
pub const fade_gain: u32 = 1;

pub const curve_linear: u32 = 0;
pub const curve_equal_power: u32 = 1;

const zero: Vec3 = .{ .x = 0, .y = 0, .z = 0 };

/// `FoundryAudioClock`, 16 bytes.
pub const Clock = extern struct {
    size: u32 = @sizeOf(Clock),
    rate: u32 = 0,
    frame: u64 = 0,
};

/// `FoundryPlayDesc`, 88 bytes.
pub const PlayDesc = extern struct {
    size: u32 = @sizeOf(PlayDesc),
    /// 0 to 255, or `priority_default`.
    priority: i32 = priority_default,
    sound: ContentId = .none,
    /// Zero for as soon as it can.
    start_at: u64 = 0,
    start_frame: u64 = 0,
    /// Zero for the sound's own, as `attenuation`.
    bus: ContentId = .none,
    attenuation: ContentId = .none,
    gain: f32 = 1,
    pan: f32 = 0,
    pitch: f32 = 1,
    envelope: f32 = 1,
    position: Vec3 = zero,
    occlusion: f32 = 0,
    looping: Bool = 0,
    spatial: Bool = 0,
    reserved: [6]u8 = @splat(0),
};

/// `FoundryVoiceState`, 16 bytes.
pub const VoiceState = extern struct {
    size: u32 = @sizeOf(VoiceState),
    started: Bool = 0,
    reserved: [3]u8 = @splat(0),
    started_at: u64 = 0,
};

/// `FoundrySoundInfo`, 24 bytes.
pub const SoundInfo = extern struct {
    size: u32 = @sizeOf(SoundInfo),
    streamed: Bool = 0,
    loops: Bool = 0,
    reserved: [2]u8 = @splat(0),
    /// On the clock, at pitch 1.
    frames: u64 = 0,
    /// Its own, which `PlayDesc.start_frame` counts.
    source_frames: u64 = 0,
};

/// `FoundryFadeDesc`, 32 bytes.
pub const FadeDesc = extern struct {
    size: u32 = @sizeOf(FadeDesc),
    /// `fade_envelope` or `fade_gain`.
    what: u32 = fade_envelope,
    /// Zero for as soon as it can.
    at: u64 = 0,
    frames: u32 = 0,
    to: f32 = 0,
    curve: u32 = curve_linear,
    stop: Bool = 0,
    reserved: [3]u8 = @splat(0),
};

/// `FoundryListener`, 40 bytes.
pub const Listener = extern struct {
    size: u32 = @sizeOf(Listener),
    position: Vec3 = zero,
    forward: Vec3 = .{ .x = 0, .y = 0, .z = -1 },
    up: Vec3 = .{ .x = 0, .y = 1, .z = 0 },
};

/// `FoundryAudioReport`, 36 bytes.
pub const Report = extern struct {
    size: u32 = @sizeOf(Report),
    voices: u32 = 0,
    stolen: u32 = 0,
    cut: u32 = 0,
    late_starts: u32 = 0,
    underruns: u32 = 0,
    misrouted: u32 = 0,
    dropped: u32 = 0,
    latency: u32 = 0,
};
