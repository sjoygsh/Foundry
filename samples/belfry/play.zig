//! A game with its figures and what a frame draws of it, with no engine, window or device
//! (`docs/design/second3d.md` §3.3): the host's path, which its tests can take too.
//!
//! One tick is `tick` and then `pose`. They are two calls so that a host can time each. A save and a
//! load go through `save` and `load` here and nowhere else, since each has to settle the figures as well
//! as the game: a game that saved and one that loaded it are then one run, animators included.
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const scene = @import("scene");
const body_records = @import("body_records.zig");
const camera_mod = @import("camera.zig");
const climb = @import("climb.zig");
const figure_mod = @import("figure.zig");
const game_mod = @import("game.zig");
const hud_mod = @import("hud.zig");
const level_mod = @import("level.zig");
const records = @import("game_records.zig");
const state = @import("state.zig");
const tide_mod = @import("tide.zig");
const world_save = @import("world_save.zig");
const Intent = @import("intent.zig").Intent;
const Place = @import("text.zig").Place;

const Allocator = std.mem.Allocator;
const Vec3 = core.math.Vec3;
const Quat = core.math.Quat;
const Mat4 = core.math.Mat4;
const Game = game_mod.Game;
const Figure = figure_mod.Figure;

/// What a tick left, copied, since the world's own pointers do not last. A frame is drawn between two.
pub const Snapshot = struct {
    keeper: state.Keeper = .{},
    rules: state.Rules = .{},
    weights: [records.max_weights]?state.Weight = @splat(null),
    blocks: [records.max_blocks]?state.Block = @splat(null),
    lifts: [records.max_lifts]?state.Lift = @splat(null),
    sextons: [records.max_sextons]?state.Sexton = @splat(null),
    crabs: [records.max_crabs]?state.Crab = @splat(null),

    fn of(now: *const game_mod.Things) Snapshot {
        var out: Snapshot = .{};
        if (now.keeper) |k| out.keeper = k.*;
        if (now.rules) |r| out.rules = r.*;
        inline for (.{ "weights", "blocks", "lifts", "sextons", "crabs" }) |name| {
            for (@field(now, name), &@field(out, name)) |from, *to| if (from) |c| {
                to.* = c.*;
            };
        }
        return out;
    }
};

/// Metres in a tick past which a thing was put somewhere, and is not drawn on its way there.
const jump_distance = 1.5;
/// How far the keeper's head turns to follow a sexton, metres.
const look_distance = 7;

