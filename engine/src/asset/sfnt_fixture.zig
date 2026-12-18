//! Small TrueType files, written in memory for tests (`docs/design/text.md` §11).
//!
//! A test that needs a font with a composite, a format 12 map or class-based kerning builds one
//! here rather than committing a binary nobody can read. The writer is deliberately plain: every
//! table it writes is the one a font editor would, with checksums left zero because the reader
//! does not verify them. Simple glyphs use short vectors, `same` flags and repeats, so the
//! reader's compact paths are exercised as a real font exercises them.

const std = @import("std");

const font = @import("font.zig");

const Allocator = std.mem.Allocator;

pub const Component = struct {
    glyph: u16,
    dx: i16 = 0,
    dy: i16 = 0,
    /// A uniform scale, written as F2Dot14.
    scale: ?f32 = null,
};

pub const Glyph = struct {
    advance: u16,
    lsb: i16 = 0,
    contours: []const []const font.Point = &.{},
    components: []const Component = &.{},
};

pub const Spec = struct {
    units_per_em: u16 = 1000,
    ascender: i16 = 800,
    descender: i16 = -200,
    line_gap: i16 = 0,
    /// Writes an OS/2 table asking for these with `USE_TYPO_METRICS`.
    typo: ?struct { ascender: i16, descender: i16, line_gap: i16 } = null,
    /// `numberOfHMetrics`; every glyph when null.
    long_metrics: ?u16 = null,
    glyphs: []const Glyph,
    cmap: []const font.MapEntry,
    cmap_format: enum { f4, f12 } = .f4,
    kern: []const font.Pair = &.{},
    gpos: []const font.Pair = &.{},
    /// `pairs` is PairPos format 1, `classes` format 2 with a class per glyph, `extension` format
    /// 1 inside an extension lookup, and `everything` format 2 kerning every glyph against every
    /// glyph by `gpos[0].adjust`.
    gpos_format: enum { pairs, classes, extension, everything } = .pairs,
    long_loca: bool = false,
};

const square = [_]font.Point{
    .{ .x = 50, .y = 0, .on_curve = true },    .{ .x = 550, .y = 0, .on_curve = true },
    .{ .x = 550, .y = 700, .on_curve = true }, .{ .x = 50, .y = 700, .on_curve = true },
};
const triangle = [_]font.Point{
    .{ .x = 20, .y = 0, .on_curve = true }, .{ .x = 620, .y = 0, .on_curve = true }, .{ .x = 320, .y = 720, .on_curve = false },
};
const basic_glyphs = [_]Glyph{
    .{ .advance = 600, .lsb = 50, .contours = &.{&square} },
    .{ .advance = 300 },
    .{ .advance = 640, .lsb = 20, .contours = &.{&triangle} },
    .{ .advance = 0, .lsb = 7, .components = &.{.{ .glyph = 0, .scale = 0.5 }} },
    .{ .advance = 0, .lsb = 9, .components = &.{ .{ .glyph = 2, .dx = 100, .dy = -50 }, .{ .glyph = 3 } } },
};
const basic_map = [_]font.MapEntry{ .{ .codepoint = ' ', .glyph = 1 }, .{ .codepoint = 'A', .glyph = 2 }, .{ .codepoint = 'B', .glyph = 3 }, .{ .codepoint = 'C', .glyph = 4 } };

/// Five glyphs: a square `.notdef`, a space, a triangle with an off-curve apex, the square
/// scaled by a half, and the triangle moved beside that scaled square. Three long metrics, so
/// glyphs 3 and 4 take the last advance.
pub fn basic() Spec {
    return .{ .glyphs = &basic_glyphs, .cmap = &basic_map, .long_metrics = 3 };
}

