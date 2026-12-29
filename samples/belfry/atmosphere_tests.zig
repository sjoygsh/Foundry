//! Sound, music, the sea and the particles over the package an install ships. The mixer here is
//! on the null backend's stepped device whatever the build's platform is, so nothing is heard.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const physics = @import("physics3d");
const platform = @import("platform");
const render3d = @import("render3d");
const atmosphere = @import("atmosphere.zig");
const effects_mod = @import("effects.zig");
const Event = @import("events.zig").Event;
const level_mod = @import("level.zig");
const music_mod = @import("music.zig");
const settings_mod = @import("settings.zig");
const sounds_mod = @import("sounds.zig");
const state = @import("state.zig");
const water_mod = @import("water.zig");
const options = @import("belfry_test_options");
const ContentId = core.ContentId;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const View = atmosphere.View;
const testing = std.testing;
const gpa = testing.allocator;

const Device = platform.null_backend.Platform;
const Mixer = audio.MixerOf(Device);
const Sounds = sounds_mod.SoundsOf(Mixer);
const Music = music_mod.MusicOf(Mixer);
const dt: f32 = 1.0 / 60.0;
const tick_frames = 800;
const kinds = std.enums.values(Event.Kind);

fn id(name: []const u8) ContentId {
    return .fromString(name);
}

const Rig = struct {
    engine: *app.Engine,
    device: *Device,
    mixer: *Mixer,
    renderer: render3d.Renderer,
    content: render3d.Content,
    lifts: settings_mod.All(level_mod.Lift, level_mod.max_lifts),
    sounds: Sounds,
    music: Music,

    fn init(self: *Rig) !void {
        self.engine = try app.Engine.init(gpa, .{ .headless = true, .workers = 0, .content_dir = options.generated, .content = &.{
            .{ .base_dir = std.fs.path.dirname(options.core_package).?, .file = std.fs.path.basename(options.core_package), .root = "core-assets" },
            .{ .base_dir = std.fs.path.dirname(options.package).?, .file = std.fs.path.basename(options.package), .root = "belfry-assets" },
        } });
        errdefer self.engine.deinit();
        // Nothing here was generated: the sounds and textures are the files beside the records.
        try self.engine.assets.mount(gpa, self.engine.store.findPackage(id("belfry:content")).?, options.sources);
        self.device = try Device.init(gpa, .{});
        errdefer self.device.deinit();
        self.mixer = try Mixer.init(gpa, self.device, &self.engine.assets, .{ .streams = music_mod.streams });
        errdefer self.mixer.deinit();
        try self.engine.assets.registerLoader(gpa, self.mixer.soundLoader());
        self.renderer = try render3d.Renderer.init(gpa, self.engine.gpu, .{ .cull = false });
        errdefer self.renderer.deinit();
        self.content = render3d.Content.init(gpa, &self.renderer, &self.engine.assets, .default);
        self.lifts = settings_mod.readAll(level_mod.Lift, level_mod.max_lifts, &self.engine.store, "belfry:lift");
        self.sounds = .init(self.mixer, &self.engine.store, self.lifts.slice());
        self.music = .init(gpa, self.mixer, &self.engine.assets, music_mod.MusicSet.find(&self.engine.store));
    }
    fn deinit(self: *Rig) void {
        self.music.deinit();
        self.content.deinit();
        self.renderer.deinit();
        self.mixer.shutdown();
        _ = self.engine.assets.unregisterLoader(gpa, asset.schemas.sound.id);
        self.mixer.deinit();
        self.device.deinit();
        self.engine.deinit();
    }
    fn hear(self: *Rig, world: ?*physics.World, view: *const View) !void {
        self.sounds.frame(world, ~@as(u32, 0), .identity, view, dt);
        self.mixer.update();
        self.music.frame(view, dt);
        _ = try self.device.stepAudio(self.mixer.device, tick_frames);
    }
};

fn playing(water: f32) state.Rules {
    return .{ .phase = @intFromEnum(state.Phase.playing), .water = water };
}

