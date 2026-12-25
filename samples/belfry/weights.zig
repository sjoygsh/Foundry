//! The weights, and what a press of `use` does. A weight has no body: it is where it lies, and the
//! room for one is asked of the collision world when it is put down.
const std = @import("std");
const core = @import("core");
const physics = @import("physics3d");
const state = @import("state.zig");
const records = @import("game_records.zig");
const lift_mod = @import("lift.zig");
const game_mod = @import("game.zig");

const Vec3 = core.math.Vec3;
const Game = game_mod.Game;
const Things = game_mod.Things;

/// What a press of `use` would do now: the prompt on the screen, and what the tick does.
pub const Offer = union(enum) {
    /// Nothing of the game's. The body may still have a ladder.
    none,
    pick_up: u32,
    put_down,
    fit: u32,
    /// To the stop: a lever's own floor, or for a rider one stop on.
    send_lift: struct { slot: u32, stop: u32 },
    /// The rope, with every weight fitted: the body's to haul.
    ring,
};

/// How short of a thing a ray may stop and still have reached it, since a lever is on a wall.
const near_enough: f32 = 0.35;

fn chest(game: *const Game, keeper: *const state.Keeper) Vec3 {
    return keeper.feet.add(keeper.up.scale(game.records.rules.?.height * 0.6));
}

/// How far `point` is from the keeper's body, or null with something solid between.
fn distanceTo(game: *Game, keeper: *const state.Keeper, point: Vec3) ?f32 {
    const rules = &game.records.rules.?;
    const along = std.math.clamp(point.sub(keeper.feet).dot(keeper.up), 0, rules.height);
    const distance = point.sub(keeper.feet.add(keeper.up.scale(along))).length();
    if (!(distance <= rules.reach)) return null;
    const from = chest(game, keeper);
    const to = point.sub(from);
    const length = to.length();
    if (length > near_enough) {
        const hit = game.collision.raycast(from, to.scale(1 / length), length, .{ .mask = game_mod.level_layer, .ignore = game.keeperBody() }) catch return null;
        if (hit) |h| if (h.distance < length - near_enough) return null;
    }
    return distance;
}

/// With a weight in hand: fit it, else send the lift, else put it down. With empty hands: the
/// nearest weight or lever, else the rope, else the platform underfoot. A weight lying on the
/// platform is nearer than the platform, so a lift is sent from beside its weight by a lever, or by
/// whoever still carries it.
pub fn offer(game: *Game, things: *const Things) Offer {
    const keeper = things.keeper orelse return .none;
    if (game.records.rules == null or keeper.mode != @intFromEnum(state.Mode.free)) return .none;
    if (!keeper.feet.isFinite() or !keeper.up.isFinite()) return .none;
    const carrying = things.carried(keeper);
    if (carrying) |slot| if (game.records.hoist) |*h| {
        // The hoist hangs overhead, so it is reached from under it.
        const flat = Vec3.init(h.position.x - keeper.feet.x, 0, h.position.z - keeper.feet.z).length();
        const up = h.position.y - keeper.feet.y;
        const rules = &game.records.rules.?;
        if (flat <= rules.reach and up >= -rules.step_height and up <= rules.height + rules.reach) return .{ .fit = slot };
    };
    var best: Offer = .none;
    var nearest: f32 = std.math.inf(f32);
    if (carrying == null) for (things.weights[0..game.records.weights.len], game.records.weights.slice(), 0..) |w, *record, slot| if (w) |weight| {
        if (weight.place != @intFromEnum(state.Place.lying) or !weight.feet.isFinite()) continue;
        const distance = distanceTo(game, keeper, weight.feet.add(.init(0, record.height / 2, 0))) orelse continue;
        if (distance < nearest) {
            nearest = distance;
            best = .{ .pick_up = @intCast(slot) };
        }
    };
    for (game.records.lifts.slice(), 0..) |*record, slot| {
        const lift = things.lifts[slot] orelse continue;
        // A rider sends it on, wherever the levers are.
        if (rides(game, keeper, record, lift)) continue;
        for (record.levers.slice()) |lever| {
            const stop = lift_mod.stopNear(record, lever);
            // It is there, or on its way.
            if (stop == lift.target) continue;
            const distance = distanceTo(game, keeper, lever) orelse continue;
            if (distance < nearest) {
                nearest = distance;
                best = .{ .send_lift = .{ .slot = @intCast(slot), .stop = stop } };
            }
        }
    }
    if (best != .none) return best;
    if (game.allFitted(things)) if (game.records.hoist) |*h| if (distanceTo(game, keeper, h.rope) != null) return .ring;
    for (game.records.lifts.slice(), 0..) |*record, slot| if (things.lifts[slot]) |lift| {
        if (record.stops.len > 1 and rides(game, keeper, record, lift)) return .{ .send_lift = .{ .slot = @intCast(slot), .stop = lift_mod.stopOn(record, lift) } };
    };
    return if (carrying != null) .put_down else .none;
}

fn rides(game: *const Game, keeper: *const state.Keeper, record: *const records.Lift, lift: *const state.Lift) bool {
    return keeper.grounded and lift_mod.onFloor(record, lift, keeper.feet, record.half_extents.y + game.records.rules.?.radius);
}

