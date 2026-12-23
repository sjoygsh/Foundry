//! What the string and panel calls answer, and what they refuse (`docs/design/public-api-v10.md`
//! §10). Scalable text needs a renderer: `engine/tests/abi_words.zig` draws it, and runs a mod's
//! layout in two languages from C.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const locale = @import("locale");
const platform = @import("platform");
const scene = @import("scene");
const ui = @import("ui");

const api = @import("api.zig");
const frame_types = @import("frame_types.zig");
const host_mod = @import("host.zig");
const policy = @import("policy.zig");
const test_engine = @import("test_engine.zig");
const types = @import("types.zig");
const ui_types = @import("ui_types.zig");
const w = @import("words_types.zig");

const t = std.testing;
const Mod = types.Mod;
const R = types.Result;
const Str = types.Str;
const Host = host_mod.HostOf(test_engine.TestEngine);
const v10 = api.TableOf(Host).v10;
const every = w.every_item;

const style: ui.Style = .{
    .font = .{ .cell = .init(8, 8) },
    .line_height = 14,
    .padding = .init(4, 4),
    .spacing = 2,
    .text = .white,
    .text_dim = .white,
    .surface = .black,
    .control = .white,
    .control_hot = .white,
    .control_active = .white,
    .accent = .white,
};

const content =
    \\foundry:locale t:locale.en { tag "en" name "English" decimal "." group "," plural [ { category "one" rule "i = 1 and v = 0" } ] }
    \\foundry:locale t:locale.de { tag "de" name "Deutsch" decimal "," group "." plural [ { category "one" rule "i = 1 and v = 0" } ] }
    \\foundry:string_table t:strings.en { domain t:words locale "en" base true messages [
    \\    { key "ok" text "Okay" } { key "only" text "English only" } { key "size" text "{n, number} of {who}" }
    \\    { key "lamps" text "{n, plural, one {# lamp} other {# lamps}}" } ] }
    \\foundry:string_table t:strings.de { domain t:words locale "de" messages [
    \\    { key "ok" text "In Ordnung" } { key "size" text "{n, number} von {who}" } ] }
    \\foundry:ui_layout t:panel { strings t:words root "panel" nodes [
    \\    { name "panel" kind "stack" anchor "top_left" width 300 align "stretch" }
    \\    { name "ok" parent "panel" kind "button" text "#ok" }
    \\    { name "volume" parent "panel" kind "slider" text "@volume" min 0 max 1 step 0.25 }
    \\    { name "loud" parent "panel" kind "checkbox" text "loud" }
    \\    { name "mode" parent "panel" kind "stepper" }
    \\    { name "who" parent "panel" kind "text_field" }
    \\    { name "bar" parent "panel" kind "progress" }
    \\    { name "rows" parent "panel" kind "repeat" axis "vertical" }
    \\    { name "row" parent "rows" kind "button" text "@row" }
    \\ ] }
    \\foundry:ui_layout t:broken { root "gone" nodes [ { name "panel" kind "stack" } ] }
    \\
;

const Fixture = struct {
    engine: test_engine.TestEngine,
    context: ui.Context,
    host: Host,
    a: Mod = .none,
    b: Mod = .none,
    frame: u64 = 0,

    fn init() !*Fixture {
        const f = try t.allocator.create(Fixture);
        f.* = .{ .engine = try .init(t.allocator), .context = .init(t.allocator, style), .host = .{} };
        f.engine.settle();
        try asset.ui_layout.registerAll(t.allocator, &f.engine.schemas);
        try locale.schemas.registerAll(t.allocator, &f.engine.schemas);
        _ = try f.engine.loadPackage("t:content", content);
        try f.engine.loadStrings();
        f.host = .{ .engine = &f.engine, .ui_context = &f.context, .ui_input = .{}, .calls_frames = true, .policy = .{ .of = &only } };
        f.host.bind();
        f.a = try f.host.issueMod(.fromString("a:mod"), "a:mod");
        f.b = try f.host.issueMod(.fromString("b:mod"), "b:mod");
        return f;
    }

    /// The language is `a:mod`'s alone.
    fn only(_: ?*anyopaque, id: core.ContentId) policy.Policy {
        return if (id.eql(.fromString("a:mod"))) .{ .grants = .initOne(.language) } else .{};
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.context.deinit();
        f.engine.deinit();
        t.allocator.destroy(f);
    }

    fn begin(f: *Fixture, nav: ui.Nav) void {
        f.beginWith(.{ .nav = nav });
    }

    fn beginWith(f: *Fixture, input: ui.Input) void {
        var given = input;
        f.frame += 1;
        given.frame = f.frame;
        f.context.begin(given, .init(0, 0, 640, 360));
    }

    fn open(f: *Fixture, who: Mod, layout: []const u8) !w.Screen {
        const scope = f.host.enterCaller(who);
        defer scope.restore();
        var screen: w.Screen = .none;
        try t.expectEqual(R.ok, v10.ui_screen_open(who, .fromString(layout), &screen));
        return screen;
    }
};

const lamp_modes = [_]Str{ .from("off"), .from("dim"), .from("bright") };

/// Everything the panel shows, given afresh each frame as a mod gives it.
const Shown = struct {
    volume: f32 = 0.5,
    loud: bool = false,
    mode: u32 = 1,
    who: []const u8 = "Ada",

    fn give(self: Shown, screen: w.Screen) !void {
        try t.expectEqual(R.ok, v10.ui_screen_text(screen, .from("volume"), every, .from("Volume")));
        try t.expectEqual(R.ok, v10.ui_screen_value(screen, .from("volume"), every, self.volume));
        try t.expectEqual(R.ok, v10.ui_screen_checked(screen, .from("loud"), every, types.boolOut(self.loud)));
        try t.expectEqual(R.ok, v10.ui_screen_choice(screen, .from("mode"), every, &lamp_modes, 3, self.mode));
        try t.expectEqual(R.ok, v10.ui_screen_field(screen, .from("who"), every, .from(self.who), 8));
        try t.expectEqual(R.ok, v10.ui_screen_value(screen, .from("bar"), every, 0.25));
        try t.expectEqual(R.ok, v10.ui_screen_count(screen, .from("rows"), 3));
        try t.expectEqual(R.ok, v10.ui_screen_text(screen, .from("row"), every, .from("a row")));
        try t.expectEqual(R.ok, v10.ui_screen_text(screen, .from("row"), 1, .from("the middle row")));
    }

    /// A frame with the focus on `node` and `input`: what it did is asked after.
    fn run(self: Shown, f: *Fixture, screen: w.Screen, node: []const u8, input: ui.Input) !void {
        f.beginWith(input);
        try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
        try self.give(screen);
        try t.expectEqual(R.ok, v10.ui_screen_focus(screen, .from(node)));
        try t.expectEqual(R.ok, v10.ui_screen_run(screen));
        f.context.end();
    }
};

