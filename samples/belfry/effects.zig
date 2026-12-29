//! What moves in the air: spray, drips, sparks, dust and splashes, as `foundry:particle_emitter`
//! records run by `render3d.Particles`; and the lamps' flicker and the bell's swing.
//!
//! `belfry:effects.main` says what stands where and what each event starts. All of it follows the
//! state and is followed by nothing (I9): its ticks are its own, and a save knows none of it.
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const render3d = @import("render3d");
const Event = @import("events.zig").Event;
const figure = @import("figure.zig");
const level_mod = @import("level.zig");
const settings_mod = @import("settings.zig");
const state = @import("state.zig");
const atmosphere = @import("atmosphere.zig");
const View = atmosphere.View;
const ContentId = core.ContentId;
const List = settings_mod.List;
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);
const turn = 2 * std.math.pi;

pub const max_placed = 32;
pub const max_events = 16;
/// How many of one event's effect can be in the air at once; the oldest is moved.
const copies = 3;

pub const EffectSet = struct {
    placed: List(Placed, max_placed),
    on: List(On, max_events),
    flicker: f32,
    flicker_rate: f32,
    swing: f32,
    swing_seconds: f32,
    rest_seconds: f32,

    pub const Placed = struct { emitter: ContentId, position: Vec3, yaw: f32 = 0, afloat: bool = false, until: ?f32 = @as(?f32, null) };
    pub const On = struct { event: []const u8, emitter: ContentId, at: ?Vec3 = @as(?Vec3, null) };

    pub fn valid(s: EffectSet) bool {
        return s.flicker >= 0 and s.flicker <= 1 and s.flicker_rate >= 0 and s.flicker_rate <= 60 and
            @abs(s.swing) <= std.math.pi and s.swing_seconds >= 0.1 and s.rest_seconds >= 0.1;
    }
    pub fn find(store: *const data.Store) ?EffectSet {
        return settings_mod.lookup(EffectSet, store, "belfry:effect_set", .fromString("belfry:effects.main")) catch {
            log.warn("belfry:effects.main is missing or invalid; nothing is in the air", .{});
            return null;
        };
    }
};

const Standing = struct { handle: render3d.ParticleEmitterHandle, place: EffectSet.Placed, playing: bool = true };
const Started = struct {
    kind: Event.Kind,
    at: ?Vec3,
    handles: [copies]render3d.ParticleEmitterHandle,
    next: usize = 0,
};

