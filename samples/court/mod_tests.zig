//! The ordinary compiled content-only mod changes a real game, not a synthetic record.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const asset = @import("asset");
const data = @import("data");
const platform = @import("platform");
const options = @import("court_test_options");
const fixtures = @import("game_tests.zig");
const game = @import("game.zig");
const Settings = @import("settings.zig").Settings;
const text_mod = @import("text.zig");
const play = @import("testdata/play.zig");
const t = std.testing;

test "court: noon overrides lighting, its sky, words, warden and beacon and completes with exact replay" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    var env = try fixtures.TestEnv.initWithNoon(gpa, true);
    defer env.deinit(gpa);
    const settings = try Settings.read(&env.store, env.store.lookup(core.ContentId.fromString("court:config.main")).?);
    try t.expectEqual(@as(f32, 12), settings.lighting.exposure_ev100);
    try t.expectEqual(@as(f32, 60000), settings.lighting.lights[0].intensity);
    // M41: noon's sun is its own light record, and its sky replaces the court's night.
    try t.expect(settings.environment.eql(core.ContentId.fromString("noon:environments.noon")));
    try t.expect(env.store.lookup(settings.environment) != null);
    // M42: noon names its own tone, automatic about its EV of 12.
    try t.expect(settings.tone.eql(core.ContentId.fromString("noon:tones.noon")));
    const noon_tone = try asset.tone.decodeTone(env.store.lookup(settings.tone).?.fields);
    try t.expectEqual(@as(f32, 12), noon_tone.exposure.?.ev100);
    // Noon's English table replaces the court's whole (`localization.md` §3.4); Polish stays.
    var words: @import("menu_driver.zig").Worded = undefined;
    try words.init(gpa, &env.store, "en");
    defer words.deinit(gpa);
    try t.expectEqualStrings("The Court at Noon", words.word("title.heading"));
    try t.expectEqualStrings("Even a slower patrol must be avoided.", words.word("ended.caught_detail"));
    try words.choose("pl");
    try t.expectEqualStrings("Dziedziniec", words.word("title.heading"));
    try t.expectEqual(@as(u32, 0), words.strings.report().missing);
    try t.expectEqual(@as(f32, 0.75), env.game.warden.?.settings.?.speed);
    var moved = false;
    for (env.game.beacons[0..env.game.beacon_count]) |b| if (b.id.eql(core.ContentId.fromString("court:beacon.open"))) {
        try t.expectEqual(@as(f32, 3.8), b.settings.position.x);
        moved = true;
    };
    try t.expect(moved);
    const rec = try gpa.create(fixtures.Recording);
    defer gpa.destroy(rec);
    for ([_]*const play.Script{ &play.win, &play.caught, &play.fell }) |script| {
        var fresh = try fixtures.TestEnv.initWithNoon(gpa, true);
        defer fresh.deinit(gpa);
        rec.* = .{};
        const driver = try rec.run(&fresh.game, script);
        try t.expect(driver.succeeded());
        var replay = try fixtures.TestEnv.initWithNoon(gpa, true);
        defer replay.deinit(gpa);
        for (rec.intents[0..rec.len], rec.hashes[0..rec.len]) |intent, expected| {
            try replay.game.step(intent, fixtures.dt);
            try t.expectEqual(expected, replay.game.hashTick());
        }
        try t.expectEqual(@as(u32, 0), fresh.game.events_dropped);
        if (script == &play.win) {
            try t.expectEqual(@as(u32, 2), rec.events.get(.won));
            try t.expectEqual(@as(u32, 6), rec.events.get(.beacon));
            try t.expectEqual(game.Phase.title, fresh.game.phase);
            var starts: [8]usize = undefined;
            const begun = rec.starts(&starts);
            try t.expectEqual(@as(usize, 2), begun.len);
            const first = try rec.worldHashes(gpa, begun[0], begun[1]);
            defer gpa.free(first);
            const second = try rec.worldHashes(gpa, begun[1], rec.len);
            defer gpa.free(second);
            try t.expectEqualSlices(u64, first, second);
        }
    }
}

