//! M50's three mods in the belfry (`docs/design/second3d.md` §11), as a player has them: compiled packages in a
//! folder, chosen, asked about and run by the real loaders, over the tower's own collision. The
//! game's rules are not here: the world holds what the mods read, and stands still unless a test moves it.
const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const physics = @import("physics3d");
const platform = @import("platform");
const render3d = @import("render3d");
const scene = @import("scene");
const ui = @import("ui");
const scripting = @import("scripting");
const mod_host = @import("mod_host.zig");
const settings = @import("settings.zig");
const state = @import("state.zig");
const options = @import("belfry_test_options");
const Vec3 = core.math.Vec3;
const testing = std.testing;
const gpa = testing.allocator;

const neap_id = core.ContentId.fromString("neap:content");
const wisp_id = core.ContentId.fromString("wisp:content");
const gull_id = core.ContentId.fromString("gull:content");
const all: []const []const u8 = &.{ "neap:content", "wisp:content", "gull:content" };

/// `gull.c`'s `Bird`.
const Bird = extern struct { seen: u64, weight: u64, mode: u32, ticks: u32, at: Vec3, to: Vec3 };
const carrying = 2;
/// The gull's patience, in ticks, and long enough after it for the whole theft.
const patience = 40 * 60;
const theft = patience + 20 * 60;

const Say = enum { allow, refuse, nothing };
const Setup = struct {
    mods: []const []const u8 = all,
    native: Say = .allow,
    grants: Say = .allow,
};

/// The real weights' record, and what this file reads of it.
const Weight = struct {
    position: Vec3,
    yaw: f32,
    pub fn valid(_: Weight) bool {
        return true;
    }
};

