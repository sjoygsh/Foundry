//! The TrueType reader `author` compiles a `.ttf` into a `foundry:font` with (`docs/design/
//! text.md` §3, ADR-0094).
//!
//! **Only `author` runs this, never a shipped build** (CLAUDE.md §6): it turns an sfnt into a
//! `font.Description`, which `font.write` encodes as a `.ffnt`. It reads `head`, `maxp`,
//! `hhea`, `hmtx`, `OS/2`, `cmap` (formats 4 and 12), `loca`, `glyf` (simple glyphs and
//! composites, which it flattens), `kern` (format 0) and `GPOS` pair adjustment under the
//! `kern` feature. Every other table is skipped, and checksums are not verified: a checksum
//! proves a file was copied faithfully, not that it is safe, and every read here is
//! bounds-checked whatever the checksum says.
//!
//! **A font is untrusted input.** Every offset is checked against its table and every table
//! against the file; what is refused is refused by name, with the table it was found in.
//!
//! Choices a font could make that this reader resolves one way, written down so they are not
//! rediscovered:
//! - `cmap`: the first of (3,10) format 12, (0,4/6) format 12, (3,1) format 4 and (0,*)
//!   format 4. A codepoint mapped to a glyph past the font is treated as unmapped.
//! - Kerning: `GPOS` when its `kern` feature exists in the `DFLT` or `latn` script's default
//!   language system, else the first horizontal format 0 subtable of a version 0 `kern`
//!   table, as stb_truetype reads it. Within `GPOS`, the first lookup and subtable to define a
//!   pair wins, and only the first glyph's x advance is kept.
//! - Composites: offsets by `ARGS_ARE_XY_VALUES` only, scaled only when
//!   `SCALED_COMPONENT_OFFSET` is set; `USE_MY_METRICS` is not followed, the composite's own
//!   `hmtx` entry being its metrics.
//! - A glyph's box is computed from its points, on and off the curve, never taken from the
//!   glyph header, so the `.ffnt` box rule holds by construction.

const std = @import("std");

const font = @import("font.zig");

const Allocator = std.mem.Allocator;

pub const ParseError = error{
    /// Not a TrueType file, or a collection of them.
    NotSfnt,
    /// PostScript outlines (`OTTO`, `CFF `, `CFF2`): M145's.
    CffOutlines,
    /// A table this reader needs is absent.
    MissingTable,
    /// A table runs past the file or overlaps its directory, or a read runs past its table.
    TableOutOfRange,
    /// `head`'s magic or `indexToLocFormat` is wrong.
    InvalidHeader,
    UnitsPerEmOutOfRange,
    /// `maxp` says the font has no glyphs.
    NoGlyphs,
    /// `numberOfHMetrics` is zero or more than the glyphs.
    InvalidMetrics,
    /// A `loca` offset is smaller than the one before it.
    LocaNotMonotonic,
    /// A glyph's contour ends are not increasing, or its flags and coordinates run past it.
    PointCountMismatch,
    /// A composite refers to itself, or nests deeper than `max_composite_depth`.
    CompositeCycle,
    /// A composite names a glyph the font does not have.
    InvalidComponent,
    /// A composite anchored by point numbers, not offsets.
    CompositePointMatching,
    /// A coordinate that does not fit 16 bits once its composite is applied.
    CoordinateOverflow,
    /// More points than `max_points`, or contours than a glyph may have.
    OutlineTooLarge,
    /// No Unicode subtable of format 4 or 12.
    NoUnicodeCmap,
    /// A format 12 subtable whose groups overlap or map more codepoints than Unicode has.
    InvalidCmap,
    /// More kerning pairs than `font.max_pairs`.
    TooManyPairs,
};

pub const max_composite_depth = 8;
/// Points across every flattened glyph.
pub const max_points: u32 = 1 << 24;

/// Where a parse went wrong, so `fpack` can name it.
pub const ParseFailure = struct {
    err: ParseError,
    /// The table it was found in, borrowed. Empty when it is the file as a whole.
    table: []const u8 = "",
    /// The glyph, when one is to blame.
    glyph: ?u16 = null,
};

pub fn describeParseError(err: ParseError) []const u8 {
    return switch (err) {
        error.NotSfnt => "is not a TrueType font",
        error.CffOutlines => "has PostScript (CFF) outlines, which this build does not read (M145); convert it to TrueType outlines",
        error.MissingTable => "lacks a table every font needs",
        error.TableOutOfRange => "has a table, or a reference inside one, that runs past its end",
        error.InvalidHeader => "has a head table whose magic or loca format is wrong",
        error.UnitsPerEmOutOfRange => "has units per em outside 16 to 16384",
        error.NoGlyphs => "has no glyphs",
        error.InvalidMetrics => "has a number of horizontal metrics that is zero or more than its glyphs",
        error.LocaNotMonotonic => "has glyph offsets that go backwards",
        error.PointCountMismatch => "has a glyph whose points disagree with its contours or flags",
        error.CompositeCycle => "has a composite glyph that refers to itself or nests deeper than 8",
        error.InvalidComponent => "has a composite glyph naming a glyph the font does not have",
        error.CompositePointMatching => "has a composite glyph placed by point numbers, which this build does not read",
        error.CoordinateOverflow => "has a composite glyph whose coordinates overflow 16 bits",
        error.OutlineTooLarge => "has more points or contours than a font may",
        error.NoUnicodeCmap => "has no Unicode character map of format 4 or 12",
        error.InvalidCmap => "has a character map whose groups overlap or exceed Unicode",
        error.TooManyPairs => "has more than 1,048,576 kerning pairs",
    };
}

/// A compiled font as values. **Owns every slice.**
pub const Compiled = struct {
    metrics: font.Metrics,
    map: []font.MapEntry,
    glyphs: []font.Glyph,
    contours: []font.Contour,
    points: []font.Point,
    pairs: []font.Pair,

    pub fn deinit(self: *Compiled, gpa: Allocator) void {
        gpa.free(self.map);
        gpa.free(self.glyphs);
        gpa.free(self.contours);
        gpa.free(self.points);
        gpa.free(self.pairs);
        self.* = undefined;
    }

    pub fn description(self: *const Compiled) font.Description {
        return .{ .metrics = self.metrics, .map = self.map, .glyphs = self.glyphs, .contours = self.contours, .points = self.points, .pairs = self.pairs };
    }
};

