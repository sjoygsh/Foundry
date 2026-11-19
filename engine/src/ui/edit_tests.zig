//! Editing (`game-ui.md` §8, §13.2), with no device: a field and an area driven by keys, typing,
//! the pointer and a paste, with the buffer, the selection and `Context.copied` read back.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");

const testing = std.testing;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Context = @import("context.zig").Context;
const Id = @import("id.zig").Id;
const Input = @import("input.zig").Input;
const Shortcuts = @import("input.zig").Shortcuts;
const Style = @import("style.zig").Style;
const edit = @import("edit.zig");
const widget = @import("widget.zig");

fn testStyle() Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 12,
        .padding = .init(0, 0),
        .spacing = 2,
        .text = .white,
        .text_dim = .white,
        .surface = .black,
        .control = .black,
        .control_hot = .black,
        .control_active = .black,
        .accent = .white,
    };
}

const screen: Rect = .init(0, 0, 800, 600);
/// An area 80 points wide (ten cells) and four lines of eight tall.
const area_box: Rect = .init(0, 0, 80, 32);
const field_box: Rect = .init(0, 100, 200, 12);
const away: Vec2 = .init(790, 590);

const Editor = struct {
    buffer: []u8,
    len: *usize,
    kind: enum { field, area } = .area,

    fn run(self: @This(), ctx: *Context) !bool {
        return switch (self.kind) {
            .area => widget.textAreaIn(ctx, area_id, self.buffer, self.len, area_box),
            .field => widget.textFieldIn(ctx, field_id, self.buffer, self.len, field_box),
        };
    }

    fn id(self: @This()) Id {
        return if (self.kind == .area) area_id else field_id;
    }
};

const area_id = Id.root.child("notes");
const field_id = Id.root.child("name");

fn base(shortcuts: Shortcuts) Input {
    var i = Input.at(away, .up);
    i.shortcuts = shortcuts;
    return i;
}

/// A frame with these keys pressed and these modifiers held.
fn keys(pressed: []const platform.Key, mods: platform.Modifiers, shortcuts: Shortcuts) Input {
    var i = base(shortcuts);
    for (pressed) |k| platform.key.setKey(&i.keys.keys_pressed, k, true);
    i.keys.modifiers = mods;
    return i;
}

fn frame(ctx: *Context, in: Input, e: Editor) !bool {
    ctx.begin(in, screen);
    const changed = try e.run(ctx);
    ctx.end();
    return changed;
}

fn typed(ctx: *Context, e: Editor, text: []const u8) !void {
    const t = [_]platform.event.TextInput{platform.event.TextInput.fromSlice(text).?};
    var in = base(.pc);
    in.text = &t;
    _ = try frame(ctx, in, e);
}

fn press(ctx: *Context, e: Editor, k: platform.Key, mods: platform.Modifiers) !void {
    _ = try frame(ctx, keys(&.{k}, mods, .pc), e);
}

fn start(ctx: *Context, e: Editor) !void {
    ctx.setFocus(e.id());
    ctx.beginEditing(e.id());
    _ = try frame(ctx, base(.pc), e);
}

fn selection(ctx: *Context, e: Editor) [2]u32 {
    const s = ctx.states.peek(e.id()).?;
    return .{ @min(s.caret, s.anchor), @max(s.caret, s.anchor) };
}

fn caret(ctx: *Context, e: Editor) u32 {
    return ctx.states.peek(e.id()).?.caret;
}

fn fill(buf: []u8, text: []const u8) usize {
    @memcpy(buf[0..text.len], text);
    return text.len;
}

