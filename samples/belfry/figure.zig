//! The keeper and the sextons as they are seen (`docs/design/second3d.md` §3.3, §6).
//!
//! **A figure only reads the game.** Each tick, after the game's own step, it tells its machine what the
//! state says, and corrects the pose: feet on the ground, the head toward what is looked at, and palms
//! on what the keeper holds. No tick of the game reads any of it.
//!
//! **What is saved is the `foundry:animator`,** the clips playing and the machine's place in them, since
//! it is a component of the figure's own entity. The feet, the gaze and the hands are not: after a load
//! they settle again within a few ticks. The parameters come from the state alone but for the rate of
//! turning, which needs the tick before, so the rebuild that both a save and a load call has to call
//! `forget`. The two animators are then the same from there on.
//!
//! One tick, for a game with several figures:
//!
//! ```zig
//! keeper.driveKeeper(world, entity, rigs, state, things, dt);
//! for (sextons) |*s| s.driveSexton(...);
//! _ = try scene.animation.advance(world, scene.animation.rigSource(rigs), dt, .{});
//! keeper.presentKeeper(world, entity, rigs, state, things, dt);
//! for (sextons) |*s| s.presentSexton(...);
//! ```
//!
//! `advance` may add a `foundry:root_motion`, so no component's pointer is kept across it. To draw one:
//! its model, `to_world`, and `skin()`.
//!
//! **Hands go from hold to hold by where the body is,** not by a clock: a ladder's phase is the height
//! climbed, and a ledge's the distance along it. So a climber who stops, stops, and one who goes down
//! plays it backward. The lengths below are the clips' own (`scripts/m50/keeper_clips.py`), as a clip's
//! keys are; everything about the place comes from records, through `Things`.
const std = @import("std");
const anim = @import("anim");
const asset = @import("asset");
const core = @import("core");
const physics = @import("physics3d");
const scene = @import("scene");
const state = @import("state.zig");
const Meter = @import("timing.zig").Meter;
const ContentId = core.ContentId;
const Entity = scene.Entity;
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Transform = core.math.Transform;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);

/// What a clip's feet, a rung and a landing fire, for sound that wants the picture's timing. The game's own
/// `events.zig` has the tick's.
pub const footfall: ContentId = .fromString("belfry:event.footfall");
pub const rung_event: ContentId = .fromString("belfry:event.rung");
pub const land_event: ContentId = .fromString("belfry:event.land");

/// What a figure is made of. A sexton's come from its record.
pub const Parts = struct {
    model: ContentId,
    set: ContentId,
    machine: ContentId,

    pub const keeper: Parts = .{
        .model = .fromString("belfry:models.keeper"),
        .set = .fromString("belfry:keeper.set"),
        .machine = .fromString("belfry:keeper.machine"),
    };
};

/// More than either skeleton has. A mod's model with more goes undrawn.
pub const max_joints = 64;

// The clips' lengths, in metres.
/// The part of a lap a hand holds still for. It moves on in the rest, the right half a lap after the left.
const stance: f32 = 0.6;
/// Where a climber's hands are above the feet, midway through a hold.
const climb_hands: f32 = 1.62;
const climb_half_width: f32 = 0.17;
const shimmy_lap: f32 = 0.5;
const ledge_half_width: f32 = 0.22;
const push_half_width: f32 = 0.20;
const push_height: f32 = 1.12;
/// The upper hand on the rope, from the feet, at the top of a pull and the bottom, and the lower hand under it.
const haul_top: f32 = 1.72;
const haul_low: f32 = 1.10;
const haul_apart: f32 = 0.20;
const haul_seconds: f32 = 1.2;
/// The part of a haul that pulls down.
const haul_down: f32 = 0.55;
const carry_height: f32 = 1.0;
const carry_ahead: f32 = 0.34;
/// How far through a pull-up the hands stay on the edge. Past that the body is above it.
const pull_up_holds: f32 = 0.6;
/// Ticks off the ground before a step down counts as a fall.
const air_grace: u32 = 6;
/// Water this deep over the feet is waded through.
const wade_depth: f32 = 0.2;
/// A body that went less far than this in a tick, metres, is still.
const still: f32 = 1e-4;
/// How fast the speed a figure is posed at may change, m/s a second.
const speed_ease: f32 = 14;

