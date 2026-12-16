//! CLDR plural rules, parsed, never hand-coded (`docs/design/localization.md` §4, ADR-0099).
//!
//! A rule is CLDR's syntax (UTS #35, "Language Plural Rules"): the operands `n i v w f t e`,
//! `=` and `!=`, `mod` or `%`, ranges and lists (`2..4, 22..24`), and `and` binding tighter
//! than `or`. `parse` turns one into a fixed-size value, so nothing here allocates, and
//! `Rules.select` evaluates a locale's rules in order and returns the first category that
//! holds, or `other`.
//!
//! **Operands come from a number as written**, never from a float's binary value: "1" and
//! "1.0" have different `v`, and select differently in English. `Operands.parse` reads them
//! from decimal text, and Step 3's formatter hands over the digits it wrote.
//!
//! **What is refused, by name:** an unknown operand, a malformed range, `within` (with `is`,
//! `in` and `not`, which CLDR's data no longer uses), a category outside `zero one two few many
//! other`, and a rule past this module's bounds. Untrusted text is never asserted on.
//!
//! **Samples.** CLDR publishes example numbers for each category (`@integer 2~4, 22~24, …`).
//! `Samples` walks such a list, so a locale record can be checked against its own examples
//! (`schemas.zig`).

const std = @import("std");

/// A plural category, in CLDR's order.
pub const Category = enum(u8) {
    zero,
    one,
    two,
    few,
    many,
    other,

    pub fn parse(text: []const u8) ?Category {
        return std.meta.stringToEnum(Category, text);
    }
};

/// The most fraction digits a number may carry, so every operand fits a `u64`.
pub const max_fraction_digits: u8 = 18;

/// A number's operands, as CLDR defines them (UTS #35 §5.1.1):
/// - `i`, the integer digits;
/// - `v` and `w`, the count of visible fraction digits with and without trailing zeros;
/// - `f` and `t`, those fraction digits as an integer, with and without trailing zeros;
/// - `n`, the absolute value, `i` plus the fraction, whole exactly when `t` is 0;
/// - `e`, the compact exponent, always 0 here: compact notation is not formatted (M147).
pub const Operands = struct {
    i: u64 = 0,
    v: u8 = 0,
    w: u8 = 0,
    f: u64 = 0,
    t: u64 = 0,

    pub fn fromInt(value: u64) Operands {
        return .{ .i = value };
    }

    /// `scaled / 10^v`, written with exactly `v` fraction digits: `fromScaled(150, 2)` is "1.50".
    pub fn fromScaled(scaled: u64, v: u8) Operands {
        std.debug.assert(v <= max_fraction_digits);
        const unit = pow10(v);
        var t = scaled % unit;
        var w = v;
        while (w > 0 and t % 10 == 0) : (w -= 1) t /= 10;
        return .{ .i = scaled / unit, .v = v, .w = w, .f = scaled % unit, .t = t };
    }

    pub const NumberError = error{
        /// Not `-?[0-9]+(\.[0-9]+)?`.
        Malformed,
        /// More than 18 fraction digits, or an integer part past a `u64`.
        TooLong,
    };

    /// Reads decimal text, `"1"`, `"1.50"` or `"-3"`. A sign is allowed and ignored, since
    /// every operand is of the absolute value.
    pub fn parse(text: []const u8) NumberError!Operands {
        const scaled = try Scaled.parse(text);
        if (scaled.v > max_fraction_digits) return error.TooLong;
        return fromScaled(scaled.value, scaled.v);
    }

    fn whole(self: Operands) bool {
        return self.t == 0;
    }

    /// Writes the number as it was written: `1.50`, never `1.5`.
    pub fn format(self: Operands, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{d}", .{self.i});
        if (self.v > 0) try writer.print(".{d:0>[1]}", .{ self.f, self.v });
    }
};

fn pow10(v: u8) u64 {
    var out: u64 = 1;
    for (0..v) |_| out *= 10;
    return out;
}

