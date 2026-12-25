//! The belfry's screens against its compiled package (M50 Steps 11 and 12): every one reached and
//! left by pad alone, in English, Polish and the pseudo-locale and at two window sizes, with
//! nothing missing, unused or cut; the same by mouse; and what each refuses.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const input = @import("input");
const locale = @import("locale");
const mod = @import("mod");
const platform = @import("platform");
const ui = @import("ui");
const options = @import("belfry_test_options");
const controls = @import("controls.zig");
const driver = @import("menu_driver.zig");
const kit = @import("kit.zig");
const menus = @import("menus.zig");
const questions = @import("questions.zig");
const save_screen = @import("save_screen.zig");
const text_mod = @import("text.zig");
const Driver = driver.Driver;
const Folder = driver.Folder;
const t = std.testing;
const saves = app.saves;

const long_label = "The third night, before the tide came in and the lamps went out one by one, and nobody rang for us at all, not even once";

fn put(folder: *Folder, d: *Driver, key: u32, label: []const u8, packages: ?[]const save_screen.Package) !void {
    const bytes = try folder.saveOf(packages);
    defer t.allocator.free(bytes);
    const pixels: [4 * 4 * 4]u8 = @splat(200);
    try d.slots.?.write(key, .{ .label = label, .place = "place.yard", .ticks_played = 5000, .packages = packages orelse &.{} }, .{ .width = 4, .height = 4, .pixels = &pixels }, bytes);
}

fn slotPath(folder: *Folder, comptime leaf: []const u8) ![]u8 {
    return platform.os.joinPath(t.allocator, &.{ folder.data_dir, "saves", leaf });
}

/// Every question's Allow and Don't allow, by pad.
fn reply(d: *Driver, yes: bool) !menus.Command {
    try t.expectEqual(.question, d.current());
    try d.wait(questions.settle_frames + 1);
    return d.pick(if (yes) "allow" else "refuse");
}

