//! M48 Step 9: a mod's sounds, and the mix and music while it holds them (`public-api-v10.md` §9),
//! on the null backend's stepped device. The exit is C's: its scheduled sound starts on its exact
//! frame, and music is refused without the hold.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const mod = @import("mod");
const platform = @import("platform");
const scene = @import("scene");

const sequencing = @import("music_sequencing.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const a = abi.audio_types;
const id = core.ContentId.fromString;
const Stack = sequencing.Stack;
const Mixer = audio.MixerOf(platform.null_backend.Platform);
const Music = audio.MusicOf(Mixer);
const Host = abi.HostWithMixer(app.Engine, Mixer);
const api = abi.TableOf(Host).v10;
const Vec3 = core.math.Vec3;

const mix_grant = @intFromEnum(mod.Grant.mix);
const music_grant = @intFromEnum(mod.Grant.music);

/// A `period` of 1 is a level of this.
const flat: f32 = -12_000.0 / 32_768.0;

const records =
    \\foundry:audio_bus t:bus.master { }
    \\foundry:audio_bus t:bus.world { parent t:bus.master gain 0.5 effects [ t:fx.gate ] }
    \\foundry:audio_bus t:bus.music { parent t:bus.master }
    \\foundry:audio_bus t:bus.elsewhere { }
    \\foundry:audio_delay t:fx.gate { time 0.1 wet 0 dry 1 }
    \\foundry:audio_delay t:fx.quiet { time 0.1 wet 0 dry 0.5 }
    \\foundry:audio_delay t:fx.longer { time 0.2 wet 0 dry 0.5 }
    \\foundry:audio_filter t:fx.muffle { shape "lowpass" frequency 800 }
    \\foundry:audio_attenuation t:att.near { min_distance 1 max_distance 2 }
    \\foundry:sound t:sound.ping { source "ping.wav" priority 200 }
    \\foundry:sound t:sound.hum { source "hum.wav" }
    \\foundry:sound t:sound.world { source "hum.wav" bus t:bus.world }
    \\foundry:sound t:sound.lost { source "lost.wav" }
    \\foundry:sound t:music.a1 { source "music/a1.wav" bus t:bus.music }
    \\foundry:sound t:music.b1 { source "music/b1.wav" bus t:bus.music }
    \\foundry:sound t:music.sting { source "music/sting.wav" bus t:bus.music }
    \\foundry:music_playlist t:music.a { tracks [ t:music.a1 ] crossfade 0.01 resume true }
    \\foundry:music_playlist t:music.b { tracks [ t:music.b1 ] crossfade 0.01 }
    \\foundry:music_playlist t:music.c { tracks [ t:music.b1 ] crossfade 0.01 gain 0.5 }
    \\foundry:music_playlist t:music.broken { tracks [ t:bus.master ] }
    \\foundry:music_stinger t:music.s { sound t:music.sting duck 1 }
;

/// `a:mod` holds what it asks for and has room for three voices; `b:mod` has nothing but room.
fn policyFor(_: ?*anyopaque, who: core.ContentId) abi.Policy {
    return if (who.eql(id("a:mod"))) .{
        .grants = .initMany(&.{ .mix, .music }),
        .limits = .{ .voices = 3 },
    } else .{};
}

const buffer = 256;

const Fixture = struct {
    stack: *Stack,
    music: Music,
    host: Host = .{},
    a: abi.Mod = .none,
    b: abi.Mod = .none,

    fn init() !*Fixture {
        return with(.{ .channels = 2, .sample_rate = 48_000, .buffer_frames = buffer, .voices = 6 });
    }

    fn with(given: audio.Options) !*Fixture {
        const stack = try Stack.initWith(given);
        errdefer stack.deinit();
        try stack.writeWav("ping.wav", 1_000, 1);
        try stack.writeWav("hum.wav", 48_000, 1);
        try stack.writeWav("music/a1.wav", 400_000, 1);
        try stack.writeWav("music/b1.wav", 400_000, 1);
        try stack.writeWav("music/sting.wav", 2_000, 0);
        try stack.loadPackage("t:content", records);
        try stack.mixer.useMix(id("t:bus.master"));
        const f = try t.allocator.create(Fixture);
        f.* = .{ .stack = stack, .music = .init(t.allocator, stack.mixer, &stack.assets, .{ .lookahead_frames = 1024, .stinger_lookahead_frames = 512 }) };
        f.host = .{ .mixer = stack.mixer, .music = &f.music, .policy = .{ .of = &policyFor } };
        f.host.bind();
        f.a = try f.host.issueMod(id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(id("b:mod"), "b:mod");
        return f;
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.music.deinit();
        f.stack.deinit();
        t.allocator.destroy(f);
    }

    fn step(f: *Fixture) ![]const f32 {
        const out = try f.stack.step();
        f.stack.mixer.update();
        f.music.update();
        return out;
    }

    fn steps(f: *Fixture, n: u32) !void {
        for (0..n) |_| _ = try f.step();
    }

    /// The last frame of a buffer, once what was asked has settled.
    fn settled(f: *Fixture) ![2]f32 {
        try f.steps(24);
        const out = try f.step();
        return out[out.len - 2 ..][0..2].*;
    }

    fn load(f: *Fixture, loader: *abi.NativeLoaderOf(Host), who: []const u8) !void {
        const name = try abi.libraryFileNameAlloc(t.allocator, "sound_client");
        defer t.allocator.free(name);
        const bytes = try f.stack.os.readFile(t.allocator, options.sound_client_path, 64 << 20);
        defer t.allocator.free(bytes);
        const dir = try platform.os.joinPath(t.allocator, &.{ f.stack.dir, "native" });
        defer t.allocator.free(dir);
        try f.stack.os.createDirPath(dir);
        const path = try platform.os.joinPath(t.allocator, &.{ dir, name });
        defer t.allocator.free(path);
        try f.stack.os.writeFile(path, bytes);
        try loader.load(&.{.{ .id = id(who), .name = who, .base_dir = f.stack.dir, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "sound_client" }}, &f.stack.diags);
        try t.expect(f.host.modId(loader.loaded.items[0].self) != null);
    }

    /// Fills the mixer's command ring, as a careless frame would.
    fn choke(f: *Fixture) void {
        while (f.stack.mixer.setMasterGainChecked(1)) {}
    }
};

/// Constant power at the centre, which each side of an unplaced sound is played at.
const centre: f32 = std.math.sqrt1_2;

fn near(want: f32, got: f32) !void {
    try t.expectApproxEqAbs(want, got, 1e-4);
}

test "abi_sound: a C mod's sound starts on its exact frame, and music is refused without the hold" {
    for ([_][]const u8{ "a:mod", "b:mod" }, [_]bool{ true, false }) |who, granted| {
        const f = try Fixture.init();
        defer f.deinit();
        const mixer = f.stack.mixer;
        var loader = abi.NativeLoaderOf(Host).init(t.allocator, &f.host);
        defer loader.deinit();
        try f.load(&loader, who);
        const item = &loader.loaded.items[0];
        const Call = *const fn () callconv(.c) R;
        const schedule = item.library.symbol(*const fn (u32, *u64) callconv(.c) R, "sound_client_schedule").?;
        const began = item.library.symbol(*const fn (*u64) callconv(.c) R, "sound_client_began").?;
        const place = item.library.symbol(Call, "sound_client_place").?;
        const mixIt = item.library.symbol(Call, "sound_client_mix").?;
        const conduct = item.library.symbol(*const fn (*core.ContentId) callconv(.c) R, "sound_client_conduct").?;
        const hush = item.library.symbol(Call, "sound_client_hush").?;
        const release = item.library.symbol(*const fn (i32) callconv(.c) R, "sound_client_release").?;
        const voices = item.library.symbol(*const fn () callconv(.c) u32, "sound_client_voices").?;
        const scope = f.host.enterCaller(item.self);
        defer scope.restore();

        // Not on a buffer's edge, and heard on that sample and not the one before.
        try f.steps(3);
        var frame: u64 = 0;
        try t.expectEqual(R.ok, schedule(1_234, &frame));
        try t.expectEqual(@as(u64, 3 * buffer + 1_234), frame);
        try t.expectEqual(@as(u32, 1), voices());
        try t.expectEqual(@as(u64, 1), f.host.used(item.self, .voices));
        var first: ?u64 = null;
        var last: u64 = 0;
        for (0..12) |_| {
            const from = mixer.clock();
            const out = try f.step();
            for (0..buffer) |i| if (out[i * 2] != 0) {
                if (first == null) first = from + i;
                last = from + i;
            };
            var told: u64 = 0;
            const state = began(&told);
            if (state == .ok and told != 0) try t.expectEqual(frame, told);
        }
        try t.expectEqual(frame, first.?);
        // It fades from its middle, and is gone a quarter of its length later.
        try t.expectEqual(frame + 749, last);
        try t.expectEqual(R.invalid_handle, began(&frame));
        try t.expectEqual(@as(u64, 0), f.host.used(item.self, .voices));

        // On the left, in the open; then half as loud, through an effect that halves it again, and
        // heard by somebody who faces the other way. The hum itself is on the root.
        try t.expectEqual(R.ok, place());
        const left = try f.settled();
        try t.expect(@abs(left[0]) > 0.05 and @abs(left[1]) < 1e-3);
        try t.expectEqual(if (granted) R.ok else R.refused, mixIt());
        const turned = try f.settled();
        if (granted) {
            try near(left[0], turned[1]);
            try near(left[1], turned[0]);
        } else try t.expectEqual(left, turned);
        const world = try mixer.play(id("t:sound.world"), .{ .looping = true });
        const both = try f.settled();
        try near(flat * centre * 0.5 * @as(f32, if (granted) 0.25 else 1), both[0] - turned[0]);
        try t.expectEqual(if (granted) R.ok else R.not_found, release(mix_grant));
        const back = try f.settled();
        try near(left[0] + flat * centre * 0.5, back[0]);
        try near(left[1] + flat * centre * 0.5, back[1]);
        mixer.stop(world);

        // The game's music gives way and comes back, and the mod had to be allowed.
        try f.music.play(id("t:music.a"));
        try f.steps(8);
        var playing: core.ContentId = .none;
        try t.expectEqual(if (granted) R.ok else R.refused, conduct(&playing));
        try t.expect(playing.eql(if (granted) id("t:music.b") else .none));
        try t.expect(f.music.heard().?.eql(if (granted) id("t:music.b") else id("t:music.a")));
        try t.expectEqual(if (granted) R.ok else R.refused, hush());
        try t.expectEqual(granted, f.music.heard() == null);
        try t.expectEqual(if (granted) R.ok else R.not_found, release(music_grant));
        try t.expect(f.music.heard().?.eql(id("t:music.a")));

        // Refused or shut down, a mod leaves no sound behind.
        try t.expectEqual(@as(u64, 1), f.host.used(item.self, .voices));
        f.host.refuseMod(item.self);
        try f.steps(2);
        try t.expectEqual(@as(u32, 0), mixer.countOwned(item.self.bits));
    }
}

test "abi_sound: a voice is limited, its owner's, and refused for each thing wrong with it" {
    const f = try Fixture.init();
    defer f.deinit();
    const mixer = f.stack.mixer;
    var mine: [3]abi.Voice = undefined;
    var scope = f.host.enterCaller(f.a);
    const hum: a.PlayDesc = .{ .sound = id("t:sound.hum"), .looping = 1 };
    var out: abi.Voice = .{ .bits = 7 };

    const Bad = struct { a.PlayDesc, R };
    const place: abi.public3d.Vec3 = .{ .x = 0, .y = 0, .z = 0 };
    const nan = std.math.nan(f32);
    for ([_]Bad{
        .{ .{ .size = 84, .sound = hum.sound }, .invalid_argument },
        .{ .{}, .invalid_argument },
        .{ .{ .sound = hum.sound, .reserved = .{ 0, 0, 0, 0, 0, 1 } }, .invalid_argument },
        .{ .{ .sound = hum.sound, .priority = -2 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .priority = 256 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .gain = -0.1 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .gain = nan }, .invalid_argument },
        .{ .{ .sound = hum.sound, .gain = 4.1 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .envelope = 1.1 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .pan = -1.1 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .pitch = 0 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .pitch = nan }, .invalid_argument },
        .{ .{ .sound = hum.sound, .pitch = std.math.inf(f32) }, .invalid_argument },
        .{ .{ .sound = hum.sound, .occlusion = 2 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .spatial = 1, .position = .{ .x = nan, .y = 0, .z = 0 } }, .invalid_argument },
        .{ .{ .sound = hum.sound, .start_frame = 48_000 }, .invalid_argument },
        .{ .{ .sound = hum.sound, .spatial = 1, .attenuation = id("t:bus.world") }, .not_found },
        .{ .{ .sound = hum.sound, .bus = id("t:att.near") }, .not_found },
        .{ .{ .sound = hum.sound, .bus = id("t:bus.nowhere") }, .not_found },
        .{ .{ .sound = id("t:sound.none") }, .not_found },
        .{ .{ .sound = id("t:sound.lost") }, .not_found },
        .{ .{ .sound = id("t:bus.world") }, .invalid_argument },
    }) |bad| try t.expectEqual(bad[1], api.audio_play_ex(f.a, &bad[0], &out));
    try t.expectEqual(R.invalid_argument, api.audio_play_ex(f.a, null, &out));
    try t.expectEqual(R.invalid_argument, api.audio_play_ex(f.a, &hum, null));
    try t.expectEqual(R.refused, api.audio_play_ex(f.b, &hum, &out));
    try t.expectEqual(R.invalid_handle, api.audio_play_ex(.none, &hum, &out));
    try t.expectEqual(@as(u64, 7), out.bits);
    try t.expectEqual(@as(u32, 0), mixer.activeVoices());

    // v1's count too, and are never refused for it.
    try t.expectEqual(R.ok, api.audio_play(hum.sound, 1, 0, 1, 1, &mine[0]));
    for (mine[1..]) |*one| try t.expectEqual(R.ok, api.audio_play_ex(f.a, &hum, one));
    try t.expectEqual(R.limit, api.audio_play_ex(f.a, &hum, &out));
    // A value is refused before a limit is.
    try t.expectEqual(R.invalid_argument, api.audio_play_ex(f.a, &.{ .sound = hum.sound, .spatial = 1, .position = .{ .x = nan, .y = 0, .z = 0 } }, &out));
    var more: abi.Voice = .none;
    try t.expectEqual(R.ok, api.audio_play(hum.sound, 1, 0, 1, 1, &more));
    try t.expectEqual(R.ok, api.audio_stop(more));
    var limits: abi.policy.ModLimits = .{};
    try t.expectEqual(R.ok, api.mod_limits(f.a, &limits));
    try t.expectEqual(@as(u64, 4), limits.voices.used);
    try t.expectEqual(R.ok, api.audio_stop(mine[0]));
    try f.steps(2);
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &hum, &mine[0]));

    // What a flat sound takes and what it does not.
    var fade: a.FadeDesc = .{ .to = 0.5 };
    var state: a.VoiceState = .{};
    try t.expectEqual(R.unsupported, api.audio_voice_set_position(mine[0], &place));
    try t.expectEqual(R.unsupported, api.audio_voice_set_occlusion(mine[0], 1));
    try t.expectEqual(R.invalid_argument, api.audio_voice_set_position(mine[0], null));
    try t.expectEqual(R.invalid_argument, api.audio_voice_fade(mine[0], null));
    try t.expectEqual(R.invalid_argument, api.audio_voice_state(mine[0], null));
    state.size = 12;
    try t.expectEqual(R.invalid_argument, api.audio_voice_state(mine[0], &state));
    state = .{};
    for ([_]a.FadeDesc{
        .{ .size = 28 },
        .{ .to = -0.1 },
        .{ .to = 1.1 },
        .{ .to = nan },
        .{ .what = 2 },
        .{ .curve = 2 },
        .{ .reserved = .{ 1, 0, 0 } },
        .{ .what = a.fade_gain, .to = 4.1 },
        .{ .what = a.fade_gain, .to = 1, .curve = a.curve_equal_power },
        .{ .what = a.fade_gain, .to = 1, .stop = 1 },
    }) |bad| try t.expectEqual(R.invalid_argument, api.audio_voice_fade(mine[0], &bad));

    // Another mod's, nobody's, and one that has gone.
    scope.restore();
    scope = f.host.enterCaller(f.b);
    try t.expectEqual(R.refused, api.audio_voice_fade(mine[0], &fade));
    try t.expectEqual(R.refused, api.audio_voice_state(mine[0], &state));
    try t.expectEqual(R.refused, api.audio_voice_set_position(mine[0], &place));
    try t.expectEqual(R.refused, api.audio_voice_set_occlusion(mine[0], 0));
    scope.restore();
    try t.expectEqual(R.refused, api.audio_voice_fade(mine[0], &fade));
    scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(R.invalid_handle, api.audio_voice_fade(.none, &fade));
    try t.expectEqual(R.invalid_handle, api.audio_voice_state(more, &state));

    // A gain and an envelope are two things, and multiply.
    for (mine[1..]) |one| try t.expectEqual(R.ok, api.audio_stop(one));
    try t.expectEqual(R.ok, api.audio_voice_fade(mine[0], &fade));
    fade.what = a.fade_gain;
    try t.expectEqual(R.ok, api.audio_voice_fade(mine[0], &fade));
    try near(flat * centre * 0.25, (try f.settled())[0]);
    f.choke();
    try t.expectEqual(R.limit, api.audio_voice_fade(mine[0], &fade));
    try t.expectEqual(R.limit, api.audio_play_ex(f.a, &hum, &out));
    try t.expectEqual(@as(u64, 1), f.host.used(f.a, .voices));

    // Moved and hidden, one that has a place is; a value out of range is not taken.
    try f.steps(1);
    var spatial = hum;
    spatial.spatial = 1;
    spatial.position.x = 1.5;
    spatial.attenuation = id("t:att.near");
    spatial.priority = 9;
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &spatial, &out));
    try t.expectEqual(@as(u8, 9), mixer.slots[out.unwrap(audio.VoiceHandle).index].priority);
    try t.expectEqual(R.invalid_argument, api.audio_voice_set_occlusion(out, nan));
    try t.expectEqual(R.invalid_argument, api.audio_voice_set_occlusion(out, 1.1));
    try t.expectEqual(R.invalid_argument, api.audio_voice_set_position(out, &.{ .x = nan, .y = 0, .z = 0 }));
    const halfway = mixer.slots[out.unwrap(audio.VoiceHandle).index].space.?.sent.space;
    try t.expect(halfway > 0 and halfway < 1); // the named attenuation, not the defaults
    try t.expectEqual(R.ok, api.audio_voice_set_position(out, &.{ .x = 2.5, .y = 0, .z = 0 }));
    try f.steps(1);
    try t.expectEqual(@as(f32, 0), mixer.slots[out.unwrap(audio.VoiceHandle).index].space.?.sent.space);

    // A loop ends with a fade that says so, and only then.
    try t.expectEqual(R.ok, api.audio_voice_fade(out, &.{ .to = 0 }));
    try f.steps(4);
    try t.expectEqual(R.ok, api.audio_voice_state(out, &state));
    try t.expectEqual(R.ok, api.audio_voice_fade(out, &.{ .to = 0, .stop = 1 }));
    try f.steps(4);
    try t.expectEqual(R.invalid_handle, api.audio_voice_state(out, &state));
}