fn changed(screen: w.Screen, node: []const u8) !w.Change {
    var out: w.Change = .{};
    try t.expectEqual(R.ok, v10.ui_screen_changed(screen, .from(node), &out));
    return out;
}

fn clicked(screen: w.Screen, node: []const u8) !bool {
    var out: types.Bool = 9;
    try t.expectEqual(R.ok, v10.ui_screen_clicked(screen, .from(node), &out));
    return out == 1;
}

test "a screen shows what it is given and says what the player did to it, node by node" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:panel");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const shown: Shown = .{};

    // Nothing pressed, nothing answered, and nothing the layout wanted was missing.
    try shown.run(f, screen, "ok", .{});
    var rows: u32 = 0;
    for (f.context.list.items()) |c| {
        const words = if (c == .text) f.context.list.textOf(c.text.text) else continue;
        if (!std.mem.endsWith(u8, words, " row")) continue;
        try t.expectEqualStrings(if (rows == 1) "the middle row" else "a row", words);
        rows += 1;
    }
    try t.expectEqual(@as(u32, 3), rows);
    var report: w.ScreenReport = .{};
    try t.expectEqual(R.ok, v10.ui_screen_report(screen, &report));
    try t.expectEqual([3]u32{ 0, 0, 0 }, .{ report.missing, report.unused, report.overflowing });
    for ([_][]const u8{ "ok", "volume", "row", "no such node" }) |node| try t.expect(!try clicked(screen, node));
    try t.expectEqual(w.Change{}, try changed(screen, "volume"));
    var item: u32 = 9;
    try t.expectEqual(R.not_found, v10.ui_screen_item(screen, .from("ok"), &item));

    try shown.run(f, screen, "ok", .{ .nav = .{ .accept = true } });
    try t.expect(try clicked(screen, "ok"));
    try t.expect(!try clicked(screen, "row"));
    try t.expectEqual(R.not_found, v10.ui_screen_item(screen, .from("ok"), &item));

    try shown.run(f, screen, "volume", .{ .nav = .{ .right = true } });
    try t.expectEqual(w.Change{ .changed = 1, .value = 0.75 }, try changed(screen, "volume"));
    try t.expectEqual(w.Change{}, try changed(screen, "loud"));
    // It was not kept, so the next frame starts from the old value.
    try shown.run(f, screen, "volume", .{ .nav = .{ .right = true } });
    try t.expectEqual(@as(f32, 0.75), (try changed(screen, "volume")).value);

    try shown.run(f, screen, "loud", .{ .nav = .{ .accept = true } });
    try t.expectEqual(w.Change{ .changed = 1, .checked = 1 }, try changed(screen, "loud"));
    try shown.run(f, screen, "mode", .{ .nav = .{ .right = true } });
    try t.expectEqual(w.Change{ .changed = 1, .choice = 2 }, try changed(screen, "mode"));

    // The focus goes to a repeat's first item, and moves on from there.
    try shown.run(f, screen, "row", .{ .nav = .{ .accept = true } });
    try t.expect(try clicked(screen, "row"));
    try t.expectEqual(R.ok, v10.ui_screen_item(screen, .from("row"), &item));
    try t.expectEqual(@as(u32, 0), item);
    try shown.run(f, screen, "row", .{ .nav = .{ .next = true } });
    f.begin(.{ .accept = true });
    try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
    try shown.give(screen);
    try t.expectEqual(R.ok, v10.ui_screen_run(screen));
    // Answers can be asked for in the frame as well as after it.
    try t.expectEqual(R.ok, v10.ui_screen_item(screen, .from("row"), &item));
    try t.expectEqual(@as(u32, 1), item);
    f.context.end();
}

test "a field's words come back by copy, whole or not at all" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:panel");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const shown: Shown = .{};
    try shown.run(f, screen, "who", .{ .nav = .{ .accept = true } });
    try shown.run(f, screen, "who", .{ .text = &.{platform.event.TextInput.fromSlice("!").?} });
    try t.expectEqual(w.Change{ .changed = 1 }, try changed(screen, "who"));

    var buffer: [8]u8 = @splat('x');
    var length: u64 = 0;
    try t.expectEqual(R.limit, v10.ui_screen_field_text(screen, .from("who"), every, null, 0, &length));
    try t.expectEqual(@as(u64, 4), length);
    try t.expectEqual(R.limit, v10.ui_screen_field_text(screen, .from("who"), every, &buffer, 3, &length));
    try t.expectEqualStrings("xxxx", buffer[0..4]);
    try t.expectEqual(R.ok, v10.ui_screen_field_text(screen, .from("who"), every, &buffer, 4, &length));
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, buffer[0..4], "!"));
    try t.expectEqual(@as(u8, 'x'), buffer[4]);
    // Not a field, and not a node.
    try t.expectEqual(R.not_found, v10.ui_screen_field_text(screen, .from("loud"), every, &buffer, 8, &length));
    try t.expectEqual(R.not_found, v10.ui_screen_field_text(screen, .from("gone"), every, &buffer, 8, &length));
    try t.expectEqual(R.invalid_argument, v10.ui_screen_field_text(screen, .from("who"), every, null, 8, &length));
}