/// The whole of the belfry's screens, with one hand on a pad.
fn tour(d: *Driver, folder: *Folder) !void {
    // A start with mods that have something to ask.
    try folder.standardMods();
    try folder.seed(1, .{ .name = "Everything", .enabled = &.{ "night:content", "rug:content", "gull:content", "wisp:content" } });
    const set = try folder.open(1);
    defer folder.close(set);
    try d.attach(folder, set);
    defer d.mods = null;
    const running = driver.base ++ [_]save_screen.Package{ driver.package("night:content", 1), driver.package("rug:content", 1), driver.package("gull:content", 1), driver.package("wisp:content", 4) };
    d.packages = &running;

    try t.expect(try d.menus.startQuestions(set));
    _ = try reply(d, true);
    _ = try reply(d, true);
    _ = try reply(d, false);
    try t.expect(!d.asked);
    _ = try reply(d, true);
    try t.expect(d.asked);

    // Title: a new game, then a pause.
    try t.expectEqual(.title, d.current());
    _ = try d.pick("play");
    d.hud = .{ .fitted = 1, .show_goal = true, .prompt = .{ .take = "weight.balcony" }, .tide = .{ .soon = 22 } };
    try d.wait(1);
    d.hud = .{ .fitted = 2, .prompt = .let_go, .tide = .rising };
    try d.wait(1);
    d.hud = .{ .fitted = 3, .prompt = .rope, .tide = .deep };
    try d.wait(1);
    try t.expectEqual(.hud, d.current());
    _ = try d.pad(.start);
    try t.expectEqual(.pause, d.current());

    // Save, save over it, give it a name letter by letter, and delete another.
    _ = try d.pick("saves");
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("save_here");
    try d.wait(3);
    try t.expectEqual(null, d.saver.failure);
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("save_here");
    _ = try d.answer(true);
    try d.wait(3);
    _ = try d.pick("rename");
    try t.expectEqual(.rename, d.current());
    _ = try d.pick("shift");
    _ = try d.pickRow("keys1", 2, "key1");
    _ = try d.pick("space");
    _ = try d.pick("erase");
    _ = try d.pick("done");
    try t.expectEqual(.saves, d.current());
    try put(folder, d, 2, long_label, &running);
    try put(folder, d, 0, "", &driver.base);
    const junk = try slotPath(folder, "3.fslot");
    defer t.allocator.free(junk);
    try folder.os.writeFile(junk, "not a save at all, and long enough to be read as one, whatever it says in here, said again and again");
    _ = try d.pad(.east);
    _ = try d.pick("saves");
    try d.wait(12);
    try t.expect(d.fake.made >= 2);
    try d.walk(d.idOf("slot", .{ "rows", 2 }));
    try d.wait(2);
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("back");

    // Options, and a jump put on another button.
    _ = try d.pick("options");
    try d.walk(d.idOf("music", null));
    try t.expect(try d.pad(.dpad_left) == .options or d.last == .none);
    _ = try d.pick("invert");
    _ = try d.pick("output");
    _ = try d.pad(.east);
    _ = try d.pick("controls");
    _ = try d.pickRow("rows", 3, "pad");
    try t.expect(d.menus.rebinder.busy());
    try t.expect(try d.pad(.north) == .rebind);
    try t.expectEqual(1, d.rebound);
    _ = try d.pickRow("rows", 3, "pad");
    _ = try d.pad(.west);
    try t.expect(d.menus.rebinder.hearing.state == .clash);
    _ = try d.pad(.east);
    try t.expect(!d.menus.rebinder.busy());
    _ = try d.pick("reset");
    try t.expectEqual(2, d.rebound);
    _ = try d.pick("back");
    _ = try d.pick("back");
    _ = try d.pick("restart");
    _ = try d.answer(false);
    _ = try d.pick("to_title");
    _ = try d.answer(true);
    try t.expectEqual(.title, d.current());

    // A save made with other mods.
    const others = driver.base ++ [_]save_screen.Package{ driver.package("rug:content", 2), driver.package("night:content", 1), driver.package("harbour_at_first_light:content", 7) };
    try put(folder, d, 4, "Elsewhere", &others);
    _ = try d.pick("saves");
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("load");
    try t.expectEqual(.other_mods, d.current());
    try t.expect(d.shows("harbour_at_first_light"));
    _ = try d.pick("with_mods");
    try t.expectEqual(.next_start, d.current());
    try t.expectEqual(4, d.applied.?.slot.?);
    _ = try d.pick("later");
    _ = try d.pad(.east);

    // Mods: one page each, the reports, and profiles.
    _ = try d.pick("mods");
    try d.wait(2);
    _ = try d.pickRow("rows", 0, "mod");
    try t.expectEqual(.mod, d.current());
    _ = try d.pad(.east);
    try d.walk(d.idOf("mod", .{ "rows", 0 }));
    while (!d.shows("Gull")) _ = try d.pad(.dpad_down);
    for (0..8) |i| {
        if (d.boundsOf(d.idOf("mod", .{ "rows", i })) == null) break;
        _ = try d.pickRow("rows", i, "mod");
        try d.wait(2);
        _ = try d.pick("back");
    }
    inline for (.{ "conflicts", "problems" }) |node| {
        _ = try d.pick(node);
        try t.expectEqual(.report, d.current());
        try d.wait(2);
        _ = try d.pick("back");
    }
    _ = try d.pick("copy");
    _ = try d.pick("rename");
    _ = try d.pick("done");
    _ = try d.pick("delete");
    _ = try d.answer(true);
    _ = try d.pickRow("rows", 0, "enabled");
    _ = try d.pick("apply");
    try t.expect(d.applied.?.slot == null);
    _ = try d.pick("back");

    // The three ends.
    for ([_]@import("state.zig").Phase{ .won, .caught, .drowned }) |phase| {
        d.phase = phase;
        try d.wait(2);
        try t.expect(d.ctx.focus == d.idOf("latest", null));
    }
    _ = try d.pick("to_title");
    _ = try d.pick("quit");
    _ = try d.answer(true);
    try t.expect(d.quit);
}

test "belfry: a pad alone goes through every screen, in every language and at both sizes, and nothing is cut" {
    if (comptime !options.available) return error.SkipZigTest;
    for ([_]core.math.Vec2{ .init(1280, 720), .init(1024, 640) }) |size| for ([_][]const u8{ "", "pl", locale.strings.pseudo_tag }) |tag| {
        errdefer std.debug.print("belfry: at {d} x {d} in '{s}'\n", .{ size.x, size.y, tag });
        var folder = try Folder.init(t.allocator);
        defer folder.deinit();
        const d = try Driver.init(t.allocator);
        defer d.deinit();
        d.size = size;
        d.choose(tag);
        try tour(d, &folder);
        try d.expectClean();
        // Every layout there is, or a new one is never looked at.
        var never = std.EnumSet(kit.Name).initFull().differenceWith(d.drawn).iterator();
        while (never.next()) |name| {
            std.debug.print("belfry: the tour never draws {t}\n", .{name});
            return error.TestUnexpectedResult;
        }
        const words = d.strings.report();
        try t.expectEqual(0, words.missing + words.arguments);
    };
}