/// The belfry as far as a mod sees it.
const Tower = struct {
    scratch: std.testing.TmpDir,
    os: *platform.os.Os,
    mods: app.ModSet,
    packages: []app.ContentPackage,
    engine: *app.Engine,
    renderer: render3d.Renderer,
    content: render3d.Content,
    world: scene.World,
    types: state.Types,
    collision: physics.World,
    held: asset.AssetHandle,
    ctx: ui.Context,
    lua: std.heap.DebugAllocator(.{ .stack_trace_frames = 0 }),
    host: mod_host.ModHost,
    ticks: u64,

    /// Everything up to the answers: content is mounted and the host bound, and no mod runs.
    fn prepare(self: *Tower, chosen: []const []const u8) !void {
        self.scratch = testing.tmpDir(.{});
        try copyTree(&self.scratch, options.player);
        const root = try self.scratch.dir.realPathFileAlloc(testing.io, ".", gpa);
        defer gpa.free(root);
        const content_dir = try platform.os.joinPath(gpa, &.{ root, "content" });
        defer gpa.free(content_dir);
        const mods_dir = try platform.os.joinPath(gpa, &.{ root, "mods" });
        defer gpa.free(mods_dir);
        self.os = try platform.os.Os.init(gpa, .{});
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        self.mods = try .init(gpa, self.os, &.{ .{ .dir = content_dir, .origin = .installed }, .{ .dir = mods_dir, .origin = .user } }, .{
            .required = &.{ .fromString("foundry:core"), .fromString("belfry:content") },
        }, &diags);
        try self.mods.restore(chosen);
        const order = (try self.mods.start(&.{}, &diags)).order;
        try testing.expectEqual(2 + chosen.len, order.len);
        try testing.expectEqual(@as(usize, 0), diags.items.items.len);
        self.packages = try self.mods.contentPackages(gpa);
        self.engine = try app.Engine.init(gpa, .{ .headless = true, .workers = 0, .background_workers = 0, .content_dir = content_dir, .content = self.packages, .locale = "en", .input = .{ .persist_bindings = false } });
        const engine = self.engine;
        try engine.assets.registerLoader(gpa, asset.collisionMeshLoader());
        self.renderer = try .init(gpa, engine.gpu, .{ .cull = false });
        self.content = .init(gpa, &self.renderer, &engine.assets, .default);
        self.collision = .empty;
        self.held = try engine.assets.acquire(gpa, .fromString("belfry:models.tower.collision"));
        const geometry = asset.collision_mesh.fromPayload(engine.assets.get(self.held).?.payload);
        const mesh = try self.collision.addMeshWith(gpa, geometry.positions, geometry.indices, .{});
        _ = try self.collision.addBody(gpa, .{ .shape = .{ .mesh = mesh } });
        self.world = .init(gpa, &engine.schemas, .default);
        self.types = try state.register(&self.world);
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
        self.lua = .init;
        self.ticks = 0;
        try self.host.init(self.lua.allocator(), .{ .engine = engine, .world = &self.world, .collision = &self.collision, .collision_allocator = gpa, .content = &self.content, .ui = &self.ctx });
    }

    fn answer(self: *Tower, native: Say, grants: Say) !void {
        const questions = try self.mods.unanswered(gpa);
        defer gpa.free(questions);
        for (questions) |q| try self.mods.answerNow(q.entry.id, .{
            .native = if (q.entry.native == null or native == .nothing) null else native == .allow,
            .grants = if (grants == .allow) .{ .allowed = q.entry.wants } else .{ .refused = q.entry.wants },
        });
    }

    fn init(self: *Tower, setup: Setup) !void {
        try self.prepare(setup.mods);
        try self.answer(setup.native, setup.grants);
        try self.host.open(&self.mods);
        try self.populate();
    }

    /// The tower's own weights where they start, and a keeper on the far side of the yard.
    fn populate(self: *Tower) !void {
        const rules = try self.world.create();
        _ = try self.world.addComponent(rules, self.types.rules, std.mem.asBytes(&state.Rules{ .phase = @intFromEnum(state.Phase.playing), .water = -1.8 }));
        const keeper = try self.world.create();
        _ = try self.world.addComponent(keeper, self.types.keeper, std.mem.asBytes(&state.Keeper{ .feet = .init(8, -1, -10) }));
        const found = settings.readAll(Weight, 8, &self.engine.store, "belfry:weight");
        try testing.expectEqual(@as(usize, 3), found.len);
        for (found.items[0..found.len], 0..) |w, i| {
            const e = try self.world.create();
            _ = try self.world.addComponent(e, self.types.weight, std.mem.asBytes(&state.Weight{ .slot = @intCast(i), .record = found.ids[i], .feet = w.position, .yaw = w.yaw }));
        }
    }

    fn deinit(self: *Tower) void {
        self.host.deinit();
        std.debug.assert(self.lua.deinit() == .ok);
        self.ctx.deinit();
        self.world.deinit();
        self.engine.assets.release(self.held);
        self.collision.deinit(gpa);
        self.content.deinit();
        self.renderer.deinit();
        self.engine.deinit();
        gpa.free(self.packages);
        self.mods.deinit();
        self.os.deinit();
        self.scratch.cleanup();
    }

    /// The game's order: what was asked, its own step, and then the world's systems.
    fn step(self: *Tower) void {
        self.host.beginTick();
        const rules = self.rulesOf();
        if (rules.phase == @intFromEnum(state.Phase.playing)) rules.tick += 1;
        self.world.update(.{ .tick = self.ticks, .delta = self.engine.step_delta });
        self.ticks += 1;
    }
    fn run(self: *Tower, ticks: usize) void {
        for (0..ticks) |_| self.step();
    }
    /// Lets the yard's weight have lain there nearly long enough already.
    fn hurry(self: *Tower) void {
        self.run(2);
        const kind = self.world.findComponent(.fromStringUnchecked("gull:bird")).?;
        var it = self.world.liveEntities();
        while (it.next()) |e| if (self.world.getComponent(e, kind)) |bytes| {
            var b = std.mem.bytesToValue(Bird, bytes);
            b.ticks = patience - 30;
            @memcpy(bytes, std.mem.asBytes(&b));
        };
    }
    /// Steps until the gull has a weight in its feet, or a minute after it could have.
    fn runToTheft(self: *Tower) !void {
        for (0..patience + 60 * 60) |_| {
            self.step();
            if (self.bird()) |b| if (b.mode == carrying) return;
        }
        return error.NothingStolen;
    }

    const own_camera: render3d.Camera = .{ .position = .init(1, 2, 3), .vertical_fov = 1, .near = 0.1, .far = 100 };
    fn frame(self: *Tower, nav: ui.Nav) render3d.Camera {
        return self.frameIn(nav, true);
    }
    fn frameIn(self: *Tower, nav: ui.Nav, turn: bool) render3d.Camera {
        const size: core.math.Vec2 = .init(1280, 720);
        self.ctx.begin(.{ .nav = nav, .dt = 1.0 / 60.0, .frame = self.ticks }, .init(0, 0, size.x, size.y));
        const camera = self.host.frame(.{ .camera = own_camera, .pixels = .{ .width = 1280, .height = 720 }, .size = size, .dt = 1.0 / 60.0, .turn = turn });
        self.ctx.end();
        return camera;
    }
    fn says(self: *const Tower, words: []const u8) bool {
        for (self.ctx.list.commands.items) |command| switch (command) {
            .text => |t| if (std.mem.indexOf(u8, self.ctx.list.textOf(t.text), words) != null) return true,
            else => {},
        };
        return false;
    }

    fn rulesOf(self: *Tower) *state.Rules {
        var it = self.world.queryOf(.{state.Rules});
        return it.next().?.get(state.Rules);
    }
    fn keeperOf(self: *Tower) *state.Keeper {
        var it = self.world.queryOf(.{state.Keeper});
        return it.next().?.get(state.Keeper);
    }
    fn weight(self: *Tower, name: []const u8) *state.Weight {
        var it = self.world.queryOf(.{state.Weight});
        while (it.next()) |m| if (m.get(state.Weight).record.eql(.fromString(name))) return m.get(state.Weight);
        unreachable;
    }
    fn yard(self: *Tower) *state.Weight {
        return self.weight("belfry:weight.yard");
    }
    fn bird(self: *Tower) ?Bird {
        const kind = self.world.findComponent(.fromStringUnchecked("gull:bird")) orelse return null;
        var it = self.world.liveEntities();
        while (it.next()) |e| if (self.world.readComponent(e, kind)) |bytes| return std.mem.bytesToValue(Bird, bytes);
        return null;
    }
    fn thefts(self: *Tower) ?u32 {
        const bytes = self.host.storages.bytes(gull_id) orelse return null;
        return std.mem.bytesToValue(u32, bytes[0..4]);
    }

    /// As the belfry saves (`world_save.zig`): one set of extras, given to the world's save.
    fn save(self: *Tower) ![]u8 {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try self.world.saveWith(try self.host.extras(arena.allocator()), &out);
        return out.toOwnedSlice(gpa);
    }
    fn load(self: *Tower, bytes: []const u8) !mod_host.ModHost.Loaded {
        var saved: scene.save.Saved = .init(gpa);
        defer saved.deinit();
        _ = try self.world.loadOver(bytes, .default, &saved);
        return self.host.loaded(&saved);
    }
};