/// A decimal number as an integer of its digits and its count of fraction digits.
const Scaled = struct {
    value: u64,
    v: u8,

    fn parse(text: []const u8) Operands.NumberError!Scaled {
        var rest = text;
        if (rest.len > 0 and rest[0] == '-') rest = rest[1..];
        const dot = std.mem.indexOfScalar(u8, rest, '.');
        const int_part = rest[0 .. dot orelse rest.len];
        const frac_part = if (dot) |d| rest[d + 1 ..] else "";
        if (int_part.len == 0) return error.Malformed;
        if (dot != null and frac_part.len == 0) return error.Malformed;
        if (frac_part.len > max_fraction_digits) return error.TooLong;
        var value: u64 = 0;
        for (int_part) |c| value = try digitInto(value, c);
        for (frac_part) |c| value = try digitInto(value, c);
        return .{ .value = value, .v = @intCast(frac_part.len) };
    }

    fn digitInto(value: u64, c: u8) Operands.NumberError!u64 {
        if (c < '0' or c > '9') return error.Malformed;
        const times = std.math.mul(u64, value, 10) catch return error.TooLong;
        return std.math.add(u64, times, c - '0') catch return error.TooLong;
    }
};

/// The operand a relation reads.
pub const Operand = enum(u8) { n, i, v, w, f, t, e };

/// The bounds of one rule. CLDR's longest (Polish `many`, seven relations) sits well inside.
pub const max_relations: usize = 16;
pub const max_ranges: usize = 32;
/// The longest rule text read, in bytes.
pub const max_rule_len: usize = 256;

/// What a rule's text can get wrong.
pub const ParseError = error{
    /// An operand outside `n i v w f t e`, such as `c` or `x`.
    UnknownOperand,
    /// A range whose ends are missing, or whose start is past its end (`4..2`).
    MalformedRange,
    /// `within`, `is`, `in` or `not`: relations CLDR's data replaced with `=` and `!=`.
    WithinRelation,
    /// `mod 0` or `% 0`.
    ZeroModulus,
    /// More relations or ranges than the bounds, or text longer than `max_rule_len`.
    RuleTooComplex,
    /// Anything else that is not the grammar: an empty rule, a missing `=`, a stray token.
    MalformedRule,
};

const Range = struct { lo: u64, hi: u64 };

const Relation = struct {
    operand: Operand,
    /// 0 for no `mod`.
    modulus: u64,
    /// `!=` rather than `=`.
    negated: bool,
    /// Whether this relation begins a new `or` alternative.
    starts_or: bool,
    first_range: u8,
    range_count: u8,
};

/// One parsed rule: alternatives joined by `or`, each a run of relations joined by `and`.
pub const Rule = struct {
    relations: [max_relations]Relation = undefined,
    relation_count: u8 = 0,
    ranges: [max_ranges]Range = undefined,
    range_count: u8 = 0,

    /// Whether the rule holds for `ops`.
    pub fn holds(self: *const Rule, ops: Operands) bool {
        var any = false;
        var all = true;
        for (self.relations[0..self.relation_count], 0..) |rel, k| {
            if (rel.starts_or and k > 0) {
                if (all) return true;
                all = true;
            }
            if (all and !self.relationHolds(rel, ops)) all = false;
            any = true;
        }
        return any and all;
    }

    fn relationHolds(self: *const Rule, rel: Relation, ops: Operands) bool {
        // The operand's value as an integer, and whether it is whole: only `n` can carry a
        // fraction, and `n mod m` keeps it (`1.5 % 10` is 1.5, never 1).
        const raw: u64, const whole: bool = switch (rel.operand) {
            .n => .{ ops.i, ops.whole() },
            .i => .{ ops.i, true },
            .v => .{ ops.v, true },
            .w => .{ ops.w, true },
            .f => .{ ops.f, true },
            .t => .{ ops.t, true },
            .e => .{ 0, true },
        };
        const value = if (rel.modulus != 0) raw % rel.modulus else raw;
        var in_list = false;
        if (whole) {
            for (self.ranges[rel.first_range..][0..rel.range_count]) |r| {
                if (value >= r.lo and value <= r.hi) {
                    in_list = true;
                    break;
                }
            }
        }
        return in_list != rel.negated;
    }
};

/// Parses one rule's text, `"v = 0 and i % 10 = 2..4 and i % 100 != 12..14"`.
pub fn parse(text: []const u8) ParseError!Rule {
    if (text.len > max_rule_len) return error.RuleTooComplex;
    var lex: Lexer = .{ .text = text };
    var rule: Rule = .{};
    var starts_or = true;
    while (true) {
        try parseRelation(&lex, &rule, starts_or);
        const next = try lex.next();
        switch (next) {
            .end => break,
            .word => |w| {
                if (std.mem.eql(u8, w, "and")) {
                    starts_or = false;
                } else if (std.mem.eql(u8, w, "or")) {
                    starts_or = true;
                } else if (isOldRelation(w)) {
                    return error.WithinRelation;
                } else return error.MalformedRule;
            },
            else => return error.MalformedRule,
        }
    }
    return rule;
}

