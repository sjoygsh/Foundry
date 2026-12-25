//! Saving and loading a game (`docs/design/second3d.md` §3.3). The bytes are the world's `.fsav`, and a
//! slot carries them unread (`app.Slots`).
//!
//! **Taking a save also rebuilds the running game's derived state, on that tick, by the function a
//! load uses,** so the game that saved and one that loads it are the same at every tick after.
//!
//! **A save is untrusted:** players share them. It is read into a world of its own and checked there,
//! and only then put into the game's, so a wrong one is refused by name with the game left as it was.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const scene = @import("scene");
const state = @import("state.zig");
const records = @import("game_records.zig");
const crabs = @import("crabs.zig");
const game_mod = @import("game.zig");

const Allocator = std.mem.Allocator;
const Vec3 = core.math.Vec3;
const ContentId = core.ContentId;
const Game = game_mod.Game;
const log = core.log.scoped(.belfry);

/// Writes the world to the end of `out` and rebuilds what is not in it. Between ticks. `extras` is the
/// package set and the mods' storage. `NotInPlay` on the title or when it is over, since there is no
/// game to go back to. On an error `out` holds what it did.
pub fn take(game: *Game, extras: scene.save.Extras, out: *std.ArrayList(u8)) !void {
    switch (game.phase()) {
        .playing, .paused => {},
        else => return error.NotInPlay,
    }
    const start = out.items.len;
    errdefer out.shrinkRetainingCapacity(start);
    try game.world.saveWith(extras, out);
    try game.rebuild();
}

/// Why a save that is a whole `.fsav` is still not a game of this. Each is one thing wrong.
pub const Refusal = error{
    NoRules,
    NoKeeper,
    TwoKeepers,
    TwoRules,
    /// Neither playing nor paused, or no phase at all.
    WrongPhase,
    /// A slot past the last, or given twice.
    WrongSlot,
    /// A thing whose record is not in this content, or is not its slot's.
    WrongRecord,
    /// A record of this content with nothing in the save.
    MissingThing,
    /// A mode or a place with no such number.
    WrongMode,
    /// A number that is not finite, or outside what it can be.
    OutOfBounds,
    /// What is in hand, and what the weights say, do not agree.
    WrongCarry,
};

const RebuildError = @typeInfo(@typeInfo(@TypeOf(Game.rebuild)).@"fn".return_type.?).error_union.error_set;
pub const LoadError = Refusal || scene.SaveReadError || scene.RegisterError || scene.CreateError || scene.ComponentError || RebuildError || error{NoContent};

pub const Options = struct {
    limits: data.Limits = .default,
    /// The player chose to load a save made with other content (`second3d.md` §10): things whose
    /// record is gone are left out and a new record's thing starts where it does, in place of
    /// `WrongRecord`, `WrongSlot` for what only moved, and `MissingThing`.
    other_content: bool = false,
};

/// Puts a save in the game's world, over whatever it holds, and rebuilds the rest. `saved` receives the
/// package set and storage, and is the caller's to `deinit` either way.
///
/// After any error but `OutOfMemory` the game is as it was. The navigation mesh in use stays in use,
/// so a fresh game adopts its first before it loads.
pub fn load(game: *Game, bytes: []const u8, saved: ?*scene.save.Saved, options: Options) LoadError!scene.SaveSummary {
    if (game.records.rules == null) return error.NoContent;
    check(game, bytes, options) catch |err| {
        if (err != error.OutOfMemory) log.warn("save refused ({t})", .{err});
        return err;
    };
    const summary = try game.world.loadOver(bytes, options.limits, saved);
    if (options.other_content) try game.reconcile();
    game.arrivals +%= 1;
    try game.rebuild();
    return summary;
}