test "a screen is begun once a frame, given things before it runs and asked things after" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:panel");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var yes: types.Bool = 0;
    const node: Str = .from("ok");

    // With no frame open.
    try t.expectEqual(R.refused, v10.ui_screen_begin(screen));
    f.begin(.{});
    try t.expectEqual(R.refused, v10.ui_screen_run(screen));
    try t.expectEqual(R.refused, v10.ui_screen_value(screen, node, every, 1));
    try t.expectEqual(R.refused, v10.ui_screen_clicked(screen, node, &yes));
    try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
    try t.expectEqual(R.refused, v10.ui_screen_begin(screen));
    try t.expectEqual(R.refused, v10.ui_screen_clicked(screen, node, &yes));
    try t.expectEqual(R.ok, v10.ui_screen_run(screen));
    try t.expectEqual(R.ok, v10.ui_screen_clicked(screen, node, &yes));
    try t.expectEqual(R.refused, v10.ui_screen_run(screen));
    try t.expectEqual(R.refused, v10.ui_screen_begin(screen));
    try t.expectEqual(R.refused, v10.ui_screen_visible(screen, node, 1));
    f.context.end();
    try t.expectEqual(R.ok, v10.ui_screen_clicked(screen, node, &yes));
    try t.expectEqual(R.refused, v10.ui_screen_begin(screen));
    // Last frame's answers, and last frame's beginning, are not this one's.
    f.begin(.{});
    try t.expectEqual(R.refused, v10.ui_screen_clicked(screen, node, &yes));
    try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
    f.context.end();
    f.begin(.{});
    try t.expectEqual(R.refused, v10.ui_screen_run(screen));
    try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
    f.context.end();
    // Begun, and the frame over.
    try t.expectEqual(R.refused, v10.ui_screen_run(screen));
}

test "a screen refuses what it cannot show, and counts what its layout does not have" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:panel");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const node: Str = .from("volume");
    const bad: Str = .from("\xff");
    f.begin(.{});
    defer f.context.end();
    try t.expectEqual(R.ok, v10.ui_screen_begin(screen));

    for ([_]Str{ .empty, bad }) |name| {
        try t.expectEqual(R.invalid_argument, v10.ui_screen_text(screen, name, every, .from("a")));
        try t.expectEqual(R.invalid_argument, v10.ui_screen_visible(screen, name, 1));
        try t.expectEqual(R.invalid_argument, v10.ui_screen_focus(screen, name));
    }
    try t.expectEqual(R.invalid_argument, v10.ui_screen_text(screen, node, every, bad));
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32) }) |v| try t.expectEqual(R.invalid_argument, v10.ui_screen_value(screen, node, every, v));
    const mode: Str = .from("mode");
    try t.expectEqual(R.invalid_argument, v10.ui_screen_choice(screen, mode, every, null, 1, 0));
    try t.expectEqual(R.invalid_argument, v10.ui_screen_choice(screen, mode, every, &lamp_modes, 0, 0));
    try t.expectEqual(R.invalid_argument, v10.ui_screen_choice(screen, mode, every, &lamp_modes, 3, 3));
    try t.expectEqual(R.invalid_argument, v10.ui_screen_choice(screen, mode, every, &.{bad}, 1, 0));
    const many: [257]Str = @splat(.from("x"));
    try t.expectEqual(R.limit, v10.ui_screen_choice(screen, mode, every, &many, 257, 0));
    try t.expectEqual(R.ok, v10.ui_screen_choice(screen, mode, every, &many, 256, 255));
    const who: Str = .from("who");
    try t.expectEqual(R.invalid_argument, v10.ui_screen_field(screen, who, every, .from("four"), 3));
    try t.expectEqual(R.invalid_argument, v10.ui_screen_field(screen, who, every, bad, 8));
    try t.expectEqual(R.limit, v10.ui_screen_field(screen, who, every, .from("a"), (1 << 20) + 1));
    try t.expectEqual(R.limit, v10.ui_screen_count(screen, .from("rows"), 1025));
    try t.expectEqual(R.not_found, v10.ui_screen_focus(screen, .from("gone")));

    // A name another mod's layout may have left out, or made another kind.
    try t.expectEqual(R.ok, v10.ui_screen_value(screen, .from("gone"), every, 1));
    try t.expectEqual(R.ok, v10.ui_screen_checked(screen, node, every, 1));
    try t.expectEqual(R.ok, v10.ui_screen_enabled(screen, .from("gone"), 0));
    try t.expectEqual(R.ok, v10.ui_screen_run(screen));
    var report: w.ScreenReport = .{};
    try t.expectEqual(R.ok, v10.ui_screen_report(screen, &report));
    try t.expectEqual(@as(u32, 3), report.unused);
    // The slider's words and value, the checkbox, the field, the bar and the repeat's count.
    try t.expectEqual(@as(u32, 6), report.missing);
    report.size = 0;
    try t.expectEqual(R.invalid_argument, v10.ui_screen_report(screen, &report));
    var change: w.Change = .{ .size = 0 };
    try t.expectEqual(R.invalid_argument, v10.ui_screen_changed(screen, node, &change));
}

test "a frame's bindings have a bound, and the next frame has its own" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:panel");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    for (0..2) |_| {
        f.begin(.{});
        defer f.context.end();
        try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
        for (0..4096) |_| try t.expectEqual(R.ok, v10.ui_screen_visible(screen, .from("ok"), 0));
        try t.expectEqual(R.limit, v10.ui_screen_visible(screen, .from("ok"), 0));
        try t.expectEqual(R.ok, v10.ui_screen_run(screen));
    }
}

