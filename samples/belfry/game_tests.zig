//! The game on its small level: each ending scripted, a replay the same at every tick, and a saver and
//! its loader the same from any tick on (`docs/design/second3d.md` §14.2).
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const scene = @import("scene");
const state = @import("state.zig");
const records = @import("game_records.zig");
const lift_mod = @import("lift.zig");
const world_save = @import("world_save.zig");
const game_mod = @import("game.zig");
const scripted = @import("scripted.zig");
const Intent = @import("intent.zig").Intent;
const level = @import("testdata/level.zig");
const play = @import("testdata/play.zig");

const t = std.testing;
const gpa = t.allocator;
const Vec3 = core.math.Vec3;
const Game = game_mod.Game;
const dt = level.dt;

pub const Run = struct {
    intents: std.ArrayList(Intent) = .empty,
    hashes: std.ArrayList(u64) = .empty,
    pub fn deinit(self: *Run) void {
        self.intents.deinit(gpa);
        self.hashes.deinit(gpa);
    }
};

/// Plays `script` on `game` to its end, keeping every input and hash.
pub fn record(game: *Game, script: *const scripted.Script) !Run {
    var run: Run = .{};
    errdefer run.deinit();
    var driver: scripted.Driver = .init(script);
    while (true) {
        const intent = driver.next(game);
        if (driver.done) break;
        try game.step(intent, dt);
        try t.expectEqual(@as(u32, 0), game.events.dropped);
        try run.intents.append(gpa, intent);
        try run.hashes.append(gpa, game.hashTick());
    }
    if (!driver.succeeded()) {
        const k = game.things().keeper.?;
        std.log.warn("script failed: {t} at step {d}, tick {d}, feet {d:.2} {d:.2} {d:.2}, phase {t}", .{ driver.failure.?, driver.at, driver.ticks, k.feet.x, k.feet.y, k.feet.z, game.phase() });
        return error.ScriptFailed;
    }
    return run;
}

fn ending(script: *const scripted.Script, wanted: state.Phase) !void {
    var shared: level.Shared = undefined;
    try shared.init(gpa, "");
    defer shared.deinit();
    try replays(&shared, script, wanted);
}

/// `shared` is a level: whatever makes a game on its title.
pub fn replays(shared: anytype, script: *const scripted.Script, wanted: state.Phase) !void {
    var game: Game = undefined;
    try shared.game(&game);
    defer game.deinit(null);
    var run = try record(&game, script);
    defer run.deinit();
    try t.expectEqual(wanted, game.phase());

    // Its twin, from the inputs alone, and then the first game again after a restart.
    var twin: Game = undefined;
    try shared.game(&twin);
    defer twin.deinit(null);
    for (run.intents.items, run.hashes.items) |intent, hash| {
        try twin.step(intent, dt);
        try t.expectEqual(hash, twin.hashTick());
    }
    try game.step(.{ .action = .restart }, dt);
    for (run.intents.items[1..], run.hashes.items[1..]) |intent, hash| {
        try game.step(intent, dt);
        try t.expectEqual(hash, game.hashTick());
    }
}

test "belfry game: the bell is rung, and the run replays exactly" {
    try ending(&play.won, .won);
}
test "belfry game: a sexton catches the keeper, and the run replays exactly" {
    try ending(&play.caught, .caught);
}
test "belfry game: the sea takes the keeper, and the run replays exactly" {
    try ending(&play.drowned, .drowned);
}

const packages = [_]scene.save.Package{.{ .id = .fromString("belfry:content"), .name = "belfry:content", .version = 1 }};
const extras: scene.save.Extras = .{ .packages = &packages };

/// What the saves of a run were taken in the middle of.
pub const Seen = struct { lift: u32 = 0, chase: u32 = 0, carry: u32 = 0, crab: u32 = 0, ring: u32 = 0, ladder: u32 = 0, wall: u32 = 0 };

