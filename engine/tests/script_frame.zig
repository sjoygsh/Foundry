//! M49 Step 2's exit (`docs/design/lua-3d.md` §5): a panel's button changes the game through a
//! message, and one recorded run hashes the same at three frame rates.
//!
//! The host is a real one with a real UI, and the script is an ordinary package in it. Its panel is
//! drawn once a frame, however many of those there are, and only what it sends reaches a tick.

const std = @import("std");
const core = @import("core");
const abi = @import("abi");
const script = @import("script");
const ui = @import("ui");
const saves = @import("script_saves.zig");

const testing = std.testing;
const gpa = testing.allocator;

const viewport: core.math.Rect = .init(0, 0, 640, 360);
const over: core.math.Vec2 = .init(112, 62);
const ticks = 30;

/// Counts and draws from its own generator every tick, and lights a lamp when it is told to. The
/// frame does as much as it can that would show if any of it reached the simulation.
const lamps =
    \\local seen = 0
    \\return {
    \\    state_version = 1,
    \\    init = function() return { rng = foundry.rng(7, 1), sum = 0, lit = 0, at = { x = 1 } } end,
    \\    update = function(state, step, own)
    \\        seen = seen + 1
    \\        assert(seen == step.tick)
    \\        own.last = step.tick
    \\        state.sum = state.sum + state.rng:next_u32() % 1000
    \\        for _, m in ipairs(step.messages) do
    \\            if m.name == "light" then
    \\                state.lit = state.lit + m.value.count
    \\                state.lit_at = step.tick
    \\                foundry.world_spawn("demo:lamp")
    \\            end
    \\        end
    \\    end,
    \\    frame = function(state, frame, own, view)
    \\        seen = seen + 1
    \\        view.frames = (view.frames or 0) + 1
    \\        view.noise = state.rng:next_u32() + view.frames * frame.delta
    \\        assert(own.last == nil or own.last > 0)
    \\        foundry.ui_begin_panel("lamps", { x = 100, y = 50, w = 200, h = 120 })
    \\        if foundry.ui_button("Light a lamp") then
    \\            assert(foundry.send("light", { count = 1 }))
    \\        end
    \\        foundry.ui_label("lit: " .. tostring(state.lit))
    \\        foundry.ui_end_panel()
    \\    end,
    \\}
;

const style: ui.Style = .{
    .font = .{ .cell = .init(8, 8) },
    .line_height = 14,
    .padding = .init(4, 4),
    .spacing = 2,
    .text = .white,
    .text_dim = .white,
    .surface = .black,
    .control = .white,
    .control_hot = .white,
    .control_active = .white,
    .accent = .white,
};

/// What a run was: a hash of the script's state after every tick, and of the world at its end.
const Run = struct { states: [ticks]u64, world: u64, lamps: usize, frames: u32 };

/// Three thirty-hertz frames' worth of clicking, at the ticks they begin on.
const Click = struct { hover: u64, press: u64, release: u64 };

/// `per` frames after every `every` ticks: 1 after 2 is 30 a second, 1 after 1 is 60, 3 is 180.
fn play(every: u64, per: u32, click: ?Click) !Run {
    var context: ui.Context = .init(gpa, style);
    defer context.deinit();
    var s: saves.Session = undefined;
    try s.initWith(saves.package_v1, lamps, 3, .{ .ui = &context });
    defer s.deinit();

    var run: Run = .{ .states = undefined, .world = 0, .lamps = 0, .frames = 0 };
    for (1..ticks + 1) |n| {
        s.tick(n, n);
        if (s.slot.status != .ready) std.debug.print("{s}\n", .{s.slot.message_buf[0..200]});
        try testing.expectEqual(script.Status.ready, s.slot.status);
        const state = (try s.manager.saveState(s.slot)).?;
        defer gpa.free(state.bytes);
        run.states[n - 1] = std.hash.Wyhash.hash(0, state.bytes);
        if (n % every != 0) continue;
        for (0..per) |i| {
            // An edge is in one frame and no other, as the platform reports it.
            const first = i == 0;
            const seen: ui.Input = if (click) |at|
                if (n < at.hover) .{} else if (n == at.press and first) .at(over, .pressed) else if (n == at.release and first) .at(over, .released) else if (n >= at.press and n < at.release) .at(over, .held) else .at(over, .up)
            else
                .{};
            run.frames += 1;
            context.begin(seen, viewport);
            s.host.frame(.{ .extent = .{ .x = 640, .y = 360 }, .delta = 1.0 / 60.0, .alpha = 0.5, .index = run.frames });
            context.end();
            try testing.expect(context.list.commands.items.len >= 3);
        }
    }
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try s.save(&bytes);
    run.world = std.hash.Wyhash.hash(0, bytes.items);
    run.lamps = s.world.entityCount();
    return run;
}

test "a button in a panel changes the game by a message, the same at 30, 60 and 180 frames a second" {
    const click: Click = .{ .hover = 8, .press = 10, .release = 12 };
    const slow = try play(2, 1, click);
    const even = try play(1, 1, click);
    const fast = try play(1, 3, click);
    try testing.expectEqual([3]u32{ 15, 30, 90 }, [3]u32{ slow.frames, even.frames, fast.frames });
    // The package's own entity and no other: one click, one lamp.
    try testing.expectEqual(@as(usize, 1), slow.lamps);
    try testing.expectEqualSlices(u64, &slow.states, &even.states);
    try testing.expectEqualSlices(u64, &slow.states, &fast.states);
    try testing.expectEqual(slow.world, even.world);
    try testing.expectEqual(slow.world, fast.world);

    // Without the click it is another game from the tick after the release, and only from there.
    const alone = try play(1, 3, null);
    try testing.expectEqual(@as(usize, 0), alone.lamps);
    try testing.expectEqualSlices(u64, alone.states[0..12], slow.states[0..12]);
    try testing.expect(alone.states[12] != slow.states[12]);
    try testing.expect(alone.world != slow.world);
}

test "a host that calls no frames runs the same package, whose panel is never drawn" {
    var context: ui.Context = .init(gpa, style);
    defer context.deinit();
    var s: saves.Session = undefined;
    try s.initWith(saves.package_v1, lamps, 3, .{});
    defer s.deinit();
    s.host.ui_context = &context;
    s.tick(1, 3);
    try testing.expectEqual(script.Status.ready, s.slot.status);
    context.begin(.{}, viewport);
    s.host.frame(.{ .extent = .{ .x = 640, .y = 360 }, .delta = 0.016 });
    context.end();
    try testing.expectEqual(@as(usize, 0), context.list.commands.items.len);
}