fn copyTree(into: *std.testing.TmpDir, from: []const u8) !void {
    var tree = try std.Io.Dir.cwd().openDir(testing.io, from, .{ .iterate = true });
    defer tree.close(testing.io);
    var walker = try tree.walk(gpa);
    defer walker.deinit();
    while (try walker.next(testing.io)) |entry| switch (entry.kind) {
        .directory => try into.dir.createDirPath(testing.io, entry.path),
        .file => try tree.copyFile(entry.path, into.dir, entry.path, testing.io, .{}),
        else => {},
    };
}

test "belfry mods: allowed everything, the three run together and each does its own" {
    if (comptime !options.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{});
    defer t.deinit();
    try testing.expect(t.host.running(gull_id));
    try testing.expectEqual(scripting.available, t.host.running(wisp_id));

    // Neap: the belfry's tide, slower, by the ordinary override.
    const tide = t.engine.store.find(.fromString("belfry:tide.main")).?;
    try testing.expect(t.engine.store.package(t.engine.store.get(tide).?.package).?.id.eql(neap_id));

    // Nothing leaves the camera, and the weight lies until the gull's patience is out.
    t.run(patience - 1);
    const was = t.yard().feet;
    try testing.expectEqual(@as(u32, 0), t.thefts().?);
    try testing.expectEqual(Tower.own_camera.position, t.frame(.{}).position);
    if (scripting.available) {
        try testing.expect(t.says("The wisp"));
        try testing.expect(t.says("A weight lies"));
        // Its one light, with the shadow it was allowed.
        try testing.expectEqual(@as(u32, 1), t.host.instances.lights.count());
        try testing.expect(castsShadow(&t));
    }
    try t.runToTheft();
    try testing.expectEqual(@as(u32, 1), t.thefts().?);
    // One look at it, and then the camera is the belfry's again.
    t.step();
    try testing.expect(!t.frame(.{}).position.eql(Tower.own_camera.position));
    t.run(theft - patience);
    try testing.expectEqual(Tower.own_camera.position, t.frame(.{}).position);
    // It lies elsewhere in the yard, on the ground, and the other two where they were.
    const now = t.yard().feet;
    try testing.expect(now.sub(was).length() > 2);
    try testing.expect(@abs(now.x) < 14 and @abs(now.z) < 14 and @abs(now.y - was.y) < 0.6);
    try testing.expectEqual(@as(u32, @intFromEnum(state.Place.lying)), t.yard().place);
    try testing.expectEqual(Vec3.init(1.8, 6, 3.2), t.weight("belfry:weight.loft").feet);
    try testing.expect(t.host.running(gull_id));
}