test "screens are their owner's, are limited, and are closed when it goes" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:panel");
    var out: w.Screen = .none;
    {
        const scope = f.host.enterCaller(f.b);
        defer scope.restore();
        try t.expectEqual(R.refused, v10.ui_screen_close(screen));
        try t.expectEqual(R.refused, v10.ui_screen_begin(screen));
        try t.expectEqual(R.refused, v10.ui_screen_open(f.a, .fromString("t:panel"), &out));
        try t.expectEqual(R.invalid_argument, v10.ui_screen_open(f.b, .none, &out));
        try t.expectEqual(R.not_found, v10.ui_screen_open(f.b, .fromString("t:gone"), &out));
        // There, and not a layout.
        try t.expectEqual(R.not_found, v10.ui_screen_open(f.b, .fromString("t:locale.en"), &out));
        try t.expectEqual(w.Screen.none, out);
    }
    for (1..8) |_| _ = try f.open(f.a, "t:panel");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(R.limit, v10.ui_screen_open(f.a, .fromString("t:panel"), &out));
    var limits: @import("policy_types.zig").ModLimits = .{};
    try t.expectEqual(R.ok, v10.mod_limits(f.a, &limits));
    try t.expectEqual([2]u64{ 8, 8 }, .{ limits.screens.limit, limits.screens.used });
    try t.expectEqual(R.ok, v10.ui_screen_close(screen));
    try t.expectEqual(R.invalid_handle, v10.ui_screen_close(screen));
    try t.expectEqual(R.ok, v10.ui_screen_open(f.a, .fromString("t:panel"), &out));
    // The slot it had, and not the handle.
    try t.expect(!out.eql(screen));
    try t.expectEqual(R.invalid_handle, v10.ui_screen_begin(screen));

    const kept = try f.open(f.b, "t:panel");
    f.host.refuseMod(f.a);
    try t.expectEqual(@as(u64, 0), f.host.used(f.a, .screens));
    try t.expectEqual(@as(u64, 1), f.host.used(f.b, .screens));
    try t.expect(f.host.screens.find(kept.bits) != null);
}

test "two screens on one layout are two sets of widgets, a mod's and the application's among them" {
    const f = try Fixture.init();
    defer f.deinit();
    const theirs = try f.open(f.a, "t:panel");
    const others = try f.open(f.b, "t:panel");
    var client: w.Screen = .none;
    try t.expectEqual(R.ok, v10.ui_screen_open(.none, .fromString("t:panel"), &client));
    f.begin(.{});
    for ([_]struct { Mod, w.Screen }{ .{ f.a, theirs }, .{ f.b, others } }) |each| {
        const scope = f.host.enterCaller(each[0]);
        defer scope.restore();
        try t.expectEqual(R.ok, v10.ui_screen_begin(each[1]));
        try (Shown{}).give(each[1]);
        try t.expectEqual(R.ok, v10.ui_screen_run(each[1]));
    }
    try t.expectEqual(R.ok, v10.ui_screen_begin(client));
    try t.expectEqual(R.ok, v10.ui_screen_run(client));
    try t.expectEqual(@as(u32, 0), f.context.duplicates);
    f.context.end();
}

test "a layout that cannot be used says so each frame, and one that comes good is shown" {
    const f = try Fixture.init();
    defer f.deinit();
    const screen = try f.open(f.a, "t:broken");
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    for (0..2) |_| {
        f.begin(.{});
        defer f.context.end();
        try t.expectEqual(R.not_found, v10.ui_screen_begin(screen));
        try t.expectEqual(R.refused, v10.ui_screen_run(screen));
    }
    _ = try f.engine.loadPackage("u:content", "foundry:ui_layout t:broken { root \"panel\" nodes [ { name \"panel\" kind \"stack\" } ] }");
    f.engine.reloadContent();
    f.begin(.{});
    defer f.context.end();
    try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
    try t.expectEqual(R.ok, v10.ui_screen_run(screen));
}

test "what a callback leaves begun or open is put right, and counts against it" {
    const f = try Fixture.init();
    defer f.deinit();
    const Messy = struct {
        screen: w.Screen,
        leave: enum { screen, popup, nothing } = .screen,
        calls: u32 = 0,
        wrong: u32 = 0,

        fn run(ctx: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.calls += 1;
            switch (self.leave) {
                .nothing => {},
                .screen => if (v10.ui_screen_begin(self.screen) != .ok) {
                    self.wrong += 1;
                },
                .popup => {
                    var open: types.Bool = 0;
                    if (v10.ui_popup_open(.{ .bits = 1 }) != .ok or
                        v10.ui_modal_begin(.{ .bits = 1 }, .{ .x = 50, .y = 50 }, &open) != .ok or open != 1) self.wrong += 1;
                },
            }
        }
    };
    var messy: Messy = .{ .screen = try f.open(f.a, "t:panel") };
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try t.expectEqual(R.ok, v10.frame_callback_register(f.a, &.{ .ctx = &messy, .run = Messy.run }));
    }
    for ([_]@TypeOf(messy.leave){ .screen, .popup, .nothing, .popup, .screen, .screen, .screen }) |leave| {
        messy.leave = leave;
        f.begin(.{});
        f.host.frame(.{});
        try t.expectEqual(@as(u8, 0), f.context.popup_depth);
        try t.expectEqual(@as(u32, 0), f.context.list.scopeDepth());
        try t.expectEqual(@as(u32, 0), f.context.regions.depth());
        f.context.end();
    }
    // The run of three ends at the sixth, and the seventh is not made.
    try t.expectEqual([2]u32{ 6, 0 }, .{ messy.calls, messy.wrong });
}

test "a UI frame ended with a screen begun and never run is refused" {
    const f = try Fixture.init();
    defer f.deinit();
    var screen: w.Screen = .none;
    try t.expectEqual(R.ok, v10.ui_screen_open(.none, .fromString("t:panel"), &screen));
    for ([_]bool{ true, false }) |run| {
        try t.expectEqual(R.ok, v10.ui_begin(&.{ .w = 640, .h = 360 }));
        try t.expectEqual(R.ok, v10.ui_screen_begin(screen));
        if (run) try t.expectEqual(R.ok, v10.ui_screen_run(screen));
        try t.expectEqual(if (run) R.ok else R.refused, v10.ui_end());
    }
}

// -- strings ---------------------------------------------------------------------------

fn format(key: []const u8, args: []const w.StringArg, buffer: []u8) ![]const u8 {
    var length: u64 = 0;
    try t.expectEqual(R.ok, v10.string_format(.fromString("t:words"), .from(key), args.ptr, @intCast(args.len), buffer.ptr, buffer.len, &length));
    return buffer[0..@intCast(length)];
}

