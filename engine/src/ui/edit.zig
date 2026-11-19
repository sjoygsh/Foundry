//! Text editing, shared by `textField` and `textArea` (`game-ui.md` §8).
//!
//! **The buffer is the caller's**, UTF-8, edited in place within its capacity. The kernel keeps
//! only what is a property of editing it: the caret and the selection's other end (`State`), a
//! column a vertical move keeps, and one undo history for the editor being edited, which is
//! forgotten when the focus leaves it, because the caller may rewrite the buffer whenever it is
//! not being edited and a history that outlived that could undo into text it never recorded.
//!
//! **Everything arriving is untrusted** — typing from a device, pasted text from another program,
//! a buffer a game or a mod filled — so it is validated and repaired, never asserted: invalid
//! UTF-8 is dropped, control characters are stripped (a newline is kept in an area), and text
//! that does not fit is cut at a codepoint.
//!
//! **No device is touched.** Pasted text arrives in `Input.paste`, filled by the host on the
//! paste chord; copied and cut text leaves in `Context.copied`, which the host writes to the
//! clipboard after `end`.

const std = @import("std");
const core = @import("core");

const Allocator = std.mem.Allocator;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const State = @import("state.zig").State;
const FontMetrics = @import("style.zig").FontMetrics;

const log = core.log.scoped(.ui);

/// The largest buffer an editor edits, in bytes. A larger one is drawn and refused, with a
/// warning when an edit is asked of it.
pub const max_bytes: usize = 64 * 1024;

/// How many edits an editor's history holds; the oldest is forgotten past it.
pub const history_capacity = 64;

/// Whether an editor is one line (a newline is never inserted) or many.
pub const Mode = enum { line, area };

/// One drawn line of an area: the bytes from `start` to `end`. The bytes after `end` up to the
/// next line's start are a consumed run of spaces or a newline.
pub const Line = struct { start: u32, end: u32 };

/// The caret and the selection's other end.
pub const Selection = struct {
    caret: u32 = 0,
    anchor: u32 = 0,
};

/// The undo history of the editor being edited: a ring of replacements, each the bytes it removed
/// and inserted at one offset and the selection either side.
pub const History = struct {
    owner: Id = .none,
    entries: [history_capacity]Entry = @splat(.{}),
    /// The oldest entry's slot.
    first: u32 = 0,
    /// Entries recorded, done or undone.
    count: u32 = 0,
    /// How many of them are applied: undo takes the one before this, redo the one at it.
    done: u32 = 0,
    /// The last entry is typing that the next typed text may join.
    merging: bool = false,

    pub const Entry = struct {
        at: u32 = 0,
        removed: std.ArrayList(u8) = .empty,
        inserted: std.ArrayList(u8) = .empty,
        before: Selection = .{},
        after: Selection = .{},
    };

    pub fn deinit(self: *History, gpa: Allocator) void {
        for (&self.entries) |*e| {
            e.removed.deinit(gpa);
            e.inserted.deinit(gpa);
        }
        self.* = .{};
    }

    /// Forget every edit, keeping the memory for the next editor.
    pub fn clear(self: *History) void {
        self.owner = .none;
        self.first = 0;
        self.count = 0;
        self.done = 0;
        self.merging = false;
    }

    pub fn canUndo(self: *const History) bool {
        return self.done > 0;
    }

    pub fn canRedo(self: *const History) bool {
        return self.done < self.count;
    }

    fn slot(self: *History, i: u32) *Entry {
        return &self.entries[(self.first + i) % history_capacity];
    }

    /// Record a replacement of `removed` by `inserted` at `at`. Typing joins the typing before it
    /// when it continues where that ended, so a typed word undoes as one.
    fn record(self: *History, gpa: Allocator, at: u32, removed: []const u8, inserted: []const u8, before: Selection, after: Selection, typing: bool) Allocator.Error!void {
        // Anything undone is no longer redoable once something new is done.
        self.count = self.done;
        if (typing and self.merging and self.done > 0) {
            const last = self.slot(self.done - 1);
            if (removed.len == 0 and last.at + last.inserted.items.len == at) {
                try last.inserted.appendSlice(gpa, inserted);
                last.after = after;
                return;
            }
        }
        if (self.count == history_capacity) {
            self.first = (self.first + 1) % history_capacity;
            self.count -= 1;
            self.done -= 1;
        }
        const e = self.slot(self.count);
        e.at = at;
        e.removed.clearRetainingCapacity();
        e.inserted.clearRetainingCapacity();
        try e.removed.appendSlice(gpa, removed);
        try e.inserted.appendSlice(gpa, inserted);
        e.before = before;
        e.after = after;
        self.count += 1;
        self.done = self.count;
        self.merging = typing;
    }
};