fn castsShadow(t: *Tower) bool {
    var it = t.host.instances.lights.iterator();
    while (it.next()) |entry| if (entry.value.light.casts_shadow) return true;
    return false;
}

test "belfry mods: allowed nothing, scripts and content run without what they wanted, and no library is opened" {
    if (comptime !options.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{ .native = .refuse, .grants = .refuse });
    defer t.deinit();
    try testing.expect(!t.host.running(gull_id));
    try testing.expectEqual(@as(usize, 0), t.host.native.loader.loaded.items.len);
    try testing.expect(t.world.findComponent(.fromStringUnchecked("gull:bird")) == null);
    t.run(120);
    if (scripting.available) {
        // It lights the way all the same.
        try testing.expect(t.host.running(wisp_id));
        try testing.expectEqual(@as(u32, 1), t.host.instances.lights.count());
        try testing.expect(!castsShadow(&t));
        _ = t.frame(.{});
        try testing.expect(t.says("A weight lies"));
    }
}

/// What each tick decided. One host is bound at a time, so two runs are made in turn and compared.
const Trace = struct {
    ticks: std.ArrayList(struct { bird: Bird, weight: Vec3 }) = .empty,
    fn note(self: *Trace, t: *Tower) !void {
        try self.ticks.append(gpa, .{ .bird = t.bird().?, .weight = t.yard().feet });
    }
    fn expectSame(self: *const Trace, other: *const Trace) !void {
        try testing.expect(self.ticks.items.len > 0);
        try testing.expectEqual(self.ticks.items.len, other.ticks.items.len);
        for (self.ticks.items, other.ticks.items) |a, b| try testing.expectEqual(a, b);
    }
};