fn isOldRelation(word: []const u8) bool {
    for ([_][]const u8{ "within", "is", "in", "not" }) |old| if (std.mem.eql(u8, word, old)) return true;
    return false;
}

fn parseRelation(lex: *Lexer, rule: *Rule, starts_or: bool) ParseError!void {
    if (rule.relation_count == max_relations) return error.RuleTooComplex;
    const operand: Operand = switch (try lex.next()) {
        .word => |w| blk: {
            if (w.len == 1) if (std.meta.stringToEnum(Operand, w)) |op| break :blk op;
            if (isOldRelation(w) or std.mem.eql(u8, w, "and") or std.mem.eql(u8, w, "or")) return error.MalformedRule;
            return error.UnknownOperand;
        },
        else => return error.MalformedRule,
    };

    var modulus: u64 = 0;
    var op = try lex.next();
    const is_mod = switch (op) {
        .percent => true,
        .word => |w| std.mem.eql(u8, w, "mod"),
        else => false,
    };
    if (is_mod) {
        modulus = switch (try lex.next()) {
            .number => |n| n,
            else => return error.MalformedRule,
        };
        if (modulus == 0) return error.ZeroModulus;
        op = try lex.next();
    }

    const negated = switch (op) {
        .equals => false,
        .not_equals => true,
        .word => |w| return if (isOldRelation(w)) error.WithinRelation else error.MalformedRule,
        else => return error.MalformedRule,
    };

    const first: u8 = rule.range_count;
    while (true) {
        const lo = switch (try lex.next()) {
            .number => |n| n,
            .dots => return error.MalformedRange,
            else => return error.MalformedRule,
        };
        var hi = lo;
        if (lex.peekDots()) {
            _ = try lex.next();
            hi = switch (try lex.next()) {
                .number => |n| n,
                else => return error.MalformedRange,
            };
            if (hi < lo) return error.MalformedRange;
        }
        if (rule.range_count == max_ranges) return error.RuleTooComplex;
        rule.ranges[rule.range_count] = .{ .lo = lo, .hi = hi };
        rule.range_count += 1;
        if (!lex.peekComma()) break;
        _ = try lex.next();
    }

    rule.relations[rule.relation_count] = .{
        .operand = operand,
        .modulus = modulus,
        .negated = negated,
        .starts_or = starts_or,
        .first_range = first,
        .range_count = rule.range_count - first,
    };
    rule.relation_count += 1;
}

const Token = union(enum) {
    word: []const u8,
    number: u64,
    equals,
    not_equals,
    percent,
    comma,
    dots,
    end,
};

const Lexer = struct {
    text: []const u8,
    pos: usize = 0,

    fn skipSpace(self: *Lexer) void {
        while (self.pos < self.text.len and (self.text[self.pos] == ' ' or self.text[self.pos] == '\t')) self.pos += 1;
    }

    fn peekDots(self: *Lexer) bool {
        self.skipSpace();
        return std.mem.startsWith(u8, self.text[self.pos..], "..");
    }

    fn peekComma(self: *Lexer) bool {
        self.skipSpace();
        return self.pos < self.text.len and self.text[self.pos] == ',';
    }

    fn next(self: *Lexer) ParseError!Token {
        self.skipSpace();
        if (self.pos == self.text.len) return .end;
        const rest = self.text[self.pos..];
        const c = rest[0];
        if (c >= 'a' and c <= 'z') {
            var end: usize = 1;
            while (end < rest.len and rest[end] >= 'a' and rest[end] <= 'z') end += 1;
            self.pos += end;
            return .{ .word = rest[0..end] };
        }
        if (c >= '0' and c <= '9') {
            var end: usize = 0;
            var value: u64 = 0;
            while (end < rest.len and rest[end] >= '0' and rest[end] <= '9') : (end += 1) {
                value = Scaled.digitInto(value, rest[end]) catch return error.RuleTooComplex;
            }
            self.pos += end;
            return .{ .number = value };
        }
        if (std.mem.startsWith(u8, rest, "!=")) {
            self.pos += 2;
            return .not_equals;
        }
        if (std.mem.startsWith(u8, rest, "..")) {
            self.pos += 2;
            return .dots;
        }
        self.pos += 1;
        return switch (c) {
            '=' => .equals,
            '%' => .percent,
            ',' => .comma,
            else => error.MalformedRule,
        };
    }
};