/// A big-endian view of one table. Every read is checked against it.
const Table = struct {
    data: []const u8,

    fn int(self: Table, comptime T: type, at: usize) error{TableOutOfRange}!T {
        if (at > self.data.len or self.data.len - at < @sizeOf(T)) return error.TableOutOfRange;
        return std.mem.readInt(T, self.data[at..][0..@sizeOf(T)], .big);
    }

    fn sub(self: Table, at: usize) error{TableOutOfRange}!Table {
        if (at > self.data.len) return error.TableOutOfRange;
        return .{ .data = self.data[at..] };
    }
};

const Directory = struct {
    head: ?Table = null,
    maxp: ?Table = null,
    hhea: ?Table = null,
    hmtx: ?Table = null,
    os2: ?Table = null,
    cmap: ?Table = null,
    loca: ?Table = null,
    glyf: ?Table = null,
    kern: ?Table = null,
    gpos: ?Table = null,
    cff: bool = false,
};

/// Compiles an sfnt. On an error, `failure` names it.
pub fn compile(gpa: Allocator, bytes: []const u8, failure: *ParseFailure) (ParseError || Allocator.Error)!Compiled {
    var c: Compiler = .{ .gpa = gpa, .failure = failure };
    failure.* = .{ .err = error.NotSfnt };
    return c.run(bytes) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| {
            failure.err = e;
            failure.table = c.table;
            failure.glyph = c.glyph;
            return e;
        },
    };
}

