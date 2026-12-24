//! Runs the Lua examples of `docs/modding` (`docs/design/lua-3d.md` §15), which
//! `scripts/m49/guides.py` has written out as packages: `zig build script-guides -- <folder>`.
//!
//! The folder's `cases.txt` has a line for each, in fields parted by tabs: how to run it, the
//! package, the directory it is installed in, and the one that holds `core.fpk`. Each is loaded as a
//! game loads it: discovered, resolved, merged, and run by the manager in `whole_host.zig`'s host,
//! with the engine's own table, loaders and files. `results.txt` gets a line for each, in the same
//! order, and the lines a script logged above it.
//!
//! With no folder this is skipped. A test, since `whole_host.zig` allocates as one.

const std = @import("std");
const abi = @import("abi");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const identities = @import("identities");
const input = @import("input");
const mod = @import("mod");
const net = @import("net");
const platform = @import("platform");
const scene = @import("scene");
const script = @import("script");
const ui = @import("ui");
const models = @import("model_content.zig");
const render = @import("render3d");
const whole = @import("whole_host.zig");

const c = script.c;
const gpa = std.testing.allocator;
const id = core.ContentId.fromString;
const transport = platform.transport;
const Table = abi.TableOf(whole.Host);
const Whole = whole.Whole;

const How = enum {
    /// A package as a player installs it: once granted everything and once nothing, each time
    /// reloaded, saved and loaded as well.
    package,
    /// A few lines out of a page, put in a function: granted everything, for a second.
    fragment,
    /// A package that serves and joins: two hosts, one with each grant.
    pair,
};

/// The table's functions have no context, so what they add to is here.
var said: std.ArrayList(u8) = .empty;
var v2: c.FoundryApi_v2 = undefined;

fn getApi(version: u32) callconv(.c) ?*const anyopaque {
    const real = Table.getApi(version) orelse return null;
    if (version != 2) return real;
    v2 = @as(*const c.FoundryApi_v2, @ptrCast(@alignCast(real))).*;
    v2.log_write = &log;
    return &v2;
}

/// Kept for the page's author to read, and not in the test runner's own log, which counts an error.
fn log(_: c.FoundryMod, _: i32, text: c.FoundryStr) callconv(.c) c.FoundryResult {
    said.print(gpa, "\t{s}\n", .{text.ptr[0..@intCast(text.len)]}) catch return c.FOUNDRY_ERR_OUT_OF_MEMORY;
    return c.FOUNDRY_OK;
}

const everything: abi.PolicySource = .{ .of = &struct {
    fn of(_: ?*anyopaque, _: core.ContentId) abi.Policy {
        return .{ .grants = .initFull() };
    }
}.of };

/// The component types the 2D sandbox registers, that a page's script spawns.
const Transform = struct {
    pub const component = "sandbox:transform";
    x: f32 = 0,
    y: f32 = 0,
    rotation: f32 = 0,
};
const Visual = struct {
    pub const component = "sandbox:visual";
    size: f32 = 16,
    cell: u32 = 0,
    tint: struct { r: f32 = 1, g: f32 = 1, b: f32 = 1, a: f32 = 1 } = .{},
    additive: bool = false,
    layer: i32 = 0,
};

const Failure = struct {
    buffer: [1024]u8 = undefined,
    len: usize = 0,

    fn say(self: *Failure, comptime format: []const u8, args: anytype) error{Example} {
        const text: []const u8 = std.fmt.bufPrint(&self.buffer, format, args) catch &self.buffer;
        self.len = text.len;
        return error.Example;
    }
};