test "abi_sound: a play may name its bus, its place in the sound and its envelope" {
    const f = try Fixture.init();
    defer f.deinit();
    const mixer = f.stack.mixer;
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var voice: abi.Voice = .none;
    var play: a.PlayDesc = .{ .sound = id("t:sound.hum"), .bus = id("t:bus.world"), .looping = 1 };
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &play, &voice));
    try near(flat * centre * 0.5, (try f.settled())[0]);
    // The tree handed over again keeps it there: the voice's bus and not its sound's.
    try mixer.useMix(id("t:bus.master"));
    try near(flat * centre * 0.5, (try f.settled())[0]);
    try t.expectEqual(R.ok, api.audio_stop(voice));

    // A bus of another mix is the root, and counted.
    try f.steps(2);
    play.bus = id("t:bus.elsewhere");
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &play, &voice));
    try near(flat * centre, (try f.settled())[0]);
    var report: a.Report = .{};
    try t.expectEqual(R.ok, api.audio_report(&report));
    try t.expectEqual(@as(u32, 1), report.misrouted);
    try t.expectEqual(R.ok, api.audio_stop(voice));

    // From near its end it lasts what is left, and an envelope of nothing is silent.
    try f.steps(2);
    play = .{ .sound = id("t:sound.hum"), .start_frame = 47_900 };
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &play, &voice));
    const out = try f.step();
    try t.expect(out[99 * 2] != 0 and out[100 * 2] == 0);
    play = .{ .sound = id("t:sound.hum"), .envelope = 0, .pan = -1, .looping = 1 };
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &play, &voice));
    try t.expectEqual([2]f32{ 0, 0 }, try f.settled());
    try t.expectEqual(R.ok, api.audio_voice_fade(voice, &.{ .to = 1 }));
    const panned = try f.settled();
    try near(flat, panned[0]);
    try near(0, panned[1]);

    // A sound told of before it is played, and the counts of what went wrong.
    var info: a.SoundInfo = .{};
    try t.expectEqual(R.ok, api.audio_sound_info(id("t:sound.ping"), &info));
    try t.expectEqual(a.SoundInfo{ .frames = 1_000, .source_frames = 1_000 }, info);
    try t.expectEqual(R.not_found, api.audio_sound_info(id("t:sound.none"), &info));
    try t.expectEqual(R.invalid_argument, api.audio_sound_info(id("t:bus.world"), &info));
    try t.expectEqual(R.invalid_argument, api.audio_sound_info(.none, &info));
    info.size = 20;
    try t.expectEqual(R.invalid_argument, api.audio_sound_info(id("t:sound.ping"), &info));
    play = .{ .sound = id("t:sound.ping"), .start_at = 1 };
    try t.expectEqual(R.ok, api.audio_play_ex(f.a, &play, &voice));
    try f.steps(1);
    f.choke();
    try t.expectEqual(R.ok, api.audio_report(&report));
    try t.expectEqual(@as(u32, 1), report.late_starts);
    try t.expect(report.dropped >= 1);
    try t.expectEqual(@as(u32, 2), report.voices);
    report.size = 32;
    try t.expectEqual(R.invalid_argument, api.audio_report(&report));
}

