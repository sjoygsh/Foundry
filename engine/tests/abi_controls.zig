//! M48 Step 11: a mod's contexts, its changes to the player's bindings, a pad's motors and the audio
//! outputs (`public-api-v10.md` §11), over a real engine on the null backends with a user directory
//! of its own. The exit is C's: its rebinding is in the player's file with the grant, and nothing is
//! written without it.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const audio = @import("audio");
const core = @import("core");
const data = @import("data");
const input = @import("input");
const mod = @import("mod");
const platform = @import("platform");
const rhi = @import("rhi");

const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const id = core.ContentId.fromString;
const c = abi.controls_types;
const Engine = app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device);
const Mixer = audio.MixerOf(platform.null_backend.Platform);
const Host = abi.HostWithMixer(Engine, Mixer);
const api = abi.TableOf(Host).v10;
const Change = c.BindingChange;
const Binding = abi.input.Binding;

const game =
    \\foundry:input_context g:context.walk { priority 10 }
    \\foundry:input_context g:context.menu { priority 20 blocks true }
    \\foundry:input_context g:context.fly { priority 5 }
    \\foundry:input_action g:action.jump { kind "button" contexts [ g:context.walk ] bindings [ { source "key.space" } { source "pad.south" } ] }
    \\foundry:input_action g:action.use { kind "button" contexts [ g:context.walk ] bindings [ { source "key.e" } { source "pad.left_trigger" threshold 0.25 } ] }
    \\foundry:input_action g:action.duck { kind "button" contexts [ g:context.walk ] bindings [ { source "key.space" } ] }
    \\foundry:input_action g:action.accept { kind "button" contexts [ g:context.menu ] bindings [ { source "key.enter" } ] }
    \\foundry:input_action g:action.move { kind "vector" contexts [ g:context.walk ] bindings [ { source "pad.left_stick" } ] }
    \\foundry:input_action g:action.pause { kind "button" rebindable false contexts [ g:context.walk ] bindings [ { source "key.escape" } ] }
    \\
;

/// The mod's own, and its version of one of the game's contexts.
const spells =
    \\foundry:input_context a:context.spells { priority 30 }
    \\foundry:input_context g:context.fly { priority 6 }
    \\foundry:input_action a:action.cast { kind "button" contexts [ a:context.spells ] bindings [ { source "key.q" } ] }
    \\
;

/// Contexts enough to fill what may be on at once.
const many = blk: {
    var out: []const u8 = "";
    for (0..8) |i| out = out ++ std.fmt.comptimePrint("foundry:input_context a:context.n{d} {{ priority {d} }}\n", .{ i, i });
    break :blk out;
};

const all_grants: mod.GrantSet = .initMany(&.{ .input_contexts, .bindings, .rumble, .audio_outputs });

fn policyFor(_: ?*anyopaque, who: core.ContentId) abi.Policy {
    return if (who.eql(id("a:mod")) or who.eql(id("c:mod"))) .{ .grants = all_grants } else .{};
}