pub const Ladder = struct {
    /// The middle of its foot. Rung `k`, from 1, is `k * rung` above it, up to `height`.
    foot: Vec3,
    height: f32,
    /// The way a climber looks, a yaw about +Y.
    facing: f32,
    rung: f32 = 0.3,
};
pub const Weight = struct { radius: f32, height: f32 };
pub const Block = struct { position: Vec3, half_extents: Vec3 };

/// What is about the keeper this tick, as the game knows it: whatever it holds, looks at or stands on.
/// One that is missing is not held, and the clip plays without it.
pub const Things = struct {
    /// The ladder `Keeper.hold` names.
    ladder: ?Ladder = null,
    /// The weight carried.
    weight: ?Weight = null,
    /// The block pushed.
    block: ?Block = null,
    /// Anywhere on the bell rope, which hangs along +Y.
    rope: ?Vec3 = null,
    pull_up_seconds: f32 = 0.9,
    /// The water's height in the world.
    water: ?f32 = null,
    /// Where the head turns to.
    look: ?Vec3 = null,
    /// What the feet stand on. With none they are the clip's.
    ground: ?Ground = null,
};

pub const Ground = struct {
    world: *physics.World,
    /// The layers a foot may stand on: the level's and the lift's, and never a character's.
    mask: u32,

    fn look(ctx: ?*anyopaque, _: usize, probe: anim.Probe) anim.Ground {
        const self: *const Ground = @ptrCast(@alignCast(ctx.?));
        const hit = (self.world.raycast(probe.origin, probe.direction, probe.distance, .{ .mask = self.mask }) catch null) orelse return .{};
        return .{ .hit = true, .point = hit.point, .normal = hit.normal };
    }
};

/// How a body stands: the shortest turn from +Y to its own up, after `yaw` about +Y. For a body whose up
/// is +Y this is the yaw alone, and a yaw of 0 looks along -Z.
pub fn orientation(up: Vec3, yaw: f32) Quat {
    const turn = Quat.fromAxisAngle(.up, yaw);
    if (up.eql(.up) or !up.isFinite()) return turn;
    return anim.ik.fromTo(.up, up).mul(turn).normalize();
}

/// How a hand is held for its palm and fingers to point these ways.
fn held(palm: Vec3, fingers: Vec3) ?Quat {
    return Quat.lookRotation(palm, fingers);
}