const georgian_square = [_]font.Point{
    .{ .x = 100, .y = 0, .on_curve = true },    .{ .x = 900, .y = 0, .on_curve = true },
    .{ .x = 900, .y = 1000, .on_curve = true }, .{ .x = 100, .y = 1000, .on_curve = true },
};
const georgian_bar = [_]font.Point{
    .{ .x = 100, .y = 0, .on_curve = true },    .{ .x = 400, .y = 0, .on_curve = true },
    .{ .x = 400, .y = 1400, .on_curve = true }, .{ .x = 100, .y = 1400, .on_curve = true },
};
const georgian_glyphs = [_]Glyph{
    .{ .advance = 1024, .lsb = 100, .contours = &.{&georgian_square} },
    // An 'A' far wider than a face's, which a chain must never draw while the face has one.
    .{ .advance = 2000, .lsb = 100, .contours = &.{&georgian_square} },
    // U+10D0 is glyph 2, the index `basic()` kerned would pair with itself, so a pair looked up
    // in the wrong font would move it.
    .{ .advance = 1024, .lsb = 100, .contours = &.{&georgian_square} },
    // U+10D1 is a bar taller than the face's ascender, reaching past its line.
    .{ .advance = 1024, .lsb = 100, .contours = &.{&georgian_bar} },
};
const georgian_map = [_]font.MapEntry{
    .{ .codepoint = 'A', .glyph = 1 },
    .{ .codepoint = 0x10D0, .glyph = 2 },
    .{ .codepoint = 0x10D1, .glyph = 3 },
};

/// A fallback font for chains (`localization.md` §7): 2048 units an em, ascender 1900 and
/// descender −500, a wide 'A', a square ა (U+10D0, glyph 2) and a tall bar ბ (U+10D1), and
/// "აა" kerned by −205 units.
pub fn georgian() Spec {
    return .{
        .units_per_em = 2048,
        .ascender = 1900,
        .descender = -500,
        .glyphs = &georgian_glyphs,
        .cmap = &georgian_map,
        .kern = &.{.{ .left = 2, .right = 2, .adjust = -205 }},
    };
}

const Bytes = struct {
    list: std.ArrayList(u8) = .empty,
    gpa: Allocator,

    fn int(self: *Bytes, comptime T: type, value: T) !void {
        var buf: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &buf, value, .big);
        try self.list.appendSlice(self.gpa, &buf);
    }

    fn at(self: *Bytes, comptime T: type, offset: usize, value: T) void {
        std.mem.writeInt(T, self.list.items[offset..][0..@sizeOf(T)], value, .big);
    }

    fn len(self: *const Bytes) usize {
        return self.list.items.len;
    }

    fn pad(self: *Bytes, alignment: usize) !void {
        while (self.list.items.len % alignment != 0) try self.list.append(self.gpa, 0);
    }
};

const Built = struct { tag: *const [4]u8, bytes: []u8 };

