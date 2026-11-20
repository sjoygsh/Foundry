//! `foundry:font` — a scalable font, as an asset (`docs/design/text.md` §3–§4, ADR-0094).
//!
//! **Authored as a `.ttf` file, shipped as a `.ffnt`.** A TrueType file is a dozen tables with
//! offsets into each other, composite glyphs and two kerning formats; parsing that at runtime
//! from a mod would put all of it in the runtime's untrusted surface. `author` compiles it once
//! (`sfnt.zig`) into this flat format, whose every count and range is checked here in one
//! linear pass, and the path still only derives the ID (ADR-0021).
//!
//! ```
//! 0   magic            [4]u8  "FFNT"
//! 4   format_version   u32    1
//! 8   units_per_em     u16    16 to 16,384
//! 10  glyph_count      u16    at least 1; glyph 0 is .notdef
//! 12  ascender         i16    font units, up positive
//! 14  descender        i16    negative below the baseline
//! 16  line_gap         i16
//! 18  flags            u16    zero
//! 20  map_count        u32
//! 24  pair_count       u32    at most max_pairs
//! 28  point_count      u32
//! 32  contour_count    u32
//! 36  map       [map_count]     { codepoint u32, glyph u16, zero u16 }       strictly by codepoint
//!     glyphs    [glyph_count]   { advance u16, lsb i16, x_min i16, y_min i16, x_max i16, y_max i16,
//!                                 first_contour u32, contours u16, zero u16 }
//!     contours  [contour_count] { first_point u32, points u32 }
//!     points    [point_count]   { x i16, y i16 }
//!     on_curve  ceil(point_count / 8) bytes, bit i of byte i/8 for point i, zero-padded to 4
//!     pairs     [pair_count]    { left u16, right u16, adjust i16, zero u16 }  strictly by (left, right)
//! ```
//!
//! Everything is little-endian. **Glyphs own consecutive contours and contours consecutive
//! points**, in order, so a glyph's outline is two ranges and nothing points backwards. A
//! glyph's box contains every one of its points, on and off the curve. Composites were
//! flattened by the compiler, so no glyph refers to another; implied on-curve midpoints stay
//! implied, for the rasterizer to insert (§5).

const std = @import("std");

const registry_mod = @import("registry.zig");
const schemas = @import("schemas.zig");

const Allocator = std.mem.Allocator;
const Loader = registry_mod.Loader;
const Record = @import("data").store.Record;
const Payload = registry_mod.Payload;

pub const name = schemas.font_name;
/// The runtime form.
pub const extension = schemas.font_extension;
/// The authoring form `author` compiles into one.
pub const text_extension = "ttf";

pub const magic = "FFNT";
/// Bumped when the layout above changes. In a field, not in the magic (I8).
pub const format_version: u32 = 1;
pub const header_size: usize = 36;

pub const min_units_per_em: u16 = 16;
pub const max_units_per_em: u16 = 16384;
/// Kerning pairs, after classes are expanded (§3).
pub const max_pairs: u32 = 1 << 20;
pub const max_codepoint: u32 = 0x10FFFF;

pub const map_entry_size = 8;
pub const glyph_size = 20;
pub const contour_size = 8;
pub const point_size = 4;
pub const pair_size = 8;

pub const Metrics = struct {
    units_per_em: u16,
    ascender: i16,
    descender: i16,
    line_gap: i16,
};

pub const MapEntry = struct { codepoint: u32, glyph: u16 };

pub const Glyph = struct {
    advance: u16,
    lsb: i16,
    x_min: i16 = 0,
    y_min: i16 = 0,
    x_max: i16 = 0,
    y_max: i16 = 0,
    first_contour: u32 = 0,
    contours: u16 = 0,
};

pub const Contour = struct { first_point: u32, points: u32 };

pub const Point = struct { x: i16, y: i16, on_curve: bool };

pub const Pair = struct { left: u16, right: u16, adjust: i16 };

/// A font as values: what `write` encodes and `read` decodes. Borrowed by `write`.
pub const Description = struct {
    metrics: Metrics,
    map: []const MapEntry,
    glyphs: []const Glyph,
    contours: []const Contour,
    points: []const Point,
    pairs: []const Pair,
};

/// One glyph's outline: its contours, whose `first_point` indexes `points` directly.
pub const Outline = struct {
    contours: []const Contour,
    points: []const Point,
};

