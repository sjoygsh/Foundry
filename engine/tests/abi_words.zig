//! M48 Step 10's exit (`public-api-v10.md` §10): a C mod's layout runs in two languages, and its
//! widgets join the host's focus order. Then its scalable text, which needs a real renderer, font
//! and pages. The rules of the strings and panels themselves are
//! `engine/src/abi/words_tests.zig`'s.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const render2d = @import("render2d");
const ui = @import("ui");

const manager = @import("abi_mod_manager.zig");
const options = @import("mod_pipeline_options");
const ui_theme = @import("ui_theme.zig");

const t = std.testing;
const R = abi.Result;
const viewport: core.math.Rect = .init(0, 0, 640, 360);
const Style = abi.words_types.TextStyle;
const Options = abi.RenderTextOptions;

fn table() *const abi.Api_v10 {
    return @ptrCast(@alignCast(abi.TableOf(manager.Host).getApi(abi.api_version_10).?));
}

const source =
    \\foundry:texture t:textures.atlas { source "textures/atlas.png" }
    \\foundry:texture t:textures.font { source "textures/font.png" }
    \\foundry:font t:fonts.body { source "fonts/body.ffnt" }
    \\foundry:font t:fonts.georgian { source "fonts/georgian.ffnt" }
    \\foundry:locale t:locale.en { tag "en" name "English" decimal "." group "," plural [ { category "one" rule "i = 1 and v = 0" } ] }
    \\foundry:locale t:locale.ka { tag "ka" name "ქართული" decimal "," group "." fonts [t:fonts.georgian] plural [ { category "one" rule "n = 1" } ] }
    \\foundry:string_table t:strings.en { domain t:words locale "en" base true messages [
    \\    { key "lamps" text "{n, plural, one {A} other {AA}}" } { key "more" text "More" } { key "bright" text "Bright" } ] }
    \\foundry:string_table t:strings.ka { domain t:words locale "ka" messages [
    \\    { key "lamps" text "{n, plural, one {ა} other {აბ}}" } { key "more" text "აბა" } ] }
    \\foundry:ui_layout t:layouts.lamps { strings t:words root "panel" nodes [
    \\    { name "panel" kind "stack" anchor "top_left" width 300 align "stretch" }
    \\    { name "more" parent "panel" kind "button" text "#more" }
    \\    { name "bright" parent "panel" kind "slider" text "#bright" min 0 max 1 step 0.25 }
    \\ ] }
    \\
;

/// Fonts past what is held at once.
const many_fonts = blk: {
    var out: []const u8 = "";
    for (0..20) |i| out = out ++ std.fmt.comptimePrint("foundry:font t:fonts.n{d} {{ source \"fonts/body.ffnt\" }}\n", .{i});
    break :blk out;
};

fn write(f: *manager.Themes) anyerror!void {
    for ([_]struct { []const u8, asset.sfnt_fixture.Spec }{
        .{ "fonts/body.ffnt", asset.sfnt_fixture.basic() },
        .{ "fonts/georgian.ffnt", asset.sfnt_fixture.georgian() },
    }) |each| {
        const ttf = try asset.sfnt_fixture.build(t.allocator, each[1]);
        defer t.allocator.free(ttf);
        var failure: asset.sfnt.ParseFailure = undefined;
        var compiled = try asset.sfnt.compile(t.allocator, ttf, &failure);
        defer compiled.deinit(t.allocator);
        const ffnt = try asset.font.write(t.allocator, compiled.description());
        defer t.allocator.free(ffnt);
        const path = try platform.os.joinPath(t.allocator, &.{ f.dir, each[0] });
        defer t.allocator.free(path);
        try f.os.createDirPath(std.fs.path.dirname(path).?);
        try f.os.writeFile(path, ffnt);
    }
    const theme = try ui_theme.faceTheme(t.allocator, "t:ui.face", "face { font t:fonts.body  size 20 }");
    defer t.allocator.free(theme);
    const all = try std.mem.concat(t.allocator, u8, &.{ source, many_fonts, theme });
    defer t.allocator.free(all);
    try f.writePackage(all);
}

/// As the C fixture has it.
const Report = extern struct {
    frames: u32,
    failures: u32,
    lamps: u32,
    bright: f32,
    hue: u32,
    words_length: u32,
    words: [32]u8,
    width: f32,
    missing: u32,
    unused: u32,

    fn said(self: *const Report) []const u8 {
        return self.words[0..self.words_length];
    }
};

