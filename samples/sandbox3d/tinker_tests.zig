//! M48's `tinker` (`docs/design/public-api-v10.md` §1, §14.2), the compiled library itself, in the
//! room with everything the sample lends: its replay under every order its background work may end
//! in, its save, and what it is without its grants, under low limits and beside other mods.
const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const platform = @import("platform");
const render3d = @import("render3d");
const scene = @import("scene");
const ui = @import("ui");
const native_mod = @import("native.zig");
const Native = native_mod.Native;
const Policies = @import("grants.zig").Policies;
const Orrery = @import("orrery.zig").Orrery;
const Pacer = @import("pacer.zig").Figure;
const Sounds = @import("sounds.zig").Sounds;
const scripting = @import("scripting");
const Walk = @import("walk.zig").Walk;
const Walker = @import("walker.zig").Walker;
const options = @import("walk_test_options");
const testing = std.testing;
const gpa = testing.allocator;

const tinker_id = core.ContentId.fromString("tinker:content");
const gardener_id = core.ContentId.fromString("gardener:content");

/// `tinker.c`'s `Work` and `Memory`, as their layouts say.
const Work = extern struct { station: u32, busy: u32, walked: u32, heat: u32, visits: u32, yaw: f32 };
const Memory = extern struct { figure: u64, cart: u32, strokes: u32 };

/// How a run's background work ends.
pub const Ending = enum {
    /// Each tick, oldest first.
    oldest,
    /// Each tick, one, the newest.
    newest,
    /// Never, until a tick that was promised it has to wait.
    waited,
    /// On two threads, whenever they are done.
    pool,
};