test "belfry: every character of every string has a glyph in the font, and Polish has every key" {
    if (comptime !options.available) return error.SkipZigTest;
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    const font = @import("render2d").resolveFont(&d.assets, d.face.face.font).?.font;
    var tables: usize = 0;
    var keys: [2]usize = undefined;
    for ([_][]const u8{ "belfry:strings.en", "belfry:strings.pl" }) |id| {
        const table = d.store.lookup(.fromString(id)).?;
        const messages = (try table.fields.listAt(table.schema.fieldIndex("messages").?)).?;
        keys[tables] = messages.len;
        tables += 1;
        for (0..messages.len) |i| {
            const words = (try (try messages.nestedAt(@intCast(i))).?.stringAt(1)).?;
            var each = (try std.unicode.Utf8View.init(words)).iterator();
            while (each.nextCodepoint()) |c| if (c != ' ' and font.glyphFor(c) == 0) {
                std.debug.print("belfry: {s} has no glyph for U+{X}\n", .{ words, c });
                return error.TestUnexpectedResult;
            };
        }
    }
    try t.expectEqual(keys[0], keys[1]);
}

test "belfry: a mouse alone starts a game, saves it, opens a save and quits" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    d.pointer = .init(5, 5);
    _ = try d.step(.{}, &.{});
    try t.expectEqual(.play, std.meta.activeTag(try d.click(d.idOf("play", null))));
    _ = try d.key(.escape, "");
    try t.expectEqual(.pause, d.current());
    _ = try d.click(d.idOf("saves", null));
    _ = try d.click(d.idOf("slot", .{ "rows", 1 }));
    try t.expectEqual(.save, std.meta.activeTag(try d.click(d.idOf("save_here", null))));
    try d.wait(3);
    const listing = &d.menus.saves.listing.?;
    try t.expectEqual(1, listing.entries.len);
    try t.expectEqual(2, listing.entries[0].key);
    try t.expectEqualStrings("The loft 2", listing.entries[0].header.details.label);
    // Loading it from a pause asks, since a game is being played; No keeps the game.
    _ = try d.click(d.idOf("slot", .{ "rows", 0 }));
    _ = try d.click(d.idOf("load", null));
    const confirm: ui.Id = ui.Id.root.child("belfry").child("confirm");
    _ = try d.click(confirm.child("no"));
    try t.expectEqual(null, d.loaded);
    _ = try d.click(d.idOf("load", null));
    try t.expectEqual(.load, std.meta.activeTag(try d.click(confirm.child("yes"))));
    try t.expectEqual(2, d.loaded.?);
    // The options by mouse, then out.
    d.phase = .title;
    try d.wait(2);
    _ = try d.click(d.idOf("options", null));
    try t.expectEqual(.options, std.meta.activeTag(try d.click(d.idOf("invert", null))));
    try t.expect(d.menus.options.invert);
    _ = try d.click(d.idOf("controls", null));
    _ = try d.click(d.idOf("back", null));
    _ = try d.click(d.idOf("back", null));
    // No mods here, so no button to a screen about them.
    try t.expectEqual(null, d.boundsOf(d.idOf("mods", null)));
    _ = try d.click(d.idOf("quit", null));
    try t.expectEqual(.quit, std.meta.activeTag(try d.click(confirm.child("yes"))));
    try d.expectClean();
}

// -- questions -------------------------------------------------------------------------