/// The most categories one list holds: every category but `other`, which is implicit.
pub const max_categories: usize = 5;

/// One kind of a locale's rules, cardinal or ordinal: categories in order, `other` last and
/// implicit.
pub const Rules = struct {
    categories: [max_categories]Category = undefined,
    rules: [max_categories]Rule = undefined,
    count: u8 = 0,

    pub const AddError = error{
        /// `other` written out: it is implicit and always last.
        ExplicitOther,
        DuplicateCategory,
    };

    pub fn add(self: *Rules, category: Category, rule: Rule) AddError!void {
        if (category == .other) return error.ExplicitOther;
        for (self.categories[0..self.count]) |seen| if (seen == category) return error.DuplicateCategory;
        // Five distinct categories other than `other` are all there are, so this cannot overflow.
        self.categories[self.count] = category;
        self.rules[self.count] = rule;
        self.count += 1;
    }

    /// The first category whose rule holds, in the record's order, or `other`.
    pub fn select(self: *const Rules, ops: Operands) Category {
        for (self.categories[0..self.count], self.rules[0..self.count]) |category, *rule| {
            if (rule.holds(ops)) return category;
        }
        return .other;
    }

    /// Whether `category` is one these rules can select.
    pub fn has(self: *const Rules, category: Category) bool {
        if (category == .other) return true;
        return std.mem.indexOfScalar(Category, self.categories[0..self.count], category) != null;
    }
};

/// The most numbers one sample range may stand for, so a hostile `0~99999999999` is refused
/// rather than walked.
pub const max_sample_range: u64 = 1000;

pub const SampleError = error{
    /// Not CLDR's sample syntax: `1, 2~4, 0.0~1.5, …`. A compact exponent (`1c6`) is refused
    /// here too, since `e` is never formatted (M147).
    MalformedSample,
    /// A range of more than `max_sample_range` numbers, or past the bounds of a number.
    SampleRangeTooLong,
};

