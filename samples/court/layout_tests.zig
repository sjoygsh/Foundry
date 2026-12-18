//! M44: the court's screens are `foundry:ui_layout` records in its package, resolved by a real
//! registry and run by the court's own `hud.describe`, and `compact` rearranges the options with
//! no code (`game-ui.md` §9, §12). Against the compiled packages, with no window or device.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const platform = @import("platform");
const ui = @import("ui");
const app = @import("app");
const options = @import("court_test_options");
const menus_mod = @import("menus.zig");
const hud = @import("hud.zig");
const text_mod = @import("text.zig");
const Worded = @import("menu_driver.zig").Worded;
const rebinding = @import("rebinding.zig");
const t = std.testing;

/// The base packages, and `compact` over them when asked, in one store.
const Loaded = struct {
    os: *platform.os.Os,
    diags: data.Diagnostics,
    schemas: data.Registry,
    store: data.Store,
    bytes: [3]?[]u8 = .{ null, null, null },

    fn init(gpa: std.mem.Allocator, compact: bool) !*Loaded {
        const self = try gpa.create(Loaded);
        errdefer gpa.destroy(self);
        self.* = .{ .os = try platform.os.Os.init(gpa, .{}), .diags = .init(gpa, .default), .schemas = .init(gpa, .default), .store = .init(gpa, .default) };
        errdefer self.deinit(gpa);
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.ui_layout.registerAll(gpa, &self.schemas);
        const packages = [_]struct { path: []const u8, name: []const u8 }{
            .{ .path = options.core_package, .name = "foundry:core" },
            .{ .path = options.package, .name = "court:content" },
            .{ .path = options.compact_package, .name = "compact:content" },
        };
        for (packages[0..if (compact) 3 else 2], 0..) |p, i| {
            self.bytes[i] = try self.os.readFile(gpa, p.path, 16 * 1024 * 1024);
            _ = try self.store.add(gpa, p.name, self.bytes[i].?, &self.schemas, &self.diags);
        }
        return self;
    }

    fn deinit(self: *Loaded, gpa: std.mem.Allocator) void {
        self.store.deinit(gpa);
        for (self.bytes) |b| if (b) |bytes| gpa.free(bytes);
        self.schemas.deinit(gpa);
        self.diags.deinit(gpa);
        self.os.deinit();
        gpa.destroy(self);
    }
};

test "court: every menu screen's layout resolves, and names every row the court picks by" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const l = try Loaded.init(gpa, false);
    defer l.deinit(gpa);
    for (std.enums.values(menus_mod.Screen)) |s| {
        const name = s.layout() orelse continue;
        var resolved = (try app.resolveUiLayout(gpa, &l.store, null, .fromString(name), &l.diags)).?;
        defer resolved.deinit();
        const layout = &resolved.layout;
        // The court's contract with a layout: each command row by its name, a button.
        for (menus_mod.items(s)) |item| {
            const at = layout.find(@tagName(item)) orelse {
                std.debug.print("{s} has no row '{s}'\n", .{ name, @tagName(item) });
                return error.TestUnexpectedResult;
            };
            try t.expectEqual(ui.LayoutKind.button, layout.nodes[at].kind);
        }
        try t.expect(layout.focus != null);
        try t.expectEqual(ui.Id.ofContent(.fromString(name)), layout.seed);
    }
    try t.expectEqual(@as(usize, 0), l.diags.count());
}

test "court: the options layout's sliders carry the options' own bounds and steps" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const l = try Loaded.init(gpa, false);
    defer l.deinit(gpa);
    var resolved = (try app.resolveUiLayout(gpa, &l.store, null, .fromString("court:layouts.options"), &l.diags)).?;
    defer resolved.deinit();
    const layout = &resolved.layout;
    const O = menus_mod.Options;
    for ([_][]const u8{ "volume", "music", "effects" }) |name| {
        const n = layout.nodes[layout.find(name).?];
        try t.expectEqual(ui.LayoutKind.slider, n.kind);
        try t.expectEqual(O.volume_min, n.min);
        try t.expectEqual(O.volume_max, n.max);
        try t.expectEqual(O.volume_step, n.step);
    }
    const s = layout.nodes[layout.find("sensitivity").?];
    try t.expectEqual(O.sensitivity_min, s.min);
    try t.expectEqual(O.sensitivity_max, s.max);
    try t.expectEqual(O.sensitivity_step, s.step);
    // Since M46 a word is a key, resolved into a literal; with no tables, its key as missing.
    try t.expectEqualStrings("\u{27e6}#options.sensitivity_tip\u{27e7}", s.tooltip.literal);
    const output = layout.nodes[layout.find("output").?];
    try t.expectEqual(ui.LayoutKind.dropdown, output.kind);
    try t.expectEqualStrings("\u{27e6}#options.output_tip\u{27e7}", output.tooltip.literal);
    try t.expectEqual(ui.LayoutKind.checkbox, layout.nodes[layout.find("invert").?].kind);
    try t.expectEqualStrings("volume", layout.nodes[layout.focus.?].name);
    try t.expectEqual(ui.popup.Enter.fade, layout.enter);
}

