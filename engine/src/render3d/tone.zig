//! The tone pass's CPU references (`docs/design/tone.md` §4, §5.1, §7, ADR-0092, ADR-0093):
//! AgX beside `lighting.toneMap`'s Neutral, the grade folded from a `foundry:color_grade`, the
//! display LUT's lookup, and the luminance measurement. The shaders of Steps 3 to 5 are held to
//! these by readbacks, as M22's are held to `lighting` (light.md §7.5).
//!
//! Pure functions of their arguments: no clock, no allocation, no GPU.

const std = @import("std");
const core = @import("core");
const asset = @import("asset");

const exp2 = core.math.exp.exp2;
const log2 = core.math.exp.log2;

// -- AgX (§4) -------------------------------------------------------------------------

/// AgX's inset matrix, linear Rec.709 into its working space, row-major. These are the
/// constants AgX publishes (Sobotka; as in Blender 4.0's configuration), cited rather than
/// derived: the insetting procedure that produced them is described only by code.
pub const agx_inset = [3][3]f32{
    .{ 0.842479062253094, 0.0784335999999992, 0.0792237451477643 },
    .{ 0.0423282422610123, 0.878468636469772, 0.0791661274605434 },
    .{ 0.0423756549057051, 0.0784336, 0.879142973793104 },
};
/// Its outset, the inverse, row-major.
pub const agx_outset = [3][3]f32{
    .{ 1.19687900512017, -0.0980208811401368, -0.0990297440797205 },
    .{ -0.0528968517574562, 1.15190312990417, -0.0989611768448433 },
    .{ -0.0529716355144438, -0.0980434501171241, 1.15107367264116 },
};
/// The log2 encoding's range, in absolute stops: mid grey 0.18 (−2.47) sits at 10 / 16.5 of it,
/// ten stops above the floor and 6.5 below the ceiling.
pub const agx_min_ev: f32 = -12.47393;
pub const agx_max_ev: f32 = 4.026069;

/// The sigmoid, Sobotka's hyperbolic form `t / (1 + t^p)^(1/p)` either side of a pivot, scaled
/// in closed form to pass through (0, 0) and (1, 1). The pivot's x is mid grey's encoding,
/// 10 / 16.5; its y, the slope and the two powers were fitted in a scratch script to the widely
/// published sixth-order fit of AgX's base curve, staying within 0.0042 of it on [0, 1].
pub const agx_pivot_x: f32 = 10.0 / 16.5;
pub const agx_pivot_y: f32 = 0.498;
pub const agx_slope: f32 = 2.0;
pub const agx_toe_power: f32 = 2.9;
pub const agx_shoulder_power: f32 = 3.0;
/// The curve's output is display-encoded at this gamma; it is undone into linear, so the
/// surface's sRGB encode finishes AgX as it finishes Neutral.
pub const agx_display_gamma: f32 = 2.2;

fn mul3(m: [3][3]f32, v: [3]f32) [3]f32 {
    return .{
        m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
        m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
        m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    };
}

fn powPositive(x: f32, e: f32) f32 {
    if (x <= 0) return 0;
    return exp2(e * log2(x));
}

/// One side's scale: the `a` for which `a · h(s · d / a)` is `r`.
fn sigmoidScale(d: f32, r: f32, p: f32) f32 {
    const sd = agx_slope * d;
    return sd / powPositive(powPositive(sd / r, p) - 1, 1 / p);
}

/// The sigmoid on an encoded value in [0, 1].
pub fn agxSigmoid(x_in: f32) f32 {
    const x = std.math.clamp(x_in, 0, 1);
    const above = x >= agx_pivot_x;
    const d = if (above) 1 - agx_pivot_x else agx_pivot_x;
    const r = if (above) 1 - agx_pivot_y else agx_pivot_y;
    const p = if (above) agx_shoulder_power else agx_toe_power;
    const a = sigmoidScale(d, r, p);
    const t = agx_slope * @abs(x - agx_pivot_x) / a;
    const h = t / powPositive(1 + powPositive(t, p), 1 / p);
    return if (above) agx_pivot_y + a * h else agx_pivot_y - a * h;
}

/// AgX on non-negative linear Rec.709, to linear output the surface's sRGB encode finishes.
pub fn agx(input: [3]f32) [3]f32 {
    const inset = mul3(agx_inset, .{ @max(input[0], 0), @max(input[1], 0), @max(input[2], 0) });
    var encoded: [3]f32 = undefined;
    for (inset, &encoded) |v, *e| {
        const stops = if (v <= 0) agx_min_ev else log2(v);
        e.* = agxSigmoid((std.math.clamp(stops, agx_min_ev, agx_max_ev) - agx_min_ev) / (agx_max_ev - agx_min_ev));
    }
    const out = mul3(agx_outset, encoded);
    var linear: [3]f32 = undefined;
    // The outset can leave display white; nothing is shown beyond it, so the reference stops
    // there as the surface does.
    for (out, &linear) |v, *l| l.* = powPositive(@min(v, 1), agx_display_gamma);
    return linear;
}

/// The frame's curve.
pub fn curve(which: asset.tone.Curve, input: [3]f32) [3]f32 {
    return switch (which) {
        .neutral => @import("lighting.zig").toneMap(input),
        .agx => agx(input),
    };
}

// -- The grade (§7.1) -------------------------------------------------------------------

/// Linear Rec.709 to CIE XYZ, D65.
const rgb_to_xyz = [3][3]f64{
    .{ 0.4124564, 0.3575761, 0.1804375 },
    .{ 0.2126729, 0.7151522, 0.0721750 },
    .{ 0.0193339, 0.1191920, 0.9503041 },
};
/// CIECAM02's chromatic adaptation space.
const cat02 = [3][3]f64{
    .{ 0.7328, 0.4296, -0.1624 },
    .{ -0.7036, 1.6975, 0.0061 },
    .{ 0.0030, 0.0136, 0.9834 },
};
/// D65's chromaticity.
pub const d65 = [2]f64{ 0.31271, 0.32902 };
/// How far a tint of 1 moves the white's `y`, magenta (+) toward lower `y`.
pub const tint_scale: f64 = 0.05;
/// Rec.709's luminance weights.
pub const luma = [3]f32{ 0.2126729, 0.7151522, 0.0721750 };
/// Mid grey, which contrast turns about.
pub const mid_grey: f32 = 0.18;

