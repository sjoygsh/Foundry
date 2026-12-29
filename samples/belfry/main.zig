//! M50's second playable 3D sample: a bell tower in a rising tide (`docs/design/second3d.md`).
//! The build grants no RHI import; rendering uses the same public renderers a game has.
//!
//! Host bootstrap: `--msaa=1|4`, `--shadows=on|off`, `FOUNDRY_BELFRY_FRAMES=<n>` (stop after that
//! many frames), `FOUNDRY_BELFRY_WORKERS=<n>`, `FOUNDRY_BELFRY_OVERLAY=1` (the debug overlay, also
//! F1) and `FOUNDRY_BELFRY_SAVE_DIR=<dir>`, which stands in for the player's own directory: mods,
//! saves and preferences are under it, and nothing of the player's is read or written.
//!
//! `FOUNDRY_BELFRY_PLAY=menus|saves|win|caught|drowned` plays a script through this same host, logs its
//! result and fails the process if it did not do what it says. The first two are a virtual gamepad's,
//! need a `FOUNDRY_BELFRY_SAVE_DIR`, and in a window nobody clicks also
//! `SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=1`. `mods_choose`, `mods_play`, `mods_leave`, `mods_return` and
//! `mods_back` are five starts of one player with the three test mods: `scripts/m50/play_mods.py`.
//! `carried` loads slot 1, perhaps from another system, and saves it again as the same bytes.
//!
//! `FOUNDRY_BELFRY_MUTE=1` keeps the master volume at nothing whatever the player chose, and
//! `FOUNDRY_BELFRY_BARE=1` leaves out sound, sea and particles, which must change no run.
//!
//! `FOUNDRY_BELFRY_UNEVEN=<n>`, headless, gives frames none, one or several ticks, by the number.
//!
//! `FOUNDRY_BELFRY_CLIPS=<ticks>` plays every clip by the door, each for that many ticks.
//!
//! The host itself is `host.zig`.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const host = @import("host.zig");
const log = core.log.scoped(.belfry);
pub const std_options = app.std_options;

pub fn main(init: std.process.Init) !void {
    var args = try init.minimal.args.iterateAllocator(init.gpa);
    defer args.deinit();
    _ = args.next();
    var options: host.Options = .{};
    while (args.next()) |arg| if (!options.parse(arg)) {
        log.warn("usage: belfry [--msaa=1|4] [--shadows=on|off]", .{});
        std.process.exit(2);
    };
    const env = try app.environment(init.gpa, init);
    defer init.gpa.free(env);
    try host.run(init.gpa, env, options);
}

test {
    _ = @import("state.zig");
    _ = @import("events.zig");
    _ = @import("intent.zig");
    _ = @import("figure.zig");
    _ = @import("settings.zig");
    _ = @import("packages.zig");
    _ = @import("timing.zig");
    _ = @import("level.zig");
    _ = @import("parade.zig");
    _ = @import("play.zig");
    _ = @import("play_tests.zig");
    _ = @import("cast.zig");
    _ = @import("navigation.zig");
    _ = @import("screens.zig");
    _ = @import("pad_script.zig");
    _ = @import("host.zig");
    _ = @import("level_tests.zig");
    _ = @import("text.zig");
    _ = @import("kit.zig");
    _ = @import("controls.zig");
    _ = @import("outputs.zig");
    _ = @import("prefs.zig");
    _ = @import("save_screen.zig");
    _ = @import("mods_screen.zig");
    _ = @import("questions.zig");
    _ = @import("hud.zig");
    _ = @import("menus.zig");
    _ = @import("menu_driver.zig");
    _ = @import("menu_tests.zig");
    _ = @import("controls_tests.zig");
    _ = @import("body_records.zig");
    _ = @import("body.zig");
    _ = @import("climb.zig");
    _ = @import("camera.zig");
    _ = @import("body_tests.zig");
    _ = @import("camera_tests.zig");
    _ = @import("game_records.zig");
    _ = @import("game.zig");
    _ = @import("weights.zig");
    _ = @import("lift.zig");
    _ = @import("tide.zig");
    _ = @import("sextons.zig");
    _ = @import("crabs.zig");
    _ = @import("world_save.zig");
    _ = @import("scripted.zig");
    _ = @import("game_tests.zig");
    _ = @import("tower_tests.zig");
    _ = @import("tower_tour_tests.zig");
    _ = @import("sounds.zig");
    _ = @import("music.zig");
    _ = @import("water.zig");
    _ = @import("effects.zig");
    _ = @import("atmosphere.zig");
    _ = @import("atmosphere_tests.zig");
    _ = @import("mod_host.zig");
    _ = @import("mod_tests.zig");
}
