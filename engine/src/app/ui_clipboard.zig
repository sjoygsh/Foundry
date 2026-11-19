//! The system clipboard for the UI's editors (`game-ui.md` §8).
//!
//! The kernel reads no device, so the clipboard crosses the seam as data both ways, and this is
//! where it does: on the frame the paste chord is pressed the host reads the clipboard into
//! `ui.Input.paste`, and after `end` it writes whatever a copy or cut left in
//! `ui.Context.copied`. A host that never calls these has editors that copy and paste nothing,
//! and otherwise behave the same.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const ui = @import("ui");

const log = core.log.scoped(.app);

/// The clipboard's text for this frame's `ui.Input.paste`: read into `buf` when `snapshot` holds
/// the paste chord's press, and empty otherwise. `buf` should hold `platform.max_clipboard_bytes`.
pub fn uiPaste(plat: anytype, snapshot: *const platform.InputSnapshot, shortcuts: ui.Shortcuts, buf: []u8) []const u8 {
    if (!shortcuts.pastePressed(snapshot)) return buf[0..0];
    return plat.getClipboard(buf);
}

/// Put what this frame's copy or cut left on the clipboard. Called after `ui.Context.end`. A
/// clipboard that refuses is one warning; the text stays in the editor either way.
pub fn uiCopy(plat: anytype, ctx: *const ui.Context) void {
    const text = ctx.copied() orelse return;
    plat.setClipboard(text) catch |err| log.warn("copying {d} bytes to the clipboard failed: {s}", .{ text.len, @errorName(err) });
}

const testing = std.testing;

test "a copy reaches the clipboard, and the clipboard reaches a paste only on its chord" {
    const plat = try platform.null_backend.Platform.init(testing.allocator, .{});
    defer plat.deinit();
    var ctx: ui.Context = .init(testing.allocator, .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 12,
        .padding = .init(0, 0),
        .spacing = 0,
        .text = .white,
        .text_dim = .white,
        .surface = .black,
        .control = .black,
        .control_hot = .black,
        .control_active = .black,
        .accent = .white,
    });
    defer ctx.deinit();

    ctx.begin(.{}, .init(0, 0, 100, 100));
    try ctx.setCopied("words");
    ctx.end();
    uiCopy(plat, &ctx);
    var buf: [platform.max_clipboard_bytes]u8 = undefined;

    var snapshot: platform.InputSnapshot = .{};
    try testing.expectEqualStrings("", uiPaste(plat, &snapshot, .pc, &buf));
    platform.key.setKey(&snapshot.keys_pressed, .v, true);
    try testing.expectEqualStrings("", uiPaste(plat, &snapshot, .pc, &buf));
    snapshot.modifiers.ctrl = true;
    try testing.expectEqualStrings("words", uiPaste(plat, &snapshot, .pc, &buf));
    // Ctrl is not the command key on macOS; Cmd is.
    try testing.expectEqualStrings("", uiPaste(plat, &snapshot, .mac, &buf));
    snapshot.modifiers = .{ .super = true };
    try testing.expectEqualStrings("words", uiPaste(plat, &snapshot, .mac, &buf));

    // A frame with nothing copied leaves the clipboard alone.
    ctx.begin(.{}, .init(0, 0, 100, 100));
    ctx.end();
    uiCopy(plat, &ctx);
    try testing.expectEqualStrings("words", uiPaste(plat, &snapshot, .mac, &buf));
}