/// One host with one package in it.
const Run = struct {
    w: *Whole,
    failure: *Failure,
    arena: std.heap.ArenaAllocator,
    loader: asset.ScriptSourceLoader = .{},
    /// In the arena, as discovery's own findings are.
    diags: data.Diagnostics,
    /// The world's own, as a game keeps it: the engine's is replaced with the content.
    schemas: data.Registry,
    manager: script.Manager,
    slot: *script.Slot,
    entry: mod.Entry,
    frames: u64 = 0,

    fn init(r: *Run, failure: *Failure, package: []const u8, install: []const u8, content: []const u8, policy: ?abi.PolicySource) !void {
        r.* = .{ .w = undefined, .failure = failure, .arena = .init(gpa), .diags = undefined, .schemas = .init(gpa, .default), .manager = undefined, .slot = undefined, .entry = undefined };
        errdefer r.arena.deinit();
        r.diags = .init(r.arena.allocator(), .default);
        errdefer r.schemas.deinit(gpa);
        const w = try Whole.init(policy);
        errdefer w.deinit();
        r.w = w;
        const kept = r.arena.allocator();

        var candidates: std.ArrayList(mod.Candidate) = .empty;
        for ([_][]const u8{ content, w.stack.out, install }) |dir| {
            const found = try mod.discover(kept, w.engine.os, dir, .{}, &r.diags);
            try candidates.appendSlice(kept, found.candidates);
        }
        const order = try mod.resolve(kept, candidates.items, .{
            .required = &.{ id("foundry:core"), id("demo:content") },
            .enabled = &.{ id("sandbox:content"), id("sandbox3d:content"), id(package) },
        }, &r.diags);
        const at = for (order.order) |entry| {
            if (std.mem.eql(u8, entry.name, package)) break entry;
        } else return failure.say("the package was not loaded: {s}", .{if (r.diags.items.items.len != 0) r.diags.items.items[r.diags.items.items.len - 1].message else "no reason given"});
        r.entry = at;
        const chosen = at.script orelse return failure.say("the package's manifest names no script", .{});

        try r.load(order.order);
        try w.engine.assets.registerLoader(gpa, r.loader.assetLoader());
        errdefer _ = w.engine.assets.unregisterLoader(gpa, asset.schemas.script.id);
        w.host.script_source_loader = &r.loader;
        w.host.info = w.engine.hostInfo(id("demo:content"));

        w.world.deinit();
        w.world = .init(gpa, &r.schemas, .default);
        _ = try w.world.enableHierarchy();
        _ = try w.world.enableAnimation();
        _ = try w.world.registerSystem(scene.hierarchy.system());
        _ = try w.world.registerComponent(scene.componentType(Transform));
        _ = try w.world.registerComponent(scene.componentType(Visual));
        _ = try scene.record_component.registerFromStore(&w.world, &w.engine.store, &w.engine.schemas);
        _ = try w.engine.platform.connectGamepad(1, .{});
        for ([_][]const u8{ "sandbox:context.play", "sandbox3d:context.play" }) |name| w.engine.actions.enable(id(name)) catch {};
        w.engine.platform.setClockStep(.fromNanos(16_666_667));

        const self = try w.host.issueMod(at.id, at.name);
        r.manager = try script.Manager.init(gpa, &getApi, .{});
        errdefer r.manager.deinit();
        r.slot = try r.manager.add(.{ .package = at.id, .package_name = at.name, .entry = chosen.entry, .binding = chosen.binding, .self = self.bits, .requires = at.requires });
        r.manager.activateAll();
        try r.ready();
    }

    fn deinit(r: *Run) void {
        r.w.host.bind();
        r.manager.deinit();
        _ = r.w.engine.assets.unregisterLoader(gpa, asset.schemas.script.id);
        r.w.deinit();
        r.schemas.deinit(gpa);
        r.arena.deinit();
    }

    /// Puts the whole order where the engine and its 3D content read from.
    fn load(r: *Run, order: []const mod.Entry) !void {
        const w = r.w;
        const Package = std.meta.Elem(@TypeOf(w.engine.content));
        const packages = try gpa.alloc(Package, order.len);
        for (packages, order) |*package, entry| package.* = .{
            .base_dir = try gpa.dupe(u8, entry.base_dir),
            .file = try gpa.dupe(u8, entry.file),
            .root = try gpa.dupe(u8, entry.root),
        };
        for (w.engine.content) |old| {
            if (old.base_dir) |base| gpa.free(base);
            gpa.free(old.file);
            gpa.free(old.root);
        }
        gpa.free(w.engine.content);
        w.engine.content = packages;
        w.engine.reloadContent();
        if (w.engine.store.packageCount() != order.len) return r.failure.say("the engine refused the packages", .{});
        try w.mixer.useMix(id("demo:bus.master"));
        w.music.contentChanged();

        const kept = r.arena.allocator();
        for (order) |entry| {
            if (std.mem.eql(u8, entry.name, "demo:content")) continue;
            const file = try platform.os.joinPath(kept, &.{ entry.base_dir, entry.file });
            const root = try platform.os.joinPath(kept, &.{ entry.base_dir, entry.root });
            const handle = try w.stack.store.add(gpa, entry.name, try w.stack.os.readFile(kept, file, 64 << 20), &w.stack.schemas, &w.stack.diags);
            try w.stack.assets.mount(gpa, handle, root);
        }
        try w.stack.content.contentChanged();
        try w.rigs.contentChanged();
    }

    fn ready(r: *Run) !void {
        if (r.slot.status == .ready) return;
        return r.failure.say("{s}", .{std.mem.sliceTo(&r.slot.message_buf, 0)});
    }

    /// Frames as a game's loop runs them, somebody using the keys and the panels meanwhile.
    fn run(r: *Run, count: usize) !void {
        const w = r.w;
        for (0..count) |_| {
            w.host.bind();
            try r.press();
            w.engine.beginFrame();
            while (w.engine.nextStep()) |_| try w.tick();
            const shown = r.frames % 8;
            try r.draw(.{ .frame = r.frames, .dt = 1.0 / 60.0, .nav = .{ .next = shown == 0, .accept = shown == 2, .right = shown == 4 } });
            w.engine.endFrame();
            r.frames += 1;
            try r.ready();
        }
    }

    /// The keys of the package's own actions in turn, held for eight frames of every sixteen.
    fn press(r: *Run) !void {
        const store = &r.w.engine.store;
        if (r.frames % 8 != 0) return;
        const down = r.frames % 16 == 0;
        var own: std.ArrayList(input.Action) = .empty;
        defer own.deinit(gpa);
        for (r.w.engine.input_map.actions) |action| {
            const record = store.lookup(action.id) orelse continue;
            if (store.package(record.package).?.id.eql(r.entry.id)) try own.append(gpa, action);
        }
        if (own.items.len == 0) return;
        for (own.items[(r.frames / 16) % own.items.len].bindings()) |binding| switch (binding.source) {
            .key => |key| {
                const event: platform.event.KeyEvent = .{ .key = key };
                try r.w.engine.platform.pushEvent(if (down) .{ .key_down = event } else .{ .key_up = event });
            },
            else => {},
        };
    }

    /// `Whole.draw`, with a person at it.
    fn draw(r: *Run, seen: ui.Input) !void {
        const w = r.w;
        w.context.begin(seen, whole.viewport);
        try w.renderer.begin(.{ .camera = w.camera });
        w.host.frame(.{ .extent = .{ .x = whole.viewport.w, .y = whole.viewport.h }, .delta = 1.0 / 60.0, .alpha = 0.5, .index = r.frames });
        w.context.end();

        var budget: core.tasks.Budget = .unlimited;
        w.geometry.pump(&budget);
        w.host.prepareFrame(0.5);
        var view: render.FrameView = .{
            .camera = w.host.heldCamera() orelse .{ .position = .init(0, 1, 3), .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 50 },
            .target_size = .{ .width = models.target_size, .height = models.target_size },
            .clear_color = .{ 0, 0, 1, 1 },
        };
        w.host.applyLook(&view, 1.0 / 60.0);
        try w.particles.prepare(view, core.jobs.serial);
        try w.stack.renderer.begin(view);
        try w.set.submit(&w.stack.content, &w.stack.renderer);
        try w.particles.draw();
        try w.stack.finish(null);
        _ = try w.engine.platform.stepAudio(w.mixer.device, 800);
        w.mixer.update();
        w.music.update();
    }

    /// The same code again, as an author saving the file has it.
    fn reload(r: *Run) !void {
        const w = r.w;
        w.host.bind();
        const kept = r.arena.allocator();
        const asked = r.entry.script.?.entry;
        const record = w.engine.store.lookup(asked).?;
        const source = asset.schemas.stringField(record, asset.schemas.script, "source") orelse return r.failure.say("the entry names no file", .{});
        const path = try platform.os.joinPath(kept, &.{ r.entry.base_dir, r.entry.root, source });
        const text = try w.engine.os.readFile(kept, path, 1 << 20);
        try w.engine.os.writeFile(path, try std.mem.concat(kept, u8, &.{ text, "\n" }));
        _ = w.engine.assets.reloadAll(gpa);
        const outcome = r.manager.pollReload().outcome;
        if (outcome != .reloaded) return r.failure.say("reloading it was {t}: {s}", .{ outcome, std.mem.sliceTo(&r.slot.message_buf, 0) });
    }

    /// Saved, played on, and loaded over what was played.
    fn saveAndLoad(r: *Run) !void {
        const w = r.w;
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        const state = (try r.manager.saveState(r.slot)).?;
        defer gpa.free(state.bytes);
        try w.world.save(&bytes);
        try r.run(40);
        _ = try w.world.loadOver(bytes.items, .default, null);
        const outcome = r.manager.loadState(r.slot, state.version, state.bytes);
        if (outcome != .restored) return r.failure.say("loading a save was {t}: {s}", .{ outcome, std.mem.sliceTo(&r.slot.message_buf, 0) });
        try r.run(80);
    }
};