test "belfry: a mod is asked about before its code, Allow is never first, and answers last to the next start" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    try folder.standardMods();
    try folder.seed(1, .{ .name = "Mine", .enabled = &.{ "gull:content", "night:content", "wisp:content" } });
    const gull = core.ContentId.fromString("gull:content");
    const wisp = core.ContentId.fromString("wisp:content");
    {
        const set = try folder.open(1);
        defer folder.close(set);
        const d = try Driver.init(t.allocator);
        defer d.deinit();
        try d.attach(&folder, set);
        try t.expect(try d.menus.startQuestions(set));
        try d.wait(1);
        // Its own name and its ID, and what it wants that this build does not know, by name.
        try t.expect(d.shows("Gull asks") and d.shows("gull:content") and d.shows("time_travel"));
        try t.expect(d.shows("run its own program code"));
        try t.expect(d.ctx.focus == d.idOf("refuse", null));
        // Allow does nothing until the question has stood a moment.
        try t.expectEqual(null, d.boundsOf(d.idOf("allow", null)));
        try d.wait(questions.settle_frames);
        _ = try d.pick("allow");
        // The next question has the focus on Don't allow again, and Allow waits again.
        try t.expect(d.shows("move the camera"));
        try t.expect(d.ctx.focus == d.idOf("refuse", null));
        try t.expectEqual(null, d.boundsOf(d.idOf("allow", null)));
        // Nothing holds before the mod's last question is answered.
        try t.expect(!set.allowsNative(gull));
        // Back steps to the question before, whose answer can be changed; the first has none.
        _ = try d.pad(.east);
        try t.expect(d.shows("run its own program code"));
        _ = try d.pad(.east);
        try t.expect(d.shows("run its own program code"));
        _ = try reply(d, true);
        _ = try reply(d, true);
        _ = try reply(d, false);
        try t.expect(set.allowsNative(gull));
        try t.expect(set.grantsFor(gull).contains(.camera));
        try t.expect(!set.grantsFor(gull).contains(.audio_outputs));
        // Quit here: Gull's answers are written, and Wisp is asked about at the next start.
        try t.expect(!d.asked);
    }
    {
        const set = try folder.open(1);
        defer folder.close(set);
        try t.expect(set.allowsNative(gull) and set.grantsFor(gull).contains(.camera));
        const d = try Driver.init(t.allocator);
        defer d.deinit();
        try d.attach(&folder, set);
        try t.expect(try d.menus.startQuestions(set));
        try d.wait(1);
        try t.expect(d.shows("Wisp asks") and d.shows("make lights that cast shadows"));
        _ = try d.pad(.south);
        try t.expect(d.asked);
        try t.expectEqual(0, set.grantsFor(wisp).count());
        try d.expectClean();
    }
    const set = try folder.open(1);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try t.expect(!try d.menus.startQuestions(set));
}

test "belfry: native code refused refuses what it wanted without asking, and a second press answers nothing" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    try folder.standardMods();
    try folder.seed(1, .{ .name = "Mine", .enabled = &.{"gull:content"} });
    const set = try folder.open(1);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, set);
    try t.expect(try d.menus.startQuestions(set));
    try d.wait(1);
    try t.expectEqual(.questions_done, std.meta.activeTag(try d.pad(.south)));
    const gull = core.ContentId.fromString("gull:content");
    try t.expect(!set.allowsNative(gull));
    try t.expectEqual(0, set.grantsFor(gull).count());
    try t.expect(set.answer(gull, 1).?.refused.contains(.camera));
    // A mod whose code was never asked about stays refused.
    try t.expect(!d.menus.questions.pending());
}

// -- saves -----------------------------------------------------------------------------

test "belfry: unusable slots are listed with their reason, loaded by nothing and deleted only by a yes" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    try put(&folder, d, 1, "Good", &driver.base);
    try put(&folder, d, 2, "Cut", &driver.base);
    try put(&folder, d, 3, "Rotten", &driver.base);
    const cut = try slotPath(&folder, "2.fslot");
    defer t.allocator.free(cut);
    const rotten = try slotPath(&folder, "3.fslot");
    defer t.allocator.free(rotten);
    {
        const bytes = try folder.os.readFile(t.allocator, cut, 1 << 20);
        defer t.allocator.free(bytes);
        try folder.os.writeFile(cut, bytes[0 .. bytes.len / 2]);
        const whole = try folder.os.readFile(t.allocator, rotten, 1 << 20);
        defer t.allocator.free(whole);
        // The save's own bytes, which a listing does not read.
        whole[whole.len - 1] ^= 0xff;
        try folder.os.writeFile(rotten, whole);
    }
    try d.wait(1);
    // Continue offers the newest that lists as usable, which is the rotten one: refused, said, and
    // listed as unusable from then on.
    try t.expect(try d.pick("latest") == .none);
    try t.expectEqual(.saves, d.current());
    try t.expect(d.shows("The game inside this save is damaged."));
    try t.expect(d.shows("This file is cut short."));
    try t.expectEqual(1, d.menus.saves.latest().?);
    // The damaged ones come after the good one, and offer no Load.
    _ = try d.pickRow("rows", 1, "slot");
    try t.expectEqual(null, d.boundsOf(d.idOf("load", null)));
    _ = try d.pick("delete");
    _ = try d.answer(false);
    try t.expect(folder.os.exists(cut));
    _ = try d.pick("delete");
    _ = try d.answer(true);
    try t.expect(!folder.os.exists(cut));
    try d.expectClean();
}

