//! v10's particles, lights and the frame's look (`docs/design/public-api-v10.md` §5, §6).

const std = @import("std");
const render = @import("render3d");

const calls_policy = @import("calls_policy.zig");
const calls_public3d = @import("calls_public3d.zig");
const d3 = @import("public3d_types.zig");
const e = @import("effects_types.zig");
const types = @import("types.zig");

const Mod = types.Mod;
const Result = types.Result;
const failure = calls_public3d.failure;

pub fn Of(comptime H: type) type {
    return struct {
        const Owners = calls_public3d.Of(H);

        // -- particles -----------------------------------------------------------------
        //
        // A system may read how many live, so what changes them is part of the simulation: every
        // call here but the count is refused in a frame callback (ADR-0107).

        pub fn particlesCreate(self: Mod, emitter: types.ContentId, world: ?*const d3.Mat4, stream: u64, out: ?*e.Emitter) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const m = world orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_particles orelse return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (!calls_public3d.affine(m.*)) return .invalid_argument;
            const capacity = set.capacityOf(emitter) catch |err| return failure(err);
            if (!h.hasRoom(self, .emitters, 1) or !h.hasRoom(self, .particles, capacity)) return .limit;
            dst.* = .wrap(set.create(.{ .owner = self.bits, .emitter = emitter, .transform = @bitCast(m.*), .stream = stream }) catch |err| return failure(err));
            return .ok;
        }

        pub fn particlesDestroy(emitter: e.Emitter) callconv(.c) Result {
            const set, const handle = switch (own(emitter)) {
                .refused => |result| return result,
                .ok => |found| found,
            };
            set.destroy(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn particlesSetTransform(emitter: e.Emitter, world: ?*const d3.Mat4) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const m = world orelse return .invalid_argument;
            const set, const handle = switch (own(emitter)) {
                .refused => |result| return result,
                .ok => |found| found,
            };
            if (!calls_public3d.affine(m.*)) return .invalid_argument;
            set.setTransform(handle, @bitCast(m.*)) catch |err| return failure(err);
            return .ok;
        }

        pub fn particlesPlay(emitter: e.Emitter) callconv(.c) Result {
            const set, const handle = switch (own(emitter)) {
                .refused => |result| return result,
                .ok => |found| found,
            };
            set.play(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn particlesStop(emitter: e.Emitter) callconv(.c) Result {
            const set, const handle = switch (own(emitter)) {
                .refused => |result| return result,
                .ok => |found| found,
            };
            set.stop(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn particlesClear(emitter: e.Emitter) callconv(.c) Result {
            const set, const handle = switch (own(emitter)) {
                .refused => |result| return result,
                .ok => |found| found,
            };
            set.clear(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn particlesCount(emitter: e.Emitter, out: ?*u32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_particles orelse return .unavailable;
            const handle = emitter.unwrap(render.ParticleEmitterHandle);
            const status = Owners.owner(h, set.emitterOwner(handle));
            if (status != .ok) return status;
            dst.* = set.liveCount(handle).?;
            return .ok;
        }

        const Own = union(enum) {
            refused: Result,
            ok: struct { *render.Particles, render.ParticleEmitterHandle },
        };

        /// The caller's own emitter, to change.
        fn own(emitter: e.Emitter) Own {
            if (H.inFrame()) return .{ .refused = .refused };
            const h = H.current() orelse return .{ .refused = .unavailable };
            const set = h.render3d_particles orelse return .{ .refused = .unavailable };
            const handle = emitter.unwrap(render.ParticleEmitterHandle);
            const status = Owners.owner(h, set.emitterOwner(handle));
            return if (status == .ok) .{ .ok = .{ set, handle } } else .{ .refused = status };
        }

        // -- lights --------------------------------------------------------------------

        pub fn render3dLightCreateEx(self: Mod, desc: ?*const e.LightDesc, out: ?*d3.Light) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_instances orelse return .unavailable;
            const value = light(given.*) orelse return .invalid_argument;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (value.casts_shadow and !h.policyOf(self).grants.contains(.shadows)) return .refused;
            if (!h.hasRoom(self, .lights, 1)) return .limit;
            if (value.casts_shadow and !h.hasRoom(self, .casting_lights, 1)) return .limit;
            dst.* = .wrap(set.createLight(self.bits, value) catch |err| return failure(err));
            return .ok;
        }

        pub fn render3dLightSetEx(handle: d3.Light, desc: ?*const e.LightDesc) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_instances orelse return .unavailable;
            const value = light(given.*) orelse return .invalid_argument;
            const own_light = handle.unwrap(render.InstanceLightHandle);
            const status = Owners.owner(h, set.lightOwner(own_light));
            if (status != .ok) return status;
            const who = h.caller().?;
            if (value.casts_shadow and !set.lightValue(own_light).?.casts_shadow) {
                if (!h.policyOf(who).grants.contains(.shadows)) return .refused;
                if (!h.hasRoom(who, .casting_lights, 1)) return .limit;
            }
            set.setLight(own_light, value) catch |err| return failure(err);
            return .ok;
        }

        pub fn render3dModelLightsCreate(self: Mod, instance: d3.Instance, out: ?[*]d3.Light, capacity: u32, out_count: ?*u32) callconv(.c) Result {
            const count = out_count orelse return .invalid_argument;
            if (out == null and capacity != 0) return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_instances orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            var status = Owners.creator(h, self);
            if (status != .ok) return status;
            const handle = instance.unwrap(render.InstanceHandle);
            status = Owners.owner(h, set.instanceOwner(handle));
            if (status != .ok) return status;
            const placed = set.placedLightCount(content, handle).?;
            count.* = placed;
            var values: [render.lighting.max_lights]render.Light = undefined;
            if (placed > capacity or placed > values.len) return .limit;
            if (!h.hasRoom(self, .lights, placed)) return .limit;
            const lights = set.placedLights(content, handle, &values) catch |err| return failure(err);
            count.* = @intCast(lights.len);
            const may_cast = h.policyOf(self).grants.contains(.shadows);
            for (lights, 0..) |*value, i| {
                // The record is the model's, not the caller's: one it may not cast still lights.
                if (value.casts_shadow) value.casts_shadow = may_cast and h.hasRoom(self, .casting_lights, 1);
                const made = set.createLight(self.bits, value.*) catch |err| {
                    for (out.?[0..i]) |*before| {
                        set.destroyLight(before.unwrap(render.InstanceLightHandle)) catch unreachable;
                        before.* = .none;
                    }
                    return failure(err);
                };
                out.?[i] = .wrap(made);
            }
            return .ok;
        }

        // -- the look ------------------------------------------------------------------

        pub fn frameEnvironmentSet(self: Mod, environment: types.ContentId) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            const status = holdsLook(h, self);
            if (status != .ok) return status;
            if (!environment.isNone()) content.checkEnvironment(environment) catch |err| return failure(err);
            h.held_look.environment = environment;
            return .ok;
        }

        pub fn frameToneSet(self: Mod, tone: types.ContentId) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            const status = holdsLook(h, self);
            if (status != .ok) return status;
            if (!tone.isNone()) content.checkTone(tone) catch |err| return failure(err);
            h.held_look.tone = tone;
            return .ok;
        }

        pub fn frameExposure(out: ?*f32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            if (H.inSystem()) return .refused;
            dst.* = content.renderer.frameStats().exposure_ev100 orelse return .not_found;
            return .ok;
        }

        fn holdsLook(h: *H, self: Mod) Result {
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            return if (h.hasHold(self, .look)) .ok else .refused;
        }
    };
}

/// v6's rules, but that a light without a cone may leave it zero, and may say what v6 cannot.
fn light(d: e.LightDesc) ?render.Light {
    if (d.size != @sizeOf(e.LightDesc)) return null;
    const spot = d.kind == 2;
    var value = calls_public3d.light(.{
        .kind = d.kind,
        .color = d.color,
        .intensity = d.intensity,
        .range = d.range,
        .inner_cone = if (spot) d.inner_cone else 0,
        .outer_cone = if (spot) d.outer_cone else std.math.pi / 4.0,
        .position = d.position,
        .rotation = d.rotation,
        .casts_shadow = 0,
        .reserved = d.reserved,
    }) orelse return null;
    value.casts_shadow = types.boolIn(d.casts_shadow);
    value.source_radius = d.source_radius;
    return if (render.lighting.valid(value)) value else null;
}