/// The room with everything the sample lends, and the mods a test asks for. M49's `gardener` is
/// tested in the same one (`gardener_tests.zig`), beside `tinker` or alone.
pub const Shop = struct {
    engine: *app.Engine,
    renderer: render3d.Renderer,
    content: render3d.Content,
    particles: render3d.Particles,
    walk: Walk,
    walker: Walker,
    rigs: asset.Rigs,
    pacer: Pacer,
    orrery: Orrery,
    sounds: Sounds,
    ctx: ui.Context,
    native: Native,
    scripts: scripting.Host,
    /// Lua's memory, whose thousands of small pieces a tick are checked for leaks without a stack
    /// trace each.
    lua: std.heap.DebugAllocator(.{ .stack_trace_frames = 0 }),
    manual: core.tasks.Manual,
    ending: Ending,
    scratch: std.testing.TmpDir,
    ticks: u64,

    pub const Setup = struct { grants: ?[]const u8 = null, limits: ?[]const u8 = null, ending: Ending = .oldest, tinker: bool = true, orbiter: bool = false, gardener: bool = false };

    pub fn init(self: *Shop, setup: Setup) !void {
        const Fixture = struct { name: []const u8, package: []const u8, generated: []const u8, library: []const u8, abi: u32, version: u32 };
        var fixtures: [2]Fixture = undefined;
        var count: usize = 0;
        if (setup.orbiter) {
            fixtures[count] = .{ .name = "orbiter", .package = options.orbiter_package, .generated = options.orbiter_generated, .library = options.orbiter_library, .abi = 9, .version = 2 };
            count += 1;
        }
        if (setup.tinker) {
            fixtures[count] = .{ .name = "tinker", .package = options.tinker_package, .generated = options.tinker_generated, .library = options.tinker_library, .abi = 10, .version = 1 };
            count += 1;
        }
        const Scripted = struct { name: []const u8, package: []const u8, generated: []const u8 };
        const scripted: []const Scripted = if (setup.gardener) &.{
            .{ .name = "plants", .package = options.plants_package, .generated = options.plants_generated },
            .{ .name = "gardener", .package = options.gardener_package, .generated = options.gardener_generated },
        } else &.{};
        var packages: [6]app.ContentPackage = undefined;
        packages[0] = .{ .base_dir = std.fs.path.dirname(options.core_package).?, .file = std.fs.path.basename(options.core_package), .root = "core-assets" };
        packages[1] = .{ .base_dir = std.fs.path.dirname(options.package).?, .file = std.fs.path.basename(options.package), .root = "sandbox3d-assets" };
        for (fixtures[0..count], packages[2..][0..count]) |f, *out| out.* = .{ .base_dir = std.fs.path.dirname(f.package).?, .file = std.fs.path.basename(f.package), .root = f.name };
        for (scripted, packages[2 + count ..][0..scripted.len]) |f, *out| out.* = .{ .base_dir = std.fs.path.dirname(f.package).?, .file = std.fs.path.basename(f.package), .root = f.name };

        self.ticks = 0;
        self.ending = setup.ending;
        self.manual = try .init(gpa, 64);
        self.engine = try app.Engine.init(gpa, .{ .headless = true, .workers = 0, .background_workers = if (setup.ending == .pool) 2 else 0, .content_dir = options.generated, .content = packages[0 .. 2 + count + scripted.len], .locale = "en", .input = .{ .persist_bindings = false } });
        const engine = self.engine;
        try engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
        self.renderer = try .init(gpa, engine.gpu, .{ .cull = false });
        self.content = .init(gpa, &self.renderer, &engine.assets, .default);
        self.particles = try .init(gpa, &self.renderer, &self.content, .default);
        self.rigs = .init(gpa, &engine.assets);
        self.walk = .init(gpa);
        self.walk.refresh(&engine.store, &engine.assets, engine.step_delta.toSecondsF32());
        self.walker = .{};
        try self.walker.refresh(gpa, &engine.store, &self.walk.world, &self.content, &self.rigs);
        self.pacer = .{};
        try self.orrery.init(gpa, engine.jobs());
        // Only the null device: a test never opens the machine's own speakers.
        if (comptime platform.backend == .null) try self.sounds.init(engine) else self.sounds = .{};
        self.ctx = .init(gpa, .{
            .font = .{ .cell = .init(8, 8) },
            .line_height = 20,
            .padding = .init(4, 4),
            .spacing = 2,
            .text = .white,
            .text_dim = .white,
            .surface = .black,
            .control = .black,
            .control_hot = .black,
            .control_active = .black,
            .accent = .white,
        });
        try self.native.init(engine, &self.orrery.world, &self.content, &self.walk.world);
        self.native.host.rigs = &self.rigs;
        self.native.host.render3d_particles = &self.particles;
        self.native.host.animator_events = &self.pacer.events;
        self.native.host.ui_context = &self.ctx;
        self.native.host.calls_frames = true;
        if (self.sounds.mixer) |mixer| {
            self.native.host.mixer = mixer;
            self.native.host.music = &self.sounds.music;
        }
        if (setup.ending != .pool) self.native.host.tasks = self.manual.tasks();
        self.native.policies = try .parse(setup.grants, setup.limits);

        self.scratch = testing.tmpDir(.{});
        const root = try self.scratch.dir.realPathFileAlloc(testing.io, ".", gpa);
        defer gpa.free(root);
        var consent: native_mod.Consent = .{};
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        for (fixtures[0..count]) |f| {
            var buffer: [64]u8 = undefined;
            const name = try std.fmt.bufPrint(&buffer, "{s}:content", .{f.name});
            const id = core.ContentId.fromString(name);
            try engine.assets.mount(gpa, engine.store.findPackage(id).?, f.generated);
            try self.scratch.dir.createDir(testing.io, f.name, .default_dir);
            const file = try abi.libraryFileNameAlloc(gpa, f.name);
            defer gpa.free(file);
            const destination = try platform.os.joinPath(gpa, &.{ root, f.name, file });
            defer gpa.free(destination);
            const library = try engine.os.readFile(gpa, f.library, 16 * 1024 * 1024);
            defer gpa.free(library);
            try engine.os.writeFile(destination, library);
            consent.ids[consent.len] = id;
            consent.len += 1;
            try self.native.load(&.{.{ .id = id, .name = name, .base_dir = root, .file = "", .root = f.name, .version = f.version, .abi = .{ .min = f.abi, .max = f.abi }, .native = f.name }}, consent, &diags);
        }
        try testing.expectEqual(@as(usize, 0), diags.items.items.len);
        try testing.expectEqual(count, self.native.loader.loaded.items.len);
        self.scripts = .{};
        self.lua = .init;
        for (scripted) |f| {
            var buffer: [64]u8 = undefined;
            const id = core.ContentId.fromString(try std.fmt.bufPrint(&buffer, "{s}:content", .{f.name}));
            // A copy, which a test may edit as somebody at a running sample would.
            const copy = try platform.os.joinPath(gpa, &.{ root, f.name });
            defer gpa.free(copy);
            try self.copyTree(f.generated, f.name);
            try engine.assets.mount(gpa, engine.store.findPackage(id).?, copy);
        }
        if (setup.gardener) {
            self.scripts.note(.{ .id = gardener_id, .name = "gardener:content", .base_dir = root, .file = "", .root = "gardener", .version = 1, .abi = .{ .min = 10, .max = 10 }, .script = .{ .entry = .fromString("gardener:scripts.main"), .binding = 3 }, .requires = &.{ "sandbox3d:content", "plants:content" } });
            self.scripts.start(self.lua.allocator(), engine, &self.native.host);
        }
        self.orrery.populate(&engine.store);
    }

    fn copyTree(self: *Shop, from: []const u8, to: []const u8) !void {
        var tree = try std.Io.Dir.cwd().openDir(testing.io, from, .{ .iterate = true });
        defer tree.close(testing.io);
        try self.scratch.dir.createDirPath(testing.io, to);
        var target = try self.scratch.dir.openDir(testing.io, to, .{});
        defer target.close(testing.io);
        var walker = try tree.walk(gpa);
        defer walker.deinit();
        while (try walker.next(testing.io)) |entry| switch (entry.kind) {
            .directory => try target.createDirPath(testing.io, entry.path),
            .file => try tree.copyFile(entry.path, target, entry.path, testing.io, .{}),
            else => {},
        };
    }

    /// Saves over a file of a script package and lets the engine find it, as its watcher does.
    pub fn edit(self: *Shop, path: []const u8, text: []const u8) !void {
        try self.scratch.dir.writeFile(testing.io, .{ .sub_path = path, .data = text });
        _ = self.engine.assets.reloadChanged(gpa);
    }
    /// Every asset read again, and then what the sample does before its next tick. A rig borrows its
    /// skeleton and keys from the registry (`asset.Rigs`), so a figure stepped before
    /// `contentChanged` reads freed memory.
    pub fn reload(self: *Shop) !void {
        try testing.expect(self.engine.assets.reloadAll(gpa) > 0);
        try self.content.contentChanged();
        try self.rigs.contentChanged();
        try self.walker.refresh(gpa, &self.engine.store, &self.walk.world, &self.content, &self.rigs);
    }
    pub fn source(self: *Shop, path: []const u8) ![]u8 {
        return self.scratch.dir.readFileAlloc(testing.io, path, gpa, .limited(1 << 20));
    }

    pub fn deinit(self: *Shop) void {
        self.scripts.deinit();
        std.debug.assert(self.lua.deinit() == .ok);
        self.native.deinit();
        self.manual.runAll();
        self.manual.deinit();
        self.ctx.deinit();
        self.sounds.deinit(self.engine);
        self.orrery.deinit();
        self.pacer.deinit(gpa, &self.walk.world, &self.content, &self.rigs);
        self.walker.deinit(gpa, &self.walk.world, &self.content, &self.rigs);
        self.walk.deinit(&self.engine.assets);
        self.rigs.deinit();
        self.particles.deinit();
        self.content.deinit();
        self.renderer.deinit();
        self.engine.deinit();
        self.scratch.cleanup();
    }

    /// A tick, in the sample's order.
    pub fn step(self: *Shop) !void {
        const dt = self.engine.step_delta.toSecondsF32();
        switch (self.ending) {
            .oldest => self.manual.runAll(),
            .newest => if (self.manual.pending() > 0) self.manual.runLast(),
            .waited, .pool => {},
        }
        self.native.host.pump();
        self.scripts.poll(self.engine);
        try self.pacer.step(gpa, &self.orrery.world, &self.walk.world, &self.rigs, dt);
        self.orrery.step(.{ .tick = self.ticks, .delta = self.engine.step_delta });
        try self.particles.step(self.ticks, dt, core.jobs.serial);
        try self.walk.step(.{}, dt);
        try self.walker.move(gpa, &self.walk.world, &self.rigs, dt);
        self.ticks += 1;
    }
    pub fn run(self: *Shop, ticks: u64) !void {
        for (0..ticks) |_| try self.step();
    }

    /// One frame of its panel. Its words are in `ctx.list` until the next.
    pub fn frame(self: *Shop, nav: ui.Nav) void {
        const size: core.math.Vec2 = .init(1280, 720);
        self.ctx.begin(.{ .nav = nav, .dt = 1.0 / 60.0, .frame = self.ticks }, .init(0, 0, size.x, size.y));
        self.native.host.frame(.{ .extent = .{ .x = size.x, .y = size.y }, .delta = 1.0 / 60.0, .alpha = 0, .index = self.ticks });
        self.ctx.end();
    }
    /// Moves to the `n`th button from the top and presses it.
    pub fn press(self: *Shop, n: usize) void {
        self.frame(.{});
        for (0..n) |_| self.frame(.{ .next = true });
        self.frame(.{ .accept = true });
        self.frame(.{});
        for (0..n) |_| self.frame(.{ .previous = true });
    }
    pub fn says(self: *const Shop, words: []const u8) bool {
        for (self.ctx.list.commands.items) |command| switch (command) {
            .text => |t| if (std.mem.indexOf(u8, self.ctx.list.textOf(t.text), words) != null) return true,
            else => {},
        };
        return false;
    }

    pub fn memory(self: *Shop) Memory {
        return std.mem.bytesToValue(Memory, self.native.storages.bytes(tinker_id).?);
    }
    fn figure(self: *Shop) scene.Entity {
        return .fromBits(self.memory().figure);
    }
    pub fn work(self: *Shop) Work {
        const kind = self.orrery.world.findComponent(.fromStringUnchecked("tinker:work")).?;
        return std.mem.bytesToValue(Work, self.orrery.world.readComponent(self.figure(), kind).?);
    }
    /// Its `foundry:transform`, as this tick left it: the world's own is a tick behind.
    pub fn place(self: *Shop) []const u8 {
        return self.orrery.world.readComponent(self.figure(), self.orrery.world.findComponent(.fromStringUnchecked("foundry:transform")).?).?;
    }
    fn feet(self: *Shop) core.math.Vec3 {
        return std.mem.bytesToValue(core.math.Transform, self.place()).translation;
    }

    /// Everything of the tinker's a tick decides: where they stand, their work, the mod's storage,
    /// how much of the shop is up, which its background work adds to, and each of its bodies.
    fn hash(self: *Shop, into: *std.hash.Wyhash) void {
        into.update(std.mem.asBytes(&self.native.instances.instances.count()));
        into.update(self.place());
        into.update(std.mem.asBytes(&self.work()));
        into.update(std.mem.asBytes(&self.memory()));
        for (self.native.host.bodies3d) |owned| {
            const body = self.walk.world.body(.fromBits(owned.handle.bits)) orelse continue;
            into.update(std.mem.asBytes(&body.pose));
        }
    }

    /// Whoever is working is where that work is.
    fn expectAtWork(self: *Shop) !void {
        const w = self.work();
        if (w.busy == 0) return;
        const stands = [_]core.math.Vec3{ .init(-2.1, 0, 0.75), .init(-1.2, 0, 2.15), .init(1.6, 0, 1.2) };
        const off = self.feet().sub(stands[w.station]);
        try testing.expect(@sqrt(off.x * off.x + off.z * off.z) < 0.35);
    }

    pub fn save(self: *Shop) !std.ArrayList(u8) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        self.scripts.stateIntoStorage();
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        _ = try self.orrery.saveWith(try self.native.extras(arena.allocator(), self.engine), &out);
        return out;
    }
    pub fn load(self: *Shop, bytes: []const u8) !void {
        var saved: scene.save.Saved = .init(gpa);
        defer saved.deinit();
        _ = self.orrery.load(bytes, &saved) orelse return error.SaveRefused;
        const after = try self.native.loaded(self.engine, &saved);
        try testing.expect(after.report.same());
        self.scripts.stateFromStorage();
        try testing.expectEqual(@as(u32, 1), after.restored.filled);
    }
};

