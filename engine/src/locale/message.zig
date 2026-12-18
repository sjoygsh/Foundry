//! Messages: a subset of ICU MessageFormat (`docs/design/localization.md` §5, ADR-0099).
//!
//! A message is text with arguments, in the syntax translators and their tools already know:
//! - an argument, `{name}`;
//! - a number, `{name, number}`, `{name, integer}` or `{name, percent}`, and ICU's own
//!   spellings of the last two, `{name, number, integer}` and `{name, number, percent}`, so a
//!   translator's tool that checks ICU syntax accepts every form;
//! - a plural, `{name, plural, =0 {…} one {…} other {…}}`, where `#` is the number, formatted;
//! - an ordinal, `{name, selectordinal, …}`, the same with the locale's ordinal rules;
//! - a select, `{name, select, a {…} other {…}}`;
//! - quoting as ICU has it: `''` is an apostrophe, and `'` before `{`, `}`, `|`, or `#` in a
//!   plural, quotes up to the next lone `'`. Any other apostrophe is itself, so "don't" needs
//!   no doubling.
//!
//! **What is refused, by name:** an argument type outside those five (ICU's dates, times,
//! `spellout`, `choice`), a style or skeleton beyond ICU's two spellings, a plural `offset:`,
//! a plural or select without `other`, unbalanced braces, an unterminated quote, and anything
//! past this module's bounds.
//!
//! **One walk checks and formats.** `check` walks a message once at load and collects its
//! argument names; `format` walks it again, writing the one case each plural and select
//! chooses. Nothing allocates: the writer is the caller's. An argument missing or of the
//! wrong kind is written `⟦name⟧` and counted, never asserted on.
//!
//! **The pseudo-locale** (§6.3) is a transform of a message's own text as it is written:
//! letters accented, each word padded about 30%, the whole bracketed. Arguments, numbers and
//! the syntax are untouched.

const std = @import("std");
const number = @import("number.zig");
const plural = @import("plural.zig");

const Writer = std.Io.Writer;
const Category = plural.Category;

/// Bounds. A message past one is refused.
pub const max_len: usize = 2048;
pub const max_depth: u8 = 4;
pub const max_arguments: usize = 16;
pub const max_cases: usize = 16;
pub const max_name_len: usize = 32;

/// An argument's value. A message decides how it is written.
pub const Value = union(enum) {
    int: i64,
    float: f64,
    string: []const u8,
};

/// A named value handed to `format`.
pub const Arg = struct {
    name: []const u8,
    value: Value,

    pub fn int(name: []const u8, value: i64) Arg {
        return .{ .name = name, .value = .{ .int = value } };
    }

    pub fn float(name: []const u8, value: f64) Arg {
        return .{ .name = name, .value = .{ .float = value } };
    }

    pub fn string(name: []const u8, value: []const u8) Arg {
        return .{ .name = name, .value = .{ .string = value } };
    }
};

pub const Error = error{
    TooLong,
    NotUtf8,
    /// A `{` never closed, or a `}` never opened.
    UnbalancedBraces,
    /// An argument's name is empty, longer than 32 bytes, or not letters, digits and `_`.
    InvalidArgumentName,
    /// A type other than number, integer, percent, plural, selectordinal or select.
    UnknownArgumentType,
    /// A style or skeleton other than `number, integer` and `number, percent`, or an offset.
    UnsupportedStyle,
    /// A plural case that is not `=N` or a category, or a select case that is not a word.
    InvalidSelector,
    DuplicateSelector,
    PluralWithoutOther,
    SelectWithoutOther,
    UnterminatedQuote,
    /// Nested past 4, more than 16 arguments, or more than 16 cases in one.
    TooComplex,
    /// Any other break of the syntax: a missing comma, a case with no `{`.
    MalformedMessage,
};