/// A decoded font. **Owns every slice.**
pub const Font = struct {
    metrics: Metrics,
    map: []MapEntry,
    glyphs: []Glyph,
    contours: []Contour,
    points: []Point,
    pairs: []Pair,
    /// Derived at `read`, never encoded: the glyph each ASCII codepoint draws, so the common
    /// case of `glyphFor` is one load (`game-ui.md` §13.2).
    ascii: [128]u16 = @splat(0),
    /// Derived at `read`: where each left glyph's pairs begin in `pairs`, one past the last
    /// glyph holding the end, so `kerning` searches one glyph's pairs and not the font's.
    pairs_from: []u32 = &.{},

    pub fn deinit(self: *Font, gpa: Allocator) void {
        gpa.free(self.map);
        gpa.free(self.glyphs);
        gpa.free(self.contours);
        gpa.free(self.points);
        gpa.free(self.pairs);
        gpa.free(self.pairs_from);
        self.* = undefined;
    }

    /// Fills the derived lookups from `map`, `glyphs` and `pairs`, which must be valid
    /// (`check`): pairs sorted by left then right, every glyph in range.
    fn buildLookups(self: *Font, gpa: Allocator) Allocator.Error!void {
        for (&self.ascii, 0..) |*g, c| g.* = self.glyphForSearched(@intCast(c));
        const from = try gpa.alloc(u32, self.glyphs.len + 1);
        var at: u32 = 0;
        for (from, 0..) |*f, g| {
            while (at < self.pairs.len and self.pairs[at].left < g) at += 1;
            f.* = at;
        }
        self.pairs_from = from;
    }

    pub fn description(self: *const Font) Description {
        return .{ .metrics = self.metrics, .map = self.map, .glyphs = self.glyphs, .contours = self.contours, .points = self.points, .pairs = self.pairs };
    }

    /// The glyph a codepoint draws, or 0, `.notdef`, when the font has none: the font's own
    /// answer to "missing" (§4).
    pub fn glyphFor(self: *const Font, codepoint: u32) u16 {
        if (codepoint < self.ascii.len and self.pairs_from.len != 0) return self.ascii[codepoint];
        return self.glyphForSearched(codepoint);
    }

    fn glyphForSearched(self: *const Font, codepoint: u32) u16 {
        var lo: usize = 0;
        var hi: usize = self.map.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const at = self.map[mid].codepoint;
            if (at == codepoint) return self.map[mid].glyph;
            if (at < codepoint) lo = mid + 1 else hi = mid;
        }
        return 0;
    }

    /// A glyph's metrics and box. An index past the font is `.notdef`'s.
    pub fn glyph(self: *const Font, index: u16) Glyph {
        return self.glyphs[if (index < self.glyphs.len) index else 0];
    }

    /// The horizontal adjustment between two glyphs, in font units; zero for a pair the font
    /// does not kern.
    pub fn kerning(self: *const Font, left: u16, right: u16) i16 {
        const key = pairKey(left, right);
        var lo: usize = 0;
        var hi: usize = self.pairs.len;
        if (@as(usize, left) + 1 < self.pairs_from.len) {
            lo = self.pairs_from[left];
            hi = self.pairs_from[left + 1];
        }
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const at = pairKey(self.pairs[mid].left, self.pairs[mid].right);
            if (at == key) return self.pairs[mid].adjust;
            if (at < key) lo = mid + 1 else hi = mid;
        }
        return 0;
    }

    pub fn outline(self: *const Font, index: u16) Outline {
        const g = self.glyph(index);
        return .{ .contours = self.contours[g.first_contour..][0..g.contours], .points = self.points };
    }
};

fn pairKey(left: u16, right: u16) u32 {
    return @as(u32, left) << 16 | right;
}

pub const ReadError = error{
    /// Too short, or the magic is not `FFNT`.
    NotAFont,
    /// The magic is right and the version is not one this build reads.
    UnsupportedVersion,
    /// A count, range, order, box or reserved word that breaks the layout above.
    MalformedFont,
};

/// Why a description was refused, for a test or a log to name.
pub const Invalid = enum {
    units_per_em,
    no_glyphs,
    map_order,
    map_codepoint,
    map_glyph,
    glyph_contours,
    contour_points,
    point_box,
    pair_order,
    pair_glyph,
    too_many_pairs,
};