const Compiler = struct {
    gpa: Allocator,
    failure: *ParseFailure,
    table: []const u8 = "",
    glyph: ?u16 = null,

    glyph_count: u16 = 0,
    long_loca: bool = false,
    loca: Table = .{ .data = &.{} },
    glyf: Table = .{ .data = &.{} },
    contours: std.ArrayList(font.Contour) = .empty,
    points: std.ArrayList(font.Point) = .empty,
    /// The glyphs being flattened, outermost first, so a composite that refers back is caught.
    stack: [max_composite_depth + 1]u16 = undefined,

    fn run(self: *Compiler, bytes: []const u8) (ParseError || Allocator.Error)!Compiled {
        const dir = try readDirectory(bytes);
        if (dir.glyf == null and dir.cff) return error.CffOutlines;
        inline for (.{ .{ "head", "head" }, .{ "maxp", "maxp" }, .{ "hhea", "hhea" }, .{ "hmtx", "hmtx" }, .{ "cmap", "cmap" }, .{ "loca", "loca" }, .{ "glyf", "glyf" } }) |need| {
            if (@field(dir, need[0]) == null) {
                self.table = need[1];
                return error.MissingTable;
            }
        }

        self.table = "head";
        const head = dir.head.?;
        if (try head.int(u32, 12) != 0x5F0F3CF5) return error.InvalidHeader;
        const units_per_em = try head.int(u16, 18);
        if (units_per_em < font.min_units_per_em or units_per_em > font.max_units_per_em) return error.UnitsPerEmOutOfRange;
        const loca_format = try head.int(i16, 50);
        if (loca_format != 0 and loca_format != 1) return error.InvalidHeader;
        self.long_loca = loca_format == 1;

        self.table = "maxp";
        self.glyph_count = try dir.maxp.?.int(u16, 4);
        if (self.glyph_count == 0) return error.NoGlyphs;

        self.table = "hhea";
        const hhea = dir.hhea.?;
        var metrics: font.Metrics = .{
            .units_per_em = units_per_em,
            .ascender = try hhea.int(i16, 4),
            .descender = try hhea.int(i16, 6),
            .line_gap = try hhea.int(i16, 8),
        };
        const long_metrics = try hhea.int(u16, 34);
        if (long_metrics == 0 or long_metrics > self.glyph_count) return error.InvalidMetrics;

        if (dir.os2) |os2| {
            // USE_TYPO_METRICS: the font asks for its typographic metrics over hhea's.
            self.table = "OS/2";
            if (os2.data.len >= 74 and (try os2.int(u16, 62)) & 0x80 != 0) {
                metrics.ascender = try os2.int(i16, 68);
                metrics.descender = try os2.int(i16, 70);
                metrics.line_gap = try os2.int(i16, 72);
            }
        }

        const glyphs = try self.gpa.alloc(font.Glyph, self.glyph_count);
        errdefer self.gpa.free(glyphs);
        self.table = "hmtx";
        const hmtx = dir.hmtx.?;
        var last_advance: u16 = 0;
        for (glyphs, 0..) |*g, i| {
            if (i < long_metrics) {
                last_advance = try hmtx.int(u16, i * 4);
                g.* = .{ .advance = last_advance, .lsb = try hmtx.int(i16, i * 4 + 2) };
            } else {
                g.* = .{ .advance = last_advance, .lsb = try hmtx.int(i16, long_metrics * 4 + (i - long_metrics) * 2) };
            }
        }

        self.loca = dir.loca.?;
        self.glyf = dir.glyf.?;
        try self.checkLoca();
        defer self.contours.deinit(self.gpa);
        defer self.points.deinit(self.gpa);
        self.table = "glyf";
        for (glyphs, 0..) |*g, i| {
            const index: u16 = @intCast(i);
            self.glyph = index;
            const first_contour = self.contours.items.len;
            const first_point = self.points.items.len;
            try self.appendGlyph(index, 0);
            self.glyph = null;
            const count = self.contours.items.len - first_contour;
            if (count > std.math.maxInt(u16)) return error.OutlineTooLarge;
            g.first_contour = @intCast(first_contour);
            g.contours = @intCast(count);
            if (count != 0) {
                var box: [4]i16 = .{ std.math.maxInt(i16), std.math.maxInt(i16), std.math.minInt(i16), std.math.minInt(i16) };
                for (self.points.items[first_point..]) |p| {
                    box = .{ @min(box[0], p.x), @min(box[1], p.y), @max(box[2], p.x), @max(box[3], p.y) };
                }
                g.x_min = box[0];
                g.y_min = box[1];
                g.x_max = box[2];
                g.y_max = box[3];
            }
        }

        self.table = "cmap";
        const map = try self.readCmap(dir.cmap.?);
        errdefer self.gpa.free(map);

        const pairs = try self.readKerning(dir);
        errdefer self.gpa.free(pairs);

        const contours = try self.contours.toOwnedSlice(self.gpa);
        errdefer self.gpa.free(contours);
        const points = try self.points.toOwnedSlice(self.gpa);
        self.table = "";
        return .{ .metrics = metrics, .map = map, .glyphs = glyphs, .contours = contours, .points = points, .pairs = pairs };
    }

    fn locaAt(self: *Compiler, index: usize) error{TableOutOfRange}!u32 {
        return if (self.long_loca) try self.loca.int(u32, index * 4) else @as(u32, try self.loca.int(u16, index * 2)) * 2;
    }

    fn checkLoca(self: *Compiler) ParseError!void {
        self.table = "loca";
        var previous: u32 = try self.locaAt(0);
        for (1..@as(usize, self.glyph_count) + 1) |i| {
            const at = try self.locaAt(i);
            if (at < previous) {
                self.glyph = @intCast(i - 1);
                return error.LocaNotMonotonic;
            }
            previous = at;
        }
        self.table = "glyf";
        if (previous > self.glyf.data.len) return error.TableOutOfRange;
    }

    /// Appends one glyph's outline, flattening composites, and returns nothing: the caller
    /// reads what was appended.
    fn appendGlyph(self: *Compiler, index: u16, depth: usize) (ParseError || Allocator.Error)!void {
        for (self.stack[0..depth]) |outer| if (outer == index) return error.CompositeCycle;
        if (depth > max_composite_depth) return error.CompositeCycle;
        self.stack[depth] = index;
        const start = try self.locaAt(index);
        const end = try self.locaAt(@as(usize, index) + 1);
        if (end == start) return;
        // `checkLoca` proved this; a slice that trusted it would be one edit from a crash.
        if (end < start or end > self.glyf.data.len) return error.TableOutOfRange;
        const data: Table = .{ .data = self.glyf.data[start..end] };
        const contour_count = data.int(i16, 0) catch return error.PointCountMismatch;
        if (contour_count >= 0) return self.appendSimple(data, @intCast(contour_count));
        return self.appendComposite(data, depth);
    }

    fn appendSimple(self: *Compiler, data: Table, contour_count: usize) (ParseError || Allocator.Error)!void {
        if (contour_count == 0) return;
        const g = SimpleReader{ .data = data };
        var point_count: usize = 0;
        for (0..contour_count) |i| {
            const end = @as(usize, try g.int(u16, 10 + i * 2)) + 1;
            if (end <= point_count) return error.PointCountMismatch;
            point_count = end;
        }
        if (self.points.items.len + point_count > max_points) return error.OutlineTooLarge;
        const instructions = try g.int(u16, 10 + contour_count * 2);
        var at: usize = 12 + contour_count * 2 + instructions;

        const first = self.points.items.len;
        try self.points.ensureUnusedCapacity(self.gpa, point_count);
        const flags = try self.gpa.alloc(u8, point_count);
        defer self.gpa.free(flags);
        var i: usize = 0;
        while (i < point_count) {
            const flag = try g.int(u8, at);
            at += 1;
            flags[i] = flag;
            i += 1;
            if (flag & 0x08 != 0) {
                const repeat = try g.int(u8, at);
                at += 1;
                if (repeat > point_count - i) return error.PointCountMismatch;
                @memset(flags[i..][0..repeat], flag);
                i += repeat;
            }
        }
        var x: i32 = 0;
        for (flags) |flag| {
            x += try coordinate(g, &at, flag, 0x02, 0x10);
            self.points.appendAssumeCapacity(.{ .x = try narrow(x), .y = 0, .on_curve = flag & 0x01 != 0 });
        }
        var y: i32 = 0;
        for (flags, self.points.items[first..]) |flag, *p| {
            y += try coordinate(g, &at, flag, 0x04, 0x20);
            p.y = try narrow(y);
        }
        var previous: usize = 0;
        for (0..contour_count) |c| {
            const end = @as(usize, try g.int(u16, 10 + c * 2)) + 1;
            try self.contours.append(self.gpa, .{ .first_point = @intCast(first + previous), .points = @intCast(end - previous) });
            previous = end;
        }
    }

    fn appendComposite(self: *Compiler, data: Table, depth: usize) (ParseError || Allocator.Error)!void {
        const g = SimpleReader{ .data = data };
        var at: usize = 10;
        while (true) {
            const flags = try g.int(u16, at);
            const component = try g.int(u16, at + 2);
            at += 4;
            if (component >= self.glyph_count) return error.InvalidComponent;
            if (flags & 0x0002 == 0) return error.CompositePointMatching;
            var dx: f32 = 0;
            var dy: f32 = 0;
            if (flags & 0x0001 != 0) {
                dx = @floatFromInt(try g.int(i16, at));
                dy = @floatFromInt(try g.int(i16, at + 2));
                at += 4;
            } else {
                dx = @floatFromInt(try g.int(i8, at));
                dy = @floatFromInt(try g.int(i8, at + 1));
                at += 2;
            }
            var m: [4]f32 = .{ 1, 0, 0, 1 };
            if (flags & 0x0008 != 0) {
                const s = f2dot14(try g.int(i16, at));
                m = .{ s, 0, 0, s };
                at += 2;
            } else if (flags & 0x0040 != 0) {
                m = .{ f2dot14(try g.int(i16, at)), 0, 0, f2dot14(try g.int(i16, at + 2)) };
                at += 4;
            } else if (flags & 0x0080 != 0) {
                m = .{ f2dot14(try g.int(i16, at)), f2dot14(try g.int(i16, at + 2)), f2dot14(try g.int(i16, at + 4)), f2dot14(try g.int(i16, at + 6)) };
                at += 8;
            }
            if (flags & 0x0800 != 0 and flags & 0x1000 == 0) {
                const sx = dx * m[0] + dy * m[2];
                dy = dx * m[1] + dy * m[3];
                dx = sx;
            }

            const first = self.points.items.len;
            try self.appendGlyph(component, depth + 1);
            for (self.points.items[first..]) |*p| {
                const px: f32 = @floatFromInt(p.x);
                const py: f32 = @floatFromInt(p.y);
                p.x = try narrow(@intFromFloat(@round(std.math.clamp(m[0] * px + m[2] * py + dx, -1e6, 1e6))));
                p.y = try narrow(@intFromFloat(@round(std.math.clamp(m[1] * px + m[3] * py + dy, -1e6, 1e6))));
            }
            if (flags & 0x0020 == 0) break;
        }
    }

    fn readCmap(self: *Compiler, cmap: Table) (ParseError || Allocator.Error)![]font.MapEntry {
        const count = try cmap.int(u16, 2);
        var best: ?Table = null;
        var best_rank: u8 = 255;
        var best_format: u16 = 0;
        for (0..count) |i| {
            const platform = try cmap.int(u16, 4 + i * 8);
            const encoding = try cmap.int(u16, 6 + i * 8);
            const sub = try cmap.sub(try cmap.int(u32, 8 + i * 8));
            const format = try sub.int(u16, 0);
            const rank: u8 = switch (format) {
                12 => if (platform == 3 and encoding == 10) 0 else if (platform == 0 and (encoding == 4 or encoding == 6)) 1 else continue,
                4 => if (platform == 3 and encoding == 1) 2 else if (platform == 0) 3 else continue,
                else => continue,
            };
            if (rank < best_rank) {
                best = sub;
                best_rank = rank;
                best_format = format;
            }
        }
        const sub = best orelse return error.NoUnicodeCmap;
        var entries: std.ArrayList(font.MapEntry) = .empty;
        defer entries.deinit(self.gpa);
        if (best_format == 4) try self.readFormat4(sub, &entries) else try self.readFormat12(sub, &entries);
        // Stable, so the first mapping of a codepoint a sloppy table gives twice is the one kept.
        std.sort.block(font.MapEntry, entries.items, {}, lessByCodepoint);
        var kept: usize = 0;
        for (entries.items) |e| {
            if (kept > 0 and entries.items[kept - 1].codepoint == e.codepoint) continue;
            entries.items[kept] = e;
            kept += 1;
        }
        entries.shrinkRetainingCapacity(kept);
        return entries.toOwnedSlice(self.gpa);
    }

    fn mapped(self: *Compiler, entries: *std.ArrayList(font.MapEntry), codepoint: u32, glyph: u32) Allocator.Error!void {
        if (glyph == 0 or glyph >= self.glyph_count or codepoint > font.max_codepoint) return;
        try entries.append(self.gpa, .{ .codepoint = codepoint, .glyph = @intCast(glyph) });
    }

    fn readFormat4(self: *Compiler, sub: Table, entries: *std.ArrayList(font.MapEntry)) (ParseError || Allocator.Error)!void {
        const seg_x2: usize = try sub.int(u16, 6);
        const ends: usize = 14;
        const starts = 16 + seg_x2;
        const deltas = 16 + seg_x2 * 2;
        const ranges = 16 + seg_x2 * 3;
        for (0..seg_x2 / 2) |s| {
            const end = try sub.int(u16, ends + s * 2);
            const start = try sub.int(u16, starts + s * 2);
            const delta = try sub.int(u16, deltas + s * 2);
            const range = try sub.int(u16, ranges + s * 2);
            if (start > end) continue;
            var c: u32 = start;
            while (c <= end and c != 0xFFFF) : (c += 1) {
                var glyph: u32 = undefined;
                if (range == 0) {
                    glyph = (c + delta) & 0xFFFF;
                } else {
                    glyph = try sub.int(u16, ranges + s * 2 + range + (c - start) * 2);
                    if (glyph != 0) glyph = (glyph + delta) & 0xFFFF;
                }
                try self.mapped(entries, c, glyph);
            }
        }
    }

    fn readFormat12(self: *Compiler, sub: Table, entries: *std.ArrayList(font.MapEntry)) (ParseError || Allocator.Error)!void {
        const groups = try sub.int(u32, 12);
        var total: u64 = 0;
        var previous_end: ?u32 = null;
        for (0..groups) |i| {
            const start = try sub.int(u32, 16 + i * 12);
            const end = try sub.int(u32, 20 + i * 12);
            const glyph = try sub.int(u32, 24 + i * 12);
            if (start > end or end > font.max_codepoint) return error.InvalidCmap;
            if (previous_end) |p| if (start <= p) return error.InvalidCmap;
            previous_end = end;
            total += end - start + 1;
            if (total > font.max_codepoint + 1) return error.InvalidCmap;
            var c = start;
            while (true) : (c += 1) {
                try self.mapped(entries, c, glyph +| (c - start));
                if (c == end) break;
            }
        }
    }

    fn readKerning(self: *Compiler, dir: Directory) (ParseError || Allocator.Error)![]font.Pair {
        var pairs: std.AutoHashMapUnmanaged(u32, i16) = .empty;
        defer pairs.deinit(self.gpa);
        var from_gpos = false;
        if (dir.gpos) |gpos| {
            self.table = "GPOS";
            from_gpos = try self.readGpos(gpos, &pairs);
        }
        if (!from_gpos) {
            if (dir.kern) |kern| {
                self.table = "kern";
                try self.readKern(kern, &pairs);
            }
        }
        const out = try self.gpa.alloc(font.Pair, pairs.count());
        var i: usize = 0;
        var it = pairs.iterator();
        while (it.next()) |e| : (i += 1) {
            out[i] = .{ .left = @intCast(e.key_ptr.* >> 16), .right = @truncate(e.key_ptr.*), .adjust = e.value_ptr.* };
        }
        std.mem.sort(font.Pair, out, {}, lessByPair);
        return out;
    }

    fn addPair(self: *Compiler, pairs: *std.AutoHashMapUnmanaged(u32, i16), left: u16, right: u16, adjust: i16) (ParseError || Allocator.Error)!void {
        if (adjust == 0 or left >= self.glyph_count or right >= self.glyph_count) return;
        const slot = try pairs.getOrPut(self.gpa, @as(u32, left) << 16 | right);
        if (slot.found_existing) return;
        slot.value_ptr.* = adjust;
        if (pairs.count() > font.max_pairs) return error.TooManyPairs;
    }

    fn readKern(self: *Compiler, kern: Table, pairs: *std.AutoHashMapUnmanaged(u32, i16)) (ParseError || Allocator.Error)!void {
        // Version 1 is Apple's layout; its pairs are in GPOS too in any font made this century.
        if (try kern.int(u16, 0) != 0) return;
        const tables = try kern.int(u16, 2);
        var at: usize = 4;
        for (0..tables) |_| {
            const length = try kern.int(u16, at + 2);
            const coverage = try kern.int(u16, at + 4);
            if (coverage >> 8 == 0 and coverage & 0x7 == 0x1) {
                const count = try kern.int(u16, at + 6);
                for (0..count) |p| {
                    const base = at + 14 + p * 6;
                    try self.addPair(pairs, try kern.int(u16, base), try kern.int(u16, base + 2), try kern.int(i16, base + 4));
                }
                return;
            }
            if (length < 6) return;
            at += length;
        }
    }

    /// True when the font has a `kern` feature for the default or Latin script, whether or not
    /// it yields pairs: a font that says its kerning is in GPOS is read there alone.
    fn readGpos(self: *Compiler, gpos: Table, pairs: *std.AutoHashMapUnmanaged(u32, i16)) (ParseError || Allocator.Error)!bool {
        if (try gpos.int(u16, 0) != 1) return false;
        const scripts = try gpos.sub(try gpos.int(u16, 4));
        const features = try gpos.sub(try gpos.int(u16, 6));
        const lookups = try gpos.sub(try gpos.int(u16, 8));

        var langsys: ?Table = null;
        for ([_]u32{ tag("DFLT"), tag("latn") }) |want| {
            const count = try scripts.int(u16, 0);
            for (0..count) |i| {
                if (try scripts.int(u32, 2 + i * 6) != want) continue;
                const script = try scripts.sub(try scripts.int(u16, 6 + i * 6));
                const default = try script.int(u16, 0);
                if (default != 0) langsys = try script.sub(default);
                break;
            }
            if (langsys != null) break;
        }
        const ls = langsys orelse return false;

        var found = false;
        const feature_count = try ls.int(u16, 4);
        const total_features = try features.int(u16, 0);
        for (0..feature_count) |f| {
            const index = try ls.int(u16, 6 + f * 2);
            if (index >= total_features) return error.TableOutOfRange;
            if (try features.int(u32, 2 + index * 6) != tag("kern")) continue;
            found = true;
            const feature = try features.sub(try features.int(u16, 6 + index * 6));
            const lookup_count = try feature.int(u16, 2);
            for (0..lookup_count) |l| {
                const lookup_index = try feature.int(u16, 4 + l * 2);
                if (lookup_index >= try lookups.int(u16, 0)) return error.TableOutOfRange;
                const lookup = try lookups.sub(try lookups.int(u16, 2 + lookup_index * 2));
                const kind = try lookup.int(u16, 0);
                const subtables = try lookup.int(u16, 4);
                for (0..subtables) |s| {
                    var sub = try lookup.sub(try lookup.int(u16, 6 + s * 2));
                    var sub_kind = kind;
                    if (kind == 9) {
                        sub_kind = try sub.int(u16, 2);
                        sub = try sub.sub(try sub.int(u32, 4));
                    }
                    if (sub_kind == 2) try self.readPairPos(sub, pairs);
                }
            }
        }
        return found;
    }

    fn readPairPos(self: *Compiler, sub: Table, pairs: *std.AutoHashMapUnmanaged(u32, i16)) (ParseError || Allocator.Error)!void {
        const format = try sub.int(u16, 0);
        const coverage = try sub.sub(try sub.int(u16, 2));
        const vf1 = try sub.int(u16, 4);
        const vf2 = try sub.int(u16, 6);
        const size1 = valueSize(vf1);
        const size2 = valueSize(vf2);
        // Only the first glyph's x advance is kerning; placements and device tables are not.
        const advance_at: ?usize = if (vf1 & 0x0004 != 0) valueSize(vf1 & 0x0003) else null;
        var covered = try Coverage.read(self.gpa, coverage);
        defer covered.deinit(self.gpa);
        switch (format) {
            1 => {
                const sets = try sub.int(u16, 8);
                for (covered.glyphs, 0..) |left, i| {
                    if (i >= sets) break;
                    const set = try sub.sub(try sub.int(u16, 10 + i * 2));
                    const count = try set.int(u16, 0);
                    const record = 2 + size1 + size2;
                    for (0..count) |r| {
                        const base = 2 + r * record;
                        const at = advance_at orelse continue;
                        try self.addPair(pairs, left, try set.int(u16, base), try set.int(i16, base + 2 + at));
                    }
                }
            },
            2 => {
                const class1 = try sub.sub(try sub.int(u16, 8));
                const class2 = try sub.sub(try sub.int(u16, 10));
                const class1_count = try sub.int(u16, 12);
                const class2_count = try sub.int(u16, 14);
                const at = advance_at orelse return;
                const of_second = try self.gpa.alloc(u16, self.glyph_count);
                defer self.gpa.free(of_second);
                try classes(class2, of_second);
                const of_first = try self.gpa.alloc(u16, self.glyph_count);
                defer self.gpa.free(of_first);
                try classes(class1, of_first);
                const record = size1 + size2;
                for (covered.glyphs) |left| {
                    if (left >= self.glyph_count) continue;
                    const c1 = of_first[left];
                    if (c1 >= class1_count) continue;
                    for (of_second, 0..) |c2, right| {
                        if (c2 >= class2_count) continue;
                        const base = 16 + (@as(usize, c1) * class2_count + c2) * record;
                        try self.addPair(pairs, left, @intCast(right), try sub.int(i16, base + at));
                    }
                }
            },
            else => {},
        }
    }
};