/// The Planckian locus's chromaticity at `kelvin`, 1667 to 25000, by Kang et al. (2002)'s cubic
/// fits.
pub fn planckian(kelvin: f64) [2]f64 {
    const t = std.math.clamp(kelvin, 1667, 25000);
    const t2 = t * t;
    const t3 = t2 * t;
    const x = if (t <= 4000)
        -0.2661239e9 / t3 - 0.2343589e6 / t2 + 0.8776956e3 / t + 0.179910
    else
        -3.0258469e9 / t3 + 2.1070379e6 / t2 + 0.2226347e3 / t + 0.240390;
    const x2 = x * x;
    const x3 = x2 * x;
    const y = if (t <= 2222)
        -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683
    else if (t <= 4000)
        -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867
    else
        3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483;
    return .{ x, y };
}

/// The white a grade adapts D65 to: D65 moved by the locus's own move from 6500 K, so 6500 K and
/// no tint are exactly the identity, and `y` lowered by the tint.
pub fn gradeWhite(temperature: f32, tint: f32) [2]f64 {
    const at = planckian(temperature);
    const base = planckian(6500);
    return .{ d65[0] + at[0] - base[0], d65[1] + at[1] - base[1] - tint_scale * @as(f64, tint) };
}

fn mul3d(a: [3][3]f64, b: [3][3]f64) [3][3]f64 {
    var out: [3][3]f64 = undefined;
    for (0..3) |i| for (0..3) |j| {
        out[i][j] = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
    };
    return out;
}

fn mulVec3d(m: [3][3]f64, v: [3]f64) [3]f64 {
    return .{
        m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
        m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
        m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    };
}

fn inverse3d(m: [3][3]f64) [3][3]f64 {
    const c00 = m[1][1] * m[2][2] - m[1][2] * m[2][1];
    const c01 = m[1][2] * m[2][0] - m[1][0] * m[2][2];
    const c02 = m[1][0] * m[2][1] - m[1][1] * m[2][0];
    const inv_det = 1 / (m[0][0] * c00 + m[0][1] * c01 + m[0][2] * c02);
    return .{
        .{ c00 * inv_det, (m[0][2] * m[2][1] - m[0][1] * m[2][2]) * inv_det, (m[0][1] * m[1][2] - m[0][2] * m[1][1]) * inv_det },
        .{ c01 * inv_det, (m[0][0] * m[2][2] - m[0][2] * m[2][0]) * inv_det, (m[0][2] * m[1][0] - m[0][0] * m[1][2]) * inv_det },
        .{ c02 * inv_det, (m[0][1] * m[2][0] - m[0][0] * m[2][1]) * inv_det, (m[0][0] * m[1][1] - m[0][1] * m[1][0]) * inv_det },
    };
}

fn xyzOfWhite(xy: [2]f64) [3]f64 {
    return .{ xy[0] / xy[1], 1, (1 - xy[0] - xy[1]) / xy[1] };
}

/// The white balance as one row-major matrix on linear Rec.709: von Kries in CAT02 from D65 to
/// `gradeWhite`, each white at luminance 1, so a grey keeps its luminance.
pub fn whiteBalance(temperature: f32, tint: f32) [3][3]f32 {
    const source = mulVec3d(cat02, xyzOfWhite(d65));
    const target = mulVec3d(cat02, xyzOfWhite(gradeWhite(temperature, tint)));
    var gain: [3][3]f64 = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } };
    for (0..3) |i| gain[i][i] = target[i] / source[i];
    const to_lms = mul3d(cat02, rgb_to_xyz);
    const m = mul3d(inverse3d(to_lms), mul3d(gain, to_lms));
    var out: [3][3]f32 = undefined;
    for (0..3) |i| for (0..3) |j| {
        out[i][j] = @floatCast(m[i][j]);
    };
    return out;
}

/// A `foundry:color_grade` folded for the pass: what the tone uniform carries (Step 3).
pub const Folded = struct {
    white_balance: [3][3]f32,
    contrast: f32,
    saturation: f32,
    slope: [3]f32,
    offset: [3]f32,
    power: [3]f32,

    pub const identity: Folded = fold(.{});
};

pub fn fold(grade: asset.tone.Grade) Folded {
    return .{
        .white_balance = whiteBalance(grade.temperature, grade.tint),
        .contrast = grade.contrast,
        .saturation = grade.saturation,
        .slope = grade.slope,
        .offset = grade.offset,
        .power = grade.power,
    };
}

/// The grade's scene-referred part on linear, exposed values, before the curve: white balance,
/// contrast about mid grey in log2, saturation about luminance, then ASC CDL's slope, offset and
/// power on values clamped at zero.
pub fn applyGrade(g: Folded, input: [3]f32) [3]f32 {
    var c = mul3(g.white_balance, input);
    for (&c) |*v| v.* = mid_grey * powPositive(@max(v.*, 0) / mid_grey, g.contrast);
    const y = luma[0] * c[0] + luma[1] * c[1] + luma[2] * c[2];
    for (&c) |*v| v.* = y + (v.* - y) * g.saturation;
    for (&c, 0..) |*v, i| v.* = powPositive(@max(v.* * g.slope[i] + g.offset[i], 0), g.power[i]);
    return c;
}

// -- The display LUT (§7.2) ---------------------------------------------------------------

pub fn srgbEncode(linear: f32) f32 {
    const v = std.math.clamp(linear, 0, 1);
    return if (v <= 0.0031308) v * 12.92 else 1.055 * powPositive(v, 1.0 / 2.4) - 0.055;
}

