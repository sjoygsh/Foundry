//! Glyph coverage: a font's outline at a size, as 8-bit coverage (`docs/design/text.md` §5,
//! ADR-0094).
//!
//! **Exact area, not samples.** Each edge of the outline, once its curves are flattened, adds
//! the signed area it sweeps to the cells of an accumulation buffer — the part of the cell to
//! its right to that cell, the rest to the next — and a prefix sum along each row turns those
//! into coverage. A straight-edged shape is therefore covered exactly; a curve is as exact as
//! its flattening, which is held to an eighth of a pixel. Overlapping contours of one winding
//! saturate rather than add, and opposite windings cancel, which is TrueType's non-zero rule as
//! it shows in coverage.
//!
//! **No hinting** (ADR-0094): the outline is scaled and shifted and nothing else. Where a glyph
//! goes is `place`'s answer, computed as stb_truetype computes its bitmap box, so the two can be
//! compared texel for texel (`raster_reference.c`).
//!
//! Pure: no state, no device, no clock. `render2d` calls it on a miss (Step 3), and `fpack` and
//! tests can call it with nothing else running.

const std = @import("std");

const font = @import("font.zig");

const Allocator = std.mem.Allocator;

/// Where a glyph's coverage lands, in whole pixels, with y down: column 0 of the bitmap is at
/// `left` from the pen's x, row 0 at `top` from the baseline (negative is above it).
pub const Placement = struct {
    left: i32 = 0,
    top: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,

    pub fn texels(self: Placement) usize {
        return @as(usize, self.width) * self.height;
    }
};

/// The largest bitmap `rasterize` will make on a side. A 256-pixel em's widest Latin glyph is
/// under 400; anything near this is a font lying about its box.
pub const max_side: u32 = 2048;

/// The pixel box of a glyph scaled by `scale` (pixels per font unit) and shifted by a subpixel
/// `shift_x`, `shift_y` (y down). Empty for a glyph with no outline.
pub fn place(glyph: font.Glyph, scale: f32, shift_x: f32, shift_y: f32) Placement {
    if (glyph.contours == 0) return .{};
    const x0 = @floor(@as(f32, @floatFromInt(glyph.x_min)) * scale + shift_x);
    const y0 = @floor(-@as(f32, @floatFromInt(glyph.y_max)) * scale + shift_y);
    const x1 = @ceil(@as(f32, @floatFromInt(glyph.x_max)) * scale + shift_x);
    const y1 = @ceil(-@as(f32, @floatFromInt(glyph.y_min)) * scale + shift_y);
    if (!(x1 - x0 <= max_side and y1 - y0 <= max_side)) return .{};
    return .{
        .left = @intFromFloat(x0),
        .top = @intFromFloat(y0),
        .width = @intFromFloat(x1 - x0),
        .height = @intFromFloat(y1 - y0),
    };
}

pub const Error = error{
    /// `out` is not `placement.texels()` long.
    WrongSize,
} || Allocator.Error;

const Vec = struct { x: f32, y: f32 };

/// The flatness a curve is held to, in pixels.
const tolerance: f32 = 1.0 / 64.0;
const max_segments: u32 = 256;

/// Writes `outline`'s coverage at `scale` and shift into `out`, row by row, top first.
/// `placement` is normally `place`'s answer; outline beyond it is clipped. `scratch` lends the
/// accumulation buffer for the call.
pub fn rasterize(
    scratch: Allocator,
    outline: font.Outline,
    scale: f32,
    shift_x: f32,
    shift_y: f32,
    placement: Placement,
    out: []u8,
) Error!void {
    return rasterizeWith(.exact, scratch, outline, scale, shift_x, shift_y, placement, out);
}

// -- distance glyphs ---------------------------------------------------------------

/// The one pixel size every distance glyph is made at (`game-ui.md` §11.1, ADR-0098): drawn
/// larger or smaller, it is the same field magnified, so every scale shares one raster.
pub const distance_size: u16 = 48;
/// How far the field reaches past the outline on either side, in pixels at `distance_size`:
/// a texel `distance_spread` inside the edge is 255, and one as far outside is 0.
pub const distance_spread: u32 = 8;
/// The value of a texel on the edge.
pub const distance_edge: u8 = 128;

/// A distance field's box: the coverage box at no shift, grown by the spread on every side.
pub fn placeDistance(glyph: font.Glyph, scale: f32) Placement {
    const p = place(glyph, scale, 0, 0);
    if (p.texels() == 0) return .{};
    const s: i32 = @intCast(distance_spread);
    return .{ .left = p.left - s, .top = p.top - s, .width = p.width + 2 * distance_spread, .height = p.height + 2 * distance_spread };
}