/// Whether the UI drew `wanted`, whoever asked for it.
fn drew(context: *const ui.Context, wanted: []const u8) bool {
    for (context.list.items()) |c| if (c == .text and std.mem.eql(u8, context.list.textOf(c.text.text), wanted)) return true;
    return false;
}

test "abi_words: a C mod's layout runs in two languages, and its widgets join the host's focus order" {
    const f = try manager.Themes.initWith(write);
    defer f.deinit();
    f.host.calls_frames = true;
    const name = try abi.libraryFileNameAlloc(t.allocator, "words_client");
    defer t.allocator.free(name);
    const path = try platform.os.joinPath(t.allocator, &.{ f.dir, "native", name });
    defer t.allocator.free(path);
    const bytes = try f.os.readFile(t.allocator, options.words_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try f.os.createDirPath(std.fs.path.dirname(path).?);
    try f.os.writeFile(path, bytes);
    try f.engine.setLocale("en");

    var diags: data.Diagnostics = .init(t.allocator, .default);
    defer diags.deinit(t.allocator);
    var loader = abi.NativeLoaderOf(manager.Host).init(t.allocator, &f.host);
    defer loader.deinit();
    try loader.load(&.{.{ .id = .fromString("a:mod"), .name = "a:mod", .base_dir = f.dir, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "words_client" }}, &diags);
    try t.expectEqual(@as(usize, 1), loader.loaded.items.len);
    const report = loader.loaded.items[0].library.symbol(*Report, "words_client_report").?;

    const Game = struct {
        /// The game's own button first and last, and the mods between them. Which of the two has the
        /// focus as they are drawn.
        fn frame(fx: *manager.Themes, nav: ui.Nav) !?enum { first, last } {
            const ctx = &fx.context;
            ctx.begin(.{ .nav = nav }, viewport);
            try fx.renderer.begin(.{ .camera = .{ .viewport = viewport } });
            const first = ctx.childId("first");
            const last = ctx.childId("last");
            _ = try ui.button(ctx, first, "first");
            fx.host.frame(.{ .extent = .{ .x = 640, .y = 360 }, .delta = 0.016 });
            _ = try ui.button(ctx, last, "last");
            defer ctx.end();
            return if (ctx.isFocused(first)) .first else if (ctx.isFocused(last)) .last else null;
        }
    };
    const next: ui.Nav = .{ .next = true };

    _ = try Game.frame(f, .{});
    try t.expectEqualStrings("A", report.said());
    try t.expectEqual(@as(f32, 13), report.width);
    try t.expect(drew(&f.context, "More") and drew(&f.context, "Bright"));
    // One quad for the message's one letter: the UI's own words are in its list.
    try t.expectEqual(@as(usize, 1), f.renderer.batcher.items.items.len);

    // From the game's button into the mod's, which is pressed, along its slider and its stepper, and
    // out to the game's again. What a frame's `next` does shows in the frame after it.
    _ = try Game.frame(f, next);
    try t.expectEqual(.first, (try Game.frame(f, next)).?);
    try t.expectEqual(null, try Game.frame(f, .{ .accept = true }));
    try t.expectEqual(@as(u32, 2), report.lamps);
    _ = try Game.frame(f, next);
    _ = try Game.frame(f, .{ .right = true });
    try t.expectEqual(@as(f32, 0.75), report.bright);
    _ = try Game.frame(f, next);
    try t.expectEqual(null, try Game.frame(f, .{ .right = true }));
    try t.expectEqual(@as(u32, 1), report.hue);
    _ = try Game.frame(f, next);
    try t.expectEqual(.last, (try Game.frame(f, .{})).?);
    try t.expectEqualStrings("AA", report.said());

    // The player changes language: the mod's words, its plural and its layout with them, in the
    // language's own font, and nothing of what it kept is lost.
    try f.engine.setLocale("ka");
    _ = try Game.frame(f, .{});
    try t.expectEqualStrings("აბ", report.said());
    try t.expectEqual(@as(f32, 20), report.width);
    try t.expect(drew(&f.context, "აბა") and !drew(&f.context, "More"));
    // A message this language has not got is the base's.
    try t.expect(drew(&f.context, "Bright"));
    try t.expectEqual([2]f32{ 2, 0.75 }, [2]f32{ @floatFromInt(report.lamps), report.bright });
    try t.expectEqual([3]u32{ 0, 0, 0 }, [3]u32{ report.failures, report.missing, report.unused });

    // Stopped, its panel is gone from the frame.
    loader.shutdown();
    const frames = report.frames;
    _ = try Game.frame(f, .{});
    try t.expect(report.frames == frames and !drew(&f.context, "აბა"));
}

fn measure(style: Style, words: []const u8, given: Options) ![2]f32 {
    var out: abi.RenderVec2 = .{};
    try t.expectEqual(R.ok, table().render_measure_face_text(&style, .from(words), &given, &out));
    return .{ out.x, out.y };
}

test "abi_words: scalable text measures as it draws, wraps, and falls back with the language" {
    const f = try manager.Themes.initWith(write);
    defer f.deinit();
    const v10 = table();
    const body: Style = .{ .font = .fromString("t:fonts.body"), .pixel_size = 20 };

    // 'A' is 12.8 pixels wide at 20 and a space less; the box is whole pixels.
    try t.expectEqual(@as(f32, 13), (try measure(body, "A", .{}))[0]);
    const one = try measure(body, "AA AA", .{});
    var wrapped = body;
    wrapped.wrap_width = one[0] - 1;
    const two = try measure(wrapped, "AA AA", .{});
    try t.expect(two[0] < one[0] and two[1] == 2 * one[1]);
    try t.expectEqual(2 * one[0], (try measure(body, "AA AA", .{ .scale = 2 }))[0]);

    try f.renderer.begin(.{ .camera = .{ .viewport = viewport } });
    const items = &f.renderer.batcher.items;
    try t.expectEqual(R.ok, v10.render_draw_face_text(&wrapped, .from("A A"), &.{ .position = .{ .x = 50, .y = 60 } }));
    try t.expectEqual(@as(usize, 2), items.items.len);
    const left = items.items[0].sprite.position.x;
    wrapped.alignment = abi.words_types.align_right;
    try t.expectEqual(R.ok, v10.render_draw_face_text(&wrapped, .from("A"), &.{ .position = .{ .x = 50, .y = 60 } }));
    try t.expect(items.items[2].sprite.position.x > left);
    // A distance glyph is another glyph, on the same pages.
    const pages = &f.renderer.glyph_pages.?.cache.map;
    const plain = pages.count();
    var sharp = body;
    sharp.distance = 1;
    try t.expectEqual(R.ok, v10.render_draw_face_text(&sharp, .from("A"), &.{}));
    try t.expectEqual(plain + 1, pages.count());

    // ა is the body font's missing-glyph box until the language brings a font that has it.
    try t.expectEqual(@as(f32, 12), (try measure(body, "ა", .{}))[0]);
    try f.engine.setLocale("ka");
    try t.expectEqual(@as(f32, 10), (try measure(body, "ა", .{}))[0]);
    // The body's own glyphs stay its own: the Georgian font has a far wider A.
    try t.expectEqual(@as(f32, 13), (try measure(body, "A", .{}))[0]);
}

test "abi_words: a theme's face falls back with the language, chosen before it or after" {
    const f = try manager.Themes.initWith(write);
    defer f.deinit();
    const v10 = table();
    const Frame = struct {
        fn width(fx: *manager.Themes) !f32 {
            try t.expectEqual(R.ok, table().ui_begin(&.{ .w = 640, .h = 360 }));
            defer std.debug.assert(table().ui_end() == .ok);
            return fx.context.style.font.measure("ა", 1).x;
        }
    };
    try f.engine.setLocale("ka");
    // A frame since the choice, so nothing has moved when the theme is resolved.
    _ = try Frame.width(f);
    var theme: abi.Theme = .none;
    try t.expectEqual(R.ok, v10.ui_theme_resolve(.fromString("t:ui.face"), &theme));
    try t.expectEqual(R.ok, v10.ui_theme_push(theme));
    const own = try Frame.width(f);
    try f.engine.setLocale("en");
    const none = try Frame.width(f);
    try t.expect(own != none);
    try f.engine.setLocale("ka");
    try t.expectEqual(own, try Frame.width(f));
}

test "abi_words: scalable text is refused for each thing wrong with it" {
    const f = try manager.Themes.initWith(write);
    defer f.deinit();
    const v10 = table();
    const good: Style = .{ .font = .fromString("t:fonts.body"), .pixel_size = 20 };
    const plain: Options = .{};
    var out: abi.RenderVec2 = .{ .x = -1 };
    const nan = std.math.nan(f32);

    // Measuring needs no frame, and drawing does.
    try t.expectEqual(R.ok, v10.render_measure_face_text(&good, .from("A"), &plain, &out));
    try t.expectEqual(R.refused, v10.render_draw_face_text(&good, .from("A"), &plain));
    try f.renderer.begin(.{ .camera = .{ .viewport = viewport } });
    try t.expectEqual(R.ok, v10.render_draw_face_text(&good, .from("A"), &plain));

    out = .{ .x = -1 };
    const bad = [_]Style{
        .{ .size = 0, .font = good.font, .pixel_size = 20 },
        .{ .font = .none, .pixel_size = 20 },
        .{ .font = good.font, .pixel_size = 3 },
        .{ .font = good.font, .pixel_size = 257 },
        .{ .font = good.font, .pixel_size = 65536 + 20 },
        .{ .font = good.font, .pixel_size = 20, .wrap_width = -1 },
        .{ .font = good.font, .pixel_size = 20, .wrap_width = nan },
        .{ .font = good.font, .pixel_size = 20, .alignment = 3 },
        .{ .font = good.font, .pixel_size = 20, .reserved = .{ 0, 0, 0, 0, 0, 0, 1 } },
    };
    for (&bad) |*style| {
        try t.expectEqual(R.invalid_argument, v10.render_draw_face_text(style, .from("A"), &plain));
        try t.expectEqual(R.invalid_argument, v10.render_measure_face_text(style, .from("A"), &plain, &out));
    }
    for (&[_]Style{ .{ .font = good.font, .pixel_size = 4 }, .{ .font = good.font, .pixel_size = 256 } }) |*style| {
        try t.expectEqual(R.ok, v10.render_draw_face_text(style, .from("A"), &plain));
    }
    try t.expectEqual(R.invalid_argument, v10.render_draw_face_text(&good, .from("\xff"), &plain));
    try t.expectEqual(R.invalid_argument, v10.render_draw_face_text(&good, .from("A"), &.{ .scale = nan }));
    try t.expectEqual(R.invalid_argument, v10.render_draw_face_text(null, .from("A"), &plain));
    try t.expectEqual(R.invalid_argument, v10.render_draw_face_text(&good, .from("A"), null));
    try t.expectEqual(R.invalid_argument, v10.render_measure_face_text(&good, .from("A"), &plain, null));
    // Not there, and there but not a font.
    for ([_][]const u8{ "t:fonts.gone", "t:textures.atlas" }) |name| {
        const style: Style = .{ .font = .fromString(name), .pixel_size = 20 };
        try t.expectEqual(R.not_found, v10.render_draw_face_text(&style, .from("A"), &plain));
        try t.expectEqual(R.not_found, v10.render_measure_face_text(&style, .from("A"), &plain, &out));
    }
    try t.expectEqual(@as(f32, -1), out.x);
    f.host.renderer = null;
    try t.expectEqual(R.unavailable, v10.render_draw_face_text(&good, .from("A"), &plain));
}

test "abi_words: fonts are held a few at a time, and none past the content they came from" {
    const f = try manager.Themes.initWith(write);
    defer f.deinit();
    const Refs = struct {
        fn of(fx: *manager.Themes, id: []const u8) u32 {
            const handle = fx.engine.assets.find(.fromString(id)) orelse return 0;
            return fx.engine.assets.refCount(handle) orelse 0;
        }
        fn all(fx: *manager.Themes) !u32 {
            var n: u32 = 0;
            for (0..20) |i| {
                var buffer: [16]u8 = undefined;
                n += of(fx, try std.fmt.bufPrint(&buffer, "t:fonts.n{d}", .{i}));
            }
            return n;
        }
    };
    const body: Style = .{ .font = .fromString("t:fonts.body"), .pixel_size = 20 };
    _ = try measure(body, "A", .{});
    _ = try measure(body, "A", .{});
    try t.expectEqual(@as(u32, 1), Refs.of(f, "t:fonts.body"));
    for (0..20) |i| {
        var buffer: [16]u8 = undefined;
        _ = try measure(.{ .font = .fromString(try std.fmt.bufPrint(&buffer, "t:fonts.n{d}", .{i})), .pixel_size = 20 }, "A", .{});
        // Asked for throughout, so it is not the one let go.
        _ = try measure(body, "A", .{});
    }
    try t.expectEqual(@as(u32, 1), Refs.of(f, "t:fonts.body"));
    try t.expectEqual(@as(u32, 15), try Refs.all(f));
    try t.expect(f.host.fonts.slots[0].id.eql(body.font));

    f.engine.reloadContent();
    _ = try measure(body, "A", .{});
    try t.expectEqual([2]u32{ 1, 0 }, [2]u32{ Refs.of(f, "t:fonts.body"), try Refs.all(f) });
    // The host lets them go with the engine still there to take them.
    f.host.unbind();
    try t.expectEqual(@as(u32, 0), Refs.of(f, "t:fonts.body"));
    f.host.bind();
}