pub fn describe(err: Error) []const u8 {
    return switch (err) {
        error.TooLong => "is longer than 2048 bytes",
        error.NotUtf8 => "is not UTF-8",
        error.UnbalancedBraces => "has unbalanced braces",
        error.InvalidArgumentName => "has an argument whose name is not letters, digits and _",
        error.UnknownArgumentType => "has an argument type that is not number, integer, percent, plural, selectordinal or select",
        error.UnsupportedStyle => "has a number style, skeleton or offset that is not formatted here",
        error.InvalidSelector => "has a case that is not =N or a plural category, or not a word in a select",
        error.DuplicateSelector => "has one case twice",
        error.PluralWithoutOther => "has a plural without an other case",
        error.SelectWithoutOther => "has a select without an other case",
        error.UnterminatedQuote => "has a quote that is never closed",
        error.TooComplex => "nests past 4, or has more than 16 arguments or 16 cases in one",
        error.MalformedMessage => "is not the message syntax",
    };
}

/// The argument names a message uses, each once, in the order first used.
pub const Names = struct {
    buffer: [max_arguments][]const u8 = undefined,
    count: u8 = 0,

    pub fn slice(self: *const Names) []const []const u8 {
        return self.buffer[0..self.count];
    }

    pub fn has(self: *const Names, name: []const u8) bool {
        for (self.slice()) |seen| if (std.mem.eql(u8, seen, name)) return true;
        return false;
    }

    fn add(self: *Names, name: []const u8) Error!void {
        if (self.has(name)) return;
        if (self.count == max_arguments) return error.TooComplex;
        self.buffer[self.count] = name;
        self.count += 1;
    }
};

/// Checks `text`, and gives its argument names. On a refusal `offset` is the byte where it
/// was found.
pub fn check(text: []const u8, names: *Names, offset: *usize) Error!void {
    names.* = .{};
    offset.* = 0;
    if (text.len > max_len) return error.TooLong;
    if (!std.unicode.utf8ValidateSlice(text)) return error.NotUtf8;
    var walker: Walker = .{ .text = text, .names = names };
    walker.top(null) catch |err| {
        offset.* = walker.pos;
        return switch (err) {
            // Nothing is written in a check.
            error.WriteFailed => unreachable,
            else => |e| e,
        };
    };
}

/// What `format` writes with.
pub const Context = struct {
    symbols: number.Symbols = .{},
    cardinal: *const plural.Rules,
    ordinal: *const plural.Rules,
    args: []const Arg = &.{},
    pseudo: bool = false,
    /// Arguments missing or of the wrong kind, each written as `⟦name⟧`, and messages found
    /// malformed while writing (which a checked message never is).
    problems: u32 = 0,

    fn find(self: *const Context, name: []const u8) ?Value {
        for (self.args) |arg| if (std.mem.eql(u8, arg.name, name)) return arg.value;
        return null;
    }
};

/// Writes `text`, formatted. A message that `check` would refuse stops where it breaks, and
/// counts one problem.
pub fn format(writer: *Writer, text: []const u8, ctx: *Context) Writer.Error!void {
    if (ctx.pseudo) try writer.writeAll("[");
    var walker: Walker = .{ .text = text, .ctx = ctx };
    walker.top(writer) catch |err| switch (err) {
        error.WriteFailed => return error.WriteFailed,
        else => ctx.problems += 1,
    };
    if (ctx.pseudo) try writer.writeAll("]");
}

/// Writes `⟦name⟧`, the mark of a value that could not be written.
pub fn writeMissing(writer: *Writer, name: []const u8) Writer.Error!void {
    try writer.print("\u{27e6}{s}\u{27e7}", .{name});
}

const Fail = Error || Writer.Error;

const Kind = enum { number, integer, percent, plural, selectordinal, select };