/// Does what was offered. Whether it used up the press.
pub fn use(game: *Game, things: *const Things, what: Offer) bool {
    const keeper = things.keeper orelse return false;
    switch (what) {
        .none, .ring => return false,
        .pick_up => |slot| {
            const weight = things.weights[slot].?;
            game.events.add(.{ .kind = .lift_weight, .position = weight.feet, .slot = slot });
            weight.place = @intFromEnum(state.Place.carried);
            weight.on_lift = false;
            keeper.carrying = slot + 1;
        },
        .put_down => putDown(game, things),
        .fit => |slot| {
            const weight = things.weights[slot].?;
            weight.place = @intFromEnum(state.Place.hoisted);
            weight.on_lift = false;
            weight.feet = game.records.hoist.?.place(slot);
            weight.yaw = 0;
            keeper.carrying = 0;
            game.countFitted(things);
            game.events.add(.{ .kind = .fit_weight, .position = weight.feet, .slot = slot });
        },
        .send_lift => |s| lift_mod.send(things.lifts[s.slot].?, s.stop),
    }
    return true;
}

/// Puts the carried weight on the ground or the lift, in front of the keeper or else beside or behind
/// them. With no room anywhere it stays in hand, and `Game.no_room` says so for this tick.
pub fn putDown(game: *Game, things: *const Things) void {
    const keeper = things.keeper orelse return;
    const slot = things.carried(keeper) orelse return;
    const weight = things.weights[slot].?;
    const at = findRoom(game, things, keeper, slot) orelse {
        game.no_room = true;
        return;
    };
    weight.place = @intFromEnum(state.Place.lying);
    weight.feet = at.feet;
    weight.yaw = keeper.yaw;
    weight.on_lift = at.on_lift;
    keeper.carrying = 0;
    game.events.add(.{ .kind = .put_down, .position = at.feet, .slot = slot });
}

const Room = struct { feet: Vec3, on_lift: bool };

fn findRoom(game: *Game, things: *const Things, keeper: *const state.Keeper, slot: u32) ?Room {
    const rules = &game.records.rules.?;
    const what = &game.records.weights.items[slot];
    const out = rules.radius + what.radius + 0.05;
    // In turns from the way they face: ahead, then to each side, then behind.
    for ([_]f64{ 0, 0.125, -0.125, 0.25, -0.25, 0.5 }) |turn| {
        const sc = core.math.trig.sinCosTurns(@as(f64, keeper.yaw) / (2 * std.math.pi) + turn);
        const way: Vec3 = .init(@floatCast(-sc[0]), 0, @floatCast(-sc[1]));
        if (roomAt(game, things, keeper, slot, keeper.feet.add(way.scale(out)))) |room| return room;
    }
    return null;
}

fn roomAt(game: *Game, things: *const Things, keeper: *const state.Keeper, slot: u32, feet: Vec3) ?Room {
    const rules = &game.records.rules.?;
    const what = &game.records.weights.items[slot];
    const self = game.keeperBody();
    const lift_by = rules.step_height + 0.02;
    const middle = feet.add(.init(0, lift_by + what.height / 2, 0));
    // Not through a wall that is thinner than an arm is long.
    const from = chest(game, keeper);
    const reach = middle.sub(from);
    const length = reach.length();
    if (length < 1e-4) return null;
    if ((game.collision.raycast(from, reach.scale(1 / length), length, .{ .ignore = self }) catch return null) != null) return null;
    const shape: physics.Shape = .{ .box = .{ .half_extents = .init(what.radius, what.height / 2, what.radius) } };
    // Down to a step below the keeper's feet and no farther: not off an edge.
    const down = lift_by + rules.step_height + 0.02;
    const hit = (game.collision.shapeCast(shape, .at(middle), .init(0, -down, 0), .{ .ignore = self }) catch return null) orelse return null;
    if (hit.started_inside or hit.surface_normal.y < @as(f32, @floatCast(core.math.trig.sinCos(rules.max_slope)[1]))) return null;
    var room: Room = .{ .feet = .init(feet.x, middle.y - what.height / 2 - down * hit.fraction, feet.z), .on_lift = false };
    // Its middle needs ground too, or it would balance on an edge.
    const under = (game.collision.raycast(room.feet.add(.init(0, what.height / 2, 0)), .init(0, -1, 0), what.height / 2 + what.radius, .{ .ignore = self }) catch return null) orelse return null;
    if (under.started_inside) return null;
    if (game.liftOf(hit.body)) |n| {
        const lift = things.lifts[n] orelse return null;
        const record = &game.records.lifts.items[n];
        room.feet.y = lift_mod.floorOf(record, lift);
        room.on_lift = true;
        // One that hangs over the edge would be left behind.
        if (!lift_mod.onFloor(record, lift, room.feet, 0.01)) return null;
    } else if ((game.collision.body(hit.body) orelse return null).kind != .static) return null;
    for (things.weights[0..game.records.weights.len], game.records.weights.slice(), 0..) |w, *other, i| if (w) |weight| {
        if (i == slot or weight.place != @intFromEnum(state.Place.lying)) continue;
        const dx = weight.feet.x - room.feet.x;
        const dz = weight.feet.z - room.feet.z;
        const apart = other.radius + what.radius;
        if (dx * dx + dz * dz < apart * apart and weight.feet.y < room.feet.y + what.height and room.feet.y < weight.feet.y + other.height) return null;
    };
    return room;
}

/// A carried weight goes where its keeper does. Where it is in their hands is presentation's.
pub fn follow(things: *const Things) void {
    const keeper = things.keeper orelse return;
    const slot = things.carried(keeper) orelse return;
    const weight = things.weights[slot].?;
    weight.feet = keeper.feet;
    weight.yaw = keeper.yaw;
}