/// Writes `outline`'s signed distance field at `scale` into `out`, row by row, top first: each
/// texel the distance from its centre to the nearest edge of the flattened outline, positive
/// inside by the non-zero winding the coverage rasterizer fills by, as
/// `128 + distance · 128 / spread` clamped to a byte. `placement` is normally
/// `placeDistance`'s answer. `scratch` lends the segment list for the call.
///
/// **Exact to its lines:** curves are flattened as coverage flattens them, to 1/64 px, and the
/// distance is to those segments, exactly. Every texel looks at every segment, its bounding box
/// first: a glyph is a few hundred segments over a few thousand texels.
pub fn distanceField(
    scratch: Allocator,
    outline: font.Outline,
    scale: f32,
    placement: Placement,
    out: []u8,
) Error!void {
    if (out.len != placement.texels()) return error.WrongSize;
    if (out.len == 0) return;
    var segments: Segments = .{ .gpa = scratch };
    defer segments.list.deinit(scratch);
    walk(.exact, &segments, outline, scale, -@as(f32, @floatFromInt(placement.left)), -@as(f32, @floatFromInt(placement.top)));
    if (segments.failed) return error.OutOfMemory;

    const spread: f32 = @floatFromInt(distance_spread);
    // Anything farther than the spread clamps to the same byte, so the search starts capped a
    // pixel past it, and a row looks only at the segments within that reach of it: every
    // segment crossing the row is among them, so the winding is the whole outline's.
    const reach = spread + 1;
    var near: std.ArrayList(Segment) = .empty;
    defer near.deinit(scratch);
    var crossings: std.ArrayList(Crossing) = .empty;
    defer crossings.deinit(scratch);
    // By left edge, so each row's segments are too and a texel stops at the first one out of
    // reach to its right. The nearest distance is a minimum, so the order it is found in
    // changes nothing.
    std.mem.sort(Segment, segments.list.items, {}, leftOf);
    try near.ensureTotalCapacity(scratch, segments.list.items.len);
    try crossings.ensureTotalCapacity(scratch, segments.list.items.len);
    for (0..placement.height) |row| {
        const cy = @as(f32, @floatFromInt(row)) + 0.5;
        near.clearRetainingCapacity();
        crossings.clearRetainingCapacity();
        for (segments.list.items) |s| {
            // Non-zero winding at the centre: edges crossing the row, each counted once by a
            // half-open rule so a vertex on it counts once, where they cross it.
            if ((s.a.y <= cy) != (s.b.y <= cy)) crossings.appendAssumeCapacity(.{
                .x = s.a.x + (cy - s.a.y) * (s.b.x - s.a.x) / (s.b.y - s.a.y),
                .dir = if (s.b.y > s.a.y) 1 else -1,
            });
            if (s.max.y >= cy - reach and s.min.y <= cy + reach) near.appendAssumeCapacity(s);
        }
        // The widest of them: a segment starting further left than that past a texel's reach
        // ends out of it too, so each texel's search starts at the first that may not.
        var widest: f32 = 0;
        for (near.items) |s| widest = @max(widest, s.max.x - s.min.x);
        var first: usize = 0;
        for (0..placement.width) |column| {
            const cx = @as(f32, @floatFromInt(column)) + 0.5;
            var winding: i32 = 0;
            for (crossings.items) |c| {
                if (c.x > cx) winding += c.dir;
            }
            var best: f32 = reach * reach;
            while (first < near.items.len and near.items[first].min.x < cx - reach - widest) first += 1;
            for (near.items[first..]) |s| {
                if (s.min.x > cx + reach) break;
                const box_dx = @max(@max(s.min.x - cx, cx - s.max.x), 0);
                const box_dy = @max(@max(s.min.y - cy, cy - s.max.y), 0);
                if (box_dx * box_dx + box_dy * box_dy >= best) continue;
                best = @min(best, toSegment(cx, cy, s));
            }
            const d = if (winding != 0) @sqrt(best) else -@sqrt(best);
            const v = @round(@as(f32, @floatFromInt(distance_edge)) + d * 128 / spread);
            out[row * placement.width + column] = @intFromFloat(std.math.clamp(v, 0, 255));
        }
    }
}

const Segment = struct { a: Vec, b: Vec, min: Vec, max: Vec };

/// The flattened outline as segments, for `distanceField`.
const Segments = struct {
    gpa: Allocator,
    list: std.ArrayList(Segment) = .empty,
    failed: bool = false,

    fn line(self: *Segments, a: Vec, b: Vec) void {
        if (a.x == b.x and a.y == b.y) return;
        self.list.append(self.gpa, .{
            .a = a,
            .b = b,
            .min = .{ .x = @min(a.x, b.x), .y = @min(a.y, b.y) },
            .max = .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y) },
        }) catch {
            self.failed = true;
        };
    }

    fn quad(self: *Segments, p0: Vec, c: Vec, p2: Vec) void {
        flatten(self, p0, c, p2);
    }
};

/// Where an edge crosses a distance field's row, and which way it winds.
const Crossing = struct { x: f32, dir: i32 };

fn leftOf(_: void, a: Segment, b: Segment) bool {
    return a.min.x < b.min.x;
}

/// The squared distance from (`x`, `y`) to segment `s`.
fn toSegment(x: f32, y: f32, s: Segment) f32 {
    const ex = s.b.x - s.a.x;
    const ey = s.b.y - s.a.y;
    const t = std.math.clamp(((x - s.a.x) * ex + (y - s.a.y) * ey) / (ex * ex + ey * ey), 0, 1);
    const dx = s.a.x + t * ex - x;
    const dy = s.a.y + t * ey - y;
    return dx * dx + dy * dy;
}