const Walker = struct {
    text: []const u8,
    pos: usize = 0,
    /// Set in a check, to collect the argument names.
    names: ?*Names = null,
    /// Set in a format.
    ctx: ?*Context = null,

    fn top(self: *Walker, out: ?*Writer) Fail!void {
        try self.message(0, out, null);
        // `message` stops at a `}` it did not open.
        if (self.pos < self.text.len) return error.UnbalancedBraces;
    }

    /// Text and arguments up to a `}` (left for the caller) or the end. `pound` is the number
    /// of the plural this is a case of, which `#` writes.
    fn message(self: *Walker, depth: u8, out: ?*Writer, pound: ?number.Number) Fail!void {
        var start = self.pos;
        while (self.pos < self.text.len) {
            switch (self.text[self.pos]) {
                '{' => {
                    try self.literal(out, self.text[start..self.pos]);
                    self.pos += 1;
                    try self.argument(depth, out);
                    start = self.pos;
                },
                '}' => break,
                '#' => if (pound) |n| {
                    try self.literal(out, self.text[start..self.pos]);
                    self.pos += 1;
                    if (out) |o| try n.write(o, self.ctx.?.symbols);
                    start = self.pos;
                } else {
                    self.pos += 1;
                },
                '\'' => {
                    try self.literal(out, self.text[start..self.pos]);
                    try self.apostrophe(out, pound != null);
                    start = self.pos;
                },
                else => self.pos += 1,
            }
        }
        try self.literal(out, self.text[start..self.pos]);
    }

    fn apostrophe(self: *Walker, out: ?*Writer, in_plural: bool) Fail!void {
        const next = if (self.pos + 1 < self.text.len) self.text[self.pos + 1] else 0;
        if (next == '\'') {
            try self.literal(out, "'");
            self.pos += 2;
            return;
        }
        const quotes = next == '{' or next == '}' or next == '|' or (next == '#' and in_plural);
        if (!quotes) {
            try self.literal(out, "'");
            self.pos += 1;
            return;
        }
        const opened = self.pos;
        self.pos += 1;
        var start = self.pos;
        while (self.pos < self.text.len) : (self.pos += 1) {
            if (self.text[self.pos] != '\'') continue;
            try self.literal(out, self.text[start..self.pos]);
            if (self.pos + 1 < self.text.len and self.text[self.pos + 1] == '\'') {
                try self.literal(out, "'");
                self.pos += 1;
                start = self.pos + 1;
                continue;
            }
            self.pos += 1;
            return;
        }
        self.pos = opened;
        return error.UnterminatedQuote;
    }

    /// After a `{`.
    fn argument(self: *Walker, depth: u8, out: ?*Writer) Fail!void {
        if (depth >= max_depth) return error.TooComplex;
        self.skipSpace();
        if (self.pos == self.text.len) return error.UnbalancedBraces;
        const name = self.word(isNameByte);
        if (name.len == 0 or name.len > max_name_len) return error.InvalidArgumentName;
        if (self.names) |names| try names.add(name);
        self.skipSpace();
        if (self.pos == self.text.len) return error.UnbalancedBraces;
        if (self.text[self.pos] == '}') {
            self.pos += 1;
            return self.simple(out, name);
        }
        if (self.text[self.pos] != ',') return if (isNameByte(self.text[self.pos])) error.InvalidArgumentName else error.MalformedMessage;
        self.pos += 1;
        self.skipSpace();
        const type_word = self.word(std.ascii.isAlphabetic);
        if (type_word.len == 0) return if (self.pos == self.text.len) error.UnbalancedBraces else error.MalformedMessage;
        var kind = std.meta.stringToEnum(Kind, type_word) orelse return error.UnknownArgumentType;
        self.skipSpace();
        switch (kind) {
            .number, .integer, .percent => {
                if (self.pos < self.text.len and self.text[self.pos] == ',') {
                    self.pos += 1;
                    self.skipSpace();
                    const style = self.word(std.ascii.isAlphabetic);
                    if (kind != .number) return error.UnsupportedStyle;
                    if (std.mem.eql(u8, style, "integer")) {
                        kind = .integer;
                    } else if (std.mem.eql(u8, style, "percent")) {
                        kind = .percent;
                    } else return error.UnsupportedStyle;
                    self.skipSpace();
                }
                try self.close();
                return self.numeric(out, name, kind);
            },
            .plural, .selectordinal, .select => {
                if (self.pos == self.text.len) return error.UnbalancedBraces;
                if (self.text[self.pos] != ',') return error.MalformedMessage;
                self.pos += 1;
                return self.cases(depth, out, name, kind);
            },
        }
    }

    fn simple(self: *Walker, out: ?*Writer, name: []const u8) Fail!void {
        const o = out orelse return;
        const ctx = self.ctx.?;
        const value = ctx.find(name) orelse return self.missing(o, name);
        switch (value) {
            .string => |s| try o.writeAll(s),
            .int => |i| try (number.Number.fromInt(i, .number) catch return self.missing(o, name)).write(o, ctx.symbols),
            .float => |f| try (number.Number.fromFloat(f, .number) catch return self.missing(o, name)).write(o, ctx.symbols),
        }
    }

    fn numeric(self: *Walker, out: ?*Writer, name: []const u8, kind: Kind) Fail!void {
        const o = out orelse return;
        const n = self.numberOf(name, styleOf(kind)) orelse return self.missing(o, name);
        try n.write(o, self.ctx.?.symbols);
    }

    fn numberOf(self: *Walker, name: []const u8, style: number.Style) ?number.Number {
        return switch (self.ctx.?.find(name) orelse return null) {
            .int => |i| number.Number.fromInt(i, style) catch null,
            .float => |f| number.Number.fromFloat(f, style) catch null,
            .string => null,
        };
    }

    fn missing(self: *Walker, out: *Writer, name: []const u8) Writer.Error!void {
        self.ctx.?.problems += 1;
        try writeMissing(out, name);
    }

    /// After `plural,`, `selectordinal,` or `select,`: the cases and the closing `}`. Every
    /// case is checked; the chosen one is then written.
    fn cases(self: *Walker, depth: u8, out: ?*Writer, name: []const u8, kind: Kind) Fail!void {
        const counted = kind != .select;
        // What chooses: the number (or the select's word) when writing, nothing in a check.
        var value: ?number.Number = null;
        var word_value: ?[]const u8 = null;
        var category: Category = .other;
        var usable = true;
        if (out != null) {
            const ctx = self.ctx.?;
            if (counted) {
                value = self.numberOf(name, .number);
                if (value) |n| category = (if (kind == .plural) ctx.cardinal else ctx.ordinal).select(n.operands());
            } else if (ctx.find(name)) |v| switch (v) {
                .string => |s| word_value = s,
                else => {},
            };
            usable = value != null or word_value != null;
        }
        // `#` inside a case: the number when writing, any number when checking.
        const pound: ?number.Number = if (!counted) null else value orelse number.Number{};

        self.skipSpace();
        if (counted and std.mem.startsWith(u8, self.text[self.pos..], "offset")) return error.UnsupportedStyle;

        var seen: [max_cases][]const u8 = undefined;
        var count: usize = 0;
        var exact_at: ?usize = null;
        var category_at: ?usize = null;
        var other_at: ?usize = null;
        while (true) {
            self.skipSpace();
            if (self.pos == self.text.len) return error.UnbalancedBraces;
            if (self.text[self.pos] == '}') {
                self.pos += 1;
                break;
            }
            const selector_at = self.pos;
            var exact: ?u64 = null;
            var selector_category: ?Category = null;
            if (counted and self.text[self.pos] == '=') {
                self.pos += 1;
                const digits = self.word(std.ascii.isDigit);
                exact = std.fmt.parseInt(u64, digits, 10) catch return error.InvalidSelector;
            } else {
                const selector = self.word(isSelectorByte);
                if (selector.len == 0) return error.InvalidSelector;
                if (counted) selector_category = Category.parse(selector) orelse return error.InvalidSelector;
            }
            const selector = self.text[selector_at..self.pos];
            for (seen[0..count]) |s| if (std.mem.eql(u8, s, selector)) {
                self.pos = selector_at;
                return error.DuplicateSelector;
            };
            if (count == max_cases) return error.TooComplex;
            seen[count] = selector;
            count += 1;

            self.skipSpace();
            if (self.pos == self.text.len) return error.UnbalancedBraces;
            if (self.text[self.pos] != '{') return error.MalformedMessage;
            self.pos += 1;
            const body = self.pos;
            try self.message(depth + 1, null, pound);
            try self.close();

            const is_other = std.mem.eql(u8, selector, "other");
            if (is_other) other_at = body;
            if (!usable or out == null) continue;
            if (exact) |e| {
                if (exact_at == null and value.?.equalsWhole(e)) exact_at = body;
            } else if (counted) {
                if (category_at == null and !is_other and selector_category.? == category) category_at = body;
            } else if (category_at == null and !is_other and std.mem.eql(u8, selector, word_value.?)) {
                category_at = body;
            }
        }
        if (other_at == null) return if (counted) error.PluralWithoutOther else error.SelectWithoutOther;

        const o = out orelse return;
        if (!usable) return self.missing(o, name);
        const end = self.pos;
        self.pos = exact_at orelse category_at orelse other_at.?;
        try self.message(depth + 1, o, pound);
        self.pos = end;
    }

    fn close(self: *Walker) Error!void {
        if (self.pos == self.text.len) return error.UnbalancedBraces;
        if (self.text[self.pos] != '}') return error.MalformedMessage;
        self.pos += 1;
    }

    fn skipSpace(self: *Walker) void {
        while (self.pos < self.text.len and std.ascii.isWhitespace(self.text[self.pos])) self.pos += 1;
    }

    fn word(self: *Walker, comptime accepts: fn (u8) bool) []const u8 {
        const start = self.pos;
        while (self.pos < self.text.len and accepts(self.text[self.pos])) self.pos += 1;
        return self.text[start..self.pos];
    }

    /// The message's own text, through the pseudo-locale when it is chosen.
    fn literal(self: *Walker, out: ?*Writer, text: []const u8) Writer.Error!void {
        const o = out orelse return;
        if (!self.ctx.?.pseudo) return o.writeAll(text);
        try writePseudo(o, text);
    }
};