pub const Figure = struct {
    parts: Parts,
    rig: asset.RigHandle = .none,
    /// None when its set or its machine does not build, which a mod may cause: it goes undrawn.
    machine: asset.MachineHandle = .none,
    feet: anim.Feet = .{},
    gaze: anim.Aim = .{},
    hands: anim.Hands = .{},
    /// What each of the rig's arms holds this tick, in its order.
    holds: [anim.max_arms]anim.Hold = @splat(.{}),
    /// The yaw a tick ago.
    turned_from: ?f32 = null,
    /// The place along a ladder or an edge a tick ago. Hands that have stopped finish on a hold.
    along: ?f32 = null,
    resting: bool = true,
    to_world: Mat4 = .identity,
    joint_count: usize = 0,
    /// Measurement only.
    meter: ?*Meter = null,
    scratch: [3 * max_joints]Transform = undefined,
    pose: [max_joints]Transform = undefined,
    matrices: [max_joints]Mat4 = undefined,

    /// A figure whose content does not build is still a figure: it says so once, and is not drawn.
    pub fn init(rigs: *asset.Rigs, parts: Parts) std.mem.Allocator.Error!Figure {
        var self: Figure = .{ .parts = parts };
        self.rig = rigs.acquire(parts.set) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                log.warn("animation set {f} does not build ({t}); its figure goes undrawn", .{ parts.set, err });
                return self;
            },
        };
        errdefer rigs.release(self.rig);
        self.machine = rigs.acquireMachine(parts.set, parts.machine) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => blk: {
                log.warn("animation machine {f} does not build against {f} ({t}); its figure goes undrawn", .{ parts.machine, parts.set, err });
                break :blk .none;
            },
        };
        return self;
    }

    pub fn deinit(self: *Figure, rigs: *asset.Rigs) void {
        if (!self.machine.isNone()) rigs.releaseMachine(self.machine);
        if (!self.rig.isNone()) rigs.release(self.rig);
        self.* = .{ .parts = self.parts };
    }

    /// Gives `entity` the animator this plays, or keeps the one a save brought. `World.enableAnimation` comes
    /// first, beside `state.register`: a world takes no new kind of component once it has an entity.
    pub fn attach(self: *const Figure, world: *scene.World, entity: Entity) !void {
        const types = world.animation orelse return error.NoAnimation;
        if (scene.animation.animatorOf(world, entity)) |animator| {
            animator.set = self.parts.set;
            animator.machine = self.parts.machine;
            return;
        }
        const fresh: scene.animation.Animator = .{ .set = self.parts.set, .machine = self.parts.machine };
        _ = try world.addComponent(entity, types.animator, std.mem.asBytes(&fresh));
    }

    /// Drops the one thing the animator's next tick would take from the last: the rebuild on the tick of a
    /// save and of a load, or a cut to another place.
    pub fn forget(self: *Figure) void {
        self.turned_from = null;
    }

    /// `forget`, and the feet, hands and gaze go straight to where they belong: a new game, or a load.
    pub fn reset(self: *Figure) void {
        self.forget();
        self.feet = .{};
        self.gaze = .{};
        self.hands = .{};
        self.along = null;
        self.resting = true;
        self.joint_count = 0;
    }

    pub fn driveKeeper(self: *Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, k: state.Keeper, things: Things, dt: f32) void {
        const rise = k.velocity.dot(k.up);
        const flat = k.velocity.sub(k.up.scale(rise));
        const mode = std.enums.fromInt(state.Mode, k.mode) orelse .free;
        const ahead = orientation(k.up, k.yaw).rotate(.forward);
        const back = mode == .push and flat.dot(ahead) < 0;
        const grounded = k.grounded or (k.air_ticks < air_grace and rise < 0.5);
        const side = switch (mode) {
            .hang => flat.dot(alongEdge(k) orelse .zero),
            .free => self.turning(k.yaw, dt),
            else => 0,
        };
        self.turned_from = k.yaw;
        const deep = if (things.water) |water| water - k.feet.y >= wade_depth else false;
        self.setSpeed(world, entity, rigs, if (back) -flat.length() else flat.length(), dt);
        self.set(world, entity, rigs, "grounded", if (grounded) 1 else 0);
        self.set(world, entity, rigs, "rise", rise);
        self.set(world, entity, rigs, "mode", @floatFromInt(@intFromEnum(mode)));
        self.set(world, entity, rigs, "phase", phaseOf(k, things, side, dt));
        self.set(world, entity, rigs, "side", side);
        self.set(world, entity, rigs, "load", if (k.carrying != 0) 1 else 0);
        self.set(world, entity, rigs, "wading", if (deep) 1 else 0);
    }

    /// `caught` is whether this one has the keeper, which only the rules know.
    pub fn driveSexton(self: *Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, s: state.Sexton, caught: bool, dt: f32) void {
        self.setSpeed(world, entity, rigs, (Vec3{ .x = s.velocity.x, .y = 0, .z = s.velocity.z }).length(), dt);
        self.set(world, entity, rigs, "searching", if (s.mode == @intFromEnum(state.SextonMode.searching)) 1 else 0);
        self.set(world, entity, rigs, "caught", if (caught) 1 else 0);
    }

    pub fn presentKeeper(self: *Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, k: state.Keeper, things: Things, dt: f32) void {
        const mode = std.enums.fromInt(state.Mode, k.mode) orelse .free;
        self.to_world = Mat4.trs(k.feet, orientation(k.up, k.yaw), .one);
        const place: ?f32 = switch (mode) {
            .ladder => k.along,
            .hang => k.hold_at.dot(alongEdge(k) orelse .zero),
            else => null,
        };
        self.resting = place == null or self.along == null or @abs(place.? - self.along.?) < still;
        self.along = place;
        self.holds = @splat(.{});
        if (rigs.get(self.rig)) |rig| {
            for ([_][]const u8{ "left", "right" }, [_]f32{ -1, 1 }) |name, side| {
                if (armOf(rig.*, name)) |arm| self.holds[arm] = self.holdOf(k, mode, things, side, dt);
            }
        }
        const standing = k.grounded and switch (mode) {
            .free, .push, .ring => true,
            .ladder, .hang, .pull_up => false,
        };
        self.present(world, entity, rigs, if (standing) things.ground else null, things.look, dt);
    }

    pub fn presentSexton(self: *Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, s: state.Sexton, ground: ?Ground, look: ?Vec3, dt: f32) void {
        self.to_world = Mat4.trs(s.feet, orientation(.up, s.yaw), .one);
        self.present(world, entity, rigs, ground, look, dt);
    }

    fn present(self: *Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, ground: ?Ground, look: ?Vec3, dt: f32) void {
        self.joint_count = 0;
        const figure = scene.animation.figureOf(world, entity, scene.animation.rigSource(rigs)) orelse return;
        if (figure.jointCount() > max_joints) return;
        var under = ground;
        var corrections: scene.animation.Corrections = .{
            .to_world = self.to_world,
            .dt = dt,
            .hands = .{ .state = &self.hands, .holds = &self.holds },
        };
        if (under) |*g| {
            corrections.feet = .{ .state = &self.feet, .ctx = g, .ground = Ground.look };
        } else {
            // Off the ground, a foot must not come back to where it last stood.
            self.feet = .{};
        }
        var gazes: [1]scene.animation.Gaze = undefined;
        for (figure.rig.aims, 0..) |aim, i| if (aim.name == comptime anim.clipName("head")) {
            gazes[0] = .{ .chain = i, .state = &self.gaze, .target = look };
            corrections.gazes = &gazes;
            break;
        };
        const pose = figure.evaluate(&self.scratch, &self.pose) orelse return;
        const started = Meter.start(self.meter);
        figure.correct(pose, corrections);
        Meter.stopCorrections(self.meter, started);
        self.joint_count = figure.jointCount();
        anim.skinMatrices(figure.rig.skeleton, pose, self.matrices[0..self.joint_count]);
    }

    /// The matrices to draw the model with, `to_world` beside them. Empty when there is nothing to draw.
    pub fn skin(self: *const Figure) []const Mat4 {
        return self.matrices[0..self.joint_count];
    }

    /// Where the weight in the keeper's hands is, by its own feet: what the game draws it with.
    pub fn carried(self: *const Figure, weight: Weight) Mat4 {
        const centre = carryCentre(weight);
        return self.to_world.mul(Mat4.translation(centre.sub(.init(0, weight.height / 2, 0))));
    }

    /// Where an arm's grip is now, in the world. A sexton's `lamp` is its flame, for the light.
    pub fn grip(self: *const Figure, rigs: *const asset.Rigs, name: []const u8) ?Vec3 {
        if (self.joint_count == 0) return null;
        const rig = rigs.get(self.rig) orelse return null;
        const arm = rig.arms[armOf(rig.*, name) orelse return null];
        const wrist = anim.ik.modelOf(rig.skeleton, .{ .local = @constCast(self.pose[0..self.joint_count]) }, arm.chain.end);
        return self.to_world.mulPoint(wrist.mulPoint(arm.grip));
    }

    /// Every clip and blend the figure can play, in the rig's order, each with its `label`: what a viewer
    /// goes through. Borrowed as a rig is.
    pub fn clips(self: *const Figure, rigs: *const asset.Rigs) []const anim.RigClip {
        return if (rigs.get(self.rig)) |rig| rig.clips else &.{};
    }

    /// Poses the `index`th of `clips`, `seconds` in, standing at `at`: a viewer's. It needs no world and
    /// leaves the animator alone. False when there is no such clip.
    pub fn show(self: *Figure, rigs: *const asset.Rigs, index: usize, seconds: f32, at: Mat4) bool {
        self.joint_count = 0;
        const rig = rigs.get(self.rig) orelse return false;
        if (index >= rig.clips.len or rig.skeleton.jointCount() > max_joints or !std.math.isFinite(seconds)) return false;
        const entry = &rig.clips[index];
        const lap: f32 = if (entry.blend != null) @floatCast(anim.blend_space.lapLength(rig.*, entry, .{ 0, 0 })) else entry.clip.duration;
        const laps = @max(0, seconds) / lap;
        var player: anim.Player = .{};
        player.play(rig.*, entry.name, .{}) catch return false;
        var step: anim.Step = .{};
        player.seek(rig.*, if (entry.loop) laps - @floor(laps) else @min(1, laps), 0, &step);
        self.to_world = at;
        self.joint_count = (scene.animation.Figure{ .rig = rig, .stack = &.{ .players = .{ player, .{}, .{} } } })
            .present(.{}, &self.scratch, &self.pose, &self.matrices) orelse 0;
        return self.joint_count != 0;
    }

    fn set(self: *const Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, comptime name: []const u8, value: f32) void {
        const machine = rigs.getMachine(self.machine) orelse return;
        const stack = scene.animation.stack(world, entity) orelse return;
        // A mod's machine need not read every one, and a value that is not finite is not said.
        anim.machine.set(stack, machine.*, comptime anim.clipName(name), value) catch {};
    }

    /// The speed a figure is posed at, which follows the body's over a few ticks: a body stops in one, and
    /// a pose that did would snap from the middle of a stride. It goes on from the animator's own, which a
    /// save holds, so a loaded figure is posed as the one that saved it.
    fn setSpeed(self: *const Figure, world: *scene.World, entity: Entity, rigs: *const asset.Rigs, to: f32, dt: f32) void {
        const machine = rigs.getMachine(self.machine) orelse return;
        const stack = scene.animation.stack(world, entity) orelse return;
        const from = anim.machine.get(stack, machine.*, comptime anim.clipName("speed")) orelse return;
        const most = speed_ease * dt;
        self.set(world, entity, rigs, "speed", if (most > 0) from + std.math.clamp(to - from, -most, most) else to);
    }

    fn turning(self: *const Figure, yaw: f32, dt: f32) f32 {
        const from = self.turned_from orelse return 0;
        if (!(dt > 0)) return 0;
        const by = yaw - from;
        return (by - std.math.tau * @round(by / std.math.tau)) / dt;
    }

    /// What the hand on `side`, -1 or 1, holds.
    fn holdOf(self: *const Figure, k: state.Keeper, mode: state.Mode, things: Things, side: f32, dt: f32) anim.Hold {
        return switch (mode) {
            .free => if (k.carrying != 0) self.weightHold(things.weight orelse return .{}, side) else .{},
            .ladder => ladderHold(k, things.ladder orelse return .{}, side, self.resting),
            .hang => ledgeHold(k, side, k.hold_at.dot(alongEdge(k) orelse return .{}), self.resting),
            .pull_up => if (phaseOf(k, things, 0, dt) < pull_up_holds) ledgeHold(k, side, null, true) else .{},
            .push => blockHold(k, things.block orelse return .{}, side),
            .ring => self.ropeHold(k, things.rope orelse return .{}, side, dt),
        };
    }

    fn weightHold(self: *const Figure, weight: Weight, side: f32) anim.Hold {
        return .{
            .point = self.to_world.mulPoint(carryCentre(weight).add(.init(side * weight.radius, 0, 0))),
            .rotation = held(self.to_world.mulDirection(.init(-side, 0, 0)), self.to_world.mulDirection(.init(0, 0.25, -1))),
        };
    }

    fn ropeHold(self: *const Figure, k: state.Keeper, rope: Vec3, side: f32, dt: f32) anim.Hold {
        const lower: f32 = if (side < 0) haul_apart else 0;
        return .{
            .point = .init(rope.x, k.feet.y + haulHeight(haulPhase(k, dt)) - lower, rope.z),
            .rotation = held(self.to_world.mulDirection(.init(-side, 0, 0)), self.to_world.mulDirection(.init(0, 0.3, -1))),
        };
    }
};

