//! What the belfry's music does: calm, pressed by the tide, or chased, a stinger for a weight
//! fitted, for being seen and for an ending, and quieter while paused.
//!
//! Presentation, as `sounds.zig` is: it reads the state, and no tick reads it (I9). What plays is
//! `belfry:music.main`'s to say, so a mod changes the music with no code.
const std = @import("std");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const data = @import("data");
const Event = @import("events.zig").Event;
const settings_mod = @import("settings.zig");
const state = @import("state.zig");
const View = @import("atmosphere.zig").View;
const ContentId = core.ContentId;
const log = core.log.scoped(.belfry);

/// The streams the mixer opens. Only music streams, and a quick restart holds the tracks that are
/// fading out under the new ones, as in the court.
pub const streams: u32 = 8;

pub const MusicSet = struct {
    title: ContentId,
    calm: ContentId,
    pressed: ContentId,
    chased: ContentId,
    fit: ContentId,
    seen: ContentId,
    won: ContentId,
    lost: ContentId,
    press_distance: f32,
    hold: f32,
    pause_gain: f32,
    pause_fade: f32,
    ending_fade: f32,

    pub fn valid(s: MusicSet) bool {
        return s.press_distance >= 0 and s.hold >= 0 and s.hold <= 60 and s.pause_gain >= 0 and s.pause_gain <= 1 and
            s.pause_fade >= 0 and s.pause_fade <= 10 and s.ending_fade >= 0 and s.ending_fade <= 30;
    }
    pub fn find(store: *const data.Store) ?MusicSet {
        return settings_mod.lookup(MusicSet, store, "belfry:music_set", .fromString("belfry:music.main")) catch {
            log.warn("belfry:music.main is missing or invalid; the belfry has no music", .{});
            return null;
        };
    }
    pub fn stingers(s: *const MusicSet) [4]ContentId {
        return .{ s.fit, s.seen, s.won, s.lost };
    }
    /// The stinger an event asks for.
    pub fn stingerFor(s: *const MusicSet, kind: Event.Kind) ?ContentId {
        return switch (kind) {
            .fit_weight => s.fit,
            .sexton_sees => s.seen,
            .won => s.won,
            .caught, .drowned => s.lost,
            else => null,
        };
    }
};

/// What presses on the keeper, with the seconds each has left to run.
pub const Mood = struct {
    chased: f32 = 0,
    pressed: f32 = 0,

    pub fn step(self: *Mood, set: *const MusicSet, view: *const View, dt: f32) void {
        if (view.phase() != .playing) {
            // A pause holds the mood, and anything else ends it.
            if (view.phase() != .paused) self.* = .{};
            return;
        }
        const chasing = for (view.sextons) |s| {
            if (s.mode == @intFromEnum(state.SextonMode.chasing)) break true;
        } else false;
        self.chased = if (chasing) set.hold else @max(0, self.chased - dt);
        self.pressed = if (view.rules.water > view.keeper.feet.y - set.press_distance) set.hold else @max(0, self.pressed - dt);
    }

    /// The playlist, or null where the music is left alone: the endings have stopped it, and a
    /// pause keeps what was playing.
    pub fn playlist(self: Mood, set: *const MusicSet, phase: state.Phase) ?ContentId {
        return switch (phase) {
            .title => set.title,
            .playing => if (self.chased > 0) set.chased else if (self.pressed > 0) set.pressed else set.calm,
            .paused, .won, .caught, .drowned => null,
        };
    }
};

pub const Music = MusicOf(audio.Mixer);