test "abi_sound: a system may start a sound, and may not ask what the device has done" {
    const f = try Fixture.init();
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, music_grant));
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, mix_grant));
    const Ask = struct {
        var who: abi.Mod = .none;
        var asked: [5]R = undefined;
        var done: [5]R = undefined;
        fn update(_: ?*anyopaque, _: ?*const abi.Step) callconv(.c) void {
            var voice: abi.Voice = .none;
            const play: a.PlayDesc = .{ .sound = id("t:sound.hum") };
            done = .{
                api.audio_play_ex(who, &play, &voice),
                api.audio_voice_fade(voice, &.{ .to = 1 }),
                api.music_play(who, id("t:music.b")),
                api.music_set_gain(who, 1, 0),
                api.audio_bus_set_gain(who, id("t:bus.world"), 1, 0),
            };
            var clock: a.Clock = .{};
            var state: a.VoiceState = .{};
            var info: a.SoundInfo = .{};
            var report: a.Report = .{};
            var playing: core.ContentId = .none;
            asked = .{
                api.audio_clock(&clock),
                api.audio_voice_state(voice, &state),
                api.audio_sound_info(play.sound, &info),
                api.audio_report(&report),
                api.music_current(who, &playing),
            };
        }
    };
    Ask.who = f.a;
    var world = scene.World.init(t.allocator, &f.stack.schemas, .{});
    defer world.deinit();
    const slot = f.host.openSystem(f.a, .{ .name = .from("a:ask"), .ctx = null, .update = Ask.update }).?;
    Host.systemUpdate(slot, &world, .{ .tick = 0, .delta = .{ .ns = 1 } });
    try t.expectEqual([_]R{.ok} ** 5, Ask.done);
    try t.expectEqual([_]R{.refused} ** 5, Ask.asked);

    // And outside one, with the right size.
    var clock: a.Clock = .{};
    try f.steps(2);
    try t.expectEqual(R.ok, api.audio_clock(&clock));
    try t.expectEqual(a.Clock{ .rate = 48_000, .frame = 2 * buffer }, clock);
    clock.size = 12;
    try t.expectEqual(R.invalid_argument, api.audio_clock(&clock));
    try t.expectEqual(R.invalid_argument, api.audio_clock(null));
}

