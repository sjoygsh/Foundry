//! Plays the belfry from a list of steps, as a player's hands do: it reads the game and answers with an
//! `Intent`, and never writes state or names a phase change (`second3d.md` §14.2).
//!
//! The steps and their waypoints are data, in `testdata/`. A step that cannot be done in its time fails
//! by name, with which step it was, so a level that changes says where the route broke.
const std = @import("std");
const core = @import("core");
const state = @import("state.zig");
const game_mod = @import("game.zig");
const Intent = @import("intent.zig").Intent;

const Vec3 = core.math.Vec3;
const Vec2 = core.math.Vec2;
const Game = game_mod.Game;

/// A point as a script writes it.
pub const Point = [3]f32;

/// One of a lift's stops, counted from its lowest.
pub const Stop = struct { id: []const u8, stop: u32 };

pub const Near = struct { id: []const u8, metres: f32 };

pub const Condition = union(enum) {
    /// The lift standing still at a stop.
    lift_at: Stop,
    water_above: f32,
    grounded,
    /// The sexton within, or no nearer than, so many metres of the keeper.
    sexton_near: Near,
    sexton_far: Near,
    /// Neither chasing nor searching.
    sexton_calm: []const u8,
    /// Walking its round toward this waypoint, so facing it: when to go past behind.
    sexton_to: struct { id: []const u8, waypoint: u32 },
};

pub const Step = union(enum) {
    /// A menu's choice.
    action: @import("intent.zig").Action,
    /// The game reaches this phase. Another ending in its place fails.
    expect: state.Phase,
    /// Straight there, on the flat. Stops within `within`.
    walk: struct { to: Point, within: f32 = 0.15, run: bool = false },
    /// One jump toward `to`, steering in the air, until the feet are down or in the hands of a ledge.
    jump: struct { to: Point, run: bool = false },
    /// Turns the look to a point and does nothing else.
    face: Point,
    /// One press.
    use,
    drop,
    /// Presses until this weight is in hand.
    take: []const u8,
    /// Presses until the hands are empty, and the weight lies.
    put_down,
    /// Presses until what is carried is on the hoist.
    fit,
    /// Presses until this lift goes to a stop: from its platform, one on at a press.
    send_lift: Stop,
    /// Takes the ladder in reach and climbs to a height of the feet, or off its end.
    climb: struct { to: f32 },
    /// From a hang: up over the edge, until standing.
    pull_up,
    /// From a hang: along the edge toward a point.
    shimmy: struct { to: Point, within: f32 = 0.15 },
    /// Into the block and on, until it is within of a point.
    push: struct { id: []const u8, to: Point, within: f32 = 0.1 },
    /// Presses until hauling.
    ring,
    ticks: u32,
    until: Condition,
};

pub const Script = struct {
    steps: []const Step,
    /// Ticks one step may take, but for `until` and `expect`, which wait on the world.
    step_limit: u32 = 60 * 20,
    tick_limit: u32 = 60 * 60 * 10,
};

pub const Failure = enum { wrong_ending, timed_out, stuck, unknown_id, interrupted };