test "the caret moves by codepoint, by word, to a drawn line's ends, by line and by page" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [256]u8 = undefined;
    // Ten cells a line: "alpha beta" fills one, "gamma" wraps to the next; then a hard line.
    var len = fill(&buf, "alpha beta gamma\ndelta\nepsilon\nzeta\neta");
    const e: Editor = .{ .buffer = &buf, .len = &len };
    try start(&ctx, e);

    try press(&ctx, e, .right, .{ .ctrl = true });
    try testing.expectEqual(@as(u32, 5), caret(&ctx, e));
    try press(&ctx, e, .right, .{ .ctrl = true });
    try testing.expectEqual(@as(u32, 10), caret(&ctx, e));
    try press(&ctx, e, .left, .{ .ctrl = true });
    try testing.expectEqual(@as(u32, 6), caret(&ctx, e));
    try press(&ctx, e, .right, .{});
    try testing.expectEqual(@as(u32, 7), caret(&ctx, e));

    // End is the drawn line's end, not the text line's: "alpha beta" wraps before "gamma".
    try press(&ctx, e, .end, .{});
    try testing.expectEqual(@as(u32, 10), caret(&ctx, e));
    try press(&ctx, e, .home, .{});
    try testing.expectEqual(@as(u32, 0), caret(&ctx, e));

    // Down keeps the column: from "al|pha" to "ga|mma", then "de|lta".
    try press(&ctx, e, .right, .{});
    try press(&ctx, e, .right, .{});
    try press(&ctx, e, .down, .{});
    try testing.expectEqual(@as(u32, 13), caret(&ctx, e));
    try press(&ctx, e, .down, .{});
    try testing.expectEqual(@as(u32, 19), caret(&ctx, e));
    // The column holds across every line it passes.
    try press(&ctx, e, .down, .{});
    try press(&ctx, e, .down, .{});
    try testing.expectEqual(@as(u32, 33), caret(&ctx, e));

    // A page is the four lines in view.
    try press(&ctx, e, .page_up, .{});
    try testing.expectEqual(@as(u32, 2), caret(&ctx, e));
    try press(&ctx, e, .page_down, .{});
    try press(&ctx, e, .page_down, .{});
    try testing.expectEqual(@as(u32, @intCast(len)), caret(&ctx, e));
    // Ctrl+Home is the whole text's start; on macOS it is Cmd and up.
    try press(&ctx, e, .home, .{ .ctrl = true });
    try testing.expectEqual(@as(u32, 0), caret(&ctx, e));
    _ = try frame(&ctx, keys(&.{.down}, .{ .super = true }, .mac), e);
    try testing.expectEqual(@as(u32, @intCast(len)), caret(&ctx, e));
    _ = try frame(&ctx, keys(&.{.left}, .{ .alt = true }, .mac), e);
    try testing.expectEqual(@as(u32, @intCast(len - 3)), caret(&ctx, e));
}

test "shift extends a selection, an arrow collapses it, and typing replaces it" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [64]u8 = undefined;
    var len = fill(&buf, "hello world");
    const e: Editor = .{ .buffer = &buf, .len = &len, .kind = .field };
    try start(&ctx, e);
    try press(&ctx, e, .right, .{ .shift = true, .ctrl = true });
    try testing.expectEqual([2]u32{ 0, 5 }, selection(&ctx, e));
    try press(&ctx, e, .right, .{});
    try testing.expectEqual([2]u32{ 5, 5 }, selection(&ctx, e));
    try press(&ctx, e, .home, .{ .shift = true });
    try typed(&ctx, e, "J");
    try testing.expectEqualStrings("J world", buf[0..len]);
}

test "a drag selects, a double-click selects a word, and a shifted press extends" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [64]u8 = undefined;
    var len = fill(&buf, "one two three");
    const e: Editor = .{ .buffer = &buf, .len = &len, .kind = .field };
    const y = field_box.y + 4;

    // Hot first, then a press at cell 1, a drag to cell 6, and the release.
    _ = try frame(&ctx, .at(.init(9, y), .up), e);
    _ = try frame(&ctx, .at(.init(9, y), .pressed), e);
    try testing.expectEqual(@as(u32, 1), caret(&ctx, e));
    _ = try frame(&ctx, .at(.init(47, y), .held), e);
    _ = try frame(&ctx, .at(.init(47, y), .released), e);
    try testing.expectEqual([2]u32{ 1, 6 }, selection(&ctx, e));

    var double = Input.at(.init(70, y), .pressed);
    double.keys.mouse.clicks = 2;
    _ = try frame(&ctx, double, e);
    _ = try frame(&ctx, .at(.init(70, y), .released), e);
    try testing.expectEqual([2]u32{ 8, 13 }, selection(&ctx, e));

    var shifted = Input.at(.init(17, y), .pressed);
    shifted.keys.modifiers.shift = true;
    _ = try frame(&ctx, shifted, e);
    try testing.expectEqual([2]u32{ 2, 8 }, selection(&ctx, e));
}