/// Writes the font a spec describes. The caller owns the bytes.
pub fn build(gpa: Allocator, spec: Spec) ![]u8 {
    var tables: std.ArrayList(Built) = .empty;
    defer {
        for (tables.items) |t| gpa.free(t.bytes);
        tables.deinit(gpa);
    }
    const count: u16 = @intCast(spec.glyphs.len);

    var glyf: Bytes = .{ .gpa = gpa };
    defer glyf.list.deinit(gpa);
    var loca: Bytes = .{ .gpa = gpa };
    defer loca.list.deinit(gpa);
    for (spec.glyphs) |g| {
        try writeLoca(&loca, spec.long_loca, glyf.len());
        try writeGlyph(&glyf, g);
        try glyf.pad(2);
    }
    try writeLoca(&loca, spec.long_loca, glyf.len());

    var head: Bytes = .{ .gpa = gpa };
    try head.int(u32, 0x00010000);
    try head.int(u32, 0x00010000);
    try head.int(u32, 0);
    try head.int(u32, 0x5F0F3CF5);
    try head.int(u16, 0);
    try head.int(u16, spec.units_per_em);
    for (0..4) |_| try head.int(u32, 0); // created, modified
    for (0..4) |_| try head.int(i16, 0); // box
    try head.int(u16, 0);
    try head.int(u16, 8);
    try head.int(i16, 2);
    try head.int(i16, if (spec.long_loca) 1 else 0);
    try head.int(i16, 0);
    try tables.append(gpa, .{ .tag = "head", .bytes = try head.list.toOwnedSlice(gpa) });

    var maxp: Bytes = .{ .gpa = gpa };
    try maxp.int(u32, 0x00005000);
    try maxp.int(u16, count);
    try tables.append(gpa, .{ .tag = "maxp", .bytes = try maxp.list.toOwnedSlice(gpa) });

    const long_metrics = spec.long_metrics orelse count;
    var hhea: Bytes = .{ .gpa = gpa };
    try hhea.int(u32, 0x00010000);
    try hhea.int(i16, spec.ascender);
    try hhea.int(i16, spec.descender);
    try hhea.int(i16, spec.line_gap);
    for (0..12) |_| try hhea.int(i16, 0);
    try hhea.int(u16, long_metrics);
    try tables.append(gpa, .{ .tag = "hhea", .bytes = try hhea.list.toOwnedSlice(gpa) });

    var hmtx: Bytes = .{ .gpa = gpa };
    for (spec.glyphs, 0..) |g, i| {
        if (i < long_metrics) try hmtx.int(u16, g.advance);
        try hmtx.int(i16, g.lsb);
    }
    try tables.append(gpa, .{ .tag = "hmtx", .bytes = try hmtx.list.toOwnedSlice(gpa) });

    if (spec.typo) |typo| {
        var os2: Bytes = .{ .gpa = gpa };
        for (0..31) |_| try os2.int(u16, 0);
        try os2.int(u16, 0x80); // fsSelection at 62: USE_TYPO_METRICS
        try os2.int(u16, 0);
        try os2.int(u16, 0);
        try os2.int(i16, typo.ascender);
        try os2.int(i16, typo.descender);
        try os2.int(i16, typo.line_gap);
        try os2.int(u16, 0);
        try os2.int(u16, 0);
        try tables.append(gpa, .{ .tag = "OS/2", .bytes = try os2.list.toOwnedSlice(gpa) });
    }

    try tables.append(gpa, .{ .tag = "cmap", .bytes = try writeCmap(gpa, spec) });
    try tables.append(gpa, .{ .tag = "loca", .bytes = try loca.list.toOwnedSlice(gpa) });
    try tables.append(gpa, .{ .tag = "glyf", .bytes = try glyf.list.toOwnedSlice(gpa) });
    if (spec.kern.len != 0) try tables.append(gpa, .{ .tag = "kern", .bytes = try writeKern(gpa, spec.kern) });
    if (spec.gpos.len != 0) try tables.append(gpa, .{ .tag = "GPOS", .bytes = try writeGpos(gpa, spec) });

    std.mem.sort(Built, tables.items, {}, struct {
        fn less(_: void, a: Built, b: Built) bool {
            return std.mem.lessThan(u8, a.tag, b.tag);
        }
    }.less);

    var out: Bytes = .{ .gpa = gpa };
    errdefer out.list.deinit(gpa);
    const n: u16 = @intCast(tables.items.len);
    try out.int(u32, 0x00010000);
    try out.int(u16, n);
    for (0..3) |_| try out.int(u16, 0);
    var offset: usize = 12 + @as(usize, n) * 16;
    for (tables.items) |t| {
        try out.list.appendSlice(gpa, t.tag);
        try out.int(u32, 0);
        try out.int(u32, @intCast(offset));
        try out.int(u32, @intCast(t.bytes.len));
        offset = std.mem.alignForward(usize, offset + t.bytes.len, 4);
    }
    for (tables.items) |t| {
        try out.list.appendSlice(gpa, t.bytes);
        try out.pad(4);
    }
    return out.list.toOwnedSlice(gpa);
}

fn writeLoca(loca: *Bytes, long: bool, at: usize) !void {
    if (long) try loca.int(u32, @intCast(at)) else try loca.int(u16, @intCast(at / 2));
}