pub fn srgbDecode(encoded: f32) f32 {
    const v = std.math.clamp(encoded, 0, 1);
    return if (v <= 0.04045) v / 12.92 else powPositive((v + 0.055) / 1.055, 2.4);
}

/// Trilinear interpolation into a table at display coordinates in [0, 1].
pub fn lutTrilinear(lut: asset.color_lut.ColorLut, coord: [3]f32) [3]f32 {
    const top: f32 = @floatFromInt(lut.size - 1);
    var lo: [3]u32 = undefined;
    var hi: [3]u32 = undefined;
    var f: [3]f32 = undefined;
    for (0..3) |i| {
        const x = std.math.clamp(coord[i], 0, 1) * top;
        const base = @min(@floor(x), top);
        lo[i] = @intFromFloat(base);
        hi[i] = @min(lo[i] + 1, lut.size - 1);
        f[i] = x - base;
    }
    var out: [3]f32 = .{ 0, 0, 0 };
    for (0..8) |corner| {
        const cr = corner & 1 != 0;
        const cg = corner & 2 != 0;
        const cb = corner & 4 != 0;
        const w = (if (cr) f[0] else 1 - f[0]) * (if (cg) f[1] else 1 - f[1]) * (if (cb) f[2] else 1 - f[2]);
        const e = lut.entry(if (cr) hi[0] else lo[0], if (cg) hi[1] else lo[1], if (cb) hi[2] else lo[2]);
        for (&out, e) |*o, v| o.* += w * v;
    }
    return out;
}

/// The same lookup as the GPU makes it on the `d2` strip, `size²` wide and `size` high, blue
/// slices side by side (§7.2): a bilinear read in each of the two nearest slices at texel
/// centres, mixed by blue's fraction. Equal to `lutTrilinear` in exact arithmetic; the test holds
/// them together, which is what Step 3's shader is then held to.
pub fn lutStrip(lut: asset.color_lut.ColorLut, coord: [3]f32) [3]f32 {
    const size: f32 = @floatFromInt(lut.size);
    const top = size - 1;
    const b = std.math.clamp(coord[2], 0, 1) * top;
    const slice = @min(@floor(b), top);
    const next = @min(slice + 1, top);
    const fb = b - slice;
    // Texel-space coordinates within the strip, as `u · width - 0.5` would give them.
    const x = std.math.clamp(coord[0], 0, 1) * top;
    const y = std.math.clamp(coord[1], 0, 1) * top;
    const lower = bilinearStrip(lut, x + slice * size, y);
    const upper = bilinearStrip(lut, x + next * size, y);
    return .{
        lower[0] + (upper[0] - lower[0]) * fb,
        lower[1] + (upper[1] - lower[1]) * fb,
        lower[2] + (upper[2] - lower[2]) * fb,
    };
}

fn bilinearStrip(lut: asset.color_lut.ColorLut, x: f32, y: f32) [3]f32 {
    const width = lut.size * lut.size;
    const x0: u32 = @intFromFloat(@floor(x));
    const y0: u32 = @intFromFloat(@floor(y));
    const x1 = @min(x0 + 1, width - 1);
    const y1 = @min(y0 + 1, lut.size - 1);
    const fx = x - @floor(x);
    const fy = y - @floor(y);
    var out: [3]f32 = .{ 0, 0, 0 };
    inline for (.{ .{ x0, y0, (1 - fx) * (1 - fy) }, .{ x1, y0, fx * (1 - fy) }, .{ x0, y1, (1 - fx) * fy }, .{ x1, y1, fx * fy } }) |tap| {
        const e = stripTexel(lut, tap[0], tap[1]);
        for (&out, e) |*o, v| o.* += tap[2] * v;
    }
    return out;
}

fn stripTexel(lut: asset.color_lut.ColorLut, x: u32, y: u32) [3]f32 {
    return lut.entry(x % lut.size, y, x / lut.size);
}

/// The LUT applied as the pass applies it: the curve's linear output encoded to sRGB, looked
/// up, and decoded back to linear for the surface's hardware encode.
pub fn applyLut(lut: asset.color_lut.ColorLut, linear: [3]f32) [3]f32 {
    const looked = lutTrilinear(lut, .{ srgbEncode(linear[0]), srgbEncode(linear[1]), srgbEncode(linear[2]) });
    return .{ srgbDecode(looked[0]), srgbDecode(looked[1]), srgbDecode(looked[2]) };
}

/// The whole pass after the bloom mix, on one pre-exposed HDR value (§3).
pub fn tonePixel(which: asset.tone.Curve, grade: ?Folded, lut: ?asset.color_lut.ColorLut, hdr: [3]f32) [3]f32 {
    const graded = if (grade) |g| applyGrade(g, hdr) else hdr;
    const curved = curve(which, graded);
    return if (lut) |l| applyLut(l, curved) else curved;
}

// -- Bloom (§6) ----------------------------------------------------------------------------

/// At most this many levels, each half the last.
pub const bloom_max_levels: u32 = 6;
/// The chain stops before a level's side would fall below this.
pub const bloom_min_side: u32 = 8;

/// Level `level`'s size (1 is half the HDR target), halving with the floor.
pub fn bloomSize(width: u32, height: u32, level: u32) [2]u32 {
    return .{ width >> @intCast(level), height >> @intCast(level) };
}

/// How many levels a target of this size has: none below 16 texels a side.
pub fn bloomLevels(width: u32, height: u32) u32 {
    var n: u32 = 0;
    while (n < bloom_max_levels) : (n += 1) {
        const size = bloomSize(width, height, n + 1);
        if (size[0] < bloom_min_side or size[1] < bloom_min_side) break;
    }
    return n;
}

/// The widest texels the measurement reads (§5.1).
pub const measure_max_width: u32 = 128;