/// Checks a description against every rule `read` enforces, so a writer cannot produce bytes
/// the reader refuses. Null when it is valid.
pub fn check(d: Description) ?Invalid {
    if (d.metrics.units_per_em < min_units_per_em or d.metrics.units_per_em > max_units_per_em) return .units_per_em;
    if (d.glyphs.len == 0 or d.glyphs.len > std.math.maxInt(u16)) return .no_glyphs;
    for (d.map, 0..) |entry, i| {
        if (entry.codepoint > max_codepoint) return .map_codepoint;
        if (entry.glyph >= d.glyphs.len) return .map_glyph;
        if (i > 0 and d.map[i - 1].codepoint >= entry.codepoint) return .map_order;
    }
    var next_contour: usize = 0;
    for (d.glyphs) |g| {
        if (g.first_contour != next_contour) return .glyph_contours;
        next_contour += g.contours;
        if (next_contour > d.contours.len) return .glyph_contours;
    }
    if (next_contour != d.contours.len) return .glyph_contours;
    var next_point: usize = 0;
    for (d.contours) |c| {
        if (c.first_point != next_point or c.points == 0) return .contour_points;
        next_point += c.points;
        if (next_point > d.points.len) return .contour_points;
    }
    if (next_point != d.points.len) return .contour_points;
    for (d.glyphs) |g| {
        if (g.contours == 0) {
            if (g.x_min != 0 or g.y_min != 0 or g.x_max != 0 or g.y_max != 0) return .point_box;
            continue;
        }
        for (d.contours[g.first_contour..][0..g.contours]) |c| for (d.points[c.first_point..][0..c.points]) |p| {
            if (p.x < g.x_min or p.x > g.x_max or p.y < g.y_min or p.y > g.y_max) return .point_box;
        };
    }
    if (d.pairs.len > max_pairs) return .too_many_pairs;
    for (d.pairs, 0..) |p, i| {
        if (p.left >= d.glyphs.len or p.right >= d.glyphs.len) return .pair_glyph;
        if (i > 0 and pairKey(d.pairs[i - 1].left, d.pairs[i - 1].right) >= pairKey(p.left, p.right)) return .pair_order;
    }
    return null;
}

fn flagBytes(points: usize) usize {
    return std.mem.alignForward(usize, (points + 7) / 8, 4);
}

/// The exact length of a font with these counts, or null if it overflows.
fn encodedLength(map: usize, glyphs: usize, contours: usize, points: usize, pairs: usize) ?usize {
    var total: usize = header_size;
    const parts = [_][2]usize{ .{ map, map_entry_size }, .{ glyphs, glyph_size }, .{ contours, contour_size }, .{ points, point_size }, .{ pairs, pair_size } };
    for (parts) |part| {
        const bytes = std.math.mul(usize, part[0], part[1]) catch return null;
        total = std.math.add(usize, total, bytes) catch return null;
    }
    return std.math.add(usize, total, flagBytes(points)) catch null;
}

pub const WriteError = error{InvalidFont};

/// Encodes a description. The caller owns the returned bytes.
pub fn write(gpa: Allocator, d: Description) (WriteError || Allocator.Error)![]u8 {
    if (check(d) != null) return error.InvalidFont;
    const length = encodedLength(d.map.len, d.glyphs.len, d.contours.len, d.points.len, d.pairs.len) orelse return error.InvalidFont;
    if (d.map.len > std.math.maxInt(u32) or d.points.len > std.math.maxInt(u32) or d.contours.len > std.math.maxInt(u32)) return error.InvalidFont;
    const out = try gpa.alloc(u8, length);
    errdefer gpa.free(out);
    @memset(out, 0);
    @memcpy(out[0..4], magic);
    var w: Writer = .{ .out = out, .at = 4 };
    w.int(u32, format_version);
    w.int(u16, d.metrics.units_per_em);
    w.int(u16, @intCast(d.glyphs.len));
    w.int(i16, d.metrics.ascender);
    w.int(i16, d.metrics.descender);
    w.int(i16, d.metrics.line_gap);
    w.int(u16, 0);
    w.int(u32, @intCast(d.map.len));
    w.int(u32, @intCast(d.pairs.len));
    w.int(u32, @intCast(d.points.len));
    w.int(u32, @intCast(d.contours.len));
    for (d.map) |e| {
        w.int(u32, e.codepoint);
        w.int(u16, e.glyph);
        w.int(u16, 0);
    }
    for (d.glyphs) |g| {
        w.int(u16, g.advance);
        w.int(i16, g.lsb);
        w.int(i16, g.x_min);
        w.int(i16, g.y_min);
        w.int(i16, g.x_max);
        w.int(i16, g.y_max);
        w.int(u32, g.first_contour);
        w.int(u16, g.contours);
        w.int(u16, 0);
    }
    for (d.contours) |c| {
        w.int(u32, c.first_point);
        w.int(u32, c.points);
    }
    for (d.points) |p| {
        w.int(i16, p.x);
        w.int(i16, p.y);
    }
    const flags = out[w.at..][0..flagBytes(d.points.len)];
    for (d.points, 0..) |p, i| {
        if (p.on_curve) flags[i / 8] |= @as(u8, 1) << @intCast(i % 8);
    }
    w.at += flags.len;
    for (d.pairs) |p| {
        w.int(u16, p.left);
        w.int(u16, p.right);
        w.int(i16, p.adjust);
        w.int(u16, 0);
    }
    std.debug.assert(w.at == out.len);
    return out;
}

