//! Figures mods play, and instances drawn in their poses (`docs/design/public-api-v10.md` §8,
//! ADR-0071, ADR-0073).
//!
//! **An animator is the world's, and what it plays is content's.** A world saves the one by the
//! other's ID, so a loaded animator names a set that nobody has asked for. This holds every set and
//! machine that an animator in the world names, so a mod's figure walks on after a load with
//! nothing done.
//!
//! **A pose is taken once a tick, from a finished one,** and corrected then: feet and aims ease by
//! ticks. A frame shows a place between the last two. Nothing here is saved, and nothing a system
//! may ask depends on it.

const std = @import("std");
const anim = @import("anim");
const asset = @import("asset");
const core = @import("core");
const render3d = @import("render3d");
const scene = @import("scene");

const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const animation = scene.animation;
const ContentId = core.ContentId;
const InstanceHandle = render3d.InstanceHandle;
const Mat4 = core.math.Mat4;
const Mod = types.Mod;
const Quat = core.math.Quat;
const Transform = core.math.Transform;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.abi);

/// What an animator names, held for as long as one does.
const Held = struct {
    set: ContentId,
    /// `.none` for a player driven by hand, which needs the set alone.
    machine: ContentId,
    rig: asset.RigHandle = .none,
    built: asset.MachineHandle = .none,
    /// It did not build, against the content of `generation`: not tried again until that moves.
    failed: bool = false,
    generation: u64 = 0,
    wanted: bool = true,

    fn release(held: Held, rigs: *asset.Rigs) void {
        if (!held.built.isNone()) rigs.releaseMachine(held.built);
        if (!held.rig.isNone()) rigs.release(held.rig);
    }
};

/// One of the rig's chains, once a mod has aimed it. It is kept after, for the gaze to fade.
const AimState = struct {
    /// `clipName` of the chain, since a reload may number it otherwise. Zero is none.
    name: u64 = 0,
    state: anim.Aim = .{},
    target: ?Vec3 = null,
};

pub const Follow = struct {
    instance: InstanceHandle,
    owner: Mod,
    entity: scene.Entity,

    /// What the mod found under each leg, in the rig's order, and whether planted feet are held.
    grounds: [anim.max_legs]anim.Ground = @splat(.{}),
    hold: bool = false,
    /// Feet were given once: they are eased back after the last are cleared, too.
    footed: bool = false,
    feet: anim.Feet = .{},
    aims: [anim.gaze.max_aims]AimState = @splat(.{}),

    /// The last two ticks' poses, in one allocation, each `joints` long, and where they were.
    poses: []Transform = &.{},
    joints: usize = 0,
    placed: [2]Mat4 = @splat(.identity),
    /// Which half is the newest, and how many hold a pose: none, one, or both.
    newest: u1 = 0,
    taken: u8 = 0,

    pub fn setGrounds(self: *Follow, grounds: []const anim.Ground, hold: bool) void {
        self.grounds = @splat(.{});
        @memcpy(self.grounds[0..grounds.len], grounds);
        self.hold = hold and grounds.len != 0;
        self.footed = self.footed or grounds.len != 0;
    }

    /// The caller has checked that `rig` has the chain.
    pub fn setAim(self: *Follow, rig: *const anim.Rig, name: u64, target: ?Vec3) void {
        if (self.aimOf(name)) |entry| {
            entry.target = target;
            return;
        }
        if (target == null) return;
        // A rig has no more chains than there are places, so one is free or is of an older rig's.
        for (&self.aims) |*entry| {
            const kept = for (rig.aims) |chain| {
                if (chain.name == entry.name) break true;
            } else false;
            if (kept) continue;
            entry.* = .{ .name = name, .target = target };
            return;
        }
    }

    fn aimOf(self: *Follow, name: u64) ?*AimState {
        for (&self.aims) |*entry| if (entry.name == name) return entry;
        return null;
    }

    fn groundAt(ctx: ?*anyopaque, leg: usize, _: anim.Probe) anim.Ground {
        const self: *Follow = @ptrCast(@alignCast(ctx.?));
        return self.grounds[leg];
    }

    fn half(self: *const Follow, which: u1) anim.Pose {
        return .{ .local = self.poses[@as(usize, which) * self.joints ..][0..self.joints] };
    }

    /// Where a figure is drawn: its entity's place, and the instance's own within it. **Computed,
    /// not read from `foundry:world_transform`:** a game propagates before mods' systems run, so
    /// what one moved this tick would be a tick behind, with its feet on this tick's ground.
    pub fn place(world: *const scene.World, entity: scene.Entity, own: Mat4) Mat4 {
        return if (scene.hierarchy.worldOf(world, entity)) |at| Mat4.mul(at, own) else own;
    }

    /// The pose of the tick just finished. `ticked` is false for one asked about before any was.
    fn take(self: *Follow, gpa: Allocator, world: *scene.World, rigs: *asset.Rigs, own: Mat4, ticked: bool) Allocator.Error!void {
        const figure = animation.figureOf(world, self.entity, animation.rigSource(rigs)) orelse {
            self.taken = 0;
            return;
        };
        const n = figure.jointCount();
        if (self.joints != n) {
            self.taken = 0;
            self.joints = 0;
            gpa.free(self.poses);
            self.poses = &.{};
            self.poses = try gpa.alloc(Transform, 2 * n);
            self.joints = n;
        }
        const into = if (self.taken == 0) self.newest else self.newest ^ 1;
        const to_world = place(world, self.entity, own);

        var gazes: [anim.gaze.max_aims]animation.Gaze = undefined;
        var count: usize = 0;
        for (figure.rig.aims, 0..) |aim, chain| {
            const entry = self.aimOf(aim.name) orelse continue;
            gazes[count] = .{ .chain = chain, .state = &entry.state, .target = entry.target };
            count += 1;
        }
        var scratch: [3 * anim.max_joints]Transform = undefined;
        const pose = figure.evaluate(&scratch, self.half(into).local).?;
        figure.correct(pose, .{
            .to_world = to_world,
            .dt = if (ticked) figure.stack.players[0].dt else 0,
            .feet = if (self.footed) .{ .state = &self.feet, .ctx = self, .ground = &groundAt, .lock = self.hold } else null,
            .gazes = gazes[0..count],
        });
        self.placed[into] = to_world;
        self.newest = into;
        self.taken = @min(self.taken + 1, 2);
    }

    /// The pose `alpha` of the way from the last tick but one to the last, handed to the instance.
    fn show(self: *Follow, set: *render3d.Instances, skeleton: anim.Skeleton, alpha: f32) render3d.instances.Error!void {
        const last = self.half(self.newest);
        var mixed: [anim.max_joints]Transform = undefined;
        var pose = last;
        var world = self.placed[self.newest];
        if (self.taken == 2) {
            pose = .{ .local = mixed[0..self.joints] };
            anim.blend(self.half(self.newest ^ 1), last, alpha, pose);
            world = between(self.placed[self.newest ^ 1], world, alpha);
        }
        var palette: [anim.max_joints]Mat4 = undefined;
        anim.skinMatrices(skeleton, pose, palette[0..self.joints]);
        try set.setPose(self.instance, world, palette[0..self.joints]);
    }
};

