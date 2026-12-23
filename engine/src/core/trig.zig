//! Sine and cosine written out, so a result depends on the binary's arithmetic and not on
//! which math library it linked.
//!
//! `@sin` and `@cos` lower to whatever `sinf` a binary resolves: Zig's compiler runtime in one
//! build, the platform's libm in another (`public3d.md` §10's Step 5 math-pin correction, where
//! the walker's pin had to accept two variants). Anything pinned by hash uses this instead: it
//! uses only `+`, `−`, `×` and `floor` in `f64`, each exactly rounded by IEEE 754, so the same
//! inputs give the same bits in every optimization mode. It is the same reasoning as `core.rng`
//! owning its algorithm. Particles (M29) and the Vorbis decoder's window and twiddles (M30,
//! `music.md` §3.3) use it; M29 wrote it in `particles`, and M30 moved it here unchanged.

const std = @import("std");

/// `sin(2π·turns)` and `cos(2π·turns)` for any finite `turns`.
pub fn sinCosTurns(turns: f64) [2]f64 {
    // The nearest quarter turn, and the remainder within an eighth of a turn of it.
    const t = turns - @floor(turns);
    const quarter = @floor(t * 4 + 0.5);
    const r = (t - quarter / 4) * (2 * std.math.pi);
    const s = sinSmall(r);
    const c = cosSmall(r);
    return switch (@as(u2, @intFromFloat(@mod(quarter, 4)))) {
        0 => .{ s, c },
        1 => .{ c, -s },
        2 => .{ -s, -c },
        3 => .{ -c, s },
    };
}

/// `sin(x)` and `cos(x)` in radians. Odd and even exactly, as the turns alone would not be for an
/// angle smaller than a turn can show beside one. NaN for what is not finite.
pub fn sinCos(radians: f64) [2]f64 {
    if (!std.math.isFinite(radians)) return @splat(std.math.nan(f64));
    const sc = sinCosTurns(@abs(radians) / (2 * std.math.pi));
    return .{ if (std.math.signbit(radians)) -sc[0] else sc[0], sc[1] };
}

/// The angle of `(x, y)` from +X, in `[-π, π]`, with C's answers for zeros and infinities.
///
/// The ratio is brought to `[0, 1]` by the octant and then to at most `tan(π/8)` by one step of the
/// tangent's own sum rule, where the series ends quickly. `+`, `−`, `×` and `÷` only.
pub fn atan2(y: f64, x: f64) f64 {
    if (std.math.isNan(x) or std.math.isNan(y)) return std.math.nan(f64);
    const ax = @abs(x);
    const ay = @abs(y);
    const steep = ay > ax;
    const small = if (steep) ax else ay;
    const large = if (steep) ay else ax;
    const ratio = if (std.math.isInf(small)) 1 else if (large == 0) 0 else small / large;
    var angle = atanUnit(ratio);
    if (steep) angle = std.math.pi / 2.0 - angle;
    if (std.math.signbit(x)) angle = std.math.pi - angle;
    return if (std.math.signbit(y)) -angle else angle;
}

fn atanUnit(ratio: f64) f64 {
    // tan(π/8), as near as it needs to be: either side of it gives the same angle.
    if (ratio <= 0.4142135623730950) return atanSmall(ratio);
    return std.math.pi / 4.0 + atanSmall((ratio - 1) / (ratio + 1));
}

/// Taylor series in Horner form for `|r| ≤ tan(π/8)`: the first omitted term is below 1e-17.
fn atanSmall(r: f64) f64 {
    const x = r * r;
    var p: f64 = 0;
    comptime var k: comptime_int = 41;
    inline while (k >= 3) : (k -= 2) p = x * (1.0 / @as(f64, k) - p);
    return r * (1 - p);
}

/// Taylor series in Horner form for `|r| ≤ π/4`: the first omitted term is below 1e-17.
fn sinSmall(r: f64) f64 {
    const x = r * r;
    var p: f64 = 1 - x / 342;
    p = 1 - x / 272 * p;
    p = 1 - x / 210 * p;
    p = 1 - x / 156 * p;
    p = 1 - x / 110 * p;
    p = 1 - x / 72 * p;
    p = 1 - x / 42 * p;
    p = 1 - x / 20 * p;
    p = 1 - x / 6 * p;
    return r * p;
}

fn cosSmall(r: f64) f64 {
    const x = r * r;
    var p: f64 = 1 - x / 306;
    p = 1 - x / 240 * p;
    p = 1 - x / 182 * p;
    p = 1 - x / 132 * p;
    p = 1 - x / 90 * p;
    p = 1 - x / 56 * p;
    p = 1 - x / 30 * p;
    p = 1 - x / 12 * p;
    p = 1 - x / 2 * p;
    return p;
}