test "a message is formatted in the chosen language, or the nearest that has it" {
    const f = try Fixture.init();
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var buffer: [64]u8 = undefined;
    const args = [_]w.StringArg{
        .{ .name = .from("n"), .kind = w.arg_float, .number = 1234.5 },
        .{ .name = .from("who"), .kind = w.arg_string, .text = .from("Ada") },
    };
    var tag: Str = .from("before");
    try t.expectEqual(R.ok, v10.locale_current(&tag));
    try t.expectEqualStrings("", tag.bytes().?);
    try t.expectEqualStrings("Okay", try format("ok", &.{}, &buffer));

    try t.expectEqual(R.ok, v10.locale_choose(f.a, .from("de")));
    try t.expectEqual(R.ok, v10.locale_current(&tag));
    try t.expectEqualStrings("de", tag.bytes().?);
    try t.expectEqualStrings("In Ordnung", try format("ok", &.{}, &buffer));
    try t.expectEqualStrings("1.234,5 von Ada", try format("size", &args, &buffer));
    try t.expectEqualStrings("English only", try format("only", &.{}, &buffer));
    try t.expectEqualStrings("1 lamp", try format("lamps", &.{.{ .name = .from("n"), .integer = 1 }}, &buffer));

    try t.expectEqual(R.ok, v10.locale_choose(f.a, .from("EN")));
    try t.expectEqualStrings("1,234.5 of Ada", try format("size", &args, &buffer));
    // An argument it was not given shows by name.
    try t.expect(std.mem.indexOf(u8, try format("size", args[0..1], &buffer), "\u{27e6}who\u{27e7}") != null);
    try t.expectEqual(R.ok, v10.locale_choose(f.a, .from(locale.strings.pseudo_tag)));
    try t.expectEqual(R.ok, v10.locale_current(&tag));
    try t.expectEqualStrings(locale.strings.pseudo_tag, tag.bytes().?);
    try t.expectEqual(R.ok, v10.locale_choose(f.a, .empty));
    try t.expectEqual(R.ok, v10.locale_current(&tag));
    try t.expectEqualStrings("", tag.bytes().?);
}

test "a message is written whole or not at all, and its arguments are checked" {
    const f = try Fixture.init();
    defer f.deinit();
    const domain: core.ContentId = .fromString("t:words");
    const ok: Str = .from("ok");
    var buffer: [8]u8 = @splat('x');
    var length: u64 = 99;
    try t.expectEqual(R.limit, v10.string_format(domain, ok, null, 0, null, 0, &length));
    try t.expectEqual(@as(u64, 4), length);
    try t.expectEqual(R.limit, v10.string_format(domain, ok, null, 0, &buffer, 3, &length));
    try t.expectEqualStrings("xxxxxxxx", &buffer);
    try t.expectEqual(R.ok, v10.string_format(domain, ok, null, 0, &buffer, 4, &length));
    try t.expectEqualStrings("Okayxxxx", &buffer);

    length = 99;
    try t.expectEqual(R.not_found, v10.string_format(domain, .from("gone"), null, 0, &buffer, 8, &length));
    try t.expectEqual(R.not_found, v10.string_format(.fromString("t:gone"), ok, null, 0, &buffer, 8, &length));
    try t.expectEqual(R.invalid_argument, v10.string_format(.none, ok, null, 0, &buffer, 8, &length));
    try t.expectEqual(R.invalid_argument, v10.string_format(domain, .empty, null, 0, &buffer, 8, &length));
    try t.expectEqual(R.invalid_argument, v10.string_format(domain, ok, null, 1, &buffer, 8, &length));
    try t.expectEqual(R.invalid_argument, v10.string_format(domain, ok, null, 0, null, 8, &length));
    try t.expectEqual(R.invalid_argument, v10.string_format(domain, ok, null, 0, &buffer, 8, null));
    const good: w.StringArg = .{ .name = .from("n") };
    const long = "n" ** 33;
    for ([_]w.StringArg{
        .{},
        .{ .name = .from(long) },
        .{ .name = .from("\xff") },
        .{ .name = .from("n"), .kind = 3 },
        .{ .name = .from("n"), .reserved = 1 },
        .{ .name = .from("n"), .kind = w.arg_string, .text = .from("\xff") },
    }) |bad| {
        try t.expectEqual(R.invalid_argument, v10.string_format(domain, ok, &.{ good, bad }, 2, &buffer, 8, &length));
    }
    const many: [17]w.StringArg = @splat(good);
    try t.expectEqual(R.limit, v10.string_format(domain, ok, &many, 17, &buffer, 8, &length));
    try t.expectEqual(@as(u64, 99), length);
    try t.expectEqual(R.ok, v10.string_format(domain, ok, &many, 16, &buffer, 8, &length));
}

test "the languages are walked in order, and choosing one takes the grant" {
    const f = try Fixture.init();
    defer f.deinit();
    {
        const scope = f.host.enterCaller(f.b);
        defer scope.restore();
        try t.expectEqual(R.refused, v10.locale_choose(f.b, .from("de")));
        try t.expectEqual(R.refused, v10.locale_choose(f.a, .from("de")));
    }
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(R.not_found, v10.locale_choose(f.a, .from("fr")));
    try t.expectEqual(R.not_found, v10.locale_choose(f.a, .from("not a tag")));
    try t.expectEqual(R.invalid_argument, v10.locale_choose(f.a, .from("\xff")));
    try t.expect(f.engine.chosenLocale() == null);
    try t.expectEqual(R.ok, v10.locale_choose(f.a, .from("en")));

    var cursor: types.Cursor = .begin;
    var each: w.Locale = .{ .size = 0 };
    try t.expectEqual(R.invalid_argument, v10.locale_next(&cursor, &each));
    each.size = @sizeOf(w.Locale);
    try t.expectEqual(R.ok, v10.locale_next(&cursor, &each));
    try t.expectEqualStrings("de", each.tag.bytes().?);
    try t.expectEqualStrings("Deutsch", each.name.bytes().?);
    try t.expectEqual(@as(types.Bool, 0), each.chosen);
    const first = cursor;
    try t.expectEqual(R.ok, v10.locale_next(&cursor, &each));
    try t.expectEqualStrings("en", each.tag.bytes().?);
    try t.expectEqual(@as(types.Bool, 1), each.chosen);
    try t.expectEqual(R.end, v10.locale_next(&cursor, &each));
    // A walk does not survive the content it was over.
    f.engine.reloadContent();
    cursor = first;
    try t.expectEqual(R.invalid_argument, v10.locale_next(&cursor, &each));
}

