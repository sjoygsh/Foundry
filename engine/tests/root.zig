//! Foundry integration tests: what no single module can test on its own.
//!
//! Unit tests live beside the code they test (CLAUDE.md §7). What lands here is the
//! opposite case — a behaviour that only exists between two modules, where neither can
//! reach the other's test code because the layering deliberately does not let it.
//!
//! These stand where `app` and a game stand: above everything, composing it.

const std = @import("std");

const app = @import("app");

/// Foundry's logging, installed the way a game installs it.
///
/// A root source file is the only place `std.log` can be routed from, and this binary is
/// one. Without it the engine's own lines go to the default handler and never reach the
/// in-memory ring — which `debug_overlay.zig` reads, and which is exactly the wiring that
/// is only testable from above.
pub const std_options = app.std_options;

pub const asset_pipeline = @import("asset_pipeline.zig");
pub const abi_authoring = @import("abi_authoring.zig");
pub const abi_input = @import("abi_input.zig");
pub const abi_frame = @import("abi_frame.zig");
pub const abi_geometry = @import("abi_geometry.zig");
pub const abi_effects = @import("abi_effects.zig");
pub const abi_bodies = @import("abi_bodies.zig");
pub const abi_nav = @import("abi_nav.zig");
pub const abi_animation = @import("abi_animation.zig");
pub const abi_sound = @import("abi_sound.zig");
pub const abi_words = @import("abi_words.zig");
pub const abi_controls = @import("abi_controls.zig");
pub const abi_hostile = @import("abi_hostile.zig");
pub const abi_policy = @import("abi_policy.zig");
pub const abi_saves = @import("abi_saves.zig");
pub const abi_mod_manager = @import("abi_mod_manager.zig");
pub const abi_render_pipeline = @import("abi_render_pipeline.zig");
pub const debug_overlay = @import("debug_overlay.zig");
pub const overlay_batches = @import("overlay_batches.zig");
pub const particle_emitter = @import("particle_emitter.zig");
pub const nav_mesh = @import("nav_mesh.zig");
pub const nav_adoption = @import("nav_adoption.zig");
pub const particles3d = @import("particles3d.zig");
pub const render_jobs = @import("render_jobs.zig");
pub const mod_pipeline = @import("mod_pipeline.zig");
pub const instances = @import("instances.zig");
pub const model_content = @import("model_content.zig");
pub const environment_content = @import("environment_content.zig");
pub const locale_content = @import("locale_content.zig");
pub const environment_residency = @import("environment_residency.zig");
pub const tone_residency = @import("tone_residency.zig");
pub const model_loaders = @import("model_loaders.zig");
pub const settings_startup = @import("settings_startup.zig");
pub const sound_pipeline = @import("sound_pipeline.zig");
pub const music_sequencing = @import("music_sequencing.zig");
pub const sprite_animation = @import("sprite_animation.zig");
pub const tilemap_pipeline = @import("tilemap_pipeline.zig");
pub const ui_text = @import("ui_text.zig");
pub const ui_theme = @import("ui_theme.zig");
pub const world_jobs = @import("world_jobs.zig");
pub const world_pipeline = @import("world_pipeline.zig");

test {
    _ = asset_pipeline;
    _ = abi_authoring;
    _ = abi_input;
    _ = abi_frame;
    _ = abi_geometry;
    _ = abi_effects;
    _ = abi_bodies;
    _ = abi_nav;
    _ = abi_animation;
    _ = abi_sound;
    _ = abi_words;
    _ = abi_controls;
    _ = abi_hostile;
    _ = abi_policy;
    _ = abi_saves;
    _ = abi_mod_manager;
    _ = abi_render_pipeline;
    _ = debug_overlay;
    _ = overlay_batches;
    _ = particle_emitter;
    _ = nav_mesh;
    _ = nav_adoption;
    _ = particles3d;
    _ = render_jobs;
    _ = mod_pipeline;
    _ = instances;
    _ = @import("public3d.zig");
    _ = model_content;
    _ = environment_content;
    _ = locale_content;
    _ = environment_residency;
    _ = tone_residency;
    _ = model_loaders;
    _ = settings_startup;
    _ = sound_pipeline;
    _ = music_sequencing;
    _ = sprite_animation;
    _ = tilemap_pipeline;
    _ = ui_text;
    _ = ui_theme;
    _ = world_jobs;
    _ = world_pipeline;
}