/// Everything `load` refuses, asked of a world made for the asking.
pub fn check(game: *const Game, bytes: []const u8, options: Options) LoadError!void {
    // Its own registry, so that a mod's types are skipped here and the game's world judges them.
    var schemas: data.Registry = .init(game.gpa, options.limits);
    defer schemas.deinit(game.gpa);
    var world: scene.World = .init(game.gpa, &schemas, game.world.limits);
    defer world.deinit();
    _ = try state.register(&world);
    _ = try world.enableAnimation();
    const summary = try world.load(bytes, options.limits);
    // A type of the game's that this build cannot read would load as things missing.
    if (summary.unmigrated_types != 0) log.warn("save: {d} component type(s) from a version with no way here", .{summary.unmigrated_types});
    try checkWorld(&world, &game.records, options.other_content);
}

fn checkWorld(world: *scene.World, content: *const records.Records, other: bool) Refusal!void {
    const rules = try only(state.Rules, world, error.NoRules, error.TwoRules);
    const keeper = try only(state.Keeper, world, error.NoKeeper, error.TwoKeepers);

    switch (std.enums.fromInt(state.Phase, rules.phase) orelse return error.WrongPhase) {
        .playing, .paused => {},
        else => return error.WrongPhase,
    }
    // The last tick that still counts exactly, and that any time in a record is short of.
    if (rules.tick > 1 << 48) return error.OutOfBounds;
    if (!std.math.isFinite(rules.water) or @abs(rules.water) > physics.shape.max_coordinate) return error.OutOfBounds;
    if (content.tide) |*t| if (rules.stage != 0 and rules.stage >= t.stages.len and !other) return error.OutOfBounds;

    try place(keeper.feet);
    try velocity(keeper.velocity);
    if (!keeper.up.isFinite() or @abs(keeper.up.length() - 1) > 1e-3) return error.OutOfBounds;
    if (!keeper.hold_normal.isFinite() or keeper.hold_normal.length() > 1 + 1e-3) return error.OutOfBounds;
    try place(keeper.hold_at);
    for ([_]f32{ keeper.yaw, keeper.look_yaw, keeper.look_pitch }) |a| try angle(a);
    try within(keeper.along, -1, 1000);
    try within(keeper.stride, 0, 1000);
    try counter(keeper.mode_ticks);
    try counter(keeper.air_ticks);
    const mode = std.enums.fromInt(state.Mode, keeper.mode) orelse return error.WrongMode;
    // The body feels for the edge along it.
    if ((mode == .hang or mode == .pull_up) and keeper.hold_normal.length() < 1 - 1e-3) return error.OutOfBounds;
    if (!other) {
        if (!keeper.hold.isNone() and !content.hasLadder(keeper.hold)) return error.WrongRecord;
        if (mode == .ladder and keeper.hold.isNone()) return error.WrongRecord;
    }

    try each(state.Weight, world, content.weights.slice(), other);
    try each(state.Block, world, content.blocks.slice(), other);
    try each(state.Lift, world, content.lifts.slice(), other);
    try each(state.Sexton, world, content.sextons.slice(), other);
    try each(state.Crab, world, content.crabs.slice(), other);

    var held: u32 = 0;
    var fitted: u32 = 0;
    var in_hand = false;
    var weights = world.queryOf(.{state.Weight});
    while (weights.next()) |m| {
        const w = m.get(state.Weight);
        try place(w.feet);
        try angle(w.yaw);
        switch (std.enums.fromInt(state.Place, w.place) orelse return error.WrongMode) {
            .lying => {},
            .carried => {
                held += 1;
                in_hand = in_hand or keeper.carrying != 0 and w.slot == keeper.carrying - 1;
            },
            .hoisted => fitted += 1,
        }
    }
    if (held != @intFromBool(keeper.carrying != 0) or (held != 0 and !in_hand)) return error.WrongCarry;
    if (fitted != rules.hoisted) return error.WrongCarry;
    // The bell rings for every weight, and a haul under way was offered only then.
    if (mode == .ring and !other and fitted != content.weights.len) return error.WrongCarry;

    var blocks = world.queryOf(.{state.Block});
    while (blocks.next()) |m| try place(m.get(state.Block).position);
    var lifts = world.queryOf(.{state.Lift});
    while (lifts.next()) |m| {
        const l = m.get(state.Lift);
        const record = recordOf(content.lifts.slice(), l.record) orelse continue;
        // `reconcile` brings them inside a record that was changed.
        try within(l.height, 0, if (other) 1e6 else record.rise);
        try within(@abs(l.speed), 0, if (other) 1e6 else record.speed);
        if (!other and l.target >= record.stops.len) return error.OutOfBounds;
    }
    var sextons = world.queryOf(.{state.Sexton});
    while (sextons.next()) |m| {
        const s = m.get(state.Sexton);
        const record = recordOf(content.sextons.slice(), s.record) orelse continue;
        if (std.enums.fromInt(state.SextonMode, s.mode) == null) return error.WrongMode;
        if (!other and s.waypoint >= record.waypoints.len) return error.OutOfBounds;
        try place(s.feet);
        try place(s.seen_at);
        try velocity(s.velocity);
        try angle(s.yaw);
        try within(s.stride, 0, 1000);
        try counter(s.mode_ticks);
        try counter(s.unseen_ticks);
        try counter(s.noticed_ticks);
    }
    var all_crabs = world.queryOf(.{state.Crab});
    while (all_crabs.next()) |m| {
        const c = m.get(state.Crab);
        if (std.enums.fromInt(crabs.Mode, c.mode) == null) return error.WrongMode;
        try place(c.feet);
        try place(c.goal);
        try velocity(c.velocity);
        try angle(c.yaw);
        try counter(c.mode_ticks);
    }
}