test "no system learns the language, nor chooses it, nor asks a layout anything" {
    const f = try Fixture.init();
    defer f.deinit();
    const Asks = struct {
        var got: [6]R = undefined;
        var screen: w.Screen = .none;
        fn update(ctx: ?*anyopaque, _: ?*const types.Step) callconv(.c) void {
            const self: *Mod = @ptrCast(@alignCast(ctx.?));
            var length: u64 = 0;
            var tag: Str = .empty;
            var cursor: types.Cursor = .begin;
            var each: w.Locale = .{};
            var opened: w.Screen = .none;
            var report: w.ScreenReport = .{};
            got = .{
                v10.string_format(.fromString("t:words"), .from("ok"), null, 0, null, 0, &length),
                v10.locale_current(&tag),
                v10.locale_next(&cursor, &each),
                v10.locale_choose(self.*, .from("de")),
                v10.ui_screen_open(self.*, .fromString("t:panel"), &opened),
                v10.ui_screen_report(screen, &report),
            };
        }
    };
    var schemas: @import("data").Registry = .init(t.allocator, .default);
    defer schemas.deinit(t.allocator);
    var world: scene.World = .init(t.allocator, &schemas, .default);
    defer world.deinit();
    f.host.world = &world;
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try t.expectEqual(R.ok, v10.world_register_system(f.a, &.{ .id = .fromString("a:asks"), .name = .from("a:asks"), .ctx = &f.a, .update = Asks.update }));
    }
    // With answers to give.
    Asks.screen = try f.open(f.a, "t:panel");
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try (Shown{}).run(f, Asks.screen, "ok", .{});
    }
    world.update(.{ .tick = 1, .delta = .{ .ns = 16_666_667 } });
    try t.expectEqual([6]R{ .refused, .refused, .refused, .refused, .refused, .refused }, Asks.got);
}

// -- widgets ---------------------------------------------------------------------------

test "text wraps in the region or in a width of its own, and leaves the style as it was" {
    const f = try Fixture.init();
    defer f.deinit();
    const words: Str = .from("one two three four");
    const area: ui_types.Rect = .{ .w = 80, .h = 300 };
    const Tall = struct {
        /// How far down the region the text took it.
        fn of(value: Str, options: w.UiText) !f32 {
            var before: ui_types.Rect = .{};
            var after: ui_types.Rect = .{};
            try t.expectEqual(R.ok, v10.ui_region_remaining(&before));
            try t.expectEqual(R.ok, v10.ui_text_ex(value, &options));
            try t.expectEqual(R.ok, v10.ui_region_remaining(&after));
            return after.y - before.y;
        }
    };
    f.begin(.{});
    defer f.context.end();
    try t.expectEqual(R.ok, v10.ui_begin_panel(.{ .bits = 1 }, &area));
    const by_region = try Tall.of(words, .{});
    const wide = try Tall.of(words, .{ .width = 400 });
    try t.expect(by_region > wide);
    try t.expect(try Tall.of(words, .{ .width = 400, .scale = 2 }) > wide);
    const before = f.context.style;
    const at = f.context.list.commands.items.len;
    try t.expectEqual(R.ok, v10.ui_text_ex(words, &.{ .width = 40, .alignment = w.align_right, .scale = 3, .color = .{ .r = 0.5, .g = 0, .b = 0, .a = 1 }, .has_color = 1, .distance = 1 }));
    const drawn = f.context.list.commands.items[at].text;
    try t.expect(drawn.distance and drawn.color.r == 0.5 and drawn.scale == 3 * before.text_scale);
    try t.expectEqual(ui.Wrap{ .width = 40, .alignment = .right }, drawn.wrap);
    try t.expectEqual(before, f.context.style);
    try t.expect(!f.context.list.distance);

    for ([_]w.UiText{
        .{ .size = 0 },                  .{ .reserved = .{ 1, 0 } },                .{ .alignment = 3 },
        .{ .width = -1 },                .{ .width = std.math.nan(f32) },           .{ .scale = 0 },
        .{ .scale = std.math.inf(f32) }, .{ .color = .{ .r = std.math.nan(f32) } },
    }) |bad| try t.expectEqual(R.invalid_argument, v10.ui_text_ex(words, &bad));
    try t.expectEqual(R.invalid_argument, v10.ui_text_ex(.from("\xff"), &.{}));
    try t.expectEqual(R.ok, v10.ui_end_panel());
}

test "the choosing widgets choose, and refuse what is not a choice" {
    const f = try Fixture.init();
    defer f.deinit();
    const Which = enum { dropdown, column, row, stepper };
    const Call = struct {
        fn of(which: Which, options: ?[*]const Str, count: u32, selected: ?*u32, did: ?*types.Bool) R {
            const id: ui_types.Id = .{ .bits = 7 };
            return switch (which) {
                .dropdown => v10.ui_dropdown(id, options, count, selected, did),
                .column => v10.ui_radio_group(id, options, count, w.axis_vertical, selected, did),
                .row => v10.ui_radio_group(id, options, count, w.axis_horizontal, selected, did),
                .stepper => v10.ui_stepper(id, options, count, selected, did),
            };
        }
    };
    const many: [257]Str = @splat(.from("x"));
    for (std.enums.values(Which)) |which| {
        var selected: u32 = 1;
        var did: types.Bool = 9;
        for ([_]ui.Nav{ .{}, switch (which) {
            .column => .{ .down = true },
            .dropdown => .{ .accept = true },
            else => .{ .right = true },
        } }) |nav| {
            f.begin(nav);
            defer f.context.end();
            try t.expectEqual(R.ok, v10.ui_focus_set(.{ .bits = 7 }));
            try t.expectEqual(R.ok, Call.of(which, &lamp_modes, 3, &selected, &did));
        }
        if (which == .dropdown) {
            // It opened: the next chooses in the list.
            for ([_]ui.Nav{ .{}, .{ .down = true }, .{ .accept = true } }) |nav| {
                f.begin(nav);
                defer f.context.end();
                try t.expectEqual(R.ok, Call.of(which, &lamp_modes, 3, &selected, &did));
            }
        }
        try t.expectEqual([2]u32{ 2, 1 }, [2]u32{ selected, did });

        f.begin(.{});
        defer f.context.end();
        try t.expectEqual(R.invalid_argument, Call.of(which, null, 3, &selected, &did));
        try t.expectEqual(R.invalid_argument, Call.of(which, &lamp_modes, 3, null, &did));
        try t.expectEqual(R.invalid_argument, Call.of(which, &lamp_modes, 0, &selected, &did));
        try t.expectEqual(R.invalid_argument, Call.of(which, &lamp_modes, 2, &selected, &did));
        try t.expectEqual(R.invalid_argument, Call.of(which, &.{ .empty, .empty, .from("\xff") }, 3, &selected, &did));
        try t.expectEqual(R.limit, Call.of(which, &many, 257, &selected, &did));
        try t.expectEqual(R.invalid_argument, v10.ui_radio_group(.{ .bits = 8 }, &lamp_modes, 3, 2, &selected, &did));
        try t.expectEqual(R.invalid_argument, v10.ui_stepper(.none, &lamp_modes, 3, &selected, &did));
    }
}

