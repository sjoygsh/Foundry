//! A script's components and state through a save, against the real table (`docs/design/
//! saves.md` §6, M47 Step 5).
//!
//! The package declares `demo:lit` in content, as a `foundry:component_type`, and its binding 2
//! script spawns a lamp and writes the lamp's fields through `foundry.component_set`. A save
//! carries the world and the script's state, the ledger with it. The next session runs the
//! package at version 2: `demo:lit` changed in a way no shape shows (a field renamed), so the
//! script's own `migrations` table converts the lamp while the save loads, and its `migrate`
//! carries its state across. A third session loads that save as it is, and saves it again
//! byte for byte.

const std = @import("std");
const core = @import("core");
const asset = @import("asset");
const data = @import("data");
const platform = @import("platform");
const rhi = @import("rhi");
const scene = @import("scene");
const app = @import("app");
const mod = @import("mod");
const abi = @import("abi");
const script = @import("script");
const ui = @import("ui");

const testing = std.testing;
const gpa = testing.allocator;
const TestEngine = app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device);
const TestHost = abi.HostOf(TestEngine);
const Table = abi.TableOf(TestHost);

const core_package_source =
    \\foundry:mod foundry:core {
    \\    name "Foundry Core"
    \\    version 1
    \\    license "Apache-2.0"
    \\}
;

/// Version 1 of the package: `demo:lit` with `lit_at`.
pub const package_v1 =
    \\foundry:mod demo:mod {
    \\    name "Lamps"
    \\    version 1
    \\    license "Apache-2.0"
    \\    requires [ { id foundry:core } ]
    \\}
    \\@schema demo:colour { r f32 }
    \\demo:colour demo:red { r 1 }
    \\demo:colour demo:green { r 0 }
    \\@schema demo:lit { lit_at i64  colour id }
    \\foundry:component_type demo:lit { schema demo:lit }
    \\demo:lit demo:lamp_lit { lit_at 0  colour demo:red }
    \\foundry:entity demo:lamp { components [ demo:lamp_lit ] }
    \\foundry:script demo:scripts.main { source "scripts/main.lua"  language "lua-5.5" }
;

/// Version 2: `lit_at` is gone and `since_tick` means what it meant, which only the package's
/// own code knows; `brightness` is new.
const package_v2 =
    \\foundry:mod demo:mod {
    \\    name "Lamps"
    \\    version 2
    \\    license "Apache-2.0"
    \\    requires [ { id foundry:core } ]
    \\}
    \\@schema demo:colour { r f32 }
    \\demo:colour demo:red { r 1 }
    \\demo:colour demo:green { r 0 }
    \\@schema demo:lit { colour id  since_tick i64 (since 2) (default 0)  brightness f32 (since 2) (default 1) }
    \\foundry:component_type demo:lit { schema demo:lit }
    \\demo:lit demo:lamp_lit { colour demo:red }
    \\foundry:entity demo:lamp { components [ demo:lamp_lit ] }
    \\foundry:script demo:scripts.main { source "scripts/main.lua"  language "lua-5.5" }
;

/// Lights one lamp, once, writing its fields through binding 2.
const script_v1 =
    \\local lit = foundry.world_find_component_type("demo:lit")
    \\return {
    \\    state_version = 1,
    \\    init = function() return { lit = 0 } end,
    \\    update = function(state, step)
    \\        if state.lit ~= 0 then return end
    \\        local lamp = foundry.world_spawn(foundry.id_from_string("demo:lamp"))
    \\        assert(foundry.component_set(lamp, lit, "lit_at", step.tick) == true)
    \\        assert(foundry.component_set(lamp, lit, "colour", "demo:green") == true)
    \\        assert(foundry.component_get(lamp, lit, "lit_at") == step.tick)
    \\        assert(foundry.component_get(lamp, lit, "colour") == foundry.id_from_string("demo:green"))
    \\        state.lamp = lamp
    \\        state.lit = step.tick
    \\    end,
    \\}
;