test "belfry: a save over a slot asks, a save over a broken file replaces it, and the autosave is not a player's to write" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    const broken = try slotPath(&folder, "6.fslot");
    defer t.allocator.free(broken);
    try folder.os.createDirPath(std.fs.path.dirname(broken).?);
    try folder.os.writeFile(broken, "junk");
    // Alone, it is not a save to continue from.
    try d.wait(1);
    try t.expectEqual(1, d.menus.saves.row_count);
    try t.expectEqual(null, d.menus.saves.latest());
    try t.expectEqual(null, d.boundsOf(d.idOf("latest", null)));
    try put(&folder, d, 0, "", &driver.base);
    try put(&folder, d, 5, "Keep my name", &driver.base);
    d.phase = .paused;
    try d.wait(2);
    _ = try d.pick("saves");
    const s = &d.menus.saves;
    // The autosave, five, the broken six, and seven empty ones.
    try t.expectEqual(3 + 6, s.row_count);
    // Five first: No writes nothing.
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("save_here");
    try t.expect(try d.answer(false) == .none);
    try t.expect(!d.saver.busy());
    _ = try d.pick("save_here");
    try t.expect(try d.answer(true) == .save);
    try d.wait(3);
    try t.expectEqualStrings("Keep my name", s.listing.?.find(5).?.header.details.label);
    // The autosave can be loaded and deleted, and neither written nor named.
    _ = try d.pickRow("rows", 1, "slot");
    try t.expectEqual(saves.autosave_key, s.selected.?);
    for ([_][]const u8{ "save_here", "rename" }) |node| try t.expectEqual(null, d.boundsOf(d.idOf(node, null)));
    // The broken file is replaced only after its own question.
    _ = try d.pickRow("rows", 2, "slot");
    _ = try d.pick("save_here");
    try t.expect(d.shows("Replace the file this slot holds?"));
    try t.expect(try d.answer(true) == .save);
    try d.wait(3);
    try t.expectEqual(null, s.listing.?.find(6).?.problem);
    try d.expectClean();
}

test "belfry: a write that fails is said, and the slot is listed as it was" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    d.slots.?.options.persist = false;
    d.phase = .paused;
    try d.wait(2);
    _ = try d.pick("saves");
    _ = try d.pickRow("rows", 0, "slot");
    try t.expect(try d.pick("save_here") == .save);
    try d.wait(3);
    try t.expect(d.shows("This run may not write saves."));
    try t.expectEqual(0, d.menus.saves.listing.?.entries.len);
    try d.expectClean();
}

test "belfry: a saver waits for its picture, gives up on one that never comes, and finishes on the way out" {
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    var slots = try app.Slots.init(t.allocator, folder.os, folder.data_dir, .{});
    defer slots.deinit();
    var saver: save_screen.Saver = .init(t.allocator);
    defer saver.deinit();
    var pixels: [2 * 2 * 4]u8 = @splat(9);
    try saver.start(1, .{ .label = "A" }, "world");
    try t.expect(saver.busy() and saver.wantsPicture());
    try t.expectError(error.Busy, saver.start(2, .{}, "world"));
    saver.update(&slots, .pending);
    try t.expect(saver.wantsPicture());
    saver.update(&slots, .{ .picture = .{ .image = .{ .width = 2, .height = 2, .pixels = &pixels }, .frame = 1 } });
    try t.expect(!saver.busy());
    var picture = (try slots.readPicture(t.allocator, 1)).?;
    defer picture.deinit();
    try t.expectEqualSlices(u8, &pixels, picture.picture.pixels);

    try saver.start(2, .{ .label = "B" }, "world");
    for (0..200) |_| saver.update(&slots, .idle);
    try t.expect(!saver.busy());
    try t.expectEqual(null, try slots.readPicture(t.allocator, 2));

    try saver.start(3, .{ .label = "C" }, "world");
    saver.finish(&slots);
    var third = try slots.read(t.allocator, 3);
    defer third.deinit();
    try t.expectEqualStrings("world", third.save);

    // What cannot be written at all is an answer too, and leaves nothing under way.
    try saver.start(saves.max_slots, .{}, "world");
    saver.update(&slots, .{ .no_picture = .no_frame });
    try t.expect(!saver.busy() and saver.settled);
    try t.expectEqualStrings("save_error.failed", saver.failure.?);
}