const minute = 1800;

fn replay(ending: Ending) !u64 {
    var shop: Shop = undefined;
    try shop.init(.{ .grants = "tinker:content=all", .ending = ending });
    defer shop.deinit();
    var hash: std.hash.Wyhash = .init(0);
    var seen: std.EnumSet(enum { bench, forge, lookout }) = .initEmpty();
    var near: f32 = std.math.inf(f32);
    for (0..minute) |_| {
        try shop.step();
        shop.hash(&hash);
        try shop.expectAtWork();
        const w = shop.work();
        if (w.busy > 0) seen.insert(@enumFromInt(w.station));
        const apart = shop.feet().sub(shop.walker.feet);
        near = @min(near, @sqrt(apart.x * apart.x + apart.z * apart.z));
    }
    // Round the whole shop, and never through the room's own walker.
    try testing.expectEqual(@as(usize, 3), seen.count());
    try testing.expect(shop.work().visits >= 4);
    try testing.expect(shop.memory().strokes >= 1);
    try testing.expect(near > 0.3);
    try testing.expectEqual(@as(u32, 4), shop.native.instances.instances.count());
    return hash.final();
}

test "tinker: half a minute replays to the bit, whenever its background work ends" {
    if (comptime !options.available) return error.SkipZigTest;
    const first = try replay(.oldest);
    try testing.expectEqual(first, try replay(.oldest));
    try testing.expectEqual(first, try replay(.newest));
    try testing.expectEqual(first, try replay(.waited));
    try testing.expectEqual(first, try replay(.pool));
}