test "a paste is cleaned: controls stripped, newlines kept in an area and dropped in a field" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var abuf: [64]u8 = undefined;
    var alen: usize = 0;
    const area: Editor = .{ .buffer = &abuf, .len = &alen };
    try start(&ctx, area);
    var in = base(.pc);
    in.paste = "one\ttwo\r\nthree\x00\xff";
    try testing.expect(try frame(&ctx, in, area));
    try testing.expectEqualStrings("onetwo\nthree", abuf[0..alen]);

    var fbuf: [8]u8 = undefined;
    var flen: usize = 0;
    const field: Editor = .{ .buffer = &fbuf, .len = &flen, .kind = .field };
    try start(&ctx, field);
    _ = try frame(&ctx, in, field);
    // Dropped newline, and cut to the eight bytes the buffer has.
    try testing.expectEqualStrings("onetwoth", fbuf[0..flen]);

    // A paste reaches only the editor being edited.
    alen = 0;
    _ = try frame(&ctx, in, area);
    try testing.expectEqual(@as(usize, 0), alen);
}

test "copy and cut leave the selection in copied, and select all takes everything" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [64]u8 = undefined;
    var len = fill(&buf, "copy this");
    const e: Editor = .{ .buffer = &buf, .len = &len, .kind = .field };
    try start(&ctx, e);
    try testing.expectEqual(@as(?[]const u8, null), ctx.copied());
    try press(&ctx, e, .left, .{ .shift = true, .ctrl = true });
    try testing.expectEqual(@as(?[]const u8, null), ctx.copied());
    try press(&ctx, e, .end, .{});
    try press(&ctx, e, .left, .{ .shift = true, .ctrl = true });
    try press(&ctx, e, .c, .{ .ctrl = true });
    try testing.expectEqualStrings("this", ctx.copied().?);
    try testing.expectEqualStrings("copy this", buf[0..len]);
    // Gone the next frame: the host had its chance.
    try press(&ctx, e, .right, .{});
    try testing.expectEqual(@as(?[]const u8, null), ctx.copied());

    // On macOS the command key is Cmd; Ctrl there is not a command.
    _ = try frame(&ctx, keys(&.{.a}, .{ .ctrl = true }, .mac), e);
    try testing.expectEqual([2]u32{ 9, 9 }, selection(&ctx, e));
    _ = try frame(&ctx, keys(&.{.a}, .{ .super = true }, .mac), e);
    try testing.expectEqual([2]u32{ 0, 9 }, selection(&ctx, e));
    _ = try frame(&ctx, keys(&.{.x}, .{ .super = true }, .mac), e);
    try testing.expectEqualStrings("copy this", ctx.copied().?);
    try testing.expectEqual(@as(usize, 0), len);
}

test "undo takes back a typed run as one, redo returns it, and leaving forgets the history" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [64]u8 = undefined;
    var len: usize = 0;
    const e: Editor = .{ .buffer = &buf, .len = &len, .kind = .field };
    try start(&ctx, e);
    try typed(&ctx, e, "ab");
    try typed(&ctx, e, "cd");
    try press(&ctx, e, .left, .{});
    try typed(&ctx, e, "X");
    try testing.expectEqualStrings("abcXd", buf[0..len]);

    try press(&ctx, e, .z, .{ .ctrl = true });
    try testing.expectEqualStrings("abcd", buf[0..len]);
    try press(&ctx, e, .z, .{ .ctrl = true });
    try testing.expectEqualStrings("", buf[0..len]);
    try press(&ctx, e, .z, .{ .ctrl = true, .shift = true });
    try testing.expectEqualStrings("abcd", buf[0..len]);
    try testing.expectEqual(@as(u32, 4), caret(&ctx, e));

    // The focus leaves: the history goes with it, so undo after returning does nothing.
    ctx.setFocus(.none);
    _ = try frame(&ctx, base(.pc), e);
    try testing.expect(!ctx.history.canUndo());
    try start(&ctx, e);
    try press(&ctx, e, .z, .{ .ctrl = true });
    try testing.expectEqualStrings("abcd", buf[0..len]);

    // A buffer the caller rewrote under the history is not undone into.
    try typed(&ctx, e, "e");
    buf[4] = 'Q';
    try press(&ctx, e, .z, .{ .ctrl = true });
    try testing.expectEqualStrings("abcdQ", buf[0..len]);
    try testing.expect(!ctx.history.canUndo());
}

