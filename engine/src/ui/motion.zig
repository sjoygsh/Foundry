//! Values that move toward a target over time the caller gives (`game-ui.md` §6, ADR-0097).
//!
//! **Time is given, never read.** Each frame's `Input.dt` is the host's presentation time in
//! seconds, from its own frame clock, as `render3d.Exposure` is stepped (ADR-0092). The kernel
//! reads no clock, so nothing here can reach a tick (I9), and a `dt` of zero makes every value
//! jump to its target: tests and scripted runs stay exact, frame for frame.
//!
//! A store beside `state.Store`, keyed by `ui.Id` and swept the same way, because a value in
//! motion is a property of looking at a widget, like a scroll position, and has no other owner.
//! Nothing here is ever serialized.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Id = @import("id.zig").Id;
const state = @import("state.zig");

/// How a value travels between where it was and its target.
pub const Ease = enum {
    linear,
    /// Fast at first, settling into place: what a control's colour and a panel's arrival use.
    out_cubic,
    in_out_cubic,

    /// The fraction of the way travelled at `t` of the duration, `t` in 0 to 1. Exactly 0 at 0
    /// and exactly 1 at 1.
    pub fn at(self: Ease, t: f32) f32 {
        const x = std.math.clamp(t, 0, 1);
        return switch (self) {
            .linear => x,
            .out_cubic => blk: {
                const r = 1 - x;
                break :blk 1 - r * r * r;
            },
            .in_out_cubic => if (x < 0.5) 4 * x * x * x else blk: {
                const r = -2 * x + 2;
                break :blk 1 - r * r * r / 2;
            },
        };
    }
};

/// One value in motion.
pub const Entry = struct {
    value: f32 = 0,
    from: f32 = 0,
    target: f32 = 0,
    elapsed: f32 = 0,
    /// The frame described (`Context.serial`) this was last stepped in, so a value asked for
    /// twice in one frame moves once.
    stepped: u64 = 0,
    /// `Input.frame` when last asked for, for the sweep, as `state.State.touched`.
    touched: u64 = 0,
};

/// One step of a value: where it is, where it goes, how long the whole journey takes, and the
/// frame's time.
pub const Step = struct {
    start: f32,
    target: f32,
    seconds: f32,
    ease: Ease,
    dt: f32,
    serial: u64,
    frame: u64,
};

pub const Store = struct {
    entries: std.AutoHashMapUnmanaged(Id, Entry) = .empty,

    pub fn deinit(self: *Store, gpa: Allocator) void {
        self.entries.deinit(gpa);
        self.* = .{};
    }

    /// Step `id` toward `step.target` and return where it is now.
    ///
    /// Created at `step.start` the first time it is asked for. A new target starts a new journey
    /// from wherever the value is, so a control hovered and left halfway turns back smoothly. A
    /// `dt` or a duration that is zero, negative or not finite jumps to the target.
    ///
    /// **Never fails.** Under memory pressure the value is its target, which is the frame
    /// without motion and never a wrong one.
    pub fn step(self: *Store, gpa: Allocator, id: Id, s: Step) f32 {
        const found = self.entries.getOrPut(gpa, id) catch return s.target;
        const e = found.value_ptr;
        if (!found.found_existing) e.* = .{ .value = s.start, .from = s.start, .target = s.start };
        e.touched = s.frame;
        if (e.target != s.target) {
            e.from = e.value;
            e.target = s.target;
            e.elapsed = 0;
        }
        if (found.found_existing and e.stepped == s.serial) return e.value;
        e.stepped = s.serial;

        const moving = std.math.isFinite(s.dt) and s.dt > 0 and std.math.isFinite(s.seconds) and s.seconds > 0;
        if (!moving) {
            e.value = e.target;
            e.elapsed = 0;
            return e.value;
        }
        if (e.value == e.target) return e.value;
        e.elapsed += s.dt;
        const t = e.elapsed / s.seconds;
        e.value = if (t >= 1) e.target else e.from + (e.target - e.from) * s.ease.at(t);
        return e.value;
    }

    /// Forget `id`, so the next time it is asked for it starts again: how a popup opened a
    /// second time fades in a second time.
    pub fn forget(self: *Store, id: Id) void {
        _ = self.entries.remove(id);
    }

    pub fn peek(self: *const Store, id: Id) ?Entry {
        return self.entries.get(id);
    }

    pub fn count(self: *const Store) u32 {
        return self.entries.count();
    }

    /// Drops what nothing has asked for in `state.max_age` frames, on `state.sweep_interval`,
    /// as `state.Store.sweep` does and for the same reasons.
    pub fn sweep(self: *Store, frame: u64) void {
        if (frame == 0 or frame <= state.max_age) return;
        if (frame % state.sweep_interval != 0) return;
        const cutoff = frame - state.max_age;
        var victims: [64]Id = undefined;
        var found: usize = 0;
        var it = self.entries.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.touched >= cutoff) continue;
            victims[found] = e.key_ptr.*;
            found += 1;
            if (found == victims.len) break;
        }
        for (victims[0..found]) |id| _ = self.entries.remove(id);
    }
};