/// Where TrueType's implied on-curve point between two off-curve points goes. Foundry puts it
/// exactly halfway. stb_truetype rounds it down to a whole font unit (`(a + b) >> 1`), which
/// moves a curve by up to half a unit — 16/255 of a texel at 128 pixels on a 2,048-unit em.
/// `stb` exists so the test can hold the scan conversion itself to stb's within 4/255; nothing
/// draws with it.
const Midpoints = enum { exact, stb };

fn rasterizeWith(
    comptime midpoints: Midpoints,
    scratch: Allocator,
    outline: font.Outline,
    scale: f32,
    shift_x: f32,
    shift_y: f32,
    placement: Placement,
    out: []u8,
) Error!void {
    if (out.len != placement.texels()) return error.WrongSize;
    if (out.len == 0) return;
    const stride = @as(usize, placement.width) + 2;
    const acc = try scratch.alloc(f32, stride * placement.height);
    defer scratch.free(acc);
    @memset(acc, 0);
    var r: Accumulator = .{
        .acc = acc,
        .stride = stride,
        .width = @floatFromInt(placement.width),
        .height = placement.height,
    };
    walk(midpoints, &r, outline, scale, shift_x - @as(f32, @floatFromInt(placement.left)), shift_y - @as(f32, @floatFromInt(placement.top)));

    for (0..placement.height) |row| {
        var sum: f32 = 0;
        const sums = acc[row * stride ..];
        const dst = out[row * placement.width ..][0..placement.width];
        for (dst, 0..) |*texel, column| {
            sum += sums[column];
            const v = @min(@abs(sum), 1.0);
            texel.* = @intFromFloat(@floor(v * 255.0 + 0.5));
        }
    }
}

/// Walks `outline`'s contours at `scale` and offset (`ox`, `oy`, y down), handing `sink` each
/// edge as a `line` or a `quad`: the one reading of TrueType's points that both coverage and
/// distance glyphs are made from.
fn walk(comptime midpoints: Midpoints, sink: anytype, outline: font.Outline, scale: f32, ox: f32, oy: f32) void {
    for (outline.contours) |contour| {
        const pts = outline.points[contour.first_point..][0..contour.points];
        const at = struct {
            fn f(p: font.Point, s: f32, x: f32, y: f32) Vec {
                return .{ .x = @as(f32, @floatFromInt(p.x)) * s + x, .y = -@as(f32, @floatFromInt(p.y)) * s + y };
            }
        }.f;
        // Start on an on-curve point, or, when there is none, at the midpoint TrueType implies
        // between the last point and the first.
        var start_index: ?usize = null;
        for (pts, 0..) |p, i| if (p.on_curve) {
            start_index = i;
            break;
        };
        const start: Vec = if (start_index) |s| at(pts[s], scale, ox, oy) else implied(midpoints, pts[pts.len - 1], pts[0], scale, ox, oy);
        const first: usize = if (start_index) |s| s + 1 else 0;
        const count: usize = if (start_index != null) pts.len - 1 else pts.len;

        var current = start;
        var control: ?Vec = null;
        for (0..count) |k| {
            const p = pts[(first + k) % pts.len];
            const q = at(p, scale, ox, oy);
            if (p.on_curve) {
                if (control) |c| sink.quad(current, c, q) else sink.line(current, q);
                current = q;
                control = null;
            } else {
                if (control) |c| {
                    const m = implied(midpoints, pts[(first + k + pts.len - 1) % pts.len], p, scale, ox, oy);
                    sink.quad(current, c, m);
                    current = m;
                }
                control = q;
            }
        }
        if (control) |c| sink.quad(current, c, start) else sink.line(current, start);
    }
}

/// A quadratic as straight lines, its chord error within `tolerance`, each handed to `sink.line`.
fn flatten(sink: anytype, p0: Vec, c: Vec, p2: Vec) void {
    // A quadratic's chord error with n even steps is at most |p0 - 2c + p2| / (4n²).
    const dx = p0.x - 2 * c.x + p2.x;
    const dy = p0.y - 2 * c.y + p2.y;
    const dd = @sqrt(dx * dx + dy * dy);
    const wanted = @ceil(@sqrt(dd / (4 * tolerance)));
    const n: u32 = if (!(wanted >= 1)) 1 else if (wanted > max_segments) max_segments else @intFromFloat(wanted);
    var previous = p0;
    for (1..n + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
        const u = 1 - t;
        const next: Vec = if (i == n) p2 else .{
            .x = u * u * p0.x + 2 * u * t * c.x + t * t * p2.x,
            .y = u * u * p0.y + 2 * u * t * c.y + t * t * p2.y,
        };
        sink.line(previous, next);
        previous = next;
    }
}

/// The on-curve point TrueType implies between two off-curve points, in pixels.
fn implied(comptime midpoints: Midpoints, a: font.Point, b: font.Point, scale: f32, ox: f32, oy: f32) Vec {
    const x: f32, const y: f32 = switch (midpoints) {
        .exact => .{ (@as(f32, @floatFromInt(a.x)) + @as(f32, @floatFromInt(b.x))) * 0.5, (@as(f32, @floatFromInt(a.y)) + @as(f32, @floatFromInt(b.y))) * 0.5 },
        .stb => .{ @floatFromInt((@as(i32, a.x) + b.x) >> 1), @floatFromInt((@as(i32, a.y) + b.y) >> 1) },
    };
    return .{ .x = x * scale + ox, .y = -y * scale + oy };
}