const Writer = struct {
    out: []u8,
    at: usize,

    fn int(self: *Writer, comptime T: type, value: T) void {
        std.mem.writeInt(T, self.out[self.at..][0..@sizeOf(T)], value, .little);
        self.at += @sizeOf(T);
    }
};

const Reader = struct {
    bytes: []const u8,
    at: usize,

    fn int(self: *Reader, comptime T: type) T {
        const value = std.mem.readInt(T, self.bytes[self.at..][0..@sizeOf(T)], .little);
        self.at += @sizeOf(T);
        return value;
    }

    /// A reserved word that must be zero.
    fn zero(self: *Reader, comptime T: type) ReadError!void {
        if (self.int(T) != 0) return error.MalformedFont;
    }
};

/// The format version of `bytes`, or null if it is not a font at all.
pub fn versionOf(bytes: []const u8) ?u32 {
    if (bytes.len < header_size) return null;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return null;
    return std.mem.readInt(u32, bytes[4..8], .little);
}

/// Decodes and validates a font, copying it into host order. The lengths are checked before
/// anything is allocated, so a header claiming a billion points costs nothing.
pub fn read(gpa: Allocator, bytes: []const u8) (ReadError || Allocator.Error)!Font {
    const version = versionOf(bytes) orelse return error.NotAFont;
    if (version != format_version) return error.UnsupportedVersion;
    var r: Reader = .{ .bytes = bytes, .at = 8 };
    const units_per_em = r.int(u16);
    const glyph_count = r.int(u16);
    const m: Metrics = .{ .units_per_em = units_per_em, .ascender = r.int(i16), .descender = r.int(i16), .line_gap = r.int(i16) };
    try r.zero(u16);
    const map_count = r.int(u32);
    const pair_count = r.int(u32);
    const point_count = r.int(u32);
    const contour_count = r.int(u32);
    if (pair_count > max_pairs) return error.MalformedFont;
    const length = encodedLength(map_count, glyph_count, contour_count, point_count, pair_count) orelse return error.MalformedFont;
    if (bytes.len != length) return error.MalformedFont;

    const map = try gpa.alloc(MapEntry, map_count);
    errdefer gpa.free(map);
    const glyphs = try gpa.alloc(Glyph, glyph_count);
    errdefer gpa.free(glyphs);
    const contours = try gpa.alloc(Contour, contour_count);
    errdefer gpa.free(contours);
    const points = try gpa.alloc(Point, point_count);
    errdefer gpa.free(points);
    const pairs = try gpa.alloc(Pair, pair_count);
    errdefer gpa.free(pairs);

    for (map) |*e| {
        e.* = .{ .codepoint = r.int(u32), .glyph = r.int(u16) };
        try r.zero(u16);
    }
    for (glyphs) |*g| {
        g.* = .{ .advance = r.int(u16), .lsb = r.int(i16), .x_min = r.int(i16), .y_min = r.int(i16), .x_max = r.int(i16), .y_max = r.int(i16), .first_contour = r.int(u32), .contours = r.int(u16) };
        try r.zero(u16);
    }
    for (contours) |*c| c.* = .{ .first_point = r.int(u32), .points = r.int(u32) };
    for (points) |*p| p.* = .{ .x = r.int(i16), .y = r.int(i16), .on_curve = false };
    const flags = bytes[r.at..][0..flagBytes(point_count)];
    for (points, 0..) |*p, i| p.on_curve = flags[i / 8] & (@as(u8, 1) << @intCast(i % 8)) != 0;
    // The padding bits past the last point, like every reserved word, must be zero: two files
    // that decode alike should be the same file.
    for (flags, 0..) |byte, b| {
        const used: usize = if (point_count > b * 8) @min(8, point_count - b * 8) else 0;
        const mask: u8 = if (used >= 8) 0 else ~((@as(u8, 1) << @intCast(used)) -% 1);
        if (byte & mask != 0) return error.MalformedFont;
    }
    r.at += flags.len;
    for (pairs) |*p| {
        p.* = .{ .left = r.int(u16), .right = r.int(u16), .adjust = r.int(i16) };
        try r.zero(u16);
    }

    var font: Font = .{ .metrics = m, .map = map, .glyphs = glyphs, .contours = contours, .points = points, .pairs = pairs };
    if (check(font.description()) != null) return error.MalformedFont;
    try font.buildLookups(gpa);
    return font;
}

