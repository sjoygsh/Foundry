//! v10's sound, mix and music (`docs/design/public-api-v10.md` §9).
//!
//! **A sound is its mod's own and needs no grant; the mix and the music are everybody's,** so
//! those need a hold (ADR-0105). What a holder sets stands beside what the game sets and never
//! over it (`audio.Mixer`'s held mix, `audio.Music`'s held music), which is what lets a hold end
//! with nothing for the game to do.
//!
//! **Everything here is presentation.** A call that starts or changes a sound works in a system;
//! one that reads the clock, or anything that follows the device, is refused there.

const std = @import("std");
const asset = @import("asset");
const audio = @import("audio");
const mod = @import("mod");

const a = @import("audio_types.zig");
const calls_audio = @import("calls_audio.zig");
const calls_policy = @import("calls_policy.zig");
const calls_public3d = @import("calls_public3d.zig");
const types = @import("types.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Mod = types.Mod;
const Result = types.Result;
const Voice = types.Voice;
const failure = calls_audio.playFailure;

/// The longest fade the music's calls take, in seconds: what a playlist's record may ask for.
const max_seconds: f32 = asset.music.max_seconds;

/// Whether `value` is within `lo` to `hi`. Written so a NaN is not.
fn within(value: f32, lo: f32, hi: f32) bool {
    return value >= lo and value <= hi;
}

fn given(id: ContentId) ?ContentId {
    return if (id.isNone()) null else id;
}

fn optional(frame: u64) ?u64 {
    return if (frame == 0) null else frame;
}

pub fn Of(comptime H: type) type {
    return struct {
        const Owners = calls_public3d.Of(H);
        const M = @typeInfo(@typeInfo(@FieldType(H, "mixer")).optional.child).pointer.child;
        const Music = @typeInfo(@typeInfo(@FieldType(H, "music")).optional.child).pointer.child;

        // -- the clock, and sounds -----------------------------------------------------

        pub fn audioClock(out: ?*a.Clock) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const mixer = switch (watched(dst.size == @sizeOf(a.Clock))) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            dst.* = .{ .rate = mixer.info.sample_rate, .frame = mixer.clock() };
            return .ok;
        }

        const Watched = union(enum) { mixer: *M, refused: Result };

        /// The mixer, for a call whose answer follows the device.
        fn watched(sized: bool) Watched {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const mixer = h.mixer orelse return .{ .refused = .unavailable };
            if (H.inSystem()) return .{ .refused = .refused };
            return if (sized) .{ .mixer = mixer } else .{ .refused = .invalid_argument };
        }

        pub fn audioSoundInfo(sound: ContentId, out: ?*a.SoundInfo) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const mixer = switch (watched(dst.size == @sizeOf(a.SoundInfo) and !sound.isNone())) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            const info = mixer.soundInfo(sound) catch |err| return failure(err);
            dst.* = .{
                .streamed = types.boolOut(info.streamed),
                .loops = types.boolOut(info.loops),
                .frames = info.frames,
                .source_frames = info.source_frames,
            };
            return .ok;
        }

        pub fn audioReport(out: ?*a.Report) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const mixer = switch (watched(dst.size == @sizeOf(a.Report))) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            dst.* = .{
                .voices = mixer.activeVoices(),
                .stolen = mixer.stolen(),
                .cut = mixer.cutSteals(),
                .late_starts = mixer.lateStarts(),
                .underruns = mixer.underruns(),
                .misrouted = mixer.misrouted(),
                .dropped = mixer.commandsDropped(),
                .latency = mixer.mixerLatency(),
            };
            return .ok;
        }

        pub fn audioPlayEx(self: Mod, desc: ?*const a.PlayDesc, out: ?*Voice) callconv(.c) Result {
            const d = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const mixer = h.mixer orelse return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            var params = paramsOf(d.*) orelse return .invalid_argument;
            params.owner = self.bits;
            // A bus the game's mix leaves out plays on the root, as a sound record's own does. One
            // that is no bus at all is a mistake to hear about.
            if (params.bus) |bus| if (!isBus(mixer, bus)) return .not_found;
            if (!h.hasRoom(self, .voices, 1)) return .limit;
            dst.* = .wrap(mixer.play(d.sound, params) catch |err| return failure(err));
            return .ok;
        }

        fn isBus(mixer: *const M, id: ContentId) bool {
            const record = mixer.assets.store.lookup(id) orelse return false;
            return record.schema_id.eql(asset.mix.bus.id);
        }

        pub fn audioVoiceState(voice: Voice, out: ?*a.VoiceState) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const mixer = switch (watched(dst.size == @sizeOf(a.VoiceState))) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            const handle = voice.unwrap(audio.VoiceHandle);
            const status = Owners.owner(H.current().?, mixer.ownerOf(handle));
            if (status != .ok) return status;
            const at = mixer.startedAt(handle);
            dst.* = .{ .started = types.boolOut(at != null), .started_at = at orelse 0 };
            return .ok;
        }

        const Own = union(enum) { ok: struct { *M, audio.VoiceHandle }, refused: Result };

        /// The caller's own voice, to change.
        fn own(voice: Voice) Own {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const mixer = h.mixer orelse return .{ .refused = .unavailable };
            const handle = voice.unwrap(audio.VoiceHandle);
            const status = Owners.owner(h, mixer.ownerOf(handle));
            return if (status == .ok) .{ .ok = .{ mixer, handle } } else .{ .refused = status };
        }

        pub fn audioVoiceSetPosition(voice: Voice, position: ?*const @import("public3d_types.zig").Vec3) callconv(.c) Result {
            const p = position orelse return .invalid_argument;
            const mixer, const handle = switch (own(voice)) {
                .ok => |found| found,
                .refused => |result| return result,
            };
            if (!vec(p.*).isFinite()) return .invalid_argument;
            return if (mixer.setPositionChecked(handle, vec(p.*))) .ok else .unsupported;
        }

        pub fn audioVoiceSetOcclusion(voice: Voice, amount: f32) callconv(.c) Result {
            const mixer, const handle = switch (own(voice)) {
                .ok => |found| found,
                .refused => |result| return result,
            };
            if (!within(amount, 0, 1)) return .invalid_argument;
            return if (mixer.setOcclusionChecked(handle, amount)) .ok else .unsupported;
        }

        pub fn audioVoiceFade(voice: Voice, desc: ?*const a.FadeDesc) callconv(.c) Result {
            const d = desc orelse return .invalid_argument;
            const mixer, const handle = switch (own(voice)) {
                .ok => |found| found,
                .refused => |result| return result,
            };
            if (d.size != @sizeOf(a.FadeDesc) or !std.mem.allEqual(u8, &d.reserved, 0)) return .invalid_argument;
            const curve: audio.Curve = switch (d.curve) {
                a.curve_linear => .linear,
                a.curve_equal_power => .equal_power,
                else => return .invalid_argument,
            };
            const stop = types.boolIn(d.stop);
            const sent = switch (d.what) {
                a.fade_envelope => blk: {
                    if (!within(d.to, 0, 1)) return .invalid_argument;
                    break :blk mixer.fadeChecked(handle, .{ .at = optional(d.at), .frames = d.frames, .to = d.to, .curve = curve, .stop = stop });
                },
                a.fade_gain => blk: {
                    if (!within(d.to, 0, max_gain) or curve != .linear or stop) return .invalid_argument;
                    break :blk mixer.fadeGainAtChecked(handle, optional(d.at), d.to, d.frames);
                },
                else => return .invalid_argument,
            };
            return if (sent) .ok else .limit;
        }

        // -- the mix, under its hold ---------------------------------------------------

        const Holding = union(enum) { mixer: *M, refused: Result };

        fn holding(self: Mod, grant: mod.Grant) Result {
            const h = H.current().?;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            return if (h.hasHold(self, grant)) .ok else .refused;
        }

        fn mixOf(self: Mod) Holding {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const mixer = h.mixer orelse return .{ .refused = .unavailable };
            const status = holding(self, .mix);
            return if (status == .ok) .{ .mixer = mixer } else .{ .refused = status };
        }

        pub fn audioListenerSet(self: Mod, listener: ?*const a.Listener) callconv(.c) Result {
            const mixer = switch (mixOf(self)) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            const l = listener orelse {
                mixer.holdListener(null) catch unreachable;
                return .ok;
            };
            if (l.size != @sizeOf(a.Listener)) return .invalid_argument;
            mixer.holdListener(.{ .position = vec(l.position), .forward = vec(l.forward), .up = vec(l.up) }) catch |err| return mixFailure(err);
            return .ok;
        }

        pub fn audioBusSetGain(self: Mod, bus: ContentId, gain: f32, frames: u32) callconv(.c) Result {
            const mixer = switch (mixOf(self)) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            if (!within(gain, 0, max_gain)) return .invalid_argument;
            mixer.holdBusGain(bus, gain, frames) catch |err| return mixFailure(err);
            return .ok;
        }

        pub fn audioEffectSet(self: Mod, bus: ContentId, slot: u32, effect: ContentId, frames: u32) callconv(.c) Result {
            const mixer = switch (mixOf(self)) {
                .mixer => |m| m,
                .refused => |result| return result,
            };
            const value: ?asset.mix.Effect = if (given(effect)) |id| blk: {
                const record = mixer.assets.store.lookup(id) orelse return .not_found;
                break :blk asset.mix.decodeEffect(record.schema_id, record.fields) catch return .invalid_argument;
            } else null;
            mixer.holdEffect(bus, slot, value, frames) catch |err| return mixFailure(err);
            return .ok;
        }

        // -- the music, under its hold -------------------------------------------------

        const Conducting = union(enum) { music: *Music, refused: Result };

        fn musicOf(self: Mod) Conducting {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const music = h.music orelse return .{ .refused = .unavailable };
            const status = holding(self, .music);
            return if (status == .ok) .{ .music = music } else .{ .refused = status };
        }

        pub fn musicPlay(self: Mod, playlist: ContentId) callconv(.c) Result {
            const music = switch (musicOf(self)) {
                .music => |m| m,
                .refused => |result| return result,
            };
            music.holdPlay(playlist) catch |err| return failure(err);
            return .ok;
        }

        pub fn musicStop(self: Mod, fade: f32) callconv(.c) Result {
            const music = switch (musicOf(self)) {
                .music => |m| m,
                .refused => |result| return result,
            };
            if (!within(fade, 0, max_seconds)) return .invalid_argument;
            music.holdStop(fade) catch |err| return failure(err);
            return .ok;
        }

        pub fn musicStinger(self: Mod, stinger: ContentId) callconv(.c) Result {
            const music = switch (musicOf(self)) {
                .music => |m| m,
                .refused => |result| return result,
            };
            music.holdStinger(stinger) catch |err| return failure(err);
            return .ok;
        }

        pub fn musicSetGain(self: Mod, gain: f32, fade: f32) callconv(.c) Result {
            const music = switch (musicOf(self)) {
                .music => |m| m,
                .refused => |result| return result,
            };
            if (!within(gain, 0, max_gain) or !within(fade, 0, max_seconds)) return .invalid_argument;
            music.holdGain(gain, fade);
            return .ok;
        }

        pub fn musicCurrent(self: Mod, out: ?*ContentId) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const music = switch (musicOf(self)) {
                .music => |m| m,
                .refused => |result| return result,
            };
            if (H.inSystem()) return .refused;
            dst.* = music.heard() orelse .none;
            return .ok;
        }
    };
}