test "belfry mods: a refused camera changes nothing a tick decides" {
    if (comptime !options.available) return error.SkipZigTest;
    var traces: [2]Trace = .{ .{}, .{} };
    defer for (&traces) |*trace| trace.ticks.deinit(gpa);
    for ([_]Say{ .allow, .refuse }, &traces) |grants, *trace| {
        var t: Tower = undefined;
        try t.init(.{ .mods = &.{"gull:content"}, .grants = grants });
        defer t.deinit();
        try testing.expect(t.host.running(gull_id));
        t.hurry();
        var looked = false;
        for (0..theft - patience + 60) |_| {
            t.step();
            looked = looked or !t.frame(.{}).position.eql(Tower.own_camera.position);
            try trace.note(&t);
        }
        try testing.expectEqual(grants == .allow, looked);
        try testing.expectEqual(@as(u32, 1), t.thefts().?);
    }
    try traces[0].expectSame(&traces[1]);
}

test "belfry mods: no mod's code runs while a question is left" {
    if (comptime !options.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.prepare(all);
    defer t.deinit();
    try testing.expectError(error.Unanswered, t.host.open(&t.mods));
    try testing.expectEqual(@as(usize, 0), t.host.native.loader.loaded.items.len);
    try testing.expect(!t.host.running(wisp_id));
    // The same host opens once they are answered.
    try t.answer(.refuse, .allow);
    try t.host.open(&t.mods);
    try testing.expectEqual(@as(usize, 0), t.host.native.loader.loaded.items.len);
    try testing.expectEqual(scripting.available, t.host.running(wisp_id));
    try t.populate();
    t.run(2);
}

test "belfry mods: a run with mods replays exactly" {
    if (comptime !options.available) return error.SkipZigTest;
    var saves: [2][]u8 = undefined;
    for (&saves) |*out| {
        var t: Tower = undefined;
        try t.init(.{});
        defer t.deinit();
        t.hurry();
        try t.runToTheft();
        // The keeper goes after it.
        for (0..300) |i| {
            t.keeperOf().feet = .init(8 - @as(f32, @floatFromInt(i)) * 0.01, -1, -10);
            t.step();
        }
        out.* = try t.save();
    }
    defer for (saves) |bytes| gpa.free(bytes);
    try testing.expectEqualSlices(u8, saves[0], saves[1]);
}

test "belfry mods: a save made in mid-theft goes on in a new process as in the one that made it" {
    if (comptime !options.available) return error.SkipZigTest;
    var traces: [2]Trace = .{ .{}, .{} };
    defer for (&traces) |*trace| trace.ticks.deinit(gpa);
    var bytes: []u8 = &.{};
    defer gpa.free(bytes);
    for (&traces, 0..) |*trace, i| {
        var t: Tower = undefined;
        try t.init(.{});
        defer t.deinit();
        if (i == 0) {
            t.hurry();
            try t.runToTheft();
            t.run(30);
            bytes = try t.save();
        } else {
            t.run(100); // somewhere else entirely
            const loaded = try t.load(bytes);
            try testing.expectEqual(@as(usize, 0), loaded.report.missing.len + loaded.report.added.len + loaded.report.changed.len);
        }
        try testing.expectEqual(@as(u32, 1), t.thefts().?);
        try testing.expectEqual(@as(u32, carrying), t.bird().?.mode);
        for (0..theft - patience) |_| {
            try trace.note(&t);
            t.step();
        }
        try testing.expectEqual(@as(u32, 0), t.bird().?.mode);
    }
    try traces[0].expectSame(&traces[1]);
}

test "belfry mods: a mod that is away for a save comes back with what it had" {
    if (comptime !options.available) return error.SkipZigTest;
    var with: []u8 = undefined;
    var had: Bird = undefined;
    {
        var t: Tower = undefined;
        try t.init(.{});
        defer t.deinit();
        t.hurry();
        try t.runToTheft();
        t.run(30);
        had = t.bird().?;
        with = try t.save();
    }
    defer gpa.free(with);
    // Loaded, played and saved by a belfry without either.
    var without: []u8 = undefined;
    {
        var t: Tower = undefined;
        try t.init(.{ .mods = &.{} });
        defer t.deinit();
        const loaded = try t.load(with);
        try testing.expect(loaded.report.missing.len == 3);
        try testing.expect(loaded.restored.kept >= 1);
        t.run(5);
        without = try t.save();
    }
    defer gpa.free(without);
    var t: Tower = undefined;
    try t.init(.{});
    defer t.deinit();
    _ = try t.load(without);
    // Its storage is back.
    try testing.expectEqual(@as(u32, 1), t.thefts().?);
    try testing.expect(had.mode == carrying);
    t.run(1);
    try testing.expect(t.bird() != null);
    try testing.expect(t.host.running(gull_id));
}

/// The script's own log, whose one error a test expects and the runner would fail it for.
const Quiet = struct {
    const Manager = @typeInfo(@FieldType(scripting.Host, "manager")).optional.child;
    const Api = @typeInfo(@FieldType(Manager, "api")).pointer.child;
    const Write = @typeInfo(@typeInfo(@FieldType(Api, "log_write")).optional.child).pointer.child;
    const Args = @typeInfo(Write).@"fn".params;
    const Answer = @typeInfo(Write).@"fn".return_type.?;
    var api: Api = undefined;
    var errors: u32 = 0;

    fn write(_: Args[0].type.?, level: Args[1].type.?, _: Args[2].type.?) callconv(.c) Answer {
        if (level == @intFromEnum(abi.LogLevel.err)) errors += 1;
        return 0;
    }
    fn over(t: *Tower) void {
        const slot = t.host.scripts.manager.?.at(0).?;
        api = slot.api.*;
        api.log_write = &write;
        errors = 0;
        slot.api = &api;
    }
};

test "belfry mods: a script that fails stops alone" {
    if (comptime !options.available) return error.SkipZigTest;
    if (!scripting.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{});
    defer t.deinit();
    t.run(10);
    try t.scratch.dir.writeFile(testing.io, .{ .sub_path = "mods/wisp/scripts/main.lua", .data =
        \\return { state_version = 1, init = function() return {} end, update = function() local gone = nil; gone.there = 1 end }
    });
    Quiet.over(&t);
    _ = t.engine.assets.reloadChanged(gpa);
    t.hurry();
    t.run(10);
    try testing.expectEqual(@as(u32, 1), Quiet.errors);
    try testing.expectEqual(@as(u32, 0), t.host.instances.lights.count());
    try testing.expect(!t.host.running(wisp_id));
    try testing.expect(t.host.running(gull_id));
    try t.runToTheft();
}

test "belfry mods: a mod that starts between a menu and the first frame of play still draws" {
    if (comptime !(options.available and scripting.available)) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{ .mods = &.{"wisp:content"} });
    defer t.deinit();
    // A menu's frame, and then a slow one: its ticks run before it is drawn.
    _ = t.frameIn(.{}, false);
    try testing.expect(!t.says("The wisp"));
    t.run(2);
    _ = t.frame(.{});
    try testing.expect(t.says("The wisp"));
}