test "belfry: pictures are read one a frame, no more than the cache holds, and a newer save is read again" {
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    var slots = try app.Slots.init(t.allocator, folder.os, folder.data_dir, .{});
    defer slots.deinit();
    const pixels: [4]u8 = @splat(1);
    for (0..20) |key| try slots.write(@intCast(key), .{}, .{ .width = 1, .height = 1, .pixels = &pixels }, "world");
    var fake: driver.FakeTextures = .{};
    var pictures: save_screen.Pictures = .{};
    for (0..20) |key| {
        try t.expectEqual(null, pictures.source(@intCast(key), 7));
        // A second miss in the frame waits its turn.
        _ = pictures.source(@intCast((key + 1) % 20), 7);
        pictures.update(t.allocator, &slots, fake.textures());
        try t.expectEqual(key + 1, fake.made);
        try t.expect(fake.made - fake.dropped <= save_screen.Pictures.capacity);
        try t.expect(pictures.source(@intCast(key), 7) != null);
    }
    // Saved again since: not the old picture.
    try t.expectEqual(null, pictures.source(19, 8));
    // A slot that is gone is tried once, and not each frame.
    try slots.remove(3);
    pictures.wanted = null;
    _ = pictures.source(3, 7);
    pictures.update(t.allocator, &slots, fake.textures());
    try t.expectEqual(null, pictures.source(3, 7));
    try t.expectEqual(null, pictures.wanted);
    pictures.deinit(fake.textures());
    try t.expectEqual(fake.made, fake.dropped);
}

test "belfry: a save made with other mods asks, loads anyway, or waits with its mods for the next start" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    try folder.standardMods();
    try folder.seed(1, .{ .name = "Mine", .enabled = &.{"night:content"} });
    const set = try folder.open(1);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, set);
    const running = driver.base ++ [_]save_screen.Package{driver.package("night:content", 1)};
    d.packages = &running;
    const then = driver.base ++ [_]save_screen.Package{ driver.package("rug:content", 1), driver.package("lost:content", 3) };
    try put(&folder, d, 1, "Mine alone", &running);
    try put(&folder, d, 2, "Theirs", &then);
    d.phase = .caught;
    try d.wait(2);
    // The newest is the other mods': it asks, by what is missing, added and not installed.
    try t.expect(try d.pick("latest") == .none);
    try t.expectEqual(.other_mods, d.current());
    try t.expect(d.ctx.focus == d.idOf("back", null));
    try t.expect(d.shows("Rug 1: not loaded now") and d.shows("lost:content 3: not installed") and d.shows("Night 1: loaded now"));
    try t.expect(d.shows(folder.mods[0..20]));
    _ = try d.pad(.east);
    try t.expectEqual(null, d.loaded);
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("load");
    _ = try d.pick("load_anyway");
    try t.expectEqual(2, d.loaded.?);

    // Its mods: a profile of them in the save's order, applied, and the slot to open.
    d.phase = .title;
    try d.wait(2);
    _ = try d.pick("latest");
    try t.expect(try d.pick("with_mods") == .mods_applied);
    try t.expectEqual(2, d.applied.?.slot.?);
    try t.expect(try d.pick("quit_now") == .quit);
    const next = try folder.open(d.applied.?.profile);
    defer folder.close(next);
    try t.expect(next.isEnabled(.fromString("rug:content")) and next.isEnabled(.fromString("lost:content")));
    try t.expect(!next.isEnabled(.fromString("night:content")));

    // The next start opens it by the same path. A save of what is running is not asked about.
    d.mods = next;
    defer d.mods = null;
    const snapshot: platform.InputSnapshot = .{};
    try t.expectEqual(1, (try d.menus.openSave(try d.view(&snapshot), 1)).load);
    var slot = d.menus.saves.takeSlot().?;
    slot.deinit();
    try t.expect(try d.menus.openSave(try d.view(&snapshot), 2) == .none);
    try d.wait(1);
    try t.expectEqual(.other_mods, d.current());
    // One that is gone is said, and the player is left on the list.
    try t.expect(try d.menus.openSave(try d.view(&snapshot), 40) == .none);
    try d.wait(1);
    try t.expect(d.shows("That save is gone."));
    try d.expectClean();
}