/// `a:mod` and `c:mod` are granted everything here, and `b:mod` nothing.
const Fixture = struct {
    tmp: t.TmpDir,
    path: [std.Io.Dir.max_path_bytes]u8 = undefined,
    dir: []const u8 = "",
    env: [3]platform.os.EnvVar = undefined,
    os: *platform.Os = undefined,
    engine: *Engine = undefined,
    mixer: *Mixer = undefined,
    sources: app.InputSources = undefined,
    host: Host = .{},
    a: abi.Mod = .none,
    b: abi.Mod = .none,
    other: abi.Mod = .none,

    fn init() !*Fixture {
        const f = try t.allocator.create(Fixture);
        errdefer t.allocator.destroy(f);
        f.* = .{ .tmp = t.tmpDir(.{}) };
        errdefer f.tmp.cleanup();
        f.dir = f.path[0..try f.tmp.dir.realPath(t.io, &f.path)];
        for (&f.env, [_][]const u8{ "HOME", "XDG_DATA_HOME", "APPDATA" }) |*slot, name| slot.* = .{ .name = name, .value = f.dir };
        f.os = try platform.Os.init(t.allocator, .{ .env = &f.env, .app_name = "abi-controls" });
        errdefer f.os.deinit();
        try f.writePackage("g:content", "game.fpk", game);
        try f.writePackage("a:mod", "mod.fpk", spells ++ many);
        try f.start(true);
        return f;
    }

    fn start(f: *Fixture, persist: bool) !void {
        f.engine = try Engine.init(t.allocator, .{
            .headless = true,
            .env = &f.env,
            .app_name = "abi-controls",
            .content_dir = f.dir,
            .content = &.{ .{ .file = "game.fpk", .root = "." }, .{ .file = "mod.fpk", .root = "." } },
            .input = .{ .persist_bindings = persist },
            .log_capture = null,
        });
        errdefer f.engine.deinit();
        f.mixer = try Mixer.init(t.allocator, f.engine.platform, &f.engine.assets, .{});
        f.sources = f.engine.inputSources();
        f.host = .{ .engine = f.engine, .mixer = f.mixer, .input = &f.sources, .policy = .{ .of = &policyFor } };
        f.host.bind();
        f.a = try f.host.issueMod(id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(id("b:mod"), "b:mod");
        f.other = try f.host.issueMod(id("c:mod"), "c:mod");
        try f.engine.actions.enable(id("g:context.walk"));
    }

    fn stop(f: *Fixture) void {
        f.host.unbind();
        f.mixer.shutdown();
        f.mixer.deinit();
        f.engine.deinit();
    }

    fn restart(f: *Fixture, persist: bool) !void {
        f.stop();
        try f.start(persist);
    }

    fn deinit(f: *Fixture) void {
        f.stop();
        f.os.deinit();
        f.tmp.cleanup();
        t.allocator.destroy(f);
    }

    fn writePackage(f: *Fixture, name: []const u8, file: []const u8, source: []const u8) !void {
        const gpa = t.allocator;
        var registry: data.Registry = .init(gpa, .default);
        defer registry.deinit(gpa);
        try input.schemas.registerAll(gpa, &registry);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        var doc = try data.parser.parse(gpa, file, source, .{ .namespace = name[0..1] }, &diags);
        defer doc.deinit(gpa);
        var package = try data.check.Package.init(gpa, name, 1, .default);
        defer package.deinit(gpa);
        try package.addDocument(gpa, &doc, &registry, &diags);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try data.fpk.write(gpa, &package, &registry, &bytes);
        const path = try platform.os.joinPath(gpa, &.{ f.dir, file });
        defer gpa.free(path);
        try f.os.writeFile(path, bytes.items);
    }

    /// The player's bindings on disk, or null when nothing has been written.
    fn saved(f: *Fixture) !?[]u8 {
        const root = try f.os.userDataDirAlloc(t.allocator);
        defer t.allocator.free(root);
        const path = try platform.os.joinPath(t.allocator, &.{ root, app.input_bindings.leaf });
        defer t.allocator.free(path);
        return f.os.readFile(t.allocator, path, 1 << 20) catch null;
    }

    fn filed(f: *Fixture, want: []const u8) !bool {
        const bytes = try f.saved() orelse return false;
        defer t.allocator.free(bytes);
        return std.mem.indexOf(u8, bytes, want) != null;
    }

    fn frame(f: *Fixture) void {
        f.engine.beginFrame();
        while (f.engine.nextStep()) |_| {}
        f.engine.endFrame();
    }

    fn on(f: *Fixture, context: []const u8) bool {
        return f.engine.actions.isEnabled(id(context));
    }

    /// Runs `update` as a system of `who`'s, as a world would.
    fn inSystem(f: *Fixture, who: abi.Mod, update: *const fn (?*anyopaque, ?*const abi.Step) callconv(.c) void) !void {
        const slot = f.host.openSystem(who, .{ .name = .from("a:ask"), .ctx = null, .update = update }).?;
        defer f.host.closeSystem(slot);
        Host.systemUpdate(slot, undefined, .{ .tick = 0, .delta = .{ .ns = 1 } });
    }

    /// How many bindings an action has now, and its first's source.
    fn bound(f: *Fixture, action: []const u8, buf: *[input.source.max_name]u8) struct { usize, []const u8 } {
        const bindings = f.engine.inputMap().action(id(action)).?.bindings();
        return .{ bindings.len, if (bindings.len == 0) "" else bindings[0].source.name(buf) };
    }
};

fn key(source: []const u8) Binding {
    return .{ .source = .from(source), .scale = 1, .threshold = 0.5, .deadzone = 0.15 };
}

test "abi_controls: a C mod's rebinding is in the player's file with the grant, and nothing is written without it" {
    for ([_][]const u8{ "a:mod", "b:mod" }, [_]bool{ true, false }) |who, granted| {
        const f = try Fixture.init();
        defer f.deinit();
        const want: R = if (granted) .ok else .refused;
        const pad = (try f.engine.platform.connectGamepad(1, .{})).?;
        _ = try f.engine.platform.addOutput("Speakers", true);
        const phones = (try f.engine.platform.addOutput("Headphones", false)).?;
        f.frame();
        {
            var diags: data.Diagnostics = .init(t.allocator, .default);
            defer diags.deinit(t.allocator);
            var loader = abi.NativeLoaderOf(Host).init(t.allocator, &f.host);
            defer loader.deinit();
            const name = try abi.libraryFileNameAlloc(t.allocator, "controls_client");
            defer t.allocator.free(name);
            const bytes = try f.os.readFile(t.allocator, options.controls_client_path, 64 << 20);
            defer t.allocator.free(bytes);
            const path = try platform.os.joinPath(t.allocator, &.{ f.dir, "native", name });
            defer t.allocator.free(path);
            try f.os.createDirPath(std.fs.path.dirname(path).?);
            try f.os.writeFile(path, bytes);
            try loader.load(&.{.{ .id = id(who), .name = who, .base_dir = f.dir, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "controls_client" }}, &diags);
            const item = &loader.loaded.items[0];
            const Switch = *const fn (abi.Bool) callconv(.c) R;
            const Call = *const fn () callconv(.c) R;
            const own = item.library.symbol(Switch, "controls_client_own").?;
            const games = item.library.symbol(Switch, "controls_client_games").?;
            const rebind = item.library.symbol(*const fn (*i32) callconv(.c) R, "controls_client_rebind").?;
            const reset = item.library.symbol(Call, "controls_client_reset").?;
            const buzz = item.library.symbol(Call, "controls_client_buzz").?;
            const listen = item.library.symbol(*const fn ([*:0]const u8) callconv(.c) R, "controls_client_listen").?;
            const scope = f.host.enterCaller(item.self);
            defer scope.restore();

            // `b:mod` did not bring the spells, so they are not its own either.
            try t.expectEqual(want, own(1));
            try t.expectEqual(want, games(0));
            try t.expectEqual(granted, f.on("a:context.spells"));
            try t.expectEqual(!granted, f.on("g:context.walk"));

            var saved: i32 = -1;
            try t.expectEqual(want, reset());
            try t.expect(try f.saved() == null); // there was nothing to take back
            try t.expectEqual(want, rebind(&saved));
            try t.expectEqual(if (granted) c.bindings_saved else -1, saved);
            try t.expectEqual(granted, try f.filed("key.k"));
            if (!granted) try t.expect(try f.saved() == null);

            try t.expectEqual(want, buzz());
            try t.expectEqual(granted, f.engine.platform.lastRumble(pad) != null);
            try t.expectEqual(want, listen("Headphones"));
            try t.expectEqual(if (granted) phones else null, f.mixer.output());
        }
        // It has gone, and so has what it changed for itself.
        try t.expect(f.on("g:context.walk") and !f.on("a:context.spells"));
        try t.expectEqual(@as(?platform.OutputId, null), f.mixer.output());
        if (granted) try t.expectEqual(@as(f32, 0), f.engine.platform.lastRumble(pad).?.high);

        // The player's file is the player's, and the next run starts with it.
        try f.restart(true);
        var buf: [input.source.max_name]u8 = undefined;
        const count, const first = f.bound("g:action.jump", &buf);
        try t.expectEqual(@as(usize, if (granted) 3 else 2), count);
        try t.expectEqualStrings("key.space", first);
    }
}

test "abi_controls: a context is its first package's, and one that is another's takes the grant" {
    const f = try Fixture.init();
    defer f.deinit();
    // The mod itself, with no grant at all.
    f.host.mods[f.a.unwrap(core.Handle(Host.ModSlot)).index].policy = .{};
    var scope = f.host.enterCaller(f.a);
    try t.expectEqual(R.ok, api.input_context_set(f.a, id("a:context.spells"), 1));
    try t.expect(f.on("a:context.spells"));
    try t.expectEqual(R.refused, api.input_context_set(f.a, id("g:context.menu"), 1));
    // Its record of the game's context is the one in force, and the context is still the game's.
    try t.expectEqual(@as(i32, 6), f.engine.inputMap().context(id("g:context.fly")).?.priority);
    try t.expectEqual(R.refused, api.input_context_set(f.a, id("g:context.fly"), 1));
    try t.expectEqual(R.not_found, api.input_context_set(f.a, id("a:context.none"), 1));
    try t.expectEqual(R.not_found, api.input_context_set(f.a, id("a:action.cast"), 1));
    try t.expectEqual(R.invalid_argument, api.input_context_set(f.a, .none, 1));
    try t.expectEqual(R.refused, api.input_context_set(f.b, id("a:context.spells"), 1));
    try t.expectEqual(R.refused, api.input_context_set(.none, id("a:context.spells"), 1));

    // Eight on, and the game's walk is one.
    for (0..6) |i| {
        var buf: [16]u8 = undefined;
        try t.expectEqual(R.ok, api.input_context_set(f.a, id(try std.fmt.bufPrint(&buf, "a:context.n{d}", .{i})), 1));
    }
    try t.expectEqual(R.limit, api.input_context_set(f.a, id("a:context.n6"), 1));
    try t.expectEqual(R.ok, api.input_context_set(f.a, id("a:context.n5"), 1)); // on already
    try t.expectEqual(R.ok, api.input_context_set(f.a, id("a:context.n5"), 0));
    try t.expectEqual(R.ok, api.input_context_set(f.a, id("a:context.n6"), 1));
    scope.restore();

    // The application's client has no package, so nothing is its own.
    try t.expectEqual(R.refused, api.input_context_set(.none, id("a:context.spells"), 1));
    f.host.client_policy.grants.insert(.input_contexts);
    try t.expectEqual(R.ok, api.input_context_set(.none, id("a:context.spells"), 0));
    try t.expect(!f.on("a:context.spells"));

    f.host.refuseMod(f.a);
    try t.expectEqual(@as(usize, 1), f.engine.actions.enabled().len);
    try t.expect(f.on("g:context.walk"));
}

test "abi_controls: a context goes back to what the host had, unless the host has changed it since" {
    const f = try Fixture.init();
    defer f.deinit();
    const walk = id("g:context.walk");
    const menu = id("g:context.menu");
    const fly = id("g:context.fly");
    const actions = &f.engine.actions;
    const Ask = struct {
        fn set(fx: *Fixture, who: abi.Mod, context: core.ContentId, on: abi.Bool) !void {
            const scope = fx.host.enterCaller(who);
            defer scope.restore();
            try t.expectEqual(R.ok, api.input_context_set(who, context, on));
        }
    };

    // The last to ask has it, and what comes back is the host's and not the first mod's.
    try Ask.set(f, f.a, walk, 0);
    try Ask.set(f, f.other, walk, 0);
    f.host.endHoldsOf(f.a);
    try t.expect(!f.on("g:context.walk"));
    f.host.endHoldsOf(f.other);
    try t.expect(f.on("g:context.walk"));

    // One mod's change undone by another leaves nothing to put back.
    try Ask.set(f, f.a, menu, 1);
    try Ask.set(f, f.other, menu, 0);
    try actions.enable(menu);
    f.host.endHoldsOf(f.a);
    f.host.endHoldsOf(f.other);
    try t.expect(f.on("g:context.menu"));

    // The host's own word since is the last word.
    try Ask.set(f, f.a, menu, 0);
    try Ask.set(f, f.a, fly, 1);
    try actions.enable(menu);
    actions.disable(fly);
    try Ask.set(f, f.a, fly, 1);
    f.host.endHoldsOf(f.a);
    try t.expect(f.on("g:context.menu") and !f.on("g:context.fly"));

    // Something the host had on already is not the mod's to take off.
    try Ask.set(f, f.a, menu, 1);
    f.host.endHoldsOf(f.a);
    try t.expect(f.on("g:context.menu"));

    // Full of the mod's, the host's own still finds its place again.
    try Ask.set(f, f.a, walk, 0);
    try Ask.set(f, f.a, menu, 0);
    for (0..8) |i| {
        var buf: [16]u8 = undefined;
        try Ask.set(f, f.a, id(try std.fmt.bufPrint(&buf, "a:context.n{d}", .{i})), 1);
    }
    f.host.endHoldsOf(f.a);
    try t.expectEqual(@as(usize, 2), actions.enabled().len);
    try t.expect(f.on("g:context.walk") and f.on("g:context.menu"));

    // And with the host going, everybody's.
    try Ask.set(f, f.a, walk, 0);
    f.host.client_policy.grants.insert(.input_contexts);
    try t.expectEqual(R.ok, api.input_context_set(.none, fly, 1));
    f.host.unbind();
    try t.expect(f.on("g:context.walk") and !f.on("g:context.fly"));
}

test "abi_controls: a binding is refused for each thing wrong with it, and nothing is changed" {
    const f = try Fixture.init();
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    const use = id("g:action.use");
    const good = key("key.k");
    var change: Change = .{ .saved = 7 };

    const nan = std.math.nan(f32);
    var bad: [13]Binding = @splat(good);
    bad[0].source = .from("key.nothing");
    bad[1].source = .from("");
    bad[2].source = .{ .ptr = null, .len = 3 };
    bad[3].source = .from("pad.left_stick"); // a stick on a button
    bad[4].source = .from("mouse.motion");
    bad[5].axis = 2;
    bad[6].axis = -1;
    bad[7].scale = 0;
    bad[8].scale = nan;
    bad[9].threshold = 0;
    bad[10].threshold = 1.1;
    bad[11].deadzone = 0.96;
    bad[12].reserved[6] = 1;
    for (&bad) |*one| {
        // Before what clashes is looked at.
        const two = [_]Binding{ key("key.space"), one.* };
        try t.expectEqual(R.invalid_argument, api.input_binding_set(f.a, use, &two, 2, &change));
    }
    try t.expectEqual(R.invalid_argument, api.input_binding_set(f.a, use, null, 1, &change));
    try t.expectEqual(R.invalid_argument, api.input_binding_set(f.a, .none, @ptrCast(&good), 1, &change));
    try t.expectEqual(R.not_found, api.input_binding_set(f.a, id("g:action.none"), @ptrCast(&good), 1, &change));
    try t.expectEqual(R.refused, api.input_binding_set(f.a, id("g:action.pause"), @ptrCast(&good), 1, &change));
    try t.expectEqual(R.refused, api.input_binding_set(f.b, use, @ptrCast(&good), 1, &change));
    const nine: [9]Binding = @splat(good);
    try t.expectEqual(R.limit, api.input_binding_set(f.a, use, &nine, 9, &change));
    try t.expectEqual(R.invalid_argument, api.input_binding_clear(f.a, .none, &change));
    try t.expectEqual(R.not_found, api.input_binding_clear(f.a, id("g:action.none"), &change));
    try t.expectEqual(R.refused, api.input_binding_clear(f.a, id("g:action.pause"), &change));
    try t.expectEqual(@as(i32, 7), change.saved);
    var short: Change = .{ .size = 12 };
    try t.expectEqual(R.invalid_argument, api.input_binding_set(f.a, use, @ptrCast(&good), 1, &short));
    try t.expectEqual(R.invalid_argument, api.input_binding_clear(f.a, use, &short));

    // What another action reads beside it, by any name for the same thing. Not in a menu that hides it.
    try t.expectEqual(R.already_exists, api.input_binding_set(f.a, use, &[_]Binding{ good, key("key.space") }, 2, &change));
    const clashes = [_]core.ContentId{ id("g:action.jump"), id("g:action.duck") };
    try t.expect(change.conflict.eql(clashes[0]) or change.conflict.eql(clashes[1]));
    try t.expectEqual(c.bindings_unchanged, change.saved);
    try t.expectEqual(R.already_exists, api.input_binding_set(f.a, use, &[_]Binding{key("pad.left_x")}, 1, &change));
    try t.expect(change.conflict.eql(id("g:action.move")));
    try t.expectEqual(R.already_exists, api.input_binding_set(f.a, use, &[_]Binding{key("pad.left_x")}, 1, null));
    try t.expectEqual(@as(usize, 0), f.engine.bindings().slice().len);
    try t.expect(try f.saved() == null);

    // Jump and duck share Space already. That is no new conflict, for either.
    try t.expectEqual(R.ok, api.input_binding_set(f.a, id("g:action.jump"), &[_]Binding{ key("key.space"), good }, 2, &change));
    try t.expect(change.conflict.isNone());
    try t.expectEqual(R.already_exists, api.input_binding_set(f.a, use, @ptrCast(&good), 1, &change));
    try t.expect(change.conflict.eql(id("g:action.jump")));
    try t.expectEqual(R.ok, api.input_binding_set(f.a, id("g:action.accept"), @ptrCast(&good), 1, &change));
}

test "abi_controls: a change says what became of it, and one that changes nothing writes nothing" {
    const f = try Fixture.init();
    defer f.deinit();
    var scope = f.host.enterCaller(f.a);
    var buf: [input.source.max_name]u8 = undefined;
    const use = id("g:action.use");
    const cast = id("a:action.cast");
    var change: Change = .{};
    var asked = [_]Binding{ .{ .source = .from("pad.left_trigger"), .axis = 1, .scale = -2, .threshold = 0.75, .deadzone = 0.25, .overridden = 1 }, key("key.f") };
    try t.expectEqual(R.ok, api.input_binding_set(f.a, use, &asked, 2, &change));
    try t.expectEqual(c.bindings_saved, change.saved);
    const got = f.engine.inputMap().action(use).?.bindings();
    try t.expectEqual(input.Binding{ .source = .{ .pad_axis = .left_trigger }, .axis = .y, .scale = -2, .threshold = 0.75, .deadzone = 0.25 }, got[0]);
    try t.expectEqual(input.Binding{ .source = .{ .key = .f } }, got[1]);

    // Asked again, as every frame would: the file is not touched.
    const root = try f.os.userDataDirAlloc(t.allocator);
    defer t.allocator.free(root);
    const path = try platform.os.joinPath(t.allocator, &.{ root, app.input_bindings.leaf });
    defer t.allocator.free(path);
    const before = (try f.saved()).?;
    defer t.allocator.free(before);
    try f.os.deleteFileConfined(root, app.input_bindings.leaf);
    try t.expectEqual(R.ok, api.input_binding_set(f.a, use, &asked, 2, &change));
    try t.expectEqual(c.bindings_unchanged, change.saved);
    try t.expectEqual(R.ok, api.input_binding_clear(f.a, cast, &change));
    try t.expectEqual(c.bindings_unchanged, change.saved);
    try t.expect(try f.saved() == null);
    try f.os.writeFile(path, before);

    // One number is a change; so is one binding fewer. Others' overrides are kept, and nothing bound
    // is unbound.
    asked[1].threshold = 0.6;
    try t.expectEqual(R.ok, api.input_binding_set(f.a, use, &asked, 2, &change));
    try t.expectEqual(c.bindings_saved, change.saved);
    try t.expectEqual(R.ok, api.input_binding_set(f.a, use, &asked, 1, &change));
    try t.expectEqual(c.bindings_saved, change.saved);
    try t.expectEqual(R.ok, api.input_binding_set(f.a, cast, null, 0, null));
    try t.expectEqual(@as(usize, 0), f.bound("a:action.cast", &buf)[0]);
    try t.expectEqual(@as(usize, 1), f.bound("g:action.use", &buf)[0]);

    // Back to the content's, and the other stays.
    try t.expectEqual(R.ok, api.input_binding_clear(f.a, use, &change));
    try t.expectEqual(c.bindings_saved, change.saved);
    try t.expectEqualStrings("key.e", f.bound("g:action.use", &buf)[1]);
    try t.expectEqual(@as(usize, 0), f.bound("a:action.cast", &buf)[0]);

    // A run that writes nothing says so, and plays by it all the same.
    scope.restore();
    try f.restart(false);
    scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(@as(usize, 0), f.bound("a:action.cast", &buf)[0]);
    try t.expectEqual(R.ok, api.input_binding_set(f.a, use, &[_]Binding{key("key.g")}, 1, &change));
    try t.expectEqual(c.bindings_this_run, change.saved);
    try t.expectEqualStrings("key.g", f.bound("g:action.use", &buf)[1]);
    try t.expect(!try f.filed("key.g"));
}

test "abi_controls: a mod's rumble stops with it, and only its own" {
    const f = try Fixture.init();
    defer f.deinit();
    const plat = f.engine.platform;
    const pad = (try plat.connectGamepad(1, .{})).?;
    _ = (try plat.connectGamepad(2, .{ .rumble = false })).?;
    f.frame();
    const Rumble = @TypeOf(plat.lastRumble(pad).?);
    var scope = f.host.enterCaller(f.a);
    const nan = std.math.nan(f32);
    const Bad = struct { u32, f32, f32, u32, R };
    for ([_]Bad{
        .{ 4, 1, 1, 100, .invalid_argument },
        .{ std.math.maxInt(u32), 1, 1, 100, .invalid_argument },
        .{ 0, 1.1, 0, 100, .invalid_argument },
        .{ 0, 0, -0.1, 100, .invalid_argument },
        .{ 0, nan, 0, 100, .invalid_argument },
        .{ 0, 1, 1, 10_001, .invalid_argument },
        .{ 1, 1, 1, 100, .unsupported },
        .{ 2, 1, 1, 100, .not_found },
        .{ 2, nan, 1, 100, .invalid_argument },
    }) |bad| try t.expectEqual(bad[4], api.input_rumble(f.a, bad[0], bad[1], bad[2], bad[3]));
    try t.expectEqual(R.refused, api.input_rumble(f.b, 0, 1, 1, 100));
    try t.expect(plat.lastRumble(pad) == null);
    try t.expectEqual(R.ok, api.input_rumble(f.a, 0, 0.25, 0.5, 100));
    try t.expectEqual(Rumble{ .low = 0.25, .high = 0.5, .duration_ms = 100 }, plat.lastRumble(pad).?);
    scope.restore();
    scope = f.host.enterCaller(f.b);
    try t.expectEqual(R.refused, api.input_rumble(f.b, 0, 1, 1, 100));
    scope.restore();

    // Another mod going stops nothing; it going does.
    f.host.endHoldsOf(f.other);
    try t.expectEqual(@as(f32, 0.5), plat.lastRumble(pad).?.high);
    f.host.endHoldsOf(f.a);
    try t.expectEqual(@as(f32, 0), plat.lastRumble(pad).?.high);

    // One long over is not stopped: what runs now is the game's.
    scope = f.host.enterCaller(f.a);
    try t.expectEqual(R.ok, api.input_rumble(f.a, 0, 1, 1, 100));
    scope.restore();
    const from = f.engine.elapsed().ns;
    while (f.engine.elapsed().ns - from <= 100 * std.time.ns_per_ms) f.frame();
    try f.engine.setGamepadRumble(pad, 0.75, 0.75, 100);
    f.host.endHoldsOf(f.a);
    try t.expectEqual(@as(f32, 0.75), plat.lastRumble(pad).?.high);

    // Unplugged since the frame began, and unplugged while it runs.
    scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(R.ok, api.input_rumble(f.a, 0, 1, 1, 5_000));
    try plat.disconnectGamepad(1);
    try t.expectEqual(R.not_found, api.input_rumble(f.a, 0, 1, 1, 100));
    f.host.endHoldsOf(f.a);
}

test "abi_controls: an output is chosen from the caller's own count, and comes back when it goes" {
    const f = try Fixture.init();
    defer f.deinit();
    const plat = f.engine.platform;
    const none: ?platform.OutputId = null;
    var n: u32 = 9;
    var at: u32 = 9;
    var name: abi.Str = .empty;
    var scope = f.host.enterCaller(f.a);
    // A machine with none is an ordinary answer.
    try plat.removeOutput(plat.default_output.?);
    try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    try t.expectEqual([2]u32{ 0, c.output_default }, .{ n, at });
    try t.expectEqual(R.invalid_argument, api.audio_output_name(f.a, 0, &name));
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, c.output_default));

    const speakers = (try plat.addOutput("Speakers", true)).?;
    const phones = (try plat.addOutput("Headphones", false)).?;
    const screen = (try plat.addOutput("Screen", false)).?;
    try t.expectEqual(R.invalid_argument, api.audio_output_choose(f.a, 1)); // not counted yet
    try f.mixer.selectOutput(speakers); // the player's own choice
    try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    try t.expectEqual([2]u32{ 3, 0 }, .{ n, at });
    try t.expectEqual(R.ok, api.audio_output_name(f.a, 1, &name));
    try t.expectEqualStrings("Headphones", name.bytes().?);
    try t.expectEqual(R.invalid_argument, api.audio_output_name(f.a, 3, &name));
    try t.expectEqual(R.invalid_argument, api.audio_output_name(f.a, 1, null));
    try t.expectEqual(R.invalid_argument, api.audio_output_count(f.a, null, &at));
    try t.expectEqual(R.invalid_argument, api.audio_output_count(f.a, &n, null));
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, 1));
    try t.expectEqual(phones, f.mixer.output().?);
    scope.restore();

    // Nobody else's count is anybody's index, and without the grant there is none.
    scope = f.host.enterCaller(f.other);
    try t.expectEqual(R.invalid_argument, api.audio_output_name(f.other, 2, &name));
    try t.expectEqual(R.invalid_argument, api.audio_output_choose(f.other, 2));
    try t.expectEqual(R.ok, api.audio_output_count(f.other, &n, &at));
    try t.expectEqual([2]u32{ 3, 1 }, .{ n, at });
    try t.expectEqual(R.ok, api.audio_output_choose(f.other, 2));
    scope.restore();
    scope = f.host.enterCaller(f.b);
    try t.expectEqual(R.refused, api.audio_output_count(f.b, &n, &at));
    try t.expectEqual(R.refused, api.audio_output_name(f.b, 0, &name));
    try t.expectEqual(R.refused, api.audio_output_choose(f.b, c.output_default));
    scope.restore();

    // The first to go had been overtaken. What comes back is the player's, not the first mod's.
    f.host.endHoldsOf(f.a);
    try t.expectEqual(screen, f.mixer.output().?);
    try t.expectEqual(@as(?abi.Mod, f.other), f.host.controls.lister);
    f.host.endHoldsOf(f.other);
    try t.expectEqual(speakers, f.mixer.output().?);
    try t.expectEqual(@as(?abi.Mod, null), f.host.controls.lister);

    // Chosen by the player since: left alone. Unplugged since the count: refused, and nothing moves.
    scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, 1));
    try f.mixer.selectOutput(screen);
    f.host.endHoldsOf(f.a);
    try t.expectEqual(screen, f.mixer.output().?);
    // And that is what comes back, when the mod moves it again after the player has.
    try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, 1));
    try f.mixer.selectOutput(screen);
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, 1));
    f.host.endHoldsOf(f.a);
    try t.expectEqual(screen, f.mixer.output().?);
    try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    try plat.removeOutput(phones);
    try t.expectEqual(R.not_found, api.audio_output_choose(f.a, 1));
    try t.expectEqual(screen, f.mixer.output().?);

    // The player's own is unplugged by the time the mod goes: the system's, then.
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, 0));
    try plat.removeOutput(screen);
    f.host.endHoldsOf(f.a);
    try t.expectEqual(none, f.mixer.output());

    // Back to where the player was is no change to undo.
    try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, 0));
    try t.expectEqual(R.ok, api.audio_output_choose(f.a, c.output_default));
    try f.mixer.selectOutput(speakers);
    f.host.endHoldsOf(f.a);
    try t.expectEqual(speakers, f.mixer.output().?);
}