fn only(comptime T: type, world: *scene.World, none: Refusal, two: Refusal) Refusal!*T {
    var it = world.queryOf(.{T});
    const first = it.next() orelse return none;
    if (it.next() != null) return two;
    return first.get(T);
}

/// One thing for each record, in its record's slot.
fn each(comptime T: type, world: *scene.World, items: anytype, other: bool) Refusal!void {
    var have: [64]bool = @splat(false);
    var it = world.queryOf(.{T});
    while (it.next()) |m| {
        const c = m.get(T);
        if (other) {
            // Slots may have moved, and records gone. Two of one record are wrong all the same.
            const slot = for (items, 0..) |*item, i| {
                if (item.id.eql(c.record)) break i;
            } else continue;
            if (have[slot]) return error.WrongSlot;
            have[slot] = true;
            continue;
        }
        if (c.slot >= items.len or have[c.slot]) return error.WrongSlot;
        if (!items[c.slot].id.eql(c.record)) return error.WrongRecord;
        have[c.slot] = true;
    }
    if (!other) for (have[0..items.len]) |found| if (!found) return error.MissingThing;
}

fn recordOf(items: anytype, id: ContentId) ?*const std.meta.Elem(@TypeOf(items)) {
    for (items) |*item| if (item.id.eql(id)) return item;
    return null;
}

/// Leaves room about a point for the body that stands on it.
fn place(p: Vec3) Refusal!void {
    const room = 10;
    if (!physics.shape.positionValid(p)) return error.OutOfBounds;
    if (@max(@abs(p.x), @max(@abs(p.y), @abs(p.z))) > physics.shape.max_coordinate - room) return error.OutOfBounds;
}
fn velocity(v: Vec3) Refusal!void {
    if (!v.isFinite() or v.length() > 1000) return error.OutOfBounds;
}
fn angle(a: f32) Refusal!void {
    return within(a, -100_000, 100_000);
}
fn within(v: f32, min: f32, max: f32) Refusal!void {
    if (!std.math.isFinite(v) or v < min or v > max) return error.OutOfBounds;
}
/// Ticks something has gone on for: a year of them, and far from where adding one would overflow.
fn counter(ticks: u32) Refusal!void {
    if (ticks > 1 << 31) return error.OutOfBounds;
}
