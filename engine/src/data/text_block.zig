//! `.fdt` text blocks (ADR-0101, `docs/design/localization.md` §9): a string over several lines.
//!
//! ```
//! text """
//!     Walk through the gate to leave.
//!     Keep clear of the warden.
//!     """
//! ```
//!
//! The rules are Swift's and Java's:
//! - the opening `"""` ends its line, and anything but spaces after it is refused;
//! - the closing `"""` is the first thing on a line of its own, and that line's indentation is
//!   stripped from every line of the text; a line indented less is refused;
//! - the newline before the closing delimiter is not part of the value;
//! - a line's trailing spaces and tabs are not part of it, as in Java, so no editor or formatter
//!   that trims them can change a value; `\u{20}` keeps one;
//! - a line of nothing but spaces is an empty line, whatever its indentation;
//! - the escapes are a string's, plus `\` at a line's end, which joins the line to the next.
//!
//! This file finds a block's extent for the lexer and strips its layout for the parser and the
//! formatter. What it hands on is still escaped: the parser decodes escapes the same way for both
//! kinds of string, so the two can never disagree about one.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const delimiter = "\"\"\"";

/// Whether a text block opens at `at`.
pub fn opensAt(source: []const u8, at: usize) bool {
    return std.mem.startsWith(u8, source[at..], delimiter);
}

pub const Scan = struct {
    /// One past the closing delimiter; for a refusal, where the lexer stops.
    end: u32,
    outcome: Outcome,

    pub const Outcome = enum {
        ok,
        /// Something other than spaces after the opening delimiter. `end` is that line's end.
        content_after_opening,
        /// No closing delimiter before the end of the file.
        unterminated,
    };
};

/// The extent of the block opening at `start`, where `opensAt` holds.
pub fn scan(source: []const u8, start: u32) Scan {
    var pos: usize = start + delimiter.len;
    var content = false;
    while (pos < source.len and source[pos] != '\n') : (pos += 1) {
        if (!isBlank(source[pos])) content = true;
    }
    if (content) return .{ .end = @intCast(pos), .outcome = .content_after_opening };
    if (pos >= source.len) return .{ .end = @intCast(pos), .outcome = .unterminated };
    pos += 1;
    while (true) {
        var i = pos;
        while (i < source.len and (source[i] == ' ' or source[i] == '\t')) i += 1;
        if (opensAt(source, i)) return .{ .end = @intCast(i + delimiter.len), .outcome = .ok };
        const newline = std.mem.indexOfScalarPos(u8, source, pos, '\n') orelse
            return .{ .end = @intCast(source.len), .outcome = .unterminated };
        pos = newline + 1;
    }
}

pub const Stripped = union(enum) {
    /// The text, still escaped, caller-owned.
    text: []u8,
    /// A line indented less than the closing delimiter.
    under_indented: Line,
};

/// A line of a block: its offset and length in the block's bytes.
pub const Line = struct { offset: u32, len: u32 };

/// The text of a whole, well-formed block (`scan` said `ok`), its layout removed.
pub fn strip(gpa: Allocator, raw: []const u8) Allocator.Error!Stripped {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const sink: ListSink = .{ .list = &out, .gpa = gpa };
    if (try walk(raw, sink)) |line| {
        out.deinit(gpa);
        return .{ .under_indented = line };
    }
    return .{ .text = try out.toOwnedSlice(gpa) };
}

/// Whether two well-formed blocks hold the same text, layout aside. Allocates nothing, so the
/// formatter's check of its own output can use it; a block refused for its indentation equals
/// nothing.
pub fn sameText(a: []const u8, b: []const u8) bool {
    var ha: HashSink = .{};
    var hb: HashSink = .{};
    if ((walk(a, &ha) catch unreachable) != null) return false;
    if ((walk(b, &hb) catch unreachable) != null) return false;
    return ha.len == hb.len and ha.hasher.final() == hb.hasher.final();
}

/// The indentation of a well-formed block's closing delimiter, and where its last line starts.
pub fn closing(raw: []const u8) struct { indent: []const u8, line: usize } {
    const last = std.mem.lastIndexOfScalar(u8, raw, '\n').?;
    return .{ .indent = raw[last + 1 .. raw.len - delimiter.len], .line = last + 1 };
}

