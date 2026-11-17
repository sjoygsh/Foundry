//! `foundry:color_lut` — a display-referred colour lookup table, as an asset (`docs/design/
//! tone.md` §7.2, ADR-0093).
//!
//! **Authored as a `.cube` file, shipped as a `.flut`.** `.cube` is Adobe's text format, the one
//! Resolve, Photoshop and most graders write; a shipped build never parses text (CLAUDE.md §6),
//! so `author` compiles it here, as it compiles a `.grid` into an `.fgrid`, and the path still
//! only derives the ID (ADR-0021).
//!
//! ```
//! 0   magic            [4]u8   "FLUT"
//! 4   format_version   u32
//! 8   size             u32     entries along each axis, 2 to 64
//! 12  reserved         u32     zero
//! 16  texels           rgba16_float[size³], little-endian, alpha 1
//! ```
//!
//! **Texel order is the `.cube` file's: red fastest, then green, then blue.** Entry
//! `(r, g, b)` is at `r + size·(g + size·b)`. `render3d` uploads it as one `d2` texture `size²`
//! wide and `size` high, blue slices side by side, and interpolates between slices itself, so
//! the RHI needs no third texture kind (§7.2).
//!
//! **What is refused, by name:** a 1D table, a size outside 2 to 64, a domain other than 0 to 1,
//! a keyword this build does not know or one repeated, a keyword after the data, a line that is
//! not three numbers, a number that is not finite or does not fit `f16`, and a table that is
//! not `size³` rows. A `.cube` file is untrusted input (CLAUDE.md §5).

const std = @import("std");

const registry_mod = @import("registry.zig");
const schemas = @import("schemas.zig");

const Allocator = std.mem.Allocator;
const Loader = registry_mod.Loader;
const Record = @import("data").store.Record;
const Payload = registry_mod.Payload;

pub const name = schemas.color_lut_name;
/// The runtime form.
pub const extension = schemas.color_lut_extension;
/// The authoring form `author` compiles into one.
pub const text_extension = "cube";

pub const magic = "FLUT";
/// Bumped when the layout above changes. In a field, not in the magic (I8).
pub const format_version: u32 = 1;
pub const header_size: usize = 16;

pub const min_size: u32 = 2;
pub const max_size: u32 = 64;
/// The largest finite `f16`.
pub const max_value: f32 = 65504;

/// A decoded table. **Owns `texels`.**
pub const ColorLut = struct {
    size: u32,
    /// `size³` entries of red, green, blue and alpha as `f16` bits, in the file's order.
    texels: []u16,

    pub fn deinit(self: *ColorLut, gpa: Allocator) void {
        gpa.free(self.texels);
        self.* = .{ .size = 0, .texels = &.{} };
    }

    /// Entry `(r, g, b)`, in linear 0..1 output of the table.
    pub fn entry(self: ColorLut, r: u32, g: u32, b: u32) [3]f32 {
        const i = (@as(usize, b) * self.size + g) * self.size + r;
        return .{ half(self.texels[i * 4]), half(self.texels[i * 4 + 1]), half(self.texels[i * 4 + 2]) };
    }

    /// The texel bytes as `render3d` uploads them.
    pub fn bytes(self: ColorLut) []const u8 {
        return std.mem.sliceAsBytes(self.texels);
    }
};

fn half(bits: u16) f32 {
    return @floatCast(@as(f16, @bitCast(bits)));
}

fn halfBits(value: f32) u16 {
    return @bitCast(@as(f16, @floatCast(value)));
}

pub const ReadError = error{
    /// Too short, or the magic is not `FLUT`.
    NotALut,
    /// The magic is right and the version is not one this build reads.
    UnsupportedVersion,
    /// A size out of range, a reserved word that is not zero, a length that disagrees with
    /// the size, or a texel that is not finite.
    Malformed,
};

/// The format version of `bytes`, or null if it is not a table at all.
pub fn versionOf(bytes: []const u8) ?u32 {
    if (bytes.len < header_size) return null;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return null;
    return std.mem.readInt(u32, bytes[4..8], .little);
}

