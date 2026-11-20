//! M44 Step 7: the court's options screen is a `foundry:ui_layout` in its package, and a real
//! registry resolves it into the node array the screen runner will lay out (`game-ui.md` §9).
//! Against the compiled packages, with no window or device.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const platform = @import("platform");
const ui = @import("ui");
const app = @import("app");
const options = @import("court_test_options");
const t = std.testing;

test "court: the options layout resolves into the expected node array" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const os = try platform.os.Os.init(gpa, .{});
    defer os.deinit();
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    var schemas: data.Registry = .init(gpa, .default);
    defer schemas.deinit(gpa);
    try asset.schemas.registerAll(gpa, &schemas);
    try asset.ui_layout.registerAll(gpa, &schemas);
    var store: data.Store = .init(gpa, .default);
    defer store.deinit(gpa);
    const core_bytes = try os.readFile(gpa, options.core_package, 16 * 1024 * 1024);
    defer gpa.free(core_bytes);
    const court_bytes = try os.readFile(gpa, options.package, 16 * 1024 * 1024);
    defer gpa.free(court_bytes);
    _ = try store.add(gpa, "foundry:core", core_bytes, &schemas, &diags);
    _ = try store.add(gpa, "court:content", court_bytes, &schemas, &diags);

    var resolved = (try app.resolveUiLayout(gpa, &store, .fromString("court:layouts.options"), &diags)) orelse {
        for (diags.items.items) |d| std.debug.print("{s}\n", .{d.message});
        return error.TestUnexpectedResult;
    };
    defer resolved.deinit();
    const layout = &resolved.layout;

    const Expect = struct { name: []const u8, kind: ui.LayoutKind, parent: ?[]const u8, text: ?[]const u8 = null };
    const expected = [_]Expect{
        .{ .name = "screen", .kind = .overlay, .parent = null },
        .{ .name = "panel", .kind = .stack, .parent = "screen" },
        .{ .name = "heading", .kind = .label, .parent = "panel", .text = "options" },
        .{ .name = "audio", .kind = .label, .parent = "panel", .text = "audio" },
        .{ .name = "volume", .kind = .slider, .parent = "panel", .text = "master_volume" },
        .{ .name = "music", .kind = .slider, .parent = "panel", .text = "music_volume" },
        .{ .name = "effects", .kind = .slider, .parent = "panel", .text = "effects_volume" },
        .{ .name = "output", .kind = .dropdown, .parent = "panel", .text = "output" },
        .{ .name = "look", .kind = .label, .parent = "panel", .text = "controls_section" },
        .{ .name = "sensitivity", .kind = .slider, .parent = "panel", .text = "look_sensitivity" },
        .{ .name = "invert", .kind = .checkbox, .parent = "panel", .text = "invert_look" },
        .{ .name = "controls", .kind = .button, .parent = "panel", .text = "controls_screen" },
        .{ .name = "note", .kind = .paragraph, .parent = "panel", .text = "applies_at_once" },
        .{ .name = "back", .kind = .button, .parent = "panel", .text = "back" },
        .{ .name = "hints", .kind = .label, .parent = "screen", .text = "options_hints" },
    };
    try t.expectEqual(expected.len, layout.nodes.len);
    for (expected, layout.nodes) |e, n| {
        try t.expectEqualStrings(e.name, n.name);
        try t.expectEqual(e.kind, n.kind);
        if (e.parent) |p| try t.expectEqualStrings(p, layout.nodes[n.parent.?].name) else try t.expectEqual(@as(?ui.tree.Index, null), n.parent);
        if (e.text) |words| try t.expectEqualStrings(words, n.text.binding);
    }

    try t.expectEqual(layout.find("screen").?, layout.root);
    try t.expectEqual(layout.find("volume").?, layout.focus.?);
    try t.expectEqual(ui.popup.Enter.fade, layout.enter);

    const screen = layout.nodes[layout.root];
    try t.expectEqual(ui.LayoutSize{ .fill = 1 }, screen.width);
    try t.expectEqual(ui.LayoutSize{ .fill = 1 }, screen.height);
    try t.expectEqual(@as(u16, 2), screen.child_count);

    const panel = layout.nodes[layout.find("panel").?];
    try t.expectEqual(ui.tree.Anchor.center, panel.anchor.?);
    try t.expectEqual(ui.LayoutSize{ .points = 520 }, panel.width);
    try t.expectEqual(@as(?f32, 5), panel.gap);
    try t.expectEqual(ui.tree.Align.stretch, panel.@"align");
    try t.expectEqual(@as(u16, 12), panel.child_count);

    for ([_][]const u8{ "volume", "music", "effects" }) |volume| {
        const slider = layout.nodes[layout.find(volume).?];
        try t.expectEqual(@as(f32, 0), slider.min);
        try t.expectEqual(@as(f32, 1), slider.max);
        try t.expectEqual(@as(f32, 0.05), slider.step);
    }
    const sensitivity = layout.nodes[layout.find("sensitivity").?];
    try t.expectEqual(@as(f32, 0.2), sensitivity.min);
    try t.expectEqual(@as(f32, 3), sensitivity.max);
    try t.expectEqual(@as(f32, 0.1), sensitivity.step);
    try t.expectEqual(@as(f32, 2), layout.nodes[layout.find("heading").?].scale);
    try t.expectEqual(ui.LayoutSize{ .points = 160 }, layout.nodes[layout.find("back").?].width);

    const hints = layout.nodes[layout.find("hints").?];
    try t.expectEqual(ui.tree.Anchor.bottom, hints.anchor.?);
    try t.expectEqual(@as(f32, -40), hints.offset.y);
    try t.expectEqual(@as(usize, 0), diags.count());
}