pub const Driver = struct {
    script: *const Script,
    at: usize = 0,
    ticks: u32 = 0,
    /// Ticks in the present step.
    spent: u32 = 0,
    done: bool = false,
    failure: ?Failure = null,

    pub fn init(script: *const Script) Driver {
        return .{ .script = script };
    }

    pub fn succeeded(self: *const Driver) bool {
        return self.done and self.failure == null;
    }

    fn fail(self: *Driver, why: Failure) Intent {
        self.failure = why;
        self.done = true;
        return .{};
    }

    /// The input for the next tick. Called once before each, until `done`.
    pub fn next(self: *Driver, game: *Game) Intent {
        if (self.done) return .{};
        self.ticks += 1;
        if (self.ticks > self.script.tick_limit) return self.fail(.timed_out);
        const things = game.things();
        const keeper = things.keeper orelse return self.fail(.unknown_id);
        const phase = game.phase();
        // A step that is already done costs no tick, so the loop goes on to one that acts.
        while (self.at < self.script.steps.len) {
            const step = self.script.steps[self.at];
            const result: Did = switch (step) {
                .action => |a| if (self.spent == 0) Did{ .act = .{ .action = a } } else .done,
                .expect => |wanted| if (phase == wanted) .done else if (game.ended()) return self.fail(.wrong_ending) else Did{ .act = .{} },
                else => blk: {
                    if (phase == .paused or phase == .title) return self.fail(.interrupted);
                    if (phase != .playing) return self.fail(.wrong_ending);
                    break :blk self.act(game, &things, keeper, step) orelse return self.fail(.unknown_id);
                },
            };
            switch (result) {
                .done => {
                    self.at += 1;
                    self.spent = 0;
                },
                .act => |intent| {
                    self.spent += 1;
                    if (self.spent > self.script.step_limit and step != .until and step != .expect) return self.fail(.stuck);
                    return intent;
                },
            }
        }
        self.done = true;
        return .{};
    }

    const Did = union(enum) { done, act: Intent };

    /// Null when the step names something that is not there.
    fn act(self: *Driver, game: *Game, things: *const game_mod.Things, keeper: *const state.Keeper, step: Step) ?Did {
        const mode = std.enums.fromInt(state.Mode, keeper.mode) orelse return null;
        // Every other tick, so that a press is an edge however the host reads it.
        const press = self.spent % 2 == 0;
        switch (step) {
            .action, .expect => unreachable,
            .walk => |w| {
                if (flatTo(keeper.feet, w.to) <= w.within) return .done;
                return .{ .act = toward(keeper, point(w.to), w.run) };
            },
            .jump => |j| {
                if (self.spent > 2 and (keeper.grounded or mode == .hang)) return .done;
                var intent = toward(keeper, point(j.to), j.run);
                intent.jump = self.spent == 0;
                return .{ .act = intent };
            },
            .face => |to| {
                if (self.spent != 0) return .done;
                var intent = toward(keeper, point(to), false);
                intent.move = .zero;
                return .{ .act = intent };
            },
            .use => return if (self.spent == 0) .{ .act = .{ .use = true } } else .done,
            .drop => return if (self.spent == 0) .{ .act = .{ .drop = true } } else .done,
            .take => |name| {
                const slot = slotOf(game.records.weights.slice(), name) orelse return null;
                if (things.carried(keeper) == slot) return .done;
                return .{ .act = .{ .use = press } };
            },
            .put_down => return if (keeper.carrying == 0) .done else .{ .act = .{ .drop = press } },
            .fit => return if (keeper.carrying == 0) .done else .{ .act = .{ .use = press and game.offer() == .fit } },
            .send_lift => |s| {
                const slot = slotOf(game.records.lifts.slice(), s.id) orelse return null;
                const lift = things.lifts[slot] orelse return null;
                if (lift.target == s.stop) return .done;
                return .{ .act = .{ .use = press and game.offer() == .send_lift } };
            },
            .climb => |c| {
                if (mode != .ladder) {
                    if (self.spent != 0 and keeper.grounded and @abs(keeper.feet.y - c.to) < 0.5) return .done;
                    // Over the top by itself, and not back onto it.
                    return .{ .act = .{ .use = press and keeper.grounded and mode == .free } };
                }
                if (@abs(keeper.feet.y - c.to) < 0.05) return .done;
                return .{ .act = .{ .move = .init(0, if (c.to > keeper.feet.y) 1 else -1) } };
            },
            .pull_up => {
                if (mode == .free and keeper.grounded) return .done;
                return .{ .act = .{ .move = .init(0, 1), .jump = press and mode == .hang } };
            },
            .shimmy => |s| {
                if (flatTo(keeper.feet, s.to) <= s.within) return .done;
                // Along the edge, as the one hanging sees it: facing the wall.
                const away = point(s.to).sub(keeper.feet);
                const right = Vec3.init(-keeper.hold_normal.x, 0, -keeper.hold_normal.z).cross(.init(0, 1, 0));
                return .{ .act = .{ .move = .init(if (away.dot(right) > 0) 1 else -1, 0) } };
            },
            .push => |p| {
                const slot = slotOf(game.records.blocks.slice(), p.id) orelse return null;
                const block = things.blocks[slot] orelse return null;
                if (flatTo(block.position, p.to) <= p.within) return .done;
                var intent = toward(keeper, block.position, false);
                // From behind it, whichever way that is.
                const way = point(p.to).sub(block.position);
                intent.move = toward(keeper, keeper.feet.add(.init(way.x, 0, way.z)), false).move;
                intent.use = self.spent == 0 and mode != .push;
                return .{ .act = intent };
            },
            .ring => return if (mode == .ring) .done else .{ .act = .{ .use = press and game.offer() == .ring } },
            .ticks => |n| return if (self.spent >= n) .done else .{ .act = .{} },
            .until => |c| return if (met(game, things, keeper, c) orelse return null) .done else .{ .act = .{} },
        }
    }
};