/// Plays `script` on a game that saves at every `every`th tick, and loads each save into a second game
/// that is then given the same inputs to the next one. The script steers the game that saves, since
/// what a save rebuilds, the crowd above all, may take another way than it would have without. It
/// still has to end as the script says.
pub fn savesAlong(shared: anytype, script: *const scripted.Script, every: usize, seen: *Seen) !void {
    var saver: Game = undefined;
    try shared.game(&saver);
    defer shared.end(&saver);
    var loader: Game = undefined;
    try shared.game(&loader);
    defer shared.end(&loader);
    var driver: scripted.Driver = .init(script);
    var beside = false;
    var i: usize = 0;
    while (true) : (i += 1) {
        const intent = driver.next(&saver);
        if (driver.done) break;
        try saver.step(intent, dt);
        if (beside) {
            try loader.step(intent, dt);
            try t.expectEqual(saver.hashTick(), loader.hashTick());
            try t.expectEqualSlices(@import("events.zig").Event, saver.events.slice(), loader.events.slice());
        }
        if (saver.phase() != .playing) continue;
        if (i % every != every - 1) continue;
        const now = saver.things();
        if (now.lifts[0].?.speed != 0) seen.lift += 1;
        for (now.sextons) |x| if (x) |sexton| {
            if (sexton.mode == @intFromEnum(state.SextonMode.chasing)) seen.chase += 1;
        };
        if (now.keeper.?.carrying != 0) seen.carry += 1;
        if (now.keeper.?.mode == @intFromEnum(state.Mode.ring)) seen.ring += 1;
        if (now.keeper.?.mode == @intFromEnum(state.Mode.ladder)) seen.ladder += 1;
        if (now.keeper.?.up.y < 0.9) seen.wall += 1;
        for (now.crabs) |c| if (c) |crab| {
            if (crab.mode != 0) seen.crab += 1;
        };
        const before = saver.hashTick();
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try world_save.take(&saver, extras, &bytes);
        try t.expectEqual(before, saver.hashTick());

        // Into a game that was in the middle of its own, every other time, and else a new one.
        if (i % (2 * every) == every - 1) {
            shared.end(&loader);
            try shared.game(&loader);
        }
        var saved: scene.save.Saved = .init(gpa);
        defer saved.deinit();
        _ = try world_save.load(&loader, bytes.items, &saved, .{});
        try t.expectEqual(before, loader.hashTick());
        try t.expectEqual(@as(usize, 1), saved.packages.?.len);
        var again: std.ArrayList(u8) = .empty;
        defer again.deinit(gpa);
        try world_save.take(&loader, saved.extras(), &again);
        try t.expectEqualSlices(u8, bytes.items, again.items);
        beside = true;
    }
    if (!driver.succeeded()) {
        const k = saver.things().keeper.?;
        std.log.warn("saving every {d}: {t} at step {d}, tick {d}, feet {d:.2} {d:.2} {d:.2}, phase {t}", .{ every, driver.failure.?, driver.at, driver.ticks, k.feet.x, k.feet.y, k.feet.z, saver.phase() });
        return error.ScriptFailed;
    }
}

test "belfry save: the saver and the loader are one run at every later tick, whatever was under way" {
    var shared: level.Shared = undefined;
    try shared.init(gpa, "");
    defer shared.deinit();
    var seen: Seen = .{};
    for ([_]*const scripted.Script{ &play.won, &play.caught, &play.drowned }) |script| {
        try savesAlong(&shared, script, 61, &seen);
        try savesAlong(&shared, script, 601, &seen);
    }
    try t.expect(seen.lift > 0 and seen.chase > 0 and seen.carry > 0 and seen.crab > 0 and seen.ring > 0);
}

/// A game in play, on the small level, for the tests of one rule.
const Bench = struct {
    shared: level.Shared,
    game: Game,

    fn init(self: *Bench, extra: []const u8) !void {
        try self.shared.init(gpa, extra);
        errdefer self.shared.deinit();
        try self.shared.game(&self.game);
        errdefer self.game.deinit(null);
        try self.game.step(.{ .action = .play }, dt);
    }
    fn deinit(self: *Bench) void {
        self.game.deinit(null);
        self.shared.deinit();
    }
    /// Puts the keeper somewhere as a load would: the component, and then everything rebuilt.
    fn put(self: *Bench, feet: Vec3) !void {
        const k = self.game.things().keeper.?;
        k.feet = feet;
        k.velocity = .zero;
        k.grounded = true;
        try self.game.rebuild();
    }
    fn wait(self: *Bench, ticks: usize) !void {
        for (0..ticks) |_| try self.game.step(.{}, dt);
    }
    fn slot(self: *Bench, name: []const u8) usize {
        const id = core.ContentId.fromString(name);
        for (self.game.records.weights.slice(), 0..) |w, i| if (w.id.eql(id)) return i;
        unreachable;
    }
    fn save(self: *Bench) !std.ArrayList(u8) {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        // Past `take`, whose own refusals are asked elsewhere, so that a wrong world can be written.
        try self.game.world.saveWith(extras, &out);
        return out;
    }
};

test "belfry game: only playing ticks count, and each menu choice is taken only where it means something" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    try b.wait(5);
    try t.expectEqual(@as(u64, 5), g.things().rules.?.tick);
    try g.step(.{ .action = .play }, dt);
    try g.step(.{ .action = .restart }, dt);
    try g.step(.{ .action = .title }, dt);
    try t.expectEqual(@as(u64, 5), g.things().rules.?.tick);
    try g.step(.{ .action = .pause }, dt);
    const held = g.hashTick();
    try b.wait(10);
    try t.expectEqual(held, g.hashTick());
    try g.step(.{ .action = .unpause }, dt);
    try b.wait(1);
    try t.expectEqual(@as(u64, 6), g.things().rules.?.tick);
    try g.step(.{ .action = .pause }, dt);
    try g.step(.{ .action = .title }, dt);
    try t.expectEqual(game_mod.Phase.title, g.phase());
    try t.expectEqual(@as(u64, 0), g.things().rules.?.tick);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try t.expectError(error.NotInPlay, world_save.take(g, extras, &out));
}