test "abi_sound: the mix is one holder's, beside the game's, and all the game's when it ends" {
    const f = try Fixture.init();
    defer f.deinit();
    const mixer = f.stack.mixer;
    const world = id("t:bus.world");
    const quiet = id("t:fx.quiet");
    _ = try mixer.play(id("t:sound.world"), .{ .looping = true });
    const base = flat * centre * 0.5;
    try near(base, (try f.settled())[0]);

    // Granted is not held, and one not granted cannot hold.
    var scope = f.host.enterCaller(f.b);
    try t.expectEqual(R.refused, api.mod_hold_acquire(f.b, mix_grant));
    try t.expectEqual(R.refused, api.audio_bus_set_gain(f.b, world, 0.5, 0));
    scope.restore();
    scope = f.host.enterCaller(f.a);
    try t.expectEqual(R.refused, api.audio_bus_set_gain(f.a, world, 0.5, 0));
    try t.expectEqual(R.refused, api.audio_listener_set(f.a, null));
    try t.expectEqual(R.refused, api.audio_effect_set(f.a, world, 0, quiet, 0));
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, mix_grant));
    try t.expectEqual(R.refused, api.audio_bus_set_gain(f.b, world, 0.5, 0));
    // Nor by the holder's name.
    scope.restore();
    scope = f.host.enterCaller(f.b);
    try t.expectEqual(R.refused, api.audio_bus_set_gain(f.a, world, 0.5, 0));
    scope.restore();
    scope = f.host.enterCaller(f.a);

    for ([_]f32{ -0.1, 4.1, std.math.nan(f32), std.math.inf(f32) }) |bad| try t.expectEqual(R.invalid_argument, api.audio_bus_set_gain(f.a, world, bad, 0));
    try t.expectEqual(R.not_found, api.audio_bus_set_gain(f.a, id("t:bus.elsewhere"), 1, 0));
    try t.expectEqual(R.not_found, api.audio_effect_set(f.a, id("t:bus.elsewhere"), 0, quiet, 0));
    try t.expectEqual(R.not_found, api.audio_effect_set(f.a, world, 1, quiet, 0));
    try t.expectEqual(R.not_found, api.audio_effect_set(f.a, world, 0, id("t:fx.none"), 0));
    try t.expectEqual(R.invalid_argument, api.audio_effect_set(f.a, world, 0, world, 0));
    try t.expectEqual(R.invalid_argument, api.audio_effect_set(f.a, world, 0, id("t:fx.muffle"), 0));
    try t.expectEqual(R.invalid_argument, api.audio_effect_set(f.a, world, 0, id("t:fx.longer"), 0));
    for ([_]a.Listener{
        .{ .size = 36 },
        .{ .forward = .{ .x = 0, .y = 2, .z = 0 } },
        .{ .position = .{ .x = std.math.nan(f32), .y = 0, .z = 0 } },
    }) |bad| try t.expectEqual(R.invalid_argument, api.audio_listener_set(f.a, &bad));
    try near(base, (try f.settled())[0]);

    // The two gains multiply, whichever moves, and neither forgets the other.
    try t.expectEqual(R.ok, api.audio_bus_set_gain(f.a, world, 0.5, 0));
    try near(base * 0.5, (try f.settled())[0]);
    mixer.setBusGain(world, 0.5, 0);
    try near(base * 0.25, (try f.settled())[0]);
    // The holder's effect stands in for the game's, whose own change waits.
    try t.expectEqual(R.ok, api.audio_effect_set(f.a, world, 0, quiet, 0));
    try near(base * 0.125, (try f.settled())[0]);
    try t.expect(mixer.setEffectChecked(world, 0, .{ .delay = .{ .time = 0.1, .wet = 0, .dry = 0.75 } }, 0));
    try near(base * 0.125, (try f.settled())[0]);
    // A new tree has all of it.
    try mixer.useMix(id("t:bus.master"));
    try near(base * 0.125, (try f.settled())[0]);
    try t.expectEqual(R.ok, api.audio_effect_set(f.a, world, 0, .none, 0));
    try near(base * 0.25, (try f.settled())[0]); // a new tree's record says 1
    try t.expect(mixer.setEffectChecked(world, 0, .{ .delay = .{ .time = 0.1, .wet = 0, .dry = 0.75 } }, 0));
    try near(base * 0.1875, (try f.settled())[0]);
    try t.expectEqual(R.ok, api.audio_effect_set(f.a, world, 0, quiet, 0));

    // A new tree knows whose effect it has, and gives the game's own back: its record's.
    try mixer.useMix(id("t:bus.master"));
    try near(base * 0.125, (try f.settled())[0]);

    // Nothing the ring has no room for is lost when the hold ends.
    f.choke();
    try t.expectEqual(R.limit, api.audio_bus_set_gain(f.a, world, 0.1, 0));
    try t.expectEqual(R.limit, api.audio_effect_set(f.a, world, 0, .none, 0));
    try t.expectEqual(R.ok, api.mod_hold_release(f.a, mix_grant));
    try near(base * 0.5, (try f.settled())[0]);
    try t.expectEqual(R.refused, api.audio_bus_set_gain(f.a, world, 0.5, 0));

    // Held again, nothing of the last time is there; and a host's end is as good as the holder's.
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, mix_grant));
    try near(base * 0.5, (try f.settled())[0]);
    try t.expectEqual(R.ok, api.audio_bus_set_gain(f.a, world, 0, 0));
    try near(0, (try f.settled())[0]);
    f.host.endHold(.mix);
    try near(base * 0.5, (try f.settled())[0]);
    // And so is the mod's going.
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, mix_grant));
    try t.expectEqual(R.ok, api.audio_bus_set_gain(f.a, world, 0, 0));
    scope.restore();
    f.host.refuseMod(f.a);
    try near(base * 0.5, (try f.settled())[0]);
}

