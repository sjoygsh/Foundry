//! Everything the belfry only shows or sounds, in one place for the host: sound, music, the sea,
//! particles, the lamps' flicker and the bell's swing (`docs/design/second3d.md`, Step 10).
//!
//! **Nothing here is ever read by a tick** (I9). It is given a tick's events and copies of the
//! state, both `const`, and keeps what it needs itself. A game with none of it plays the same.
const std = @import("std");
const app = @import("app");
const audio = @import("audio");
const asset = @import("asset");
const core = @import("core");
const physics = @import("physics3d");
const render3d = @import("render3d");
const effects_mod = @import("effects.zig");
const Event = @import("events.zig").Event;
const level_mod = @import("level.zig");
const music_mod = @import("music.zig");
const sounds_mod = @import("sounds.zig");
const state = @import("state.zig");
const water_mod = @import("water.zig");
const log = core.log.scoped(.belfry);

/// The state as presentation sees it: copies, filled by the host from the world each time.
pub const View = struct {
    keeper: state.Keeper = .{},
    rules: state.Rules = .{},
    lifts: []const state.Lift = &.{},
    sextons: []const state.Sexton = &.{},

    pub fn phase(self: *const View) state.Phase {
        return std.enums.fromInt(state.Phase, self.rules.phase) orelse .title;
    }
};

/// An event as it is shown: a step or a landing in the water is a wade.
pub fn shown(event: Event, view: *const View) Event {
    var out = event;
    if ((event.kind == .step or event.kind == .land) and view.rules.water > event.position.y + 0.05) out.kind = .wade;
    return out;
}

pub const Atmosphere = struct {
    mixer: ?*audio.Mixer,
    shelf: sounds_mod.Shelf,
    sounds: sounds_mod.Sounds,
    music: music_mod.Music,
    water: water_mod.Water,
    effects: effects_mod.Effects,

    /// Nothing in it is required: what cannot be made is said once, and the belfry goes without.
    pub fn init(gpa: std.mem.Allocator, engine: *app.Engine, renderer: *render3d.Renderer, content: *render3d.Content, level: *const level_mod.Level) !Atmosphere {
        const mixer: ?*audio.Mixer = audio.Mixer.init(gpa, engine.platform, &engine.assets, .{ .tasks = engine.tasks(), .streams = music_mod.streams }) catch |err| blk: {
            log.warn("no audio device ({t}); the belfry is silent", .{err});
            break :blk null;
        };
        errdefer if (mixer) |m| stop(gpa, engine, m);
        if (mixer) |m| try engine.assets.registerLoader(gpa, m.soundLoader());
        var effects = try effects_mod.Effects.init(gpa, renderer, content, &engine.store);
        errdefer effects.deinit();
        var water = try water_mod.Water.init(gpa, renderer, content, &engine.store);
        errdefer water.deinit(gpa);
        const music = music_mod.MusicSet.find(&engine.store);
        return .{
            .mixer = mixer,
            .shelf = if (mixer == null) .{} else .init(gpa, &engine.assets, &engine.store, if (music) |*m| &m.stingers() else &.{}),
            .sounds = .init(mixer, &engine.store, level.lifts.slice()),
            .music = .init(gpa, mixer, &engine.assets, music),
            .water = water,
            .effects = effects,
        };
    }

    /// The records again. What a mod made in the particles, or holds of the music, stays: both are the same
    /// objects as before. What did not change is not started over, but for what an event had put in the air.
    pub fn contentChanged(self: *Atmosphere, gpa: std.mem.Allocator, engine: *app.Engine, level: *const level_mod.Level, view: *const View) !void {
        const store = &engine.store;
        self.sounds.contentChanged(level.lifts.slice());
        self.music.contentChanged(store);
        if (self.mixer != null) {
            const fresh: sounds_mod.Shelf = .init(gpa, &engine.assets, store, if (self.music.music != null) &self.music.set.stingers() else &.{});
            self.shelf.deinit(&engine.assets);
            self.shelf = fresh;
        }
        try self.water.contentChanged(gpa, store);
        try self.effects.contentChanged(store, view);
    }

    /// Before the renderer, its content and the engine go.
    pub fn deinit(self: *Atmosphere, gpa: std.mem.Allocator, engine: *app.Engine) void {
        self.effects.deinit();
        self.water.deinit(gpa);
        self.music.deinit();
        self.shelf.deinit(&engine.assets);
        if (self.mixer) |m| stop(gpa, engine, m);
        self.* = undefined;
    }

    /// Voices give their assets back, then the loader goes, then the mixer (`audio.md`).
    fn stop(gpa: std.mem.Allocator, engine: *app.Engine, mixer: *audio.Mixer) void {
        mixer.shutdown();
        _ = engine.assets.unregisterLoader(gpa, asset.schemas.sound.id);
        mixer.deinit();
    }

    /// After each tick, with what it did. `dt` is the tick's own fixed length.
    pub fn tick(self: *Atmosphere, events: []const Event, view: *const View, dt: f32, jobs: core.Jobs) void {
        self.sounds.onEvents(events, view);
        self.music.onEvents(events);
        self.effects.tick(events, view, dt, jobs);
    }

    /// The game jumped, by a load or a restart: what was sounding belongs to the one before.
    pub fn jumped(self: *Atmosphere) void {
        self.sounds.silence();
        self.effects.clear();
    }

    /// Once a frame, once the camera is known and before `Renderer.begin`: it writes meshes.
    pub fn prepare(self: *Atmosphere, frame: render3d.FrameView, view: *const View, dt: f32, jobs: core.Jobs) void {
        self.water.update(if (view.phase() == .paused) 0 else dt);
        self.effects.prepare(frame, jobs);
    }

    /// Between `Renderer.begin` and the frame's end, after what is solid.
    pub fn draw(self: *Atmosphere, view: *const View) !void {
        try self.water.draw(view.rules.water);
        try self.effects.draw();
    }

    /// Once a frame, inside the scope named "audio". `level` is what counts as a wall.
    pub fn listen(self: *Atmosphere, world: ?*physics.World, level: u32, camera: core.math.Quat, view: *const View, dt: f32) void {
        self.sounds.frame(world, level, camera, view, dt);
        if (self.mixer) |m| m.update();
        self.music.frame(view, dt);
    }

    /// The three sliders, 0 to 1.
    pub fn setVolumes(self: *Atmosphere, master: f32, music: f32, effects: f32) void {
        self.sounds.setVolumes(master, music, effects);
    }

    pub fn report(self: *const Atmosphere) void {
        self.sounds.report();
        self.music.report();
        self.effects.report();
    }
};

test "belfry: a step in the water is a wade, and nothing else is" {
    // The host's own half is checked here for as long as it compiles.
    std.testing.refAllDecls(Atmosphere);
    var view: View = .{};
    view.rules.water = 0.3;
    try std.testing.expectEqual(Event.Kind.wade, shown(.{ .kind = .step }, &view).kind);
    try std.testing.expectEqual(Event.Kind.jump, shown(.{ .kind = .jump }, &view).kind);
    try std.testing.expectEqual(Event.Kind.step, shown(.{ .kind = .step, .position = .init(0, 0.3, 0) }, &view).kind);
}