/// Reads one glyph's bytes; running past them is a glyph whose points disagree with its flags.
const SimpleReader = struct {
    data: Table,

    fn int(self: SimpleReader, comptime T: type, at: usize) error{PointCountMismatch}!T {
        return self.data.int(T, at) catch error.PointCountMismatch;
    }
};

fn coordinate(g: SimpleReader, at: *usize, flag: u8, short_bit: u8, same_bit: u8) error{PointCountMismatch}!i32 {
    if (flag & short_bit != 0) {
        const v: i32 = try g.int(u8, at.*);
        at.* += 1;
        return if (flag & same_bit != 0) v else -v;
    }
    if (flag & same_bit != 0) return 0;
    const v = try g.int(i16, at.*);
    at.* += 2;
    return v;
}

fn narrow(v: i32) error{CoordinateOverflow}!i16 {
    return std.math.cast(i16, v) orelse error.CoordinateOverflow;
}

fn f2dot14(v: i16) f32 {
    return @as(f32, @floatFromInt(v)) / 16384.0;
}

fn tag(comptime s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

fn valueSize(format: u16) usize {
    return @as(usize, @popCount(format & 0x00FF)) * 2;
}

const Coverage = struct {
    glyphs: []u16,

    fn read(gpa: Allocator, t: Table) (ParseError || Allocator.Error)!Coverage {
        var list: std.ArrayList(u16) = .empty;
        errdefer list.deinit(gpa);
        switch (try t.int(u16, 0)) {
            1 => {
                const count = try t.int(u16, 2);
                for (0..count) |i| try list.append(gpa, try t.int(u16, 4 + i * 2));
            },
            2 => {
                const count = try t.int(u16, 2);
                for (0..count) |i| {
                    const start = try t.int(u16, 4 + i * 6);
                    const end = try t.int(u16, 6 + i * 6);
                    if (start > end) continue;
                    var g: u32 = start;
                    while (g <= end) : (g += 1) try list.append(gpa, @intCast(g));
                }
            },
            else => return error.TableOutOfRange,
        }
        return .{ .glyphs = try list.toOwnedSlice(gpa) };
    }

    fn deinit(self: *Coverage, gpa: Allocator) void {
        gpa.free(self.glyphs);
    }
};

/// Fills `out[glyph]` with its class; a glyph a class table does not list is class 0.
fn classes(t: Table, out: []u16) ParseError!void {
    @memset(out, 0);
    switch (try t.int(u16, 0)) {
        1 => {
            const first = try t.int(u16, 2);
            const count = try t.int(u16, 4);
            for (0..count) |i| {
                const g = @as(usize, first) + i;
                if (g < out.len) out[g] = try t.int(u16, 6 + i * 2);
            }
        },
        2 => {
            const count = try t.int(u16, 2);
            for (0..count) |i| {
                const start = try t.int(u16, 4 + i * 6);
                const end = try t.int(u16, 6 + i * 6);
                const class = try t.int(u16, 8 + i * 6);
                var g: usize = start;
                while (g <= end and g < out.len) : (g += 1) out[g] = class;
            }
        },
        else => return error.TableOutOfRange,
    }
}

fn readDirectory(bytes: []const u8) ParseError!Directory {
    if (bytes.len < 12) return error.NotSfnt;
    const version = std.mem.readInt(u32, bytes[0..4], .big);
    if (version == tag("OTTO")) return error.CffOutlines;
    if (version != 0x00010000 and version != tag("true")) return error.NotSfnt;
    const count = std.mem.readInt(u16, bytes[4..6], .big);
    const directory_end = 12 + @as(usize, count) * 16;
    if (directory_end > bytes.len) return error.TableOutOfRange;
    var dir: Directory = .{};
    for (0..count) |i| {
        const entry = bytes[12 + i * 16 ..][0..16];
        const t = std.mem.readInt(u32, entry[0..4], .big);
        const offset = std.mem.readInt(u32, entry[8..12], .big);
        const length = std.mem.readInt(u32, entry[12..16], .big);
        if (offset < directory_end or offset > bytes.len or bytes.len - offset < length) return error.TableOutOfRange;
        const table: Table = .{ .data = bytes[offset..][0..length] };
        const slot: ?*?Table = switch (t) {
            tag("head") => &dir.head,
            tag("maxp") => &dir.maxp,
            tag("hhea") => &dir.hhea,
            tag("hmtx") => &dir.hmtx,
            tag("OS/2") => &dir.os2,
            tag("cmap") => &dir.cmap,
            tag("loca") => &dir.loca,
            tag("glyf") => &dir.glyf,
            tag("kern") => &dir.kern,
            tag("GPOS") => &dir.gpos,
            tag("CFF "), tag("CFF2") => blk: {
                dir.cff = true;
                break :blk null;
            },
            else => null,
        };
        // The first of a repeated tag is the one read, as every other reader does.
        if (slot) |s| if (s.* == null) {
            s.* = table;
        };
    }
    return dir;
}

fn lessByCodepoint(_: void, a: font.MapEntry, b: font.MapEntry) bool {
    return a.codepoint < b.codepoint;
}

fn lessByPair(_: void, a: font.Pair, b: font.Pair) bool {
    return (@as(u32, a.left) << 16 | a.right) < (@as(u32, b.left) << 16 | b.right);
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;
const fixture = @import("sfnt_fixture.zig");

fn compileFixture(gpa: Allocator, spec: fixture.Spec) !Compiled {
    const bytes = try fixture.build(gpa, spec);
    defer gpa.free(bytes);
    var failure: ParseFailure = undefined;
    return compile(gpa, bytes, &failure);
}

test "a fixture compiles to the outlines, map and metrics it was built from" {
    const gpa = testing.allocator;
    var c = try compileFixture(gpa, fixture.basic());
    defer c.deinit(gpa);
    try testing.expectEqual(@as(u16, 1000), c.metrics.units_per_em);
    try testing.expectEqual(@as(i16, 800), c.metrics.ascender);
    try testing.expectEqual(@as(i16, -200), c.metrics.descender);
    try testing.expectEqual(@as(usize, 5), c.glyphs.len);
    try testing.expectEqual(@as(usize, 4), c.map.len);
    try testing.expectEqual(font.MapEntry{ .codepoint = 'A', .glyph = 2 }, c.map[1]);
    // The triangle: three points, the apex off the curve, and its box from its points.
    const tri = c.glyphs[2];
    try testing.expectEqual(@as(u16, 1), tri.contours);
    try testing.expectEqual(@as(u16, 640), tri.advance);
    try testing.expectEqual(@as(i16, 20), tri.lsb);
    try testing.expectEqual([4]i16{ 20, 0, 620, 720 }, [4]i16{ tri.x_min, tri.y_min, tri.x_max, tri.y_max });
    const apex = c.points[c.contours[tri.first_contour].first_point + 2];
    try testing.expectEqual(font.Point{ .x = 320, .y = 720, .on_curve = false }, apex);
    // The space has no outline and no box.
    try testing.expectEqual(@as(u16, 0), c.glyphs[1].contours);
    // Glyph 3 has the short metrics of a font whose numberOfHMetrics is 3: the last advance.
    try testing.expectEqual(@as(u16, 640), c.glyphs[3].advance);
    try testing.expectEqual(@as(i16, 7), c.glyphs[3].lsb);
    // And the compiled font is one `font.write` accepts.
    const bytes = try font.write(gpa, c.description());
    gpa.free(bytes);
}

test "a composite is flattened: offset, scaled, and nested, with its box from its points" {
    const gpa = testing.allocator;
    var c = try compileFixture(gpa, fixture.basic());
    defer c.deinit(gpa);
    // Glyph 4 is the triangle at (+100, -50) and the square scaled by a half, nested once.
    const comp = c.glyphs[4];
    try testing.expectEqual(@as(u16, 2), comp.contours);
    const tri = c.contours[comp.first_contour];
    try testing.expectEqual(font.Point{ .x = 120, .y = -50, .on_curve = true }, c.points[tri.first_point]);
    try testing.expectEqual(font.Point{ .x = 420, .y = 670, .on_curve = false }, c.points[tri.first_point + 2]);
    const sq = c.contours[comp.first_contour + 1];
    try testing.expectEqual(font.Point{ .x = 25, .y = 0, .on_curve = true }, c.points[sq.first_point]);
    try testing.expectEqual(font.Point{ .x = 275, .y = 350, .on_curve = true }, c.points[sq.first_point + 2]);
    try testing.expectEqual([4]i16{ 25, -50, 720, 670 }, [4]i16{ comp.x_min, comp.y_min, comp.x_max, comp.y_max });
}

test "format 4 and format 12 maps agree, and typographic metrics are used when asked for" {
    const gpa = testing.allocator;
    var spec = fixture.basic();
    var four = try compileFixture(gpa, spec);
    defer four.deinit(gpa);
    spec.cmap_format = .f12;
    spec.typo = .{ .ascender = 900, .descender = -300, .line_gap = 50 };
    var twelve = try compileFixture(gpa, spec);
    defer twelve.deinit(gpa);
    try testing.expectEqualSlices(font.MapEntry, four.map, twelve.map);
    try testing.expectEqual(@as(i16, 900), twelve.metrics.ascender);
    try testing.expectEqual(@as(i16, -300), twelve.metrics.descender);
    try testing.expectEqual(@as(i16, 50), twelve.metrics.line_gap);
    // Format 12 reaches past the Basic Multilingual Plane, which format 4 cannot.
    const wide = [_]font.MapEntry{ .{ .codepoint = 'A', .glyph = 2 }, .{ .codepoint = 0x1F600, .glyph = 4 } };
    spec.cmap = &wide;
    var emoji = try compileFixture(gpa, spec);
    defer emoji.deinit(gpa);
    try testing.expectEqualSlices(font.MapEntry, &wide, emoji.map);
}

test "kern, GPOS pairs and GPOS classes give the same pairs, and GPOS wins over kern" {
    const gpa = testing.allocator;
    const want = [_]font.Pair{ .{ .left = 2, .right = 2, .adjust = -30 }, .{ .left = 2, .right = 4, .adjust = 15 }, .{ .left = 4, .right = 2, .adjust = -60 } };
    var spec = fixture.basic();
    spec.kern = &want;
    var from_kern = try compileFixture(gpa, spec);
    defer from_kern.deinit(gpa);
    try testing.expectEqualSlices(font.Pair, &want, from_kern.pairs);

    spec.kern = &.{};
    spec.gpos = &want;
    var from_pairs = try compileFixture(gpa, spec);
    defer from_pairs.deinit(gpa);
    try testing.expectEqualSlices(font.Pair, &want, from_pairs.pairs);

    spec.gpos_format = .classes;
    var from_classes = try compileFixture(gpa, spec);
    defer from_classes.deinit(gpa);
    try testing.expectEqualSlices(font.Pair, &want, from_classes.pairs);

    spec.gpos_format = .extension;
    var from_extension = try compileFixture(gpa, spec);
    defer from_extension.deinit(gpa);
    try testing.expectEqualSlices(font.Pair, &want, from_extension.pairs);

    const other = [_]font.Pair{.{ .left = 1, .right = 1, .adjust = 99 }};
    spec.kern = &other;
    spec.gpos_format = .pairs;
    var both = try compileFixture(gpa, spec);
    defer both.deinit(gpa);
    try testing.expectEqualSlices(font.Pair, &want, both.pairs);
}

fn expectRefused(bytes: []const u8, err: ParseError, table: []const u8) !void {
    var failure: ParseFailure = undefined;
    try testing.expectError(err, compile(testing.allocator, bytes, &failure));
    try testing.expectEqual(err, failure.err);
    try testing.expectEqualStrings(table, failure.table);
    try testing.expect(describeParseError(err).len != 0);
}

test "every malformation of a font is refused by name, in its table" {
    const gpa = testing.allocator;
    const good = try fixture.build(gpa, fixture.basic());
    defer gpa.free(good);
    const bytes = try gpa.dupe(u8, good);
    defer gpa.free(bytes);
    const at = fixture.tableRange;

    try expectRefused(good[0..8], error.NotSfnt, "");
    @memcpy(bytes[0..4], "ttcf");
    try expectRefused(bytes, error.NotSfnt, "");
    @memcpy(bytes[0..4], "OTTO");
    try expectRefused(bytes, error.CffOutlines, "");

    // A table renamed is a table missing; glyf renamed to CFF is PostScript outlines.
    @memcpy(bytes, good);
    @memcpy(bytes[at(good, "glyf").entry..][0..4], "CFF ");
    try expectRefused(bytes, error.CffOutlines, "");
    for ([_][]const u8{ "head", "maxp", "hhea", "hmtx", "cmap", "loca", "glyf" }) |t| {
        @memcpy(bytes, good);
        @memcpy(bytes[at(good, t).entry..][0..4], "zzzz");
        try expectRefused(bytes, error.MissingTable, t);
    }

    // A table past the file, and one overlapping the directory.
    @memcpy(bytes, good);
    std.mem.writeInt(u32, bytes[at(good, "hmtx").entry + 12 ..][0..4], 1 << 20, .big);
    try expectRefused(bytes, error.TableOutOfRange, "");
    @memcpy(bytes, good);
    std.mem.writeInt(u32, bytes[at(good, "hmtx").entry + 8 ..][0..4], 4, .big);
    try expectRefused(bytes, error.TableOutOfRange, "");

    const head = at(good, "head").offset;
    @memcpy(bytes, good);
    bytes[head + 12] = 0;
    try expectRefused(bytes, error.InvalidHeader, "head");
    @memcpy(bytes, good);
    std.mem.writeInt(i16, bytes[head + 50 ..][0..2], 2, .big);
    try expectRefused(bytes, error.InvalidHeader, "head");
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[head + 18 ..][0..2], 8, .big);
    try expectRefused(bytes, error.UnitsPerEmOutOfRange, "head");

    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[at(good, "maxp").offset + 4 ..][0..2], 0, .big);
    try expectRefused(bytes, error.NoGlyphs, "maxp");

    const hhea = at(good, "hhea").offset;
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[hhea + 34 ..][0..2], 0, .big);
    try expectRefused(bytes, error.InvalidMetrics, "hhea");
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[hhea + 34 ..][0..2], 6, .big);
    try expectRefused(bytes, error.InvalidMetrics, "hhea");

    // loca: glyph 2's start after glyph 3's, and the last offset past glyf.
    const loca = at(good, "loca").offset;
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[loca + 4 ..][0..2], 0x7fff, .big);
    try expectRefused(bytes, error.LocaNotMonotonic, "loca");
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[loca + 10 ..][0..2], 0x7fff, .big);
    try expectRefused(bytes, error.TableOutOfRange, "glyf");

    // The square, glyph 0: contour ends that do not increase, and flags past its bytes.
    const glyf = at(good, "glyf").offset;
    @memcpy(bytes, good);
    std.mem.writeInt(i16, bytes[glyf..][0..2], 2, .big);
    try expectRefused(bytes, error.PointCountMismatch, "glyf");
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[glyf + 10 ..][0..2], 200, .big);
    try expectRefused(bytes, error.PointCountMismatch, "glyf");

    // The composite, glyph 4, edited at its first component.
    const comp = glyf + fixture.glyphOffset(good, 4);
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[comp + 12 ..][0..2], 4, .big);
    try expectRefused(bytes, error.CompositeCycle, "glyf");
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[comp + 12 ..][0..2], 9, .big);
    try expectRefused(bytes, error.InvalidComponent, "glyf");
    @memcpy(bytes, good);
    bytes[comp + 11] &= ~@as(u8, 0x02);
    try expectRefused(bytes, error.CompositePointMatching, "glyf");
    @memcpy(bytes, good);
    std.mem.writeInt(i16, bytes[comp + 14 ..][0..2], 32700, .big);
    try expectRefused(bytes, error.CoordinateOverflow, "glyf");

    // cmap: no Unicode subtable.
    const cmap = at(good, "cmap").offset;
    @memcpy(bytes, good);
    std.mem.writeInt(u16, bytes[cmap + 4 ..][0..2], 1, .big);
    try expectRefused(bytes, error.NoUnicodeCmap, "cmap");

    // A format 12 subtable whose groups overlap.
    var spec = fixture.basic();
    spec.cmap_format = .f12;
    const twelve = try fixture.build(gpa, spec);
    defer gpa.free(twelve);
    const groups = fixture.tableRange(twelve, "cmap").offset + 12 + 16;
    std.mem.writeInt(u32, twelve[groups + 12 ..][0..4], 0x20, .big);
    try expectRefused(twelve, error.InvalidCmap, "cmap");
}