test "the written-out sine and cosine agree with std to f64 rounding" {
    var i: i32 = -2000;
    while (i <= 2000) : (i += 1) {
        const turns = @as(f64, @floatFromInt(i)) / 997.0;
        const sc = sinCosTurns(turns);
        const angle = turns * 2 * std.math.pi;
        try std.testing.expectApproxEqAbs(@sin(angle), sc[0], 1e-14);
        try std.testing.expectApproxEqAbs(@cos(angle), sc[1], 1e-14);
    }
    try std.testing.expectEqual([2]f64{ 0, 1 }, sinCosTurns(0));
    try std.testing.expectEqual([2]f64{ 1, 0 }, sinCosTurns(0.25));
    try std.testing.expectEqual([2]f64{ 0, 1 }, sinCosTurns(3));
}

test "radians, and the angles of points, agree with std to f64 rounding" {
    var i: i32 = -3000;
    while (i <= 3000) : (i += 1) {
        const x = @as(f64, @floatFromInt(i)) / 311.0;
        const sc = sinCos(x);
        try std.testing.expectApproxEqAbs(@sin(x), sc[0], 1e-15 * (1 + @abs(x)));
        try std.testing.expectApproxEqAbs(@cos(x), sc[1], 1e-15 * (1 + @abs(x)));
        const back = sinCos(-x);
        try std.testing.expectEqual(-sc[0], back[0]);
        try std.testing.expectEqual(sc[1], back[1]);
        var j: i32 = -40;
        while (j <= 40) : (j += 1) {
            const y = @as(f64, @floatFromInt(j)) / 7.0;
            const want = std.math.atan2(y, x);
            try std.testing.expectApproxEqRel(want, atan2(y, x), 6e-16);
        }
    }
    try std.testing.expectEqual(@as(f64, 1e-300), atan2(1e-300, 1));
    try std.testing.expectApproxEqRel(@as(f64, 1e-300), sinCos(1e-300)[0], 1e-15);
}

test "the angles that have no ratio are the ones C gives" {
    const inf = std.math.inf(f64);
    const pi = std.math.pi;
    const cases = [_][3]f64{
        .{ 0, 1, 0 },            .{ -0.0, 1, -0.0 },           .{ 0, 0, 0 },                   .{ -0.0, 0, -0.0 },
        .{ 0, -1, pi },          .{ -0.0, -1, -pi },           .{ 0, -0.0, pi },               .{ -0.0, -0.0, -pi },
        .{ 1, 0, pi / 2.0 },     .{ -1, 0, -pi / 2.0 },        .{ 1, -0.0, pi / 2.0 },         .{ inf, 5, pi / 2.0 },
        .{ -inf, 5, -pi / 2.0 }, .{ 5, inf, 0 },               .{ 5, -inf, pi },               .{ -5, -inf, -pi },
        .{ inf, inf, pi / 4.0 }, .{ inf, -inf, 3 * pi / 4.0 }, .{ -inf, -inf, -3 * pi / 4.0 }, .{ 1, 1, pi / 4.0 },
    };
    for (cases) |case| {
        const got = atan2(case[0], case[1]);
        try std.testing.expectEqual(case[2], got);
        try std.testing.expectEqual(std.math.signbit(case[2]), std.math.signbit(got));
    }
    const nan = std.math.nan(f64);
    for ([_][2]f64{ .{ nan, 1 }, .{ 1, nan } }) |case| try std.testing.expect(std.math.isNan(atan2(case[0], case[1])));
    for ([_]f64{ nan, inf, -inf }) |x| try std.testing.expect(std.math.isNan(sinCos(x)[0]) and std.math.isNan(sinCos(x)[1]));
    try std.testing.expectEqual(@as(f64, 1), sinCos(1e300)[1]);
}

test "every bit of both is pinned, whatever compiled them and for whatever machine" {
    var hash = std.hash.Wyhash.init(0);
    var i: i32 = -1500;
    while (i <= 1500) : (i += 1) {
        const x = @as(f64, @floatFromInt(i)) / 97.0;
        var j: i32 = -12;
        while (j <= 12) : (j += 1) hash.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, @bitCast(atan2(@as(f64, @floatFromInt(j)) / 5.0, x)))));
        for (sinCos(x)) |value| hash.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, @bitCast(value))));
    }
    try std.testing.expectEqual(@as(u64, 13963401523790498094), hash.final());
}
