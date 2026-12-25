//! The camera behind the keeper (`docs/design/second3d.md` §16, Step 8): a boom from over the
//! shoulder that a sphere cast shortens at a wall at once, and that lengthens again slowly.
//!
//! The yaw and the pitch it looks along are tick state, `Keeper.look_yaw` and `look_pitch`, because
//! they steer. Everything here is presentation with a caller's dt, and no tick reads it (I9).
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const state = @import("state.zig");
const climb = @import("climb.zig");
const records = @import("body_records.zig");
const Vec3 = core.math.Vec3;
const Quat = core.math.Quat;

/// The keeper as a frame draws them.
pub const View = struct {
    feet: Vec3 = .zero,
    up: Vec3 = .up,
    yaw: f32 = 0,
    look_yaw: f32 = 0,
    look_pitch: f32 = 0,

    pub fn of(k: *const state.Keeper) View {
        return .{ .feet = k.feet, .up = k.up, .yaw = k.yaw, .look_yaw = k.look_yaw, .look_pitch = k.look_pitch };
    }
    /// The way the body stands and faces.
    pub fn rotation(self: View) Quat {
        return climb.frame(self.up, self.yaw);
    }
};

/// Between two ticks, `alpha` of the way, angles by the short way round. A keeper put somewhere
/// else, by a load or a restart, is a caller's to hand over twice.
pub fn between(before: *const state.Keeper, after: *const state.Keeper, alpha: f32) View {
    const a = std.math.clamp(alpha, 0, 1);
    return .{
        .feet = before.feet.lerp(after.feet, a),
        .up = blend(before.up, after.up, a),
        .yaw = angleBetween(before.yaw, after.yaw, a),
        .look_yaw = angleBetween(before.look_yaw, after.look_yaw, a),
        .look_pitch = before.look_pitch + (after.look_pitch - before.look_pitch) * a,
    };
}
fn angleBetween(from: f32, to: f32, a: f32) f32 {
    const by = @mod(to - from + std.math.pi, 2 * std.math.pi) - std.math.pi;
    return climb.wrap(from + by * a);
}
fn blend(from: Vec3, to: Vec3, a: f32) Vec3 {
    const mixed = from.lerp(to, a);
    return if (mixed.lengthSquared() > 1e-6) mixed.normalize() else to;
}

pub const Shot = struct {
    position: Vec3 = .zero,
    rotation: Quat = .identity,
    /// Vertical, radians.
    fov: f32 = 1,
    /// There was no room to stand clear of the keeper, who is then better not drawn.
    inside_keeper: bool = false,
};

pub const Camera = struct {
    settings: ?records.Camera = null,
    /// The feet and the up it follows, behind the keeper's own.
    feet: Vec3 = .zero,
    up: Vec3 = .up,
    /// The boom's length now.
    boom: f32 = 0,
    started: bool = false,

    /// From records the body has already read (`Body.records.camera`), at the content seam.
    pub fn use(self: *Camera, settings: ?records.Camera) void {
        self.settings = settings;
    }
    /// The next frame starts where the keeper is instead of following there: a new game, or a load.
    pub fn cut(self: *Camera) void {
        self.started = false;
    }

    /// One frame's camera. `keeper` is the body it follows (`Body.solid`), which no cast sees, and
    /// `size` its capsule.
    pub fn frame(self: *Camera, world: *physics.World, keeper: physics.BodyHandle, size: physics.CharacterConfig, view: View, dt: f32) Shot {
        const s = self.settings orelse return .{ .position = view.feet.add(view.up.scale(size.height)), .rotation = climb.frame(view.up, view.look_yaw), .inside_keeper = true };
        const step = if (std.math.isFinite(dt) and dt > 0) dt else 0;
        if (!self.started) {
            self.* = .{ .settings = s, .feet = view.feet, .up = view.up, .boom = s.distance, .started = true };
        } else {
            const k = covered(s.follow_half_life, step);
            self.feet = self.feet.lerp(view.feet, k);
            self.up = blend(self.up, view.up, k);
        }
        // Slower than the capsule is wide, or the ball at the boom's start would already touch.
        const ball = @min(s.radius, size.radius * 0.9);
        const inner = std.math.clamp(s.pivot_height, size.radius, size.height - size.radius);
        const aim = climb.frame(self.up, view.look_yaw);
        const pitch = core.math.trig.sinCos(@as(f64, view.look_pitch) * 0.5);
        const rotation = aim.mul(.{ .x = @floatCast(pitch[0]), .y = 0, .z = 0, .w = @floatCast(pitch[1]) }).normalize();

        // Out from inside the keeper, who is in no wall: to where the follower is, to the shoulder,
        // and back along the boom. Each leg starts where the last could go.
        const heart = view.feet.add(view.up.scale(inner));
        const trailing = reach(world, keeper, ball, heart, self.feet.add(self.up.scale(s.pivot_height)));
        const pivot = reach(world, keeper, ball, trailing, trailing.add(aim.rotate(.right).scale(s.shoulder)));
        const back = rotation.rotate(.init(0, 0, 1));
        const room = reach(world, keeper, ball, pivot, pivot.add(back.scale(s.distance))).sub(pivot).length();
        // A wall is obeyed at once, and room is taken back slowly.
        self.boom = @min(room, self.boom + (s.distance - self.boom) * covered(s.lengthen_half_life, step));

        var shot: Shot = .{ .position = pivot.add(back.scale(self.boom)), .rotation = rotation, .fov = s.fov };
        // Too near to see past the keeper: over their head instead, if there is room there.
        const clear = size.radius + ball;
        if (self.boom < s.nearest or fromAxis(view, size, shot.position) < clear) {
            const top = view.feet.add(view.up.scale(size.height + ball + physics.contact_skin * 2));
            const over = reach(world, keeper, ball, heart, top);
            // Back along the boom from up there as far as there is room, level with it or not.
            const raised = reach(world, keeper, ball, over, over.add(back.scale(self.boom)));
            shot.position = if (fromAxis(view, size, raised) >= fromAxis(view, size, over)) raised else over;
            shot.inside_keeper = fromAxis(view, size, shot.position) < clear - physics.contact_skin;
        }
        return shot;
    }
};

/// How far `point` is from the segment the keeper's capsule is round.
fn fromAxis(view: View, size: physics.CharacterConfig, point: Vec3) f32 {
    const along = std.math.clamp(point.sub(view.feet).dot(view.up), size.radius, size.height - size.radius);
    return point.sub(view.feet.add(view.up.scale(along))).length();
}

/// How much of the way is covered in `dt`, half of it every `half_life`.
fn covered(half_life: f32, dt: f32) f32 {
    if (!(half_life > 0)) return 1;
    return 1 - core.math.exp.exp2(-dt / half_life);
}

/// How far a ball gets from `from` toward `to`.
fn reach(world: *physics.World, ignore: physics.BodyHandle, radius: f32, from: Vec3, to: Vec3) Vec3 {
    const by = to.sub(from);
    if (by.lengthSquared() < 1e-10) return from;
    const hit = (world.shapeCast(.{ .sphere = .{ .radius = radius } }, .at(from), by, .{ .ignore = ignore }) catch return from) orelse return to;
    return from.add(by.scale(hit.fraction));
}