/// The chain index (0 is level 1) the measurement copies: the first no wider than
/// `measure_max_width`, or the smallest when none is. Only meaningful when `bloomLevels` is not 0.
pub fn measureLevel(width: u32, height: u32) u32 {
    const count = bloomLevels(width, height);
    var i: u32 = 0;
    while (i + 1 < count and bloomSize(width, height, i + 1)[0] > measure_max_width) : (i += 1) {}
    return i;
}

/// An image of linear RGB, row 0 first, as a bloom level holds it.
pub const Image = struct {
    width: u32,
    height: u32,
    texels: [][3]f32,

    pub fn init(gpa: std.mem.Allocator, width: u32, height: u32) !Image {
        const texels = try gpa.alloc([3]f32, @as(usize, width) * height);
        @memset(texels, .{ 0, 0, 0 });
        return .{ .width = width, .height = height, .texels = texels };
    }

    pub fn deinit(self: Image, gpa: std.mem.Allocator) void {
        gpa.free(self.texels);
    }

    pub fn at(self: Image, x: u32, y: u32) [3]f32 {
        return self.texels[@as(usize, y) * self.width + x];
    }

    /// A linear, clamp-to-edge read at `uv`, texel centres at `(i + 0.5) / size`, as the
    /// chain's sampler reads it.
    pub fn sample(self: Image, u: f32, v: f32) [3]f32 {
        const px = u * @as(f32, @floatFromInt(self.width)) - 0.5;
        const py = v * @as(f32, @floatFromInt(self.height)) - 0.5;
        const fx = px - @floor(px);
        const fy = py - @floor(py);
        const x0 = clampIndex(@floor(px), self.width);
        const x1 = clampIndex(@floor(px) + 1, self.width);
        const y0 = clampIndex(@floor(py), self.height);
        const y1 = clampIndex(@floor(py) + 1, self.height);
        var out: [3]f32 = .{ 0, 0, 0 };
        inline for (.{ .{ x0, y0, (1 - fx) * (1 - fy) }, .{ x1, y0, fx * (1 - fy) }, .{ x0, y1, (1 - fx) * fy }, .{ x1, y1, fx * fy } }) |tap| {
            for (&out, self.at(tap[0], tap[1])) |*o, value| o.* += tap[2] * value;
        }
        return out;
    }

    /// The sum of every texel's luminance times its area in level-0 texels.
    pub fn energy(self: Image, area: f32) f64 {
        var sum: f64 = 0;
        for (self.texels) |t| sum += lumaOf(t);
        return sum * area;
    }
};

fn clampIndex(i: f32, size: u32) u32 {
    if (i <= 0) return 0;
    const top: f32 = @floatFromInt(size - 1);
    return @intFromFloat(@min(i, top));
}

fn lumaOf(c: [3]f32) f32 {
    return luma[0] * c[0] + luma[1] * c[1] + luma[2] * c[2];
}

/// The 13-tap downsample at `uv` from `source` (Jimenez 2014): five 2×2 groups of bilinear
/// reads, the inner one weighted ½ and the four corners ⅛ each. With `karis`, the first level's,
/// each read within a group is weighted by `1 / (1 + luma)` and the group normalised (Karis's
/// average): a group's four reads cover four separate 2×2 blocks, so a lone blazing texel sits
/// in one read of each group and is outweighed by the other three.
pub fn bloomDownTexel(source: Image, u: f32, v: f32, karis: bool) [3]f32 {
    const tx = 1 / @as(f32, @floatFromInt(source.width));
    const ty = 1 / @as(f32, @floatFromInt(source.height));
    var taps: [13][3]f32 = undefined;
    const offsets = [13][2]f32{ .{ -2, -2 }, .{ 0, -2 }, .{ 2, -2 }, .{ -1, -1 }, .{ 1, -1 }, .{ -2, 0 }, .{ 0, 0 }, .{ 2, 0 }, .{ -1, 1 }, .{ 1, 1 }, .{ -2, 2 }, .{ 0, 2 }, .{ 2, 2 } };
    for (&taps, offsets) |*tap, o| tap.* = source.sample(u + o[0] * tx, v + o[1] * ty);
    // a b c / d e / f g h / i j / k l m, in that order.
    const groups = [5][4]u8{ .{ 3, 4, 8, 9 }, .{ 0, 1, 5, 6 }, .{ 1, 2, 6, 7 }, .{ 5, 6, 10, 11 }, .{ 6, 7, 11, 12 } };
    const weights = [5]f32{ 0.5, 0.125, 0.125, 0.125, 0.125 };
    var out: [3]f32 = .{ 0, 0, 0 };
    for (groups, weights) |group, base| {
        var sum: [3]f32 = .{ 0, 0, 0 };
        var total: f32 = 0;
        for (group) |g| {
            const w: f32 = if (karis) 1 / (1 + lumaOf(taps[g])) else 1;
            for (&sum, taps[g]) |*m, t| m.* += w * t;
            total += w;
        }
        for (&out, sum) |*o, m| o.* += base * m / total;
    }
    return out;
}

/// The 3×3 tent at `uv` from the smaller `source`, its taps `radius` of `source`'s texels apart.
pub fn bloomUpTexel(source: Image, u: f32, v: f32, radius: f32) [3]f32 {
    const tx = radius / @as(f32, @floatFromInt(source.width));
    const ty = radius / @as(f32, @floatFromInt(source.height));
    var out: [3]f32 = .{ 0, 0, 0 };
    for (0..3) |j| for (0..3) |i| {
        const w: f32 = @as(f32, if (i == 1) 2 else 1) * @as(f32, if (j == 1) 2 else 1) / 16;
        const tap = source.sample(u + (@as(f32, @floatFromInt(i)) - 1) * tx, v + (@as(f32, @floatFromInt(j)) - 1) * ty);
        for (&out, tap) |*o, t| o.* += w * t;
    };
    return out;
}