const Accumulator = struct {
    acc: []f32,
    stride: usize,
    width: f32,
    height: u32,

    fn quad(self: *Accumulator, p0: Vec, c: Vec, p2: Vec) void {
        flatten(self, p0, c, p2);
    }

    /// Adds one edge, split at every row it crosses.
    fn line(self: *Accumulator, a: Vec, b: Vec) void {
        if (a.y == b.y) return;
        const dir: f32 = if (a.y < b.y) 1 else -1;
        const top = if (a.y < b.y) a else b;
        const bottom = if (a.y < b.y) b else a;
        const h: f32 = @floatFromInt(self.height);
        const y0 = @max(top.y, 0);
        const y1 = @min(bottom.y, h);
        if (!(y0 < y1)) return;
        const dxdy = (bottom.x - top.x) / (bottom.y - top.y);
        var row: u32 = @intFromFloat(@floor(y0));
        while (row < self.height) : (row += 1) {
            const row_top: f32 = @floatFromInt(row);
            const ry0 = @max(y0, row_top);
            const ry1 = @min(y1, row_top + 1);
            if (!(ry0 < ry1)) break;
            const xa = top.x + (ry0 - top.y) * dxdy;
            const xb = top.x + (ry1 - top.y) * dxdy;
            self.span(row, xa, xb, (ry1 - ry0) * dir);
        }
    }

    /// Adds the piece of an edge inside one row, `dy` high (signed), split at every column.
    /// A piece within one cell gives that cell the area to its right, `dy · (1 − m)` with `m`
    /// its mean x within the cell, and the next cell the rest; the prefix sum carries `dy` on.
    fn span(self: *Accumulator, row: u32, xa: f32, xb: f32, dy: f32) void {
        const cells = self.acc[@as(usize, row) * self.stride ..][0..self.stride];
        const lo = std.math.clamp(@min(xa, xb), 0, self.width);
        const hi = std.math.clamp(@max(xa, xb), 0, self.width);
        const lo_cell = @floor(lo);
        if (hi - lo <= 0 or @floor(hi) == lo_cell or hi == lo_cell + 1) {
            const c: usize = @intFromFloat(lo_cell);
            const m = (lo + hi) * 0.5 - lo_cell;
            cells[c] += dy * (1 - m);
            cells[c + 1] += dy * m;
            return;
        }
        const per_x = dy / (hi - lo);
        var x = lo;
        var cell = lo_cell;
        while (x < hi) {
            const end = @min(cell + 1, hi);
            const piece = per_x * (end - x);
            const m = (x + end) * 0.5 - cell;
            const c: usize = @intFromFloat(cell);
            cells[c] += piece * (1 - m);
            cells[c + 1] += piece * m;
            x = end;
            cell += 1;
        }
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

/// The exact area of a polygon clipped to the unit cell at (cx, cy), y down — the reference a
/// straight-edged outline's coverage must equal.
fn cellArea(poly: []const Vec, cx: f32, cy: f32) f32 {
    var buf_a: [64]Vec = undefined;
    var buf_b: [64]Vec = undefined;
    var cur: []Vec = buf_a[0..poly.len];
    @memcpy(cur, poly);
    const edges = [_]struct { axis: u1, value: f32, keep_greater: bool }{
        .{ .axis = 0, .value = cx, .keep_greater = true },
        .{ .axis = 0, .value = cx + 1, .keep_greater = false },
        .{ .axis = 1, .value = cy, .keep_greater = true },
        .{ .axis = 1, .value = cy + 1, .keep_greater = false },
    };
    var into: []Vec = &buf_b;
    for (edges) |e| {
        var n: usize = 0;
        for (cur, 0..) |p, i| {
            const q = cur[(i + 1) % cur.len];
            const pv = if (e.axis == 0) p.x else p.y;
            const qv = if (e.axis == 0) q.x else q.y;
            const p_in = if (e.keep_greater) pv >= e.value else pv <= e.value;
            const q_in = if (e.keep_greater) qv >= e.value else qv <= e.value;
            if (p_in) {
                into[n] = p;
                n += 1;
            }
            if (p_in != q_in) {
                const t = (e.value - pv) / (qv - pv);
                into[n] = .{ .x = p.x + (q.x - p.x) * t, .y = p.y + (q.y - p.y) * t };
                n += 1;
            }
        }
        const done = into[0..n];
        into = if (into.ptr == &buf_b) &buf_a else &buf_b;
        cur = done;
        if (n == 0) return 0;
    }
    var area: f32 = 0;
    for (cur, 0..) |p, i| {
        const q = cur[(i + 1) % cur.len];
        area += p.x * q.y - q.x * p.y;
    }
    return @abs(area) * 0.5;
}

/// Rasterizes a polygon given in font units at scale 1 and checks every texel against its exact
/// clipped area, within the rounding of one level.
fn expectExactPolygon(points: []const font.Point, shift_x: f32, shift_y: f32) !void {
    const gpa = testing.allocator;
    var x_min: i16 = std.math.maxInt(i16);
    var x_max: i16 = std.math.minInt(i16);
    var y_min: i16 = std.math.maxInt(i16);
    var y_max: i16 = std.math.minInt(i16);
    for (points) |p| {
        x_min = @min(x_min, p.x);
        x_max = @max(x_max, p.x);
        y_min = @min(y_min, p.y);
        y_max = @max(y_max, p.y);
    }
    const glyph: font.Glyph = .{ .advance = 0, .lsb = 0, .x_min = x_min, .y_min = y_min, .x_max = x_max, .y_max = y_max, .contours = 1 };
    const contours = [_]font.Contour{.{ .first_point = 0, .points = @intCast(points.len) }};
    const p = place(glyph, 1, shift_x, shift_y);
    const out = try gpa.alloc(u8, p.texels());
    defer gpa.free(out);
    try rasterize(gpa, .{ .contours = &contours, .points = points }, 1, shift_x, shift_y, p, out);
    var poly: [32]Vec = undefined;
    for (points, 0..) |q, i| poly[i] = .{
        .x = @as(f32, @floatFromInt(q.x)) + shift_x - @as(f32, @floatFromInt(p.left)),
        .y = -@as(f32, @floatFromInt(q.y)) + shift_y - @as(f32, @floatFromInt(p.top)),
    };
    for (0..p.height) |row| for (0..p.width) |col| {
        const want = cellArea(poly[0..points.len], @floatFromInt(col), @floatFromInt(row)) * 255;
        const got: f32 = @floatFromInt(out[row * p.width + col]);
        try testing.expect(@abs(got - want) <= 1.0);
    };
}

test "straight-edged shapes are covered exactly, at any shift" {
    const square = [_]font.Point{ .{ .x = 0, .y = 0, .on_curve = true }, .{ .x = 6, .y = 0, .on_curve = true }, .{ .x = 6, .y = 5, .on_curve = true }, .{ .x = 0, .y = 5, .on_curve = true } };
    const triangle = [_]font.Point{ .{ .x = 0, .y = 0, .on_curve = true }, .{ .x = 9, .y = 2, .on_curve = true }, .{ .x = 3, .y = 11, .on_curve = true } };
    const thin = [_]font.Point{ .{ .x = 0, .y = 0, .on_curve = true }, .{ .x = 14, .y = 1, .on_curve = true }, .{ .x = 14, .y = 2, .on_curve = true } };
    var gon: [24]font.Point = undefined;
    for (&gon, 0..) |*q, i| {
        const a = @as(f32, @floatFromInt(i)) * std.math.tau / 24;
        q.* = .{ .x = @intFromFloat(@round(10 + 9 * @cos(a))), .y = @intFromFloat(@round(10 + 9 * @sin(a))), .on_curve = true };
    }
    for ([_][2]f32{ .{ 0, 0 }, .{ 0.5, 0.5 }, .{ 0.25, 0.75 }, .{ 0.9, 0.1 } }) |shift| {
        try expectExactPolygon(&square, shift[0], shift[1]);
        try expectExactPolygon(&triangle, shift[0], shift[1]);
        try expectExactPolygon(&thin, shift[0], shift[1]);
        try expectExactPolygon(&gon, shift[0], shift[1]);
    }
}

test "a whole-pixel square is solid with no fringe; a half-pixel one has half-covered edges" {
    const gpa = testing.allocator;
    const square = [_]font.Point{ .{ .x = 0, .y = 0, .on_curve = true }, .{ .x = 4, .y = 0, .on_curve = true }, .{ .x = 4, .y = 4, .on_curve = true }, .{ .x = 0, .y = 4, .on_curve = true } };
    const contours = [_]font.Contour{.{ .first_point = 0, .points = 4 }};
    const glyph: font.Glyph = .{ .advance = 0, .lsb = 0, .x_min = 0, .y_min = 0, .x_max = 4, .y_max = 4, .contours = 1 };
    var out: [25]u8 = undefined;
    const whole = place(glyph, 1, 0, 0);
    try testing.expectEqual(Placement{ .left = 0, .top = -4, .width = 4, .height = 4 }, whole);
    try rasterize(gpa, .{ .contours = &contours, .points = &square }, 1, 0, 0, whole, out[0..16]);
    for (out[0..16]) |t| try testing.expectEqual(@as(u8, 255), t);
    const half = place(glyph, 1, 0.5, 0);
    try testing.expectEqual(@as(u32, 5), half.width);
    try rasterize(gpa, .{ .contours = &contours, .points = &square }, 1, 0.5, 0, half, out[0..20]);
    try testing.expectEqualSlices(u8, &.{ 128, 255, 255, 255, 128 }, out[0..5]);
    try testing.expectError(error.WrongSize, rasterize(gpa, .{ .contours = &contours, .points = &square }, 1, 0, 0, whole, out[0..15]));
}

test "a box past the largest bitmap places nothing, and an empty glyph is empty" {
    const huge: font.Glyph = .{ .advance = 0, .lsb = 0, .x_min = -32000, .y_min = 0, .x_max = 32000, .y_max = 10, .contours = 1 };
    try testing.expectEqual(Placement{}, place(huge, 1, 0, 0));
    try testing.expectEqual(@as(u32, 2000), place(huge, 2000.0 / 64000.0, 0, 0).width);
    try testing.expectEqual(Placement{}, place(.{ .advance = 300, .lsb = 0 }, 1, 0.5, 0.5));
    var none: [0]u8 = .{};
    try rasterize(testing.allocator, .{ .contours = &.{}, .points = &.{} }, 1, 0, 0, .{}, &none);
}

test "a curved circle covers its area, and overlapping and opposed contours follow non-zero" {
    const gpa = testing.allocator;
    // A TrueType circle: eight off-curve points on the circumscribed octagon, all implied
    // midpoints, radius 100 at scale 0.1, so ten pixels.
    const k: i16 = 41; // 100·tan(22.5°), rounded
    const ring = [_]font.Point{
        .{ .x = 100, .y = k, .on_curve = false },   .{ .x = k, .y = 100, .on_curve = false },
        .{ .x = -k, .y = 100, .on_curve = false },  .{ .x = -100, .y = k, .on_curve = false },
        .{ .x = -100, .y = -k, .on_curve = false }, .{ .x = -k, .y = -100, .on_curve = false },
        .{ .x = k, .y = -100, .on_curve = false },  .{ .x = 100, .y = -k, .on_curve = false },
    };
    const contours = [_]font.Contour{.{ .first_point = 0, .points = 8 }};
    const glyph: font.Glyph = .{ .advance = 0, .lsb = 0, .x_min = -100, .y_min = -100, .x_max = 100, .y_max = 100, .contours = 1 };
    const p = place(glyph, 0.1, 0, 0);
    const out = try gpa.alloc(u8, p.texels());
    defer gpa.free(out);
    try rasterize(gpa, .{ .contours = &contours, .points = &ring }, 0.1, 0, 0, p, out);
    var total: f32 = 0;
    for (out) |t| total += @as(f32, @floatFromInt(t)) / 255;
    // The eight quadratics enclose 314.253 px² exactly: the octagon of their implied points
    // plus two thirds of each control triangle. Chords held to 1/64 px lose at most two thirds
    // of that times the perimeter, 0.66 px²; rounding each texel adds noise around zero.
    try testing.expect(@abs(total - 314.2533) < 1.0);
    // And it is round: every texel matches its mirror across both axes. A contour of only
    // off-curve points begins at an implied point, and starting anywhere else breaks this.
    for (0..p.height) |row| for (0..p.width) |col| {
        const here: i32 = out[row * p.width + col];
        try testing.expect(@abs(here - @as(i32, out[row * p.width + (p.width - 1 - col)])) <= 1);
        try testing.expect(@abs(here - @as(i32, out[(p.height - 1 - row) * p.width + col])) <= 1);
    };
    try testing.expectEqual(@as(u8, 255), out[(p.height / 2) * p.width + p.width / 2]);

    // The same square twice saturates; the square and its reverse cancel.
    const sq = [_]font.Point{ .{ .x = 0, .y = 0, .on_curve = true }, .{ .x = 4, .y = 0, .on_curve = true }, .{ .x = 4, .y = 4, .on_curve = true }, .{ .x = 0, .y = 4, .on_curve = true } };
    const rev = [_]font.Point{ sq[3], sq[2], sq[1], sq[0] };
    const two = [_]font.Contour{ .{ .first_point = 0, .points = 4 }, .{ .first_point = 4, .points = 4 } };
    const square: font.Glyph = .{ .advance = 0, .lsb = 0, .x_min = 0, .y_min = 0, .x_max = 4, .y_max = 4, .contours = 2 };
    var buf: [16]u8 = undefined;
    const sp = place(square, 1, 0, 0);
    try rasterize(gpa, .{ .contours = &two, .points = &(sq ++ sq) }, 1, 0, 0, sp, &buf);
    for (buf) |t| try testing.expectEqual(@as(u8, 255), t);
    try rasterize(gpa, .{ .contours = &two, .points = &(sq ++ rev) }, 1, 0, 0, sp, &buf);
    for (buf) |t| try testing.expectEqual(@as(u8, 0), t);
}

/// The corpus: what stb_truetype 1.26 draws of Go Regular (`scripts/m43/raster_reference.c`).
const reference = @embedFile("testdata/fonts/go-regular.coverage");
const corpus_sizes = [_]u16{ 8, 11, 12, 16, 24, 36, 64, 128 };
const corpus_shifts = [_][2]f32{ .{ 0, 0 }, .{ 0.25, 0.5 } };

test "Go Regular's corpus matches stb_truetype's coverage within the bound, and is pinned" {
    const gpa = testing.allocator;
    const sfnt = @import("sfnt.zig");
    var failure: sfnt.ParseFailure = undefined;
    var compiled = try sfnt.compile(gpa, @embedFile("testdata/fonts/Go-Regular.ttf"), &failure);
    defer compiled.deinit(gpa);
    const ffnt = try font.write(gpa, compiled.description());
    defer gpa.free(ffnt);
    var f = try font.read(gpa, ffnt);
    defer f.deinit(gpa);

    try testing.expectEqualStrings("FRRC", reference[0..4]);
    try testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, reference[4..8], .little));
    const count = std.mem.readInt(u32, reference[8..12], .little);
    try testing.expectEqual(@as(u32, 3024), count);

    var hash: std.hash.Wyhash = .init(0);
    var exact: Difference = .{};
    var as_stb: Difference = .{};
    var at: usize = 12;
    var ours: std.ArrayList(u8) = .empty;
    defer ours.deinit(gpa);
    var theirs: std.ArrayList(u8) = .empty;
    defer theirs.deinit(gpa);
    for (0..count) |_| {
        const cp = std.mem.readInt(u32, reference[at..][0..4], .little);
        const size = std.mem.readInt(u16, reference[at + 4 ..][0..2], .little);
        const shift = corpus_shifts[reference[at + 6]];
        const ref: Placement = .{
            .left = std.mem.readInt(i32, reference[at + 8 ..][0..4], .little),
            .top = std.mem.readInt(i32, reference[at + 12 ..][0..4], .little),
            .width = std.mem.readInt(u16, reference[at + 16 ..][0..2], .little),
            .height = std.mem.readInt(u16, reference[at + 18 ..][0..2], .little),
        };
        const run_bytes = std.mem.readInt(u32, reference[at + 20 ..][0..4], .little);
        const runs = reference[at + 24 ..][0..run_bytes];
        at += 24 + run_bytes;
        try theirs.resize(gpa, ref.texels());
        var t: usize = 0;
        var r: usize = 0;
        while (r < runs.len) : (r += 2) {
            @memset(theirs.items[t..][0..runs[r]], runs[r + 1]);
            t += runs[r];
        }
        try testing.expectEqual(ref.texels(), t);

        const glyph = f.glyphFor(cp);
        const scale = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(f.metrics.units_per_em));
        const p = place(f.glyph(glyph), scale, shift[0], shift[1]);
        // stb places from the glyph header's box and Foundry from the points; for Go Regular
        // they agree, so the two bitmaps share a frame.
        try testing.expectEqual(ref, p);
        try ours.resize(gpa, p.texels());
        try rasterizeWith(.stb, gpa, f.outline(glyph), scale, shift[0], shift[1], p, ours.items);
        as_stb.add(ours.items, theirs.items);
        try rasterize(gpa, f.outline(glyph), scale, shift[0], shift[1], p, ours.items);
        exact.add(ours.items, theirs.items);
        hash.update(std.mem.asBytes(&p));
        hash.update(ours.items);
    }
    try testing.expectEqual(reference.len, at);
    // §11's bound, held by the scan conversion: each texel within 4/255, the mean within 0.5/255.
    try testing.expect(as_stb.worst <= 4);
    try testing.expect(as_stb.total * 2 <= as_stb.texels);
    // Foundry's exact midpoints move curves by up to half a font unit from stb's: measured at
    // 16/255 for one texel in a thousand, with the mean under 0.1/255.
    try testing.expect(exact.worst <= 16);
    try testing.expect(exact.total * 10 <= exact.texels);
    try testing.expectEqual(@as(u64, 0xce583cf669d0134d), hash.final());
}