/// Walks a sample list, `"0, 5~19, 100, …"`, one number at a time. A range steps in its last
/// digit (`0.0~1.5` is sixteen numbers); a trailing `…` (or `...`) says the list goes on, and is
/// skipped.
pub const Samples = struct {
    rest: []const u8,
    /// The range being walked, when one is.
    current: ?struct { at: u64, hi: u64, v: u8 } = null,

    pub fn init(text: []const u8) Samples {
        return .{ .rest = text };
    }

    /// The next sample, or null at the end.
    pub fn next(self: *Samples) SampleError!?Operands {
        if (self.current) |*c| {
            if (c.at < c.hi) {
                c.at += 1;
                return Operands.fromScaled(c.at, c.v);
            }
            self.current = null;
        }
        const item = self.nextItem() orelse return null;
        if (std.mem.eql(u8, item, "…") or std.mem.eql(u8, item, "...")) {
            if (self.nextItem() != null) return error.MalformedSample;
            return null;
        }
        if (std.mem.indexOfScalar(u8, item, '~')) |tilde| {
            const lo = Scaled.parse(item[0..tilde]) catch return error.MalformedSample;
            const hi = Scaled.parse(item[tilde + 1 ..]) catch return error.MalformedSample;
            if (lo.v != hi.v or lo.value > hi.value) return error.MalformedSample;
            if (hi.value - lo.value >= max_sample_range) return error.SampleRangeTooLong;
            self.current = .{ .at = lo.value, .hi = hi.value, .v = lo.v };
            return Operands.fromScaled(lo.value, lo.v);
        }
        return Operands.parse(item) catch return error.MalformedSample;
    }

    fn nextItem(self: *Samples) ?[]const u8 {
        const trimmed = std.mem.trimStart(u8, self.rest, " ");
        if (trimmed.len == 0) return null;
        const comma = std.mem.indexOfScalar(u8, trimmed, ',');
        const item = std.mem.trimEnd(u8, trimmed[0 .. comma orelse trimmed.len], " ");
        self.rest = if (comma) |c| trimmed[c + 1 ..] else "";
        return item;
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

test "operands are read from the number as written" {
    const cases = [_]struct { text: []const u8, ops: Operands }{
        .{ .text = "1", .ops = .{ .i = 1 } },
        .{ .text = "1.0", .ops = .{ .i = 1, .v = 1, .w = 0, .f = 0, .t = 0 } },
        .{ .text = "1.50", .ops = .{ .i = 1, .v = 2, .w = 1, .f = 50, .t = 5 } },
        .{ .text = "-3.07", .ops = .{ .i = 3, .v = 2, .w = 2, .f = 7, .t = 7 } },
        .{ .text = "0.000", .ops = .{ .i = 0, .v = 3, .w = 0, .f = 0, .t = 0 } },
        .{ .text = "1000000", .ops = .{ .i = 1000000 } },
    };
    for (cases) |case| try testing.expectEqual(case.ops, try Operands.parse(case.text));
    for ([_][]const u8{ "", "-", ".5", "1.", "1,5", "1e3", "x", "1.2.3", " 1" }) |bad| {
        try testing.expectError(error.Malformed, Operands.parse(bad));
    }
    try testing.expectError(error.TooLong, Operands.parse("1.0000000000000000000"));
    try testing.expectError(error.TooLong, Operands.parse("99999999999999999999"));
    try testing.expectEqual(Operands.fromInt(18446744073709551615), try Operands.parse("18446744073709551615"));

    var buf: [32]u8 = undefined;
    for ([_][]const u8{ "1", "1.50", "0.07", "0.000", "12.5" }) |text| {
        try testing.expectEqualStrings(text, try std.fmt.bufPrint(&buf, "{f}", .{try Operands.parse(text)}));
    }
}

test "\"1\" and \"1.0\" select differently in English, as CLDR says" {
    var en: Rules = .{};
    try en.add(.one, try parse("i = 1 and v = 0"));
    try testing.expectEqual(Category.one, en.select(try Operands.parse("1")));
    try testing.expectEqual(Category.other, en.select(try Operands.parse("1.0")));
    try testing.expectEqual(Category.other, en.select(try Operands.parse("2")));
}

test "n keeps its fraction through mod, and != holds for a fraction" {
    const rule = try parse("n % 10 = 1");
    try testing.expect(rule.holds(try Operands.parse("21")));
    try testing.expect(!rule.holds(try Operands.parse("21.5")));
    try testing.expect(!rule.holds(try Operands.parse("1.5")));
    const not_one = try parse("n != 1");
    try testing.expect(not_one.holds(try Operands.parse("1.5")));
    try testing.expect(!not_one.holds(try Operands.parse("1")));
    // `i` drops the fraction.
    try testing.expect((try parse("i = 1")).holds(try Operands.parse("1.5")));
    // `e` is always 0.
    try testing.expect((try parse("e = 0")).holds(try Operands.parse("7")));
}

test "and binds tighter than or, and lists and ranges mix" {
    // Polish many: true for 5, 12, 0; false for 2, 22, 1, 1.5.
    const many = try parse("v = 0 and i != 1 and i % 10 = 0..1 or v = 0 and i % 10 = 5..9 or v = 0 and i % 100 = 12..14");
    for ([_][]const u8{ "0", "5", "12", "14", "111", "1000" }) |yes| try testing.expect(many.holds(try Operands.parse(yes)));
    for ([_][]const u8{ "1", "2", "22", "1.5", "0.0" }) |no| try testing.expect(!many.holds(try Operands.parse(no)));
    const list = try parse("n = 0, 2..4, 7 or v != 0");
    for ([_][]const u8{ "0", "3", "7", "1.2" }) |yes| try testing.expect(list.holds(try Operands.parse(yes)));
    for ([_][]const u8{ "1", "5", "8" }) |no| try testing.expect(!list.holds(try Operands.parse(no)));
    try testing.expect((try parse("n mod 100 = 11")).holds(try Operands.parse("211")));
}

test "every refusal of a rule is named" {
    const cases = [_]struct { text: []const u8, err: ParseError }{
        .{ .text = "c = 0", .err = error.UnknownOperand },
        .{ .text = "x = 1", .err = error.UnknownOperand },
        .{ .text = "nn = 1", .err = error.UnknownOperand },
        .{ .text = "n = 4..2", .err = error.MalformedRange },
        .{ .text = "n = 2..", .err = error.MalformedRange },
        .{ .text = "n = ..4", .err = error.MalformedRange },
        .{ .text = "n within 0..2", .err = error.WithinRelation },
        .{ .text = "n is 1", .err = error.WithinRelation },
        .{ .text = "n not in 2..4", .err = error.WithinRelation },
        .{ .text = "n = 1 and n in 2..4", .err = error.WithinRelation },
        .{ .text = "n % 0 = 1", .err = error.ZeroModulus },
        .{ .text = "n mod 0 = 1", .err = error.ZeroModulus },
        .{ .text = "", .err = error.MalformedRule },
        .{ .text = "n", .err = error.MalformedRule },
        .{ .text = "n = ", .err = error.MalformedRule },
        .{ .text = "n == 1", .err = error.MalformedRule },
        .{ .text = "n = 1 and", .err = error.MalformedRule },
        .{ .text = "n = 1 or or n = 2", .err = error.MalformedRule },
        .{ .text = "n = 1 n = 2", .err = error.MalformedRule },
        .{ .text = "n = 1;", .err = error.MalformedRule },
        .{ .text = "N = 1", .err = error.MalformedRule },
        .{ .text = "n = 1, ", .err = error.MalformedRule },
        .{ .text = "n = 99999999999999999999", .err = error.RuleTooComplex },
    };
    for (cases) |case| testing.expectError(case.err, parse(case.text)) catch |err| {
        std.debug.print("rule \"{s}\"\n", .{case.text});
        return err;
    };

    var long: [max_rule_len + 1]u8 = undefined;
    @memset(&long, ' ');
    try testing.expectError(error.RuleTooComplex, parse(&long));

    // Seventeen relations is one past the bound; sixteen is inside.
    var buf: [400]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (0..max_relations) |k| try w.print("{s}n = {d}", .{ if (k == 0) "" else " or ", k });
    _ = try parse(w.buffered());
    try w.writeAll(" or n = 99");
    try testing.expectError(error.RuleTooComplex, parse(w.buffered()));

    var ranges: [400]u8 = undefined;
    var rw: std.Io.Writer = .fixed(&ranges);
    try rw.writeAll("n = 0");
    for (1..max_ranges) |k| try rw.print(",{d}", .{k});
    _ = try parse(rw.buffered());
    try rw.writeAll(",99");
    try testing.expectError(error.RuleTooComplex, parse(rw.buffered()));
}

test "a list refuses other and a category twice, and selects other when nothing holds" {
    var rules: Rules = .{};
    try rules.add(.one, try parse("n = 1"));
    try testing.expectError(error.ExplicitOther, rules.add(.other, try parse("n = 2")));
    try testing.expectError(error.DuplicateCategory, rules.add(.one, try parse("n = 2")));
    try testing.expect(rules.has(.one) and rules.has(.other) and !rules.has(.few));
    try testing.expectEqual(Category.other, rules.select(Operands.fromInt(7)));
    const empty: Rules = .{};
    try testing.expectEqual(Category.other, empty.select(Operands.fromInt(1)));
    try testing.expectEqual(@as(?Category, null), Category.parse("several"));
    try testing.expectEqual(@as(?Category, .many), Category.parse("many"));
}

fn walkAll(text: []const u8) SampleError!void {
    var walk: Samples = .init(text);
    while (try walk.next()) |_| {}
}

test "samples walk ranges in their last digit and stop at the ellipsis" {
    var it: Samples = .init("0, 5~7, 0.0~0.2, 100, …");
    const want = [_][]const u8{ "0", "5", "6", "7", "0.0", "0.1", "0.2", "100" };
    for (want) |text| try testing.expectEqual(try Operands.parse(text), (try it.next()).?);
    try testing.expectEqual(@as(?Operands, null), try it.next());

    var plain: Samples = .init("1");
    try testing.expectEqual(Operands.fromInt(1), (try plain.next()).?);
    try testing.expectEqual(@as(?Operands, null), try plain.next());

    for ([_][]const u8{ "1c6", "1, …, 2", "1~", "2~1", "1.0~2", "a", "1,,2", "1e3" }) |bad| {
        testing.expectError(error.MalformedSample, walkAll(bad)) catch |err| {
            std.debug.print("samples \"{s}\"\n", .{bad});
            return err;
        };
    }
    var huge: Samples = .init("0~99999999999");
    try testing.expectError(error.SampleRangeTooLong, huge.next());
    var edge: Samples = .init("0~999");
    var n: usize = 0;
    while (try edge.next()) |_| n += 1;
    try testing.expectEqual(@as(usize, 1000), n);
}
