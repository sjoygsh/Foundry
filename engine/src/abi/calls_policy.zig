//! v10's policy and host calls (`docs/design/public-api-v10.md` §3, ADR-0105, ADR-0108).
//!
//! **Who is asking** is the mod whose code is running, and `self` must name it. With no mod
//! running, the asker is the application's own client and passes a zero `FoundryMod`; a mod that
//! passes that while it runs is refused, so it cannot borrow the application's policy.

const std = @import("std");
const builtin = @import("builtin");
const app = @import("app");
const mod = @import("mod");

const policy_mod = @import("policy.zig");
const policy_types = @import("policy_types.zig");
const types = @import("types.zig");

const Bool = types.Bool;
const Mod = types.Mod;
const Result = types.Result;

/// Whether `self` names whoever is asking. Every v10 call that takes a `self` starts here.
pub fn asker(h: anytype, self: Mod) Result {
    const running = h.caller();
    if (self.isNone()) return if (running == null) .ok else .refused;
    if (h.modId(self) == null) return .invalid_handle;
    return if ((running orelse return .refused).eql(self)) .ok else .refused;
}

pub fn Of(comptime H: type) type {
    return struct {
        pub fn modGranted(self: Mod, grant: u32, out: ?*Bool) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const wanted = mod.Grant.fromNumber(grant) orelse return .invalid_argument;
            const status = asker(h, self);
            if (status != .ok) return status;
            dst.* = types.boolOut(h.policyOf(self).grants.contains(wanted));
            return .ok;
        }

        pub fn modLimits(self: Mod, out: ?*policy_types.ModLimits) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (dst.size != @sizeOf(policy_types.ModLimits)) return .invalid_argument;
            const status = asker(h, self);
            if (status != .ok) return status;
            var answer: policy_types.ModLimits = .{};
            inline for (@typeInfo(policy_mod.Resource).@"enum".fields) |f| {
                const resource: policy_mod.Resource = @enumFromInt(f.value);
                @field(answer, f.name) = .{ .limit = h.policyOf(self).limit(resource), .used = h.used(self, resource) };
            }
            dst.* = answer;
            return .ok;
        }

        pub fn modHoldAcquire(self: Mod, grant: u32) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const wanted = held(grant) orelse return .invalid_argument;
            const status = asker(h, self);
            if (status != .ok) return status;
            return if (h.acquireHold(self, wanted)) .ok else .refused;
        }

        pub fn modHoldRelease(self: Mod, grant: u32) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const wanted = held(grant) orelse return .invalid_argument;
            const status = asker(h, self);
            if (status != .ok) return status;
            if (!h.hasHold(self, wanted)) return .not_found;
            h.endHold(wanted);
            return .ok;
        }

        fn held(grant: u32) ?mod.Grant {
            const known = mod.Grant.fromNumber(grant) orelse return null;
            return if (known.isHeld()) known else null;
        }

        pub fn hostInfo(out: ?*policy_types.HostInfo) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const info = h.info orelse return .unavailable;
            if (dst.size != @sizeOf(policy_types.HostInfo)) return .invalid_argument;
            dst.* = .{
                .application = info.application,
                .application_version = info.application_version,
                .foundry_major = app.version.major,
                .foundry_minor = app.version.minor,
                .foundry_patch = app.version.patch,
                .os = switch (builtin.os.tag) {
                    .macos => policy_types.os_macos,
                    .windows => policy_types.os_windows,
                    .linux => policy_types.os_linux,
                    else => policy_types.os_other,
                },
                .renderer = switch (info.renderer) {
                    .none => policy_types.renderer_none,
                    .metal => policy_types.renderer_metal,
                    .vulkan => policy_types.renderer_vulkan,
                },
                .has_window = types.boolOut(info.has_window),
            };
            return .ok;
        }

        pub fn render3dStats(out: ?*policy_types.Render3DStats) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            if (dst.size != @sizeOf(policy_types.Render3DStats)) return .invalid_argument;
            const stats = content.renderer.frameStats();
            dst.* = .{
                .instances = if (h.render3d_instances) |set| set.instances.count() else 0,
                .draws = stats.draws,
                .triangles = stats.triangles,
                .culled = stats.culled,
                .lights = stats.lights,
                .shadow_draws = stats.shadow_draws,
                .shadow_tiles = stats.shadow_tiles,
                .shadow_lights_dropped = stats.shadow_lights_dropped + stats.instance_shadows_dropped,
                .particles = stats.particles,
                .particles_dropped = stats.particles_dropped,
            };
            return .ok;
        }
    };
}