test "tinker: a save loads into a fresh run, re-saves byte for byte, and the tinker carries on" {
    if (comptime !options.available) return error.SkipZigTest;
    var first: Shop = undefined;
    try first.init(.{});
    defer first.deinit();
    try first.run(900);
    const was = first.work();
    var bytes = try first.save();
    defer bytes.deinit(gpa);

    var second: Shop = undefined;
    try second.init(.{});
    defer second.deinit();
    try second.run(200);
    try second.load(bytes.items);
    var again = try second.save();
    defer again.deinit(gpa);
    try testing.expectEqualSlices(u8, bytes.items, again.items);
    try testing.expectEqualDeep(was, second.work());
    try testing.expectEqual(first.memory(), second.memory());
    const there = second.feet();
    try second.step();
    try testing.expect(second.feet().sub(there).length() < 0.05);
    for (0..900) |_| {
        try second.step();
        try second.expectAtWork();
    }
    try testing.expect(second.work().visits > was.visits);
    try testing.expectEqual(@as(u32, 4), second.native.instances.instances.count());
}

test "tinker: with nothing granted every button is refused, the panel says so, and the shop still runs" {
    if (comptime !options.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{});
    defer shop.deinit();
    try shop.run(120);
    shop.frame(.{});
    try testing.expect(shop.says("You let me use nothing."));
    try testing.expect(!shop.says("You have not let me do that."));
    for (0..9) |button| {
        shop.press(button);
        try testing.expect(shop.says("You have not let me do that.") or (shop.sounds.mixer == null and shop.says("There is nothing here to do that with.")));
    }
    try testing.expect(shop.native.host.heldCamera() == null);
    try testing.expectEqualStrings("en", shop.engine.chosenLocale().?.tag);
    try testing.expectEqual(@as(u32, 4), shop.native.instances.instances.count());
}