test "abi_controls: a system may switch a context or rumble, and not write a file or ask what is plugged in" {
    const f = try Fixture.init();
    defer f.deinit();
    _ = try f.engine.platform.connectGamepad(1, .{});
    _ = try f.engine.platform.addOutput("Speakers", true);
    f.frame();
    const Ask = struct {
        var who: abi.Mod = .none;
        var got: [7]R = undefined;
        fn update(_: ?*anyopaque, _: ?*const abi.Step) callconv(.c) void {
            var n: u32 = 0;
            var at: u32 = 0;
            var name: abi.Str = .empty;
            got = .{
                api.input_context_set(who, id("g:context.menu"), 1),
                api.input_rumble(who, 0, 1, 1, 100),
                api.input_binding_set(who, id("g:action.use"), &[_]Binding{key("key.k")}, 1, null),
                api.input_binding_clear(who, id("g:action.use"), null),
                api.audio_output_count(who, &n, &at),
                api.audio_output_name(who, 0, &name),
                api.audio_output_choose(who, c.output_default),
            };
        }
    };
    Ask.who = f.a;
    {
        const scope = f.host.enterCaller(f.a);
        defer scope.restore();
        var n: u32 = 0;
        var at: u32 = 0;
        try t.expectEqual(R.ok, api.audio_output_count(f.a, &n, &at));
    }
    try f.inSystem(f.a, Ask.update);
    try t.expectEqual([_]R{ .ok, .ok, .refused, .refused, .refused, .refused, .refused }, Ask.got);
    try t.expect(f.on("g:context.menu"));
    try t.expect(try f.saved() == null);
}

