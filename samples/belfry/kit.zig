//! What the belfry's screens share: one frame's surroundings and its layouts, a list longer than
//! the window, a yes-or-no question, and a name typed or picked letter by letter.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const locale = @import("locale");
const ui = @import("ui");
const text_mod = @import("text.zig");
const Text = text_mod.Text;

const Allocator = std.mem.Allocator;
const Vec2 = core.math.Vec2;
const Rect = core.math.Rect;

/// The layouts in `content/layouts.fdt`, by the name after `belfry:layouts.`.
pub const Name = enum {
    hud,
    title,
    pause,
    ended,
    options,
    controls,
    saves,
    rename,
    other_mods,
    next_start,
    mods,
    mod,
    report,
    question,

    pub fn id(self: Name) core.ContentId {
        return switch (self) {
            inline else => |n| comptime core.ContentId.fromString("belfry:layouts." ++ @tagName(n)),
        };
    }
};

/// Every layout, resolved once and again when content or the language changes.
pub const Layouts = struct {
    held: std.EnumArray(Name, app.UiLayoutHeld),

    pub fn init() Layouts {
        var self: Layouts = .{ .held = undefined };
        for (std.enums.values(Name)) |n| self.held.set(n, .init(n.id()));
        return self;
    }

    pub fn deinit(self: *Layouts) void {
        for (&self.held.values) |*h| h.deinit();
    }
};

/// What a frame's screens left wrong: nothing, for the belfry's own content.
pub const Report = struct {
    missing: u32 = 0,
    unused: u32 = 0,
    overflowing: u32 = 0,
    /// The last layout with any of them, and the node cut the most.
    layout: ?Name = null,
    widest: ?[]const u8 = null,

    pub fn clean(self: Report) bool {
        return self.missing == 0 and self.unused == 0 and self.overflowing == 0;
    }
};

/// One frame, as a screen sees it.
pub const Env = struct {
    gpa: Allocator,
    ctx: *ui.Context,
    t: Text,
    size: Vec2,
    layouts: *Layouts,
    store: *const data.Store,
    content_generation: u64,
    string_generation: u64,
    diags: *data.Diagnostics,
    report: *Report,

    /// `name`'s layout, started for this frame, or null when content no longer has it: a mod
    /// removed or broke it. The screen then draws nothing, and Back still leaves it.
    pub fn open(self: *const Env, name: Name) Allocator.Error!?ui.Screen {
        const held = self.layouts.held.getPtr(name);
        const layout = try held.get(self.gpa, self.store, self.t.strings, self.content_generation, self.string_generation, self.diags) orelse return null;
        return try ui.Screen.begin(self.ctx, layout, self.t.arena);
    }

    /// Runs `s`, gives `focus` the focus when a screen asked for one, and keeps its report.
    pub fn run(self: *const Env, name: Name, s: *ui.Screen, focus: ?[]const u8) Allocator.Error!void {
        try s.run();
        // After `run`, so it wins over the layout's own focus on the frame a screen opens.
        if (focus) |node| _ = s.focus(node);
        const r = s.report();
        self.report.missing += r.missing;
        self.report.unused += r.unused;
        self.report.overflowing += r.overflowing;
        if (r.missing + r.unused + r.overflowing != 0) self.report.layout = name;
        if (r.widest) |node| self.report.widest = node;
    }

    /// `text` as wide as `width` at the style's size, cut and ended with dots when it is wider. For
    /// a name a player or a file wrote.
    pub fn fit(self: *const Env, text: []const u8, width: f32) Allocator.Error![]const u8 {
        const style = self.ctx.style;
        if (style.font.measure(text, style.text_scale).x <= width) return text;
        const dots = "...";
        const room = width - style.font.measure(dots, style.text_scale).x;
        var low: usize = 0;
        var high: usize = text.len;
        while (low < high) {
            const middle = (low + high + 1) / 2;
            if (style.font.measure(text_mod.cut(text, middle), style.text_scale).x <= room) low = middle else high = middle - 1;
        }
        return std.mem.concat(self.t.arena, u8, &.{ text_mod.cut(text, low), dots });
    }
};