test "abi_sound: the holder's ears stand in for the game's, which it goes on moving" {
    const f = try Fixture.init();
    defer f.deinit();
    const mixer = f.stack.mixer;
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    _ = try mixer.play(id("t:sound.hum"), .{ .looping = true, .position = .init(0.5, 0, 0) });
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, mix_grant));
    const own = try f.settled();
    try t.expect(@abs(own[1]) > @abs(own[0]));
    // From the other side of it.
    try t.expectEqual(R.ok, api.audio_listener_set(f.a, &.{ .position = .{ .x = 1, .y = 0, .z = 0 } }));
    const other = try f.settled();
    try near(own[0], other[1]);
    try near(own[1], other[0]);
    mixer.setListener(.{ .position = .init(500, 0, 0) });
    try t.expectEqual(other, try f.settled());
    // A sound begun now is placed for the holder from its first buffer.
    const second = try mixer.play(id("t:sound.hum"), .{ .looping = true, .position = .init(1, 0, 0) });
    try t.expectEqual(@as(f32, 1), mixer.slots[second.index].space.?.sent.space);
    mixer.stop(second);
    // The game's again, wherever it has gone meanwhile.
    try t.expectEqual(R.ok, api.audio_listener_set(f.a, null));
    try t.expectEqual([2]f32{ 0, 0 }, try f.settled());
    try t.expectEqual(R.ok, api.audio_listener_set(f.a, &.{}));
    try t.expectEqual(own, try f.settled());
    try t.expectEqual(R.ok, api.mod_hold_release(f.a, mix_grant));
    try t.expectEqual([2]f32{ 0, 0 }, try f.settled());
}