test "belfry weights: one is picked up, put down with room, and kept in hand without" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const near = b.slot("belfry:weight.near");
    try t.expect(g.offer() == .none);
    try b.put(.init(1.6, 0.01, 3));
    try t.expectEqual(near, g.offer().pick_up);
    try g.step(.{ .use = true }, dt);
    try t.expectEqual(@as(u32, @intCast(near + 1)), g.things().keeper.?.carrying);
    // It follows, and a second press puts it on the ground.
    try b.wait(3);
    try t.expect(g.things().weights[near].?.feet.eql(g.things().keeper.?.feet));
    try g.step(.{ .use = true }, dt);
    const lying = g.things().weights[near].?;
    try t.expectEqual(@as(u32, 0), g.things().keeper.?.carrying);
    try t.expectApproxEqAbs(@as(f32, 0), lying.feet.y, 0.01);
    try t.expect(!lying.on_lift);

    // In a cell with walls all round and no room beside them, it stays in hand.
    try b.put(lying.feet.add(.init(0.4, 0.01, 0)));
    try g.step(.{ .use = true }, dt);
    try t.expect(g.things().keeper.?.carrying != 0);
    const at = g.things().keeper.?.feet;
    var walls: [4]physics.BodyHandle = undefined;
    for (&walls, [_]Vec3{ .init(0.5, 0, 0), .init(-0.5, 0, 0), .init(0, 0, 0.5), .init(0, 0, -0.5) }) |*w, way| {
        const thick: Vec3 = .init(if (way.x != 0) 0.1 else 1, 1.5, if (way.z != 0) 0.1 else 1);
        w.* = try g.collision.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = thick } }, .pose = .at(at.add(way).add(.init(0, 1.5, 0))) });
    }
    try g.step(.{ .drop = true }, dt);
    try t.expect(g.no_room and g.things().keeper.?.carrying != 0);
    for (walls) |w| _ = g.collision.removeBody(gpa, w);
    try g.step(.{ .drop = true }, dt);
    try t.expect(!g.no_room and g.things().keeper.?.carrying == 0);
}

test "belfry weights: nothing is reached through a wall, and none is put off an edge or on another" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const near = b.slot("belfry:weight.near");
    const far = b.slot("belfry:weight.far");
    // The wall at x -4 is 0.4 thick.
    g.things().weights[far].?.feet = .init(-4.5, 0, -5);
    try b.put(.init(-3.45, 0.01, -5));
    try t.expect(g.offer() == .none);
    // Nor put down behind a board, though there is room there.
    g.things().weights[far].?.place = @intFromEnum(state.Place.carried);
    g.things().keeper.?.carrying = @intCast(far + 1);
    try b.put(.init(0, 0.01, -5));
    const board = try g.collision.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(1, 2, 0.01) } }, .pose = .at(.init(0, 2, -5.32)) });
    try g.step(.{ .drop = true }, dt);
    try t.expect(g.things().keeper.?.carrying == 0 and g.things().weights[far].?.feet.z > -5.32);
    _ = g.collision.removeBody(gpa, board);
    g.things().weights[far].?.feet = .init(-4.5, 0, -5);
    // The edge of the upper floor, facing out: the first place with a floor under it is to a side.
    g.things().weights[near].?.place = @intFromEnum(state.Place.carried);
    g.things().keeper.?.carrying = @intCast(near + 1);
    g.things().keeper.?.yaw = -std.math.pi / 2.0;
    try b.put(.init(9.3, 4.11, -1));
    try g.step(.{ .drop = true }, dt);
    const down = g.things().weights[near].?.feet;
    try t.expectApproxEqAbs(@as(f32, 4.1), down.y, 0.01);
    try t.expect(down.x < 9.5);
    // Where that one lies is taken.
    g.things().weights[far].?.place = @intFromEnum(state.Place.carried);
    g.things().keeper.?.carrying = @intCast(far + 1);
    try g.step(.{ .drop = true }, dt);
    const other = g.things().weights[far].?.feet;
    try t.expect(Vec3.init(other.x - down.x, 0, other.z - down.z).length() >= 0.4);
}