fn writeGlyph(out: *Bytes, g: Glyph) !void {
    if (g.components.len != 0) {
        try out.int(i16, -1);
        for (0..4) |_| try out.int(i16, 0);
        for (g.components, 0..) |c, i| {
            var flags: u16 = 0x0001 | 0x0002;
            if (c.scale != null) flags |= 0x0008;
            if (i + 1 < g.components.len) flags |= 0x0020;
            try out.int(u16, flags);
            try out.int(u16, c.glyph);
            try out.int(i16, c.dx);
            try out.int(i16, c.dy);
            if (c.scale) |s| try out.int(i16, @intFromFloat(@round(s * 16384)));
        }
        return;
    }
    if (g.contours.len == 0) return;
    var box: [4]i16 = .{ std.math.maxInt(i16), std.math.maxInt(i16), std.math.minInt(i16), std.math.minInt(i16) };
    for (g.contours) |c| for (c) |p| {
        box = .{ @min(box[0], p.x), @min(box[1], p.y), @max(box[2], p.x), @max(box[3], p.y) };
    };
    try out.int(i16, @intCast(g.contours.len));
    for (box) |v| try out.int(i16, v);
    var end: u16 = 0;
    for (g.contours) |c| {
        end += @intCast(c.len);
        try out.int(u16, end - 1);
    }
    try out.int(u16, 0); // no instructions

    var flags: std.ArrayList(u8) = .empty;
    defer flags.deinit(out.gpa);
    var xs: std.ArrayList(u8) = .empty;
    defer xs.deinit(out.gpa);
    var ys: std.ArrayList(u8) = .empty;
    defer ys.deinit(out.gpa);
    var x: i16 = 0;
    var y: i16 = 0;
    for (g.contours) |c| for (c) |p| {
        var flag: u8 = if (p.on_curve) 0x01 else 0;
        flag |= try delta(out.gpa, &xs, p.x - x, 0x02, 0x10);
        flag |= try delta(out.gpa, &ys, p.y - y, 0x04, 0x20);
        x = p.x;
        y = p.y;
        try flags.append(out.gpa, flag);
    };
    var i: usize = 0;
    while (i < flags.items.len) {
        var run: usize = 1;
        while (i + run < flags.items.len and flags.items[i + run] == flags.items[i] and run < 256) run += 1;
        if (run > 1) {
            try out.list.append(out.gpa, flags.items[i] | 0x08);
            try out.list.append(out.gpa, @intCast(run - 1));
        } else {
            try out.list.append(out.gpa, flags.items[i]);
        }
        i += run;
    }
    try out.list.appendSlice(out.gpa, xs.items);
    try out.list.appendSlice(out.gpa, ys.items);
}

/// Writes one coordinate delta as compactly as TrueType allows and returns its flag bits.
fn delta(gpa: Allocator, out: *std.ArrayList(u8), d: i16, short_bit: u8, same_bit: u8) !u8 {
    if (d == 0) return same_bit;
    if (@abs(d) < 256) {
        try out.append(gpa, @intCast(@abs(d)));
        return short_bit | if (d > 0) same_bit else 0;
    }
    var buf: [2]u8 = undefined;
    std.mem.writeInt(i16, &buf, d, .big);
    try out.appendSlice(gpa, &buf);
    return 0;
}

fn writeCmap(gpa: Allocator, spec: Spec) ![]u8 {
    var b: Bytes = .{ .gpa = gpa };
    errdefer b.list.deinit(gpa);
    try b.int(u16, 0);
    try b.int(u16, 1);
    try b.int(u16, 3);
    try b.int(u16, if (spec.cmap_format == .f4) 1 else 10);
    try b.int(u32, 12);
    switch (spec.cmap_format) {
        .f4 => {
            var segments: u16 = 1;
            for (spec.cmap) |e| {
                if (e.codepoint < 0xFFFF) segments += 1;
            }
            const start = b.len();
            try b.int(u16, 4);
            try b.int(u16, 0); // length, below
            try b.int(u16, 0);
            try b.int(u16, segments * 2);
            for (0..3) |_| try b.int(u16, 0);
            for (spec.cmap) |e| if (e.codepoint < 0xFFFF) try b.int(u16, @intCast(e.codepoint));
            try b.int(u16, 0xFFFF);
            try b.int(u16, 0);
            for (spec.cmap) |e| if (e.codepoint < 0xFFFF) try b.int(u16, @intCast(e.codepoint));
            try b.int(u16, 0xFFFF);
            for (spec.cmap) |e| if (e.codepoint < 0xFFFF) try b.int(u16, @truncate(@as(u32, e.glyph) -% e.codepoint));
            try b.int(u16, 1);
            for (0..segments) |_| try b.int(u16, 0);
            b.at(u16, start + 2, @intCast(b.len() - start));
        },
        .f12 => {
            try b.int(u16, 12);
            try b.int(u16, 0);
            try b.int(u32, @intCast(16 + spec.cmap.len * 12));
            try b.int(u32, 0);
            try b.int(u32, @intCast(spec.cmap.len));
            for (spec.cmap) |e| {
                try b.int(u32, e.codepoint);
                try b.int(u32, e.codepoint);
                try b.int(u32, e.glyph);
            }
        },
    }
    return b.list.toOwnedSlice(gpa);
}