/// Stays where it is once made, as its game does.
pub const Play = struct {
    game: Game,
    rigs: *asset.Rigs,
    keeper: Figure = .{ .parts = .keeper },
    sextons: [records.max_sextons]Figure = undefined,
    sexton_count: usize = 0,
    before: Snapshot = .{},
    after: Snapshot = .{},
    rebuilds: u32 = 0,
    arrivals: u32 = 0,
    /// Moves when the keeper is somewhere else at once: a new game, a load. The camera cuts.
    cuts: u32 = 0,
    /// What every animator in the world played in the last tick, for mods: the belfry's own steps are the
    /// rules' to say. Of one tick that plays more than fit, the rest are counted and lost.
    fired: scene.animation.Events = .{ .buffer = &.{} },
    fired_room: [64]scene.animation.Fired = undefined,

    /// `game.meshes` and the mods' components come next, and then `refresh`.
    pub fn init(self: *Play, gpa: Allocator, schemas: *data.Registry, rigs: *asset.Rigs) !void {
        self.* = .{ .game = try .init(gpa, schemas), .rigs = rigs };
        self.fired.buffer = &self.fired_room;
    }

    pub fn deinit(self: *Play, assets: ?*asset.Registry) void {
        self.dropFigures();
        self.game.deinit(assets);
        self.* = undefined;
    }

    fn dropFigures(self: *Play) void {
        self.keeper.deinit(self.rigs);
        for (self.sextons[0..self.sexton_count]) |*f| f.deinit(self.rigs);
        self.sexton_count = 0;
    }

    /// The records, the level and the figures, at the start and wherever content changes. `Rigs.contentChanged`
    /// comes first.
    pub fn refresh(self: *Play, store: *const data.Store, assets: ?*asset.Registry, dt: f32) !void {
        self.dropFigures();
        self.keeper = try .init(self.rigs, .keeper);
        try self.game.refresh(store, assets, dt);
        for (self.game.records.sextons.slice()) |*r| {
            self.sextons[self.sexton_count] = try .init(self.rigs, .{ .model = r.model, .set = r.set, .machine = r.machine });
            self.sexton_count += 1;
        }
        try self.settle();
    }

    // -- a tick --

    pub fn tick(self: *Play, intent: Intent, dt: f32) !void {
        self.before = self.after;
        try self.game.step(intent, dt);
        try self.settle();
    }

    /// The figures, after `tick`. A paused game's stand still, and so are the same in one that loads it.
    pub fn pose(self: *Play, dt: f32) !void {
        self.fired.count = 0;
        if (self.game.phase() == .paused) return;
        const rigs = self.rigs;
        const world = &self.game.world;
        const s = &self.after;
        const entities = self.game.things();
        const about = self.around();
        self.keeper.driveKeeper(world, entities.keeper_entity, rigs, s.keeper, about, dt);
        const caught_by = self.caughtBy();
        for (self.sextons[0..self.sexton_count], 0..) |*f, slot| if (s.sextons[slot]) |sexton| {
            f.driveSexton(world, entities.sexton_entities[slot], rigs, sexton, caught_by == slot, dt);
        };
        _ = try scene.animation.advance(world, scene.animation.rigSource(rigs), dt, .{ .events = &self.fired });
        self.present(dt);
    }

    /// Reads the world and changes nothing in it.
    fn present(self: *Play, dt: f32) void {
        self.keeper.meter = self.game.meter;
        for (self.sextons[0..self.sexton_count]) |*f| f.meter = self.game.meter;
        const s = &self.after;
        const world = &self.game.world;
        // After `advance`, which may have moved what these name.
        const entities = self.game.things();
        const about = self.around();
        self.keeper.presentKeeper(world, entities.keeper_entity, self.rigs, s.keeper, about, dt);
        const head = s.keeper.feet.add(s.keeper.up.scale(1.5));
        for (self.sextons[0..self.sexton_count], 0..) |*f, slot| if (s.sextons[slot]) |sexton| {
            const sees = sexton.mode == @intFromEnum(state.SextonMode.chasing);
            f.presentSexton(world, entities.sexton_entities[slot], self.rigs, sexton, about.ground, if (sees) head else null, dt);
        };
    }

    /// What `rebuilds` and `arrivals` ask of whoever keeps figures.
    fn settle(self: *Play) !void {
        const game = &self.game;
        if (game.rebuilds != self.rebuilds) {
            self.keeper.forget();
            for (self.sextons[0..self.sexton_count]) |*f| f.forget();
        }
        const arrived = game.arrivals != self.arrivals;
        if (arrived) {
            const now = game.things();
            if (now.keeper != null) try self.keeper.attach(&game.world, now.keeper_entity);
            for (self.sextons[0..self.sexton_count], 0..) |*f, slot| if (now.sextons[slot] != null) {
                try f.attach(&game.world, now.sexton_entities[slot]);
            };
            self.keeper.reset();
            for (self.sextons[0..self.sexton_count]) |*f| f.reset();
            self.cuts +%= 1;
        }
        self.rebuilds = game.rebuilds;
        self.arrivals = game.arrivals;
        const now = game.things();
        self.after = .of(&now);
        if (arrived) {
            self.before = self.after;
            // Or a paused load would have nobody in it until the game goes on.
            self.present(0);
        }
    }

    // -- saving --

    /// Between ticks. The bytes go to the end of `out`.
    pub fn save(self: *Play, extras: scene.save.Extras, out: *std.ArrayList(u8)) !void {
        try world_save.take(&self.game, extras, out);
        try self.settle();
    }

    /// Between ticks, with a navigation mesh adopted. After any error but `OutOfMemory` the game is as it was.
    pub fn load(self: *Play, bytes: []const u8, saved: ?*scene.save.Saved, options: world_save.Options) !void {
        _ = try world_save.load(&self.game, bytes, saved, options);
        try self.settle();
    }

    // -- what the figures are told --

    fn around(self: *Play) figure_mod.Things {
        const game = &self.game;
        const k = &self.after.keeper;
        var out: figure_mod.Things = .{ .water = self.after.rules.water, .ground = .{ .world = &game.collision, .mask = game_mod.level_layer } };
        if (game.body.records.rules) |r| out.pull_up_seconds = r.pull_up_seconds;
        if (game.body.records.ladder(k.hold)) |l| out.ladder = .{ .foot = l.foot, .height = l.height, .facing = l.facing, .rung = l.rung };
        if (self.carried()) |slot| {
            const w = &game.records.weights.items[slot];
            out.weight = .{ .radius = w.radius, .height = w.height };
        }
        if (k.mode == @intFromEnum(state.Mode.push)) if (self.nearestBlock()) |slot| {
            out.block = .{ .position = self.after.blocks[slot].?.position, .half_extents = game.records.blocks.items[slot].half_extents };
        };
        if (k.mode == @intFromEnum(state.Mode.ring)) if (game.records.hoist) |h| {
            out.rope = h.rope;
        };
        var nearest: f32 = look_distance;
        for (self.after.sextons, 0..) |sexton, slot| if (sexton) |s| {
            const distance = s.feet.sub(k.feet).length();
            if (distance >= nearest) continue;
            nearest = distance;
            out.look = s.feet.add(.init(0, game.records.sextons.items[slot].height * 0.9, 0));
        };
        return out;
    }

    fn nearestBlock(self: *const Play) ?usize {
        var best: ?usize = null;
        var distance = std.math.inf(f32);
        for (self.after.blocks, 0..) |block, slot| if (block) |b| {
            const d = b.position.sub(self.after.keeper.feet).lengthSquared();
            if (d < distance) {
                distance = d;
                best = slot;
            }
        };
        return best;
    }

    /// The slot in hand.
    fn carried(self: *const Play) ?u32 {
        const n = self.after.keeper.carrying;
        if (n == 0 or n > self.after.weights.len) return null;
        const w = self.after.weights[n - 1] orelse return null;
        return if (w.place == @intFromEnum(state.Place.carried)) n - 1 else null;
    }

    /// The sexton with a hand on the keeper once the game is over that way.
    fn caughtBy(self: *const Play) ?usize {
        if (self.after.rules.phase != @intFromEnum(state.Phase.caught)) return null;
        var best: ?usize = null;
        var distance = std.math.inf(f32);
        for (self.after.sextons, 0..) |sexton, slot| if (sexton) |s| {
            const d = s.feet.sub(self.after.keeper.feet).lengthSquared();
            if (d < distance) {
                distance = d;
                best = slot;
            }
        };
        return best;
    }

    // -- what a frame draws --

    /// The keeper `alpha` of the way through the last tick.
    pub fn view(self: *const Play, alpha: f32) camera_mod.View {
        return camera_mod.between(&self.before.keeper, &self.after.keeper, alpha);
    }

    /// The moving things for `level`'s models, by the content ID each names: the level's list and the
    /// game's have bounds of their own.
    pub fn places(self: *const Play, level: *const level_mod.Level, alpha: f32) level_mod.Places {
        const game = &self.game;
        var out = level.atRest();
        for (level.weights.slice(), 0..) |_, i| if (slotOf(game.records.weights.slice(), level.weights.ids[i])) |slot| {
            const to = self.after.weights[slot] orelse continue;
            const from = self.before.weights[slot] orelse to;
            if (self.carried() == @as(u32, @intCast(slot))) {
                const r = &game.records.weights.items[slot];
                var held = self.keeper;
                held.to_world = self.keeperWorld(alpha);
                const at = held.carried(.{ .radius = r.radius, .height = r.height });
                out.weights[i] = .{ .feet = at.mulPoint(.zero), .rotation = self.view(alpha).rotation() };
            } else out.weights[i] = .{ .feet = between(from.feet, to.feet, alpha), .rotation = Quat.fromAxisAngle(.up, to.yaw) };
        };
        for (level.blocks.slice(), 0..) |_, i| if (slotOf(game.records.blocks.slice(), level.blocks.ids[i])) |slot| {
            const to = self.after.blocks[slot] orelse continue;
            out.blocks[i] = between((self.before.blocks[slot] orelse to).position, to.position, alpha);
        };
        for (level.lifts.slice(), 0..) |_, i| if (slotOf(game.records.lifts.slice(), level.lifts.ids[i])) |slot| {
            const to = self.after.lifts[slot] orelse continue;
            out.lifts[i] = lerp((self.before.lifts[slot] orelse to).height, to.height, alpha);
        };
        return out;
    }

    pub fn keeperWorld(self: *const Play, alpha: f32) Mat4 {
        const v = self.view(alpha);
        return Mat4.trs(v.feet, figure_mod.orientation(v.up, v.yaw), .one);
    }

    pub const Standing = struct { feet: Vec3, yaw: f32 };

    pub fn sextonAt(self: *const Play, slot: usize, alpha: f32) ?Standing {
        return stand(self.before.sextons[slot], self.after.sextons[slot], alpha);
    }
    pub fn crabAt(self: *const Play, slot: usize, alpha: f32) ?Standing {
        return stand(self.before.crabs[slot], self.after.crabs[slot], alpha);
    }
    fn stand(before: anytype, after: @TypeOf(before), alpha: f32) ?Standing {
        const to = after orelse return null;
        const from = before orelse to;
        return .{ .feet = between(from.feet, to.feet, alpha), .yaw = from.yaw + climb.wrap(to.yaw - from.yaw) * alpha };
    }

    pub fn water(self: *const Play, alpha: f32) f32 {
        return lerp(self.before.rules.water, self.after.rules.water, alpha);
    }

    // -- what a screen says --

    pub fn phase(self: *const Play) state.Phase {
        return std.enums.fromInt(state.Phase, self.after.rules.phase) orelse .title;
    }

    pub fn place(self: *const Play) Place {
        return placeOf(self.after.keeper.feet);
    }

    /// `names` gives each weight the string key its record says it by.
    pub fn hud(self: *Play, names: *const level_mod.Level, dt: f32) hud_mod.Hud {
        const game = &self.game;
        const rules = &self.after.rules;
        return .{
            .fitted = rules.hoisted,
            .weights = @intCast(game.records.weights.len),
            .show_goal = rules.tick < tide_mod.ticksOf(goal_seconds, dt),
            .prompt = self.prompt(names),
            .tide = self.tide(dt),
        };
    }

    fn prompt(self: *Play, names: *const level_mod.Level) ?hud_mod.Prompt {
        const game = &self.game;
        const k = &self.after.keeper;
        switch (std.enums.fromInt(state.Mode, k.mode) orelse .free) {
            .ladder, .hang => return .let_go,
            .pull_up, .ring => return null,
            .free, .push => {},
        }
        switch (game.offer()) {
            .pick_up => |slot| return .{ .take = if (names.weights.get(game.records.weights.items[slot].id)) |w| w.name else "weight.yard" },
            .put_down => return .put_down,
            .fit => return .fit,
            .send_lift => return .lift,
            .ring => return .rope,
            .none => {},
        }
        const b = &game.body.records;
        const rules = b.rules orelse return null;
        if (k.carrying != 0) return null;
        return if (climb.ladderInReach(b.ladders[0..b.ladder_count], rules, k.feet) != null) .ladder else null;
    }

    fn tide(self: *const Play, dt: f32) hud_mod.Tide {
        const rules = &self.after.rules;
        const content = &self.game.records;
        const settings = content.rules orelse return .calm;
        // Waist deep, while there is still time to climb out of it.
        if (rules.water > self.after.keeper.feet.y + settings.head_height * 0.6) return .deep;
        const stages = if (content.tide) |*t| t.stages.slice() else return .calm;
        for (stages) |stage| {
            const at = tide_mod.ticksOf(stage.at, dt);
            if (rules.tick < at) {
                const left: u32 = @intFromFloat(@ceil(@as(f64, @floatFromInt(at - rules.tick)) * dt));
                return if (left <= warning_seconds) .{ .soon = left } else .calm;
            }
            if (rules.tick < at + tide_mod.ticksOf(@min(stage.seconds, rising_seconds), dt)) return .rising;
        }
        return .calm;
    }
};