/// The whole chain over `hdr`: down to `bloomLevels`, then each level's tent added into the next
/// larger, ending at level 1, divided by the level count so a uniform frame blooms to itself.
/// What the tone pass mixes, at level 1's size; null when the target has no levels.
pub fn bloomChain(gpa: std.mem.Allocator, hdr: Image, radius: f32, karis: bool) !?Image {
    const count = bloomLevels(hdr.width, hdr.height);
    if (count == 0) return null;
    var levels: [bloom_max_levels]Image = undefined;
    var made: u32 = 0;
    defer for (levels[1..made]) |l| l.deinit(gpa);
    while (made < count) : (made += 1) {
        const size = bloomSize(hdr.width, hdr.height, made + 1);
        levels[made] = try Image.init(gpa, size[0], size[1]);
        const source = if (made == 0) hdr else levels[made - 1];
        fillLevel(levels[made], source, .down, karis and made == 0, radius);
    }
    var level = count - 1;
    while (level > 0) : (level -= 1) fillLevel(levels[level - 1], levels[level], .up, false, radius);
    const inverse = 1 / @as(f32, @floatFromInt(count));
    for (levels[0].texels) |*t| for (t) |*c| {
        c.* *= inverse;
    };
    return levels[0];
}

fn fillLevel(target: Image, source: Image, comptime direction: enum { down, up }, karis: bool, radius: f32) void {
    for (0..target.height) |y| for (0..target.width) |x| {
        const u = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(target.width));
        const v = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(target.height));
        const t = &target.texels[y * target.width + x];
        switch (direction) {
            .down => t.* = bloomDownTexel(source, u, v, karis),
            .up => for (t, bloomUpTexel(source, u, v, radius)) |*o, a| {
                o.* += a;
            },
        }
    };
}

/// The pass's first operation: energy moved from the frame into its glow, never added (§6).
pub fn bloomMix(hdr: [3]f32, bloom: [3]f32, strength: f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, hdr, bloom) |*o, h, b| o.* = h + (b - h) * strength;
    return out;
}

// -- The measurement (§5.1) --------------------------------------------------------------

/// Bins of the luminance histogram, and the EV100 range they cover.
pub const histogram_bins: u32 = 64;
pub const histogram_min_ev100: f32 = asset.tone.min_ev100;
pub const histogram_max_ev100: f32 = asset.tone.max_ev100;
/// Reflected-light calibration constant (ISO 2720), as in `EV100 = log2(L · 100 / K)`.
pub const calibration_k: f32 = 12.5;

pub fn ev100OfLuminance(luminance: f32) f32 {
    return log2(luminance * 100 / calibration_k);
}

pub fn luminanceOfEv100(ev: f32) f32 {
    return exp2(ev) * calibration_k / 100;
}

/// What a frame's measurement found.
pub const Measurement = struct {
    /// The metered mean, in EV100, of the luminance between the two percentiles.
    ev100: f32,
    /// The frame it was drawn in (`FrameContext.index`).
    frame: u64,

    pub fn luminance(self: Measurement) f32 {
        return luminanceOfEv100(self.ev100);
    }
};

pub const Metering = struct {
    low_percent: f32 = 50,
    high_percent: f32 = 95,
    centre_weight: f32 = 0,

    pub fn of(record: asset.tone.Exposure) Metering {
        return .{ .low_percent = record.low_percent, .high_percent = record.high_percent, .centre_weight = record.centre_weight };
    }
};

/// Meters `width × height` texels of pre-exposed RGB (as the chain level holds them), each
/// divided by `exposure_scale`, the scale that frame used, so they are absolute cd/m² again. A
/// texel that is not finite is skipped; black and anything below the range fall into the first
/// bin. Null when nothing was metered.
pub fn measure(texels: []const [3]f32, width: u32, height: u32, exposure_scale: f32, metering: Metering, frame: u64) ?Measurement {
    if (width == 0 or height == 0 or texels.len != @as(usize, width) * height) return null;
    if (!std.math.isFinite(exposure_scale) or exposure_scale <= 0) return null;
    var bins: [histogram_bins]f64 = @splat(0);
    // Each bin's weighted sum of EV, so a bin answers its own texels' mean, not its centre.
    var ev_sums: [histogram_bins]f64 = @splat(0);
    var total: f64 = 0;
    const span = histogram_max_ev100 - histogram_min_ev100;
    for (0..height) |y| for (0..width) |x| {
        const t = texels[y * width + x];
        if (!std.math.isFinite(t[0]) or !std.math.isFinite(t[1]) or !std.math.isFinite(t[2])) continue;
        const l = (luma[0] * @max(t[0], 0) + luma[1] * @max(t[1], 0) + luma[2] * @max(t[2], 0)) / exposure_scale;
        const ev = if (l > 0) ev100OfLuminance(l) else histogram_min_ev100;
        const position = std.math.clamp((ev - histogram_min_ev100) / span, 0, 1) * @as(f32, histogram_bins);
        const bin: u32 = @min(@as(u32, @intFromFloat(position)), histogram_bins - 1);
        const w = weightAt(x, y, width, height, metering.centre_weight);
        bins[bin] += w;
        ev_sums[bin] += w * std.math.clamp(ev, histogram_min_ev100, histogram_max_ev100);
        total += w;
    };
    if (total <= 0) return null;
    // The mean of each bin's own mean EV over the mass between the two percentiles: binning
    // only decides what the percentiles leave out.
    const low = total * metering.low_percent / 100;
    const high = total * metering.high_percent / 100;
    var below: f64 = 0;
    var sum: f64 = 0;
    var mass: f64 = 0;
    for (bins, 0..) |count, i| {
        const start = below;
        below += count;
        const taken = @max(@min(below, high) - @max(start, low), 0);
        if (taken <= 0) continue;
        sum += taken * ev_sums[i] / count;
        mass += taken;
    }
    if (mass <= 0) return null;
    return .{ .ev100 = @floatCast(sum / mass), .frame = frame };
}