test "abi_sound: the music is one holder's, and the game's again when it ends, where it was left" {
    const f = try Fixture.init();
    defer f.deinit();
    const music = &f.music;
    const mine = id("t:music.b");
    const theirs = id("t:music.a");
    var playing: core.ContentId = .none;
    try music.play(theirs);
    try f.steps(40);
    var scope = f.host.enterCaller(f.b);
    try t.expectEqual(R.refused, api.mod_hold_acquire(f.b, music_grant));
    scope.restore();
    scope = f.host.enterCaller(f.a);
    defer scope.restore();
    for ([_]R{
        api.music_play(f.a, mine),
        api.music_stop(f.a, 0),
        api.music_stinger(f.a, id("t:music.s")),
        api.music_set_gain(f.a, 1, 0),
        api.music_current(f.a, &playing),
    }) |result| try t.expectEqual(R.refused, result);
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, music_grant));
    try t.expectEqual(R.refused, api.music_play(f.b, mine));

    // What is refused changes nothing, and takes nothing.
    const nan = std.math.nan(f32);
    try t.expectEqual(R.not_found, api.music_play(f.a, id("t:music.none")));
    try t.expectEqual(R.not_found, api.music_play(f.a, id("t:music.s")));
    try t.expectEqual(R.invalid_argument, api.music_play(f.a, id("t:music.broken")));
    try t.expectEqual(R.not_found, api.music_stinger(f.a, mine));
    for ([_]f32{ -1, 601, nan }) |bad| {
        try t.expectEqual(R.invalid_argument, api.music_stop(f.a, bad));
        try t.expectEqual(R.invalid_argument, api.music_set_gain(f.a, 1, bad));
    }
    for ([_]f32{ -1, 4.1, nan }) |bad| try t.expectEqual(R.invalid_argument, api.music_set_gain(f.a, bad, 0));
    try t.expectEqual(R.invalid_argument, api.music_current(f.a, null));
    try t.expect(!music.taken);
    try t.expectEqual(R.ok, api.music_current(f.a, &playing));
    try t.expect(playing.eql(theirs));

    // A stinger alone leaves the game's music to it.
    const before = music.startCount();
    try t.expectEqual(R.ok, api.music_stinger(f.a, id("t:music.s")));
    try t.expectEqual(before + 1, music.startCount());
    try music.stinger(id("t:music.s"));
    try t.expectEqual(before + 2, music.startCount());

    // Two gains, multiplied; then the holder's playlist, under both.
    music.setGain(0.5, 0);
    try t.expectEqual(R.ok, api.music_set_gain(f.a, 0.5, 0));
    try near(flat * centre * 0.25, (try f.settled())[0]);
    const left_at = f.stack.mixer.clock();
    try t.expectEqual(R.ok, api.music_play(f.a, mine));
    try near(flat * centre * 0.25, (try f.settled())[0]);
    try t.expect(music.heard().?.eql(mine) and music.current().?.eql(theirs));

    // The game's requests are kept and not heard, but one it got wrong is still refused.
    const during = music.startCount();
    try music.play(id("t:music.c"));
    try music.stinger(id("t:music.s"));
    try t.expectError(error.NotAPlaylist, music.play(id("t:music.none")));
    try t.expectError(error.NotAStinger, music.stinger(id("t:music.none")));
    try t.expectEqual(during, music.startCount());
    try t.expect(music.heard().?.eql(mine) and music.current().?.eql(id("t:music.c")));
    try music.play(theirs);

    // Back, from the frame it gave way on: a lookahead after it was asked to.
    try t.expectEqual(R.ok, api.mod_hold_release(f.a, music_grant));
    try t.expect(music.heard().?.eql(theirs));
    const began: u64 = 1_024;
    try t.expectEqual(left_at + 1_024 - began, music.head.?.start_frame);
    try f.steps(100);
    try near(flat * centre * 0.5, (try f.settled())[0]);
    try t.expectEqual(R.refused, api.music_play(f.a, mine));
}