/// One frame of an editor being edited.
pub const Editor = struct {
    ctx: *Context,
    id: Id,
    buffer: []u8,
    len: *usize,
    state: *State,
    mode: Mode,
    /// The drawn lines, for an area's vertical moves; one line for a field.
    lines: []const Line = &.{},
    metrics: FontMetrics,
    scale: f32,
    /// Lines a page moves.
    page: u32 = 1,
    changed: bool = false,

    pub fn text(self: *const Editor) []const u8 {
        return self.buffer[0..self.len.*];
    }

    pub fn selection(self: *const Editor) struct { u32, u32 } {
        return .{ @min(self.state.caret, self.state.anchor), @max(self.state.caret, self.state.anchor) };
    }

    fn sel(self: *const Editor) Selection {
        return .{ .caret = self.state.caret, .anchor = self.state.anchor };
    }

    fn history(self: *Editor) *History {
        const h = &self.ctx.history;
        if (h.owner != self.id) {
            h.clear();
            h.owner = self.id;
        }
        return h;
    }

    /// Replace the selection with `bytes`, already clean, cut to what fits. True if anything
    /// changed.
    fn replace(self: *Editor, bytes_in: []const u8, typing: bool) bool {
        const lo, const hi = self.selection();
        const room = self.buffer.len - (self.len.* - (hi - lo));
        const bytes = bytes_in[0..fitting(bytes_in, room)];
        if (bytes.len == 0 and lo == hi) return false;
        const before = self.sel();
        const after: Selection = .{ .caret = @intCast(lo + bytes.len), .anchor = @intCast(lo + bytes.len) };
        self.history().record(self.ctx.gpa, lo, self.buffer[lo..hi], bytes, before, after, typing) catch {
            // A history that cannot grow is a history that cannot be trusted to undo this.
            self.ctx.history.clear();
        };
        splice(self.buffer, self.len, lo, hi, bytes);
        self.state.caret = after.caret;
        self.state.anchor = after.anchor;
        self.state.goal = -1;
        self.changed = true;
        return true;
    }

    fn move(self: *Editor, to: usize, extend: bool) void {
        // A caret moved ends a typed run: what is typed next undoes on its own.
        self.ctx.history.merging = false;
        self.state.caret = @intCast(@min(to, self.len.*));
        if (!extend) self.state.anchor = self.state.caret;
    }

    fn undo(self: *Editor) void {
        const h = self.history();
        h.merging = false;
        if (!h.canUndo()) return;
        const e = h.slot(h.done - 1);
        if (!self.applies(e.at, e.inserted.items, e.removed.items)) return h.clear();
        splice(self.buffer, self.len, e.at, e.at + e.inserted.items.len, e.removed.items);
        self.restore(e.before);
        h.done -= 1;
    }

    fn redo(self: *Editor) void {
        const h = self.history();
        h.merging = false;
        if (!h.canRedo()) return;
        const e = h.slot(h.done);
        if (!self.applies(e.at, e.removed.items, e.inserted.items)) return h.clear();
        splice(self.buffer, self.len, e.at, e.at + e.removed.items.len, e.inserted.items);
        self.restore(e.after);
        h.done += 1;
    }

    /// Whether `present` is at `at` now and `wanted` fits in its place: an entry applies only to
    /// the text it recorded.
    fn applies(self: *const Editor, at: u32, present: []const u8, wanted: []const u8) bool {
        const t = self.text();
        if (at + present.len > t.len or !std.mem.eql(u8, t[at..][0..present.len], present)) return false;
        return self.len.* - present.len + wanted.len <= self.buffer.len;
    }

    fn restore(self: *Editor, s: Selection) void {
        self.state.caret = @min(s.caret, @as(u32, @intCast(self.len.*)));
        self.state.anchor = @min(s.anchor, @as(u32, @intCast(self.len.*)));
        self.state.goal = -1;
        self.changed = true;
    }

    /// Insert `raw` from outside, cleaned for this editor's mode.
    fn insertClean(self: *Editor, raw: []const u8, typing: bool) Allocator.Error!void {
        const scratch = &self.ctx.edit_scratch;
        scratch.clearRetainingCapacity();
        try clean(self.ctx.gpa, scratch, raw, self.mode);
        if (scratch.items.len != 0) _ = self.replace(scratch.items, typing);
    }

    /// The frame's keys, typing and paste, applied in that order.
    pub fn keys(self: *Editor) Allocator.Error!void {
        const input = &self.ctx.input;
        const k = &input.keys;
        const m = k.modifiers;
        const command = input.shortcuts.command(m);
        const word = input.shortcuts.word(m);
        const shift = m.shift;
        const lo, const hi = self.selection();

        if (command and k.wasPressed(.a)) {
            self.state.anchor = 0;
            self.state.caret = @intCast(self.len.*);
        }
        if (command and (k.wasPressed(.c) or k.wasPressed(.x)) and lo != hi) {
            try self.ctx.setCopied(self.text()[lo..hi]);
            if (k.wasPressed(.x)) _ = self.replace("", false);
        }
        if (command and k.wasPressed(.z)) {
            if (shift) self.redo() else self.undo();
        }

        for (input.text) |typed| {
            const bytes = typed.text();
            // A typed event is one keystroke's text from a device: all of it valid, or none.
            if (!std.unicode.utf8ValidateSlice(bytes)) continue;
            try self.insertClean(bytes, true);
        }
        if (input.paste.len != 0) try self.insertClean(input.paste, false);
        if (self.mode == .area and (k.wasPressed(.enter) or k.wasPressed(.kp_enter))) _ = self.replace("\n", false);

        if (k.wasPressed(.backspace)) self.erase(.back, word);
        if (k.wasPressed(.delete)) self.erase(.forward, word);

        const t = self.text();
        const now: usize = self.state.caret;
        const a, const b = self.selection();
        const collapsing = !shift and a != b;
        if (k.wasPressed(.left)) {
            self.ctx.history.merging = false;
            if (input.shortcuts == .mac and m.super) self.move(self.lineStart(now), shift) else if (word) self.move(prevWord(t, now), shift) else if (collapsing) self.move(a, false) else self.move(prevBoundary(t, now), shift);
            self.state.goal = -1;
        }
        if (k.wasPressed(.right)) {
            self.ctx.history.merging = false;
            if (input.shortcuts == .mac and m.super) self.move(self.lineEnd(now), shift) else if (word) self.move(nextWord(t, now), shift) else if (collapsing) self.move(b, false) else self.move(nextBoundary(t, now), shift);
            self.state.goal = -1;
        }
        const whole = (input.shortcuts == .pc and m.ctrl);
        if (k.wasPressed(.home)) {
            self.move(if (whole or self.mode == .line) 0 else self.lineStart(now), shift);
            self.state.goal = -1;
        }
        if (k.wasPressed(.end)) {
            self.move(if (whole or self.mode == .line) t.len else self.lineEnd(now), shift);
            self.state.goal = -1;
        }
        if (self.mode == .area) {
            const top = input.shortcuts == .mac and m.super;
            if (k.wasPressed(.up)) if (top) self.move(0, shift) else self.vertical(-1, shift);
            if (k.wasPressed(.down)) if (top) self.move(t.len, shift) else self.vertical(1, shift);
            if (k.wasPressed(.page_up)) self.vertical(-@as(i64, self.page), shift);
            if (k.wasPressed(.page_down)) self.vertical(@as(i64, self.page), shift);
        }
    }

    fn erase(self: *Editor, direction: enum { back, forward }, word: bool) void {
        const lo, const hi = self.selection();
        if (lo == hi) {
            const t = self.text();
            const to = switch (direction) {
                .back => if (word) prevWord(t, lo) else prevBoundary(t, lo),
                .forward => if (word) nextWord(t, lo) else nextBoundary(t, lo),
            };
            if (to == lo) return;
            self.state.anchor = @intCast(to);
        }
        _ = self.replace("", false);
    }

    /// The pointer's press, double-click and drag at byte `at`.
    pub fn pointer(self: *Editor, pressed: bool, double: bool, dragging: bool, at: usize) void {
        if (pressed) {
            self.ctx.history.merging = false;
            self.state.goal = -1;
            if (double) {
                const lo, const hi = wordAround(self.text(), at);
                self.state.anchor = @intCast(lo);
                self.state.caret = @intCast(hi);
            } else {
                self.move(at, self.ctx.input.keys.modifiers.shift);
            }
        } else if (dragging) {
            self.move(at, true);
        }
    }

    /// How many drawn lines there are: a field's one, or an area's.
    pub fn lineCount(self: *const Editor) usize {
        return if (self.mode == .line) 1 else @max(1, self.lines.len);
    }

    /// Drawn line `index`: a field's whole text, or an area's line as laid out.
    pub fn drawnLine(self: *const Editor, index: usize) Line {
        if (self.mode == .line or self.lines.len == 0) return .{ .start = 0, .end = @intCast(self.len.*) };
        return self.lines[@min(index, self.lines.len - 1)];
    }

    /// The drawn line holding byte `at`: the last whose start is at or before it.
    pub fn lineOf(self: *const Editor, at: usize) usize {
        if (self.mode == .line) return 0;
        var i: usize = 0;
        for (self.lines, 0..) |l, k| {
            if (l.start <= at) i = k else break;
        }
        return i;
    }

    fn lineStart(self: *const Editor, at: usize) usize {
        return self.drawnLine(self.lineOf(at)).start;
    }

    fn lineEnd(self: *const Editor, at: usize) usize {
        return self.drawnLine(self.lineOf(at)).end;
    }

    /// Where on its line byte `at` is drawn, in points from the line's start.
    pub fn xOf(self: *const Editor, at: usize) f32 {
        const line = self.drawnLine(self.lineOf(at));
        const to = std.math.clamp(at, line.start, line.end);
        return self.metrics.measure(self.text()[line.start..to], self.scale).x;
    }

    /// The boundary on line `index` nearest `x` points from its start.
    pub fn atX(self: *const Editor, index: usize, x: f32) usize {
        const line = self.drawnLine(index);
        const t = self.text();
        var best: usize = line.start;
        var best_distance: f32 = std.math.inf(f32);
        var at: usize = line.start;
        while (true) {
            const w = self.metrics.measure(t[line.start..at], self.scale).x;
            const d = @abs(w - x);
            if (d < best_distance) {
                best_distance = d;
                best = at;
            }
            if (at >= line.end) break;
            at = nextBoundary(t[0..line.end], at);
        }
        return best;
    }

    /// Move `by` drawn lines, keeping the column the first move started from. Past the first
    /// line is the start, past the last the end.
    fn vertical(self: *Editor, by: i64, extend: bool) void {
        const at: usize = self.state.caret;
        if (self.state.goal < 0) self.state.goal = self.xOf(at);
        const from: i64 = @intCast(self.lineOf(at));
        const to = from + by;
        const goal = self.state.goal;
        if (to < 0) {
            self.move(0, extend);
        } else if (to >= self.lineCount()) {
            self.move(self.len.*, extend);
        } else {
            self.move(self.atX(@intCast(to), goal), extend);
        }
        self.state.goal = goal;
        self.ctx.history.merging = false;
    }
};