/// 1 everywhere, or less toward the edges by `centre_weight`: 1 − w · d², `d` the distance from
/// the centre, 1 at a corner.
fn weightAt(x: usize, y: usize, width: u32, height: u32, centre_weight: f32) f64 {
    if (centre_weight == 0) return 1;
    const u = (@as(f64, @floatFromInt(x)) + 0.5) / @as(f64, @floatFromInt(width)) * 2 - 1;
    const v = (@as(f64, @floatFromInt(y)) + 0.5) / @as(f64, @floatFromInt(height)) * 2 - 1;
    return 1 - @as(f64, centre_weight) * (u * u + v * v) / 2;
}

// -- tests -------------------------------------------------------------------------------

const testing = std.testing;

fn expectNear(expected: [3]f32, actual: [3]f32, tolerance: f32) !void {
    for (expected, actual) |e, a| try testing.expectApproxEqAbs(e, a, tolerance);
}

test "AgX's sigmoid passes through its ends and pivot, rises, and stays near the published fit" {
    try testing.expectApproxEqAbs(@as(f32, 0), agxSigmoid(0), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1), agxSigmoid(1), 1e-6);
    try testing.expectApproxEqAbs(agx_pivot_y, agxSigmoid(agx_pivot_x), 1e-6);
    var previous: f32 = -1;
    var i: u32 = 0;
    while (i <= 200) : (i += 1) {
        const x = @as(f32, @floatFromInt(i)) / 200;
        const y = agxSigmoid(x);
        try testing.expect(y > previous);
        previous = y;
        const x2 = x * x;
        const x4 = x2 * x2;
        const published = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
        try testing.expectApproxEqAbs(published, y, 0.0045);
    }
}

test "AgX's matrices are each other's inverse" {
    const product = mul3(agx_outset, mul3(agx_inset, .{ 0.3, 0.6, 0.9 }));
    try expectNear(.{ 0.3, 0.6, 0.9 }, product, 1e-5);
}

test "AgX holds its pinned points: grey, a stop either side, past the clip, and primaries at 16" {
    const cases = [_]struct { input: [3]f32, output: [3]f32 }{
        .{ .input = .{ 0, 0, 0 }, .output = .{ 0, 0, 0 } },
        .{ .input = .{ 0.09, 0.09, 0.09 }, .output = .{ 0.1172, 0.1172, 0.1172 } },
        .{ .input = .{ 0.18, 0.18, 0.18 }, .output = .{ 0.2157, 0.2157, 0.2157 } },
        .{ .input = .{ 0.36, 0.36, 0.36 }, .output = .{ 0.3478, 0.3479, 0.3479 } },
        .{ .input = .{ 20, 20, 20 }, .output = .{ 0.9996, 1, 1 } },
        .{ .input = .{ 16, 0, 0 }, .output = .{ 1, 0.4709, 0.4712 } },
        .{ .input = .{ 0, 16, 0 }, .output = .{ 0.6073, 1, 0.6076 } },
        .{ .input = .{ 0, 0, 16 }, .output = .{ 0.6094, 0.6095, 1 } },
    };
    for (cases) |case| try expectNear(case.output, agx(case.input), 2e-4);
    // Bright saturated light goes toward white, which Neutral does not do.
    const red = agx(.{ 16, 0, 0 });
    try testing.expect(red[1] > 0.3 and red[2] > 0.3);
    try testing.expectEqual(lighting_neutral(.{ 0.5, 0.5, 0.5 }), curve(.neutral, .{ 0.5, 0.5, 0.5 }));
}

fn lighting_neutral(v: [3]f32) [3]f32 {
    return @import("lighting.zig").toneMap(v);
}

test "the white balance is the identity at 6500 K, keeps grey's luminance, and moves white to its target" {
    const identity = whiteBalance(6500, 0);
    for (0..3) |i| for (0..3) |j| try testing.expectApproxEqAbs(@as(f32, if (i == j) 1 else 0), identity[i][j], 1e-6);
    for ([_][2]f32{ .{ 2856, 0 }, .{ 5200, 0 }, .{ 10000, 0.3 }, .{ 6500, -0.5 } }) |case| {
        const m = whiteBalance(case[0], case[1]);
        const white = mul3(m, .{ 1, 1, 1 });
        const xyz = mulVec3d(rgb_to_xyz, .{ white[0], white[1], white[2] });
        try testing.expectApproxEqAbs(@as(f64, 1), xyz[1], 1e-5);
        const sum = xyz[0] + xyz[1] + xyz[2];
        const target = gradeWhite(case[0], case[1]);
        try testing.expectApproxEqAbs(target[0], xyz[0] / sum, 1e-4);
        try testing.expectApproxEqAbs(target[1], xyz[1] / sum, 1e-4);
    }
    // Low kelvin warms white, high cools it; a magenta tint lowers green.
    const warm = mul3(whiteBalance(2856, 0), .{ 1, 1, 1 });
    try testing.expect(warm[0] > 1.2 and warm[2] < 0.6);
    const cool = mul3(whiteBalance(12000, 0), .{ 1, 1, 1 });
    try testing.expect(cool[2] > cool[0]);
    const magenta = mul3(whiteBalance(6500, 1), .{ 1, 1, 1 });
    try testing.expect(magenta[1] < magenta[0] and magenta[1] < magenta[2]);
    // Kang's fit at its published points: Illuminant A near 2856 K, and D65's neighbourhood.
    const a = planckian(2856);
    try testing.expectApproxEqAbs(@as(f64, 0.4476), a[0], 2e-3);
    try testing.expectApproxEqAbs(@as(f64, 0.4074), a[1], 2e-3);
}