test "abi_controls: each call needs what it works on" {
    const f = try Fixture.init();
    defer f.deinit();
    f.host.client_policy.grants = all_grants;
    _ = try f.engine.platform.connectGamepad(1, .{});
    f.frame();
    const ask = struct {
        fn all(self: abi.Mod) [7]R {
            var n: u32 = 0;
            var at: u32 = 0;
            var name: abi.Str = .empty;
            return .{
                api.input_context_set(self, id("g:context.menu"), 1),
                api.input_rumble(self, 0, 1, 1, 100),
                api.input_binding_set(self, id("g:action.use"), &[_]Binding{key("key.k")}, 1, null),
                api.input_binding_clear(self, id("g:action.use"), null),
                api.audio_output_count(self, &n, &at),
                api.audio_output_name(self, 0, &name),
                api.audio_output_choose(self, c.output_default),
            };
        }
    }.all;
    const u: R = .unavailable;
    try t.expectEqual([_]R{ .ok, .ok, .ok, .ok, .ok, .ok, .ok }, ask(.none));
    f.host.mixer = null;
    try t.expectEqual([_]R{ .ok, .ok, .ok, .ok, u, u, u }, ask(.none));
    f.host.mixer = f.mixer;
    f.host.input = null;
    try t.expectEqual([_]R{ u, u, u, u, .ok, .ok, .ok }, ask(.none));
    f.host.input = &f.sources;
    f.host.engine = null;
    try t.expectEqual([_]R{ u, u, u, u, .ok, .ok, .ok }, ask(.none));
    f.host.engine = f.engine;

    // By a granted mod's name, from another that is granted as much; and by nobody's.
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    try t.expectEqual([_]R{.refused} ** 7, ask(f.other));
    try t.expectEqual([_]R{.refused} ** 7, ask(.none));
    try t.expectEqual([_]R{.invalid_handle} ** 7, ask(.{ .bits = 99 }));
}