/// Decodes a table, copying its texels into host order.
pub fn read(gpa: Allocator, bytes: []const u8) (ReadError || Allocator.Error)!ColorLut {
    const version = versionOf(bytes) orelse return error.NotALut;
    if (version != format_version) return error.UnsupportedVersion;
    const size = std.mem.readInt(u32, bytes[8..12], .little);
    if (size < min_size or size > max_size) return error.Malformed;
    if (std.mem.readInt(u32, bytes[12..16], .little) != 0) return error.Malformed;
    const count = @as(usize, size) * size * size * 4;
    const payload = bytes[header_size..];
    if (payload.len != count * 2) return error.Malformed;
    const texels = try gpa.alloc(u16, count);
    errdefer gpa.free(texels);
    for (texels, 0..) |*t, i| {
        t.* = std.mem.readInt(u16, payload[i * 2 ..][0..2], .little);
        if (!std.math.isFinite(half(t.*))) return error.Malformed;
    }
    return .{ .size = size, .texels = texels };
}

pub const WriteError = error{InvalidLut};

/// Encodes `size³` RGB entries, red fastest. The caller owns the returned bytes.
pub fn write(gpa: Allocator, size: u32, rgb: []const [3]f32) (WriteError || Allocator.Error)![]u8 {
    if (size < min_size or size > max_size) return error.InvalidLut;
    const count = @as(usize, size) * size * size;
    if (rgb.len != count) return error.InvalidLut;
    const out = try gpa.alloc(u8, header_size + count * 8);
    errdefer gpa.free(out);
    @memcpy(out[0..4], magic);
    std.mem.writeInt(u32, out[4..8], format_version, .little);
    std.mem.writeInt(u32, out[8..12], size, .little);
    std.mem.writeInt(u32, out[12..16], 0, .little);
    for (rgb, 0..) |entry, i| {
        for (entry) |v| if (!std.math.isFinite(v) or @abs(v) > max_value) return error.InvalidLut;
        const at = out[header_size + i * 8 ..];
        std.mem.writeInt(u16, at[0..2], halfBits(entry[0]), .little);
        std.mem.writeInt(u16, at[2..4], halfBits(entry[1]), .little);
        std.mem.writeInt(u16, at[4..6], halfBits(entry[2]), .little);
        std.mem.writeInt(u16, at[6..8], halfBits(1), .little);
    }
    return out;
}

pub const ParseError = error{
    /// No `LUT_3D_SIZE`.
    MissingSize,
    /// `LUT_1D_SIZE` or `LUT_1D_INPUT_RANGE`: a 1D table is not a grade this build applies.
    OneDimensional,
    /// A size that is not a whole number from 2 to 64.
    InvalidSize,
    /// `DOMAIN_MIN`, `DOMAIN_MAX` or `LUT_3D_INPUT_RANGE` other than 0 to 1.
    UnsupportedDomain,
    /// A keyword the format does not define.
    UnknownKeyword,
    /// A keyword given twice.
    DuplicateKeyword,
    /// A keyword after the first row of data.
    KeywordAfterData,
    /// A row that is not three numbers, or a keyword with the wrong arguments.
    MalformedLine,
    /// A number that is not finite or does not fit `f16`.
    InvalidValue,
    /// A table that is not `size³` rows.
    WrongCount,
};

/// Where a parse went wrong, so `fpack` can point at a line.
pub const ParseFailure = struct {
    err: ParseError,
    /// 1-based. Zero when the failure is the file as a whole.
    line: u32 = 0,
    /// The offending token, borrowed from the input. Empty when there is none.
    token: []const u8 = "",
};

/// A parsed `.cube`: its size and `size³` RGB rows, red fastest. The caller owns `rgb`.
pub const Parsed = struct {
    size: u32,
    rgb: [][3]f32,

    pub fn deinit(self: *Parsed, gpa: Allocator) void {
        gpa.free(self.rgb);
        self.* = .{ .size = 0, .rgb = &.{} };
    }
};