/// A service both hosts of a pair borrow, over memory, with an identity made for each side.
const Wire = struct {
    t: *transport.Transport,
    service: *net.Service,
    pki: *Pki,
    now: u64 = std.time.ns_per_ms,

    const Pki = struct { root: identities.Authority, server: identities.Identity, player: identities.Identity };
    const grants = [_]core.ContentId{ id("guide:serve"), id("guide:join") };

    fn init() !Wire {
        var limits: net.limits.Limits = .{};
        limits.sessions = 2;
        var options = net.service.transportOptions(limits, .memory);
        options.civil_clock = .{ .fixed = 1789948800 };
        const t = try transport.Transport.init(gpa, options);
        errdefer t.deinit();
        const pki = try gpa.create(Pki);
        errdefer gpa.destroy(pki);
        const from, const to = .{ "20260601000000", "20270601000000" };
        try identities.ok(identities.foundry_test_authority_create(&pki.root, null, "CN=Foundry Test Root,O=Foundry Test", 1));
        try identities.ok(identities.foundry_test_issue(&pki.server, &pki.root, "CN=Foundry test server,O=Foundry Test", "server.foundry.test", identities.server_auth, 10, from, to));
        try identities.ok(identities.foundry_test_issue(&pki.player, &pki.root, "CN=player,O=Foundry Test", null, identities.client_auth, 20, from, to));
        const serving = try t.createCredentials(.{
            .role = .server,
            .trust_roots = identities.pem(&pki.root.certificate),
            .certificate_chain = identities.pem(&pki.server.certificate),
            .private_key = identities.pem(&pki.server.private_key),
        });
        const joining = try t.createCredentials(.{
            .role = .client,
            .trust_roots = identities.pem(&pki.root.certificate),
            .certificate_chain = identities.pem(&pki.player.certificate),
            .private_key = identities.pem(&pki.player.private_key),
            .server_name = "server.foundry.test",
            .server_key = pki.server.key(),
        });
        const at = transport.Endpoint.loopback(7100);
        const service = try net.Service.init(gpa, t, .{
            .limits = limits,
            .compatibility = .{ .application = id("guide:app"), .application_revision = 1, .tick_rate_millihertz = 60_000, .compatibility_id = @splat(0x42) },
            .grants = &.{
                .{ .id = grants[0], .role = .server, .endpoint = at, .credentials = serving },
                .{ .id = grants[1], .role = .client, .endpoint = at, .credentials = joining },
            },
            .identities = &.{.{ .key = pki.player.key(), .principal = 1 }},
            .first_epoch = 7,
        });
        return .{ .t = t, .service = service, .pki = pki };
    }

    fn deinit(self: *Wire) void {
        self.service.deinit();
        self.t.deinit();
        std.crypto.secureZero(u8, std.mem.asBytes(self.pki));
        gpa.destroy(self.pki);
    }
};

