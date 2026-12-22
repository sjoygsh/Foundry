//! v10's frame callback, camera and pointer (`docs/design/public-api-v10.md` §4.3, §4.4).

const render3d = @import("render3d");

const calls_policy = @import("calls_policy.zig");
const frame_types = @import("frame_types.zig");
const public3d = @import("public3d_types.zig");
const types = @import("types.zig");

const Mod = types.Mod;
const Result = types.Result;

pub fn Of(comptime H: type) type {
    return struct {
        pub fn frameCallbackRegister(self: Mod, desc: ?*const frame_types.FrameCallbackDesc) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (!h.calls_frames) return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (given.size != @sizeOf(frame_types.FrameCallbackDesc) or given.run == null) return .invalid_argument;
            // The application's own client has the host's whole frame to draw in.
            const callback = h.frameCallback(self) orelse return .invalid_argument;
            if (callback.disabled) return .refused;
            callback.ctx = given.ctx;
            callback.run = given.run;
            return .ok;
        }

        pub fn frameCallbackUnregister(self: Mod) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            if (!h.calls_frames) return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            const callback = h.frameCallback(self) orelse return .invalid_argument;
            if (callback.run == null) return .not_found;
            callback.ctx = null;
            callback.run = null;
            return .ok;
        }

        pub fn render3dCameraSet(self: Mod, camera: ?*const public3d.Camera3D) callconv(.c) Result {
            const given = camera orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.render3d_content == null) return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (!h.hasHold(self, .camera)) return .refused;
            const value: render3d.Camera = .{
                .position = .init(given.position.x, given.position.y, given.position.z),
                .rotation = .{ .x = given.rotation.x, .y = given.rotation.y, .z = given.rotation.z, .w = given.rotation.w },
                .vertical_fov = given.fov_y,
                .near = given.near,
                .far = given.far,
            };
            if (!value.isValid()) return .invalid_argument;
            h.held_camera = value;
            return .ok;
        }

        pub fn pointerCaptureSet(self: Mod, on: types.Bool) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (!h.hasHold(self, .pointer)) return .refused;
            const captured = types.boolIn(on);
            engine.setPointerCapture(captured) catch |err| return switch (err) {
                error.Unsupported => .unsupported,
                error.InvalidWindow => .unavailable,
            };
            h.pointer_captured = captured;
            return .ok;
        }
    };
}