fn writeKern(gpa: Allocator, pairs: []const font.Pair) ![]u8 {
    var b: Bytes = .{ .gpa = gpa };
    errdefer b.list.deinit(gpa);
    try b.int(u16, 0);
    try b.int(u16, 1);
    try b.int(u16, 0);
    try b.int(u16, @intCast(14 + pairs.len * 6));
    try b.int(u16, 0x0001);
    try b.int(u16, @intCast(pairs.len));
    for (0..3) |_| try b.int(u16, 0);
    for (pairs) |p| {
        try b.int(u16, p.left);
        try b.int(u16, p.right);
        try b.int(i16, p.adjust);
    }
    return b.list.toOwnedSlice(gpa);
}

fn writeGpos(gpa: Allocator, spec: Spec) ![]u8 {
    var b: Bytes = .{ .gpa = gpa };
    errdefer b.list.deinit(gpa);
    try b.int(u16, 1);
    try b.int(u16, 0);
    try b.int(u16, 10); // script list
    try b.int(u16, 30); // feature list
    try b.int(u16, 44); // lookup list
    // ScriptList: DFLT, whose default language system enables feature 0.
    try b.int(u16, 1);
    try b.list.appendSlice(gpa, "DFLT");
    try b.int(u16, 8);
    try b.int(u16, 4);
    try b.int(u16, 0);
    try b.int(u16, 0);
    try b.int(u16, 0xFFFF);
    try b.int(u16, 1);
    try b.int(u16, 0);
    // FeatureList: kern, lookup 0.
    try b.int(u16, 1);
    try b.list.appendSlice(gpa, "kern");
    try b.int(u16, 8);
    try b.int(u16, 0);
    try b.int(u16, 1);
    try b.int(u16, 0);
    // LookupList: one lookup, one subtable.
    std.debug.assert(b.len() == 44);
    try b.int(u16, 1);
    try b.int(u16, 4);
    const extension = spec.gpos_format == .extension;
    try b.int(u16, if (extension) 9 else 2);
    try b.int(u16, 0);
    try b.int(u16, 1);
    try b.int(u16, 8);
    if (extension) {
        try b.int(u16, 1);
        try b.int(u16, 2);
        try b.int(u32, 8);
    }
    const sub = try writePairPos(gpa, spec);
    defer gpa.free(sub);
    try b.list.appendSlice(gpa, sub);
    return b.list.toOwnedSlice(gpa);
}

fn distinct(gpa: Allocator, pairs: []const font.Pair, comptime side: []const u8) ![]u16 {
    var list: std.ArrayList(u16) = .empty;
    errdefer list.deinit(gpa);
    for (pairs) |p| {
        const g = @field(p, side);
        if (std.mem.indexOfScalar(u16, list.items, g) == null) try list.append(gpa, g);
    }
    std.mem.sort(u16, list.items, {}, std.sort.asc(u16));
    return list.toOwnedSlice(gpa);
}