test "belfry lift: it carries the keeper and a lying weight, and stops for whoever is under it" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const near = b.slot("belfry:weight.near");
    const w = g.things().weights[near].?;
    w.feet = .init(5, 0.1, 0);
    w.on_lift = true;
    try b.put(.init(4.3, 0.11, 0));
    try b.wait(2);
    // Beside the weight, a press is for the weight. The lever is out of reach, so the lift is told.
    g.things().lifts[0].?.target = 1;
    var started: u32 = 0;
    var stopped: u32 = 0;
    for (0..400) |_| {
        try g.step(.{}, dt);
        for (g.events.slice()) |e| {
            started += @intFromBool(e.kind == .lift_start);
            stopped += @intFromBool(e.kind == .lift_stop);
        }
        const now = g.things();
        const floor = lift_mod.floorOf(&g.records.lifts.items[0], now.lifts[0].?);
        try t.expectEqual(floor, if (now.lifts[0].?.height == 0) floor else now.weights[near].?.feet.y);
        try t.expectApproxEqAbs(floor, now.keeper.?.feet.y, 0.03);
    }
    try t.expectEqual(@as(f32, 4), g.things().lifts[0].?.height);
    try t.expectEqual(@as(u32, 1), started);
    try t.expectEqual(@as(u32, 1), stopped);

    // Down again on whoever stands under it: it stops above their head, and goes on when they leave.
    g.things().lifts[0].?.target = 0;
    try b.put(.init(4.6, 0.01, 0));
    try b.wait(400);
    const held = g.things().lifts[0].?.*;
    try t.expect(held.height > 1.6 and held.height < 1.9 and held.speed == 0);
    try t.expectApproxEqAbs(@as(f32, 0), g.things().keeper.?.feet.y, 0.02);
    try b.put(.init(2, 0.01, 0));
    // A weight left under it stops it as well.
    const far = b.slot("belfry:weight.far");
    g.things().weights[far].?.feet = .init(4.6, 0, 0.5);
    try b.wait(400);
    try t.expect(g.things().lifts[0].?.height > 0.45 and g.things().lifts[0].?.height < 0.6);
    g.things().weights[far].?.feet = .init(-2, 0, 3);
    try b.wait(200);
    try t.expectEqual(@as(f32, 0), g.things().lifts[0].?.height);
}

test "belfry lift: it stops under a ceiling rather than press a rider against it" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    _ = try g.collision.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(1, 0.1, 1) } }, .pose = .at(.init(4.6, 4, 0)) });
    try b.put(.init(4.6, 0.11, 0));
    g.things().lifts[0].?.target = 1;
    try b.wait(400);
    // The ceiling's underside is at 3.9, the keeper is 1.75, and the floor is 0.1 over the height.
    try t.expectApproxEqAbs(@as(f32, 2.05), g.things().lifts[0].?.height, 0.05);
}

test "belfry lift: the lever calls it from below, and riding it the platform is what use sends" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    g.things().lifts[0].?.height = 4;
    g.things().lifts[0].?.target = 1;
    try b.put(.init(3.2, 0.01, -1.2));
    try t.expectEqual(@as(u32, 0), g.offer().send_lift.stop);
    try g.step(.{ .use = true }, dt);
    // It is on its way, so there is nothing more to ask of the lever.
    try t.expect(g.offer() == .none);
    try b.wait(300);
    try t.expectEqual(@as(f32, 0), g.things().lifts[0].?.height);
    try b.put(.init(4.6, 0.11, 0.3));
    try b.wait(2);
    try t.expectEqual(@as(u32, 1), g.offer().send_lift.stop);
    try g.step(.{ .use = true }, dt);
    try t.expectEqual(@as(u32, 1), g.things().lifts[0].?.target);
}

test "belfry lift: it halts at a floor between, and a rider goes on from there" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const lift = &g.records.lifts.items[0];
    lift.stops.items[0..3].* = .{ 0, 2, 4 };
    lift.stops.len = 3;
    try b.put(.init(4.6, 0.11, 0));
    for ([_]f32{ 2, 4, 2, 0, 2 }) |height| {
        try g.step(.{ .use = true }, dt);
        try b.wait(300);
        try t.expectEqual(height, g.things().lifts[0].?.height);
        try t.expectApproxEqAbs(height + 0.1, g.things().keeper.?.feet.y, 0.02);
    }
}

test "belfry block: where it is pushed to is in the world, and it is there after a rebuild" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    try b.put(.init(1, 0.01, -3));
    for (0..60) |_| try g.step(.{ .move = .init(0, 1) }, dt);
    const at = g.things().blocks[0].?.position;
    try t.expect(at.z < -4.5);
    try g.rebuild();
    try t.expect(g.collision.body(g.blocks[0]).?.pose.position.eql(at));
    // A mod that moves it moves what is solid.
    g.things().blocks[0].?.position = .init(5, 0.41, 4);
    try b.wait(1);
    try t.expect(g.collision.body(g.blocks[0]).?.pose.position.eql(.init(5, 0.41, 4)));
}

test "belfry sexton: one on its round is a moment being sure, and a glimpse is forgotten" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    g.records.sextons.items[0].notice_seconds = 0.5;
    const s = g.things().sextons[0].?;
    const chasing = @intFromEnum(state.SextonMode.chasing);
    const hidden: Vec3 = .init(-7, 0.01, -9.3);
    const seen: Vec3 = .init(-6.5, 0.01, -3);
    try b.put(seen);
    try b.wait(20);
    try t.expect(s.mode != chasing and s.noticed_ticks == 20);
    try b.put(hidden);
    try b.wait(20);
    try t.expectEqual(@as(u32, 0), s.noticed_ticks);
    try b.put(seen);
    try b.wait(30);
    try t.expect(s.mode != chasing);
    try b.wait(1);
    try t.expectEqual(chasing, s.mode);
}