test "a composite nested past the limit is refused, and one at it is not" {
    const gpa = testing.allocator;
    var glyphs: [max_composite_depth + 3]fixture.Glyph = undefined;
    glyphs[0] = fixture.basic().glyphs[0];
    var components: [max_composite_depth + 2]fixture.Component = undefined;
    for (1..glyphs.len) |i| {
        components[i - 1] = .{ .glyph = @intCast(i - 1) };
        glyphs[i] = .{ .advance = 500, .components = components[i - 1 ..][0..1] };
    }
    var spec = fixture.basic();
    spec.glyphs = glyphs[0 .. max_composite_depth + 1];
    spec.cmap = &.{};
    spec.long_metrics = null;
    var ok = try compileFixture(gpa, spec);
    ok.deinit(gpa);
    spec.glyphs = glyphs[0 .. max_composite_depth + 2];
    const bytes = try fixture.build(gpa, spec);
    defer gpa.free(bytes);
    try expectRefused(bytes, error.CompositeCycle, "glyf");
}

test "too many kerning pairs are refused" {
    const gpa = testing.allocator;
    // A class table expanding to every pair of 1,100 glyphs, over the cap.
    var glyphs: [1100]fixture.Glyph = undefined;
    for (&glyphs) |*g| g.* = .{ .advance = 500 };
    var spec = fixture.basic();
    spec.glyphs = &glyphs;
    spec.cmap = &.{};
    spec.long_metrics = null;
    spec.gpos = &.{.{ .left = 0, .right = 0, .adjust = -5 }};
    spec.gpos_format = .everything;
    const bytes = try fixture.build(gpa, spec);
    defer gpa.free(bytes);
    try expectRefused(bytes, error.TooManyPairs, "GPOS");
}