test "tinker: with everything granted the camera is taken and given back, and the language is Polish" {
    if (comptime !options.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .grants = "tinker:content=all" });
    defer shop.deinit();
    try shop.run(120);
    shop.frame(.{});
    try testing.expect(shop.says("You let me use: the camera"));
    shop.press(0);
    try testing.expect(shop.says("Done."));
    shop.frame(.{});
    try testing.expect(shop.native.host.heldCamera() != null);
    shop.press(0);
    try testing.expect(shop.native.host.heldCamera() == null);
    shop.press(8);
    shop.engine.beginFrame();
    shop.frame(.{});
    try testing.expect(shop.says("Majsterkowicz"));
    try testing.expect(shop.says("Pozwalasz mi"));
}

/// The orbiter's poses over its proof, and what is drawn and lit at the end: v9's own mod, and what
/// it does must not depend on who else is here. One host a process is bound, so runs take turns.
fn orbit(setup: Shop.Setup) !struct { hash: u64, instances: u32, lights: u32 } {
    var shop: Shop = undefined;
    var with = setup;
    with.orbiter = true;
    try shop.init(with);
    defer shop.deinit();
    for (0..Native.proof_ticks) |_| {
        try shop.step();
        try shop.native.record();
        shop.frame(.{});
    }
    return .{ .hash = shop.native.hash, .instances = shop.native.instances.instances.count(), .lights = shop.native.instances.lights.count() };
}