test "belfry sexton: it sees only near, ahead and in the clear, chases, loses, searches and goes back" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const s = g.things().sextons[0].?;
    // It starts at z -7 facing z -3, which is +Z. Behind it, and through the wall, it sees nothing.
    try b.put(.init(-7, 0.01, -9.3));
    try b.wait(1);
    try t.expect(s.mode != @intFromEnum(state.SextonMode.chasing));
    // Turned to the wall, with the keeper near and straight ahead beyond it.
    const round = s.yaw;
    s.yaw = -std.math.pi / 2.0;
    try b.put(s.feet.add(.init(4, 0.01, 0)));
    try b.wait(1);
    try t.expect(s.mode != @intFromEnum(state.SextonMode.chasing));
    s.yaw = round;
    try b.put(.init(-7, 0.01, -0.5));
    try b.wait(1);
    try t.expect(s.mode != @intFromEnum(state.SextonMode.chasing));
    try b.put(.init(-6.5, 0.01, -3));
    try b.wait(1);
    try t.expectEqual(@intFromEnum(state.SextonMode.chasing), s.mode);
    try t.expectEqual(@import("events.zig").Event.Kind.sexton_sees, g.events.slice()[g.events.slice().len - 1].kind);
    // Away over the wall: it goes to where it last saw them, looks, and takes up its round.
    try b.put(.init(0, 0.01, 3));
    var modes: [4]bool = @splat(false);
    var nearest: f32 = 100;
    for (0..900) |_| {
        try b.wait(1);
        modes[s.mode] = true;
        if (s.mode == @intFromEnum(state.SextonMode.searching)) nearest = @min(nearest, s.feet.sub(s.seen_at).length());
    }
    try t.expectEqual([4]bool{ true, true, true, true }, modes);
    try t.expect(nearest < 0.5);
    try t.expectEqual(game_mod.Phase.playing, g.phase());
}

test "belfry sexton: a hand does not go through a wall" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const s = g.things().sextons[0].?;
    // Behind it and near enough, with a board between.
    try b.put(s.feet.add(.init(0, 0.01, -0.8)));
    const board = try g.collision.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(1, 2, 0.02) } }, .pose = .at(s.feet.add(.init(0, 2, -0.4))) });
    try b.wait(5);
    try t.expectEqual(game_mod.Phase.playing, g.phase());
    _ = g.collision.removeBody(gpa, board);
    try b.wait(1);
    try t.expectEqual(game_mod.Phase.caught, g.phase());
}

test "belfry crabs: they stay about home, and scatter from whoever comes near" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    var wandered = false;
    for (0..900) |_| {
        try b.wait(1);
        for (g.things().crabs[0..2], g.records.crabs.slice()) |c, r| {
            try t.expect(c.?.feet.sub(r.position).length() < r.roam + 0.5);
            wandered = wandered or c.?.feet.sub(r.position).length() > 0.5;
        }
    }
    try t.expect(wandered);
    const crab = g.things().crabs[0].?;
    try b.put(crab.feet.add(.init(0.8, 0.02, 0)));
    var scattered = false;
    for (0..60) |_| {
        try b.wait(1);
        for (g.events.slice()) |e| scattered = scattered or e.kind == .crab_scatter;
    }
    try t.expect(scattered);
    try t.expect(crab.feet.sub(g.things().keeper.?.feet).length() > 1);
}

const more_records =
    \\weight belfry:weight.extra {
    \\    model belfry:model.none
    \\    position { x 0  y 0  z 5 }
    \\    radius 0.2  height 0.5
    \\    name "weight.extra"
    \\}
    \\sexton belfry:sexton.extra {
    \\    model belfry:model.none  set belfry:set.none  machine belfry:machine.none
    \\    waypoints [ { x -8 y 0 z -4 } ]
    \\    pause 0.5  radius 0.3  height 1.8  speed 1.4  chase_speed 3
    \\    sight_range 6  sight_angle 1  lose_seconds 1  catch_distance 0.9
    \\}
;

