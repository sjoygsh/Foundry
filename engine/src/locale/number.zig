//! Numbers written in a locale's symbols (`docs/design/localization.md` §5.2).
//!
//! A number is turned into its decimal digits first, as an integer of digits and a count of
//! fraction digits, and both what is written and its plural operands are read from those
//! digits. So a plural selects by the number the player sees, never by a float's binary value
//! (§4): `1.0` written as `1` is `one` in English, and `1.5` is `other`.
//!
//! **The three styles:**
//! - `number` writes up to three fraction digits, rounded half to even and trailing zeros
//!   trimmed;
//! - `integer` rounds half to even to a whole number;
//! - `percent` multiplies by 100 and rounds as `integer` does, then writes `%`.
//!
//! **Grouping** follows CLDR: a group of `group_size` digits, and none at all below
//! `group_size + group_min` integer digits, so Polish (`group_min` 2) writes 1000 whole and
//! 10 000 grouped. The minus sign is `-` and the percent sign `%` directly after the number,
//! as both are in every shipped locale; a locale's own percent pattern (French's spaced `%`)
//! and secondary grouping are M147's, with currency.
//!
//! Nothing here allocates: the writer is the caller's.

const std = @import("std");
const plural = @import("plural.zig");

const Writer = std.Io.Writer;

pub const Style = enum { number, integer, percent };

/// The most fraction digits `number` writes.
pub const max_fraction: u8 = 3;

/// The largest magnitude written. Past it, digits would no longer fit a `u64` once scaled.
pub const max_magnitude: f64 = 1e15;

/// A locale's number symbols (`foundry:locale`'s `decimal`, `group`, `group_size` and
/// `group_min`).
pub const Symbols = struct {
    decimal: []const u8 = ".",
    group: []const u8 = ",",
    group_size: u8 = 3,
    group_min: u8 = 1,
};

pub const Error = error{
    /// Not a number (NaN or infinite), or past `max_magnitude`, or an integer whose percent
    /// overflows.
    OutOfRange,
};

/// A number as the digits it will be written with.
pub const Number = struct {
    negative: bool = false,
    /// The digits, integer and fraction together: `150` with `v` 2 is `1.50`.
    scaled: u64 = 0,
    /// Fraction digits written.
    v: u8 = 0,
    percent: bool = false,

    pub fn fromInt(value: i64, style: Style) Error!Number {
        const magnitude: u64 = @abs(value);
        const scaled = if (style == .percent) std.math.mul(u64, magnitude, 100) catch return error.OutOfRange else magnitude;
        return .{ .negative = value < 0 and scaled != 0, .scaled = scaled, .percent = style == .percent };
    }

    pub fn fromFloat(value: f64, style: Style) Error!Number {
        if (!std.math.isFinite(value) or @abs(value) > max_magnitude) return error.OutOfRange;
        const magnitude = @abs(value);
        var out: Number = .{ .percent = style == .percent };
        switch (style) {
            .number => {
                out.scaled = halfEven(magnitude * 1000.0);
                out.v = max_fraction;
                while (out.v > 0 and out.scaled % 10 == 0) : (out.v -= 1) out.scaled /= 10;
            },
            .integer => out.scaled = halfEven(magnitude),
            .percent => out.scaled = halfEven(magnitude * 100.0),
        }
        out.negative = value < 0 and out.scaled != 0;
        return out;
    }

    /// Its plural operands, read from the digits it is written with.
    pub fn operands(self: Number) plural.Operands {
        return .fromScaled(self.scaled, self.v);
    }

    /// Whether it is written as exactly the whole number `value`: an ICU `=N` selector.
    pub fn equalsWhole(self: Number, value: u64) bool {
        return self.v == 0 and !self.negative and !self.percent and self.scaled == value;
    }

    pub fn write(self: Number, writer: *Writer, symbols: Symbols) Writer.Error!void {
        if (self.negative) try writer.writeByte('-');
        var unit: u64 = 1;
        for (0..self.v) |_| unit *= 10;
        const whole = self.scaled / unit;

        var digits: [20]u8 = undefined;
        const text = std.fmt.bufPrint(&digits, "{d}", .{whole}) catch unreachable;
        const size: usize = @max(symbols.group_size, 1);
        if (text.len < size + symbols.group_min) {
            try writer.writeAll(text);
        } else {
            const first = if (text.len % size == 0) size else text.len % size;
            try writer.writeAll(text[0..first]);
            var at = first;
            while (at < text.len) : (at += size) {
                try writer.writeAll(symbols.group);
                try writer.writeAll(text[at .. at + size]);
            }
        }
        if (self.v > 0) {
            try writer.writeAll(symbols.decimal);
            try writer.print("{d:0>[1]}", .{ self.scaled % unit, self.v });
        }
        if (self.percent) try writer.writeByte('%');
    }
};