test "belfry: every event has a sound that plays, each surface its own, and each in the room it is made in" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const s = &rig.sounds;
    try testing.expect(s.set != null and s.mix != null and s.muffle_slot != null);
    var view: View = .{ .rules = playing(-1.8) };
    for (kinds, 1..) |kind, n| {
        s.onEvents(&.{.{ .kind = kind, .position = .init(1, 1, 1) }}, &view);
        try testing.expectEqual(@as(u32, @intCast(n)), s.played);
        // One at a time: the mixer has fewer voices than there are kinds and loops.
        s.silence();
        _ = try rig.device.stepAudio(rig.mixer.device, tick_frames);
        rig.mixer.update();
    }
    const surfaces = [_][]const u8{ "stone", "wet", "weed", "boards", "mussels", "iron" };
    for (surfaces) |name| for ([_]Event.Kind{ .step, .land }) |kind| {
        var buffer: [2][64]u8 = undefined;
        const surface = id(try std.fmt.bufPrint(&buffer[0], "belfry:surface.{s}", .{name}));
        const want = id(try std.fmt.bufPrint(&buffer[1], "belfry:sounds.{t}_{s}", .{ kind, name }));
        try testing.expect(s.soundOf(.{ .kind = kind, .surface = surface }).?.eql(want));
        _ = try rig.mixer.soundInfo(want);
    };
    // Ground that names none, or names something else, is the set's own.
    try testing.expect(s.soundOf(.{ .kind = .step, .surface = id("belfry:lights.lamp") }).?.eql(s.set.?.step));
    for ([_]ContentId{ s.set.?.lift, s.set.?.wading, s.set.?.sea, s.set.?.wind, s.set.?.click }) |loop| _ = try rig.mixer.soundInfo(loop);

    try testing.expect(s.spaceAt(.init(0, 7, 0)).?.bus.eql(id("belfry:bus.tower")));
    try testing.expect(s.spaceAt(.init(0, 19, 0)).?.bus.eql(id("belfry:bus.chamber")));
    try testing.expect(s.spaceAt(.init(8, 1, 0)) == null);
    try testing.expectEqual(@as(u32, 0), s.dropped);
    try testing.expectEqual(@as(u32, 0), rig.mixer.misrouted());

    // All of them can be held from the start: the set's 28, a step and a landing for each of the six
    // surfaces, and the four stingers.
    var shelf = sounds_mod.Shelf.init(gpa, &rig.engine.assets, &rig.engine.store, &rig.music.set.stingers());
    defer shelf.deinit(&rig.engine.assets);
    try testing.expectEqual(@as(usize, 28 + 12 + 4), shelf.len);

    // What a tick keeps saying plays on, and is not started over.
    const before = s.played;
    for (0..3) |_| s.onEvents(&.{.{ .kind = .scrape }}, &view);
    try testing.expectEqual(before + 1, s.played);
    try testing.expectEqual(@as(u32, 2), s.merged);
}