test "belfry mods: another's weight and sexton are in the game, and its own entities are left alone" {
    var b: Bench = undefined;
    try b.init(more_records);
    defer b.deinit();
    const g = &b.game;
    try t.expectEqual(@as(usize, 3), g.records.weights.len);
    try t.expectEqual(@as(usize, 2), g.records.sextons.len);
    for (g.records.weights.slice()[1..], g.records.weights.slice()[0..2]) |after, before| try t.expect(after.id.hash > before.id.hash);
    for (0..3) |i| try t.expect(g.things().weights[i] != null);
    // Two of three on the hoist do not ring.
    for (g.things().weights[0..2]) |w| w.?.place = @intFromEnum(state.Place.hoisted);
    const now = g.things();
    try t.expect(!g.allFitted(&now));
    now.weights[2].?.place = @intFromEnum(state.Place.hoisted);
    try t.expect(g.allFitted(&now));

    // A thing of nobody's record, a bare entity, and a second claim to a slot.
    const bare = try g.world.create();
    const odd = try g.world.create();
    _ = try g.world.addComponent(odd, g.types.weight, null);
    const twice = try g.world.create();
    const bytes = try g.world.addComponent(twice, g.types.weight, null);
    const copy: *state.Weight = @ptrCast(@alignCast(bytes.ptr));
    copy.* = .{ .slot = 0, .record = g.records.weights.items[0].id, .feet = .init(1, 1, 1) };
    try b.wait(5);
    try g.step(.{ .action = .pause }, dt);
    try g.step(.{ .action = .restart }, dt);
    try t.expect(g.world.contains(bare));
    try b.wait(5);
    try t.expect(!g.things().weights[0].?.feet.eql(.init(1, 1, 1)));
    // One that says it is another's is not taken for the slot's.
    g.things().weights[0].?.record = .fromString("belfry:weight.gone");
    try t.expect(g.things().weights[0] == null);
}

test "belfry save: made with other content it is refused, and loads when the player says so" {
    var with: Bench = undefined;
    try with.init(more_records);
    defer with.deinit();
    var without: Bench = undefined;
    try without.init("");
    defer without.deinit();
    const near = without.slot("belfry:weight.near");
    const id = without.game.records.weights.items[near].id;
    for (with.game.records.weights.slice(), 0..) |w, i| if (w.id.eql(id)) {
        with.game.things().weights[i].?.place = @intFromEnum(state.Place.carried);
        with.game.things().keeper.?.carrying = @intCast(i + 1);
    };
    var bytes = try with.save();
    defer bytes.deinit(gpa);
    const before = without.game.hashTick();
    if (world_save.load(&without.game, bytes.items, null, .{})) |_| return error.Loaded else |err| {
        try t.expect(err == error.WrongRecord or err == error.WrongSlot);
    }
    try t.expectEqual(before, without.game.hashTick());
    _ = try world_save.load(&without.game, bytes.items, null, .{ .other_content = true });
    // What was in hand still is, under its new slot.
    try t.expectEqual(@as(u32, @intCast(near + 1)), without.game.things().keeper.?.carrying);
    try without.wait(30);
    var back = try without.save();
    defer back.deinit(gpa);
    try world_save.check(&without.game, back.items, .{});
    // And the other way: the new content's things start where they do.
    try t.expectError(error.MissingThing, @as(anyerror!void, blk: {
        world_save.check(&with.game, back.items, .{}) catch |err| break :blk if (err == error.WrongRecord) error.MissingThing else err;
        break :blk {};
    }));
    _ = try world_save.load(&with.game, back.items, null, .{ .other_content = true });
    for (0..3) |i| try t.expect(with.game.things().weights[i] != null);
    try with.wait(30);
}

test "belfry figures: an animator is saved with whoever it is on, a new game drops it, and no hash sees it" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    const animation = scene.animation;
    const before = g.hashTick();
    const now = g.things();
    for ([_]scene.Entity{ now.keeper_entity, now.sexton_entities[0] }) |entity| {
        const fresh: animation.Animator = .{ .set = .fromString("belfry:set.none"), .fade = 0.25 };
        _ = try g.world.addComponent(entity, g.world.animation.?.animator, std.mem.asBytes(&fresh));
    }
    try t.expectEqual(before, g.hashTick());

    const rebuilds = g.rebuilds;
    const arrivals = g.arrivals;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try world_save.take(g, extras, &bytes);
    // A host's figures forget on this tick, and start again on none.
    try t.expectEqual(rebuilds + 1, g.rebuilds);
    try t.expectEqual(arrivals, g.arrivals);

    var loader: Game = undefined;
    try b.shared.game(&loader);
    defer loader.deinit(null);
    const loader_rebuilds = loader.rebuilds;
    const loader_arrivals = loader.arrivals;
    _ = try world_save.load(&loader, bytes.items, null, .{});
    try t.expectEqual(loader_rebuilds + 1, loader.rebuilds);
    try t.expectEqual(loader_arrivals + 1, loader.arrivals);
    const there = loader.things();
    try t.expectEqual(@as(f32, 0.25), animation.animatorOf(&loader.world, there.keeper_entity).?.fade);
    try t.expect(animation.animatorOf(&loader.world, there.sexton_entities[0]) != null);
    var again: std.ArrayList(u8) = .empty;
    defer again.deinit(gpa);
    try world_save.take(&loader, extras, &again);
    try t.expectEqualSlices(u8, bytes.items, again.items);

    try g.step(.{ .action = .pause }, dt);
    try g.step(.{ .action = .restart }, dt);
    try t.expectEqual(arrivals + 1, g.arrivals);
    try t.expect(animation.animatorOf(&g.world, g.things().keeper_entity) == null);
    try t.expect(animation.animatorOf(&g.world, g.things().sexton_entities[0]) == null);
}