test "an area takes a newline where a field does not, within its rows" {
    const f = try Fixture.init();
    defer f.deinit();
    var buffer: [16]u8 = @splat(0);
    var length: u64 = 0;
    var did: types.Bool = 0;
    const id: ui_types.Id = .{ .bits = 3 };
    const Tall = struct {
        fn of(fx: *Fixture, rows: u32, b: []u8, l: *u64, d: *types.Bool) !f32 {
            fx.begin(.{});
            defer fx.context.end();
            try t.expectEqual(R.ok, v10.ui_text_area(.{ .bits = 3 }, b.ptr, b.len, l, rows, d));
            return fx.context.region().cursor.y;
        }
    };
    try t.expect(try Tall.of(f, 5, &buffer, &length, &did) > try Tall.of(f, 1, &buffer, &length, &did));
    f.begin(.{});
    try t.expectEqual(R.invalid_argument, v10.ui_text_area(id, &buffer, 16, &length, 0, &did));
    try t.expectEqual(R.limit, v10.ui_text_area(id, &buffer, 16, &length, 257, &did));
    try t.expectEqual(R.invalid_argument, v10.ui_text_area(id, &buffer, 16, null, 2, &did));
    try t.expectEqual(R.invalid_argument, v10.ui_text_area(id, null, 16, &length, 2, &did));
    f.context.end();
    try t.expectEqual(R.refused, v10.ui_text_area(id, &buffer, 16, &length, 2, &did));
    // Typed into, once it is being edited.
    for ([_]ui.Input{ .{}, .{ .nav = .{ .accept = true } }, .{ .text = &.{platform.event.TextInput.fromSlice("h").?} }, .{ .paste = "a\nb" } }) |input| {
        f.beginWith(input);
        defer f.context.end();
        try t.expectEqual(R.ok, v10.ui_focus_set(id));
        try t.expectEqual(R.ok, v10.ui_text_area(id, &buffer, 16, &length, 3, &did));
    }
    try t.expectEqualStrings("h", buffer[0..1]);
    try t.expectEqual(R.invalid_argument, blk: {
        f.begin(.{});
        defer f.context.end();
        break :blk v10.ui_progress(std.math.nan(f32));
    });
}

test "a popup opened in one panel is shown from another, and a modal holds what is under it" {
    const f = try Fixture.init();
    defer f.deinit();
    const id: ui_types.Id = .{ .bits = 4 };
    const area: ui_types.Rect = .{ .w = 100, .h = 100 };
    const size: ui_types.Vec2 = .{ .x = 60, .y = 40 };
    var open: types.Bool = 9;
    const Panel = struct {
        fn in(which: u64, bounds: *const ui_types.Rect) !void {
            try t.expectEqual(R.ok, v10.ui_begin_panel(.{ .bits = which }, bounds));
        }
    };
    f.begin(.{});
    try t.expectEqual(R.ok, v10.ui_popup_begin(id, &area, size, w.popup_below, &open));
    try t.expectEqual(@as(types.Bool, 0), open);
    try t.expectEqual(R.refused, v10.ui_popup_end());
    try Panel.in(1, &area);
    try t.expectEqual(R.ok, v10.ui_popup_open(id));
    try t.expectEqual(R.ok, v10.ui_end_panel());
    try Panel.in(2, &area);
    try t.expectEqual(R.ok, v10.ui_popup_begin(id, &area, size, w.popup_right, &open));
    try t.expectEqual(@as(types.Bool, 1), open);
    // Its own container: neither the panel under it, nor it as a panel, can be ended through it.
    try t.expectEqual(R.refused, v10.ui_end_panel());
    try t.expectEqual(R.ok, v10.ui_popup_end());
    try t.expectEqual(R.ok, v10.ui_end_panel());
    // Under a pushed id it is another popup.
    try t.expectEqual(R.ok, v10.ui_push_id(.{ .bits = 5 }));
    try t.expectEqual(R.ok, v10.ui_modal_begin(id, size, &open));
    try t.expectEqual(@as(types.Bool, 0), open);
    try t.expectEqual(R.ok, v10.ui_pop_id());
    try t.expectEqual(R.ok, v10.ui_popup_close(id));
    try t.expectEqual(R.ok, v10.ui_modal_begin(id, size, &open));
    try t.expectEqual(@as(types.Bool, 0), open);

    try t.expectEqual(R.ok, v10.ui_popup_open(id));
    try t.expectEqual(R.ok, v10.ui_modal_begin(id, size, &open));
    try t.expectEqual(@as(types.Bool, 1), open);
    try t.expectEqual(R.ok, v10.ui_popup_end());
    try t.expect(f.context.wantsKeyboard());

    const nan = std.math.nan(f32);
    try t.expectEqual(R.invalid_argument, v10.ui_popup_open(.none));
    try t.expectEqual(R.invalid_argument, v10.ui_popup_close(.none));
    try t.expectEqual(R.invalid_argument, v10.ui_popup_begin(id, null, size, 0, &open));
    try t.expectEqual(R.invalid_argument, v10.ui_popup_begin(id, &area, size, 2, &open));
    try t.expectEqual(R.invalid_argument, v10.ui_popup_begin(id, &.{ .x = nan }, size, 0, &open));
    try t.expectEqual(R.invalid_argument, v10.ui_popup_begin(id, &area, .{ .x = -1 }, 0, &open));
    try t.expectEqual(R.invalid_argument, v10.ui_modal_begin(id, .{ .x = nan }, &open));
    try t.expectEqual(R.invalid_argument, v10.ui_modal_begin(.none, size, &open));
    for (0..ui_types.State.max_container_depth) |i| try t.expectEqual(R.ok, v10.ui_begin_row(.{ .bits = 100 + i }, 10));
    try t.expectEqual(R.limit, v10.ui_modal_begin(id, size, &open));
    for (0..ui_types.State.max_container_depth) |_| try t.expectEqual(R.ok, v10.ui_end_row());
    f.context.end();
}

