//! What a mod may learn about the program it is in (ADR-0108, `public-api-v10.md` §3.4).
//!
//! Which game, and what kind of renderer; never a device's name, a path or a person's.
//! `Engine.hostInfo` fills one, and a host lends it to `abi`.

const std = @import("std");
const core = @import("core");
const rhi = @import("rhi");

pub const Renderer = enum { none, metal, vulkan };

pub const HostInfo = struct {
    /// The application's own content package.
    application: core.ContentId,
    application_version: u32,
    renderer: Renderer = .none,
    has_window: bool = false,
};

/// The renderer this build draws with, as a mod is told it. The validating backend draws
/// nothing, so it is none.
pub const renderer: Renderer = switch (rhi.backend) {
    .null => .none,
    .metal => .metal,
    .vulkan => .vulkan,
};

/// Foundry's own version, from `build.zig.zon`: 0.0.0 until a release sets one.
pub const version: std.SemanticVersion = std.SemanticVersion.parse(@import("version_options").version) catch
    @compileError("build.zig.zon's version is not a semantic version");