test "belfry save: content that changed a record brings what it holds inside it, when the player says so" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    g.things().lifts[0].?.height = 3.5;
    g.things().sextons[0].?.waypoint = 1;
    var bytes = try b.save();
    defer bytes.deinit(gpa);
    g.records.lifts.items[0].rise = 2;
    g.records.sextons.items[0].waypoints.len = 1;
    try t.expectError(error.OutOfBounds, world_save.load(g, bytes.items, null, .{}));
    _ = try world_save.load(g, bytes.items, null, .{ .other_content = true });
    try t.expectEqual(@as(f32, 2), g.things().lifts[0].?.height);
    try t.expectEqual(@as(u32, 0), g.things().sextons[0].?.waypoint);
}

const Wrong = struct {
    err: world_save.Refusal,
    make: *const fn (*Game) anyerror!void,
};

fn keeperOf(g: *Game) *state.Keeper {
    return g.things().keeper.?;
}

const wrongs = [_]Wrong{
    .{ .err = error.NoKeeper, .make = struct {
        fn f(g: *Game) !void {
            try removeAll(state.Keeper, g, g.types.keeper);
        }
    }.f },
    .{ .err = error.NoRules, .make = struct {
        fn f(g: *Game) !void {
            try removeAll(state.Rules, g, g.types.rules);
        }
    }.f },
    .{ .err = error.TwoKeepers, .make = struct {
        fn f(g: *Game) !void {
            _ = try g.world.addComponent(try g.world.create(), g.types.keeper, null);
        }
    }.f },
    .{ .err = error.TwoRules, .make = struct {
        fn f(g: *Game) !void {
            _ = try g.world.addComponent(try g.world.create(), g.types.rules, null);
        }
    }.f },
    .{ .err = error.WrongPhase, .make = struct {
        fn f(g: *Game) !void {
            g.things().rules.?.phase = 9;
        }
    }.f },
    .{ .err = error.WrongPhase, .make = struct {
        fn f(g: *Game) !void {
            g.things().rules.?.phase = @intFromEnum(state.Phase.won);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().rules.?.tick = std.math.maxInt(u64);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().rules.?.water = std.math.nan(f32);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().rules.?.stage = 2;
        }
    }.f },
    .{ .err = error.WrongCarry, .make = struct {
        fn f(g: *Game) !void {
            g.things().rules.?.hoisted = 1;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).feet.y = std.math.inf(f32);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).feet.x = 1e6;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).velocity.x = 1e9;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).up = .zero;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).look_yaw = -std.math.inf(f32);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).mode_ticks = std.math.maxInt(u32);
        }
    }.f },
    .{ .err = error.WrongMode, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).mode = 6;
        }
    }.f },
    .{ .err = error.WrongRecord, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).hold = .fromString("belfry:ladder.gone");
        }
    }.f },
    .{ .err = error.WrongRecord, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).mode = @intFromEnum(state.Mode.ladder);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).mode = @intFromEnum(state.Mode.hang);
        }
    }.f },
    .{ .err = error.WrongCarry, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).mode = @intFromEnum(state.Mode.ring);
        }
    }.f },
    .{ .err = error.WrongCarry, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).carrying = 1;
        }
    }.f },
    .{ .err = error.WrongCarry, .make = struct {
        fn f(g: *Game) !void {
            keeperOf(g).carrying = 1;
            g.things().weights[1].?.place = @intFromEnum(state.Place.carried);
        }
    }.f },
    .{ .err = error.WrongCarry, .make = struct {
        fn f(g: *Game) !void {
            g.things().weights[1].?.place = @intFromEnum(state.Place.carried);
        }
    }.f },
    .{ .err = error.WrongMode, .make = struct {
        fn f(g: *Game) !void {
            g.things().weights[0].?.place = 3;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().weights[0].?.feet.z = std.math.nan(f32);
        }
    }.f },
    .{ .err = error.WrongSlot, .make = struct {
        fn f(g: *Game) !void {
            g.things().weights[0].?.slot = 7;
        }
    }.f },
    .{ .err = error.WrongSlot, .make = struct {
        fn f(g: *Game) !void {
            const now = g.things();
            now.weights[1].?.slot = 0;
            now.weights[1].?.record = now.weights[0].?.record;
        }
    }.f },
    .{ .err = error.WrongRecord, .make = struct {
        fn f(g: *Game) !void {
            g.things().crabs[0].?.record = .fromString("belfry:crab.gone");
        }
    }.f },
    .{ .err = error.MissingThing, .make = struct {
        fn f(g: *Game) !void {
            try removeAll(state.Lift, g, g.types.lift);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().blocks[0].?.position.x = std.math.nan(f32);
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().lifts[0].?.height = 4.5;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().lifts[0].?.speed = -20;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().lifts[0].?.target = 2;
        }
    }.f },
    .{ .err = error.WrongMode, .make = struct {
        fn f(g: *Game) !void {
            g.things().sextons[0].?.mode = 4;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().sextons[0].?.waypoint = 2;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().sextons[0].?.seen_at.x = std.math.nan(f32);
        }
    }.f },
    .{ .err = error.WrongMode, .make = struct {
        fn f(g: *Game) !void {
            g.things().crabs[1].?.mode = 3;
        }
    }.f },
    .{ .err = error.OutOfBounds, .make = struct {
        fn f(g: *Game) !void {
            g.things().crabs[1].?.goal.y = std.math.inf(f32);
        }
    }.f },
};

