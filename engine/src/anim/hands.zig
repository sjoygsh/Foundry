//! Hands: palms held on points the game found (`second3d.md` §6, ADR-0117).
//!
//! **The game says what each hand holds,** a world point or none: a rung, a ledge, a rope, a handle.
//! `anim` knows none of those. `Hands` reaches each arm by `ik.twoBone`, bending the elbow the way the
//! clip has it, so that the palm, and not the wrist, lands on the point.
//!
//! **The wrist's rotation is settled first, and the grip's offset after it,** or a turned hand would
//! swing its palm off the point. With no rotation given, the hand faces as the clip has it.
//!
//! **A hand never jumps.** Its weight fades in and out, and away to nothing while the point is out of
//! the arm's reach. A new point, or a new rotation, is swept to at a limited speed. What is held is
//! kept in model space, so a body that turns or is moved carries a hand that is letting go.
//!
//! **`Hands` is presentation, not state,** like `Feet` and `Aim`: never saved, stepped once a tick
//! with the tick's `dt`. It runs last, since feet and gazes both move the shoulders.

const std = @import("std");
const core = @import("core");

const ik = @import("ik.zig");
const pose_mod = @import("pose.zig");
const rig_mod = @import("rig.zig");
const skeleton_mod = @import("skeleton.zig");

const Mat4 = core.math.Mat4;
const Pose = pose_mod.Pose;
const Quat = core.math.Quat;
const Rig = rig_mod.Rig;
const Skeleton = skeleton_mod.Skeleton;
const Vec3 = core.math.Vec3;

/// The most arms one rig may hold: two now, and four costs nothing to allow.
pub const max_arms = 4;

/// Seconds a hand's weight takes to fade fully in or out.
pub const fade: f32 = 0.2;
/// How fast a held hand sweeps toward its point, in metres a second relative to the figure. A point
/// slower than this is followed exactly.
pub const reach_speed: f32 = 4;
/// How fast a held hand turns toward its rotation, in radians a second.
pub const turn_speed: f32 = 10;

/// Which way an elbow bends when the clip has the arm straight: down and back.
const straight_bend: Vec3 = .init(0, -std.math.sqrt1_2, std.math.sqrt1_2);

/// An arm as a set says it.
pub const Arm = struct {
    /// `clipName` of what the set calls it.
    name: u64,
    /// A shoulder, an elbow and a wrist.
    chain: ik.TwoBone,
    /// Where the palm is from the wrist, in the wrist's frame.
    grip: Vec3,
    /// The hand's frame in the wrist's: `gripFrame` of where its fingers and its palm point. The
    /// identity for a wrist whose own +Y is along the fingers and −Z out of the palm.
    frame: Quat = .identity,
    label: []const u8 = "",
};

pub const ArmError = ik.TwoBone.ValidateError || error{ TooManyArms, UnnamedArm, DuplicateArm, InvalidGrip };

pub fn validateArms(rig: Rig) ArmError!void {
    if (rig.arms.len > max_arms) return error.TooManyArms;
    for (rig.arms, 0..) |arm, i| {
        if (arm.name == 0) return error.UnnamedArm;
        for (rig.arms[0..i]) |earlier| {
            if (earlier.name == arm.name) return error.DuplicateArm;
        }
        try arm.chain.validate(rig.skeleton);
        if (!arm.grip.isFinite() or !arm.frame.isUnit()) return error.InvalidGrip;
    }
}

/// A hand's frame from two directions in its wrist's: −Z out of the palm, and +Y as near the fingers
/// as it can be. Null when either is zero or not finite, or when they are parallel. A game makes a
/// `Hold`'s rotation the same way, with `Quat.lookRotation`.
pub fn gripFrame(fingers: Vec3, palm: Vec3) ?Quat {
    const frame = Quat.lookRotation(palm, fingers) orelse return null;
    return if (frame.isUnit()) frame else null;
}

/// What one arm is asked to hold this tick.
pub const Hold = struct {
    /// Where the palm goes, in world space. Null lets go.
    point: ?Vec3 = null,
    /// How the hand is turned, in world space: its −Z is the way the palm faces and its +Y the way
    /// the fingers point. Null, or a value that is no rotation, leaves the hand as the clip turns it.
    rotation: ?Quat = null,
    /// How firmly, 0 to 1.
    wanted: f32 = 1,
};