const Difference = struct {
    worst: u32 = 0,
    total: u64 = 0,
    texels: u64 = 0,

    fn add(self: *Difference, a: []const u8, b: []const u8) void {
        for (a, b) |x, y| {
            const d: u32 = @abs(@as(i32, x) - y);
            self.worst = @max(self.worst, d);
            self.total += d;
        }
        self.texels += a.len;
    }
};

test "a distance field is the signed distance to a square, 128 on its edge" {
    const gpa = testing.allocator;
    // A 20-pixel square at scale 1: its field is 36 wide with the spread.
    const square = [_]font.Point{ .{ .x = 0, .y = 0, .on_curve = true }, .{ .x = 20, .y = 0, .on_curve = true }, .{ .x = 20, .y = 20, .on_curve = true }, .{ .x = 0, .y = 20, .on_curve = true } };
    const contours = [_]font.Contour{.{ .first_point = 0, .points = 4 }};
    const glyph: font.Glyph = .{ .advance = 0, .lsb = 0, .x_min = 0, .y_min = 0, .x_max = 20, .y_max = 20, .contours = 1 };
    const p = placeDistance(glyph, 1);
    try testing.expectEqual(Placement{ .left = -8, .top = -28, .width = 36, .height = 36 }, p);
    var out: [36 * 36]u8 = undefined;
    try distanceField(gpa, .{ .contours = &contours, .points = &square }, 1, p, &out);
    // Row 18 crosses the square's middle. Column 8 is the first inside: its centre is half a
    // pixel in, so 128 + 0.5 · 16 = 136; the column before is half a pixel out, 120.
    const row = out[18 * 36 ..][0..36];
    try testing.expectEqual(@as(u8, 120), row[7]);
    try testing.expectEqual(@as(u8, 136), row[8]);
    // Column 0 is seven and a half pixels out, near the bottom of the range; ten in is past the
    // top, and clamps.
    try testing.expectEqual(@as(u8, 8), row[0]);
    try testing.expectEqual(@as(u8, 255), row[18]);
    // The opposite winding is the same shape to non-zero: a reversed square is still inside.
    const rev = [_]font.Point{ square[3], square[2], square[1], square[0] };
    var again: [36 * 36]u8 = undefined;
    try distanceField(gpa, .{ .contours = &contours, .points = &rev }, 1, p, &again);
    try testing.expectEqualSlices(u8, &out, &again);
    try testing.expectError(error.WrongSize, distanceField(gpa, .{ .contours = &contours, .points = &square }, 1, p, out[0..10]));
    try testing.expectEqual(Placement{}, placeDistance(.{ .advance = 300, .lsb = 0 }, 1));
}

