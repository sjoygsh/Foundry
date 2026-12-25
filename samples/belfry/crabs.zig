//! The yard's crabs. They have no bodies: the crowd keeps them on the mesh, and that is where they
//! are. Every choice comes from the world's own generator, in slot order.
const std = @import("std");
const core = @import("core");
const nav = @import("nav");
const state = @import("state.zig");
const records = @import("game_records.zig");
const tide = @import("tide.zig");
const game_mod = @import("game.zig");

const Vec3 = core.math.Vec3;
const Game = game_mod.Game;
const Things = game_mod.Things;

pub const Mode = enum(u32) { waiting = 0, wandering = 1, scattering = 2 };

pub const Scuttler = struct { agent: nav.AgentHandle = .none, target: ?Vec3 = null };

/// The stream of `core.rng` every crab draws from. Changing it changes every game.
const stream: u64 = 0x63726162;

pub fn seed(from: u64) u64 {
    return core.rng.Pcg32.init(from, stream).state;
}

/// A crab is a small thing beside a sexton, and the size only keeps two apart.
pub fn agentParams(record: *const records.Crab) nav.AgentParams {
    return .{ .radius = 0.12, .height = 0.2, .speed = record.speed, .acceleration = 20, .arrival_radius = 0.1 };
}

/// How long it takes to cross its patch, which is how long it rests at most, and twice which is how
/// long it tries for a place it cannot reach.
fn crossing(record: *const records.Crab, dt: f32) u32 {
    return @intCast(@max(1, @min(100_000, tide.ticksOf(record.roam / record.speed, dt))));
}

pub fn think(game: *Game, things: *const Things, dt: f32) void {
    const rules = things.rules orelse return;
    const crowd = &(game.crowd orelse return);
    var random: core.rng.Pcg32 = .{ .state = rules.random, .inc = stream << 1 | 1 };
    defer rules.random = random.state;
    for (game.records.crabs.slice(), 0..) |*record, slot| {
        const crab = things.crabs[slot] orelse continue;
        const it = &game.scuttlers[slot];
        crab.mode_ticks +|= 1;
        const view = crowd.agent(it.agent);
        const patience = 2 * crossing(record, dt);
        const done = (if (view) |v| it.target != null and (v.state == .arrived or v.state == .blocked) else true) or crab.mode_ticks > patience;
        var mode = std.enums.fromInt(Mode, crab.mode) orelse .waiting;
        if (nearest(things, crab.feet, record.scare_distance)) |scare| {
            if (mode != .scattering or done) {
                if (mode != .scattering) game.events.add(.{ .kind = .crab_scatter, .position = crab.feet, .slot = @intCast(slot) });
                mode = .scattering;
                crab.mode_ticks = 0;
                // The far side of its patch from whoever it is.
                const away = Vec3.init(crab.feet.x - scare.x, 0, crab.feet.z - scare.z);
                const length = away.length();
                const way: Vec3 = if (length > 1e-3) away.scale(1 / length) else .init(1, 0, 0);
                crab.goal = record.position.add(way.scale(record.roam));
            }
        } else switch (mode) {
            .waiting => if (crab.mode_ticks > random.below(crossing(record, dt)) + crossing(record, dt) / 4) {
                mode = .wandering;
                crab.mode_ticks = 0;
                const sc = core.math.trig.sinCosTurns(random.float01());
                const far = record.roam * @sqrt(random.float01());
                crab.goal = record.position.add(.init(@as(f32, @floatCast(sc[1])) * far, 0, @as(f32, @floatCast(sc[0])) * far));
            },
            .wandering, .scattering => if (done) {
                mode = .waiting;
                crab.mode_ticks = 0;
            },
        }
        crab.mode = @intFromEnum(mode);
        _ = crowd.setSpeed(it.agent, if (mode == .scattering) record.scatter_speed else record.speed);
        game_mod.sendTo(crowd, it.agent, &it.target, if (mode == .waiting) null else crab.goal);
    }
}

/// Whoever is nearest within `reach`, the keeper or a sexton, and on the same floor.
fn nearest(things: *const Things, feet: Vec3, reach: f32) ?Vec3 {
    var best: ?Vec3 = null;
    var distance = reach;
    if (things.keeper) |k| consider(k.feet, feet, &best, &distance);
    for (things.sextons) |s| if (s) |sexton| consider(sexton.feet, feet, &best, &distance);
    return best;
}

fn consider(who: Vec3, feet: Vec3, best: *?Vec3, distance: *f32) void {
    const away = who.sub(feet).length();
    if (away < distance.*) {
        distance.* = away;
        best.* = who;
    }
}

pub fn move(game: *Game, things: *const Things, dt: f32) void {
    const crowd = &(game.crowd orelse return);
    const turn = game.records.rules.?.turn_rate * dt;
    for (0..game.records.crabs.len) |slot| {
        const crab = things.crabs[slot] orelse continue;
        const view = crowd.agent(game.scuttlers[slot].agent) orelse continue;
        crab.feet = view.position;
        crab.velocity = view.velocity;
        // Sideways, as crabs go: the shell faces across the way it runs.
        if (view.velocity.lengthSquared() > 1e-4) crab.yaw = game_mod.turnToward(crab.yaw, game_mod.wrap(game_mod.yawOf(view.velocity) + std.math.pi / 2.0), turn);
    }
}