test "focus is the frame's one order, and a number eases by the frame's time" {
    const f = try Fixture.init();
    defer f.deinit();
    const Show = struct {
        /// The host's button, a mod's, and the host's again: which has the focus.
        fn frame(fx: *Fixture, nav: ui.Nav, seen: *f32) ![3]bool {
            fx.beginWith(.{ .nav = nav, .dt = 0.25 });
            defer fx.context.end();
            const ctx = &fx.context;
            const first = ctx.childId("first");
            const last = ctx.childId("last");
            var out: types.Bool = 0;
            var focused: types.Bool = 0;
            _ = try ui.button(ctx, first, "first");
            {
                const scope = fx.host.enterCaller(fx.a);
                defer scope.restore();
                try t.expectEqual(R.ok, v10.ui_button(.{ .bits = 1 }, .from("mine"), &out));
                try t.expectEqual(R.ok, v10.ui_focus_get(.{ .bits = 1 }, &focused));
                try t.expectEqual(R.ok, v10.ui_animate(.{ .bits = 1 }, 0, 8, 1, w.ease_linear, seen));
            }
            _ = try ui.button(ctx, last, "last");
            return .{ ctx.isFocused(first), focused == 1, ctx.isFocused(last) };
        }
    };
    var seen: f32 = 0;
    var steps: [5]f32 = undefined;
    const next: ui.Nav = .{ .next = true };
    const want = [5][3]bool{ .{ false, false, false }, .{ true, false, false }, .{ false, true, false }, .{ false, false, true }, .{ true, false, false } };
    for (&steps, want) |*step, focused| {
        // What `next` does is seen by the frame after it.
        try t.expectEqual(focused, try Show.frame(f, next, &seen));
        step.* = seen;
    }
    try t.expectEqual([5]f32{ 2, 4, 6, 8, 8 }, steps);

    f.begin(.{});
    defer f.context.end();
    const id: ui_types.Id = .{ .bits = 1 };
    const nan = std.math.nan(f32);
    try t.expectEqual(R.invalid_argument, v10.ui_animate(id, nan, 1, 1, 0, &seen));
    try t.expectEqual(R.invalid_argument, v10.ui_animate(id, 0, nan, 1, 0, &seen));
    try t.expectEqual(R.invalid_argument, v10.ui_animate(id, 0, 1, -1, 0, &seen));
    try t.expectEqual(R.invalid_argument, v10.ui_animate(id, 0, 1, 1, 3, &seen));
    try t.expectEqual(R.invalid_argument, v10.ui_animate(.none, 0, 1, 1, 0, &seen));
    try t.expectEqual(R.invalid_argument, v10.ui_focus_set(.none));
}

test "a mod's tooltip is for a widget of its own, never the last one of the game's" {
    const f = try Fixture.init();
    defer f.deinit();
    const Tip = struct {
        own: bool,
        fn run(ctx: ?*anyopaque, _: ?*const frame_types.Frame) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            var out: types.Bool = 0;
            if (self.own) _ = v10.ui_button(.{ .bits = 1 }, .from("mine"), &out);
            _ = v10.ui_tooltip(.from("a tip"));
        }
    };
    var tip: Tip = .{ .own = false };
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        try t.expectEqual(R.ok, v10.frame_callback_register(f.a, &.{ .ctx = &tip, .run = Tip.run }));
    }
    // The pointer rests on the game's button, and then on the mod's below it.
    for ([_]struct { bool, f32, u32 }{ .{ false, 5, 0 }, .{ true, 5, 0 }, .{ true, 21, 1 } }) |case| {
        tip.own = case[0];
        for (0..4) |_| {
            f.beginWith(.{ .pointer = .init(5, case[1]), .dt = 5 });
            _ = try ui.button(&f.context, f.context.childId("game"), "game");
            f.host.frame(.{});
            f.context.end();
        }
        var tips: u32 = 0;
        for (f.context.list.items()) |c| tips += @intFromBool(c == .text and std.mem.eql(u8, f.context.list.textOf(c.text.text), "a tip"));
        try t.expectEqual(case[2], tips);
    }
}

test "an icon button draws an icon its theme has" {
    const f = try Fixture.init();
    defer f.deinit();
    var out: types.Bool = 9;
    const id: ui_types.Id = .{ .bits = 1 };
    f.begin(.{});
    try t.expectEqual(R.not_found, v10.ui_icon_button(id, .from("lock"), .empty, &out));
    f.context.end();
    f.context.skin = .{ .icons = &.{.{ .name = "lock", .source = .{ .image = .of(0), .x = 0, .y = 0, .w = 8, .h = 8 } }} };
    for ([_]ui.Nav{ .{}, .{ .accept = true } }, 0..) |nav, i| {
        f.begin(nav);
        defer f.context.end();
        try t.expectEqual(R.ok, v10.ui_focus_set(id));
        try t.expectEqual(R.ok, v10.ui_icon_button(id, .from("lock"), .from("Lock"), &out));
        try t.expectEqual(@as(types.Bool, @intCast(i)), out);
        try t.expectEqual(R.not_found, v10.ui_icon_button(id, .from("key"), .empty, &out));
        try t.expectEqual(R.invalid_argument, v10.ui_icon_button(id, .empty, .empty, &out));
        try t.expectEqual(R.invalid_argument, v10.ui_icon_button(id, .from("lock"), .from("\xff"), &out));
        try t.expectEqual(R.invalid_argument, v10.ui_icon_button(.none, .from("lock"), .empty, &out));
    }
}