test "the identity grade changes nothing, and each part does what it names" {
    const id = Folded.identity;
    for ([_][3]f32{ .{ 0, 0, 0 }, .{ 0.18, 0.18, 0.18 }, .{ 2, 0.5, 0.1 }, .{ 40, 30, 20 } }) |v|
        try expectNear(v, applyGrade(id, v), 1e-4 * @max(v[0], 1));
    var g = id;
    g.contrast = 2;
    try expectNear(.{ 0.18, 0.18, 0.18 }, applyGrade(g, .{ 0.18, 0.18, 0.18 }), 1e-5);
    try expectNear(.{ 0.72, 0.72, 0.72 }, applyGrade(g, .{ 0.36, 0.36, 0.36 }), 1e-5);
    g = id;
    g.saturation = 0;
    const grey = applyGrade(g, .{ 1, 0, 0 });
    try expectNear(.{ luma[0], luma[0], luma[0] }, grey, 1e-6);
    g = id;
    g.slope = .{ 2, 1, 1 };
    g.offset = .{ 0, 0.1, -1 };
    g.power = .{ 1, 1, 2 };
    try expectNear(.{ 1, 0.6, 0 }, applyGrade(g, .{ 0.5, 0.5, 0.5 }), 1e-6);
    try expectNear(.{ 0, 0, 0 }, applyGrade(fold(.{ .temperature = 3000, .contrast = 3 }), .{ 0, 0, 0 }), 1e-6);
}

fn testLut(gpa: std.mem.Allocator, size: u32, f: *const fn ([3]f32) [3]f32) !asset.color_lut.ColorLut {
    const rgb = try gpa.alloc([3]f32, @as(usize, size) * size * size);
    defer gpa.free(rgb);
    const top: f32 = @floatFromInt(size - 1);
    for (rgb, 0..) |*e, i| {
        const r: f32 = @floatFromInt(i % size);
        const g: f32 = @floatFromInt((i / size) % size);
        const b: f32 = @floatFromInt(i / (size * size));
        e.* = f(.{ r / top, g / top, b / top });
    }
    const bytes = try asset.color_lut.write(gpa, size, rgb);
    defer gpa.free(bytes);
    return asset.color_lut.read(gpa, bytes);
}

fn warmLut(c: [3]f32) [3]f32 {
    return .{ @min(c[0] * 1.1, 1), c[1] * c[1], 0.2 + 0.6 * c[2] };
}

fn identityLut(c: [3]f32) [3]f32 {
    return c;
}

test "the strip's lookup equals trilinear, an identity table changes nothing, and sRGB round-trips" {
    const gpa = testing.allocator;
    var lut = try testLut(gpa, 17, warmLut);
    defer lut.deinit(gpa);
    var prng = std.Random.DefaultPrng.init(42);
    const random = prng.random();
    for (0..500) |_| {
        const c = [3]f32{ random.float(f32), random.float(f32), random.float(f32) };
        try expectNear(lutTrilinear(lut, c), lutStrip(lut, c), 2e-6);
    }
    try expectNear(warmLut(.{ 0.25, 0.5, 0.75 }), lutTrilinear(lut, .{ 0.25, 0.5, 0.75 }), 1e-3);
    try expectNear(lutTrilinear(lut, .{ 1, 1, 1 }), lutStrip(lut, .{ 1.5, 2, 9 }), 0);

    var identity = try testLut(gpa, 33, identityLut);
    defer identity.deinit(gpa);
    for ([_][3]f32{ .{ 0, 0, 0 }, .{ 0.01, 0.2, 0.5 }, .{ 0.8, 0.9, 1 } }) |v| try expectNear(v, applyLut(identity, v), 1e-3);
    for ([_]f32{ 0, 0.002, 0.04, 0.5, 1 }) |v| try testing.expectApproxEqAbs(v, srgbDecode(srgbEncode(v)), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.5), srgbEncode(0.21404114), 1e-6);
}

test "the pass's order: the grade before the curve, the table after it" {
    const gpa = testing.allocator;
    var lut = try testLut(gpa, 17, warmLut);
    defer lut.deinit(gpa);
    const g = fold(.{ .temperature = 4000, .saturation = 0.5 });
    const hdr = [3]f32{ 3, 1, 0.2 };
    try expectNear(applyLut(lut, agx(applyGrade(g, hdr))), tonePixel(.agx, g, lut, hdr), 0);
    try testing.expectEqual(@import("lighting.zig").toneMap(hdr), tonePixel(.neutral, null, null, hdr));
}

fn uniformFrame(texels: [][3]f32, value: f32) void {
    for (texels) |*t| t.* = .{ value, value, value };
}

test "a uniform frame meters at its own luminance, whatever exposure drew it" {
    var texels: [64 * 36][3]f32 = undefined;
    for ([_]f32{ 0.5, 50, 5000 }) |cd| {
        for ([_]f32{ 0, 6, 12 }) |ev| {
            const scale = @import("lighting.zig").exposureScale(ev);
            uniformFrame(&texels, cd * scale);
            const m = measure(&texels, 64, 36, scale, .{}, 7).?;
            // Within 1% of the truth: each bin answers its texels' own mean.
            try testing.expectApproxEqRel(cd, m.luminance(), 0.01);
            try testing.expectEqual(@as(u64, 7), m.frame);
        }
    }
}

test "the percentiles ignore a dark half and a few blazing texels, and the centre can be weighted" {
    var texels: [100][3]f32 = undefined;
    // Half black, 46 at 10 cd/m², four at 10^5.
    for (&texels, 0..) |*t, i| t.* = if (i < 50) .{ 0, 0, 0 } else if (i < 96) .{ 10, 10, 10 } else .{ 1e5, 1e5, 1e5 };
    const m = measure(&texels, 10, 10, 1, .{}, 0).?;
    try testing.expectApproxEqAbs(ev100OfLuminance(10), m.ev100, 0.25);
    // With everything counted, the blazing texels pull it up.
    const all = measure(&texels, 10, 10, 1, .{ .low_percent = 0, .high_percent = 100 }, 0).?;
    try testing.expect(all.ev100 < m.ev100); // the black half dominates
    // A bright centre on a dark frame meters brighter when the centre is weighted.
    for (&texels, 0..) |*t, i| {
        const x = i % 10;
        const y = i / 10;
        t.* = if (x >= 3 and x < 7 and y >= 3 and y < 7) .{ 1000, 1000, 1000 } else .{ 1, 1, 1 };
    }
    const flat = measure(&texels, 10, 10, 1, .{ .low_percent = 0, .high_percent = 100 }, 0).?;
    const centred = measure(&texels, 10, 10, 1, .{ .low_percent = 0, .high_percent = 100, .centre_weight = 1 }, 0).?;
    try testing.expect(centred.ev100 > flat.ev100 + 0.5);
}