fn example(how: How, failure: *Failure, package: []const u8, install: []const u8, content: []const u8) !void {
    switch (how) {
        .fragment => {
            var r: Run = undefined;
            try r.init(failure, package, install, content, everything);
            defer r.deinit();
            try r.run(60);
        },
        .package => for ([_]?abi.PolicySource{ everything, null }) |policy| {
            try said.print(gpa, "  {s}:\n", .{if (policy != null) "granted everything" else "granted nothing"});
            var r: Run = undefined;
            try r.init(failure, package, install, content, policy);
            defer r.deinit();
            try r.run(400);
            try r.reload();
            try r.run(80);
            try r.saveAndLoad();
        },
        .pair => {
            var wire = try Wire.init();
            defer wire.deinit();
            var ends: [2]Run = undefined;
            var made: usize = 0;
            defer for (ends[0..made]) |*r| r.deinit();
            for (&ends, 0..) |*r, i| {
                try r.init(failure, package, install, content, null);
                made += 1;
                r.w.host.net_service = wire.service;
                r.w.host.net_grants = Wire.grants[i..][0..1];
            }
            for (0..600) |_| {
                for (&ends) |*r| try r.run(1);
                wire.service.pump(wire.now);
                wire.now += 10 * std.time.ns_per_ms;
            }
            // What ran is worth nothing if nobody spoke.
            const stats = wire.service.stats();
            if (stats.commands_admitted == 0 or stats.states_sent == 0) return failure.say("the two ends never spoke: {d} commands admitted, {d} states sent", .{ stats.commands_admitted, stats.states_sent });
        },
    }
}