/// A list longer than its place on screen: `page` items from `first`, in a `repeat`.
///
/// Focus does not scroll a container, so a pad could walk off the visible end of one. Here every
/// row drawn is on screen, and pressing down on the last one moves the window instead of the focus.
pub const List = struct {
    first: usize = 0,
    /// How many rows fit, from the last frame's layout.
    page: usize = 1,

    pub fn shown(self: *const List, total: usize) usize {
        return @min(self.page, total - @min(self.first, total));
    }

    /// Keeps the window inside a list that shrank.
    pub fn clamp(self: *List, total: usize) void {
        self.first = @min(self.first, total -| self.page);
    }

    /// Moves the window so that item `i` is in it.
    pub fn reveal(self: *List, i: usize) void {
        if (i < self.first) self.first = i;
        if (i >= self.first + self.page) self.first = i + 1 - self.page;
    }

    /// Before the frame's words are bound: the wheel over `area`, and up and down on the first and
    /// last row's `node`.
    pub fn steer(self: *List, env: *const Env, s: *const ui.Screen, area: Rect, repeat: []const u8, node: []const u8, total: usize) void {
        self.clamp(total);
        const ctx = env.ctx;
        if (area.contains(ctx.input.pointer) and ctx.input.wheel.y != 0) {
            if (ctx.input.wheel.y > 0) self.first -|= 1 else self.first = @min(self.first + 1, total -| self.page);
        }
        const rows = self.shown(total);
        if (rows == 0) return;
        if (self.first > 0 and ctx.takeNav(rowId(s, repeat, 0, node), .up)) {
            self.first -= 1;
        } else if (self.first + rows < total and ctx.takeNav(rowId(s, repeat, rows - 1, node), .down)) {
            self.first += 1;
        }
    }

    /// After `run`: how many rows fit in `area` below each other, with `below` left under them.
    pub fn measure(self: *List, s: *const ui.Screen, area: []const u8, repeat: []const u8, row: []const u8, below: f32, gap: f32) void {
        const place = s.rectOf(area) orelse return;
        const one = s.rectOf(row) orelse return;
        if (s.rectOf(repeat) == null or !(one.h > 0)) return;
        const fits = (place.h - below + gap) / (one.h + gap);
        self.page = if (fits >= 1) @trunc(@min(fits, 64)) else 1;
    }
};

/// The id of `node` in row `i` of `repeat`, as `ui.Screen` seeds it.
pub fn rowId(s: *const ui.Screen, repeat: []const u8, i: usize, node: []const u8) ui.Id {
    return s.layout.seed.child(repeat).childIndex(i).child(node);
}

/// "9 to 16 of 40", or null when the whole list is on screen.
pub fn range(t: Text, list: *const List, total: usize) Allocator.Error!?[]const u8 {
    const rows = list.shown(total);
    if (rows == total) return null;
    return try t.with("list.range", &.{
        .int("first", @intCast(list.first + 1)),
        .int("last", @intCast(list.first + rows)),
        .int("total", @intCast(total)),
    });
}

/// A list of lines with nothing to choose in it: a page at a time, by two buttons.
pub const Lines = struct {
    list: List = .{},

    /// Binds `lines` and the paging. `run` follows, then `finish`.
    pub fn bind(self: *Lines, env: *const Env, s: *ui.Screen, lines: []const []const u8, width: f32) Allocator.Error!void {
        self.list.clamp(lines.len);
        const n = self.list.shown(lines.len);
        s.count("lines", n);
        // A repeat of nothing is still measured, by its template's unbound words.
        s.visible("lines", n != 0);
        for (lines[self.list.first..][0..n], 0..) |line, i| try s.textAt("text", i, try env.fit(line, width));
        const more = try range(env.t, &self.list, lines.len);
        s.visible("pages", more != null);
        if (more) |words| {
            try s.text("more", words);
            s.enable("earlier", self.list.first > 0);
            s.enable("later", self.list.first + n < lines.len);
        }
    }

    pub fn finish(self: *Lines, s: *const ui.Screen, total: usize) void {
        self.list.measure(s, "list", "lines", "text", 0, 0);
        if (s.clicked("earlier")) self.list.first -|= self.list.page;
        if (s.clicked("later")) self.list.first = @min(self.list.first + self.list.page, total -| self.list.page);
    }
};