/// Version 2: converts the lamp from version 1, carries its state, and turns the lamp up
/// through the handle its state kept.
const script_v2 =
    \\local lit = foundry.world_find_component_type("demo:lit")
    \\return {
    \\    state_version = 2,
    \\    init = function() return { lit = 0, seen = 0 } end,
    \\    migrate = function(old, version)
    \\        return { lamp = old.lamp, lit = old.lit, from = version, seen = 0 }
    \\    end,
    \\    migrations = {
    \\        ["demo:lit"] = {
    \\            [1] = function(old)
    \\                return { colour = old.colour, since_tick = old.lit_at, brightness = 0.5 }
    \\            end,
    \\        },
    \\    },
    \\    update = function(state, step)
    \\        if state.lamp == nil or state.seen ~= 0 then return end
    \\        assert(state.from == 1)
    \\        assert(foundry.component_get(state.lamp, lit, "since_tick") == state.lit)
    \\        assert(foundry.component_get(state.lamp, lit, "brightness") == 0.5)
    \\        assert(foundry.component_set(state.lamp, lit, "brightness", 1.0) == true)
    \\        state.seen = step.tick
    \\    end,
    \\}
;

fn writePackage(os: *platform.Os, dir: []const u8, name: []const u8, version: u32, source: []const u8) !void {
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try mod.schemas.registerAll(gpa, &registry);
    try scene.schemas.registerAll(gpa, &registry);
    try asset.schemas.registerAll(gpa, &registry);

    const colon = std.mem.indexOfScalar(u8, name, ':').?;
    var doc = try data.parser.parse(gpa, "mod.fdt", source, .{ .namespace = name[0..colon] }, &diags);
    defer doc.deinit(gpa);
    var package = try data.check.Package.init(gpa, name, version, .default);
    defer package.deinit(gpa);
    package.addDocument(gpa, &doc, &registry, &diags) catch |err| {
        for (diags.items.items) |d| std.debug.print("{s}\n", .{d.message});
        return err;
    };
    try testing.expectEqual(@as(usize, 0), diags.count());

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try data.fpk.write(gpa, &package, &registry, &bytes);
    const file_name = try std.fmt.allocPrint(gpa, "{s}.fpk", .{name[0..colon]});
    defer gpa.free(file_name);
    const path = try platform.os.joinPath(gpa, &.{ dir, file_name });
    defer gpa.free(path);
    try os.writeFile(path, bytes.items);
}

/// A position no package declares, registered by the game's own code.
const Position = struct {
    pub const component = "demo:position";
    x: f32,
    y: f32,
};