/// The loader to hand `Registry.registerLoader`. A font needs nothing but an allocator; the
/// payload is a `Font` the loader owns. `render2d` rasterizes from it (Step 3).
pub fn fontLoader() Loader {
    return .{
        .schema = schemas.font.id,
        .ctx = null,
        .load = load,
        .unload = unload,
        .split = .{ .decode = decode, .finish = registry_mod.adoptDecoded, .discard = discard, .after_finish = .adopt },
    };
}

fn load(_: ?*anyopaque, gpa: Allocator, record: Record, bytes: []const u8) registry_mod.LoadError!Payload {
    return fontLoader().loadWhole(gpa, record, bytes);
}

fn discard(gpa: Allocator, decoded: registry_mod.Decoded) void {
    unload(null, gpa, .{ .bits = decoded.bits });
}

fn decode(_: ?*const anyopaque, gpa: Allocator, _: Record, bytes: []const u8) registry_mod.LoadError!registry_mod.Decoded {
    const font = gpa.create(Font) catch return error.OutOfMemory;
    errdefer gpa.destroy(font);
    font.* = read(gpa, bytes) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedVersion => error.UnsupportedVersion,
        error.NotAFont, error.MalformedFont => error.InvalidAsset,
    };
    return registry_mod.Decoded.fromPointer(font);
}

fn unload(_: ?*anyopaque, gpa: Allocator, payload: Payload) void {
    const font: *Font = @ptrCast(@alignCast(payload.pointer().?));
    font.deinit(gpa);
    gpa.destroy(font);
}

