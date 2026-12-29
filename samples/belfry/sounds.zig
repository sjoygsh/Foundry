//! What the belfry sounds like: which sound each event plays, the loops that follow the state, the
//! room each is heard in, and the mix.
//!
//! Sound is presentation, as the court's is: it is given a tick's events and copies of the state,
//! and no tick reads anything here (I9). The engine places a spatial voice (ADR-0068); this says
//! where the ears and the source are, and asks one ray whether a wall is between.
const std = @import("std");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const Event = @import("events.zig").Event;
const level_mod = @import("level.zig");
const settings_mod = @import("settings.zig");
const state = @import("state.zig");
const atmosphere = @import("atmosphere.zig");
const View = atmosphere.View;
const ContentId = core.ContentId;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);

/// `belfry:sounds.main`: a sound for each kind of event, by the kind's own name.
pub const SoundSet = struct {
    step: ContentId,
    jump: ContentId,
    land: ContentId,
    rung: ContentId,
    grab: ContentId,
    pull_up: ContentId,
    let_go: ContentId,
    scrape: ContentId,
    lift_weight: ContentId,
    put_down: ContentId,
    fit_weight: ContentId,
    lift_start: ContentId,
    lift_stop: ContentId,
    sexton_step: ContentId,
    sexton_sees: ContentId,
    sexton_loses: ContentId,
    crab_scatter: ContentId,
    tide_stage: ContentId,
    wade: ContentId,
    haul: ContentId,
    won: ContentId,
    caught: ContentId,
    drowned: ContentId,
    lift: ContentId,
    wading: ContentId,
    sea: ContentId,
    wind: ContentId,
    click: ContentId,
    sea_gain: f32,
    sea_far: f32,
    sea_height: f32,
    wind_gain: f32,
    wind_low: f32,
    wind_height: f32,

    pub fn valid(s: SoundSet) bool {
        for ([_]f32{ s.sea_gain, s.sea_far, s.wind_gain, s.wind_low }) |v| if (v < 0 or v > 1) return false;
        return s.sea_height > 0 and s.wind_height > 0;
    }
    /// A kind with no field of its own does not compile.
    pub fn of(s: *const SoundSet, kind: Event.Kind) ContentId {
        return switch (kind) {
            inline else => |k| @field(s, @tagName(k)),
        };
    }
    /// How much of the sea and the wind reaches ears this high, over water this high.
    pub fn seaAt(s: *const SoundSet, above: f32) f32 {
        return s.sea_gain * (1 + (s.sea_far - 1) * std.math.clamp(above / s.sea_height, 0, 1));
    }
    pub fn windAt(s: *const SoundSet, height: f32) f32 {
        return s.wind_gain * (s.wind_low + (1 - s.wind_low) * std.math.clamp(height / s.wind_height, 0, 1));
    }
};

pub const Mix = struct {
    master: ContentId,
    music: ContentId,
    effects: ContentId,
    muffle: ContentId,
    muffle_frequency: f32,
    muffle_fade: f32,
    pub fn valid(m: Mix) bool {
        return m.muffle_frequency >= 20 and m.muffle_frequency <= 20_000 and m.muffle_fade >= 0 and m.muffle_fade <= 10;
    }
};

pub const Space = struct {
    min: Vec3,
    max: Vec3,
    bus: ContentId,
    outside: f32 = 1,
    pub fn valid(s: Space) bool {
        return s.min.x < s.max.x and s.min.y < s.max.y and s.min.z < s.max.z and s.outside >= 0 and s.outside <= 1;
    }
    pub fn holds(s: Space, p: Vec3) bool {
        return p.x >= s.min.x and p.x < s.max.x and p.y >= s.min.y and p.y < s.max.y and p.z >= s.min.z and p.z < s.max.z;
    }
};
const max_spaces = 8;
const Spaces = settings_mod.All(Space, max_spaces);

/// A ray from the ears stops this short of a source, so that what it stands on is not in its way.
const source_margin: f32 = 0.3;
/// The most occlusion changes in a second, so a source passing behind a wall is not cut off.
const occlusion_rate: f32 = 7.5;
/// The most a loop's level changes in a second.
const loop_rate: f32 = 2;
/// The middle of a body, above its feet.
const body_middle: f32 = 0.9;
/// Where the ears are, above the keeper's feet.
const ears_height: f32 = 1.6;

