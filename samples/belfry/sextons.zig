//! The sextons: agents on the navigation mesh, with bodies of their own (`agents.md` §11.2). The crowd
//! says where to go and the controller goes, except across a link.
//!
//! **What they remember is in their component.** The agent, its path and what it was last told are
//! rebuilt from it, so a save holds no path.
const std = @import("std");
const core = @import("core");
const nav = @import("nav");
const physics = @import("physics3d");
const state = @import("state.zig");
const records = @import("game_records.zig");
const tide = @import("tide.zig");
const game_mod = @import("game.zig");

const Vec3 = core.math.Vec3;
const Game = game_mod.Game;
const Things = game_mod.Things;

/// The longest single move a sexton's controller is asked for, metres.
pub const max_move: f32 = 1;
/// Eyes, as a share of the height.
const eye_share: f32 = 0.92;
/// A footstep, as a share of the height.
const stride_share: f32 = 0.42;

/// What a sexton has that is not saved.
pub const Walker = struct {
    character: physics.CharacterHandle = .none,
    agent: nav.AgentHandle = .none,
    /// What the agent was last told, so that it is told again only on a change.
    target: ?Vec3 = null,
};

pub fn agentParams(record: *const records.Sexton) nav.AgentParams {
    return .{ .radius = record.radius, .height = record.height, .speed = record.speed, .acceleration = 8, .arrival_radius = 0.1 };
}

pub fn eye(record: *const records.Sexton, sexton: *const state.Sexton) Vec3 {
    return sexton.feet.add(.init(0, record.height * eye_share, 0));
}

fn modeOf(sexton: *const state.Sexton) state.SextonMode {
    return std.enums.fromInt(state.SextonMode, sexton.mode) orelse .waiting;
}

fn setMode(sexton: *state.Sexton, mode: state.SextonMode) void {
    sexton.mode = @intFromEnum(mode);
    sexton.mode_ticks = 0;
}

/// Whether it sees the keeper: near enough, inside the angle on the level, and nothing in the way of
/// either their head or their middle.
fn sees(game: *Game, record: *const records.Sexton, sexton: *const state.Sexton, keeper: *const state.Keeper) bool {
    const rules = &game.records.rules.?;
    const from = eye(record, sexton);
    const head = keeper.feet.add(keeper.up.scale(rules.height * eye_share));
    const to = head.sub(from);
    if (!(to.length() <= record.sight_range)) return false;
    const flat = @sqrt(to.x * to.x + to.z * to.z);
    const facing = game_mod.direction(sexton.yaw);
    if (flat > 1e-3 and (to.x * facing.x + to.z * facing.z) / flat < record.sight_cosine) return false;
    return game.clear(from, head) or game.clear(from, keeper.feet.add(keeper.up.scale(rules.height / 2)));
}

/// Before the crowd's step: what each is doing, and so where its agent goes.
pub fn think(game: *Game, things: *const Things, dt: f32) void {
    const keeper = things.keeper orelse return;
    const crowd = &(game.crowd orelse return);
    for (game.records.sextons.slice(), 0..) |*record, slot| {
        const sexton = things.sextons[slot] orelse continue;
        const walker = &game.walkers[slot];
        const pause: u32 = @intCast(tide.ticksOf(record.pause, dt));
        const notice: u32 = @intCast(tide.ticksOf(record.notice_seconds, dt));
        const lose: u32 = @intCast(tide.ticksOf(record.lose_seconds, dt));
        // Never past the list, whatever a mod or an older record says.
        sexton.waypoint %= @intCast(record.waypoints.len);
        const view = crowd.agent(walker.agent);
        const done = if (view) |v| walker.target != null and (v.state == .arrived or v.state == .blocked) else false;
        sexton.mode_ticks +|= 1;
        const in_sight = sees(game, record, sexton, keeper);
        // One on its round takes a moment to be sure, and forgets a glimpse as fast. One that is after
        // the keeper already does not.
        const sure = switch (modeOf(sexton)) {
            .chasing, .searching => true,
            .waiting, .walking => sexton.noticed_ticks >= notice,
        };
        sexton.noticed_ticks = if (in_sight) sexton.noticed_ticks +| 1 else sexton.noticed_ticks -| 1;
        if (in_sight and sure) {
            sexton.noticed_ticks = 0;
            if (modeOf(sexton) != .chasing) {
                setMode(sexton, .chasing);
                game.events.add(.{ .kind = .sexton_sees, .position = eye(record, sexton), .slot = @intCast(slot) });
            }
            sexton.seen_at = keeper.feet;
            sexton.unseen_ticks = 0;
        } else switch (modeOf(sexton)) {
            .waiting => if (sexton.mode_ticks > pause) setMode(sexton, .walking),
            .walking => if (done) {
                sexton.waypoint = @intCast((sexton.waypoint + 1) % record.waypoints.len);
                setMode(sexton, .waiting);
            },
            .chasing => {
                sexton.unseen_ticks +|= 1;
                if (sexton.unseen_ticks >= lose) {
                    setMode(sexton, .searching);
                    game.events.add(.{ .kind = .sexton_loses, .position = eye(record, sexton), .slot = @intCast(slot) });
                }
            },
            // Where they were last seen, then as long a look as a pause, then the round again. The
            // time counts from getting there.
            .searching => if (!done) {
                sexton.mode_ticks = 0;
            } else if (sexton.mode_ticks > pause) setMode(sexton, .walking),
        }
        const mode = modeOf(sexton);
        _ = crowd.setSpeed(walker.agent, if (mode == .chasing) record.chase_speed else record.speed);
        game_mod.sendTo(crowd, walker.agent, &walker.target, switch (mode) {
            .waiting => null,
            .walking => record.waypoints.items[sexton.waypoint],
            .chasing, .searching => sexton.seen_at,
        });
    }
}