test "the history keeps its last sixty-four edits" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [256]u8 = undefined;
    var len: usize = 0;
    const e: Editor = .{ .buffer = &buf, .len = &len, .kind = .field };
    try start(&ctx, e);
    // Each typed letter after a caret move is an edit of its own.
    for (0..70) |_| {
        try typed(&ctx, e, "a");
        try press(&ctx, e, .end, .{});
    }
    for (0..80) |_| try press(&ctx, e, .z, .{ .ctrl = true });
    try testing.expectEqual(@as(usize, 6), len);
}

test "an oversized buffer is refused, and bad bytes in a buffer are repaired" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    const big = try testing.allocator.alloc(u8, edit.max_bytes + 1);
    defer testing.allocator.free(big);
    var big_len: usize = 0;
    const huge: Editor = .{ .buffer = big, .len = &big_len };
    try start(&ctx, huge);
    try testing.expect(!ctx.isEditing(area_id));
    try typed(&ctx, huge, "x");
    try testing.expectEqual(@as(usize, 0), big_len);

    var buf: [16]u8 = undefined;
    var len = fill(&buf, "ok\xff\xfe!");
    const e: Editor = .{ .buffer = &buf, .len = &len, .kind = .field };
    try start(&ctx, e);
    try testing.expectEqualStrings("ok!", buf[0..len]);
}

test "an area keeps its caret in view, scrolls by the wheel, and draws only what shows" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [256]u8 = undefined;
    var len = fill(&buf, "1\n2\n3\n4\n5\n6\n7\n8\n9");
    const e: Editor = .{ .buffer = &buf, .len = &len };
    try start(&ctx, e);
    // Four lines show; text is drawn for those alone.
    var texts: usize = 0;
    for (ctx.list.items()) |c| if (c == .text) {
        texts += 1;
    };
    try testing.expectEqual(@as(usize, 4), texts);

    try press(&ctx, e, .end, .{ .ctrl = true });
    try testing.expectEqual(@as(f32, 40), ctx.states.peek(area_id).?.scroll);
    // Enter makes a line, and the caret goes with it.
    try press(&ctx, e, .enter, .{});
    try testing.expectEqualStrings("1\n2\n3\n4\n5\n6\n7\n8\n9\n", buf[0..len]);
    try testing.expectEqual(@as(f32, 48), ctx.states.peek(area_id).?.scroll);

    var wheel = Input.at(.init(10, 10), .up);
    wheel.wheel = .init(0, 2);
    _ = try frame(&ctx, .at(.init(10, 10), .up), e);
    _ = try frame(&ctx, wheel, e);
    try testing.expectEqual(@as(f32, 32), ctx.states.peek(area_id).?.scroll);
}

test "through a shorter line the caret keeps its column, and lands on it again after" {
    var ctx: Context = .init(testing.allocator, testStyle());
    defer ctx.deinit();
    var buf: [64]u8 = undefined;
    var len = fill(&buf, "abcdef\nab\nabcdef");
    const e: Editor = .{ .buffer = &buf, .len = &len };
    try start(&ctx, e);
    for (0..5) |_| try press(&ctx, e, .right, .{});
    try press(&ctx, e, .down, .{});
    // "ab" is two cells: its end.
    try testing.expectEqual(@as(u32, 9), caret(&ctx, e));
    try press(&ctx, e, .down, .{});
    // The fifth column again, not the second.
    try testing.expectEqual(@as(u32, 15), caret(&ctx, e));
    // A horizontal move takes a new column, the fourth, and it is kept through "ab" again.
    try press(&ctx, e, .left, .{});
    try press(&ctx, e, .up, .{});
    try testing.expectEqual(@as(u32, 9), caret(&ctx, e));
    try press(&ctx, e, .up, .{});
    try testing.expectEqual(@as(u32, 4), caret(&ctx, e));
}
