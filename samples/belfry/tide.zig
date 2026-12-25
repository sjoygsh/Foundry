//! The tide (`docs/design/second3d.md` §3.1): the sea's height is worked out from the tick alone, so
//! nothing accumulates, and a save needs to hold no more than when it was.
const std = @import("std");
const records = @import("game_records.zig");

/// The first tick at or past `seconds`, at `dt` a tick.
pub fn ticksOf(seconds: f32, dt: f32) u64 {
    return @intFromFloat(@round(@as(f64, seconds) / @as(f64, dt)));
}

pub const Level = struct { water: f32, stage: u32 = 0, began: bool = false };

/// The sea at `tick`. `stage` is the latest to have begun, or 0 before any has, and `began` is
/// whether it began on this very tick. A stage that starts before the last has finished takes over
/// from wherever the water had got to.
pub fn at(tide: *const records.Tide, tick: u64, dt: f32) Level {
    var out: Level = .{ .water = tide.start };
    const stages = tide.stages.slice();
    for (stages, 0..) |stage, i| {
        const begins = ticksOf(stage.at, dt);
        if (tick < begins) break;
        const until = if (i + 1 < stages.len) @min(tick, ticksOf(stages[i + 1].at, dt)) else tick;
        const takes = ticksOf(stage.seconds, dt);
        const gone = until - @min(begins, until);
        const t: f64 = if (gone >= takes) 1 else @as(f64, @floatFromInt(gone)) / @as(f64, @floatFromInt(takes));
        out.water = if (t == 1) stage.level else @floatCast(out.water + (@as(f64, stage.level) - out.water) * t);
        out.stage = @intCast(i);
        out.began = begins == tick;
    }
    return out;
}

test "belfry tide: it waits, rises in stages, and holds between them" {
    const t = std.testing;
    var tide: records.Tide = .{ .start = -2, .stages = .{} };
    tide.stages.items[0] = .{ .at = 1, .level = 0, .seconds = 2 };
    tide.stages.items[1] = .{ .at = 5, .level = 4, .seconds = 1 };
    // Begun before the second has finished, from where it had got to.
    tide.stages.items[2] = .{ .at = 5.5, .level = 2, .seconds = 0 };
    tide.stages.len = 3;
    const dt: f32 = 1.0 / 60.0;
    try t.expectEqual(@as(f32, -2), at(&tide, 0, dt).water);
    try t.expectEqual(@as(f32, -2), at(&tide, 60, dt).water);
    try t.expect(at(&tide, 60, dt).began and !at(&tide, 61, dt).began);
    try t.expectApproxEqAbs(@as(f32, -1), at(&tide, 120, dt).water, 1e-5);
    try t.expectEqual(@as(f32, 0), at(&tide, 180, dt).water);
    try t.expectEqual(@as(f32, 0), at(&tide, 299, dt).water);
    try t.expectEqual(@as(u32, 1), at(&tide, 300, dt).stage);
    try t.expectApproxEqAbs(@as(f32, 2), at(&tide, 329, dt).water, 0.1);
    try t.expectEqual(@as(f32, 2), at(&tide, 330, dt).water);
    try t.expectEqual(@as(f32, 2), at(&tide, std.math.maxInt(u32), dt).water);
}