test "belfry: loops follow the lift, the water and the height, a wall muffles, and a pause does too" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const s = &rig.sounds;
    var lift: state.Lift = .{ .speed = 1.2, .height = 6 };
    var view: View = .{ .rules = playing(-1.8), .lifts = (&lift)[0..1] };
    view.keeper.feet = .init(8, 0, 0);
    // A wall between the yard and the shaft.
    var world: physics.World = .empty;
    defer world.deinit(gpa);
    _ = try world.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(0.25, 30, 30) } }, .pose = .at(.init(5, 0, 0)) });
    for (0..60) |_| try rig.hear(&world, &view);
    try testing.expect(rig.mixer.isPlaying(s.lifts[0].voice) and rig.mixer.isPlaying(s.sea.voice) and rig.mixer.isPlaying(s.wind.voice));
    try testing.expectEqual(@as(f32, 1), s.lifts[0].gain);
    try testing.expectEqual(@as(f32, 1), s.lifts[0].occlusion);
    try testing.expect(s.wading.voice.isNone());
    const sea = s.sea.gain;
    const wind = s.wind.gain;

    // Up in the tower, by the shaft, with the lift stopped and the water at the knees.
    lift.speed = 0;
    view.keeper.feet = .init(0, 6, 0);
    view.keeper.velocity = .init(1, 0, 0);
    view.rules.water = 6.4;
    for (0..60) |_| try rig.hear(null, &view);
    try testing.expect(s.lifts[0].voice.isNone() and rig.mixer.isPlaying(s.wading.voice));
    try testing.expect(s.sea.gain < sea and s.wind.gain < wind);
    // In the open, the sea falls away with height and the wind rises.
    const set = s.set.?;
    try testing.expect(set.seaAt(18) < set.seaAt(1) and set.windAt(18) > set.windAt(1));
    view.keeper.velocity = .zero;
    for (0..60) |_| try rig.hear(null, &view);
    try testing.expect(s.wading.voice.isNone());

    view.rules.phase = @intFromEnum(state.Phase.paused);
    try rig.hear(null, &view);
    try testing.expect(s.muffled);
    view.rules.phase = @intFromEnum(state.Phase.playing);
    try rig.hear(null, &view);
    try testing.expect(!s.muffled);

    s.silence();
    for (0..4) |_| {
        _ = try rig.device.stepAudio(rig.mixer.device, tick_frames);
        rig.mixer.update();
    }
    try testing.expect(s.sea.voice.isNone());
    try testing.expectEqual(@as(u32, 0), s.dropped);
}

test "belfry: the music follows the chase and the tide, every record of it plays, and an ending stops it" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const m = &rig.music;
    const set = m.set;
    for ([_]ContentId{ set.title, set.calm, set.pressed, set.chased }) |list| {
        const playlist = try asset.music.decodePlaylist(rig.engine.store.lookup(list).?.fields);
        try testing.expectEqual(@as(f32, 80), playlist.tempo);
        // A track is whole bars, so that it meets the next on one.
        for (playlist.tracks()) |track| try testing.expectEqual(@as(u64, 0), (try rig.mixer.soundInfo(track)).frames % (3 * 48_000));
    }
    var sexton: state.Sexton = .{};
    var view: View = .{ .sextons = (&sexton)[0..1] };
    try rig.hear(null, &view);
    try testing.expect(m.asked.?.eql(set.title));
    view.rules = playing(-1.8);
    try rig.hear(null, &view);
    try testing.expect(m.asked.?.eql(set.calm));
    view.rules.water = 0;
    try rig.hear(null, &view);
    try testing.expect(m.asked.?.eql(set.pressed));
    sexton.mode = @intFromEnum(state.SextonMode.chasing);
    m.onEvents(&.{ .{ .kind = .sexton_sees }, .{ .kind = .fit_weight }, .{ .kind = .step } });
    for (0..240) |_| try rig.hear(null, &view);
    try testing.expect(m.asked.?.eql(set.chased));
    m.onEvents(&.{.{ .kind = .won }});
    view.rules.phase = @intFromEnum(state.Phase.won);
    for (0..240) |_| try rig.hear(null, &view);
    try testing.expect(m.asked == null and m.music.?.current() == null);
    m.onEvents(&.{.{ .kind = .caught }});
    try testing.expect(m.clean());
}