fn removeAll(comptime T: type, g: *Game, kind: scene.ComponentType) !void {
    var it = g.world.queryOf(.{T});
    const m = it.next() orelse return error.None;
    _ = g.world.removeComponent(m.entity, kind);
}

test "belfry save: every wrong one is refused by name, and the running game is as it was" {
    var good: Bench = undefined;
    try good.init("");
    defer good.deinit();
    try good.wait(30);
    var fine = try good.save();
    defer fine.deinit(gpa);
    for (wrongs, 0..) |wrong, i| {
        var bad: Game = undefined;
        try good.shared.game(&bad);
        defer bad.deinit(null);
        _ = try world_save.load(&bad, fine.items, null, .{});
        try wrong.make(&bad);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try bad.world.saveWith(extras, &bytes);
        const before = good.game.hashTick();
        const crowd = good.game.crowd.?.hash();
        t.expectError(wrong.err, world_save.load(&good.game, bytes.items, null, .{})) catch |err| {
            std.log.warn("wrong save {d}", .{i});
            return err;
        };
        try t.expectEqual(before, good.game.hashTick());
        try t.expectEqual(crowd, good.game.crowd.?.hash());
    }
    // Cut short anywhere, or not one at all.
    for (0..fine.items.len / 16) |i| {
        if (world_save.load(&good.game, fine.items[0 .. i * 16], null, .{})) |_| return error.Loaded else |_| {}
    }
    try t.expectError(error.NotASave, world_save.load(&good.game, "not a save, however long it goes on for, and it goes on for more than seventy-two bytes", null, .{}));
    _ = try world_save.load(&good.game, fine.items, null, .{});
}

test "belfry records: one that is wrong is left out, and the rest stay in order" {
    var b: Bench = undefined;
    try b.init(
        \\lift belfry:lift.bad {
        \\    model belfry:model.none
        \\    position { x 0  y 0  z 0 }
        \\    half_extents { x 0  y 1  z 1 }
        \\    rise 4  speed 1  accelerate 1
        \\    levers []
        \\}
        \\sexton belfry:sexton.nowhere {
        \\    model belfry:model.none  set belfry:set.none  machine belfry:machine.none
        \\    waypoints []
        \\    pause 0.5  radius 0.3  height 1.8  speed 1.4  chase_speed 3
        \\    sight_range 6  sight_angle 1  lose_seconds 1  catch_distance 0.9
        \\}
        \\tide belfry:tide.other { start 100  stages [] }
    );
    defer b.deinit();
    try t.expectEqual(@as(usize, 1), b.game.records.lifts.len);
    try t.expectEqual(@as(usize, 1), b.game.records.sextons.len);
    try t.expectEqual(@as(f32, -1), b.game.records.tide.?.start);
    try b.wait(1);
    try t.expectEqual(@as(f32, -1), b.game.things().rules.?.water);
}

test "belfry game: content read again keeps the game, and nothing solid is left over" {
    var b: Bench = undefined;
    try b.init("");
    defer b.deinit();
    const g = &b.game;
    try b.wait(100);
    const before = g.hashTick();
    const bodies = g.collision.bodyCount();
    const places = [_]u32{ g.keeperBody().index, g.lifts[0].index, g.blocks[0].index };
    // Not a number of times that would bring three swapped handles round again.
    for (0..4) |_| {
        // As rules that were changed do, which has the body made again.
        g.body.records.rules.?.reach += 1;
        try g.refresh(&b.shared.store, null, dt);
    }
    // Ties go by handle, so each has its old place.
    try t.expectEqual(places, [_]u32{ g.keeperBody().index, g.lifts[0].index, g.blocks[0].index });
    try t.expectEqual(before, g.hashTick());
    try t.expectEqual(bodies, g.collision.bodyCount());
    try b.wait(10);
}

test "belfry game: angles turn the short way and stay in one turn" {
    try t.expectApproxEqAbs(@as(f32, -3.1), game_mod.turnToward(3.1, -3.0, 0.1), 0.02);
    try t.expectApproxEqAbs(@as(f32, 0.5), game_mod.turnToward(0, 0.5, 1), 1e-6);
    try t.expect(game_mod.direction(0).eql(.init(0, 0, -1)));
    try t.expectApproxEqAbs(@as(f32, 1.2), game_mod.yawOf(game_mod.direction(1.2)), 1e-6);
}