pub const Effects = struct {
    particles: render3d.Particles,
    standing: [max_placed]Standing = undefined,
    standing_len: usize = 0,
    started: [max_events]Started = undefined,
    started_len: usize = 0,
    /// While the records are read again: what stood, and which of it still does.
    kept: ?struct { were: []const Standing, keep: []bool } = null,
    /// Its own, and never the game's: a load may set that one back, and this only goes on.
    ticks: u64 = 0,
    set: ?EffectSet = null,
    bell: Bell = .{},
    ring_seconds: f32 = 3,
    seconds: f32 = 0,
    /// Records named and not made, for a run's last line.
    missing: u32 = 0,
    peak: u32 = 0,

    pub fn init(gpa: std.mem.Allocator, renderer: *render3d.Renderer, content: *render3d.Content, store: *const data.Store) !Effects {
        var self: Effects = .{ .particles = try .init(gpa, renderer, content, .default) };
        errdefer self.particles.deinit();
        try self.read(store);
        return self;
    }

    /// The records again, in the same particles, where mods' own emitters are too. What stands is where it was if
    /// its place did not change; what an event had started is gone.
    pub fn contentChanged(self: *Effects, store: *const data.Store, view: *const View) !void {
        try self.particles.contentChanged();
        const before = self.standing;
        const were = before[0..self.standing_len];
        for (self.started[0..self.started_len]) |s| for (s.handles) |h| self.particles.destroy(h) catch {};
        self.standing_len = 0;
        self.started_len = 0;
        self.missing = 0;
        // Made after the old are gone, so that the two never need room together.
        var kept: [max_placed]bool = @splat(false);
        const set = EffectSet.find(store);
        for (were, kept[0..were.len]) |s, *keep| {
            keep.* = if (set) |n| for (n.placed.slice()) |p| {
                if (std.meta.eql(p, s.place)) break true;
            } else false else false;
            if (!keep.*) self.particles.destroy(s.handle) catch {};
        }
        self.kept = .{ .were = were, .keep = kept[0..were.len] };
        defer self.kept = null;
        try self.read(store);
        const water = view.rules.water;
        for (self.standing[0..self.standing_len]) |*s| {
            s.playing = water < (s.place.until orelse s.place.position.y);
            if (!s.playing) self.particles.stop(s.handle) catch {};
        }
    }

    fn read(self: *Effects, store: *const data.Store) !void {
        const Rules = struct { ring_seconds: f32 };
        if (settings_mod.lookup(Rules, store, "belfry:rules", .fromString("belfry:rules.main"))) |r| self.ring_seconds = @max(r.ring_seconds, 0.1) else |_| {}
        self.set = EffectSet.find(store);
        const set = &(self.set orelse return);
        for (set.placed.slice(), 0..) |p, i| {
            const handle = self.standingAt(p) orelse try self.make(p.emitter, placeOf(p, 0), i) orelse continue;
            self.standing[self.standing_len] = .{ .handle = handle, .place = p };
            self.standing_len += 1;
        }
        each: for (set.on.slice(), 0..) |on, i| {
            const kind = std.meta.stringToEnum(Event.Kind, on.event) orelse {
                log.warn("no event is called '{s}'; {f} is left out", .{ on.event, on.emitter });
                self.missing += 1;
                continue;
            };
            var made: Started = .{ .kind = kind, .at = on.at, .handles = undefined };
            for (&made.handles, 0..) |*handle, n| {
                handle.* = try self.make(on.emitter, .identity, max_placed + i * copies + n) orelse continue :each;
                self.particles.stop(handle.*) catch {};
            }
            self.started[self.started_len] = made;
            self.started_len += 1;
        }
    }
    /// The emitter that already stands where `p` says, once: two may stand alike.
    fn standingAt(self: *Effects, p: EffectSet.Placed) ?render3d.ParticleEmitterHandle {
        const kept = &(self.kept orelse return null);
        for (kept.were, kept.keep) |s, *keep| if (keep.* and std.meta.eql(p, s.place)) {
            keep.* = false;
            return s.handle;
        };
        return null;
    }
    /// `stream` keeps two of one record from being the same.
    fn make(self: *Effects, id: ContentId, transform: Mat4, stream: usize) !?render3d.ParticleEmitterHandle {
        return self.particles.create(.{ .emitter = id, .transform = transform, .stream = stream }) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            log.warn("emitter {f} is left out ({t})", .{ id, err });
            self.missing += 1;
            return null;
        };
    }
    pub fn deinit(self: *Effects) void {
        self.particles.deinit();
        self.* = undefined;
    }

    fn placeOf(p: EffectSet.Placed, water: f32) Mat4 {
        const at = if (p.afloat) p.position.add(.init(0, water, 0)) else p.position;
        return Mat4.trs(at, Quat.fromAxisAngle(.up, p.yaw), .one);
    }

    /// After each of the game's ticks. A pause holds everything where it is.
    pub fn tick(self: *Effects, events: []const Event, view: *const View, dt: f32, jobs: core.Jobs) void {
        const water = view.rules.water;
        if (view.phase() == .paused) return;
        for (events) |said| for (self.started[0..self.started_len]) |*s| {
            const event = atmosphere.shown(said, view);
            if (s.kind != event.kind) continue;
            var at = s.at orelse event.position;
            if (event.kind == .wade) at.y = @max(at.y, water);
            const handle = s.handles[s.next];
            s.next = (s.next + 1) % copies;
            // Stopped first, so that its timeline begins again.
            self.particles.stop(handle) catch {};
            self.particles.setTransform(handle, Mat4.translation(at)) catch continue;
            self.particles.play(handle) catch {};
        };
        for (self.standing[0..self.standing_len]) |*s| {
            const dry = water < (s.place.until orelse s.place.position.y);
            if (s.place.afloat) self.particles.setTransform(s.handle, placeOf(s.place, water)) catch {};
            if (dry == s.playing) continue;
            s.playing = dry;
            (if (dry) self.particles.play(s.handle) else self.particles.stop(s.handle)) catch {};
        }
        if (self.set) |*set| self.bell.step(set, self.ring_seconds, view, dt);
        self.seconds = @mod(self.seconds + dt, 3600);
        self.ticks += 1;
        self.particles.step(self.ticks, dt, jobs) catch |err| log.warn("the particles did not step ({t})", .{err});
    }

    /// After a load: what was in the air belongs to the game before it.
    pub fn clear(self: *Effects) void {
        for (self.started[0..self.started_len]) |s| for (s.handles) |h| {
            self.particles.stop(h) catch {};
            self.particles.clear(h) catch {};
        };
        self.bell = .{};
    }

    /// Outside the frame's window, for its view.
    pub fn prepare(self: *Effects, frame: render3d.FrameView, jobs: core.Jobs) void {
        self.particles.prepare(frame, jobs) catch |err| log.warn("the particles are not drawn ({t})", .{err});
        self.peak = @max(self.peak, self.live());
    }
    pub fn draw(self: *Effects) !void {
        try self.particles.draw();
    }
    pub fn live(self: *Effects) u32 {
        var total: u32 = 0;
        for (self.standing[0..self.standing_len]) |s| total += self.particles.liveCount(s.handle) orelse 0;
        for (self.started[0..self.started_len]) |s| for (s.handles) |h| {
            total += self.particles.liveCount(h) orelse 0;
        };
        return total;
    }

    /// A light as it burns this frame. Only a flame flickers: the sun does not. `which` keeps two
    /// lamps from wavering together, and is the light's place in whatever list it came from.
    pub fn burning(self: *const Effects, light: render3d.Light, which: usize) render3d.Light {
        const set = &(self.set orelse return light);
        if (light.kind != .point) return light;
        var out = light;
        out.intensity *= 1 - set.flicker * waver(self.seconds * set.flicker_rate, which);
        return out;
    }

    /// The bell and the rope, on top of what the game placed.
    pub fn place(self: *const Effects, view: *const View, dt: f32, places: *level_mod.Places) void {
        const set = &(self.set orelse return);
        places.bell_swing = self.bell.angle(set);
        places.rope_drop = figure.haulDrop(view.keeper, dt);
    }

    pub fn report(self: *const Effects) void {
        log.info("effects: {d} standing, {d} started by events, {d} missing; {d} particles at most", .{ self.standing_len, self.started_len, self.missing, self.peak });
    }
};