/// A game in which everything happens, as presentation is shown it.
const Pageant = struct {
    lifts: [1]state.Lift = .{.{}},
    sextons: [2]state.Sexton = .{ .{ .slot = 0 }, .{ .slot = 1 } },
    view: View = .{ .rules = playing(-1.8) },
    events: [1]Event = undefined,

    fn at(self: *Pageant, tick: usize) void {
        const t: f32 = @floatFromInt(tick);
        self.view.keeper.feet = .init(2 * @sin(t * 0.01), t * 0.02, 5 * @cos(t * 0.01));
        self.view.keeper.velocity = .init(1, 0, 0);
        self.view.keeper.mode = @intFromEnum(if (tick % 400 > 200) state.Mode.ring else state.Mode.free);
        self.view.keeper.mode_ticks = @intCast(tick % 200);
        self.view.rules.tick = tick;
        self.view.rules.water = -1.8 + t * 0.012;
        self.lifts[0] = .{ .height = t * 0.02, .speed = if (tick % 300 < 150) 1.2 else 0 };
        self.sextons[1].mode = @intCast(tick / 100 % 4);
        self.view.lifts = &self.lifts;
        self.view.sextons = &self.sextons;
        self.events[0] = .{ .kind = kinds[tick / 7 % kinds.len], .position = self.view.keeper.feet, .slot = @intCast(tick % 3) };
    }
    fn hash(self: *const Pageant) u64 {
        var h = std.hash.Fnv1a_64.init();
        std.hash.autoHashStrat(&h, .{ self.view.keeper.mode, self.view.keeper.mode_ticks, self.view.rules.tick, self.view.rules.random, self.sextons[1].mode, self.events[0].slot }, .Deep);
        for ([_]f32{ self.view.keeper.feet.x, self.view.keeper.feet.y, self.view.keeper.feet.z, self.view.rules.water, self.lifts[0].height, self.lifts[0].speed }) |v| h.update(std.mem.asBytes(&v));
        return h.final();
    }
};

test "belfry: ten seconds of everything at once writes nothing back, drops nothing and leaks nothing" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var effects = try effects_mod.Effects.init(gpa, &rig.renderer, &rig.content, &rig.engine.store);
    defer effects.deinit();
    var sea = try water_mod.Water.init(gpa, &rig.renderer, &rig.content, &rig.engine.store);
    defer sea.deinit(gpa);
    const set = effects.set.?;
    try testing.expectEqual(@as(u32, 0), effects.missing);
    try testing.expectEqual(set.placed.len, effects.standing_len);
    try testing.expectEqual(set.on.len, effects.started_len);
    try testing.expect(!sea.mesh.isNone());
    // The records' own materials, and not the placeholder.
    const look = rig.renderer.materials.getConst(sea.material).?.desc;
    try testing.expect(look.alpha_mode == .blend and !look.casts_shadow and look.base_color[3] < 1);
    var emitters = effects.particles.emitters.iterator();
    while (emitters.next()) |e| {
        const desc = rig.renderer.materials.getConst(e.value.material).?.desc;
        try testing.expect(desc.shading.eql(render3d.particle_id) and !desc.base_color_texture.isNone());
    }

    const frame: render3d.FrameView = .{ .camera = (level_mod.Orbit{}).camera(), .target_size = .{ .width = 64, .height = 64 } };
    var plain: Pageant = .{};
    var shown: Pageant = .{};
    for (0..600) |tick| {
        plain.at(tick);
        shown.at(tick);
        const events = shown.events[0..@intFromBool(tick % 7 == 0)];
        rig.sounds.onEvents(events, &shown.view);
        rig.music.onEvents(events);
        effects.tick(events, &shown.view, dt, core.jobs.serial);
        try rig.hear(null, &shown.view);
        sea.update(dt);
        effects.prepare(frame, core.jobs.serial);
        try rig.renderer.begin(frame);
        try sea.draw(shown.view.rules.water);
        try effects.draw();
        // No device draws it: the frame is described, and dropped.
        rig.renderer.recording = false;
        var places: level_mod.Places = .{};
        effects.place(&shown.view, dt, &places);
        try testing.expect(@abs(places.bell_swing) <= set.swing and places.rope_drop >= 0 and places.rope_drop <= 0.62);
        // Only `const` is handed over; this is that nothing went round it.
        try testing.expectEqual(plain.hash(), shown.hash());
    }
    try testing.expect(effects.peak > 100);
    try testing.expectEqual(@as(u32, 0), rig.sounds.dropped);
    try testing.expectEqual(@as(u32, 0), rig.mixer.commandsDropped());
    try testing.expectEqual(@as(u32, 0), sea.failures);
    try testing.expect(rig.music.clean());
}