test "tinker: under limits below its needs it leaves things out and takes nothing from anybody" {
    if (comptime !options.available) return error.SkipZigTest;
    const low = "tinker:content=instances:2+lights:1+casting_lights:0+bodies:1+meshes:1+textures:0+emitters:0+nav_meshes:0+voices:0+jobs:0+screens:0+characters:0";
    const alone = try orbit(.{ .tinker = false });
    const beside = try orbit(.{ .grants = "tinker:content=all", .limits = low });
    try testing.expectEqual(alone.hash, beside.hash);
    try testing.expectEqual(alone.instances + 1, beside.instances);
    try testing.expectEqual(alone.lights + 1, beside.lights);
}

test "tinker: beside the orbiter with the default limits, neither changes the other" {
    if (comptime !options.available) return error.SkipZigTest;
    const alone = try orbit(.{ .tinker = false });
    const beside = try orbit(.{ .grants = "tinker:content=all" });
    try testing.expectEqual(alone.hash, beside.hash);
    try testing.expectEqual(alone.instances + 4, beside.instances);
    try testing.expectEqual(alone.lights + 2, beside.lights);
}

test "tinker: a reload of every asset, between two ticks, changes nothing the tinker does" {
    if (comptime !options.available) return error.SkipZigTest;
    var ends: [2]u64 = undefined;
    for (&ends, [_]bool{ false, true }) |*end, reloads| {
        var shop: Shop = undefined;
        try shop.init(.{});
        defer shop.deinit();
        var into: std.hash.Wyhash = .init(0);
        for (0..400) |tick| {
            if (reloads and tick % 100 == 50) try shop.reload();
            try shop.step();
            shop.hash(&into);
        }
        end.* = into.final();
    }
    try testing.expectEqual(ends[0], ends[1]);
}

test "tinker: the cart carries whoever stands on it" {
    if (comptime !options.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{});
    defer shop.deinit();
    try shop.step();
    const start = core.math.Vec3.init(1.8, 0.13, 2.65);
    try shop.walk.teleport(start);
    try shop.run(200);
    const now = shop.walk.result.feet;
    try testing.expectApproxEqAbs(@as(f32, 2.6), now.x, 0.05);
    try testing.expectApproxEqAbs(@as(f32, 0.12), now.y, 0.02);
}