/// Smooth noise from 0 to 1, a value a unit of `at`.
fn waver(at: f32, which: usize) f32 {
    const whole = @floor(at);
    const f = at - whole;
    const n: u32 = @intFromFloat(whole);
    const a = grain(n, which);
    return a + (grain(n +% 1, which) - a) * f * f * (3 - 2 * f);
}
fn grain(n: u32, which: usize) f32 {
    var x = n *% 0x9E3779B1 +% @as(u32, @truncate(which)) *% 0x85EBCA77;
    x = (x ^ (x >> 15)) *% 0x2C1B3C6D;
    x = (x ^ (x >> 12)) *% 0x297A2D39;
    return @as(f32, @floatFromInt((x ^ (x >> 15)) >> 8)) / (1 << 24);
}

/// The bell's own weight: it takes the whole haul to swing it far, and longer to come to rest.
pub const Bell = struct {
    /// 0 to 1 of the record's swing.
    reach: f32 = 0,
    /// Turns.
    phase: f32 = 0,

    fn step(self: *Bell, set: *const EffectSet, ring_seconds: f32, view: *const View, dt: f32) void {
        const hauled = view.phase() == .playing and view.keeper.mode == @intFromEnum(state.Mode.ring);
        self.reach = std.math.clamp(self.reach + if (hauled) dt / ring_seconds else -dt / set.rest_seconds, 0, 1);
        self.phase = if (self.reach == 0) 0 else @mod(self.phase + dt / set.swing_seconds, 1);
    }
    pub fn angle(self: Bell, set: *const EffectSet) f32 {
        return set.swing * self.reach * @sin(turn * self.phase);
    }
};