test "belfry: an emitter stops when the tide covers it, spray floats, and a splash is on the water" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var effects = try effects_mod.Effects.init(gpa, &rig.renderer, &rig.content, &rig.engine.store);
    defer effects.deinit();
    var view: View = .{ .rules = playing(-1.8) };
    for (0..60) |_| effects.tick(&.{}, &view, dt, core.jobs.serial);
    for (effects.standing[0..effects.standing_len]) |s| try testing.expect(s.playing);
    const p = &effects.particles;
    // Nothing that waits for an event has gone off by itself.
    for (effects.started[0..effects.started_len]) |s| for (s.handles) |h| try testing.expectEqual(@as(?u32, 0), p.liveCount(h));

    view.rules.water = 0.4;
    effects.tick(&.{.{ .kind = .wade, .position = .init(3, 0, 6) }}, &view, dt, core.jobs.serial);
    const splash = for (effects.started[0..effects.started_len]) |s| {
        if (s.kind == .wade) break s.handles[0];
    } else return error.NoSplash;
    try testing.expect(p.liveCount(splash).? > 0);
    try testing.expectApproxEqAbs(@as(f32, 0.4), p.emitters.getConst(splash).?.transform.cols[3][1], 1e-6);
    var afloat: usize = 0;
    for (effects.standing[0..effects.standing_len]) |s| if (s.place.afloat) {
        afloat += 1;
        try testing.expectApproxEqAbs(0.4 + s.place.position.y, p.emitters.getConst(s.handle).?.transform.cols[3][1], 1e-5);
    };
    try testing.expectEqual(@as(usize, 4), afloat);
    view.rules.water = 4;
    effects.tick(&.{}, &view, dt, core.jobs.serial);
    for (effects.standing[0..effects.standing_len]) |s| try testing.expectEqual(4 < (s.place.until orelse s.place.position.y), s.playing);
    // A pause holds the air still.
    view.rules.phase = @intFromEnum(state.Phase.paused);
    const still = p.stateHash(splash);
    effects.tick(&.{}, &view, dt, core.jobs.serial);
    try testing.expectEqual(still, p.stateHash(splash));
    effects.clear();
    view.rules.phase = @intFromEnum(state.Phase.playing);
    effects.tick(&.{}, &view, dt, core.jobs.serial);
    try testing.expectEqual(@as(?u32, 0), p.liveCount(splash));
}

test "belfry: lamps waver and the sun does not, and the bell swings while it is hauled and then rests" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var effects = try effects_mod.Effects.init(gpa, &rig.renderer, &rig.content, &rig.engine.store);
    defer effects.deinit();
    const set = effects.set.?;
    const settings = try settings_mod.Settings.read(&rig.engine.store);
    var view: View = .{ .rules = playing(-1.8) };
    var least: f32 = 1;
    var most: f32 = 0;
    var before: f32 = 0;
    for (0..300) |n| {
        effects.tick(&.{}, &view, dt, core.jobs.serial);
        for (settings.placedLights(), 0..) |light, i| {
            const burning = effects.burning(light, i);
            try testing.expect(render3d.lighting.valid(burning));
            const share = burning.intensity / light.intensity;
            if (light.kind != .point) try testing.expectEqual(@as(f32, 1), share) else {
                try testing.expect(share <= 1 and share >= 1 - set.flicker);
                if (i != 1) continue;
                // It wavers, and never jumps.
                if (n > 0) try testing.expect(@abs(share - before) < 0.03);
                before = share;
                least = @min(least, share);
                most = @max(most, share);
            }
        }
    }
    try testing.expect(most - least > set.flicker / 2);

    var places: level_mod.Places = .{};
    effects.place(&view, dt, &places);
    try testing.expectEqual(@as(f32, 0), places.bell_swing);
    try testing.expectEqual(@as(f32, 0), places.rope_drop);
    view.keeper.mode = @intFromEnum(state.Mode.ring);
    var widest: f32 = 0;
    var longest: f32 = 0;
    for (0..360) |n| {
        view.keeper.mode_ticks = @intCast(n);
        effects.tick(&.{}, &view, dt, core.jobs.serial);
        effects.place(&view, dt, &places);
        widest = @max(widest, @abs(places.bell_swing));
        longest = @max(longest, places.rope_drop);
    }
    try testing.expect(widest > 0.9 * set.swing);
    try testing.expectApproxEqAbs(@as(f32, 0.62), longest, 0.005);
    view.keeper.mode = 0;
    for (0..600) |_| effects.tick(&.{}, &view, dt, core.jobs.serial);
    effects.place(&view, dt, &places);
    try testing.expectEqual(@as(f32, 0), places.bell_swing);
}