test "belfry mods: the wisp rests when it is told to" {
    if (comptime !options.available) return error.SkipZigTest;
    if (!scripting.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{ .mods = &.{"wisp:content"} });
    defer t.deinit();
    t.run(5);
    _ = t.frame(.{});
    _ = t.frame(.{ .next = true });
    _ = t.frame(.{ .accept = true });
    _ = t.frame(.{});
    t.run(2);
    _ = t.frame(.{});
    try testing.expect(t.says("The wisp is resting."));
}

test "belfry mods: a hold ends when the belfry takes it back, and the theft goes on" {
    if (comptime !options.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{ .mods = &.{"gull:content"} });
    defer t.deinit();
    t.hurry();
    try t.runToTheft();
    t.run(5);
    try testing.expect(!t.frame(.{}).position.eql(Tower.own_camera.position));
    t.host.takeBack();
    try testing.expectEqual(Tower.own_camera.position, t.frame(.{}).position);
    t.run(5);
    try testing.expectEqual(Tower.own_camera.position, t.frame(.{}).position);
    try testing.expectEqual(@as(u32, carrying), t.bird().?.mode);
}

test "belfry mods: the gull begins again in a new game, and from a save that makes no sense" {
    if (comptime !options.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{ .mods = &.{"gull:content"} });
    defer t.deinit();
    t.hurry();
    try t.runToTheft();
    t.rulesOf().tick = 0;
    t.step();
    try testing.expectEqual(@as(u32, 0), t.thefts().?);
    try testing.expectEqual(@as(u32, 0), t.bird().?.mode);
    const home = t.bird().?.at;
    const kind = t.world.findComponent(.fromStringUnchecked("gull:bird")).?;
    for ([_]Bird{
        .{ .seen = 0, .weight = 0, .mode = 99, .ticks = 0, .at = home, .to = .zero },
        .{ .seen = 0, .weight = 0, .mode = 3, .ticks = 0, .at = .init(std.math.nan(f32), 0, 0), .to = .zero },
    }) |bad| {
        var it = t.world.liveEntities();
        while (it.next()) |e| if (t.world.getComponent(e, kind)) |bytes| @memcpy(bytes, std.mem.asBytes(&bad));
        t.step();
        try testing.expectEqual(@as(u32, 0), t.bird().?.mode);
        try testing.expectEqual(home, t.bird().?.at);
    }
}