test "script_guides: every Lua example in docs/modding runs" {
    const folder = std.testing.environ.getAlloc(gpa, "FOUNDRY_GUIDES") catch return error.SkipZigTest;
    defer gpa.free(folder);
    const os = try platform.os.Os.init(gpa, .{ .app_name = "foundry-guides", .env = &.{} });
    defer os.deinit();
    defer said.clearAndFree(gpa);
    const list = try platform.os.joinPath(gpa, &.{ folder, "cases.txt" });
    defer gpa.free(list);
    const cases = try os.readFile(gpa, list, 1 << 20);
    defer gpa.free(cases);

    var failed: usize = 0;
    var ran: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, cases, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        const how = std.meta.stringToEnum(How, fields.next().?) orelse return error.UnknownCase;
        const package, const install, const content = .{ fields.next().?, fields.next().?, fields.next().? };
        var failure: Failure = .{};
        ran += 1;
        if (example(how, &failure, package, install, content)) {
            try said.print(gpa, "ok\n", .{});
        } else |err| {
            failed += 1;
            try said.print(gpa, "FAILED {s}\n", .{if (failure.len != 0) failure.buffer[0..failure.len] else @errorName(err)});
        }
    }
    const results = try platform.os.joinPath(gpa, &.{ folder, "results.txt" });
    defer gpa.free(results);
    try os.writeFile(results, said.items);
    try std.testing.expect(ran != 0);
    try std.testing.expectEqual(@as(usize, 0), failed);
}