pub fn MusicOf(comptime M: type) type {
    return struct {
        const Self = @This();
        const Sequencer = audio.MusicOf(M);

        music: ?Sequencer = null,
        mixer: ?*M = null,
        set: MusicSet = undefined,
        mood: Mood = .{},
        /// The playlist last asked for, so that a frame asks only when the answer changes.
        asked: ?ContentId = null,
        /// Seconds before a refused playlist is asked for again.
        wait: f32 = 0,
        paused: bool = false,
        refused: u32 = 0,

        pub fn init(gpa: std.mem.Allocator, mixer: ?*M, registry: *asset.Registry, set: ?MusicSet) Self {
            const m = mixer orelse return .{};
            const s = set orelse return .{};
            return .{ .music = Sequencer.init(gpa, m, registry, .{}), .mixer = m, .set = s };
        }
        /// After a reload. A track that plays is never cut: its list is read again when it ends (`music.md` §8.5),
        /// and a mood that now has another list goes over to it at the next frame.
        pub fn contentChanged(self: *Self, store: *const data.Store) void {
            const music = if (self.music) |*m| m else return;
            if (MusicSet.find(store)) |set| self.set = set;
            music.contentChanged();
        }
        /// Before the mixer, whose voices it fades.
        pub fn deinit(self: *Self) void {
            if (self.music) |*music| music.deinit();
            self.music = null;
        }

        pub fn onEvents(self: *Self, events: []const Event) void {
            const music = if (self.music) |*m| m else return;
            for (events) |event| {
                const id = self.set.stingerFor(event.kind) orelse continue;
                music.stinger(id) catch |err| self.refuse("stinger", id, err);
                // An ending takes its beat from the music before the music goes.
                if (event.kind == .won or event.kind == .caught or event.kind == .drowned) {
                    music.stop(self.set.ending_fade);
                    self.asked = null;
                }
            }
        }

        /// Once a frame, after the mixer's update.
        pub fn frame(self: *Self, view: *const View, dt: f32) void {
            const music = if (self.music) |*m| m else return;
            music.update();
            self.mood.step(&self.set, view, dt);
            const paused = view.phase() == .paused;
            if (paused != self.paused) {
                self.paused = paused;
                music.setGain(if (paused) self.set.pause_gain else 1, self.set.pause_fade);
            }
            const wanted = self.mood.playlist(&self.set, view.phase()) orelse return;
            if (self.asked) |asked| if (asked.eql(wanted)) return;
            self.wait -= dt;
            if (self.wait > 0) return;
            if (music.play(wanted)) |_| {
                self.asked = wanted;
            } else |err| {
                // Every stream may be busy fading out: silence would last until the mood changed.
                self.wait = 1;
                self.refuse("playlist", wanted, err);
            }
        }

        fn refuse(self: *Self, what: []const u8, id: ContentId, err: anyerror) void {
            self.refused += 1;
            log.warn("music: {s} {f} refused ({t})", .{ what, id, err });
        }

        /// Nothing refused, late or run dry, and every sound on a bus the mix has.
        pub fn clean(self: *const Self) bool {
            const m = self.mixer orelse return true;
            return self.refused == 0 and m.underruns() == 0 and m.lateStarts() == 0 and m.misrouted() == 0;
        }
        pub fn report(self: *const Self) void {
            const m = self.mixer orelse return;
            log.info("music: {d} start(s), {d} refused; {d} underrun(s), {d} late, {d} misrouted, {d} voice(s) stolen", .{
                if (self.music) |*music| music.startCount() else 0, self.refused, m.underruns(), m.lateStarts(), m.misrouted(), m.stolen(),
            });
        }
    };
}

test "belfry: a chase outranks the tide, each outlasts its cause, and an ending or a pause asks for nothing" {
    const t = std.testing;
    const id = ContentId.fromString;
    const set: MusicSet = .{
        .title = id("t:title"),
        .calm = id("t:calm"),
        .pressed = id("t:pressed"),
        .chased = id("t:chased"),
        .fit = id("t:fit"),
        .seen = id("t:seen"),
        .won = id("t:won"),
        .lost = id("t:lost"),
        .press_distance = 0.4,
        .hold = 3,
        .pause_gain = 0.3,
        .pause_fade = 0.2,
        .ending_fade = 1,
    };
    var sextons = [_]state.Sexton{ .{ .slot = 0 }, .{ .slot = 1 } };
    var view: View = .{ .sextons = &sextons, .rules = .{ .phase = @intFromEnum(state.Phase.playing), .water = -1.8 } };
    var mood: Mood = .{};
    const S = struct {
        fn is(m: Mood, s: *const MusicSet, want: ContentId) !void {
            try t.expect(m.playlist(s, .playing).?.eql(want));
        }
    };
    mood.step(&set, &view, 0.5);
    try S.is(mood, &set, set.calm);
    view.rules.water = -0.3;
    mood.step(&set, &view, 0.5);
    try S.is(mood, &set, set.pressed);
    // The second of the two is enough.
    sextons[1].mode = @intFromEnum(state.SextonMode.chasing);
    mood.step(&set, &view, 0.5);
    try S.is(mood, &set, set.chased);
    sextons[1].mode = @intFromEnum(state.SextonMode.searching);
    mood.step(&set, &view, 2.5);
    try S.is(mood, &set, set.chased);
    view.rules.phase = @intFromEnum(state.Phase.paused);
    mood.step(&set, &view, 100);
    try S.is(mood, &set, set.chased);
    view.rules.phase = @intFromEnum(state.Phase.playing);
    mood.step(&set, &view, 0.6);
    try S.is(mood, &set, set.pressed);
    for ([_]state.Phase{ .paused, .won, .caught, .drowned }) |phase| try t.expect(mood.playlist(&set, phase) == null);
    view.rules.phase = @intFromEnum(state.Phase.won);
    mood.step(&set, &view, 0);
    try S.is(mood, &set, set.calm);
    try t.expect(set.stingerFor(.caught).?.eql(set.lost) and set.stingerFor(.step) == null);
}