/// The loaded font behind an asset payload.
pub fn fromPayload(payload: Payload) *const Font {
    return @ptrCast(@alignCast(payload.pointer().?));
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

/// A square `.notdef`, an empty space, and a triangle with one off-curve point.
const sample_glyphs = [_]Glyph{
    .{ .advance = 600, .lsb = 50, .x_min = 50, .y_min = 0, .x_max = 550, .y_max = 700, .first_contour = 0, .contours = 1 },
    .{ .advance = 300, .lsb = 0, .first_contour = 1 },
    .{ .advance = 640, .lsb = 20, .x_min = 20, .y_min = 0, .x_max = 620, .y_max = 720, .first_contour = 1, .contours = 1 },
};
const sample_contours = [_]Contour{ .{ .first_point = 0, .points = 4 }, .{ .first_point = 4, .points = 3 } };
const sample_points = [_]Point{
    .{ .x = 50, .y = 0, .on_curve = true },     .{ .x = 550, .y = 0, .on_curve = true },
    .{ .x = 550, .y = 700, .on_curve = true },  .{ .x = 50, .y = 700, .on_curve = true },
    .{ .x = 20, .y = 0, .on_curve = true },     .{ .x = 620, .y = 0, .on_curve = true },
    .{ .x = 320, .y = 720, .on_curve = false },
};
const sample_map = [_]MapEntry{ .{ .codepoint = ' ', .glyph = 1 }, .{ .codepoint = 'A', .glyph = 2 }, .{ .codepoint = 0x1F600, .glyph = 2 } };
const sample_pairs = [_]Pair{ .{ .left = 1, .right = 2, .adjust = -40 }, .{ .left = 2, .right = 2, .adjust = 12 } };

fn sample() Description {
    return .{
        .metrics = .{ .units_per_em = 1000, .ascender = 800, .descender = -200, .line_gap = 90 },
        .map = &sample_map,
        .glyphs = &sample_glyphs,
        .contours = &sample_contours,
        .points = &sample_points,
        .pairs = &sample_pairs,
    };
}

test "a font round-trips, answers its lookups, and pins its bytes" {
    const gpa = testing.allocator;
    const bytes = try write(gpa, sample());
    defer gpa.free(bytes);
    try testing.expectEqual(encodedLength(3, 3, 2, 7, 2).?, bytes.len);
    var font = try read(gpa, bytes);
    defer font.deinit(gpa);
    try testing.expectEqual(@as(u16, 1000), font.metrics.units_per_em);
    try testing.expectEqual(@as(i16, 90), font.metrics.line_gap);
    try testing.expectEqual(@as(u16, 2), font.glyphFor('A'));
    try testing.expectEqual(@as(u16, 2), font.glyphFor(0x1F600));
    try testing.expectEqual(@as(u16, 0), font.glyphFor('B'));
    try testing.expectEqual(@as(i16, -40), font.kerning(1, 2));
    try testing.expectEqual(@as(i16, 12), font.kerning(2, 2));
    try testing.expectEqual(@as(i16, 0), font.kerning(2, 1));
    try testing.expectEqual(@as(u16, 640), font.glyph(2).advance);
    try testing.expectEqual(@as(u16, 600), font.glyph(999).advance);
    const tri = font.outline(2);
    try testing.expectEqual(@as(usize, 1), tri.contours.len);
    try testing.expect(!tri.points[tri.contours[0].first_point + 2].on_curve);
    try testing.expect(tri.points[tri.contours[0].first_point + 1].on_curve);
    try testing.expectEqual(@as(usize, 0), font.outline(1).contours.len);
    try testing.expectEqual(@as(u64, 0x4806b2d32bf5e75c), std.hash.Wyhash.hash(0, bytes));
}

test "the lookups derived at read answer as the searches do, for every codepoint and pair" {
    const gpa = testing.allocator;
    const bytes = try write(gpa, sample());
    defer gpa.free(bytes);
    var font = try read(gpa, bytes);
    defer font.deinit(gpa);
    for (0..0x110) |c| try testing.expectEqual(font.glyphForSearched(@intCast(c)), font.glyphFor(@intCast(c)));
    var searched = font;
    searched.pairs_from = &.{};
    for (0..5) |left| for (0..5) |right| {
        try testing.expectEqual(searched.kerning(@intCast(left), @intCast(right)), font.kerning(@intCast(left), @intCast(right)));
    };
    try testing.expectEqual(@as(usize, sample_glyphs.len + 1), font.pairs_from.len);
}

test "a writer refuses every description its reader would" {
    const gpa = testing.allocator;
    const Case = struct { d: Description, why: Invalid };
    var glyphs = sample_glyphs;
    var contours = sample_contours;
    var points = sample_points;
    var map = sample_map;
    var pairs = sample_pairs;
    var cases: [11]Case = undefined;
    var d = sample();
    d.metrics.units_per_em = 8;
    cases[0] = .{ .d = d, .why = .units_per_em };
    d = sample();
    d.glyphs = &.{};
    cases[1] = .{ .d = d, .why = .no_glyphs };
    map[1].codepoint = ' ';
    d = sample();
    d.map = &map;
    cases[2] = .{ .d = d, .why = .map_order };
    const far = [_]MapEntry{.{ .codepoint = 0x110000, .glyph = 1 }};
    d = sample();
    d.map = &far;
    cases[3] = .{ .d = d, .why = .map_codepoint };
    const past = [_]MapEntry{.{ .codepoint = 'A', .glyph = 3 }};
    d = sample();
    d.map = &past;
    cases[4] = .{ .d = d, .why = .map_glyph };
    glyphs[2].first_contour = 0;
    d = sample();
    d.glyphs = &glyphs;
    cases[5] = .{ .d = d, .why = .glyph_contours };
    contours[1].first_point = 3;
    d = sample();
    d.contours = &contours;
    cases[6] = .{ .d = d, .why = .contour_points };
    points[6].y = 721;
    d = sample();
    d.points = &points;
    cases[7] = .{ .d = d, .why = .point_box };
    pairs[1].left = 0;
    d = sample();
    d.pairs = &pairs;
    cases[8] = .{ .d = d, .why = .pair_order };
    const wide = [_]Pair{.{ .left = 3, .right = 0, .adjust = 1 }};
    d = sample();
    d.pairs = &wide;
    cases[9] = .{ .d = d, .why = .pair_glyph };
    var boxed = sample_glyphs;
    boxed[1].x_max = 10;
    d = sample();
    d.glyphs = &boxed;
    cases[10] = .{ .d = d, .why = .point_box };
    for (cases) |case| {
        try testing.expectEqual(@as(?Invalid, case.why), check(case.d));
        try testing.expectError(error.InvalidFont, write(gpa, case.d));
    }
}

test "a damaged or future .ffnt is refused by its reader" {
    const gpa = testing.allocator;
    const bytes = try write(gpa, sample());
    defer gpa.free(bytes);
    const copy = try gpa.dupe(u8, bytes);
    defer gpa.free(copy);

    try testing.expectError(error.NotAFont, read(gpa, bytes[0..20]));
    std.mem.writeInt(u32, copy[4..8], 2, .little);
    try testing.expectError(error.UnsupportedVersion, read(gpa, copy));
    try testing.expectError(error.MalformedFont, read(gpa, bytes[0 .. bytes.len - 4]));

    // Each edit breaks one rule of the layout: a reserved word, a count, the order, a box,
    // a range and a padding bit.
    const map_at = header_size;
    const glyphs_at = map_at + 3 * map_entry_size;
    const contours_at = glyphs_at + 3 * glyph_size;
    const points_at = contours_at + 2 * contour_size;
    const flags_at = points_at + 7 * point_size;
    const pairs_at = flags_at + 4;
    const Edit = struct { at: usize, value: u32, width: u8 };
    const edits = [_]Edit{
        .{ .at = 18, .value = 1, .width = 2 }, // flags
        .{ .at = 24, .value = max_pairs + 1, .width = 4 }, // pair count
        .{ .at = 28, .value = 0x40000000, .width = 4 }, // point count against the length
        .{ .at = map_at + 6, .value = 1, .width = 2 }, // map entry's reserved word
        .{ .at = map_at + map_entry_size, .value = 0x1F601, .width = 4 }, // map out of order
        .{ .at = glyphs_at + glyph_size + 18, .value = 1, .width = 2 }, // glyph reserved word
        .{ .at = glyphs_at + 2 * glyph_size + 12, .value = 5, .width = 4 }, // first contour past the end
        .{ .at = contours_at + contour_size + 4, .value = 9, .width = 4 }, // contour runs past the points
        .{ .at = points_at + 6 * point_size + 2, .value = 0x7fff, .width = 2 }, // a point outside its box
        .{ .at = flags_at, .value = 0xff, .width = 1 }, // a padding bit past the seventh point
        .{ .at = pairs_at + pair_size, .value = 1, .width = 2 }, // pairs out of order
        .{ .at = pairs_at + 6, .value = 1, .width = 2 }, // pair's reserved word
    };
    for (edits) |edit| {
        @memcpy(copy, bytes);
        switch (edit.width) {
            1 => copy[edit.at] = @intCast(edit.value),
            2 => std.mem.writeInt(u16, copy[edit.at..][0..2], @intCast(edit.value), .little),
            else => std.mem.writeInt(u32, copy[edit.at..][0..4], edit.value, .little),
        }
        try testing.expectError(error.MalformedFont, read(gpa, copy));
    }
    @memcpy(copy, bytes);
    var font = try read(gpa, copy);
    font.deinit(gpa);
}

test "a font loads through the registry and a damaged one is refused there" {
    const gpa = testing.allocator;
    const bytes = try write(gpa, sample());
    defer gpa.free(bytes);
    const record: Record = undefined;
    const payload = try load(null, gpa, record, bytes);
    defer unload(null, gpa, payload);
    try testing.expectEqual(@as(u16, 2), fromPayload(payload).glyphFor('A'));
    try testing.expectError(error.InvalidAsset, load(null, gpa, record, bytes[0..40]));
    var future = try gpa.dupe(u8, bytes);
    defer gpa.free(future);
    future[4] = 9;
    try testing.expectError(error.UnsupportedVersion, load(null, gpa, record, future));
}