pub const HandState = struct {
    /// Where the palm is held now, and the wrist's rotation, in model space, both smoothed.
    at: Vec3 = .zero,
    turn: Quat = .identity,
    /// How firmly, 0 to 1. At 0 the other two mean nothing, and the next point is taken as it is.
    weight: f32 = 0,
    /// Whether the point was out of the arm's reach on the last tick.
    beyond: bool = false,

    fn apply(state: *HandState, skeleton: Skeleton, arm: Arm, pose: Pose, to_model: Mat4, hold: Hold, step: f32) void {
        const chain = arm.chain;
        const wrist = ik.modelOf(skeleton, pose, chain.end);
        const clip_turn = ik.modelRotation(skeleton, pose, chain.end);
        const usable = state.at.isFinite() and state.turn.isUnit() and std.math.isFinite(state.weight);
        const current = if (usable) std.math.clamp(state.weight, 0, 1) else 0;

        var goal: f32 = 0;
        const point = pointIn(to_model, hold.point);
        if (point) |target| {
            goal = if (std.math.isFinite(hold.wanted)) std.math.clamp(hold.wanted, 0, 1) else 0;
            const turn = turnIn(to_model, arm, hold.rotation) orelse clip_turn;
            if (current == 0) {
                state.at = target;
                state.turn = turn;
            } else {
                state.at = toward(state.at, target, reach_speed * step);
                state.turn = ik.turnToward(state.turn, turn, turn_speed * step);
            }
        }

        // The grip at the figure's own size, still in the wrist's frame, then as the hand is turned.
        const grip = clip_turn.conjugate().rotate(wrist.mulDirection(arm.grip));
        const wrist_at = state.at.sub(state.turn.rotate(grip));

        const shoulder = ik.positionOf(ik.modelOf(skeleton, pose, chain.root));
        const elbow = ik.positionOf(ik.modelOf(skeleton, pose, chain.middle));
        const upper = elbow.sub(shoulder).length();
        const lower = ik.positionOf(wrist).sub(elbow).length();
        const span = wrist_at.sub(shoulder).length();
        const bones = upper > 0 and lower > 0;
        // Written so a NaN is out of reach. Too close to fold to is out of reach as well.
        const reached = bones and span <= upper + lower and span >= @abs(upper - lower);
        state.beyond = point != null and !reached;
        if (!reached) goal = 0;

        state.weight = if (current < goal) @min(goal, current + step / fade) else @max(goal, current - step / fade);
        if (state.weight == 0 or !bones or !std.math.isFinite(span)) return;

        const joints = [_]u16{ chain.root, chain.middle, chain.end };
        var before: [joints.len]Quat = undefined;
        for (joints, &before) |joint, *rotation| rotation.* = pose.local[joint].rotation;
        ik.twoBone(skeleton, pose, chain, wrist_at, ik.poleOf(skeleton, pose, chain, straight_bend), 1);
        ik.setModelRotation(skeleton, pose, chain.end, state.turn);
        if (state.weight >= 1) return;
        for (joints, before) |joint, rotation| {
            pose.local[joint].rotation = Quat.slerp(rotation, pose.local[joint].rotation, state.weight);
        }
    }
};

pub const Hands = struct {
    arms: [max_arms]HandState = @splat(.{}),

    /// Corrects `pose` for one tick: each of the rig's arms reached toward its entry of `holds`, or
    /// letting go if it has none. An arm at no weight is not touched. A `to_world` that cannot be
    /// undone changes nothing.
    pub fn reach(hands: *Hands, rig: Rig, pose: Pose, to_world: Mat4, holds: []const Hold, dt: f32) void {
        const to_model = to_world.inverse() orelse return;
        const step: f32 = if (std.math.isFinite(dt) and dt > 0) dt else 0;
        const count = @min(rig.arms.len, max_arms);
        for (rig.arms[0..count], hands.arms[0..count], 0..) |arm, *state, i| {
            state.apply(rig.skeleton, arm, pose, to_model, if (i < holds.len) holds[i] else .{}, step);
        }
    }
};

/// Null for a point that is no number, or so far that its distance is none: that lets go.
fn pointIn(to_model: Mat4, point: ?Vec3) ?Vec3 {
    const model = to_model.mulPoint(point orelse return null);
    return if (std.math.isFinite(model.length())) model else null;
}

/// The wrist's rotation in model space that turns the hand to `rotation` in the world. Read from
/// where its axes point, so a figure drawn at any size turns the same.
fn turnIn(to_model: Mat4, arm: Arm, rotation: ?Quat) ?Quat {
    const world = rotation orelse return null;
    if (!world.isUnit()) return null;
    const palm = to_model.mulDirection(world.rotate(Vec3.forward));
    const fingers = to_model.mulDirection(world.rotate(Vec3.up));
    const hand = gripFrame(fingers, palm) orelse return null;
    return hand.mul(arm.frame.conjugate()).normalize();
}

/// Moves `from` toward `to` by at most `by`.
fn toward(from: Vec3, to: Vec3, by: f32) Vec3 {
    const between = to.sub(from);
    const distance = between.length();
    if (distance <= by) return to;
    return from.add(between.scale(by / distance));
}