const testing = std.testing;

fn stepOf(start: f32, target: f32, dt: f32, serial: u64) Step {
    return .{ .start = start, .target = target, .seconds = 0.125, .ease = .linear, .dt = dt, .serial = serial, .frame = 0 };
}

test "every ease starts at zero and ends at one exactly" {
    for ([_]Ease{ .linear, .out_cubic, .in_out_cubic }) |e| {
        try testing.expectEqual(@as(f32, 0), e.at(0));
        try testing.expectEqual(@as(f32, 1), e.at(1));
        try testing.expectEqual(@as(f32, 1), e.at(7));
        try testing.expect(e.at(0.5) > 0 and e.at(0.5) < 1);
    }
    try testing.expect(Ease.out_cubic.at(0.25) > Ease.linear.at(0.25));
    try testing.expectEqual(@as(f32, 0.5), Ease.in_out_cubic.at(0.5));
}

test "a value reaches its target in its duration, and not before" {
    var store: Store = .{};
    defer store.deinit(testing.allocator);
    const id = Id.root.child("v");
    try testing.expectEqual(@as(f32, 0), store.step(testing.allocator, id, stepOf(0, 0, 0.03125, 1)));
    var serial: u64 = 2;
    var last: f32 = 0;
    for (0..3) |_| {
        const v = store.step(testing.allocator, id, stepOf(0, 1, 0.03125, serial));
        try testing.expect(v > last and v < 1);
        last = v;
        serial += 1;
    }
    try testing.expectEqual(@as(f32, 1), store.step(testing.allocator, id, stepOf(0, 1, 0.03125, serial)));
}

test "zero dt jumps, a frame steps once, and a new target turns back from where it is" {
    var store: Store = .{};
    defer store.deinit(testing.allocator);
    const id = Id.root.child("v");
    try testing.expectEqual(@as(f32, 1), store.step(testing.allocator, id, stepOf(0, 1, 0, 1)));

    const halfway = store.step(testing.allocator, id, stepOf(0, 0, 0.0625, 2));
    try testing.expectEqual(@as(f32, 0.5), halfway);
    // Asked again in the same frame, it does not move again.
    try testing.expectEqual(halfway, store.step(testing.allocator, id, stepOf(0, 0, 0.0625, 2)));
    // Back toward one from a half, over the whole duration again.
    const back = store.step(testing.allocator, id, stepOf(0, 1, 0.0625, 3));
    try testing.expectEqual(@as(f32, 0.75), back);
    // A duration that is not a number jumps.
    var bad = stepOf(0, 0, 0.0625, 4);
    bad.seconds = std.math.nan(f32);
    try testing.expectEqual(@as(f32, 0), store.step(testing.allocator, id, bad));
}

test "a forgotten value starts again, and an old one is swept" {
    var store: Store = .{};
    defer store.deinit(testing.allocator);
    const id = Id.root.child("v");
    _ = store.step(testing.allocator, id, stepOf(0, 1, 0, 1));
    store.forget(id);
    try testing.expectEqual(@as(?Entry, null), store.peek(id));
    try testing.expectEqual(@as(f32, 0.5), store.step(testing.allocator, id, stepOf(0, 1, 0.0625, 2)));

    const frame = state.sweep_interval * 4;
    store.sweep(frame);
    try testing.expectEqual(@as(u32, 0), store.count());
}