/// Parses a `.cube` file (Adobe Cube LUT Specification 1.0). `#` runs to the end of a line;
/// `TITLE` is read and ignored; the keywords come before the data.
pub fn parseText(gpa: Allocator, text: []const u8, failure: *ParseFailure) (ParseError || Allocator.Error)!Parsed {
    var rows: std.ArrayList([3]f32) = .empty;
    errdefer rows.deinit(gpa);
    var size: ?u32 = null;
    var seen: struct { title: bool = false, min: bool = false, max: bool = false, range: bool = false } = .{};
    var line_number: u32 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        line_number += 1;
        const line = std.mem.trimEnd(u8, raw, "\r");
        const body = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        var tokens = std.mem.tokenizeAny(u8, body, " \t");
        const first = tokens.next() orelse continue;
        const fail = struct {
            fn at(f: *ParseFailure, err: ParseError, n: u32, token: []const u8) ParseError {
                f.* = .{ .err = err, .line = n, .token = token };
                return err;
            }
        }.at;

        if (std.ascii.isAlphabetic(first[0])) {
            if (rows.items.len != 0) return fail(failure, error.KeywordAfterData, line_number, first);
            if (std.mem.eql(u8, first, "TITLE")) {
                if (seen.title) return fail(failure, error.DuplicateKeyword, line_number, first);
                seen.title = true;
            } else if (std.mem.eql(u8, first, "LUT_3D_SIZE")) {
                if (size != null) return fail(failure, error.DuplicateKeyword, line_number, first);
                const token = tokens.next() orelse return fail(failure, error.MalformedLine, line_number, first);
                if (tokens.next() != null) return fail(failure, error.MalformedLine, line_number, first);
                const n = std.fmt.parseInt(u32, token, 10) catch return fail(failure, error.InvalidSize, line_number, token);
                if (n < min_size or n > max_size) return fail(failure, error.InvalidSize, line_number, token);
                size = n;
            } else if (std.mem.eql(u8, first, "LUT_1D_SIZE") or std.mem.eql(u8, first, "LUT_1D_INPUT_RANGE")) {
                return fail(failure, error.OneDimensional, line_number, first);
            } else if (std.mem.eql(u8, first, "DOMAIN_MIN") or std.mem.eql(u8, first, "DOMAIN_MAX")) {
                const is_min = std.mem.eql(u8, first, "DOMAIN_MIN");
                const flag = if (is_min) &seen.min else &seen.max;
                if (flag.*) return fail(failure, error.DuplicateKeyword, line_number, first);
                flag.* = true;
                const want: f32 = if (is_min) 0 else 1;
                var count: u32 = 0;
                while (tokens.next()) |token| : (count += 1) {
                    const v = std.fmt.parseFloat(f32, token) catch return fail(failure, error.MalformedLine, line_number, token);
                    if (v != want) return fail(failure, error.UnsupportedDomain, line_number, token);
                }
                if (count != 3) return fail(failure, error.MalformedLine, line_number, first);
            } else if (std.mem.eql(u8, first, "LUT_3D_INPUT_RANGE")) {
                if (seen.range) return fail(failure, error.DuplicateKeyword, line_number, first);
                seen.range = true;
                const lo = tokens.next() orelse return fail(failure, error.MalformedLine, line_number, first);
                const hi = tokens.next() orelse return fail(failure, error.MalformedLine, line_number, first);
                if (tokens.next() != null) return fail(failure, error.MalformedLine, line_number, first);
                const a = std.fmt.parseFloat(f32, lo) catch return fail(failure, error.MalformedLine, line_number, lo);
                const b = std.fmt.parseFloat(f32, hi) catch return fail(failure, error.MalformedLine, line_number, hi);
                if (a != 0 or b != 1) return fail(failure, error.UnsupportedDomain, line_number, first);
            } else return fail(failure, error.UnknownKeyword, line_number, first);
            continue;
        }

        var entry: [3]f32 = undefined;
        var column: u32 = 0;
        var token: ?[]const u8 = first;
        while (token) |t| : (token = tokens.next()) {
            if (column == 3) return fail(failure, error.MalformedLine, line_number, t);
            const v = std.fmt.parseFloat(f32, t) catch return fail(failure, error.MalformedLine, line_number, t);
            if (!std.math.isFinite(v) or @abs(v) > max_value) return fail(failure, error.InvalidValue, line_number, t);
            entry[column] = v;
            column += 1;
        }
        if (column != 3) return fail(failure, error.MalformedLine, line_number, first);
        try rows.append(gpa, entry);
    }
    const n = size orelse {
        failure.* = .{ .err = error.MissingSize };
        return error.MissingSize;
    };
    if (rows.items.len != @as(usize, n) * n * n) {
        failure.* = .{ .err = error.WrongCount };
        return error.WrongCount;
    }
    return .{ .size = n, .rgb = try rows.toOwnedSlice(gpa) };
}