/// One run of the game: an engine with the package at one version, its world, storage, host
/// and script manager, assembled as `app` and a game assemble them.
pub const Session = struct {
    tmp: std.testing.TmpDir,
    path_buf: [std.Io.Dir.max_path_bytes]u8,
    os: *platform.Os,
    engine: *TestEngine,
    world: scene.World,
    storages: scene.Storages,
    host: TestHost,
    self: abi.Mod,
    script_loader: asset.ScriptSourceLoader,
    manager: script.Manager,
    slot: *script.Slot,
    lit: scene.ComponentType,
    packages: []data.package_set.Package,
    report_arena: std.heap.ArenaAllocator,
    report: scene.PackageReport = undefined,

    fn init(self: *Session, package_source: []const u8, script_source: []const u8, binding: u32) !void {
        return self.initWith(package_source, script_source, binding, .{});
    }

    /// What a host may hand its mods besides a world.
    pub const Extras = struct {
        policy: ?abi.PolicySource = null,
        input: ?*const app.InputSources = null,
        info: ?app.HostInfo = null,
        /// A UI for a frame the caller runs, which makes this a host that calls frames.
        ui: ?*ui.Context = null,
    };

    pub fn initWith(self: *Session, package_source: []const u8, script_source: []const u8, binding: u32, extras: Extras) !void {
        self.tmp = testing.tmpDir(.{});
        const content_dir = self.path_buf[0..try self.tmp.dir.realPath(testing.io, &self.path_buf)];
        self.os = try platform.Os.init(gpa, .{ .app_name = "foundry-script-saves", .env = &.{} });
        try writePackage(self.os, content_dir, "foundry:core", 1, core_package_source);
        // The manifest's version is the package's own.
        const version: u32 = if (std.mem.indexOf(u8, package_source, "version 2") != null) 2 else 1;
        try writePackage(self.os, content_dir, "demo:mod", version, package_source);
        const scripts = try platform.os.joinPath(gpa, &.{ content_dir, "demo", "scripts" });
        defer gpa.free(scripts);
        try self.os.createDirPath(scripts);
        const entry_path = try platform.os.joinPath(gpa, &.{ scripts, "main.lua" });
        defer gpa.free(entry_path);
        try self.os.writeFile(entry_path, script_source);

        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        var found = try mod.discover(gpa, self.os, content_dir, .{}, &diags);
        defer found.deinit();
        for (diags.items.items) |d| std.debug.print("{s}\n", .{d.message});
        var resolution = try mod.resolve(gpa, found.candidates, .{
            .required = &.{core.ContentId.fromString("foundry:core")},
            .enabled = &.{core.ContentId.fromString("demo:mod")},
        }, &diags);
        defer resolution.deinit();
        const order = try gpa.alloc(app.ContentPackage, resolution.order.len);
        defer gpa.free(order);
        for (resolution.order, order) |e, *p| p.* = .{ .base_dir = e.base_dir, .file = e.file, .root = e.root };

        self.engine = try TestEngine.init(gpa, .{
            .headless = true,
            .content_dir = content_dir,
            .content = order,
            .log_capture = null,
        });
        self.script_loader = .{};
        try self.engine.assets.registerLoader(gpa, self.script_loader.assetLoader());
        self.packages = try self.engine.packageSet(gpa);

        self.world = .init(gpa, &self.engine.schemas, .default);
        // Every declared component type, before any entity exists: what `app` does at load.
        try testing.expectEqual(@as(u32, 1), try scene.record_component.registerFromStore(&self.world, &self.engine.store, &self.engine.schemas));
        _ = try self.world.registerComponent(scene.componentType(Position));
        self.lit = self.world.findComponent(data.SchemaId.fromStringUnchecked("demo:lit")).?;
        self.storages = .init(gpa);
        self.report_arena = .init(gpa);
        self.host = .{
            .engine = self.engine,
            .world = &self.world,
            .storages = &self.storages,
            .script_source_loader = &self.script_loader,
            .policy = extras.policy,
            .input = extras.input,
            .info = extras.info,
            .ui_context = extras.ui,
            .ui_input = if (extras.ui != null) .{} else null,
            .calls_frames = extras.ui != null,
        };
        self.host.bind();
        self.self = try self.host.issueMod(core.ContentId.fromString("demo:mod"), "demo:mod");

        self.manager = try script.Manager.init(gpa, @ptrCast(&Table.getApi), .{});
        self.slot = try self.manager.add(.{
            .package = core.ContentId.fromString("demo:mod"),
            .package_name = "demo:mod",
            .entry = core.ContentId.fromString("demo:scripts.main"),
            .binding = binding,
            .self = self.self.bits,
        });
        // The package's state is its storage.
        try self.storages.registerState(core.ContentId.fromString("demo:mod"));
        self.manager.activateAll();
    }

    pub fn deinit(self: *Session) void {
        self.manager.deinit();
        self.host.unbind();
        self.report_arena.deinit();
        self.storages.deinit();
        self.world.deinit();
        gpa.free(self.packages);
        self.engine.deinit();
        self.os.deinit();
        self.tmp.cleanup();
    }

    pub fn tick(self: *Session, from: u64, to: u64) void {
        var t = from;
        while (t <= to) : (t += 1) self.world.update(.{ .tick = t, .delta = .fromNanos(16_666_667) });
    }

    /// The game's F5: the script's state into its storage, then the world with the package
    /// set and every package's storage.
    pub fn save(self: *Session, out: *std.ArrayList(u8)) !void {
        if (try self.manager.saveState(self.slot)) |state| {
            defer gpa.free(state.bytes);
            try self.storages.setState(core.ContentId.fromString("demo:mod"), state.version, state.bytes);
        }
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        try self.world.saveWith(try self.storages.extras(arena.allocator(), self.packages), out);
    }

    /// The game's F9, in the order `saves.md` §6 gives: the world, then the storage, then
    /// each script's state, which is checked against what it owned when it was saved.
    fn load(self: *Session, bytes: []const u8) !struct { summary: scene.SaveSummary, loaded: script.Loaded } {
        var saved: scene.save.Saved = .init(gpa);
        defer saved.deinit();
        const summary = try self.world.loadWith(bytes, .default, &saved);
        self.report = try scene.save.compare(self.report_arena.allocator(), &saved, self.packages);
        self.host.package_report = &self.report;
        _ = self.storages.restore(&saved);
        const state = self.storages.state(core.ContentId.fromString("demo:mod"));
        const loaded = self.manager.loadState(self.slot, if (state) |s| s.version else 0, if (state) |s| s.bytes else null);
        return .{ .summary = summary, .loaded = loaded };
    }

    /// The one lamp, and its fields as its type's own codec reads them.
    fn lamp(self: *Session, arena: std.mem.Allocator) !data.fpk.Fields {
        var it = self.world.query(&.{self.lit});
        const found = it.next() orelse return error.TestUnexpectedResult;
        try testing.expect(it.next() == null);
        return (try self.world.describeComponent(arena, found, self.lit)) orelse error.TestUnexpectedResult;
    }
};