/// Packages every belfry has: the engine's and the sample's own. The rest are the player's mods.
pub fn isBase(id: core.ContentId) bool {
    return id.eql(comptime .fromString("foundry:core")) or id.eql(comptime .fromString("belfry:content"));
}

/// What a mod calls itself when it is installed, and its ID otherwise.
pub fn modName(mods: ?*const app.ModSet, id: core.ContentId, spelled: []const u8) []const u8 {
    if (mods) |set| for (set.installed()) |*i| {
        if (i.candidate.manifest.id.eql(id) and i.candidate.manifest.name.len != 0) return i.candidate.manifest.name;
    };
    return spelled;
}

/// A question over the screen, with Yes and No, and the focus on No. Back is No.
pub const Confirm = struct {
    opened: bool = false,

    const id: ui.Id = ui.Id.root.child("belfry").child("confirm");

    /// Each frame the question stands. Answers once.
    pub fn ask(self: *Confirm, env: *const Env, question: []const u8) Allocator.Error!?bool {
        const ctx = env.ctx;
        const no_id = id.child("no");
        if (!ctx.isPopupOpen(id)) {
            // Open before and closed since: the kernel's Back.
            if (self.opened) return self.close(ctx, false);
            ctx.openPopup(id);
            ctx.focusWhenOpened(no_id);
            self.opened = true;
        }
        const style = ctx.style;
        const wanted = style.font.measure(question, style.text_scale).x + style.padding.x * 4;
        const width = std.math.clamp(wanted, 360, @max(360, env.size.x - 80));
        const wrap: ui.Wrap = .{ .width = width - style.padding.x * 2 };
        const words = style.font.measureIn(question, style.text_scale, wrap);
        const height = @max(words.y, style.line_height) + style.line_height * 2 + style.padding.y * 2;
        var answer: ?bool = null;
        if (try ui.beginModal(ctx, id, .init(width, height))) {
            defer ui.endModal(ctx) catch {};
            const inside = ctx.region().remaining();
            try ctx.list.addTextIn(ctx.gpa, .init(@round(inside.x), @round(inside.y)), question, style.text, style.text_scale, wrap);
            const half = (inside.w - style.spacing) / 2;
            const top = inside.y + inside.h - style.line_height;
            if (try ui.buttonIn(ctx, id.child("yes"), try env.t.word("confirm.yes"), .init(inside.x, top, half, style.line_height))) answer = true;
            if (try ui.buttonIn(ctx, no_id, try env.t.word("confirm.no"), .init(inside.x + half + style.spacing, top, half, style.line_height))) answer = false;
        }
        return if (answer) |yes| self.close(ctx, yes) else null;
    }

    fn close(self: *Confirm, ctx: *ui.Context, yes: bool) bool {
        if (ctx.isPopupOpen(id)) ctx.closePopup(id);
        self.opened = false;
        return yes;
    }
};