test "Go Regular compiles to what stb_truetype reads from it, and its bytes are pinned" {
    // `scripts/m43/compare.py` checked every glyph's map entry, advance, side bearing, contour
    // count and box against stb_truetype 1.26 (2026-11-18): no difference. These are the facts
    // that check left, held here so a change to the reader shows.
    const gpa = testing.allocator;
    const ttf = @embedFile("testdata/fonts/Go-Regular.ttf");
    var failure: ParseFailure = undefined;
    var c = try compile(gpa, ttf, &failure);
    defer c.deinit(gpa);
    try testing.expectEqual(font.Metrics{ .units_per_em = 2048, .ascender = 1935, .descender = -432, .line_gap = 0 }, c.metrics);
    try testing.expectEqual(@as(usize, 712), c.glyphs.len);
    try testing.expectEqual(@as(usize, 709), c.map.len);
    try testing.expectEqual(@as(usize, 1406), c.contours.len);
    try testing.expectEqual(@as(usize, 16927), c.points.len);
    try testing.expectEqual(@as(usize, 0), c.pairs.len);
    try testing.expectEqual(font.MapEntry{ .codepoint = 'A', .glyph = 36 }, c.map[
        std.sort.binarySearch(font.MapEntry, c.map, @as(u32, 'A'), struct {
            fn order(cp: u32, e: font.MapEntry) std.math.Order {
                return std.math.order(cp, e.codepoint);
            }
        }.order).?
    ]);
    const a = c.glyphs[36];
    try testing.expectEqual([7]i32{ 1366, 19, 2, 19, 0, 1342, 1480 }, [7]i32{ a.advance, a.lsb, a.contours, a.x_min, a.y_min, a.x_max, a.y_max });
    const bytes = try font.write(gpa, c.description());
    defer gpa.free(bytes);
    try testing.expectEqual(@as(usize, 101020), bytes.len);
    try testing.expectEqual(@as(u64, 0x267906836027a1b3), std.hash.Wyhash.hash(0, bytes));
}