test "a script's component and state survive a save, and its migrations run on a version change" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    // Session one: the package at version 1 lights its lamp on the first tick.
    var first: std.ArrayList(u8) = .empty;
    defer first.deinit(gpa);
    {
        var s: Session = undefined;
        try s.init(package_v1, script_v1, 2);
        defer s.deinit();
        try testing.expectEqual(script.Status.ready, s.slot.status);
        s.tick(1, 3);
        try testing.expectEqual(script.Status.ready, s.slot.status);
        try testing.expectEqual(@as(u32, 1), s.slot.ownedCount());
        const lamp = try s.lamp(arena.allocator());
        try testing.expectEqual(@as(i64, 1), (try lamp.intAt(0)).?);
        try testing.expect((try lamp.idAt(1)).?.eql(core.ContentId.fromString("demo:green")));
        try s.save(&first);
    }

    // Session two: version 2. The lamp converts in Lua as the save loads, the state migrates,
    // and the next tick turns the lamp up through the handle the state kept.
    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(gpa);
    {
        var s: Session = undefined;
        try s.init(package_v2, script_v2, 2);
        defer s.deinit();
        try testing.expectEqual(script.Status.ready, s.slot.status);
        const loaded = try s.load(first.items);
        try testing.expectEqual(@as(u32, 1), loaded.summary.migrated_types);
        try testing.expectEqual(@as(u32, 0), loaded.summary.unmigrated_types);
        try testing.expectEqual(script.Loaded.migrated, loaded.loaded);
        try testing.expectEqual(@as(usize, 1), s.report.changed.len);
        try testing.expectEqual(@as(u32, 1), s.slot.ownedCount());

        var lamp = try s.lamp(arena.allocator());
        try testing.expect((try lamp.idAt(0)).?.eql(core.ContentId.fromString("demo:green")));
        try testing.expectEqual(@as(i64, 1), (try lamp.intAt(1)).?);
        try testing.expectEqual(@as(f64, 0.5), (try lamp.floatAt(2)).?);

        s.tick(4, 4);
        try testing.expectEqual(script.Status.ready, s.slot.status);
        lamp = try s.lamp(arena.allocator());
        try testing.expectEqual(@as(f64, 1.0), (try lamp.floatAt(2)).?);
        try s.save(&second);
    }

    // Session three: the same version. Nothing converts; the state is restored as it was.
    {
        var s: Session = undefined;
        try s.init(package_v2, script_v2, 2);
        defer s.deinit();
        const loaded = try s.load(second.items);
        try testing.expectEqual(@as(u32, 0), loaded.summary.migrated_types);
        try testing.expectEqual(script.Loaded.restored, loaded.loaded);
        try testing.expect(s.report.same());
        s.tick(5, 6);
        try testing.expectEqual(script.Status.ready, s.slot.status);
        const lamp = try s.lamp(arena.allocator());
        try testing.expectEqual(@as(f64, 1.0), (try lamp.floatAt(2)).?);
        var again: std.ArrayList(u8) = .empty;
        defer again.deinit(gpa);
        try s.save(&again);
        try testing.expectEqualSlices(u8, second.items, again.items);
    }
}