test "abi_sound: a hold ended with no room to say so gives everything back in the next frames" {
    const f = try Fixture.init();
    defer f.deinit();
    const music = &f.music;
    const mixer = f.stack.mixer;
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try music.play(id("t:music.a"));
    try f.steps(40);
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, music_grant));
    try t.expectEqual(R.ok, api.music_set_gain(f.a, 0.25, 0));
    try t.expectEqual(R.ok, api.music_play(f.a, id("t:music.b")));
    try f.steps(40);
    // The refused start does not use up the place the game's playlist was left at.
    f.choke();
    f.host.endHold(.music);
    try t.expect(music.current().?.eql(id("t:music.a")) and music.heard().?.eql(id("t:music.b")));
    try f.steps(2);
    try t.expect(music.heard().?.eql(id("t:music.a")));
    try t.expectEqual(@as(u64, 40 * buffer), music.head.?.start_frame);
    try f.steps(100);
    try near(flat * centre, (try f.settled())[0]);

    // The same with a gain and nothing else, whose playlist is the game's all along.
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, music_grant));
    try t.expectEqual(R.ok, api.music_set_gain(f.a, 0.25, 0));
    try f.steps(2);
    f.choke();
    f.host.endHold(.music);
    try f.steps(100);
    try near(flat * centre, (try f.settled())[0]);

    // The game wanted silence meanwhile, so it has it, however full the ring was.
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, music_grant));
    try t.expectEqual(R.ok, api.music_play(f.a, id("t:music.b")));
    try f.steps(20);
    music.stop(0);
    try t.expect(music.current() == null and music.heard() != null);
    f.choke();
    f.host.endHold(.music);
    try f.steps(110);
    try t.expectEqual(@as(u32, 0), mixer.activeVoices());

    // A holder's own silence is over with its hold, and is said to have been refused.
    try music.play(id("t:music.c"));
    try f.steps(20);
    try t.expectEqual(R.ok, api.mod_hold_acquire(f.a, music_grant));
    f.choke();
    try t.expectEqual(R.limit, api.music_stop(f.a, 0));
    try f.steps(1);
    try t.expectEqual(R.ok, api.music_stop(f.a, 0));
    try t.expectEqual([2]f32{ 0, 0 }, try f.settled());
    try t.expect(music.heard() == null and music.current().?.eql(id("t:music.c")));
    try t.expectEqual(R.ok, api.mod_hold_release(f.a, music_grant));
    try f.steps(10);
    try near(flat * centre * 0.5, (try f.settled())[0]);
}

