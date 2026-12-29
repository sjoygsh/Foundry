//! The run's costs, copied from the engine's profiler and printed at exit (`second3d.md` §14.3).
//! Measurement only: nothing in a tick reads it.
const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const log = core.log.scoped(.belfry);

/// About nine minutes at 60 Hz. Large, so the host allocates it.
pub const Costs = struct {
    rows: [spans.len + 1][capacity]i64 = undefined,
    lens: [spans.len + 1]usize = @splat(0),
    scratch: [capacity]i64 = undefined,
    omitted: usize = 0,

    const capacity = 1 << 15;
    const Span = struct { name: []const u8, budget_ms: f64 };
    /// §14.3 has a budget for each of the two computers this is measured on, and the PC's processor is the slower.
    const slower = @import("builtin").os.tag == .windows;
    /// Open a scope by one of these names (`engine.beginScope`) and its line is printed.
    pub const spans = [_]Span{
        .{ .name = "belfry.tick", .budget_ms = 1 },
        .{ .name = "belfry.body", .budget_ms = 0.25 },
        .{ .name = "belfry.figures", .budget_ms = if (slower) 0.5 else 0.25 },
        .{ .name = "belfry.corrections", .budget_ms = if (slower) 0.10 else 0.05 },
        .{ .name = "belfry.save", .budget_ms = if (slower) 12 else 8 },
        .{ .name = "audio", .budget_ms = 0.10 },
    };

    /// After `engine.endFrame`.
    pub fn add(self: *Costs, recorder: *const core.profile.Recorder) void {
        const frame = recorder.latest() orelse return;
        // Waiting for the display is not work, whichever call the platform waits in.
        var waiting: i64 = 0;
        var sums: [spans.len]?i64 = @splat(null);
        for (frame.spans) |span| {
            const name = recorder.nameOf(span.name);
            if (std.mem.eql(u8, name, "render.acquire") or std.mem.eql(u8, name, "render.present")) waiting += span.durationNs();
            for (spans, &sums) |wanted, *sum| if (std.mem.eql(u8, name, wanted.name)) {
                sum.* = (sum.* orelse 0) + span.durationNs();
            };
        }
        self.push(0, frame.total_ns - waiting);
        for (sums, 1..) |sum, i| if (sum) |ns| self.push(i, ns);
    }

    /// What `meter` read in the frame, which is then forgotten.
    pub fn take(self: *Costs, meter: *Meter) void {
        inline for (spans, 1..) |span, row| {
            if (comptime std.mem.eql(u8, span.name, "belfry.body")) if (meter.body) |ns| self.push(row, ns);
            if (comptime std.mem.eql(u8, span.name, "belfry.corrections")) if (meter.corrections) |ns| self.push(row, ns);
        }
        meter.body = null;
        meter.corrections = null;
    }

    fn push(self: *Costs, row: usize, ns: i64) void {
        if (self.lens[row] == capacity) {
            self.omitted += 1;
            return;
        }
        self.rows[row][self.lens[row]] = ns;
        self.lens[row] += 1;
    }

    pub fn report(self: *Costs) void {
        self.line(0, .{ .name = "frame work (no pacing sleep, image acquire or present)", .budget_ms = 16.67 });
        for (spans, 1..) |span, i| if (self.lens[i] != 0) self.line(i, span);
        if (self.omitted != 0) log.info("cost collection: {d} past the {d}-frame bound", .{ self.omitted, capacity });
    }

    fn line(self: *Costs, row: usize, span: Span) void {
        const s = core.profile.summarise(self.rows[row][0..self.lens[row]], &self.scratch);
        log.info("cost {s}: {d} frames, median {d:.4}ms p95 {d:.4}ms; budget {d:.2}ms", .{ span.name, s.count, ms(s.median_ns), ms(s.p95_ns), span.budget_ms });
    }
};

/// Times what is too deep in a tick for the engine's scopes. The host gives one to a game that is played
/// in a window; no other game has one, and what it reads goes nowhere but the report.
pub const Meter = struct {
    os: *platform.Os,
    /// The keeper's move, over the frame's ticks.
    body: ?i64 = null,
    /// Feet, aims and hands, of the frame's costliest figure.
    corrections: ?i64 = null,

    pub fn start(meter: ?*const Meter) u64 {
        return if (meter) |m| m.os.monotonicNanos() else 0;
    }
    pub fn stopBody(meter: ?*Meter, started: u64) void {
        if (meter) |m| m.body = (m.body orelse 0) + @as(i64, @intCast(m.os.monotonicNanos() -| started));
    }
    pub fn stopCorrections(meter: ?*Meter, started: u64) void {
        if (meter) |m| m.corrections = @max(m.corrections orelse 0, @as(i64, @intCast(m.os.monotonicNanos() -| started)));
    }
};

fn ms(ns: i64) f64 {
    return @as(f64, @floatFromInt(ns)) / core.time.ns_per_ms;
}

test "belfry: a frame's cost leaves out its waiting, and sums a span opened twice" {
    const t = std.testing;
    var recorder = try core.profile.Recorder.init(t.allocator, .{ .history = 1 });
    defer recorder.deinit(t.allocator);
    recorder.beginFrame(0, .{ .ns = 0 });
    for ([_]struct { []const u8, i64, i64 }{ .{ "belfry.tick", 1, 4 }, .{ "belfry.tick", 5, 9 }, .{ "render.acquire", 9, 12 }, .{ "render.present", 12, 14 } }) |s| {
        recorder.open(s[0], .{ .ns = s[1] });
        recorder.close(.{ .ns = s[2] });
    }
    recorder.endFrame(.{ .ns = 20 });
    const costs = try t.allocator.create(Costs);
    defer t.allocator.destroy(costs);
    costs.* = .{};
    for (0..Costs.capacity + 1) |_| costs.add(&recorder);
    try t.expectEqual(@as(i64, 15), costs.rows[0][0]);
    try t.expectEqual(@as(i64, 7), costs.rows[1][0]);
    try t.expectEqual(@as(usize, 0), costs.lens[2]);
    try t.expectEqual(@as(usize, 2), costs.omitted);
}