/// Drop what an editor cannot hold from `text`, in place: invalid UTF-8, byte by byte. True if
/// anything was dropped. A caller's buffer is untrusted, and one an editor walked as substitutes
/// would be text the user could not see or delete meaningfully.
pub fn repair(buffer: []u8, len: *usize) bool {
    const t = buffer[0..len.*];
    if (std.unicode.utf8ValidateSlice(t)) return false;
    var out: usize = 0;
    var i: usize = 0;
    while (i < t.len) {
        const n = std.unicode.utf8ByteSequenceLength(t[i]) catch {
            i += 1;
            continue;
        };
        if (i + n > t.len or !std.unicode.utf8ValidateSlice(t[i..][0..n])) {
            i += 1;
            continue;
        }
        std.mem.copyForwards(u8, buffer[out..], t[i..][0..n]);
        out += n;
        i += n;
    }
    len.* = out;
    return true;
}

/// `raw` as an editor of `mode` takes it, appended to `out`: valid codepoints only, no control
/// characters, a newline kept in an area and dropped in a field, a carriage return always
/// dropped.
pub fn clean(gpa: Allocator, out: *std.ArrayList(u8), raw: []const u8, mode: Mode) Allocator.Error!void {
    var i: usize = 0;
    while (i < raw.len) {
        const n = std.unicode.utf8ByteSequenceLength(raw[i]) catch {
            i += 1;
            continue;
        };
        if (i + n > raw.len) break;
        const slice = raw[i..][0..n];
        const codepoint = std.unicode.utf8Decode(slice) catch {
            i += 1;
            continue;
        };
        i += n;
        if (codepoint == '\n') {
            if (mode == .area) try out.append(gpa, '\n');
            continue;
        }
        if (codepoint < 0x20 or codepoint == 0x7F or (codepoint >= 0x80 and codepoint < 0xA0)) continue;
        try out.appendSlice(gpa, slice);
    }
}