fn styleOf(kind: Kind) number.Style {
    return switch (kind) {
        .integer => .integer,
        .percent => .percent,
        else => .number,
    };
}

fn isNameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isSelectorByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

/// Each ASCII letter's accented form, from Latin-1 and Latin Extended-A, which the base
/// font draws. A letter with no accented form there stays itself.
const accented_lower = [26]u21{ 'å', 'b', 'ç', 'ď', 'é', 'f', 'ĝ', 'ĥ', 'î', 'ĵ', 'ķ', 'ĺ', 'm', 'ñ', 'ö', 'p', 'q', 'ŕ', 'š', 'ţ', 'ü', 'v', 'ŵ', 'x', 'ý', 'ž' };
const accented_upper = [26]u21{ 'Å', 'B', 'Ç', 'Ď', 'É', 'F', 'Ĝ', 'Ĥ', 'Î', 'Ĵ', 'Ķ', 'Ĺ', 'M', 'Ñ', 'Ö', 'P', 'Q', 'Ŕ', 'Š', 'Ţ', 'Ü', 'V', 'Ŵ', 'X', 'Ý', 'Ž' };

fn writeAccented(out: *Writer, c: u8) Writer.Error!void {
    const cp: u21 = if (std.ascii.isLower(c)) accented_lower[c - 'a'] else accented_upper[c - 'A'];
    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(cp, &buf) catch unreachable;
    try out.writeAll(buf[0..len]);
}