test "a measurement refuses what it cannot meter" {
    var texels: [4][3]f32 = .{ .{ std.math.nan(f32), 0, 0 }, .{ std.math.inf(f32), 1, 1 }, .{ 1, 1, 1 }, .{ 1, 1, 1 } };
    try testing.expect(measure(&texels, 2, 2, 1, .{}, 0) != null);
    try testing.expect(measure(texels[0..2], 2, 1, 1, .{}, 0) == null);
    try testing.expect(measure(&texels, 3, 1, 1, .{}, 0) == null);
    try testing.expect(measure(&texels, 2, 2, 0, .{}, 0) == null);
    try testing.expect(measure(&texels, 2, 2, std.math.nan(f32), .{}, 0) == null);
}

test "the bloom chain's levels halve and stop before a side falls below 8" {
    try testing.expectEqual(@as(u32, 6), bloomLevels(1920, 1080));
    try testing.expectEqual([2]u32{ 30, 16 }, bloomSize(1920, 1080, 6));
    try testing.expectEqual(@as(u32, 2), bloomLevels(32, 32));
    try testing.expectEqual(@as(u32, 1), bloomLevels(16, 17));
    try testing.expectEqual(@as(u32, 0), bloomLevels(15, 1000));
    try testing.expectEqual(@as(u32, 6), bloomLevels(8192, 8192));
}

test "the measurement reads the first level no wider than 128 texels" {
    // 1080p: 960, 480, 240, then 120 by 67, chain index 3.
    try testing.expectEqual(@as(u32, 3), measureLevel(1920, 1080));
    try testing.expectEqual(@as(u32, 0), measureLevel(32, 32));
    try testing.expectEqual(@as(u32, 0), measureLevel(256, 64));
    // One level, 150 wide: the smallest there is.
    try testing.expectEqual(@as(u32, 0), measureLevel(300, 20));
}

fn pointImage(gpa: std.mem.Allocator, size: u32, block: u32, value: [3]f32) !Image {
    const image = try Image.init(gpa, size, size);
    const start = size / 2 - 4;
    for (0..block) |dy| for (0..block) |dx| {
        image.texels[(start + dy) * size + start + dx] = value;
    };
    return image;
}

test "a uniform frame blooms to itself, with and without Karis's average" {
    const gpa = testing.allocator;
    var hdr = try Image.init(gpa, 64, 48);
    defer hdr.deinit(gpa);
    for (hdr.texels) |*t| t.* = .{ 3, 0.5, 0.02 };
    for ([_]bool{ false, true }) |karis| {
        const bloom = (try bloomChain(gpa, hdr, 1.5, karis)).?;
        defer bloom.deinit(gpa);
        try testing.expectEqual(@as(u32, 32), bloom.width);
        for (bloom.texels) |t| for (t, [3]f32{ 3, 0.5, 0.02 }) |a, e| try testing.expectApproxEqRel(e, a, 1e-5);
    }
    try testing.expect(try bloomChain(gpa, (Image{ .width = 15, .height = 15, .texels = &.{} }), 1, true) == null);
}

test "a bright texel spreads and keeps its energy, and Karis's average bounds a firefly" {
    const gpa = testing.allocator;
    // Without Karis's average, which is every level after the first, the chain moves energy
    // and never makes or loses it: within 1% for a texel and for a block.
    for ([_]u32{ 1, 4 }) |block| for ([_]f32{ 0.5, 1 }) |radius| {
        var hdr = try pointImage(gpa, 128, block, .{ 8, 4, 2 });
        defer hdr.deinit(gpa);
        const bloom = (try bloomChain(gpa, hdr, radius, false)).?;
        defer bloom.deinit(gpa);
        try testing.expectApproxEqRel(@as(f64, 1), bloom.energy(4) / hdr.energy(1), 0.01);
        // It spreads: the glow reaches eight level-1 texels away, sixteen of the frame's.
        try testing.expect(bloom.at(30 + 8, 30)[0] > 0 and bloom.at(30, 30 - 8)[0] > 0);
    };
    // A firefly's glow is bounded whatever its value; without the average it scales with it.
    var peaks: [2]f32 = undefined;
    for ([_]f32{ 100, 10000 }, &peaks) |value, *peak| {
        var hdr = try pointImage(gpa, 128, 1, .{ value, value, value });
        defer hdr.deinit(gpa);
        const bounded = (try bloomChain(gpa, hdr, 1, true)).?;
        defer bounded.deinit(gpa);
        const raw = (try bloomChain(gpa, hdr, 1, false)).?;
        defer raw.deinit(gpa);
        peak.* = 0;
        var raw_peak: f32 = 0;
        for (bounded.texels, raw.texels) |b, r| {
            peak.* = @max(peak.*, b[0]);
            raw_peak = @max(raw_peak, r[0]);
        }
        try testing.expect(peak.* < 0.25);
        try testing.expect(raw_peak > value / 1000);
    }
    try testing.expectApproxEqRel(peaks[0], peaks[1], 0.1);
}

test "the bloom mix moves energy: strength 0 is the frame and 1 is the glow" {
    try testing.expectEqual([3]f32{ 2, 1, 0 }, bloomMix(.{ 2, 1, 0 }, .{ 9, 9, 9 }, 0));
    try testing.expectEqual([3]f32{ 9, 9, 9 }, bloomMix(.{ 2, 1, 0 }, .{ 9, 9, 9 }, 1));
    const half = bloomMix(.{ 2, 0, 0 }, .{ 0, 2, 0 }, 0.5);
    try testing.expectEqual(@as(f32, 2), half[0] + half[1]);
}