test "belfry: a save's mods come from the save and not from the header beside it" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    // The header claims the belfry alone; the save inside was made with a mod.
    const made = driver.base ++ [_]save_screen.Package{driver.package("night:content", 1)};
    const bytes = try folder.saveOf(&made);
    defer t.allocator.free(bytes);
    try d.slots.?.write(1, .{ .label = "Liar", .packages = &driver.base }, null, bytes);
    // And one that is no save at all inside a sound slot.
    try d.slots.?.write(2, .{ .label = "Hollow", .packages = &driver.base }, null, "not a world");
    try d.wait(1);
    const snapshot: platform.InputSnapshot = .{};
    try t.expect(try d.menus.openSave(try d.view(&snapshot), 1) == .none);
    try d.wait(1);
    try t.expect(d.shows("night:content 1: not installed"));
    try t.expect(try d.menus.openSave(try d.view(&snapshot), 2) == .none);
    try d.wait(1);
    try t.expect(d.shows("The game inside this save is damaged."));
}

test "belfry: a name is typed, and one with nothing in it is refused" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    try put(&folder, d, 1, "ab", &driver.base);
    try d.wait(1);
    _ = try d.pick("saves");
    _ = try d.pickRow("rows", 0, "slot");
    _ = try d.pick("rename");
    _ = try d.click(d.idOf("name", null));
    // Backspace is Back in a menu, and here it erases; a letter bound to a menu action types.
    _ = try d.key(.end, "");
    _ = try d.key(.backspace, "");
    try t.expectEqual(.rename, d.current());
    _ = try d.key(.backspace, "");
    try t.expectEqualStrings("", d.menus.saves.edit.name());
    _ = try d.click(d.idOf("done", null));
    try t.expect(d.shows("That name cannot be used."));
    _ = try d.click(d.idOf("name", null));
    _ = try d.key(.z, "ż");
    _ = try d.key(.enter, "");
    _ = try d.click(d.idOf("done", null));
    try t.expectEqual(.saves, d.current());
    try t.expectEqualStrings("ż", d.menus.saves.listing.?.find(1).?.header.details.label);
}

// -- mods ------------------------------------------------------------------------------

test "belfry: mods are turned on, ordered and allowed, applied for the next start, and say so" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    try folder.standardMods();
    const gull = core.ContentId.fromString("gull:content");
    const night = core.ContentId.fromString("night:content");
    const rug = core.ContentId.fromString("rug:content");
    const set = try folder.open(null);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, set);
    try d.wait(1);
    _ = try d.pick("mods");
    try d.wait(1);
    try t.expect(d.shows("These are the mods loaded now."));
    // Off, by name: Gull, Needy, Night, Rug, Wisp. Needy's turn shows what is wrong with it.
    _ = try d.pickRow("rows", 1, "enabled");
    try t.expect(d.shows("needs another mod, which is not installed"));
    try t.expect(d.shows("Not applied yet."));
    // Turned off again, it goes back among the rest.
    _ = try d.pickRow("rows", 0, "enabled");
    try t.expectEqual(0, set.pending().len);
    _ = try d.pickRow("rows", 2, "enabled");
    _ = try d.pickRow("rows", 3, "enabled");
    try t.expectEqualDeep(@as([]const core.ContentId, &.{ night, rug }), set.pending());
    // Rug wins the floor; moved earlier, Night does.
    _ = try d.pick("conflicts");
    try t.expect(d.shows("belfry:floor: Rug is used, over"));
    _ = try d.pick("back");
    _ = try d.pickRow("rows", 1, "mod");
    _ = try d.pick("earlier");
    try t.expectEqualDeep(@as([]const core.ContentId, &.{ rug, night }), set.pending());
    try t.expect(d.ctx.focus == d.idOf("later", null));
    _ = try d.pick("back");
    // Gull's page: its code beside what it wants, neither allowed until said.
    _ = try d.pickRow("rows", 2, "enabled");
    try t.expect(d.shows("Has questions for you"));
    _ = try d.pickRow("rows", 2, "mod");
    try t.expect(d.shows("Run its own program code: not allowed") and d.shows("move the camera: not asked yet"));
    try t.expect(d.shows("time_travel"));
    _ = try d.pick("native");
    _ = try d.pickRow("grants", 0, "grant");
    try t.expect(set.consented(gull, 1) and set.answer(gull, 1).?.allowed.contains(.camera));
    _ = try d.pick("back");
    // Leaving with changes asks, and No stays.
    try t.expect(try d.pick("back") == .none);
    _ = try d.answer(false);
    try t.expect(try d.pick("apply") == .mods_applied);
    try t.expect(d.shows("The mods change at the next start."));
    // This start runs what it started with.
    try t.expectEqual(2, set.loaded().?.order.len);
    _ = try d.pick("back");
    try t.expectEqual(.title, d.current());

    const next = try folder.open(d.applied.?.profile);
    defer folder.close(next);
    try t.expectEqualDeep(@as([]const core.ContentId, &.{ rug, night, gull }), next.pending());
    try t.expect(next.allowsNative(gull) and next.grantsFor(gull).contains(.camera));
    try d.expectClean();
}