test "belfry: a reload gives sound, sea and air their records again, and cuts off nothing that did not change" {
    if (comptime !options.available) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const store = &rig.engine.store;
    var effects = try effects_mod.Effects.init(gpa, &rig.renderer, &rig.content, store);
    defer effects.deinit();
    var sea = try water_mod.Water.init(gpa, &rig.renderer, &rig.content, store);
    defer sea.deinit(gpa);
    var view: View = .{ .rules = playing(-1.8) };
    view.keeper.feet = .init(8, 0, 0);
    for (0..60) |_| {
        effects.tick(&.{}, &view, dt, core.jobs.serial);
        sea.update(dt);
        try rig.hear(null, &view);
    }
    const s = &rig.sounds;
    const loop = s.sea.voice;
    const phases = sea.sheet.?.phases;
    const emitter = effects.standing[0].handle;
    const alive = effects.particles.stateHash(emitter);
    // One that is a mod's, by its owner.
    const theirs = try effects.particles.create(.{ .emitter = effects.standing[0].place.emitter, .transform = .identity, .stream = 9, .owner = 7 });

    // The records are as they were: everything goes on.
    s.contentChanged(rig.lifts.slice());
    rig.music.contentChanged(store);
    try sea.contentChanged(gpa, store);
    try effects.contentChanged(store, &view);
    try rig.hear(null, &view);
    try testing.expect(s.sea.voice.eql(loop) and rig.mixer.isPlaying(loop) and s.mix != null and s.muffle_slot != null);
    try testing.expect(rig.music.asked.?.eql(rig.music.set.calm) and rig.music.clean());
    try testing.expectEqual(phases, sea.sheet.?.phases);
    try testing.expect(!sea.mesh.isNone() and effects.standing[0].handle.eql(emitter));
    try testing.expectEqual(alive, effects.particles.stateHash(emitter));
    try testing.expect(effects.particles.liveCount(theirs) != null);
    try testing.expectEqual(effects.set.?.placed.len, effects.standing_len);
    try testing.expectEqual(effects.set.?.on.len, effects.started_len);

    // They are not what the game had read: it now has what they say.
    const set = s.set.?;
    s.set.?.sea = set.click;
    s.set.?.sea_gain = 0;
    s.spaces.len = 0;
    const calm = rig.music.set.calm;
    rig.music.set.calm = rig.music.set.title;
    sea.sheet.?.settings.waves.len = 0;
    const moved = effects.standing[0].place;
    effects.standing[0].place.position.x += 1;
    view.rules.water = 40;
    s.contentChanged(rig.lifts.slice());
    rig.music.contentChanged(store);
    try sea.contentChanged(gpa, store);
    try effects.contentChanged(store, &view);
    try testing.expect(std.meta.eql(set, s.set.?) and s.sea.voice.isNone() and s.spaces.len > 0);
    try testing.expect(rig.music.set.calm.eql(calm));
    try testing.expect(sea.sheet.?.settings.waves.len > 0);
    try testing.expect(std.meta.eql(moved, effects.standing[0].place) and !effects.standing[0].handle.eql(emitter));
    try testing.expect(effects.particles.liveCount(emitter) == null and effects.particles.liveCount(theirs) != null);
    // Under water it is made and does not play.
    for (effects.standing[0..effects.standing_len]) |e| try testing.expect(!e.playing);
    try testing.expectEqual(@as(u32, 0), effects.missing);
}