/// After the crowd's step: each body goes where its agent wished, and the agent is told where it got.
pub fn move(game: *Game, things: *const Things, dt: f32) !void {
    const rules = &game.records.rules.?;
    for (game.records.sextons.slice(), 0..) |*record, slot| {
        const sexton = things.sextons[slot] orelse continue;
        const walker = &game.walkers[slot];
        if (walker.character.isNone()) continue;
        const before = sexton.feet;
        const wish = if (game.crowd) |*c| c.wish(walker.agent) else null;
        var wade = false;
        if (wish) |w| if (w.on_link) {
            // On a curve a controller would refuse: the body goes where the crossing says.
            const to = before.add(w.displacement);
            _ = game.collision.setCharacterFeet(game.gpa, walker.character, to) catch continue;
            sexton.feet = to;
            sexton.velocity = w.displacement.scale(1 / dt);
            wade = true;
        };
        if (!wade) {
            const flat: Vec3 = if (wish) |w| .init(w.displacement.x, 0, w.displacement.z) else .zero;
            const fall = if (std.math.isFinite(sexton.velocity.y)) sexton.velocity.y - rules.gravity * dt else 0;
            // Clamped so that one move stays inside the controller's bound.
            const limit = @sqrt(@max(0, max_move * max_move - flat.lengthSquared())) * 0.999;
            const result = (game.collision.moveCharacter(game.gpa, walker.character, flat.add(.init(0, @max(fall * dt, -limit), 0)), &.{}) catch continue) orelse continue;
            sexton.feet = result.feet;
            const moved = result.feet.sub(before).scale(1 / dt);
            sexton.velocity = .init(moved.x, if (result.grounded) 0 else @max(fall, -limit / dt), moved.z);
            if (game.crowd) |*c| c.place(walker.agent, sexton.feet);
        }
        const went = Vec3.init(sexton.feet.x - before.x, 0, sexton.feet.z - before.z);
        const length = went.length();
        if (modeOf(sexton) == .chasing or length > 0.1 * record.speed * dt) {
            // In a chase it faces who it chases, even when it can go no nearer.
            const at = if (modeOf(sexton) == .chasing) sexton.seen_at.sub(sexton.feet) else went;
            if (at.x * at.x + at.z * at.z > 1e-6) sexton.yaw = game_mod.turnToward(sexton.yaw, game_mod.yawOf(at), rules.turn_rate * dt);
        }
        sexton.stride += length;
        const stride = record.height * stride_share;
        if (!(sexton.stride < stride)) {
            sexton.stride = 0;
            game.events.add(.{ .kind = .sexton_step, .position = sexton.feet, .surface = game.surfaceUnder(walker.character), .slot = @intCast(slot) });
        }
    }
}

/// The first sexton with a hand on the keeper, if any has.
pub fn caughtBy(game: *Game, things: *const Things) ?u32 {
    const keeper = things.keeper orelse return null;
    const rules = &game.records.rules.?;
    const middle = keeper.feet.add(keeper.up.scale(rules.height / 2));
    for (game.records.sextons.slice(), 0..) |*record, slot| {
        const sexton = things.sextons[slot] orelse continue;
        if (!(sexton.feet.sub(keeper.feet).length() < record.catch_distance)) continue;
        // Not through a wall or a floor.
        if (game.clear(sexton.feet.add(.init(0, record.height / 2, 0)), middle)) return @intCast(slot);
    }
    return null;
}