test "belfry: profiles are made, chosen and deleted, and the one the next start uses is not" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    try folder.standardMods();
    try folder.seed(1, .{ .name = "First", .enabled = &.{"night:content"} });
    try folder.seed(2, .{ .name = "Second", .enabled = &.{"rug:content"} });
    const set = try folder.open(1);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, set);
    try d.wait(1);
    _ = try d.pick("mods");
    try d.wait(1);
    // Refused, and what was half changed on it stands.
    try set.setEnabled(.fromString("wisp:content"), true);
    _ = try d.pick("delete");
    _ = try d.answer(true);
    try t.expect(d.shows("This profile is in use."));
    try t.expect(set.isEnabled(.fromString("wisp:content")));
    try t.expectEqual(2, set.profileList().len);
    // The second, from the list.
    _ = try d.pick("profile");
    _ = try d.pad(.dpad_down);
    _ = try d.pad(.south);
    try t.expectEqual(2, set.pendingProfile().?);
    try t.expect(set.isEnabled(.fromString("rug:content")));
    _ = try d.pick("delete");
    _ = try d.answer(true);
    try t.expectEqual(1, set.profileList().len);
    try t.expectEqual(1, set.pendingProfile().?);
    _ = try d.pick("copy");
    try t.expectEqual(2, set.pendingProfile().?);
    try t.expect(d.shows("First copy"));
    // Undone: back to the profile that is saved.
    _ = try d.pick("revert");
    try t.expectEqual(1, set.pendingProfile().?);
    try d.expectClean();
}

test "belfry: with no mods installed the screen says where they go" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const set = try folder.open(null);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, set);
    try d.wait(1);
    _ = try d.pick("mods");
    try t.expect(d.shows("No mods are installed.") and d.shows(folder.mods));
    _ = try d.pick("back");
    try d.expectClean();
}

test "belfry: a screen a mod took away can still be left, and a question that cannot be asked allows nothing" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    try folder.standardMods();
    try folder.seed(1, .{ .name = "Mine", .enabled = &.{ "gull:content", "wisp:content" } });
    const set = try folder.open(1);
    defer folder.close(set);
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, set);
    for ([_]kit.Name{ .question, .options }) |name| d.menus.layouts.held.set(name, .init(.fromString("belfry:layouts.gone")));
    try t.expect(try d.menus.startQuestions(set));
    try d.wait(1);
    try t.expect(d.asked);
    try t.expect(!set.allowsNative(.fromString("gull:content")));
    try t.expectEqual(0, set.grantsFor(.fromString("wisp:content")).count());
    try d.wait(1);
    _ = try d.pick("options");
    try t.expectEqual(.options, d.current());
    _ = try d.pad(.east);
    try t.expectEqual(.title, d.current());
}

test "belfry: a pad reaches the last of more saves than the window shows, and the first again" {
    if (comptime !options.available) return error.SkipZigTest;
    var folder = try Folder.init(t.allocator);
    defer folder.deinit();
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try d.attach(&folder, null);
    for (0..20) |key| try put(&folder, d, @intCast(key), "Night", &driver.base);
    try d.wait(1);
    _ = try d.pick("saves");
    try d.wait(1);
    const s = &d.menus.saves;
    try t.expect(s.list.page > 3 and s.list.page < 20);
    try d.walk(d.idOf("slot", .{ "rows", 0 }));
    for (0..19) |i| {
        try t.expectEqual(s.rows[i].key, s.selected.?);
        _ = try d.pad(.dpad_down);
    }
    try t.expectEqual(s.rows[19].key, s.selected.?);
    try t.expect(d.shows("of 20"));
    for (0..19) |_| _ = try d.pad(.dpad_up);
    try t.expectEqual(s.rows[0].key, s.selected.?);
    try t.expectEqual(0, s.list.first);
    // The wheel moves the window and leaves the choice.
    d.pointer = .init(300, 300);
    var wheel: platform.InputSnapshot = .{};
    wheel.mouse.wheel = .init(0, -1);
    _ = try d.step(wheel, &.{});
    try t.expectEqual(1, s.list.first);
    try d.expectClean();
}