/// The two corpora's text: printable ASCII and Latin-1's letters, composites included.
const distance_corpus = blk: {
    var cps: [94 + 12]u21 = undefined;
    for (0..94) |i| cps[i] = @intCast(33 + i);
    const extra = [_]u21{ 0xC0, 0xC9, 0xCE, 0xD5, 0xDC, 0xDF, 0xE6, 0xF8, 0xF1, 0xE7, 0xFF, 0x20AC };
    for (extra, 0..) |c, i| cps[94 + i] = c;
    break :blk cps;
};

/// Thresholds every corpus glyph's field at its base size against the coverage rasterizer's
/// glyph at the same size, and returns the corpus's hash. Every texel the two disagree on is
/// within a pixel of the outline; the hashes of "A", "V" and "g" are written to `pins`.
fn thresholdCorpus(ttf: []const u8, pins: *[3]u64) !u64 {
    const gpa = testing.allocator;
    const sfnt = @import("sfnt.zig");
    var failure: sfnt.ParseFailure = undefined;
    var compiled = try sfnt.compile(gpa, ttf, &failure);
    defer compiled.deinit(gpa);
    const ffnt = try font.write(gpa, compiled.description());
    defer gpa.free(ffnt);
    var f = try font.read(gpa, ffnt);
    defer f.deinit(gpa);

    const scale = @as(f32, @floatFromInt(distance_size)) / @as(f32, @floatFromInt(f.metrics.units_per_em));
    const s: usize = distance_spread;
    var hash: std.hash.Wyhash = .init(0);
    var coverage: std.ArrayList(u8) = .empty;
    defer coverage.deinit(gpa);
    var field: std.ArrayList(u8) = .empty;
    defer field.deinit(gpa);
    var disagreeing: usize = 0;
    var edge: usize = 0;
    for (distance_corpus) |cp| {
        const glyph = f.glyphFor(cp);
        const cover_at = place(f.glyph(glyph), scale, 0, 0);
        const field_at = placeDistance(f.glyph(glyph), scale);
        try coverage.resize(gpa, cover_at.texels());
        try field.resize(gpa, field_at.texels());
        try rasterize(gpa, f.outline(glyph), scale, 0, 0, cover_at, coverage.items);
        try distanceField(gpa, f.outline(glyph), scale, field_at, field.items);
        for (0..field_at.height) |row| for (0..field_at.width) |column| {
            const v = field.items[row * field_at.width + column];
            const inside_box = row >= s and column >= s and row < s + cover_at.height and column < s + cover_at.width;
            const covered = inside_box and coverage.items[(row - s) * cover_at.width + (column - s)] >= distance_edge;
            const thresholded = v >= distance_edge;
            // Within one pixel of the edge is 16 levels of the field either side of 128.
            const near = @abs(@as(i32, v) - distance_edge) <= 16;
            if (near) edge += 1;
            if (covered != thresholded) {
                disagreeing += 1;
                if (!near) {
                    std.debug.print("U+{X:0>4} texel {d},{d}: field {d}, coverage says {}\n", .{ cp, column, row, v, covered });
                    return error.TestUnexpectedResult;
                }
            }
        };
        const one = std.hash.Wyhash.hash(0, field.items);
        switch (cp) {
            'A' => pins[0] = one,
            'V' => pins[1] = one,
            'g' => pins[2] = one,
            else => {},
        }
        hash.update(std.mem.asBytes(&field_at));
        hash.update(field.items);
    }
    // A disagreement is the coverage's half-covered texel against the field's centre sample,
    // and those are few among the texels along the edge.
    try testing.expect(disagreeing * 10 < edge);
    return hash.final();
}

test "Go Regular's distance glyphs threshold to its coverage within a texel, and are pinned" {
    var pins: [3]u64 = undefined;
    const corpus = try thresholdCorpus(@embedFile("testdata/fonts/Go-Regular.ttf"), &pins);
    try testing.expectEqual([3]u64{ 11065619004914086733, 15631844270378018949, 9489723310887605127 }, pins);
    try testing.expectEqual(@as(u64, 16766655072268912446), corpus);
}

test "Roboto Slab's distance glyphs threshold to its coverage within a texel, and are pinned" {
    var pins: [3]u64 = undefined;
    const corpus = try thresholdCorpus(@embedFile("roboto_slab_ttf"), &pins);
    try testing.expectEqual([3]u64{ 4756795899893061709, 4041573636240515646, 12232230731847282584 }, pins);
    try testing.expectEqual(@as(u64, 9762471764949897964), corpus);
}