/// A one-line explanation of a parse failure, for a diagnostic.
pub fn describeParseError(err: ParseError) []const u8 {
    return switch (err) {
        error.MissingSize => "a .cube file needs LUT_3D_SIZE",
        error.OneDimensional => "is a 1D table; a colour grade needs a 3D one (LUT_3D_SIZE)",
        error.InvalidSize => "LUT_3D_SIZE must be a whole number from 2 to 64",
        error.UnsupportedDomain => "the domain must be 0 to 1 (DOMAIN_MIN 0 0 0, DOMAIN_MAX 1 1 1)",
        error.UnknownKeyword => "is not a .cube keyword this build reads (TITLE, LUT_3D_SIZE, DOMAIN_MIN, DOMAIN_MAX, LUT_3D_INPUT_RANGE)",
        error.DuplicateKeyword => "names a keyword a second time",
        error.KeywordAfterData => "keywords must come before the table",
        error.MalformedLine => "expected three numbers, or a keyword and its arguments",
        error.InvalidValue => "a value is not finite or is beyond 65504",
        error.WrongCount => "the table does not have LUT_3D_SIZE cubed rows",
    };
}

/// The loader to hand `Registry.registerLoader`. A table needs nothing but an allocator; the
/// payload is a `ColorLut` the loader owns. `render3d` uploads it (Step 3).
pub fn colorLutLoader() Loader {
    return .{
        .schema = schemas.color_lut.id,
        .ctx = null,
        .load = load,
        .unload = unload,
        .split = .{ .decode = decode, .finish = registry_mod.adoptDecoded, .discard = discard, .after_finish = .adopt },
    };
}

fn load(_: ?*anyopaque, gpa: Allocator, record: Record, bytes: []const u8) registry_mod.LoadError!Payload {
    return colorLutLoader().loadWhole(gpa, record, bytes);
}

fn discard(gpa: Allocator, decoded: registry_mod.Decoded) void {
    unload(null, gpa, .{ .bits = decoded.bits });
}

fn decode(_: ?*const anyopaque, gpa: Allocator, _: Record, bytes: []const u8) registry_mod.LoadError!registry_mod.Decoded {
    const lut = gpa.create(ColorLut) catch return error.OutOfMemory;
    errdefer gpa.destroy(lut);
    lut.* = read(gpa, bytes) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedVersion => error.UnsupportedVersion,
        error.NotALut, error.Malformed => error.InvalidAsset,
    };
    return registry_mod.Decoded.fromPointer(lut);
}

fn unload(_: ?*anyopaque, gpa: Allocator, payload: Payload) void {
    const lut: *ColorLut = @ptrCast(@alignCast(payload.pointer().?));
    lut.deinit(gpa);
    gpa.destroy(lut);
}

/// The loaded table behind an asset payload.
pub fn fromPayload(payload: Payload) *const ColorLut {
    return @ptrCast(@alignCast(payload.pointer().?));
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

/// The identity table of `size`, as a `.cube` file.
fn identityText(gpa: Allocator, size: u32) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.print(gpa, "TITLE \"identity\"\n# a comment\nLUT_3D_SIZE {d}\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n\n", .{size});
    const step = 1.0 / @as(f32, @floatFromInt(size - 1));
    var b: u32 = 0;
    while (b < size) : (b += 1) {
        var g: u32 = 0;
        while (g < size) : (g += 1) {
            var r: u32 = 0;
            while (r < size) : (r += 1) try out.print(gpa, "{d} {d} {d}\r\n", .{
                @as(f32, @floatFromInt(r)) * step, @as(f32, @floatFromInt(g)) * step, @as(f32, @floatFromInt(b)) * step,
            });
        }
    }
    return out.toOwnedSlice(gpa);
}