/// How much of `bytes` fits in `room`, cut at a codepoint.
fn fitting(bytes: []const u8, room: usize) usize {
    if (bytes.len <= room) return bytes.len;
    var n = room;
    while (n > 0 and isContinuation(bytes[n])) n -= 1;
    return n;
}

/// Replace `buffer[lo..hi]` with `bytes`, which the caller has made fit.
fn splice(buffer: []u8, len: *usize, lo: usize, hi: usize, bytes: []const u8) void {
    const tail = len.* - hi;
    const new_len = lo + bytes.len + tail;
    if (bytes.len > hi - lo) {
        std.mem.copyBackwards(u8, buffer[lo + bytes.len .. new_len], buffer[hi..len.*]);
    } else {
        std.mem.copyForwards(u8, buffer[lo + bytes.len .. new_len], buffer[hi..len.*]);
    }
    @memcpy(buffer[lo..][0..bytes.len], bytes);
    len.* = new_len;
}

pub fn isContinuation(b: u8) bool {
    return b & 0xC0 == 0x80;
}

/// `at`, moved back to the start of the codepoint it lands inside.
pub fn alignBoundary(text: []const u8, at: usize) usize {
    var i = @min(at, text.len);
    while (i > 0 and i < text.len and isContinuation(text[i])) i -= 1;
    return i;
}

