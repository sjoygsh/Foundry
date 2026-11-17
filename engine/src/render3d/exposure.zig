//! `render3d.Exposure` — automatic exposure as a value the game owns and steps
//! (`docs/design/tone.md` §5.2, ADR-0092).
//!
//! ```zig
//! var exposure = render3d.Exposure.init(tone.exposure.?);
//! // each frame:
//! exposure.step(renderer.measurement(), dt);
//! view.exposure_ev100 = exposure.ev100();
//! ```
//!
//! **The renderer measures; the game adapts.** The renderer holds no clock, so this value does,
//! through the `dt` its owner passes, as `nav.Crowd` and `anim.Player` do. A test steps it with
//! fixed `dt` and gets the same EV every time; two cameras have two of them.
//!
//! **Presentation only.** Nothing it answers reaches a simulation.

const std = @import("std");
const core = @import("core");
const asset = @import("asset");
const tone = @import("tone.zig");

const exp2 = core.math.exp.exp2;

/// log2(e), to turn `e^(−k)` into `2^(−k · log2 e)` with `core`'s own `exp2` (I9).
const log2_e: f32 = 1.4426950408889634;

pub const Exposure = struct {
    settings: asset.tone.Exposure,
    current: f32,

    pub fn init(settings: asset.tone.Exposure) Exposure {
        return .{ .settings = settings, .current = settings.ev100 };
    }

    /// The EV100 the next frame uses.
    pub fn ev100(self: Exposure) f32 {
        return self.current;
    }

    /// Where a measurement would take it: the metered EV100 less the compensation, within the
    /// record's range.
    pub fn target(self: Exposure, measured: tone.Measurement) f32 {
        return std.math.clamp(measured.ev100 - self.settings.compensation, self.settings.min_ev100, self.settings.max_ev100);
    }

    /// Moves toward the measurement's target, exponentially in EV: `ev += (target − ev) ·
    /// (1 − e^(−speed · dt))`. A darker scene (a lower target) brightens the picture at
    /// `speed_up`; a brighter one darkens it at `speed_down`. A fixed record never moves; no
    /// measurement, a non-finite one, or a `dt` that is not a positive finite number holds.
    pub fn step(self: *Exposure, measured: ?tone.Measurement, dt: f32) void {
        if (self.settings.mode == .fixed) return;
        const m = measured orelse return;
        if (!std.math.isFinite(m.ev100) or !std.math.isFinite(dt) or dt <= 0) return;
        const goal = self.target(m);
        const speed = if (goal < self.current) self.settings.speed_up else self.settings.speed_down;
        const blend = 1 - exp2(-speed * dt * log2_e);
        self.current += (goal - self.current) * blend;
    }

    /// Jumps, for a cut or a load, within the record's range.
    pub fn reset(self: *Exposure, ev: f32) void {
        if (!std.math.isFinite(ev)) return;
        self.current = std.math.clamp(ev, self.settings.min_ev100, self.settings.max_ev100);
    }
};

const testing = std.testing;

const auto: asset.tone.Exposure = .{ .mode = .auto, .ev100 = 12, .min_ev100 = 3, .max_ev100 = 15, .speed_up = 3, .speed_down = 1 };

fn at(ev: f32) tone.Measurement {
    return .{ .ev100 = ev, .frame = 0 };
}

test "a fixed exposure never moves, and an automatic one starts at its ev100" {
    var fixed = Exposure.init(.{ .ev100 = 6 });
    fixed.step(at(12), 1);
    try testing.expectEqual(@as(f32, 6), fixed.ev100());
    try testing.expectEqual(@as(f32, 12), Exposure.init(auto).ev100());
}

test "adaptation follows its exponential, faster brightening than darkening" {
    var e = Exposure.init(auto);
    // One second toward a darker scene at speed 3: 1 − e^−3 of the way.
    e.step(at(6), 1);
    try testing.expectApproxEqAbs(@as(f32, 12 - 6 * (1 - @exp(@as(f32, -3)))), e.ev100(), 1e-4);
    var up = Exposure.init(auto);
    var down = Exposure.init(auto);
    up.step(at(9), 0.5);
    down.step(at(15), 0.5);
    try testing.expect(12 - up.ev100() > down.ev100() - 12);
    // Many small steps settle on the target.
    var settle = Exposure.init(auto);
    for (0..600) |_| settle.step(at(8), 1.0 / 60.0);
    try testing.expectApproxEqAbs(@as(f32, 8), settle.ev100(), 1e-3);
}

test "the target is clamped and compensated, and bad input holds" {
    var e = Exposure.init(.{ .mode = .auto, .ev100 = 10, .min_ev100 = 3, .max_ev100 = 15, .compensation = 1 });
    try testing.expectEqual(@as(f32, 15), e.target(at(20)));
    try testing.expectEqual(@as(f32, 3), e.target(at(-5)));
    try testing.expectEqual(@as(f32, 9), e.target(at(10)));
    e.step(null, 1);
    e.step(at(std.math.nan(f32)), 1);
    e.step(at(5), 0);
    e.step(at(5), -1);
    e.step(at(5), std.math.inf(f32));
    try testing.expectEqual(@as(f32, 10), e.ev100());
    e.reset(40);
    try testing.expectEqual(@as(f32, 15), e.ev100());
    e.reset(std.math.nan(f32));
    try testing.expectEqual(@as(f32, 15), e.ev100());
}

test "a fixed sequence of measurements and steps folds to one pinned hash" {
    var e = Exposure.init(auto);
    var hasher = std.hash.Wyhash.init(0);
    var i: u32 = 0;
    while (i < 600) : (i += 1) {
        // A walk from a bright yard (EV 14) into a room (EV 7) and back, with a dropped frame.
        const scene: f32 = if (i < 200) 14 else if (i < 400) 7 else 13;
        const measured: ?tone.Measurement = if (i % 97 == 5) null else at(scene + @as(f32, @floatFromInt(i % 3)) * 0.1);
        e.step(measured, if (i % 50 == 0) 1.0 / 30.0 else 1.0 / 60.0);
        hasher.update(std.mem.asBytes(&e.current));
    }
    try testing.expectEqual(@as(u64, 0x7de02878d7dc7f92), hasher.final());
}