fn met(game: *Game, things: *const game_mod.Things, keeper: *const state.Keeper, c: Condition) ?bool {
    switch (c) {
        .lift_at => |s| {
            const slot = slotOf(game.records.lifts.slice(), s.id) orelse return null;
            const stops = game.records.lifts.items[slot].stops.slice();
            if (s.stop >= stops.len) return null;
            const lift = things.lifts[slot] orelse return null;
            return lift.speed == 0 and lift.height == stops[s.stop];
        },
        .water_above => |y| return (things.rules orelse return null).water > y,
        .grounded => return keeper.grounded,
        .sexton_near, .sexton_far => |s| {
            const slot = slotOf(game.records.sextons.slice(), s.id) orelse return null;
            const sexton = things.sextons[slot] orelse return null;
            const near = sexton.feet.sub(keeper.feet).length() < s.metres;
            return near == (c == .sexton_near);
        },
        .sexton_to => |s| {
            const slot = slotOf(game.records.sextons.slice(), s.id) orelse return null;
            const sexton = things.sextons[slot] orelse return null;
            return sexton.mode == @intFromEnum(state.SextonMode.walking) and sexton.waypoint == s.waypoint;
        },
        .sexton_calm => |name| {
            const slot = slotOf(game.records.sextons.slice(), name) orelse return null;
            const sexton = things.sextons[slot] orelse return null;
            return sexton.mode == @intFromEnum(state.SextonMode.waiting) or sexton.mode == @intFromEnum(state.SextonMode.walking);
        },
    }
}

fn slotOf(items: anytype, name: []const u8) ?u32 {
    const id = core.ContentId.fromString(name);
    for (items, 0..) |*item, i| if (item.id.eql(id)) return @intCast(i);
    return null;
}

fn point(p: Point) Vec3 {
    return .init(p[0], p[1], p[2]);
}

fn flatTo(from: Vec3, to: Point) f32 {
    const x = to[0] - from.x;
    const z = to[2] - from.z;
    return @sqrt(x * x + z * z);
}

/// The look turned onto `target`, and the stick straight ahead: how a person walks to what they see.
/// On ground whose up is not the world's, the stick is still ahead of the look, which is the body's to
/// lay along it.
fn toward(keeper: *const state.Keeper, target: Vec3, run: bool) Intent {
    const way = Vec3.init(target.x - keeper.feet.x, 0, target.z - keeper.feet.z);
    const distance = way.length();
    if (distance < 1e-4) return .{};
    return .{
        .look_yaw = game_mod.wrap(game_mod.yawOf(way) - keeper.look_yaw),
        // The last few centimetres are taken slowly, so that a small `within` is not walked past.
        .move = Vec2.init(0, @min(1, 0.2 + distance * 2)),
        .run = run,
    };
}