test "a save with no state for the package starts it from init, owning nothing" {
    var empty: std.ArrayList(u8) = .empty;
    defer empty.deinit(gpa);
    {
        var s: Session = undefined;
        try s.init(package_v1, script_v1, 2);
        defer s.deinit();
        // Saved before the package ever ran an update: its state is init's, and it owns nothing.
        s.storages.deinit();
        s.storages = .init(gpa);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        try s.world.saveWith(try s.storages.extras(arena.allocator(), s.packages), &empty);
    }
    var s: Session = undefined;
    try s.init(package_v1, script_v1, 2);
    defer s.deinit();
    s.tick(1, 1);
    try testing.expectEqual(@as(u32, 1), s.slot.ownedCount());
    // Loading into a world that already has entities is the host's problem, not this test's:
    // a fresh world takes the save.
    s.world.deinit();
    s.world = .init(gpa, &s.engine.schemas, .default);
    _ = try scene.record_component.registerFromStore(&s.world, &s.engine.store, &s.engine.schemas);
    const loaded = try s.load(empty.items);
    try testing.expectEqual(script.Loaded.initialised, loaded.loaded);
    try testing.expectEqual(@as(u32, 0), s.slot.ownedCount());
}

test "binding 1 has no component calls; binding 2 writes only what the package spawned" {
    var s: Session = undefined;
    try s.init(package_v1, script_v1, 2);
    defer s.deinit();

    // Binding 1, unchanged: the calls are absent.
    {
        var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
        var runtime: script.Runtime = .{};
        try runtime.init(gpa, .{ .get_api = @ptrCast(&Table.getApi), .self = s.self.bits, .ledger = &ledger, .binding = 1 });
        defer runtime.deinit();
        try testing.expectEqual(@as(i64, 1), try runtime.run(
            \\return (foundry.component_get == nil and foundry.component_set == nil) and 1 or 0
        , .prepare));
    }

    // Binding 2: a lamp it spawned is its to write; a lamp the game spawned is not, even of
    // the package's own type; and writing is an update's alone.
    var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var runtime: script.Runtime = .{};
    try runtime.init(gpa, .{ .get_api = @ptrCast(&Table.getApi), .self = s.self.bits, .ledger = &ledger, .binding = 2 });
    defer runtime.deinit();
    try testing.expectEqual(@as(i64, 7), try runtime.run(
        \\lit = foundry.world_find_component_type("demo:lit")
        \\lamp = foundry.world_spawn(foundry.id_from_string("demo:lamp"))
        \\assert(foundry.component_set(lamp, lit, "lit_at", 7) == true)
        \\return foundry.component_get(lamp, lit, "lit_at")
    , .update));
    // A field it does not have, and values the field cannot hold, are refused by name.
    const refusals = [_][]const u8{
        "foundry.component_set(lamp, lit, \"nowhere\", 1) return 0",
        "foundry.component_set(lamp, lit, \"lit_at\", \"seven\") return 0",
        "foundry.component_set(lamp, lit, \"lit_at\", 1.5) return 0",
        "foundry.component_set(lamp, lit, \"colour\", 3) return 0",
    };
    for (refusals) |source| {
        try testing.expectError(error.RuntimeFailed, runtime.run(source, .update));
        try testing.expectEqual(script.Category.invalid_argument, runtime.category());
    }
    const game_lamp = try s.world.spawn(&s.engine.store, core.ContentId.fromString("demo:lamp"));
    _ = game_lamp;
    try testing.expectError(error.RuntimeFailed, runtime.run(
        \\local lit = foundry.world_find_component_type("demo:lit")
        \\local _, walk = foundry.world_next_entity()
        \\local lamp = foundry.world_next_entity(walk)
        \\foundry.component_set(lamp, lit, "lit_at", 5)
        \\return 0
    , .update));
    try testing.expectEqual(script.Category.contract, runtime.category());
    try testing.expectError(error.RuntimeFailed, runtime.run(
        \\local lit = foundry.world_find_component_type("demo:lit")
        \\foundry.component_set(foundry.world_next_entity(), lit, "lit_at", 5)
        \\return 0
    , .prepare));
    try testing.expectEqual(script.Category.contract, runtime.category());
}