fn writePairPos(gpa: Allocator, spec: Spec) ![]u8 {
    var b: Bytes = .{ .gpa = gpa };
    errdefer b.list.deinit(gpa);
    const pairs = spec.gpos;
    const lefts = try distinct(gpa, pairs, "left");
    defer gpa.free(lefts);
    switch (spec.gpos_format) {
        .pairs, .extension => {
            const header = 10 + lefts.len * 2;
            try b.int(u16, 1);
            try b.int(u16, @intCast(header));
            try b.int(u16, 0x0004);
            try b.int(u16, 0);
            try b.int(u16, @intCast(lefts.len));
            var at = header + 4 + lefts.len * 2;
            for (lefts) |l| {
                try b.int(u16, @intCast(at));
                var n: usize = 0;
                for (pairs) |p| {
                    if (p.left == l) n += 1;
                }
                at += 2 + n * 4;
            }
            try b.int(u16, 1);
            try b.int(u16, @intCast(lefts.len));
            for (lefts) |l| try b.int(u16, l);
            for (lefts) |l| {
                var n: u16 = 0;
                for (pairs) |p| {
                    if (p.left == l) n += 1;
                }
                try b.int(u16, n);
                for (pairs) |p| if (p.left == l) {
                    try b.int(u16, p.right);
                    try b.int(i16, p.adjust);
                };
            }
        },
        .classes => {
            const rights = try distinct(gpa, pairs, "right");
            defer gpa.free(rights);
            const c1: usize = lefts.len + 1;
            const c2: usize = rights.len + 1;
            const coverage = 16 + c1 * c2 * 2;
            const class1 = coverage + 4 + lefts.len * 2;
            const class2 = class1 + 4 + lefts.len * 6;
            try b.int(u16, 2);
            try b.int(u16, @intCast(coverage));
            try b.int(u16, 0x0004);
            try b.int(u16, 0);
            try b.int(u16, @intCast(class1));
            try b.int(u16, @intCast(class2));
            try b.int(u16, @intCast(c1));
            try b.int(u16, @intCast(c2));
            for (0..c1) |i| for (0..c2) |j| {
                var adjust: i16 = 0;
                if (i > 0 and j > 0) for (pairs) |p| {
                    if (p.left == lefts[i - 1] and p.right == rights[j - 1]) adjust = p.adjust;
                };
                try b.int(i16, adjust);
            };
            try b.int(u16, 1);
            try b.int(u16, @intCast(lefts.len));
            for (lefts) |l| try b.int(u16, l);
            for ([_][]const u16{ lefts, rights }) |side| {
                try b.int(u16, 2);
                try b.int(u16, @intCast(side.len));
                for (side, 1..) |g, class| {
                    try b.int(u16, g);
                    try b.int(u16, g);
                    try b.int(u16, @intCast(class));
                }
            }
        },
        .everything => {
            try b.int(u16, 2);
            try b.int(u16, 18); // coverage
            try b.int(u16, 0x0004);
            try b.int(u16, 0);
            try b.int(u16, 28); // class 1, empty
            try b.int(u16, 28); // class 2, the same empty table
            try b.int(u16, 1);
            try b.int(u16, 1);
            try b.int(i16, pairs[0].adjust);
            try b.int(u16, 2);
            try b.int(u16, 1);
            try b.int(u16, 0);
            try b.int(u16, @intCast(spec.glyphs.len - 1));
            try b.int(u16, 0);
            try b.int(u16, 2);
            try b.int(u16, 0);
        },
    }
    return b.list.toOwnedSlice(gpa);
}

/// Where a table's directory entry and bytes are, in a built font.
pub const Range = struct { entry: usize, offset: usize, length: usize };

pub fn tableRange(bytes: []const u8, tag: []const u8) Range {
    const n = std.mem.readInt(u16, bytes[4..6], .big);
    for (0..n) |i| {
        const e = 12 + i * 16;
        if (std.mem.eql(u8, bytes[e..][0..4], tag)) return .{
            .entry = e,
            .offset = std.mem.readInt(u32, bytes[e + 8 ..][0..4], .big),
            .length = std.mem.readInt(u32, bytes[e + 12 ..][0..4], .big),
        };
    }
    unreachable;
}

/// A glyph's offset within `glyf`, from a built font's short `loca`.
pub fn glyphOffset(bytes: []const u8, glyph: u16) usize {
    const loca = tableRange(bytes, "loca").offset;
    return @as(usize, std.mem.readInt(u16, bytes[loca + glyph * 2 ..][0..2], .big)) * 2;
}