/// The named arm's place in the rig, which is its place in the holds.
fn armOf(rig: anim.Rig, name: []const u8) ?usize {
    for (rig.arms, 0..) |arm, i| if (arm.name == anim.clipName(name)) return i;
    return null;
}

/// The keeper's right along the edge held, or null when the state has no usable edge.
fn alongEdge(k: state.Keeper) ?Vec3 {
    const right = k.up.cross(k.hold_normal);
    const length = right.length();
    return if (length > 1e-3 and std.math.isFinite(length)) right.scale(1 / length) else null;
}

/// Beyond a figure's chest, so that a wide weight is not inside it.
fn carryCentre(weight: Weight) Vec3 {
    return .init(0, carry_height, -@max(carry_ahead, weight.radius + 0.18));
}

fn fraction(laps: f32) f32 {
    return if (std.math.isFinite(laps)) laps - @floor(laps) else 0;
}

fn ease(t: f32) f32 {
    return t * t * (3 - 2 * t);
}

/// How far through its clip a mode that is placed, and not played, has got.
fn phaseOf(k: state.Keeper, things: Things, side: f32, dt: f32) f32 {
    return switch (std.enums.fromInt(state.Mode, k.mode) orelse .free) {
        .ladder => fraction(k.along / (2 * (things.ladder orelse return 0).rung)),
        .hang => blk: {
            const at = fraction(k.hold_at.dot(alongEdge(k) orelse return 0) / shimmy_lap);
            // `shimmy.l` is also made to play forward, so going left the place runs the other way, matched where
            // each hand is midway through its hold.
            break :blk if (side < 0) fraction(stance - at) else at;
        },
        .pull_up => if (things.pull_up_seconds > 0) std.math.clamp(@as(f32, @floatFromInt(k.mode_ticks)) * dt / things.pull_up_seconds, 0, 1) else 1,
        .ring => haulPhase(k, dt),
        .free, .push => 0,
    };
}