/// `value` rounded to a whole number, a tie going to the even neighbour. `value` is finite,
/// non-negative and below 2^63.
fn halfEven(value: f64) u64 {
    const floor = @floor(value);
    const rest = value - floor;
    var out: u64 = @intFromFloat(floor);
    if (rest > 0.5 or (rest == 0.5 and out % 2 == 1)) out += 1;
    return out;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

const english: Symbols = .{};
const polish: Symbols = .{ .decimal = ",", .group = "\u{a0}", .group_min = 2 };

fn expectWritten(expected: []const u8, number: Number, symbols: Symbols) !void {
    var buf: [64]u8 = undefined;
    var w: Writer = .fixed(&buf);
    try number.write(&w, symbols);
    try testing.expectEqualStrings(expected, w.buffered());
}

test "numbers are grouped and pointed in a locale's symbols" {
    try expectWritten("1,000.5", try .fromFloat(1000.5, .number), english);
    try expectWritten("1,5", try .fromFloat(1.5, .number), polish);
    // Polish groups only from five integer digits (CLDR's minimumGroupingDigits, 2).
    try expectWritten("1000", try .fromInt(1000, .number), polish);
    try expectWritten("10\u{a0}000", try .fromInt(10000, .number), polish);
    try expectWritten("1,000", try .fromInt(1000, .number), english);
    try expectWritten("999", try .fromInt(999, .number), english);
    try expectWritten("1,234,567", try .fromInt(1234567, .number), english);
    try expectWritten("-12,345.678", try .fromFloat(-12345.678, .number), english);
    try expectWritten("0", try .fromInt(0, .number), english);
}

test "number trims to three fraction digits, and integer and percent round half to even" {
    try expectWritten("1.25", try .fromFloat(1.25, .number), english);
    try expectWritten("2", try .fromFloat(2.0, .number), english);
    try expectWritten("0.001", try .fromFloat(0.0012, .number), english);
    try expectWritten("2", try .fromFloat(2.5, .integer), english);
    try expectWritten("4", try .fromFloat(3.5, .integer), english);
    try expectWritten("3", try .fromFloat(2.51, .integer), english);
    try expectWritten("-2", try .fromFloat(-2.5, .integer), english);
    // A value that rounds to zero carries no sign.
    try expectWritten("0", try .fromFloat(-0.4, .integer), english);
    try expectWritten("50%", try .fromFloat(0.5, .percent), english);
    try expectWritten("12%", try .fromFloat(0.125, .percent), english);
    try expectWritten("1,000%", try .fromInt(10, .percent), english);
    try expectWritten("1000%", try .fromInt(10, .percent), polish);
}

test "a number's operands are the digits it is written with" {
    const one = try Number.fromFloat(1.0, .number);
    try testing.expectEqual(plural.Operands.fromInt(1), one.operands());
    try testing.expect(one.equalsWhole(1));
    const half = try Number.fromFloat(1.5, .number);
    try testing.expectEqual(@as(u8, 1), half.operands().v);
    try testing.expect(!half.equalsWhole(1));
    try testing.expect(!(try Number.fromInt(-1, .number)).equalsWhole(1));
    try testing.expect(!(try Number.fromInt(1, .percent)).equalsWhole(100));
}

test "a number past what can be written is refused" {
    try testing.expectError(error.OutOfRange, Number.fromFloat(std.math.nan(f64), .number));
    try testing.expectError(error.OutOfRange, Number.fromFloat(std.math.inf(f64), .integer));
    try testing.expectError(error.OutOfRange, Number.fromFloat(2e15, .number));
    try testing.expectError(error.OutOfRange, Number.fromInt(std.math.maxInt(i64), .percent));
    try expectWritten("-9,223,372,036,854,775,808", try .fromInt(std.math.minInt(i64), .number), english);
}