/// Whose sound an event is.
const Heard = enum {
    /// The keeper's own, heard where they are and never placed.
    own,
    /// Something else's, placed.
    placed,
    /// Everywhere.
    all,
};
fn heard(kind: Event.Kind) Heard {
    return switch (kind) {
        .step, .jump, .land, .rung, .grab, .pull_up, .let_go, .wade, .haul, .won => .own,
        .scrape, .lift_weight, .put_down, .fit_weight, .lift_start, .lift_stop, .sexton_step, .sexton_sees, .sexton_loses, .crab_scatter => .placed,
        .tide_stage, .caught, .drowned => .all,
    };
}

/// The sound a surface's record names for a step or a landing on it, if it names one.
pub fn surfaceSound(store: *const data.Store, surface: ContentId, kind: Event.Kind) ?ContentId {
    if (surface.isNone()) return null;
    const Named = struct { step: ?ContentId = @as(?ContentId, null), land: ?ContentId = @as(?ContentId, null) };
    const named = settings_mod.lookup(Named, store, "belfry:surface", surface) catch return null;
    return switch (kind) {
        .step => named.step,
        .land => named.land,
        else => null,
    };
}

/// Every short sound the belfry can play, held for the run, so that the first of each does not
/// stop a tick to be read and decoded. Tracks stream, and are not here.
pub const Shelf = struct {
    held: [max]asset.AssetHandle = undefined,
    len: usize = 0,
    const max = 96;

    pub fn init(gpa: std.mem.Allocator, assets: *asset.Registry, store: *const data.Store, stingers: []const ContentId) Shelf {
        var self: Shelf = .{};
        if (settings_mod.lookup(SoundSet, store, "belfry:sound_set", .fromString("belfry:sounds.main"))) |set| {
            inline for (std.meta.fields(SoundSet)) |f| if (f.type == ContentId) self.take(gpa, assets, @field(set, f.name));
        } else |_| {}
        const Named = struct { step: ?ContentId = @as(?ContentId, null), land: ?ContentId = @as(?ContentId, null) };
        const surfaces = settings_mod.readAll(Named, 16, store, "belfry:surface");
        for (surfaces.slice()) |s| {
            if (s.step) |id| self.take(gpa, assets, id);
            if (s.land) |id| self.take(gpa, assets, id);
        }
        for (stingers) |id| {
            const record = store.lookup(id) orelse continue;
            if (!record.schema.id.eql(asset.music.stinger.id)) continue;
            const stinger = asset.music.decodeStinger(record.fields) catch continue;
            self.take(gpa, assets, stinger.sound);
        }
        return self;
    }
    /// One that will not load is said when it is played.
    fn take(self: *Shelf, gpa: std.mem.Allocator, assets: *asset.Registry, id: ContentId) void {
        if (self.len == max) return;
        self.held[self.len] = assets.acquire(gpa, id) catch return;
        self.len += 1;
    }
    /// While the mixer is still there to take them back.
    pub fn deinit(self: *Shelf, assets: *asset.Registry) void {
        for (self.held[0..self.len]) |handle| assets.release(handle);
        self.* = .{};
    }
};

pub const Sounds = SoundsOf(audio.Mixer);