fn haulPhase(k: state.Keeper, dt: f32) f32 {
    return fraction(@as(f32, @floatFromInt(k.mode_ticks)) * dt / haul_seconds);
}

fn haulHeight(at: f32) f32 {
    const down = if (at < haul_down) ease(at / haul_down) else 1 - ease((at - haul_down) / (1 - haul_down));
    return haul_top + (haul_low - haul_top) * down;
}

/// How far down the rope is from where a pull begins, so that it goes with the hands on it.
pub fn haulDrop(k: state.Keeper, dt: f32) f32 {
    if (k.mode != @intFromEnum(state.Mode.ring)) return 0;
    return haul_top - haulHeight(haulPhase(k, dt));
}

const Handover = struct {
    /// How far along the hand is, in the same metres as `at`, less its middle place.
    at: f32,
    /// 0 on a hold, up to 1 between two.
    off: f32,
};

/// Where the hand on `side` is, of a body `at` metres along a row of holds. Hands take turns: one holds a
/// place while the body goes `stance` of a lap, and then goes on a whole lap to its next. A body that
/// rests has both hands on holds, so the one between two goes back, or on if it was nearly there: from any
/// earlier the next one is still too far to reach.
fn handover(at: f32, lap: f32, side: f32, resting: bool) Handover {
    const own: f32 = if (side < 0) 0 else 0.5;
    const laps = at / lap + own;
    const n = @floor(laps);
    const hold = (n - own + stance / 2) * lap;
    const t = std.math.clamp((laps - n - stance) / (1 - stance), 0, 1);
    if (t == 0) return .{ .at = hold, .off = 0 };
    if (resting) return .{ .at = if (t < 0.75) hold else hold + lap, .off = 0 };
    return .{ .at = hold + lap * ease(t), .off = 4 * t * (1 - t) };
}