test "abi_sound: a mod's sounds are stopped when it goes, however full the ring, and nobody else's" {
    const f = try Fixture.init();
    defer f.deinit();
    const mixer = f.stack.mixer;
    const own = try mixer.play(id("t:sound.hum"), .{ .looping = true });
    const play: a.PlayDesc = .{ .sound = id("t:sound.hum"), .looping = 1 };
    var voice: abi.Voice = .none;
    const Bounded = struct { abi.Mod, u32 };
    for ([_]Bounded{ .{ f.a, 3 }, .{ f.b, 1 } }) |who| {
        const scope = f.host.enterCaller(who[0]);
        defer scope.restore();
        for (0..who[1]) |_| try t.expectEqual(R.ok, api.audio_play_ex(who[0], &play, &voice));
    }
    _ = try f.step();
    f.choke();
    f.host.refuseMod(f.a);
    try t.expectEqual(@as(u32, 3), mixer.countOwned(f.a.bits));
    try f.steps(3);
    try t.expectEqual(@as(u32, 0), mixer.countOwned(f.a.bits));
    try t.expectEqual(@as(u32, 1), mixer.countOwned(f.b.bits));
    try t.expect(mixer.isPlaying(own));
    try t.expectEqual(@as(u32, 1), mixer.countOwned(0));

    // A voice taken for another is no longer anybody's to count.
    for (0..4) |_| _ = try mixer.play(id("t:sound.ping"), .{ .looping = true });
    try t.expectEqual(@as(u32, 1), mixer.countOwned(f.b.bits));
    _ = try mixer.play(id("t:sound.ping"), .{ .looping = true, .priority = 255 });
    _ = try mixer.play(id("t:sound.ping"), .{ .looping = true, .priority = 255 });
    try t.expectEqual(@as(u32, 0), mixer.countOwned(f.b.bits));
    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    var state: a.VoiceState = .{};
    try t.expectEqual(R.invalid_handle, api.audio_voice_state(voice, &state));
}

test "abi_sound: without a mixer or a sequencer the calls say so" {
    var host: Host = .{ .policy = .{ .of = &policyFor } };
    host.bind();
    defer host.unbind();
    const who = try host.issueMod(id("a:mod"), "a:mod");
    const scope = host.enterCaller(who);
    defer scope.restore();
    // A hold on nothing can be had, and ended.
    try t.expectEqual(R.ok, api.mod_hold_acquire(who, music_grant));
    try t.expectEqual(R.ok, api.mod_hold_acquire(who, mix_grant));
    try t.expectEqual(R.unavailable, api.music_play(who, id("t:music.a")));
    try t.expectEqual(R.unavailable, api.audio_bus_set_gain(who, id("t:bus.world"), 1, 0));
    var limits: abi.policy.ModLimits = .{};
    try t.expectEqual(R.ok, api.mod_limits(who, &limits));
    try t.expectEqual(@as(u64, 0), limits.voices.used);
    try t.expectEqual(R.ok, api.mod_hold_release(who, music_grant));
    try t.expectEqual(R.ok, api.mod_hold_release(who, mix_grant));
}