test "an identity .cube compiles, reads back red fastest, and pins its bytes" {
    const gpa = testing.allocator;
    const text = try identityText(gpa, 3);
    defer gpa.free(text);
    var failure: ParseFailure = undefined;
    var parsed = try parseText(gpa, text, &failure);
    defer parsed.deinit(gpa);
    try testing.expectEqual(@as(u32, 3), parsed.size);
    const bytes = try write(gpa, parsed.size, parsed.rgb);
    defer gpa.free(bytes);
    try testing.expectEqual(@as(usize, header_size + 27 * 8), bytes.len);
    var lut = try read(gpa, bytes);
    defer lut.deinit(gpa);
    try testing.expectEqual([3]f32{ 0.5, 0, 1 }, lut.entry(1, 0, 2));
    try testing.expectEqual([3]f32{ 1, 1, 1 }, lut.entry(2, 2, 2));
    try testing.expectEqual(@as(f32, 1), half(lut.texels[3]));
    try testing.expectEqual(@as(u64, 0x032124e2a1d79f55), std.hash.Wyhash.hash(0, bytes));
}

test "every malformed .cube is refused by name at its line" {
    const gpa = testing.allocator;
    const cases = [_]struct { text: []const u8, err: ParseError, line: u32 }{
        .{ .text = "0 0 0\n", .err = error.MissingSize, .line = 0 },
        .{ .text = "LUT_1D_SIZE 16\n", .err = error.OneDimensional, .line = 1 },
        .{ .text = "LUT_3D_SIZE 1\n", .err = error.InvalidSize, .line = 1 },
        .{ .text = "LUT_3D_SIZE 65\n", .err = error.InvalidSize, .line = 1 },
        .{ .text = "LUT_3D_SIZE two\n", .err = error.InvalidSize, .line = 1 },
        .{ .text = "LUT_3D_SIZE 2\nDOMAIN_MIN -1 0 0\n", .err = error.UnsupportedDomain, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\nDOMAIN_MAX 1 2 1\n", .err = error.UnsupportedDomain, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0 4\n", .err = error.UnsupportedDomain, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\nLUT_SHAPER 2\n", .err = error.UnknownKeyword, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\nLUT_3D_SIZE 2\n", .err = error.DuplicateKeyword, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\n0 0 0\nTITLE \"x\"\n", .err = error.KeywordAfterData, .line = 3 },
        .{ .text = "LUT_3D_SIZE 2\n0 0\n", .err = error.MalformedLine, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\n0 0 0 0\n", .err = error.MalformedLine, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\n0 x 0\n", .err = error.MalformedLine, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\n0 nan 0\n", .err = error.InvalidValue, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\n0 70000 0\n", .err = error.InvalidValue, .line = 2 },
        .{ .text = "LUT_3D_SIZE 2\n0 0 0\n", .err = error.WrongCount, .line = 0 },
    };
    for (cases) |case| {
        var failure: ParseFailure = undefined;
        try testing.expectError(case.err, parseText(gpa, case.text, &failure));
        try testing.expectEqual(case.err, failure.err);
        try testing.expectEqual(case.line, failure.line);
        try testing.expect(describeParseError(case.err).len != 0);
    }
}

test "a damaged or future .flut is refused by its reader" {
    const gpa = testing.allocator;
    const text = try identityText(gpa, 2);
    defer gpa.free(text);
    var failure: ParseFailure = undefined;
    var parsed = try parseText(gpa, text, &failure);
    defer parsed.deinit(gpa);
    const bytes = try write(gpa, 2, parsed.rgb);
    defer gpa.free(bytes);

    try testing.expectError(error.NotALut, read(gpa, bytes[0..8]));
    var copy = try gpa.dupe(u8, bytes);
    defer gpa.free(copy);
    std.mem.writeInt(u32, copy[4..8], 2, .little);
    try testing.expectError(error.UnsupportedVersion, read(gpa, copy));
    @memcpy(copy, bytes);
    std.mem.writeInt(u32, copy[8..12], 65, .little);
    try testing.expectError(error.Malformed, read(gpa, copy));
    @memcpy(copy, bytes);
    std.mem.writeInt(u32, copy[12..16], 1, .little);
    try testing.expectError(error.Malformed, read(gpa, copy));
    @memcpy(copy, bytes);
    std.mem.writeInt(u16, copy[header_size..][0..2], 0x7c00, .little); // +inf
    try testing.expectError(error.Malformed, read(gpa, copy));
    try testing.expectError(error.Malformed, read(gpa, bytes[0 .. bytes.len - 2]));
    try testing.expectError(error.InvalidLut, write(gpa, 2, parsed.rgb[0..7]));
}