test "court: installed plus user discovery enables noon only by explicit selection" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    var scratch = t.tmpDir(.{});
    defer scratch.cleanup();
    const os = try platform.os.Os.init(gpa, .{});
    defer os.deinit();
    const io = t.io;
    try scratch.dir.createDirPath(io, "installed");
    try scratch.dir.createDirPath(io, "mods");
    for ([_]struct { source: []const u8, destination: []const u8 }{
        .{ .source = options.core_package, .destination = "installed/core.fpk" },
        .{ .source = options.package, .destination = "installed/court.fpk" },
        .{ .source = options.noon_package, .destination = "mods/noon.fpk" },
    }) |file| {
        const bytes = try os.readFile(gpa, file.source, 16 * 1024 * 1024);
        defer gpa.free(bytes);
        try scratch.dir.writeFile(io, .{ .sub_path = file.destination, .data = bytes });
    }
    const root = try scratch.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    const installed = try platform.os.joinPath(gpa, &.{ root, "installed" });
    defer gpa.free(installed);
    const user = try platform.os.joinPath(gpa, &.{ root, "mods" });
    defer gpa.free(user);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    for ([_]bool{ false, true }) |enabled| {
        var mods = try app.ModSet.init(gpa, os, &.{
            .{ .dir = installed, .origin = .installed },
            .{ .dir = user, .origin = .user },
        }, .{ .required = &.{ core.ContentId.fromString("foundry:core"), core.ContentId.fromString("court:content") } }, &diags);
        defer mods.deinit();
        const noon = core.ContentId.fromString("noon:content");
        _ = try mods.start(if (enabled) &.{noon} else &.{}, &diags);
        const packages = try mods.contentPackages(gpa);
        defer gpa.free(packages);
        try t.expectEqual(@as(usize, if (enabled) 3 else 2), packages.len);
        if (enabled) {
            try t.expectEqualStrings("noon.fpk", packages[2].file);
            try t.expectEqualStrings(user, packages[2].base_dir.?);
        }
    }
}

test "court: kartuli adds Georgian by content alone, and what it leaves out falls back to English, counted" {
    if (comptime !options.available) return error.SkipZigTest;
    const gpa = t.allocator;
    const os = try platform.os.Os.init(gpa, .{});
    defer os.deinit();
    var schemas: data.Registry = .init(gpa, .default);
    defer schemas.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    var store: data.Store = .init(gpa, .default);
    defer store.deinit(gpa);
    var bytes: [3][]u8 = undefined;
    var loaded: usize = 0;
    defer for (bytes[0..loaded]) |b| gpa.free(b);
    for ([_][]const u8{ options.core_package, options.package, options.kartuli_package }, [_][]const u8{ "foundry:core", "court:content", "kartuli:content" }) |path, name| {
        bytes[loaded] = try os.readFile(gpa, path, 16 * 1024 * 1024);
        loaded += 1;
        _ = try store.add(gpa, name, bytes[loaded - 1], &schemas, &diags);
    }
    try t.expectEqual(@as(usize, 0), diags.count());

    var words: @import("menu_driver.zig").Worded = undefined;
    try words.init(gpa, &store, "ka");
    defer words.deinit(gpa);
    // English, Georgian and Polish, in tag order, for the Language row; English and Polish stay.
    const locales = words.strings.locales;
    try t.expectEqual(@as(usize, 3), locales.len);
    try t.expectEqualStrings("ka", locales[1].tag);
    try t.expectEqualStrings("\u{10e5}\u{10d0}\u{10e0}\u{10d7}\u{10e3}\u{10da}\u{10d8}", locales[1].name);
    try t.expectEqualStrings("ka", words.strings.chosen().?.tag);
    // Its one font, named for the theme's face to fall back to.
    const fonts = words.strings.chosen().?.fonts();
    try t.expectEqual(@as(usize, 1), fonts.len);
    try t.expect(fonts[0].eql(core.ContentId.fromString("kartuli:fonts.dejavu_sans")));
    try t.expect(store.lookup(fonts[0]) != null);

    // Its words, with Georgian's own plural rules and symbols.
    try t.expectEqualStrings("\u{10d4}\u{10d6}\u{10dd}", words.word("title.heading"));
    try t.expectEqualStrings("\u{10e8}\u{10e3}\u{10e5}\u{10e3}\u{10e0}\u{10d8}\u{10e1} \u{10d0}\u{10dc}\u{10d7}\u{10d4}\u{10d1}\u{10d0}", words.words.text.use_prompt);
    try t.expectEqualStrings("\u{10d0}\u{10d0}\u{10dc}\u{10d7}\u{10d4} 3 \u{10e8}\u{10e3}\u{10e5}\u{10e3}\u{10e0}\u{10d0}", words.with("hud.objective", &.{.int("total", 3)}));
    // A word it does not translate is English's, drawn with English's numbers.
    try t.expectEqualStrings("The warden caught you.", words.words.text.caught);
    try t.expectEqualStrings("50%", words.with("options.volume_value", &.{.float("value", 0.5)}));
    const report = words.strings.report();
    try t.expectEqual(@as(u32, 0), report.missing);
    try t.expectEqual(@as(u32, 0), report.warnings.len);
    // Every base key the Georgian table lacks: 127 messages, 21 translated.
    try t.expectEqual(@as(u32, 106), report.fallen_back);
}