/// Hands `sink` the text of the block a piece at a time, or names the first under-indented line.
fn walk(raw: []const u8, sink: anytype) Allocator.Error!?Line {
    const first = std.mem.indexOfScalar(u8, raw, '\n').?;
    const last = std.mem.lastIndexOfScalar(u8, raw, '\n').?;
    const indent = closing(raw).indent;
    if (first == last) return null;

    var offset: usize = first + 1;
    var lines = std.mem.splitScalar(u8, raw[first + 1 .. last], '\n');
    var joined = true; // nothing to separate the first line from
    while (lines.next()) |whole| {
        defer offset += whole.len + 1;
        if (!joined) try sink.append("\n");
        const line = std.mem.trimEnd(u8, whole, " \t\r");
        joined = false;
        if (line.len == 0) continue;
        if (!std.mem.startsWith(u8, line, indent)) {
            return .{ .offset = @intCast(offset), .len = @intCast(@max(1, whole.len)) };
        }
        var body = line[indent.len..];
        // An odd run of backslashes at the end is an escape of the line ending: a join.
        var slashes: usize = 0;
        while (slashes < body.len and body[body.len - 1 - slashes] == '\\') slashes += 1;
        if (slashes % 2 == 1) {
            body = body[0 .. body.len - 1];
            joined = true;
        }
        try sink.append(body);
    }
    return null;
}

const ListSink = struct {
    list: *std.ArrayList(u8),
    gpa: Allocator,
    fn append(self: ListSink, bytes: []const u8) Allocator.Error!void {
        try self.list.appendSlice(self.gpa, bytes);
    }
};

const HashSink = struct {
    hasher: std.hash.Wyhash = .init(0),
    len: usize = 0,
    fn append(self: *HashSink, bytes: []const u8) Allocator.Error!void {
        self.hasher.update(bytes);
        self.len += bytes.len;
    }
};

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r';
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;

fn expectStripped(raw: []const u8, want: []const u8) !void {
    const s = try strip(testing.allocator, raw);
    defer if (s == .text) testing.allocator.free(s.text);
    try testing.expectEqualStrings(want, s.text);
}

test "a block's extent ends at the first line that starts with the delimiter" {
    const source = "x \"\"\"  \n  one \"\"\" two\n  \"\"\" }";
    const s = scan(source, 2);
    try testing.expectEqual(Scan.Outcome.ok, s.outcome);
    try testing.expectEqualStrings("}", std.mem.trim(u8, source[s.end..], " "));
    try testing.expectEqual(Scan.Outcome.content_after_opening, scan("\"\"\"a\"\"\"\nb", 0).outcome);
    try testing.expectEqual(@as(u32, 7), scan("\"\"\"a\"\"\"\nb", 0).end);
    try testing.expectEqual(Scan.Outcome.unterminated, scan("\"\"\"\n  never closed\n", 0).outcome);
    try testing.expectEqual(Scan.Outcome.unterminated, scan("\"\"\"", 0).outcome);
    // A line starting with an escaped quote is text, not the end.
    try testing.expectEqual(Scan.Outcome.unterminated, scan("\"\"\"\n  \\\"\"\" not the end\n", 0).outcome);
}

test "the closing delimiter's indentation is stripped, trailing blanks go, and the last newline is not kept" {
    try expectStripped("\"\"\"\n    Walk on.\n      Keep clear.   \n    \"\"\"", "Walk on.\n  Keep clear.");
    try expectStripped("\"\"\"\n    \"\"\"", "");
    try expectStripped("\"\"\"\n\n    \"\"\"", "");
    try expectStripped("\"\"\"\n    a\n\n  \t\n    b\n\n    \"\"\"", "a\n\n\nb\n");
    try expectStripped("\"\"\"\r\n    a\r\n    b\r\n    \"\"\"", "a\nb");
    // A join, and an escaped backslash that is not one.
    try expectStripped("\"\"\"\n  one \\\n  two \\\\\n  three\n  \"\"\"", "one two \\\\\nthree");
}

test "a line indented less than the closing delimiter is refused where it is" {
    const raw = "\"\"\"\n    fine\n  short\n    \"\"\"";
    const s = try strip(testing.allocator, raw);
    try testing.expectEqualStrings("  short", raw[s.under_indented.offset..][0..s.under_indented.len]);
}

test "two blocks are the same text whatever their indentation and trailing blanks" {
    try testing.expect(sameText("\"\"\"\n  a\n    b\n  \"\"\"", "\"\"\"\n        a  \n          b\t\n        \"\"\""));
    try testing.expect(!sameText("\"\"\"\n  a\n  \"\"\"", "\"\"\"\n  b\n  \"\"\""));
    try testing.expect(!sameText("\"\"\"\n  a\n  \"\"\"", "\"\"\"\n  a\n    b\n  \"\"\""));
}