fn testStyle() ui.Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .line_height = 34,
        .padding = .init(14, 8),
        .spacing = 6,
        .text = .white,
        .text_dim = .white,
        .surface = .black,
        .control = .black,
        .control_hot = .black,
        .control_active = .black,
        .accent = .white,
    };
}

/// The options screen as the court describes it over `l`'s layout: what it reported, and its
/// focus stops in order, by node name.
/// `names` holds the stops, which outlive the layout resolved here.
fn runOptions(gpa: std.mem.Allocator, names: std.mem.Allocator, l: *Loaded, stops: *[16][]const u8) !struct { report: ui.ScreenReport, count: usize } {
    var w: Worded = undefined;
    try w.init(gpa, &l.store, "en");
    defer w.deinit(gpa);
    var resolved = (try app.resolveUiLayout(gpa, &l.store, &w.strings, .fromString("court:layouts.options"), &l.diags)).?;
    defer resolved.deinit();
    var menus: menus_mod.Menus = .{ .options_open = true, .seen = .paused };
    var choices: menus_mod.Options = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var ctx: ui.Context = .init(gpa, testStyle());
    defer ctx.deinit();
    ctx.begin(.{ .frame = 1 }, .init(0, 0, 1280, 720));
    const result = try hud.describe(&ctx, .{
        .phase = .paused,
        .menus = &menus,
        .text = &w.words.text,
        .controls_text = &w.words.controls,
        .layout = &resolved.layout,
        .size = .init(1280, 720),
        .outputs = &.{"System default"},
        .strings = &w.strings,
        .languages = &.{ "System", "English", "Polski" },
    }, &choices, arena.allocator(), null);
    var n: usize = 0;
    for (ctx.focusables.items) |f| {
        for (resolved.layout.nodes) |node| if (resolved.layout.seed.child(node.name) == f.id) {
            if (n < stops.len) stops[n] = try names.dupe(u8, node.name);
            n += 1;
        };
    }
    ctx.end();
    return .{ .report = result.report, .count = n };
}

test "court: compact puts the options in two columns with no code, and every binding still lands" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const wanted = [_][]const u8{ "volume", "music", "effects", "output", "language", "sensitivity", "invert", "controls", "back" };

    const base = try Loaded.init(gpa, false);
    defer base.deinit(gpa);
    var names: std.heap.ArenaAllocator = .init(gpa);
    defer names.deinit();
    var stops: [16][]const u8 = undefined;
    const plain = try runOptions(gpa, names.allocator(), base, &stops);
    try t.expectEqual(ui.ScreenReport{}, plain.report);
    try t.expectEqual(wanted.len, plain.count);
    for (wanted, stops[0..wanted.len]) |w, s| try t.expectEqualStrings(w, s);

    const modded = try Loaded.init(gpa, true);
    defer modded.deinit(gpa);
    // `compact`'s record wins, by the later package (I3): its two columns are there.
    var resolved = (try app.resolveUiLayout(gpa, &modded.store, null, .fromString("court:layouts.options"), &modded.diags)).?;
    defer resolved.deinit();
    try t.expect(resolved.layout.find("left") != null and resolved.layout.find("right") != null);
    const left = resolved.layout.find("left").?;
    try t.expectEqual(left, resolved.layout.nodes[resolved.layout.find("volume_row").?].parent.?);

    const two = try runOptions(gpa, names.allocator(), modded, &stops);
    // Nothing missing, nothing unused: every word and value the court binds lands.
    try t.expectEqual(ui.ScreenReport{}, two.report);
    // The focus order is its description order: the audio column, then the look's.
    try t.expectEqual(wanted.len, two.count);
    for (wanted, stops[0..wanted.len]) |w, s| try t.expectEqualStrings(w, s);
    try t.expectEqual(@as(usize, 0), modded.diags.count());
}

test "court: the controls layout repeats a row per rebindable action" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const l = try Loaded.init(gpa, false);
    defer l.deinit(gpa);
    var resolved = (try app.resolveUiLayout(gpa, &l.store, null, .fromString("court:layouts.controls"), &l.diags)).?;
    defer resolved.deinit();
    const layout = &resolved.layout;
    const rows = layout.find("rows").?;
    try t.expectEqual(ui.LayoutKind.repeat, layout.nodes[rows].kind);
    try t.expectEqual(@as(u16, 1), layout.nodes[rows].child_count);
    try t.expectEqual(layout.find("key").?, layout.focus.?);
    try t.expectEqual(@as(usize, 11), rebinding.rows.len);
}
