//! The frame's environment and tone, while a mod holds the look (`docs/design/public-api-v10.md`
//! §6, ADR-0105).
//!
//! **A call only remembers an ID; `apply` does the device's work,** once a frame, where the host
//! has no frame open. So no call answers by what the background pool has done, and one made
//! inside a frame is as good as any other.
//!
//! Until a choice is ready what was there before stays: the choice before it, or the host's own.

const std = @import("std");
const core = @import("core");
const render3d = @import("render3d");

const ContentId = core.ContentId;
const Content = render3d.Content;
const log = core.log.scoped(.abi);

pub const Look = struct {
    /// What the holder asked for; `.none` is the host's own.
    environment: ContentId = .none,
    tone: ContentId = .none,

    /// The environment in force, and the one on its way to replace it.
    lit: Environment = .{},
    coming: Environment = .{},
    toned: Tone = .{},
    /// The held tone's own exposure, when its record's is automatic.
    exposure: ?render3d.Exposure = null,

    const Environment = struct { id: ContentId = .none, handle: ?render3d.EnvironmentHandle = null };
    const Tone = struct { id: ContentId = .none, handle: ?render3d.ToneHandle = null };

    /// Overrides what the host was about to draw with. **Outside the renderer's window, with the
    /// view then begun at once**: a hold ended between the two would leave it naming a released
    /// handle.
    pub fn apply(self: *Look, content: *Content, view: *render3d.FrameView, dt: f32) void {
        self.settleEnvironment(content);
        if (self.lit.handle) |handle| {
            view.environment = handle;
            // The host's are tuned for its own environment.
            view.environment_intensity = 1;
            view.environment_rotation = 0;
        }
        if (!self.toned.id.eql(self.tone)) {
            // A tone is made whole or not at all, so the old one goes only once this has.
            const next: ?render3d.ToneHandle = if (self.tone.isNone()) null else content.acquireTone(self.tone) catch |err| blk: {
                log.warn("the held look's tone {f} is not used ({t})", .{ self.tone, err });
                break :blk null;
            };
            if (self.toned.handle) |old| content.releaseTone(old);
            self.toned = .{ .id = self.tone, .handle = next };
            self.exposure = null;
        }
        const handle = self.toned.handle orelse return;
        view.tone = handle;
        const settings = content.toneExposure(self.toned.id) orelse {
            self.exposure = null;
            return;
        };
        if (settings.mode == .fixed) {
            view.exposure_ev100 = settings.ev100;
            self.exposure = null;
            return;
        }
        if (self.exposure == null or !std.meta.eql(self.exposure.?.settings, settings)) {
            // From what the picture has now, so taking the look is not a flash.
            var exposure: render3d.Exposure = .init(settings);
            if (content.renderer.frameStats().exposure_ev100) |ev| exposure.reset(ev);
            self.exposure = exposure;
        }
        self.exposure.?.step(content.renderer.measurement(), dt);
        view.exposure_ev100 = self.exposure.?.ev100();
    }

    fn settleEnvironment(self: *Look, content: *Content) void {
        if (!self.coming.id.eql(self.environment)) {
            drop(content, &self.coming);
            self.coming.id = self.environment;
            if (self.environment.isNone()) {
                drop(content, &self.lit);
                return;
            }
            self.coming.handle = content.requestEnvironment(self.environment) catch |err| blk: {
                log.warn("the held look's environment {f} is not used ({t})", .{ self.environment, err });
                break :blk null;
            };
            if (self.coming.handle == null) drop(content, &self.lit);
        }
        // Settling the one in force follows a reload of its faces.
        if (self.lit.handle) |handle| _ = content.environmentState(handle) catch {};
        const handle = self.coming.handle orelse return;
        const state = (content.environmentState(handle) catch return) orelse .failed;
        switch (state) {
            .pending => {},
            .ready => {
                drop(content, &self.lit);
                self.lit = self.coming;
                self.coming.handle = null;
            },
            // `Content` has said why.
            .failed => {
                drop(content, &self.lit);
                content.releaseEnvironment(handle);
                self.coming.handle = null;
            },
        }
    }

    fn drop(content: *Content, environment: *Environment) void {
        if (environment.handle) |handle| content.releaseEnvironment(handle);
        environment.* = .{};
    }

    /// Gives everything back: the hold ended.
    pub fn release(self: *Look, content: ?*Content) void {
        if (content) |c| {
            drop(c, &self.lit);
            drop(c, &self.coming);
            if (self.toned.handle) |handle| c.releaseTone(handle);
        }
        self.* = .{};
    }
};