fn ladderHold(k: state.Keeper, ladder: Ladder, side: f32, resting: bool) anim.Hold {
    if (!(ladder.rung > 0.05) or !(ladder.height >= ladder.rung) or !std.math.isFinite(k.along)) return .{};
    const turn = Quat.fromAxisAngle(.up, ladder.facing);
    const lap = 2 * ladder.rung;
    const hand = handover(k.along, lap, side, resting);
    // The clip's middle height, moved to where a hold falls on a rung of this ladder.
    const reach = stance / 2 * lap;
    const middle = @round((climb_hands + reach) / ladder.rung) * ladder.rung - reach;
    const top = @floor(ladder.height / ladder.rung + 1e-3) * ladder.rung;
    const height = std.math.clamp(hand.at + middle, ladder.rung, top);
    const off: f32 = if (height < top) hand.off else 0;
    return .{
        .point = ladder.foot.add(.init(0, height, 0)).add(turn.rotate(.init(side * climb_half_width, 0, 0.05 * off))),
        .rotation = held(turn.rotate(.forward), .up),
    };
}

/// A hand on the edge at `hold_at`, over it with the fingers toward the wall. `along` is where that is on
/// the edge, for a hand that goes along it, or null for one that stays.
fn ledgeHold(k: state.Keeper, side: f32, along: ?f32, resting: bool) anim.Hold {
    const right = alongEdge(k) orelse return .{};
    const hand: Handover = if (along) |at| handover(at, shimmy_lap, side, resting) else .{ .at = 0, .off = 0 };
    const from = if (along) |at| hand.at - at else 0;
    return .{
        .point = k.hold_at.add(right.scale(side * ledge_half_width + from)).add(k.up.scale(0.025 * hand.off)),
        .rotation = held(k.up.neg(), k.hold_normal.neg()),
    };
}

