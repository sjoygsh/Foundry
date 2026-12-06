//! §3's measurement, which needs a person (`docs/design/input.md` §13, M45 Steps 9 and 10): what a
//! moving mouse delivers under capture in each mode. Shared by `native_window.zig`, whose window
//! draws nothing, and `vulkan_window.zig`, whose window clears each frame. A Wayland compositor
//! never maps a window that has not drawn (Step 10 found the first on GNOME), so there the
//! measurement runs from the Vulkan tests.
//!
//! A window opens. A click (or Enter) in it takes the pointer, and the person sweeps the mouse the
//! same way three times, `raw`, `system`, then `raw` again, pressing Space after each. The second
//! `raw` sweep shows how alike a person's sweeps are, so the `system` ratio can be read against it.
//! Escape abandons the run. Printed: each sweep's unit, travel and net motion, and the ratios;
//! nothing about the machine.

const std = @import("std");
const platform = @import("platform");

const testing = std.testing;
const Platform = platform.Platform;

/// The minutes `FOUNDRY_MOTION_MINUTES` gives a person, or a skip when it is not set.
pub fn minutes() !u32 {
    const text = std.testing.environ.getAlloc(testing.allocator, "FOUNDRY_MOTION_MINUTES") catch |err| switch (err) {
        error.EnvironmentVariableMissing => return error.SkipZigTest,
        else => return err,
    };
    defer testing.allocator.free(text);
    const value = std.fmt.parseInt(u32, text, 10) catch return error.InvalidMotionMinutes;
    if (value == 0 or value > 60) return error.InvalidMotionMinutes;
    return value;
}

/// Whether this process's window system is Wayland: SDL picks it unless the session says X11.
pub fn onWayland() bool {
    const text = std.testing.environ.getAlloc(testing.allocator, "XDG_SESSION_TYPE") catch return false;
    defer testing.allocator.free(text);
    return std.mem.eql(u8, text, "wayland");
}

/// One sweep of the motion measurement, summed while the pointer is held.
const Sweep = struct {
    mode: platform.MotionMode,
    /// Moving frames by the unit they reported.
    counts_frames: u32 = 0,
    points_frames: u32 = 0,
    travel_x: f64 = 0,
    travel_y: f64 = 0,
    net_x: f64 = 0,
    net_y: f64 = 0,
    captures: u32 = 0,
    lost: u32 = 0,
    began_ns: i96 = 0,
    ended_ns: i96 = 0,

    /// The unit most of its moving frames reported.
    fn unit(self: Sweep) platform.MotionUnit {
        return if (self.counts_frames > self.points_frames) .counts else .points;
    }
    /// How many moving frames reported the other unit.
    fn other(self: Sweep) u32 {
        return @min(self.counts_frames, self.points_frames);
    }
};

/// Runs the three sweeps in `w`, calling `drawer.frame()` once a loop after the input is read,
/// so a window that must draw to be shown keeps drawing; it must not pump events itself.
pub fn measure(p: *Platform, w: platform.WindowHandle, limit: u32, drawer: anytype) !void {
    const raw_unit: platform.MotionUnit = if (p.raw_motion_available) .counts else .points;
    var sweeps = [_]Sweep{ .{ .mode = .raw }, .{ .mode = .system }, .{ .mode = .raw } };
    const deadline = p.now().ns + @as(i96, limit) * 60 * std.time.ns_per_s;
    std.debug.print("motion-test: waiting up to {d} minute(s) for three sweeps in the window\n", .{limit});

    var title_buf: [192]u8 = undefined;
    for (&sweeps, 0..) |*sweep, i| {
        p.setCapturedMotion(sweep.mode);
        const title = try std.fmt.bufPrint(&title_buf, "Foundry motion {d} of 3 ({t}): click, sweep edge to edge and back 5 times at an even pace, then Space (Esc quits)", .{ i + 1, sweep.mode });
        try p.setWindowTitle(w, title);
        var held = false;
        while (true) {
            if (p.now().ns > deadline) {
                p.setPointerCapture(w, false) catch {};
                std.debug.print("motion-test: sweep {d} was not finished within {d} minute(s)\n", .{ i + 1, limit });
                return error.Timeout;
            }
            p.pumpEvents();
            while (p.nextEvent()) |_| {}
            const snap = p.captureInput();
            if (snap.wasPressed(.escape)) {
                p.setPointerCapture(w, false) catch {};
                std.debug.print("motion-test: abandoned at sweep {d}\n", .{i + 1});
                return error.MotionAbandoned;
            }
            if (held and !snap.mouse.captured) {
                // Focus went elsewhere, which always ends a capture; a click takes it back.
                held = false;
                sweep.lost += 1;
                try p.setWindowTitle(w, "Foundry motion: the pointer was let go; click to carry on");
            }
            if (!held) {
                if (snap.focused and (snap.mouse.wasPressed(.left) or snap.wasPressed(.enter))) {
                    try p.setPointerCapture(w, true);
                    held = true;
                    sweep.captures += 1;
                    if (sweep.began_ns == 0) sweep.began_ns = p.now().ns;
                    try p.setWindowTitle(w, title);
                }
            } else if (snap.mouse.captured) {
                const m = snap.mouse.motion;
                if (m.x != 0 or m.y != 0) {
                    switch (snap.mouse.motion_unit) {
                        .counts => sweep.counts_frames += 1,
                        .points => sweep.points_frames += 1,
                    }
                    sweep.travel_x += @abs(@as(f64, m.x));
                    sweep.travel_y += @abs(@as(f64, m.y));
                    sweep.net_x += m.x;
                    sweep.net_y += m.y;
                }
                if (snap.wasPressed(.space) and sweep.travel_x > 0) break;
            }
            try drawer.frame();
            std.Io.sleep(testing.io, .fromNanoseconds(2 * std.time.ns_per_ms), .awake) catch {};
        }
        sweep.ended_ns = p.now().ns;
        p.setPointerCapture(w, false) catch {};
        std.debug.print("motion-test: sweep {d} ({t}): unit {t}, {d} moving frame(s), {d} in another unit; travel x {d:.1} y {d:.1}, net x {d:.1} y {d:.1}; {d} capture(s), {d} lost; {d:.1} s\n", .{
            i + 1,
            sweep.mode,
            sweep.unit(),
            sweep.counts_frames + sweep.points_frames,
            sweep.other(),
            sweep.travel_x,
            sweep.travel_y,
            sweep.net_x,
            sweep.net_y,
            sweep.captures,
            sweep.lost,
            @as(f64, @floatFromInt(sweep.ended_ns - sweep.began_ns)) / std.time.ns_per_s,
        });
    }
    std.debug.print("motion-test: system travel is {d:.3} times the first raw sweep's; the second raw sweep is {d:.3} times the first\n", .{
        sweeps[1].travel_x / sweeps[0].travel_x, sweeps[2].travel_x / sweeps[0].travel_x,
    });
    // What Step 1 expects of this window system: counts in `raw` where the backend offers them,
    // points in `system` everywhere. A capture's first frame may carry the other unit once (Step
    // 1's rule for a change inside a frame), and no more.
    for (sweeps) |sweep| {
        try testing.expectEqual(if (sweep.mode == .raw) raw_unit else platform.MotionUnit.points, sweep.unit());
        try testing.expect(sweep.other() <= sweep.captures);
    }
}