/// Over any mixer, so that a test can play the real content on a device that makes no sound.
pub fn SoundsOf(comptime M: type) type {
    return struct {
        const Self = @This();

        mixer: ?*M = null,
        store: *const data.Store,
        set: ?SoundSet = null,
        mix: ?Mix = null,
        spaces: Spaces = .{},
        lift_records: []const level_mod.Lift = &.{},
        /// The muffle's slot on the world's bus, and its own values to return to.
        muffle_slot: ?u8 = null,
        muffle_open: asset.mix.Filter = undefined,
        muffled: bool = false,
        placed: [max_placed]Placed = undefined,
        placed_len: usize = 0,
        /// The last voice of each kind.
        last: std.EnumArray(Event.Kind, audio.VoiceHandle) = .initFill(.none),
        sea: Loop = .{},
        wind: Loop = .{},
        wading: Loop = .{},
        lifts: [level_mod.max_lifts]Loop = @splat(.{}),
        steps: u32 = 0,
        /// Asked for, started, refused, and left out because the same was still sounding.
        requested: u32 = 0,
        played: u32 = 0,
        dropped: u32 = 0,
        merged: u32 = 0,

        const max_placed = 16;
        const Source = union(enum) { fixed: Vec3, sexton: u32, lift: u32 };
        const Placed = struct { voice: audio.VoiceHandle, source: Source, occlusion: f32 };
        const Loop = struct { voice: audio.VoiceHandle = .none, gain: f32 = 0, occlusion: f32 = 0 };

        /// `lifts` is borrowed from the level, in slot order.
        pub fn init(mixer: ?*M, store: *const data.Store, lifts: []const level_mod.Lift) Self {
            var self: Self = .{ .mixer = mixer, .store = store, .lift_records = lifts };
            self.set = settings_mod.lookup(SoundSet, store, "belfry:sound_set", .fromString("belfry:sounds.main")) catch blk: {
                log.warn("belfry:sounds.main is missing or invalid; the belfry is silent", .{});
                break :blk null;
            };
            self.spaces = settings_mod.readAll(Space, max_spaces, store, "belfry:space");
            self.useMix();
            return self;
        }

        /// After a reload. Loops go on, unless the set now names other sounds for them.
        pub fn contentChanged(self: *Self, lifts: []const level_mod.Lift) void {
            self.lift_records = lifts;
            const fresh = settings_mod.lookup(SoundSet, self.store, "belfry:sound_set", .fromString("belfry:sounds.main")) catch null;
            if (fresh) |set| {
                const old = self.set;
                self.set = set;
                if (old) |o| if (!o.sea.eql(set.sea) or !o.wind.eql(set.wind) or !o.wading.eql(set.wading) or !o.lift.eql(set.lift)) self.silence();
            } else log.warn("belfry:sounds.main is no longer usable; keeping what it said", .{});
            self.spaces = settings_mod.readAll(Space, max_spaces, self.store, "belfry:space");
            const mixer = self.mixer orelse return;
            const old = self.mix;
            self.mix = null;
            self.muffle_slot = null;
            // A tree of the same root is given its new values, and is built again only if its shape changed.
            const now = settings_mod.lookup(Mix, self.store, "belfry:mix_set", .fromString("belfry:mix.main")) catch null;
            if (old != null and now != null and old.?.master.eql(now.?.master)) {
                mixer.contentChanged() catch |err| log.warn("the mix did not follow its records ({t}); it plays on as it was", .{err});
                self.adopt(now.?);
            } else self.useMix();
            // Said again to the filter, which the records have just set to what it is unpaused.
            self.muffled = false;
        }

        /// Without its buses the belfry mixes flat, and says so once.
        fn useMix(self: *Self) void {
            const m = settings_mod.lookup(Mix, self.store, "belfry:mix_set", .fromString("belfry:mix.main")) catch {
                log.warn("belfry:mix.main is missing or invalid; the belfry mixes with no buses", .{});
                return;
            };
            const mixer = self.mixer orelse return;
            mixer.useMix(m.master) catch |err| {
                log.warn("the mix {f} is refused ({t}); the belfry mixes with no buses", .{ m.master, err });
                return;
            };
            self.adopt(m);
        }

        /// A mix the mixer has, and where its muffle is.
        fn adopt(self: *Self, m: Mix) void {
            self.mix = m;
            const bus_record = self.store.lookup(m.effects) orelse return;
            const muffle = self.store.lookup(m.muffle) orelse return;
            if (!bus_record.schema.id.eql(asset.mix.bus.id)) return;
            const bus = asset.mix.decodeBus(bus_record.fields) catch return;
            const effect = asset.mix.decodeEffect(muffle.schema.id, muffle.fields) catch return;
            if (effect != .filter) return;
            self.muffle_open = effect.filter;
            for (bus.effects(), 0..) |id, i| if (id.eql(m.muffle)) {
                self.muffle_slot = @intCast(i);
            };
        }

        /// 0 to 1 each, ramped so that a held slider does not crackle.
        pub fn setVolumes(self: *Self, master: f32, music: f32, effects: f32) void {
            const mixer = self.mixer orelse return;
            mixer.setMasterGain(master);
            const m = self.mix orelse return;
            const frames = mixer.info.sample_rate / 50;
            mixer.setBusGain(m.music, music, frames);
            mixer.setBusGain(m.effects, effects, frames);
        }

        fn setPaused(self: *Self, paused: bool) void {
            if (paused == self.muffled) return;
            self.muffled = paused;
            const mixer = self.mixer orelse return;
            const m = self.mix orelse return;
            const slot = self.muffle_slot orelse return;
            var filter = self.muffle_open;
            if (paused) filter.frequency = @min(filter.frequency, m.muffle_frequency);
            mixer.setEffect(m.effects, slot, .{ .filter = filter }, @intFromFloat(@round(m.muffle_fade * @as(f32, @floatFromInt(mixer.info.sample_rate)))));
        }

        fn start(self: *Self, sound: ContentId, params: audio.PlayParams) audio.VoiceHandle {
            const mixer = self.mixer orelse return .none;
            self.requested += 1;
            const voice = mixer.play(sound, params) catch |err| {
                self.dropped += 1;
                log.warn("sound {f} not played ({t})", .{ sound, err });
                return .none;
            };
            self.played += 1;
            return voice;
        }

        /// The room a place is in, or null in the open.
        pub fn spaceAt(self: *const Self, at: Vec3) ?*const Space {
            for (self.spaces.items[0..self.spaces.len]) |*s| if (s.holds(at)) return s;
            return null;
        }
        /// The bus a sound made here goes through; none is its record's own, the yard's.
        fn busAt(self: *const Self, at: Vec3) ?ContentId {
            if (self.mix == null) return null;
            return (self.spaceAt(at) orelse return null).bus;
        }

        /// The sound this event plays.
        pub fn soundOf(self: *const Self, event: Event) ?ContentId {
            const set = &(self.set orelse return null);
            return surfaceSound(self.store, event.surface, event.kind) orelse set.of(event.kind);
        }

        /// One tick's events.
        pub fn onEvents(self: *Self, events: []const Event, view: *const View) void {
            const mixer = self.mixer orelse return;
            for (events) |said| {
                const event = atmosphere.shown(said, view);
                const sound = self.soundOf(event) orelse return;
                // A tick may say these for as long as they go on.
                if ((event.kind == .scrape or event.kind == .wade) and mixer.isPlaying(self.last.get(event.kind))) {
                    self.merged += 1;
                    continue;
                }
                const voice = switch (heard(event.kind)) {
                    .own => self.start(sound, .{ .pitch = if (event.kind == .step) self.stride() else 1, .bus = self.busAt(middle(view.keeper)) }),
                    .all => self.start(sound, .{}),
                    .placed => self.place(sound, switch (event.kind) {
                        .sexton_step, .sexton_sees, .sexton_loses => .{ .sexton = event.slot },
                        .lift_start, .lift_stop => .{ .lift = event.slot },
                        else => .{ .fixed = event.position },
                    }, event.position, view),
                };
                self.last.set(event.kind, voice);
            }
        }

        /// Footsteps are never quite the same twice.
        fn stride(self: *Self) f32 {
            const pitches = [_]f32{ 1, 1.05, 0.96, 1.02, 0.93 };
            self.steps +%= 1;
            return pitches[self.steps % pitches.len];
        }

        fn place(self: *Self, sound: ContentId, source: Source, position: Vec3, view: *const View) audio.VoiceHandle {
            const at = self.whereIs(source, view) orelse position;
            const voice = self.start(sound, .{ .position = at, .bus = self.busAt(at) });
            // Past the bound it plays on where it began.
            if (!voice.isNone() and self.placed_len < max_placed) {
                self.placed[self.placed_len] = .{ .voice = voice, .source = source, .occlusion = -1 };
                self.placed_len += 1;
            }
            return voice;
        }

        fn whereIs(self: *const Self, source: Source, view: *const View) ?Vec3 {
            switch (source) {
                .fixed => |at| return at,
                .sexton => |slot| for (view.sextons) |s| if (s.slot == slot) return s.feet.add(.init(0, body_middle, 0)),
                .lift => |slot| for (view.lifts) |l| if (l.slot == slot and slot < self.lift_records.len) {
                    return self.lift_records[slot].position.add(.init(0, l.height + body_middle, 0));
                },
            }
            return null;
        }

        /// Once a frame, before the mixer's update: the ears, what moved, and the loops. `level`
        /// is the layers a wall is on, and `camera` the way the ears face.
        pub fn frame(self: *Self, world: ?*physics.World, level: u32, camera: Quat, view: *const View, dt: f32) void {
            const mixer = self.mixer orelse return;
            const set = &(self.set orelse return);
            const ears = earsOf(view.keeper);
            mixer.setListener(.{ .position = ears, .forward = camera.rotate(.forward), .up = camera.rotate(.up) });
            self.setPaused(view.phase() == .paused);

            var i: usize = 0;
            while (i < self.placed_len) {
                const p = &self.placed[i];
                if (!mixer.isPlaying(p.voice)) {
                    self.placed_len -= 1;
                    self.placed[i] = self.placed[self.placed_len];
                    continue;
                }
                i += 1;
                const at = self.whereIs(p.source, view) orelse continue;
                follow(mixer, p.voice, &p.occlusion, at, occluded(world, level, ears, at), dt);
            }

            const outside = if (self.spaceAt(ears)) |s| s.outside else 1;
            self.hold(&self.sea, set.sea, set.seaAt(ears.y - view.rules.water) * outside, .{}, dt);
            self.hold(&self.wind, set.wind, set.windAt(ears.y) * outside, .{}, dt);
            const k = view.keeper;
            const wades = view.phase() == .playing and view.rules.water > k.feet.y + 0.05 and Vec3.init(k.velocity.x, 0, k.velocity.z).length() > 0.2;
            self.hold(&self.wading, set.wading, if (wades) 1 else 0, .{ .bus = self.busAt(middle(k)) }, dt);
            for (&self.lifts, 0..) |*loop, slot| {
                const lift = for (view.lifts) |l| {
                    if (l.slot == slot) break l;
                } else null;
                const at = self.whereIs(.{ .lift = @intCast(slot) }, view);
                const share = if (lift != null and at != null) std.math.clamp(@abs(lift.?.speed) / self.lift_records[slot].speed, 0, 1) else 0;
                const wall = if (share > 0) occluded(world, level, ears, at.?) else 0;
                self.hold(loop, set.lift, share, .{ .position = at, .occlusion = wall, .bus = if (at) |p| self.busAt(p) else null }, dt);
                if (loop.voice.isNone()) continue;
                if (at) |p| follow(mixer, loop.voice, &loop.occlusion, p, wall, dt);
                mixer.setPitch(loop.voice, 0.7 + 0.3 * share);
            }
        }

        /// Moves a loop toward `target`, starting it from silence and ending it there.
        fn hold(self: *Self, loop: *Loop, sound: ContentId, target: f32, params: audio.PlayParams, dt: f32) void {
            const mixer = self.mixer.?;
            const playing = !loop.voice.isNone() and mixer.isPlaying(loop.voice);
            if (!playing) loop.* = .{ .occlusion = params.occlusion };
            if (target <= 0 and !playing) return;
            const was = loop.gain;
            loop.gain = toward(was, target, loop_rate * dt);
            if (!playing) {
                var p = params;
                p.looping = true;
                p.gain = loop.gain;
                loop.voice = self.start(sound, p);
            } else if (loop.gain == 0) {
                mixer.stop(loop.voice);
                loop.* = .{};
            } else if (loop.gain != was) mixer.setGain(loop.voice, loop.gain);
        }

        pub fn click(self: *Self) void {
            if (self.set) |set| _ = self.start(set.click, .{});
        }

        /// The loops start again from the state at the next frame.
        pub fn silence(self: *Self) void {
            const mixer = self.mixer orelse return;
            for (self.placed[0..self.placed_len]) |p| mixer.stop(p.voice);
            self.placed_len = 0;
            var it = self.last.iterator();
            while (it.next()) |entry| if (!entry.value.isNone()) mixer.stop(entry.value.*);
            self.last = .initFill(.none);
            for ([_]*Loop{ &self.sea, &self.wind, &self.wading }) |loop| end(mixer, loop);
            for (&self.lifts) |*loop| end(mixer, loop);
        }
        fn end(mixer: *M, loop: *Loop) void {
            if (!loop.voice.isNone()) mixer.stop(loop.voice);
            loop.* = .{};
        }

        pub fn report(self: *const Self) void {
            log.info("sounds: {d} asked for, {d} played, {d} dropped, {d} merged; {d} command(s) dropped", .{ self.requested, self.played, self.dropped, self.merged, if (self.mixer) |m| m.commandsDropped() else 0 });
        }

        fn follow(mixer: *M, voice: audio.VoiceHandle, occlusion: *f32, at: Vec3, wall: f32, dt: f32) void {
            // A new voice is as muffled as it should be at once.
            occlusion.* = if (occlusion.* < 0) wall else toward(occlusion.*, wall, occlusion_rate * dt);
            mixer.setPosition(voice, at);
            mixer.setOcclusion(voice, occlusion.*);
        }
    };
}

fn middle(k: state.Keeper) Vec3 {
    return k.feet.add(k.up.scale(body_middle));
}
pub fn earsOf(k: state.Keeper) Vec3 {
    return k.feet.add(k.up.scale(ears_height));
}
fn toward(from: f32, to: f32, most: f32) f32 {
    return from + std.math.clamp(to - from, -most, most);
}

/// 1 when a wall is between the ears and the source, by one ray, and otherwise 0.
fn occluded(world: ?*physics.World, level: u32, ears: Vec3, source: Vec3) f32 {
    const delta = source.sub(ears);
    const distance = delta.length();
    if (!std.math.isFinite(distance) or distance <= source_margin) return 0;
    const hit = (world orelse return 0).raycast(ears, delta.scale(1 / distance), distance - source_margin, .{ .mask = level }) catch return 0;
    return if (hit != null) 1 else 0;
}