/// A hand flat on the face the keeper is at, no higher than its top, and on it to either side.
fn blockHold(k: state.Keeper, block: Block, side: f32) anim.Hold {
    const turn = orientation(k.up, k.yaw);
    const ahead = turn.rotate(.forward);
    const across_x = @abs(ahead.x) > @abs(ahead.z);
    const into: Vec3 = if (across_x) .init(std.math.sign(ahead.x), 0, 0) else .init(0, 0, std.math.sign(ahead.z));
    var point = k.feet.add(turn.rotate(.init(side * push_half_width, push_height, 0)));
    const low = block.position.sub(block.half_extents);
    const high = block.position.add(block.half_extents);
    // Inside the face by a palm's half width, or in its middle if it is narrower than that.
    const edge: Vec3 = .init(@min(0.05, block.half_extents.x), @min(0.09, block.half_extents.y), @min(0.05, block.half_extents.z));
    point = .init(
        std.math.clamp(point.x, low.x + edge.x, high.x - edge.x),
        std.math.clamp(point.y, low.y + edge.y, high.y - edge.y),
        std.math.clamp(point.z, low.z + edge.z, high.z - edge.z),
    );
    if (across_x) {
        point.x = if (into.x > 0) low.x else high.x;
    } else {
        point.z = if (into.z > 0) low.z else high.z;
    }
    return .{ .point = point, .rotation = held(into, .up) };
}

test {
    _ = @import("figure_tests.zig");
}