/// How long the goal's second line stands, how long before a stage the tide is announced, and how long
/// it is said to be rising. Seconds, and only the screen's.
const goal_seconds = 15;
const warning_seconds = 15;
const rising_seconds = 8;

/// Where in the tower somebody stands, for a save's name.
pub fn placeOf(feet: Vec3) Place {
    if (!feet.isFinite()) return .unknown;
    if (@max(@abs(feet.x), @abs(feet.z)) > 4.4) return if (feet.y > 11.4) .balcony else if (feet.y > 1.5) .buttress else .yard;
    return if (feet.y > 17.4) .chamber else if (feet.y > 11.4) .lamp_room else if (feet.y > 5.4) .loft else .ground;
}

fn slotOf(items: anytype, id: core.ContentId) ?usize {
    for (items, 0..) |*item, i| if (item.id.eql(id)) return i;
    return null;
}
fn lerp(from: f32, to: f32, alpha: f32) f32 {
    return from + (to - from) * alpha;
}
fn between(from: Vec3, to: Vec3, alpha: f32) Vec3 {
    return if (to.sub(from).length() > jump_distance) to else from.lerp(to, alpha);
}

test "belfry play: every place in the tower has its name" {
    const t = std.testing;
    const all = [_]struct { Vec3, Place }{
        .{ .init(3, -1, 12), .yard },     .{ .init(0, 0, 1), .ground },                  .{ .init(0, 6, 1), .loft },
        .{ .init(0, 12, 1), .lamp_room }, .{ .init(5.2, 12, 0), .balcony },              .{ .init(9, 5, 0), .buttress },
        .{ .init(0, 18, 1), .chamber },   .{ .init(std.math.nan(f32), 0, 0), .unknown },
    };
    for (all) |each| try t.expectEqual(each[1], placeOf(each[0]));
}