pub fn prevBoundary(text: []const u8, at: usize) usize {
    if (at == 0) return 0;
    var i = @min(at, text.len) - 1;
    while (i > 0 and isContinuation(text[i])) i -= 1;
    return i;
}

pub fn nextBoundary(text: []const u8, at: usize) usize {
    if (at >= text.len) return text.len;
    var i = at + 1;
    while (i < text.len and isContinuation(text[i])) i += 1;
    return i;
}

/// A byte of a word: a letter, a digit, an underscore, or any byte of a codepoint past ASCII.
fn isWord(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

/// The start of the word before `at`, past any gap before it.
pub fn prevWord(text: []const u8, at: usize) usize {
    var i = @min(at, text.len);
    while (i > 0 and !isWord(text[i - 1])) i -= 1;
    while (i > 0 and isWord(text[i - 1])) i -= 1;
    return i;
}

/// The end of the word after `at`, past any gap before it.
pub fn nextWord(text: []const u8, at: usize) usize {
    var i = @min(at, text.len);
    while (i < text.len and !isWord(text[i])) i += 1;
    while (i < text.len and isWord(text[i])) i += 1;
    return i;
}

/// The word around `at`, or the run of spaces and marks there when it is not in a word.
pub fn wordAround(text: []const u8, at_in: usize) struct { usize, usize } {
    const at = @min(at_in, text.len);
    const in_word = (at < text.len and isWord(text[at])) or (at > 0 and isWord(text[at - 1]));
    var lo = at;
    var hi = at;
    if (in_word) {
        while (lo > 0 and isWord(text[lo - 1])) lo -= 1;
        while (hi < text.len and isWord(text[hi])) hi += 1;
    } else {
        while (lo > 0 and !isWord(text[lo - 1]) and text[lo - 1] != '\n') lo -= 1;
        while (hi < text.len and !isWord(text[hi]) and text[hi] != '\n') hi += 1;
    }
    return .{ lo, hi };
}

/// The drawn lines of `text` wrapped at `width`, into `out`: `lineAt` from each start until the
/// text is used, and an empty last line after a final newline, where a caret may stand.
pub fn layoutLines(gpa: Allocator, out: *std.ArrayList(Line), metrics: FontMetrics, text: []const u8, scale: f32, width: f32) Allocator.Error!void {
    out.clearRetainingCapacity();
    var start: usize = 0;
    while (true) {
        const l = metrics.lineAt(text, start, scale, width);
        try out.append(gpa, .{ .start = @intCast(start), .end = @intCast(l.end) });
        if (l.next >= text.len) {
            if (l.end < text.len) try out.append(gpa, .{ .start = @intCast(text.len), .end = @intCast(text.len) });
            break;
        }
        // Every line moves on; one that would not is a measurer's mistake, stepped past.
        start = if (l.next > start) l.next else nextBoundary(text, start);
    }
}

/// Refuse a buffer past `max_bytes`, once per edit asked of it: drawn, never edited.
pub fn refuseOversize(ctx: *Context, id: Id, capacity: usize) bool {
    if (capacity <= max_bytes) return false;
    if (ctx.isEditing(id)) {
        log.warn("text editor 0x{x:0>16} has a buffer of {d} bytes, more than {d}; it is shown and not edited", .{ id.bits(), capacity, max_bytes });
        ctx.endEditing();
    }
    return true;
}

const testing = std.testing;

test "words, boundaries and the word around a point" {
    const t = "one, two  three";
    try testing.expectEqual(@as(usize, 3), nextWord(t, 0));
    try testing.expectEqual(@as(usize, 8), nextWord(t, 3));
    try testing.expectEqual(@as(usize, 10), prevWord(t, 15));
    try testing.expectEqual(@as(usize, 5), prevWord(t, 10));
    const a_lo, const a_hi = wordAround(t, 6);
    try testing.expectEqual([2]usize{ 5, 8 }, [2]usize{ a_lo, a_hi });
    const b_lo, const b_hi = wordAround(t, 9);
    try testing.expectEqual([2]usize{ 8, 10 }, [2]usize{ b_lo, b_hi });
    // A codepoint past ASCII is a word's.
    try testing.expectEqual(@as(usize, 5), nextWord("caf\u{e9} x", 0));
}

test "cleaning keeps codepoints, drops controls and bad bytes, and keeps newlines only in an area" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try clean(testing.allocator, &out, "a\tb\r\nc\xffd\x00e\u{85}f\u{e9}", .area);
    try testing.expectEqualStrings("ab\ncdef\u{e9}", out.items);
    out.clearRetainingCapacity();
    try clean(testing.allocator, &out, "a\nb", .line);
    try testing.expectEqualStrings("ab", out.items);
}

test "a buffer with bad bytes is repaired, and a good one is left alone" {
    var buf = "a\xffb\xe4\xb8c".*;
    var len: usize = buf.len;
    try testing.expect(repair(&buf, &len));
    try testing.expectEqualStrings("abc", buf[0..len]);
    try testing.expect(!repair(&buf, &len));
}

test "text that does not fit is cut at a codepoint" {
    try testing.expectEqual(@as(usize, 1), fitting("a\u{e9}", 2));
    try testing.expectEqual(@as(usize, 3), fitting("a\u{e9}", 3));
}