/// The pseudo-locale's transform of literal text: each run of ASCII letters accented, then
/// padded with its own first letters to about 30% longer (`ceil(0.3 n)`). Anything else is
/// written as it is.
fn writePseudo(out: *Writer, text: []const u8) Writer.Error!void {
    var i: usize = 0;
    while (i < text.len) {
        if (!std.ascii.isAlphabetic(text[i])) {
            const start = i;
            while (i < text.len and !std.ascii.isAlphabetic(text[i])) i += 1;
            try out.writeAll(text[start..i]);
            continue;
        }
        const start = i;
        while (i < text.len and std.ascii.isAlphabetic(text[i])) i += 1;
        const run = text[start..i];
        for (run) |c| try writeAccented(out, c);
        const pad = (3 * run.len + 9) / 10;
        for (run[0..pad]) |c| try writeAccented(out, c);
    }
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

const english_cardinal: plural.Rules = blk: {
    @setEvalBranchQuota(20_000);
    var r: plural.Rules = .{};
    r.add(.one, plural.parse("i = 1 and v = 0") catch unreachable) catch unreachable;
    break :blk r;
};
const english_ordinal: plural.Rules = blk: {
    @setEvalBranchQuota(20_000);
    var r: plural.Rules = .{};
    r.add(.one, plural.parse("n % 10 = 1 and n % 100 != 11") catch unreachable) catch unreachable;
    r.add(.two, plural.parse("n % 10 = 2 and n % 100 != 12") catch unreachable) catch unreachable;
    r.add(.few, plural.parse("n % 10 = 3 and n % 100 != 13") catch unreachable) catch unreachable;
    break :blk r;
};
const polish_cardinal: plural.Rules = blk: {
    @setEvalBranchQuota(20_000);
    var r: plural.Rules = .{};
    r.add(.one, plural.parse("i = 1 and v = 0") catch unreachable) catch unreachable;
    r.add(.few, plural.parse("v = 0 and i % 10 = 2..4 and i % 100 != 12..14") catch unreachable) catch unreachable;
    r.add(.many, plural.parse("v = 0 and i != 1 and i % 10 = 0..1 or v = 0 and i % 10 = 5..9 or v = 0 and i % 100 = 12..14") catch unreachable) catch unreachable;
    break :blk r;
};
const none: plural.Rules = .{};

fn english(args: []const Arg) Context {
    return .{ .cardinal = &english_cardinal, .ordinal = &english_ordinal, .args = args };
}

fn polish(args: []const Arg) Context {
    return .{ .symbols = .{ .decimal = ",", .group = "\u{a0}", .group_min = 2 }, .cardinal = &polish_cardinal, .ordinal = &none, .args = args };
}

fn expectFormat(expected: []const u8, text: []const u8, ctx: Context) !void {
    var names: Names = .{};
    var offset: usize = 0;
    check(text, &names, &offset) catch |err| {
        std.debug.print("message \"{s}\" refused at {d}\n", .{ text, offset });
        return err;
    };
    var c = ctx;
    var buf: [512]u8 = undefined;
    var w: Writer = .fixed(&buf);
    try format(&w, text, &c);
    try testing.expectEqualStrings(expected, w.buffered());
    try testing.expectEqual(@as(u32, 0), c.problems);
}

test "each form of the subset formats" {
    try expectFormat("Play", "Play", english(&.{}));
    try expectFormat("Hello, Ada.", "Hello, {who}.", english(&.{.string("who", "Ada")}));
    try expectFormat("1,000.5 and 1,234", "{x} and {y, number}", english(&.{ .float("x", 1000.5), .int("y", 1234) }));
    try expectFormat("2 | 2", "{x, integer} | {x, number, integer}", english(&.{.float("x", 2.5)}));
    try expectFormat("75% | 75%", "{v, percent} | {v, number, percent}", english(&.{.float("v", 0.75)}));
    try expectFormat("1,5", "{v, number}", polish(&.{.float("v", 1.5)}));
    try expectFormat("You came 22nd", "You came {n, selectordinal, one {#st} two {#nd} few {#rd} other {#th}}", english(&.{.int("n", 22)}));
    try expectFormat("She waits.", "{who, select, she {She waits.} he {He waits.} other {They wait.}}", english(&.{.string("who", "she")}));
    try expectFormat("They wait.", "{who, select, she {She waits.} other {They wait.}}", english(&.{.string("who", "ze")}));
}

test "a plural chooses by the number as written, an exact case first" {
    const beacons = "{lit, plural, =0 {none of {total} lit} one {# of {total} beacon lit} other {# of {total} beacons lit}}";
    try expectFormat("none of 3 lit", beacons, english(&.{ .int("lit", 0), .int("total", 3) }));
    try expectFormat("1 of 3 beacon lit", beacons, english(&.{ .int("lit", 1), .int("total", 3) }));
    try expectFormat("2 of 3 beacons lit", beacons, english(&.{ .int("lit", 2), .int("total", 3) }));
    // 1.0 is written "1", so it is one; 1.5 is other, written with its fraction.
    try expectFormat("1 of 3 beacon lit", beacons, english(&.{ .float("lit", 1.0), .int("total", 3) }));
    try expectFormat("1.5 of 3 beacons lit", beacons, english(&.{ .float("lit", 1.5), .int("total", 3) }));
    // The exact case wins wherever it is written.
    try expectFormat("just one", "{n, plural, one {#} =1 {just one} other {#}}", english(&.{.int("n", 1)}));

    const polish_beacons = "{lit, plural, one {# z {total} latarni} few {# z {total} latarnie} many {# z {total} latarni} other {# z {total} latarni}}";
    try expectFormat("2 z 3 latarnie", polish_beacons, polish(&.{ .int("lit", 2), .int("total", 3) }));
    try expectFormat("5 z 6 latarni", polish_beacons, polish(&.{ .int("lit", 5), .int("total", 6) }));
    try expectFormat("10\u{a0}000 z 3 latarni", polish_beacons, polish(&.{ .int("lit", 10000), .int("total", 3) }));
    // A category the language does not have is simply never chosen.
    try expectFormat("2 items", "{n, plural, few {# few} other {# items}}", english(&.{.int("n", 2)}));
}

test "quoting is ICU's, and # is literal outside a plural" {
    try expectFormat("don't", "don't", english(&.{}));
    try expectFormat("it's", "it''s", english(&.{}));
    try expectFormat("{braces} and '", "'{braces}' and ''", english(&.{}));
    try expectFormat("{a 'quoted' b}", "'{a ''quoted'' b}'", english(&.{}));
    try expectFormat("#1", "#1", english(&.{}));
    try expectFormat("3 is #", "{n, plural, other {# is '#'}}", english(&.{.int("n", 3)}));
    // A select inside a plural does not take its #.
    try expectFormat("3: #", "{n, plural, other {#: {s, select, other {#}}}}", english(&.{ .int("n", 3), .string("s", "x") }));
}

test "a missing or mistyped argument is written as itself and counted" {
    var buf: [256]u8 = undefined;
    const cases = [_]struct { text: []const u8, args: []const Arg, out: []const u8, problems: u32 }{
        .{ .text = "Hi {who}", .args = &.{}, .out = "Hi \u{27e6}who\u{27e7}", .problems = 1 },
        .{ .text = "{n, number}", .args = &.{.string("n", "x")}, .out = "\u{27e6}n\u{27e7}", .problems = 1 },
        .{ .text = "{n, plural, one {a} other {b {m}}}", .args = &.{.string("n", "x")}, .out = "\u{27e6}n\u{27e7}", .problems = 1 },
        .{ .text = "{s, select, other {x}}", .args = &.{.int("s", 1)}, .out = "\u{27e6}s\u{27e7}", .problems = 1 },
        .{ .text = "{n, percent}", .args = &.{.float("n", std.math.inf(f64))}, .out = "\u{27e6}n\u{27e7}", .problems = 1 },
        // An argument only in a case not chosen is not looked for.
        .{ .text = "{n, plural, one {{m}} other {#}}", .args = &.{.int("n", 4)}, .out = "4", .problems = 0 },
    };
    for (cases) |case| {
        var c = english(case.args);
        var w: Writer = .fixed(&buf);
        try format(&w, case.text, &c);
        try testing.expectEqualStrings(case.out, w.buffered());
        try testing.expectEqual(case.problems, c.problems);
    }
}

test "check collects each argument name once" {
    var names: Names = .{};
    var offset: usize = 0;
    try check("{lit, plural, one {# of {total}} other {# of {total} {lit}}} {who}", &names, &offset);
    try testing.expectEqual(@as(usize, 3), names.slice().len);
    try testing.expect(names.has("lit") and names.has("total") and names.has("who"));
    try testing.expect(!names.has("#"));
}

test "every refusal is named, at its byte" {
    const Case = struct { text: []const u8, err: Error, at: usize };
    const cases = [_]Case{
        .{ .text = "a {b", .err = error.UnbalancedBraces, .at = 4 },
        .{ .text = "a { ", .err = error.UnbalancedBraces, .at = 4 },
        .{ .text = "a } b", .err = error.UnbalancedBraces, .at = 2 },
        .{ .text = "{n, plural, other {x}", .err = error.UnbalancedBraces, .at = 21 },
        .{ .text = "{}", .err = error.InvalidArgumentName, .at = 1 },
        .{ .text = "{a-b}", .err = error.MalformedMessage, .at = 2 },
        .{ .text = "{n, date}", .err = error.UnknownArgumentType, .at = 8 },
        .{ .text = "{n, spellout}", .err = error.UnknownArgumentType, .at = 12 },
        .{ .text = "{n, choice, 0#a|1#b}", .err = error.UnknownArgumentType, .at = 10 },
        .{ .text = "{n, number, ::currency/EUR}", .err = error.UnsupportedStyle, .at = 12 },
        .{ .text = "{n, number, currency}", .err = error.UnsupportedStyle, .at = 20 },
        .{ .text = "{n, integer, percent}", .err = error.UnsupportedStyle, .at = 20 },
        .{ .text = "{n, plural, offset:1 other {#}}", .err = error.UnsupportedStyle, .at = 12 },
        .{ .text = "{n, plural, several {x} other {y}}", .err = error.InvalidSelector, .at = 19 },
        .{ .text = "{n, plural, =x {x} other {y}}", .err = error.InvalidSelector, .at = 13 },
        .{ .text = "{n, select, {x} other {y}}", .err = error.InvalidSelector, .at = 12 },
        .{ .text = "{n, plural, one {a} one {b} other {c}}", .err = error.DuplicateSelector, .at = 20 },
        .{ .text = "{n, plural, one {a}}", .err = error.PluralWithoutOther, .at = 20 },
        .{ .text = "{n, selectordinal, one {a}}", .err = error.PluralWithoutOther, .at = 27 },
        .{ .text = "{n, select, a {a}}", .err = error.SelectWithoutOther, .at = 18 },
        .{ .text = "a '{ b", .err = error.UnterminatedQuote, .at = 2 },
        .{ .text = "{a, select, other {{b, select, other {{c, select, other {{d, select, other {{e}}}}}}}}}", .err = error.TooComplex, .at = 77 },
        .{ .text = "{n, plural, one a other {b}}", .err = error.MalformedMessage, .at = 16 },
        .{ .text = "{n, plural}", .err = error.MalformedMessage, .at = 10 },
        .{ .text = "{n number}", .err = error.InvalidArgumentName, .at = 3 },
    };
    for (cases) |case| {
        var names: Names = .{};
        var offset: usize = 0;
        testing.expectError(case.err, check(case.text, &names, &offset)) catch |err| {
            std.debug.print("message \"{s}\"\n", .{case.text});
            return err;
        };
        testing.expectEqual(case.at, offset) catch |err| {
            std.debug.print("message \"{s}\"\n", .{case.text});
            return err;
        };
    }

    var names: Names = .{};
    var offset: usize = 0;
    try testing.expectError(error.TooLong, check("a" ** (max_len + 1), &names, &offset));
    try testing.expectError(error.NotUtf8, check("a\xffb", &names, &offset));
    try testing.expectError(error.InvalidArgumentName, check("{" ++ "a" ** 33 ++ "}", &names, &offset));
    var many: [17 * 4]u8 = undefined;
    for (0..17) |i| _ = std.fmt.bufPrint(many[i * 4 ..][0..4], "{{{c}}} ", .{@as(u8, 'a') + @as(u8, @intCast(i))}) catch unreachable;
    try testing.expectError(error.TooComplex, check(&many, &names, &offset));
}

test "the pseudo-locale accents and pads the text, and leaves arguments alone" {
    var buf: [256]u8 = undefined;
    var c = english(&.{ .int("n", 2), .string("who", "Ada") });
    c.pseudo = true;
    var w: Writer = .fixed(&buf);
    try format(&w, "Play {who}: {n, plural, one {# beacon} other {# beacons}}", &c);
    // "Play" is four letters, padded by two; "beacons" seven, padded by three.
    try testing.expectEqualStrings("[PĺåýPĺ Ada: 2 béåçöñšbéå]", w.buffered());
}