/// The most any gain here may be: a bus record's own bound.
const max_gain: f32 = asset.mix.max_bus_gain;

fn vec(v: @import("public3d_types.zig").Vec3) @import("core").math.Vec3 {
    return @bitCast(v);
}

/// What a play asks of the mixer, or null for a value out of its range.
fn paramsOf(d: a.PlayDesc) ?audio.PlayParams {
    if (d.size != @sizeOf(a.PlayDesc) or !std.mem.allEqual(u8, &d.reserved, 0) or d.sound.isNone()) return null;
    if (d.priority < a.priority_default or d.priority > asset.mix.max_priority) return null;
    if (!within(d.gain, 0, max_gain) or !within(d.envelope, 0, 1)) return null;
    if (!within(d.pan, -1, 1) or !within(d.occlusion, 0, 1)) return null;
    if (!(d.pitch > 0) or !std.math.isFinite(d.pitch)) return null;
    const spatial = types.boolIn(d.spatial);
    if (spatial and !vec(d.position).isFinite()) return null;
    return .{
        .gain = d.gain,
        .pan = d.pan,
        .pitch = d.pitch,
        .looping = types.boolIn(d.looping),
        .start_at = optional(d.start_at),
        .envelope = d.envelope,
        .start_frame = d.start_frame,
        .position = if (spatial) vec(d.position) else null,
        .attenuation = if (spatial) given(d.attenuation) else null,
        .occlusion = d.occlusion,
        .priority = if (d.priority == a.priority_default) null else @intCast(d.priority),
        .bus = given(d.bus),
    };
}

fn mixFailure(err: audio.HoldError) Result {
    return switch (err) {
        error.InvalidValue, error.WrongEffect => .invalid_argument,
        error.NoSuchBus, error.NoSuchEffect => .not_found,
        error.CommandQueueFull => .limit,
    };
}