test "the table lets a package write and convert only the types its own package declares" {
    var s: Session = undefined;
    try s.init(package_v1, script_v1, 2);
    defer s.deinit();
    const v9 = &Table.v9;
    const lamp = try s.world.spawn(&s.engine.store, core.ContentId.fromString("demo:lamp"));
    const lit: abi.ComponentType = .wrap(s.lit);
    const position: abi.ComponentType = .wrap(s.world.findComponent(data.SchemaId.fromStringUnchecked("demo:position")).?);
    const entity: abi.Entity = .wrap(lamp);
    const other = try s.host.issueMod(core.ContentId.fromString("other:mod"), "other:mod");

    // Its own package's declared type: written, its field offsets published.
    try testing.expectEqual(abi.Result.ok, v9.world_component_set_i64(s.self, entity, lit, 0, 9));
    var at: u32 = 99;
    try testing.expectEqual(abi.Result.ok, v9.world_component_type_field_offset(lit, 1, &at));
    try testing.expectEqual(@as(u32, 8), at);
    // Another package's: refused, to write and to convert.
    try testing.expectEqual(abi.Result.refused, v9.world_component_set_i64(other, entity, lit, 0, 9));
    const converter: abi.save.Converter = .{ .from_version = 1, .ctx = null, .convert = &declineAll };
    try testing.expectEqual(abi.Result.refused, v9.world_component_converters(other, lit, @ptrCast(&converter), 1));
    // A type the game registered in code is declared by no package.
    try testing.expectEqual(abi.Result.refused, v9.world_component_converters(s.self, position, @ptrCast(&converter), 1));
    try testing.expectEqual(abi.Result.unsupported, v9.world_component_type_field_offset(position, 0, &at));
    // demo:lit is at version 1, so no converter can be from a version before it.
    try testing.expectEqual(abi.Result.invalid_argument, v9.world_component_converters(s.self, lit, @ptrCast(&converter), 1));
}

fn declineAll(ctx: ?*anyopaque, old: abi.Record, old_version: u32, out: ?*anyopaque) callconv(.c) abi.Result {
    _ = .{ ctx, old, old_version, out };
    return .refused;
}

test "a migration that returns a value its field cannot hold leaves the type out of the load" {
    var first: std.ArrayList(u8) = .empty;
    defer first.deinit(gpa);
    {
        var s: Session = undefined;
        try s.init(package_v1, script_v1, 2);
        defer s.deinit();
        s.tick(1, 1);
        try s.save(&first);
    }
    const bad =
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\    migrations = { ["demo:lit"] = { [1] = function(old) return { brightness = "bright" } end } } }
    ;
    var s: Session = undefined;
    try s.init(package_v2, bad, 2);
    defer s.deinit();
    try testing.expectEqual(script.Status.ready, s.slot.status);
    var saved: scene.save.Saved = .init(gpa);
    defer saved.deinit();
    const summary = try s.world.loadWith(first.items, .default, &saved);
    try testing.expectEqual(@as(u32, 1), summary.unmigrated_types);
    var it = s.world.query(&.{s.lit});
    try testing.expect(it.next() == null);
    // The package is still running: a conversion it could not do is the load's to count.
    try testing.expectEqual(script.Status.ready, s.slot.status);
}
