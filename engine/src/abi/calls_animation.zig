//! v10's animators, and instances that follow one (`docs/design/public-api-v10.md` §8). What they
//! keep is `animation.zig`'s; this validates and answers.

const std = @import("std");
const anim = @import("anim");
const core = @import("core");
const render3d = @import("render3d");
const scene = @import("scene");

const a = @import("animation_types.zig");
const calls_public3d = @import("calls_public3d.zig");
const d3 = @import("public3d_types.zig");
const state_mod = @import("animation.zig");
const types = @import("types.zig");

const animation = scene.animation;
const Bool = types.Bool;
const ContentId = types.ContentId;
const Entity = types.Entity;
const Follow = state_mod.Follow;
const Mod = types.Mod;
const Result = types.Result;
const Str = types.Str;
const vec = calls_public3d.vec;

/// Why a set or a machine did not build, for whoever named it. Everything that is not a record
/// missing is content that is wrong, and the log says how.
fn buildFailure(err: anyerror) Result {
    return switch (err) {
        error.OutOfMemory => .out_of_memory,
        error.MissingSet, error.MissingMachine => .not_found,
        else => .invalid_argument,
    };
}

pub fn Of(comptime H: type) type {
    const public3d = calls_public3d.Of(H);
    return struct {
        const Lent = struct { h: *H, world: *scene.World, types: scene.animation.Types, source: animation.RigSource };

        /// The world and the rigs, when the host lends both and its world has animation.
        fn lent() ?Lent {
            const h = H.current() orelse return null;
            const world = h.world orelse return null;
            const rigs = h.rigs orelse return null;
            return .{ .h = h, .world = world, .types = world.animation orelse return null, .source = animation.rigSource(rigs) };
        }

        const Found = union(enum) { animator: *animation.Animator, refused: Result };

        fn animatorOf(l: Lent, entity: Entity) Found {
            const e = entity.unwrap(scene.Entity);
            if (!l.world.contains(e)) return .{ .refused = .invalid_handle };
            return .{ .animator = animation.animatorOf(l.world, e) orelse return .{ .refused = .not_found } };
        }

        const Driven = union(enum) { player: struct { *anim.Player, *const anim.Rig }, refused: Result };

        /// A player for the caller to drive: one that no machine does.
        fn playerOf(l: Lent, entity: Entity) Driven {
            if (l.h.caller() == null) return .{ .refused = .refused };
            const animator = switch (animatorOf(l, entity)) {
                .animator => |found| found,
                .refused => |result| return .{ .refused = result },
            };
            if (!animator.machine.isNone()) return .{ .refused = .refused };
            const rig = l.source.lookup(l.source.ctx, animator.set) orelse return .{ .refused = .not_found };
            return .{ .player = .{ animator.player(), rig } };
        }

        // -- animators -----------------------------------------------------------------

        pub fn animatorAdd(entity: Entity, set: ContentId, machine: ContentId) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const l = lent() orelse return .unavailable;
            if (l.h.caller() == null) return .refused;
            if (set.isNone()) return .invalid_argument;
            const e = entity.unwrap(scene.Entity);
            if (!l.world.contains(e)) return .invalid_handle;
            if (l.world.hasComponent(e, l.types.animator)) return .already_exists;
            l.h.animation.hold(l.h, set, machine) catch |err| {
                if (err != error.OutOfMemory) core.log.scoped(.abi).warn("an animator is refused: set {f}, machine {f} ({t})", .{ set, machine, err });
                return buildFailure(err);
            };
            var animator: animation.Animator = .{ .set = set, .machine = machine };
            if (machine.isNone()) {
                // As its first tick would, so that it can be asked and sought at once.
                const rig = l.source.lookup(l.source.ctx, set).?;
                animator.player().play(rig.*, rig.start, .{}) catch unreachable;
            }
            _ = l.world.addComponent(e, l.types.animator, std.mem.asBytes(&animator)) catch |err| return switch (err) {
                error.OutOfMemory => .out_of_memory,
                else => .internal,
            };
            return .ok;
        }

        pub fn animatorPlay(entity: Entity, desc: ?*const a.Play) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const d = desc orelse return .invalid_argument;
            const l = lent() orelse return .unavailable;
            if (d.size != @sizeOf(a.Play)) return .invalid_argument;
            const name = d.clip.bytes() orelse return .invalid_argument;
            const phase: anim.Phase = switch (d.phase) {
                a.restart => .restart,
                a.keep => .keep,
                else => return .invalid_argument,
            };
            const player, const rig = switch (playerOf(l, entity)) {
                .player => |found| found,
                .refused => |result| return result,
            };
            player.play(rig.*, anim.clipName(name), .{ .fade = d.fade, .phase = phase, .speed = d.speed }) catch |err| return playFailure(err);
            // A clip taken up where it was keeps the speed it had, and this one was given.
            player.setSpeed(rig.*, d.speed) catch unreachable;
            return .ok;
        }

        fn playFailure(err: anim.PlayError) Result {
            return switch (err) {
                error.UnknownClip => .not_found,
                error.InvalidFade, error.InvalidSpeed => .invalid_argument,
            };
        }

        pub fn animatorSetSpeed(entity: Entity, speed: f32) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const l = lent() orelse return .unavailable;
            const player, const rig = switch (playerOf(l, entity)) {
                .player => |found| found,
                .refused => |result| return result,
            };
            player.setSpeed(rig.*, speed) catch |err| return playFailure(err);
            return .ok;
        }

        pub fn animatorSeek(entity: Entity, fraction: f32) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const l = lent() orelse return .unavailable;
            // Written so a NaN is refused.
            if (!(fraction >= 0 and fraction <= 1)) return .invalid_argument;
            const player, const rig = switch (playerOf(l, entity)) {
                .player => |found| found,
                .refused => |result| return result,
            };
            return if (player.jump(rig.*, fraction)) .ok else .not_found;
        }

        pub fn animatorState(entity: Entity, layer: u32, out: ?*a.State) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const l = lent() orelse return .unavailable;
            if (dst.size != @sizeOf(a.State) or layer >= a.max_layers) return .invalid_argument;
            const animator = switch (animatorOf(l, entity)) {
                .animator => |found| found,
                .refused => |result| return result,
            };
            var answer: a.State = .{ .set = animator.set, .machine = animator.machine };
            const figure = animation.figureOf(l.world, entity.unwrap(scene.Entity), l.source) orelse {
                dst.* = answer;
                return .ok;
            };
            answer.resolved = types.boolOut(true);
            answer.layers = if (figure.machine) |machine| @intCast(machine.layers.len) else 1;
            if (layer >= answer.layers) return .not_found;
            const own = figure.stack.layers[layer];
            answer.weight = own.weight;
            answer.ticks = own.state_ticks;
            if (figure.machine) |machine| {
                if (machine.layers[layer].state(own.state)) |state| answer.state = .from(state.label);
            }
            const player = &figure.stack.players[layer];
            if (player.newest < anim.max_channels) {
                const channel = player.channels[player.newest];
                if (anim.Player.usableIn(figure.rig.*, channel)) |clip| {
                    answer.clip = .from(clip.label);
                    answer.fraction = player.seconds(figure.rig.*, player.newest) / clip.clip.duration;
                    answer.speed = channel.speed;
                    answer.finished = types.boolOut(player.finished(figure.rig.*));
                }
            }
            dst.* = answer;
            return .ok;
        }

        const Steered = union(enum) { machine: struct { *anim.Stack, *const anim.Machine }, refused: Result };

        fn machineOf(l: Lent, entity: Entity) Steered {
            const animator = switch (animatorOf(l, entity)) {
                .animator => |found| found,
                .refused => |result| return .{ .refused = result },
            };
            const figure = animation.figureOf(l.world, entity.unwrap(scene.Entity), l.source) orelse return .{ .refused = .not_found };
            return .{ .machine = .{ animator.stack(), figure.machine orelse return .{ .refused = .not_found } } };
        }

        pub fn animatorParamGet(entity: Entity, name: Str, out: ?*f32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const l = lent() orelse return .unavailable;
            const wanted = name.bytes() orelse return .invalid_argument;
            const stack, const machine = switch (machineOf(l, entity)) {
                .machine => |found| found,
                .refused => |result| return result,
            };
            dst.* = anim.machine.get(stack, machine.*, anim.clipName(wanted)) orelse return .not_found;
            return .ok;
        }

        pub fn animatorParamSet(entity: Entity, name: Str, value: f32) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const l = lent() orelse return .unavailable;
            const wanted = name.bytes() orelse return .invalid_argument;
            if (l.h.caller() == null) return .refused;
            const stack, const machine = switch (machineOf(l, entity)) {
                .machine => |found| found,
                .refused => |result| return result,
            };
            anim.machine.set(stack, machine.*, anim.clipName(wanted), value) catch |err| return switch (err) {
                error.UnknownParam => .not_found,
                error.InvalidParam => .invalid_argument,
            };
            return .ok;
        }

        pub fn animatorEvents(entity: Entity, out: ?[*]ContentId, capacity: u32, count: ?*u32) callconv(.c) Result {
            const total = count orelse return .invalid_argument;
            if (out == null and capacity != 0) return .invalid_argument;
            const l = lent() orelse return .unavailable;
            const events = l.h.animator_events orelse return .unavailable;
            switch (animatorOf(l, entity)) {
                .animator => {},
                .refused => |result| return result,
            }
            const e = entity.unwrap(scene.Entity);
            var n: u32 = 0;
            for (events.fired()) |fired| {
                if (!fired.entity.eql(e)) continue;
                if (n < capacity) out.?[n] = fired.event;
                n += 1;
            }
            total.* = n;
            return .ok;
        }

        pub fn animatorRootMotion(entity: Entity, out: ?*a.RootMotion) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const l = lent() orelse return .unavailable;
            if (dst.size != @sizeOf(a.RootMotion)) return .invalid_argument;
            switch (animatorOf(l, entity)) {
                .animator => {},
                .refused => |result| return result,
            }
            const motion = animation.motionOf(l.world, entity.unwrap(scene.Entity)) orelse return .not_found;
            dst.* = .{ .translation = @bitCast(motion.translation), .yaw = motion.yaw };
            return .ok;
        }

        // -- instances -----------------------------------------------------------------

        pub fn render3dInstanceCreateEx(self: Mod, model: ContentId, world: ?*const d3.Mat4, out: ?*d3.Instance) callconv(.c) Result {
            const m = world orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_instances orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            const status = public3d.creator(h, self);
            if (status != .ok) return status;
            if (!calls_public3d.affine(m.*) or model.isNone()) return .invalid_argument;
            if (!h.hasRoom(self, .instances, 1)) return .limit;
            dst.* = .wrap(set.createPosed(content, self.bits, model, @bitCast(m.*)) catch |err| return calls_public3d.failure(err));
            return .ok;
        }

        const Mine = struct { h: *H, set: *render3d.Instances, handle: render3d.InstanceHandle };
        const Owned = union(enum) { mine: Mine, refused: Result };

        fn mine(instance: d3.Instance) Owned {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const set = h.render3d_instances orelse return .{ .refused = .unavailable };
            const handle = instance.unwrap(render3d.InstanceHandle);
            const status = public3d.owner(h, set.instanceOwner(handle));
            return if (status == .ok) .{ .mine = .{ .h = h, .set = set, .handle = handle } } else .{ .refused = status };
        }

        pub fn render3dInstanceFollow(self: Mod, instance: d3.Instance, entity: Entity) callconv(.c) Result {
            const l = lent() orelse return .unavailable;
            const content = l.h.render3d_content orelse return .unavailable;
            const status = public3d.creator(l.h, self);
            if (status != .ok) return status;
            const m = switch (mine(instance)) {
                .mine => |found| found,
                .refused => |result| return result,
            };
            const gpa = l.h.rigs.?.gpa;
            if (entity.isNone()) {
                l.h.animation.stop(gpa, m.set, m.handle);
                return .ok;
            }
            switch (animatorOf(l, entity)) {
                .animator => {},
                .refused => |result| return result,
            }
            const e = entity.unwrap(scene.Entity);
            if (!m.set.takesPose(content, m.handle)) return .unsupported;
            // Another skeleton's pose is nonsense on this one. Either may be waiting for content.
            if (animation.figureOf(l.world, e, l.source)) |figure| if (m.set.jointCount(content, m.handle)) |joints| {
                if (joints != figure.jointCount()) return .invalid_argument;
            };
            if (l.h.animation.followOf(m.handle) == null and !l.h.hasRoom(self, .animated_instances, 1)) return .limit;
            l.h.animation.start(gpa, m.set, m.handle, self, e) catch return .out_of_memory;
            return .ok;
        }

        const Followed = union(enum) { follow: struct { Mine, *Follow, *const anim.Rig, Lent }, refused: Result };

        fn followed(instance: d3.Instance) Followed {
            const l = lent() orelse return .{ .refused = .unavailable };
            const m = switch (mine(instance)) {
                .mine => |found| found,
                .refused => |result| return .{ .refused = result },
            };
            const follow = l.h.animation.followOf(m.handle) orelse return .{ .refused = .not_found };
            const figure = animation.figureOf(l.world, follow.entity, l.source) orelse return .{ .refused = .not_found };
            return .{ .follow = .{ m, follow, figure.rig, l } };
        }

        pub fn render3dInstanceFootProbes(instance: d3.Instance, out: ?[*]a.Probe, capacity: u32, count: ?*u32) callconv(.c) Result {
            const total = count orelse return .invalid_argument;
            if (out == null and capacity != 0) return .invalid_argument;
            const m, const follow, const rig, const l = switch (followed(instance)) {
                .follow => |found| found,
                .refused => |result| return result,
            };
            const figure = animation.figureOf(l.world, follow.entity, l.source).?;
            var scratch: [3 * anim.max_joints]core.math.Transform = undefined;
            var posed: [anim.max_joints]core.math.Transform = undefined;
            const pose = figure.evaluate(&scratch, &posed).?;
            var rays: [anim.max_legs]anim.Probe = undefined;
            const probes = anim.Feet.probes(rig.*, pose, Follow.place(l.world, follow.entity, m.set.worldOf(m.handle).?), &rays);
            for (probes[0..@min(probes.len, capacity)], 0..) |probe, i| out.?[i] = .{
                .origin = @bitCast(probe.origin),
                .direction = @bitCast(probe.direction),
                .distance = probe.distance,
            };
            total.* = @intCast(probes.len);
            return .ok;
        }

        pub fn render3dInstanceFeet(instance: d3.Instance, grounds: ?[*]const a.Ground, count: u32, hold: Bool) callconv(.c) Result {
            if (grounds == null and count != 0) return .invalid_argument;
            _, const follow, const rig, _ = switch (followed(instance)) {
                .follow => |found| found,
                .refused => |result| return result,
            };
            if (count != 0 and count != rig.legs.len) return .invalid_argument;
            var given: [anim.max_legs]anim.Ground = undefined;
            for (given[0..count], 0..) |*into, i| {
                const from = grounds.?[i];
                if (!std.mem.allEqual(u8, &from.reserved, 0)) return .invalid_argument;
                into.* = .{};
                if (!types.boolIn(from.hit)) continue;
                const normal = vec(from.normal);
                const length = normal.length();
                if (!vec(from.point).isFinite() or !std.math.isFinite(length) or !(length > 1e-6)) return .invalid_argument;
                into.* = .{ .hit = true, .point = vec(from.point), .normal = normal };
            }
            follow.setGrounds(given[0..count], types.boolIn(hold));
            return .ok;
        }

        pub fn render3dInstanceAim(instance: d3.Instance, chain: Str, point: ?*const d3.Vec3) callconv(.c) Result {
            const wanted = chain.bytes() orelse return .invalid_argument;
            if (point) |p| if (!vec(p.*).isFinite()) return .invalid_argument;
            _, const follow, const rig, _ = switch (followed(instance)) {
                .follow => |found| found,
                .refused => |result| return result,
            };
            const name = anim.clipName(wanted);
            for (rig.aims) |entry| {
                if (entry.name != name) continue;
                follow.setAim(rig, name, if (point) |p| vec(p.*) else null);
                return .ok;
            }
            return .not_found;
        }
    };
}