/// What `gull.c` asks with, from content alone: no mod's code.
const Move = extern struct { weight: u64, x: f32, y: f32, z: f32 };

test "belfry mods: a weight moves only as far, where and when a mod may move it" {
    if (comptime !options.available) return error.SkipZigTest;
    var t: Tower = undefined;
    try t.init(.{ .mods = &.{} });
    defer t.deinit();
    const kind = t.world.findComponent(.fromStringUnchecked("belfry:weight_move")).?;
    const yard = core.ContentId.fromString("belfry:weight.yard").hash;
    const start = t.yard().feet;
    const ask = struct {
        fn ask(tower: *Tower, of: scene.ComponentType, move: Move) !u32 {
            const e = try tower.world.create();
            var bytes: [24]u8 = @splat(0);
            @memcpy(bytes[0..@sizeOf(Move)], std.mem.asBytes(&move));
            _ = try tower.world.addComponent(e, of, bytes[0..tower.world.componentInfo(of).?.size]);
            const moved = mod_host.moveWeights(&tower.world);
            // Taken off whatever came of it.
            try testing.expectEqual(@as(u32, 0), tower.world.componentCount(of));
            _ = tower.world.destroy(e);
            return moved;
        }
    }.ask;
    const x, const y, const z = .{ start.x, start.y, start.z };
    try testing.expectEqual(@as(u32, 0), try ask(&t, kind, .{ .weight = yard, .x = x + 3.1, .y = y, .z = z }));
    try testing.expectEqual(@as(u32, 0), try ask(&t, kind, .{ .weight = yard, .x = std.math.nan(f32), .y = y, .z = z }));
    try testing.expectEqual(@as(u32, 0), try ask(&t, kind, .{ .weight = yard, .x = x, .y = y - 1.5, .z = z }));
    try testing.expectEqual(@as(u32, 0), try ask(&t, kind, .{ .weight = 7, .x = x, .y = y, .z = z }));
    t.yard().place = @intFromEnum(state.Place.carried);
    try testing.expectEqual(@as(u32, 0), try ask(&t, kind, .{ .weight = yard, .x = x + 1, .y = y, .z = z }));
    t.yard().place = @intFromEnum(state.Place.lying);
    t.rulesOf().phase = @intFromEnum(state.Phase.paused);
    try testing.expectEqual(@as(u32, 0), try ask(&t, kind, .{ .weight = yard, .x = x + 1, .y = y, .z = z }));
    t.rulesOf().phase = @intFromEnum(state.Phase.playing);
    try testing.expectEqual(start, t.yard().feet);
    t.yard().on_lift = true;
    try testing.expectEqual(@as(u32, 1), try ask(&t, kind, .{ .weight = yard, .x = x + 1, .y = y, .z = z }));
    try testing.expectEqual(Vec3.init(x + 1, y, z), t.yard().feet);
    try testing.expect(!t.yard().on_lift);
}
