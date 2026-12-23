//! The mixer and the music sequencer the sample lends its mods (M48 Step 13). The sample plays
//! nothing of its own, so a run with no mod is silent.
//!
//! **No audio device is a configuration, not a fault**: everything still runs, and a mod's calls
//! answer `FOUNDRY_ERR_UNAVAILABLE`. The buses are `sandbox3d:bus.*`, and the listener is whatever
//! camera drew the frame.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const audio = @import("audio");
const core = @import("core");
const platform = @import("platform");
const log = core.log.scoped(.sandbox3d);

const master = "sandbox3d:bus.master";
/// The music and its crossfade, a stinger, and one more.
const streams = 4;

pub const Sounds = struct {
    mixer: ?*audio.Mixer = null,
    /// Over `mixer`, at this struct's final address, because the native host points at it.
    music: audio.Music = undefined,
    generation: u64 = 0,

    pub fn init(self: *Sounds, engine: *app.Engine) !void {
        self.* = .{ .generation = engine.contentGeneration() };
        const mixer = audio.Mixer.init(engine.gpa, engine.platform, &engine.assets, .{ .tasks = engine.tasks(), .streams = streams }) catch |err| {
            log.warn("no audio device ({t}); mods play nothing", .{err});
            return;
        };
        errdefer {
            mixer.shutdown();
            mixer.deinit();
        }
        try engine.assets.registerLoader(engine.gpa, mixer.soundLoader());
        mixer.useMix(.fromString(master)) catch |err| log.warn("the mix {s} is refused ({t}); mixing with no buses", .{ master, err });
        self.mixer = mixer;
        self.music = .init(engine.gpa, mixer, &engine.assets, .{});
    }

    /// After the native host, whose mods' voices and holds it carries.
    pub fn deinit(self: *Sounds, engine: *app.Engine) void {
        const mixer = self.mixer orelse return;
        self.music.deinit();
        // `audio.md`'s order: the voices give their sounds back, then the loader goes.
        mixer.shutdown();
        _ = engine.assets.unregisterLoader(engine.gpa, asset.schemas.sound.id);
        mixer.deinit();
        self.mixer = null;
    }

    /// Once a frame, from the camera that drew it.
    pub fn frame(self: *Sounds, engine: *app.Engine, position: core.math.Vec3, rotation: core.math.Quat) void {
        const mixer = self.mixer orelse return;
        const scope = engine.beginScope("audio");
        defer scope.end();
        if (self.generation != engine.contentGeneration()) {
            self.generation = engine.contentGeneration();
            mixer.contentChanged() catch |err| log.warn("the mix could not follow a content change ({t})", .{err});
            self.music.contentChanged();
        }
        mixer.setListener(.{ .position = position, .forward = rotation.rotate(.forward), .up = rotation.rotate(.up) });
        mixer.update();
        self.music.update();
        // The null device has no thread: a frame's worth is mixed here, so voices end.
        if (comptime platform.backend == .null) {
            _ = engine.platform.stepAudio(mixer.device, mixer.info.sample_rate / 60) catch |err| log.warn("the null device did not step ({t})", .{err});
        }
    }
};