/// Part of the way from one place to another. A place that is not a move, a turn and a scale, or
/// that is mirrored in only one of the two, has nothing between: it is the second.
fn between(from: Mat4, to: Mat4, alpha: f32) Mat4 {
    if (alpha >= 1) return to;
    const a = Transform.fromMat4Exact(from) catch return to;
    const b = Transform.fromMat4Exact(to) catch return to;
    if ((a.scale.x < 0) != (b.scale.x < 0)) return to;
    return Mat4.trs(Vec3.lerp(a.translation, b.translation, alpha), Quat.slerp(a.rotation, b.rotation, alpha), Vec3.lerp(a.scale, b.scale, alpha));
}

pub const Animation = struct {
    held: std.ArrayList(Held) = .empty,
    follows: std.ArrayList(Follow) = .empty,
    /// A tick began since the poses were last taken.
    ticked: bool = false,

    fn heldOf(self: *Animation, set: ContentId, machine: ContentId) ?*Held {
        for (self.held.items) |*held| {
            if (held.set.eql(set) and held.machine.eql(machine)) return held;
        }
        return null;
    }

    /// Holds a set, and a machine against it unless it is `.none`, and says what is wrong with one
    /// that does not build.
    pub fn hold(self: *Animation, h: anytype, set: ContentId, machine: ContentId) asset.rigs.MachineError!void {
        const rigs = h.rigs.?;
        const known = self.heldOf(set, machine);
        if (known) |held| if (!held.failed) return;
        if (known == null) try self.held.ensureUnusedCapacity(rigs.gpa, 1);
        var fresh: Held = .{ .set = set, .machine = machine };
        if (machine.isNone()) fresh.rig = try rigs.acquire(set) else fresh.built = try rigs.acquireMachine(set, machine);
        if (known) |held| held.* = fresh else self.held.appendAssumeCapacity(fresh);
    }

    /// Holds what the world's animators name now, and lets go of what none does.
    fn sync(self: *Animation, h: anytype) void {
        const rigs = h.rigs orelse return;
        const world = h.world orelse return;
        const component = (world.animation orelse return).animator;
        const generation = if (h.engine) |engine| engine.contentGeneration() else 0;
        for (self.held.items) |*held| held.wanted = false;
        var query = world.query(&.{component});
        while (query.next()) |entity| {
            const animator = animation.animatorOf(world, entity).?;
            if (self.heldOf(animator.set, animator.machine)) |held| {
                held.wanted = true;
                if (!held.failed or held.generation == generation) continue;
            }
            self.hold(h, animator.set, animator.machine) catch |err| {
                const known = self.heldOf(animator.set, animator.machine);
                if (known == null) log.warn("animation set {f} with machine {f} does not build ({t}); what plays it stands still", .{ animator.set, animator.machine, err });
                const failed: Held = .{ .set = animator.set, .machine = animator.machine, .failed = true, .generation = generation };
                // With no memory to remember it by, it is tried again on the next tick.
                if (known) |held| held.* = failed else self.held.append(rigs.gpa, failed) catch {};
            };
        }
        var i: usize = self.held.items.len;
        while (i > 0) {
            i -= 1;
            if (!self.held.items[i].wanted) self.held.orderedRemove(i).release(rigs);
        }
    }

    // -- instances ---------------------------------------------------------------------

    pub fn followOf(self: *Animation, instance: InstanceHandle) ?*Follow {
        for (self.follows.items) |*follow| if (follow.instance.eql(instance)) return follow;
        return null;
    }

    /// Follows an entity from now, from nothing: no pose between here and where it was last.
    pub fn start(self: *Animation, gpa: Allocator, set: *render3d.Instances, instance: InstanceHandle, owner: Mod, entity: scene.Entity) Allocator.Error!void {
        const fresh: Follow = .{ .instance = instance, .owner = owner, .entity = entity };
        if (self.followOf(instance)) |follow| {
            gpa.free(follow.poses);
            follow.* = fresh;
        } else try self.follows.append(gpa, fresh);
        set.clearPose(instance);
    }

    pub fn stop(self: *Animation, gpa: Allocator, set: *render3d.Instances, instance: InstanceHandle) void {
        const follow = self.followOf(instance) orelse return;
        gpa.free(follow.poses);
        _ = self.follows.orderedRemove(follow - self.follows.items.ptr);
        set.clearPose(instance);
    }

    /// Instances of an owner's that follow something now. One destroyed is none.
    pub fn used(self: *const Animation, set: *const render3d.Instances, who: Mod) u64 {
        var n: u64 = 0;
        for (self.follows.items) |*follow| {
            n += @intFromBool(follow.owner.eql(who) and set.instanceOwner(follow.instance) != null);
        }
        return n;
    }

    /// Begins a tick, so what the last one left is finished: its poses are taken first.
    pub fn advance(self: *Animation, h: anytype) void {
        self.takeAll(h);
        self.ticked = true;
        self.sync(h);
    }

    /// What this frame draws, `alpha` of the way from the last tick but one to the last.
    pub fn prepare(self: *Animation, h: anytype, alpha: f32) void {
        self.takeAll(h);
        const rigs = h.rigs orelse return;
        const set = h.render3d_instances orelse return;
        const world = h.world orelse return;
        for (self.follows.items) |*follow| {
            const figure = animation.figureOf(world, follow.entity, animation.rigSource(rigs));
            // Gone since its last tick, or made another figure by a reload: nothing is drawn.
            if (follow.taken == 0 or figure == null or figure.?.jointCount() != follow.joints) {
                set.clearPose(follow.instance);
                continue;
            }
            follow.show(set, figure.?.rig.skeleton, alpha) catch |err| {
                log.warn("a mod's figure is not drawn this frame ({t})", .{err});
                set.clearPose(follow.instance);
            };
        }
    }

    fn takeAll(self: *Animation, h: anytype) void {
        defer self.ticked = false;
        const rigs = h.rigs orelse return;
        const set = h.render3d_instances orelse return;
        const world = h.world orelse return;
        var i: usize = self.follows.items.len;
        while (i > 0) {
            i -= 1;
            const follow = &self.follows.items[i];
            const own = set.worldOf(follow.instance) orelse {
                rigs.gpa.free(follow.poses);
                _ = self.follows.orderedRemove(i);
                continue;
            };
            if (!self.ticked and follow.taken != 0) continue;
            follow.take(rigs.gpa, world, rigs, own, self.ticked) catch log.warn("a mod's figure has no pose this tick (OutOfMemory)", .{});
        }
    }

    /// Frees what an owner's instances follow, or with null everything there is.
    pub fn releaseOwner(self: *Animation, h: anytype, owner: ?Mod) void {
        const rigs = h.rigs orelse return;
        var i: usize = self.follows.items.len;
        while (i > 0) {
            i -= 1;
            const follow = &self.follows.items[i];
            if (owner) |who| if (!follow.owner.eql(who)) continue;
            if (h.render3d_instances) |set| set.clearPose(follow.instance);
            rigs.gpa.free(follow.poses);
            _ = self.follows.orderedRemove(i);
        }
        if (owner != null) return;
        for (self.held.items) |held| held.release(rigs);
        self.held.deinit(rigs.gpa);
        self.follows.deinit(rigs.gpa);
        self.* = .{};
    }
};