/// A name for a save or a profile. The field takes a keyboard; the letters under it take a pad.
pub const NameEdit = struct {
    /// A slot's label is the longest name there is.
    buffer: [app.saves.max_label_bytes]u8 = undefined,
    len: usize = 0,
    limit: usize = app.saves.max_label_bytes,
    /// A string key.
    heading: []const u8 = "",
    note: ?[]const u8 = null,
    upper: bool = false,

    pub const Outcome = enum { editing, done, back };

    pub fn begin(heading: []const u8, old: []const u8, limit: usize) NameEdit {
        var self: NameEdit = .{ .heading = heading, .limit = @min(limit, app.saves.max_label_bytes) };
        const start = text_mod.cut(old, self.limit);
        @memcpy(self.buffer[0..start.len], start);
        self.len = start.len;
        return self;
    }

    pub fn name(self: *const NameEdit) []const u8 {
        return std.mem.trim(u8, self.buffer[0..self.len], " ");
    }

    pub fn frame(self: *NameEdit, env: *const Env) Allocator.Error!Outcome {
        var s = try env.open(.rename) orelse return .editing;
        const rows = if (self.upper)
            [_][]const u8{ "rename.upper0", "rename.upper1", "rename.upper2", "rename.upper3" }
        else
            [_][]const u8{ "rename.lower0", "rename.lower1", "rename.lower2", "rename.lower3" };
        const repeats = [_][]const u8{ "keys0", "keys1", "keys2", "keys3" };
        const nodes = [_][]const u8{ "key0", "key1", "key2", "key3" };
        try s.text("heading", try env.t.word(self.heading));
        s.visible("note", self.note != null);
        if (self.note) |key| try s.text("note", try env.t.word(key));
        try s.field("name", self.buffer[0..self.limit], &self.len);
        var keys: [rows.len][]const []const u8 = undefined;
        for (rows, repeats, nodes, &keys) |row, repeat, node, *out| {
            // The letters are a translator's row, so each language has its own.
            out.* = try letters(env.t.arena, try env.t.word(row));
            s.count(repeat, out.len);
            for (out.*, 0..) |letter, i| try s.textAt(node, i, letter);
        }
        try env.run(.rename, &s, null);
        for (nodes, keys) |node, row| {
            if (s.clicked(node)) if (s.item(node)) |i| if (i < row.len) self.append(row[i]);
        }
        if (s.clicked("shift")) self.upper = !self.upper;
        if (s.clicked("space")) self.append(" ");
        if (s.clicked("erase") and self.len != 0) self.len = text_mod.cut(self.buffer[0..self.len], self.len - 1).len;
        if (s.changed("name")) self.note = null;
        if (s.clicked("back")) return .back;
        return if (s.clicked("done")) .done else .editing;
    }

    fn append(self: *NameEdit, letter: []const u8) void {
        self.note = null;
        if (self.len + letter.len > self.limit) return;
        @memcpy(self.buffer[self.len..][0..letter.len], letter);
        self.len += letter.len;
    }
};

fn letters(arena: Allocator, row: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    // Content is untrusted: a row that is not UTF-8, or longer than a window, ends there.
    while (at < row.len and out.items.len < 14) {
        const n = std.unicode.utf8ByteSequenceLength(row[at]) catch break;
        if (at + n > row.len) break;
        try out.append(arena, row[at..][0..n]);
        at += n;
    }
    return out.items;
}

const testing = std.testing;

test "belfry: a list's window follows an item and stays inside a list that shrank" {
    var list: List = .{ .page = 4 };
    try testing.expectEqual(4, list.shown(10));
    list.reveal(7);
    try testing.expectEqual(4, list.first);
    list.reveal(2);
    try testing.expectEqual(2, list.first);
    list.first = 6;
    list.clamp(7);
    try testing.expectEqual(3, list.first);
    list.clamp(2);
    try testing.expectEqual(0, list.first);
    try testing.expectEqual(2, list.shown(2));
    try testing.expectEqual(0, list.shown(0));
}

test "belfry: a row of letters splits on whole characters, and a broken one ends early" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const row = try letters(arena.allocator(), "aż-");
    try testing.expectEqual(3, row.len);
    try testing.expectEqualStrings("ż", row[1]);
    try testing.expectEqual(1, (try letters(arena.allocator(), "a\xc5")).len);
}

test "belfry: a name takes letters up to its limit and loses whole ones" {
    var edit: NameEdit = .begin("", "  wie", 7);
    edit.append("ż");
    edit.append("a");
    try testing.expectEqualStrings("wież", edit.name());
    edit.len = text_mod.cut(edit.buffer[0..edit.len], edit.len - 1).len;
    try testing.expectEqualStrings("wie", edit.name());
}
