//! Binding 1 against the **real table**, a real world and real merged content.
//!
//! The fake-table tests say what the bridge does with an answer; this says what the engine
//! actually answers. The script reaches the engine exactly as a native mod does — through
//! the `FoundryGetApi` the host hands it — so nothing here is a shortcut the public boundary
//! does not have.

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

const testing = std.testing;
const gpa = testing.allocator;
const TestEngine = app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device);
const TestHost = abi.HostOf(TestEngine);
const Table = abi.TableOf(TestHost);

/// Engine-shaped and therefore savable, which is what lets a template build it.
///
/// The fields carry no Zig default because the package declares the same schema without
/// one: a derived default becomes a schema default, and two declarations of one schema that
/// disagree about a default disagree about what content means.
const Position = struct {
    pub const component = "demo:position";
    x: f32,
    y: f32,
};

const package_source =
    \\foundry:mod demo:mod {
    \\    name "Scripted Demo"
    \\    version 1
    \\    license "Apache-2.0"
    \\    requires [ { id foundry:core } ]
    \\}
    \\@schema demo:position { x f32  y f32 }
    \\@schema demo:config { delay i64  spawn id  label string }
    \\demo:config demo:encounter { delay 3  spawn demo:goblin  label "wave" }
    \\demo:position demo:at_origin { x 1  y 2 }
    \\foundry:entity demo:goblin { components [ demo:at_origin ] }
    \\foundry:script demo:scripts.main { source "scripts/main.lua"  language "lua-5.5" }
;

const core_package_source =
    \\foundry:mod foundry:core {
    \\    name "Foundry Core"
    \\    version 1
    \\    license "Apache-2.0"
    \\}
;

/// What a package's script actually looks like: the module of scripting.md §11, reading its
/// own content at load, keeping what it needs in state, and spawning on a tick it decides.
const encounter_source =
    \\local config = foundry.content_find("demo:encounter")
    \\local delay = foundry.record_get_i64(config, foundry.record_field_index(config, "delay"))
    \\local template = foundry.record_get_id(config, foundry.record_field_index(config, "spawn"))
    \\
    \\return {
    \\    state_version = 1,
    \\    init = function()
    \\        return { spawned = 0, next_tick = delay, owned = {} }
    \\    end,
    \\    update = function(state, step)
    \\        if step.tick < state.next_tick then return end
    \\        local made = foundry.world_spawn(template)
    \\        if made == nil then return end
    \\        state.spawned = state.spawned + 1
    \\        state.owned[state.spawned] = made
    \\        state.next_tick = step.tick + delay
    \\        foundry.log_write("info", "spawned " .. tostring(state.spawned))
    \\    end,
    \\}
;

/// The same package, edited: a new state version, a `migrate` that carries the old state
/// across, and code that clears away what the previous VM spawned — using the very handles
/// that VM put in its state (scripting.md §11, §12).
const cleanup_source =
    \\return {
    \\    state_version = 2,
    \\    init = function() return { spawned = 0, cleared = 0, owned = {} } end,
    \\    migrate = function(old, version)
    \\        return { spawned = old.spawned, cleared = 0, owned = old.owned, from = version }
    \\    end,
    \\    update = function(state, step)
    \\        local last = 0
    \\        for i = 1, 32 do if state.owned[i] ~= nil then last = i end end
    \\        if last == 0 then return end
    \\        foundry.world_destroy_entity(state.owned[last])
    \\        state.owned[last] = nil
    \\        state.cleared = state.cleared + 1
    \\        foundry.log_write("info", "cleared " .. tostring(state.cleared))
    \\    end,
    \\}
;

fn writePackage(os: *platform.Os, dir: []const u8, name: []const u8, source: []const u8) !void {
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

    var package = try data.check.Package.init(gpa, name, 1, .default);
    defer package.deinit(gpa);
    try package.addDocument(gpa, &doc, &registry, &diags);

    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try data.fpk.write(gpa, &package, &registry, &bytes);

    const file_name = try std.fmt.allocPrint(gpa, "{s}.fpk", .{name[0..colon]});
    defer gpa.free(file_name);
    const path = try platform.os.joinPath(gpa, &.{ dir, file_name });
    defer gpa.free(path);
    try os.writeFile(path, bytes.items);
}

/// Everything a host owns, assembled the way `app` and a game assemble it.
pub const Fixture = struct {
    /// What `demo:mod` is made of, and whatever it loads with.
    pub const Setup = struct {
        package: []const u8 = package_source,
        /// Under the package's folder.
        files: []const [2][]const u8 = &.{.{ "scripts/main.lua", encounter_source }},
        library: ?[]const u8 = null,
        library_files: []const [2][]const u8 = &.{},
    };

    /// What the resolver says `demo:mod` requires, by name.
    requires_buf: [4][32]u8,
    requires: [4][]const u8,
    requires_count: usize,
    tmp: std.testing.TmpDir,
    path_buf: [std.Io.Dir.max_path_bytes]u8,
    installed_dir: []u8,
    user_mods_dir: []u8,
    os: *platform.Os,
    engine: *TestEngine,
    world: scene.World,
    host: TestHost,
    self: abi.Mod,
    position: scene.ComponentType,
    /// The host's own source loader. Its address is its identity: `script_source_copy`
    /// refuses a payload this exact loader did not make (step 3).
    script_loader: asset.ScriptSourceLoader,

    /// `world_allocator` is the world's own, so a test can make the world run out of memory
    /// without starving the engine that has to report it.
    fn init(self: *Fixture, world_allocator: std.mem.Allocator) !void {
        return self.initWith(world_allocator, .{});
    }

    fn install(self: *Fixture, folder: []const u8, files: []const [2][]const u8) !void {
        for (files) |file| {
            const path = try platform.os.joinPath(gpa, &.{ self.user_mods_dir, folder, file[0] });
            defer gpa.free(path);
            try self.os.createDirPath(std.fs.path.dirname(path).?);
            try self.os.writeFile(path, file[1]);
        }
    }

    pub fn initWith(self: *Fixture, world_allocator: std.mem.Allocator, setup: Setup) !void {
        self.tmp = testing.tmpDir(.{});
        const path_len = try self.tmp.dir.realPath(testing.io, &self.path_buf);
        const content_dir = self.path_buf[0..path_len];

        self.os = try platform.Os.init(gpa, .{ .app_name = "foundry-script-bindings", .env = &.{} });
        // Two roots, neither related to cwd. Their names deliberately exercise spaces and
        // non-ASCII host paths; content never sees either spelling.
        self.installed_dir = try platform.os.joinPath(gpa, &.{ content_dir, "Read Only Install" });
        self.user_mods_dir = try platform.os.joinPath(gpa, &.{ content_dir, "User Móds" });
        try self.os.createDirPath(self.installed_dir);
        try self.os.createDirPath(self.user_mods_dir);
        try writePackage(self.os, self.installed_dir, "foundry:core", core_package_source);
        try writePackage(self.os, self.user_mods_dir, "demo:mod", setup.package);
        if (setup.library) |library| try writePackage(self.os, self.user_mods_dir, "lib:content", library);
        // A script is a file in the package, reached by the path its record names and by
        // nothing else. Writing it here is what a package author does with an editor.
        try self.install("demo", setup.files);
        try self.install("lib", setup.library_files);

        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        var installed = try mod.discover(gpa, self.os, self.installed_dir, .{}, &diags);
        defer installed.deinit();
        var user = try mod.discover(gpa, self.os, self.user_mods_dir, .{}, &diags);
        defer user.deinit();
        var candidates: std.ArrayList(mod.Candidate) = .empty;
        defer candidates.deinit(gpa);
        try candidates.appendSlice(gpa, installed.candidates);
        try candidates.appendSlice(gpa, user.candidates);
        var resolution = try mod.resolve(gpa, candidates.items, .{
            .required = &.{core.ContentId.fromString("foundry:core")},
            .enabled = if (setup.library == null) &.{.fromString("demo:mod")} else &.{ .fromString("demo:mod"), .fromString("lib:content") },
        }, &diags);
        defer resolution.deinit();
        try testing.expectEqual(@as(usize, if (setup.library == null) 2 else 3), resolution.order.len);
        const mine = resolution.order[resolution.order.len - 1];
        self.requires_count = mine.requires.len;
        for (mine.requires, self.requires_buf[0..mine.requires.len], self.requires[0..mine.requires.len]) |name, *buf, *kept| {
            @memcpy(buf[0..name.len], name);
            kept.* = buf[0..name.len];
        }

        const packages = try gpa.alloc(app.ContentPackage, resolution.order.len);
        defer gpa.free(packages);
        for (resolution.order, packages) |entry, *package| package.* = .{
            .base_dir = entry.base_dir,
            .file = entry.file,
            .root = entry.root,
        };

        self.engine = try TestEngine.init(gpa, .{
            .headless = true,
            .content_dir = self.installed_dir,
            .content = packages,
            .log_capture = null,
        });

        self.script_loader = .{};
        try self.engine.assets.registerLoader(gpa, self.script_loader.assetLoader());

        self.world = .init(world_allocator, &self.engine.schemas, .default);
        self.position = try self.world.registerComponent(scene.componentType(Position));
        self.host = .{
            .engine = self.engine,
            .world = &self.world,
            .script_source_loader = &self.script_loader,
        };
        self.host.bind();
        self.self = try self.host.issueMod(core.ContentId.fromString("demo:mod"), "demo:mod");
    }

    pub fn deinit(self: *Fixture) void {
        self.host.unbind();
        self.world.deinit();
        self.engine.deinit();
        self.os.deinit();
        gpa.free(self.user_mods_dir);
        gpa.free(self.installed_dir);
        self.tmp.cleanup();
    }

    /// Edits the package's script on disk and reloads the asset behind it — which is the
    /// whole of what a development host does before it polls (`scripting.md` §12). The
    /// asset handle does not change and neither does the manager's reference to it; what
    /// changes is the payload behind it, and the revision that says so.
    fn rewriteScript(self: *Fixture, source: []const u8) !void {
        return self.rewrite("demo", "scripts/main.lua", "demo:scripts.main", source);
    }

    pub fn rewrite(self: *Fixture, folder: []const u8, file: []const u8, id: []const u8, source: []const u8) !void {
        try self.install(folder, &.{.{ file, source }});
        const handle = try self.engine.assets.acquire(gpa, core.ContentId.fromString(id));
        defer self.engine.assets.release(handle);
        try self.engine.assets.reload(gpa, handle);
    }

    /// The descriptor an application builds from a resolved package, written out because
    /// that conversion is the application's and not `script`'s (§3).
    pub fn descriptor(self: *Fixture) script.Descriptor {
        return .{
            .package = core.ContentId.fromString("demo:mod"),
            .package_name = "demo:mod",
            .entry = core.ContentId.fromString("demo:scripts.main"),
            .binding = 1,
            .self = self.self.bits,
            .requires = self.requires[0..self.requires_count],
        };
    }

    fn runtime(self: *Fixture, ledger: *script.Ledger, config: script.Config) !script.Runtime {
        return runtimeFor(ledger, config, self.self.bits);
    }

    fn runtimeFor(ledger: *script.Ledger, config: script.Config, self_bits: u64) !script.Runtime {
        var full = config;
        full.get_api = @ptrCast(&Table.getApi);
        full.self = self_bits;
        full.ledger = ledger;
        var value: script.Runtime = .{};
        try value.init(gpa, full);
        return value;
    }

    fn reloadSource(self: *Fixture) !void {
        const handle = try self.engine.assets.acquire(gpa, core.ContentId.fromString("demo:scripts.main"));
        defer self.engine.assets.release(handle);
        try self.engine.assets.reload(gpa, handle);
    }
};

/// The table a manager asks, as a host hands it.
pub const getApi: script.c.FoundryGetApi = @ptrCast(&Table.getApi);

test "a script reads merged content and spawns, inspects and removes its own entity" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var runtime = try fixture.runtime(&ledger, .{});
    defer runtime.deinit();

    // Preparation reads the content the package shipped, exactly as an `init` will.
    const read =
        \\local config = foundry.content_find("demo:encounter")
        \\assert(foundry.record_name(config) == "demo:encounter")
        \\assert(foundry.record_schema(config) == foundry.schema_id("demo:config"))
        \\local delay = foundry.record_field_index(config, "delay")
        \\assert(foundry.record_field_type(config, delay) == "i64")
        \\template = foundry.record_get_id(config, foundry.record_field_index(config, "spawn"))
        \\assert(foundry.id_to_string(template) == "demo:goblin")
        \\return foundry.record_get_i64(config, delay)
    ;
    try testing.expectEqual(@as(i64, 3), try runtime.run(read, .prepare));

    // An update spawns from that template and reads the component back through its schema,
    // which is the only way a script sees component data at all.
    const spawn =
        \\local spawned = foundry.world_spawn(foundry.id_from_string("demo:goblin"))
        \\assert(foundry.world_contains(spawned))
        \\local kind = foundry.world_find_component_type("demo:position")
        \\assert(foundry.world_has_component(spawned, kind))
        \\local view = foundry.world_read_component(spawned, kind)
        \\local x = foundry.record_get_f32(view, foundry.record_field_index(view, "x"))
        \\local y = foundry.record_get_f32(view, foundry.record_field_index(view, "y"))
        \\assert(x == 1 and y == 2, "component values")
        \\assert(foundry.log_write("info", "spawned a goblin") == true)
        \\return foundry.world_entity_count()
    ;
    try testing.expectEqual(@as(i64, 1), try runtime.run(spawn, .update));
    try testing.expectEqual(@as(u32, 1), ledger.count);
    try testing.expectEqual(@as(u32, 1), fixture.world.entityCount());
    const first_spawn_calls = runtime.abiCalls();

    // The second spawn of the same template costs fewer calls: the preflight's answer is
    // cached against the content generation rather than recomputed every tick.
    try testing.expectEqual(@as(i64, 2), try runtime.run(spawn, .update));
    try testing.expect(runtime.abiCalls() < first_spawn_calls);
    try testing.expectEqual(@as(u32, 2), ledger.count);

    // Destroying while walking invalidates the walk, and the script is told so rather than
    // being resynchronised onto whatever now sits at that position.
    try testing.expectError(error.RuntimeFailed, runtime.run(
        \\local found, cursor = foundry.world_next_entity(nil)
        \\foundry.world_destroy_entity(found)
        \\return foundry.world_next_entity(cursor)
    , .update));
    try testing.expect(std.mem.indexOf(u8, runtime.diagnostic(), "stale_handle") != null);
    try testing.expectEqual(@as(u32, 1), ledger.count);

    // What it spawned, it may remove: collect the walk first, then act on it.
    const destroy =
        \\local cursor, found_count, found = nil, 0, {}
        \\while true do
        \\  local entity, next_cursor = foundry.world_next_entity(cursor)
        \\  if entity == nil then break end
        \\  cursor = next_cursor
        \\  found_count = found_count + 1
        \\  found[found_count] = entity
        \\end
        \\local removed = 0
        \\for i = 1, found_count do
        \\  if foundry.world_destroy_entity(found[i]) then removed = removed + 1 end
        \\end
        \\return removed
    ;
    try testing.expectEqual(@as(i64, 1), try runtime.run(destroy, .update));
    try testing.expectEqual(@as(u32, 0), ledger.count);
    try testing.expectEqual(@as(u32, 0), fixture.world.entityCount());
}

test "the real table refuses a foreign entity, a stale record and an unspawnable template" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    // An entity the game made, which the script can see and must not be able to remove.
    const host_entity = try fixture.world.create();
    _ = try fixture.world.addComponent(host_entity, fixture.position, null);

    var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var runtime = try fixture.runtime(&ledger, .{});
    defer runtime.deinit();

    try testing.expectError(error.RuntimeFailed, runtime.run(
        \\local found = foundry.world_next_entity(nil)
        \\return foundry.world_destroy_entity(found)
    , .update));
    try testing.expect(std.mem.indexOf(u8, runtime.diagnostic(), "contract") != null);
    try testing.expectEqual(@as(u32, 1), fixture.world.entityCount());

    // A record read in one invocation is not a record in the next, even though the engine's
    // own handle would still resolve: the tick boundary is the script's lifetime rule.
    _ = try runtime.run("saved = foundry.content_find(\"demo:encounter\") return 1", .prepare);
    try testing.expectError(error.RuntimeFailed, runtime.run("return foundry.record_field_count(saved)", .prepare));
    try testing.expect(std.mem.indexOf(u8, runtime.diagnostic(), "stale_handle") != null);

    // A content id that is not an entity template is refused before the world is asked.
    try testing.expectError(error.RuntimeFailed, runtime.run("return foundry.world_spawn(\"demo:encounter\")", .update));
    try testing.expect(std.mem.indexOf(u8, runtime.diagnostic(), "invalid_argument") != null);

    // And one nothing declares is ordinary absence.
    try testing.expectEqual(@as(i64, 1), try runtime.run(
        \\local made, why = foundry.world_spawn("demo:nothing")
        \\assert(made == nil and why == "not_found", tostring(why))
        \\return 1
    , .update));
}

test "a spawn the world cannot afford leaves no entity and no ownership behind" {
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = std.math.maxInt(usize) });

    var fixture: Fixture = undefined;
    try fixture.init(failing.allocator());
    defer fixture.deinit();

    var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var runtime = try fixture.runtime(&ledger, .{});
    defer runtime.deinit();

    const source = "return foundry.world_spawn(\"demo:goblin\") and 1 or 0";
    var refusals: u32 = 0;
    var index: usize = 0;
    while (index < 24) : (index += 1) {
        failing.fail_index = failing.alloc_index + index;
        if (runtime.run(source, .update)) |_| {
            break;
        } else |err| {
            try testing.expectEqual(error.MemoryLimit, err);
            try testing.expect(std.mem.indexOf(u8, runtime.diagnostic(), "memory_limit") != null);
            // Nothing half-built survives, and the script never gained ownership of it.
            try testing.expectEqual(@as(u32, 0), fixture.world.entityCount());
            try testing.expectEqual(@as(u32, 0), ledger.count);
            refusals += 1;
        }
    }
    try testing.expect(refusals > 0);
}

test "a package's script registers a system, and the world's own update drives it" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    var manager = try script.Manager.init(gpa, @ptrCast(&Table.getApi), .{});
    defer manager.deinit();

    // The conversion from a resolved package to a descriptor is the application's, which is
    // why it is written out here rather than hidden inside `script` (scripting.md §3).
    const slot = try manager.add(.{
        .package = core.ContentId.fromString("demo:mod"),
        .package_name = "demo:mod",
        .entry = core.ContentId.fromString("demo:scripts.main"),
        .binding = 1,
        .self = fixture.self.bits,
    });
    manager.activateAll();
    try testing.expectEqual(script.Status.ready, slot.status);
    try testing.expect(slot.registered);
    // The diagnostic name came from content: the entry record's own spelling, not the id's
    // hash and not a filename the host happened to read it from.
    try testing.expectEqualStrings("demo:scripts.main", slot.chunkName());

    // Nothing has run yet. `init` prepared state and was not allowed to touch the world.
    try testing.expectEqual(@as(u32, 0), fixture.world.entityCount());

    // The world drives the script exactly as it drives a native mod's system: one
    // registration, called once per fixed step, in the schedule's order.
    const delta = core.time.Duration.fromNanos(16_666_667);
    var tick: u64 = 1;
    while (tick <= 9) : (tick += 1) fixture.world.update(.{ .tick = tick, .delta = delta });

    // `demo:encounter` says every third tick, and the script read that out of content.
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());
    try testing.expectEqual(@as(u32, 3), slot.ownedCount());
    try testing.expectEqual(script.Status.ready, slot.status);

    // What the script made belongs to the world, not to the VM: tearing the manager down
    // closes Lua and leaves the entities exactly where they are (§10).
    manager.deinit();
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());
}

test "a script that faults on a tick is disabled, and the world keeps its entities" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    var manager = try script.Manager.init(gpa, @ptrCast(&Table.getApi), .{});
    defer manager.deinit();
    const slot = try manager.add(.{
        .package = core.ContentId.fromString("demo:mod"),
        .package_name = "demo:mod",
        .entry = core.ContentId.fromString("demo:scripts.main"),
        .binding = 1,
        .self = fixture.self.bits,
    });
    manager.activateAll();

    const delta = core.time.Duration.fromNanos(16_666_667);
    fixture.world.update(.{ .tick = 3, .delta = delta });
    try testing.expectEqual(@as(u32, 1), fixture.world.entityCount());

    // An entity the script owns, removed by the game rather than by the script. The next
    // tick's ownership walk has to notice, rather than acting on a handle that is gone.
    var walk = fixture.world.entities.iterator();
    const owned = walk.next().?.id;
    try testing.expect(fixture.world.destroy(owned));

    // The world's own step still reaches the script, and the script still works: what it
    // lost was an entity, which is an ordinary thing for a world to take away.
    fixture.world.update(.{ .tick = 6, .delta = delta });
    try testing.expectEqual(script.Status.ready, slot.status);
    try testing.expectEqual(@as(u32, 1), fixture.world.entityCount());
}

test "a package's code is replaced while its world, its state and its entities stay" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    var manager = try script.Manager.init(gpa, @ptrCast(&Table.getApi), .{});
    defer manager.deinit();
    const slot = try manager.add(fixture.descriptor());
    manager.activateAll();
    try testing.expectEqual(script.Status.ready, slot.status);
    const first_revision = slot.source_revision;

    const delta = core.time.Duration.fromNanos(16_666_667);
    var tick: u64 = 1;
    while (tick <= 9) : (tick += 1) fixture.world.update(.{ .tick = tick, .delta = delta });
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());
    try testing.expectEqual(@as(u32, 3), slot.ownedCount());

    // The author edits the file and the host reloads the asset. Nothing about the package,
    // the world, the registration or the ownership ledger is torn down.
    try fixture.rewriteScript(cleanup_source);
    const poll = manager.pollReload();
    try testing.expectEqual(script.Reload.reloaded, poll.outcome);
    try testing.expectEqual(@as(?*script.Slot, slot), poll.slot);
    try testing.expect(slot.source_revision != first_revision);
    try testing.expectEqual(@as(u32, 2), slot.runtime.stateVersion());
    try testing.expectEqual(@as(u32, 1), slot.reloads);

    // The world it was activated in is the world it is still running in, and what the old
    // VM spawned is still there and still this package's.
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());
    try testing.expectEqual(@as(u32, 3), slot.ownedCount());

    // And now the new code clears them — one per tick, through the very handles the old VM
    // put in its state. Ownership came across with them: `world_destroy_entity` refuses an
    // entity this package did not spawn, so three successful removals is the proof.
    while (tick <= 12) : (tick += 1) fixture.world.update(.{ .tick = tick, .delta = delta });
    try testing.expectEqual(@as(u32, 0), fixture.world.entityCount());
    try testing.expectEqual(@as(u32, 0), slot.ownedCount());
    try testing.expectEqual(script.Status.ready, slot.status);
}

test "source that does not compile leaves the running package exactly as it was" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    var manager = try script.Manager.init(gpa, @ptrCast(&Table.getApi), .{});
    defer manager.deinit();
    const slot = try manager.add(fixture.descriptor());
    manager.activateAll();

    const delta = core.time.Duration.fromNanos(16_666_667);
    var tick: u64 = 1;
    while (tick <= 6) : (tick += 1) fixture.world.update(.{ .tick = tick, .delta = delta });
    try testing.expectEqual(@as(u32, 2), fixture.world.entityCount());
    const revision = slot.source_revision;

    try fixture.rewriteScript("return { state_version = ");
    try testing.expectEqual(script.Reload.refused, manager.pollReload().outcome);
    try testing.expectEqual(script.Status.ready, slot.status);
    try testing.expectEqual(revision, slot.source_revision);
    try testing.expectEqual(@as(u32, 0), slot.reloads);

    // The old code keeps its cadence, its state and its entities: the third spawn lands on
    // the tick it always would have.
    while (tick <= 9) : (tick += 1) fixture.world.update(.{ .tick = tick, .delta = delta });
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());
    try testing.expectEqual(@as(u32, 3), slot.ownedCount());

    // Fixing it is a new revision, and it is taken without the world noticing.
    try fixture.rewriteScript(cleanup_source);
    try testing.expectEqual(script.Reload.reloaded, manager.pollReload().outcome);
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());
}

test "two real packages isolate globals, state, heap quota, and entity ownership" {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    const second_self = try fixture.host.issueMod(core.ContentId.fromString("other:mod"), "other:mod");
    var first_ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var second_ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var first = try Fixture.runtimeFor(&first_ledger, .{ .heap_limit = 64 * 1024 }, fixture.self.bits);
    defer first.deinit();
    var second = try Fixture.runtimeFor(&second_ledger, .{}, second_self.bits);
    defer second.deinit();

    try testing.expectEqual(@as(i64, 1), try first.run(
        \\private_global = 41
        \\mine = foundry.world_spawn("demo:goblin")
        \\return 1
    , .update));
    try testing.expectEqual(@as(u32, 1), first_ledger.count);
    try testing.expectEqual(@as(u32, 0), second_ledger.count);

    // A separate VM has neither the first package's globals nor its ownership ledger. It
    // can see the shared world, but the real ABI refuses its attempt to remove the entity.
    try testing.expectEqual(@as(i64, 1), try second.run("assert(private_global == nil) return 1", .update));
    try testing.expectError(error.RuntimeFailed, second.run(
        \\local entity = foundry.world_next_entity(nil)
        \\return foundry.world_destroy_entity(entity)
    , .update));
    try testing.expectEqual(script.Category.contract, second.category());
    try testing.expectEqual(@as(u32, 1), fixture.world.entityCount());

    // Exhausting one VM's own heap neither spends the other's quota nor prevents its next
    // invocation. The failing package can also recover on its following invocation.
    try testing.expectError(error.MemoryLimit, first.run(
        \\local values = {}
        \\for i = 1, 20000 do values[i] = i end
        \\return 1
    , .update));
    try testing.expectEqual(@as(i64, 2), try second.run("return 2", .update));
    try testing.expectEqual(@as(i64, 3), try first.run("return 3", .update));

    const module_template =
        \\return {
        \\  state_version = 1,
        \\  init = function() return { value = VALUE } end,
        \\  update = function(state) state.value = state.value + 1 end,
        \\}
    ;
    var first_source: [module_template.len]u8 = undefined;
    var second_source: [module_template.len]u8 = undefined;
    @memcpy(first_source[0..], module_template);
    @memcpy(second_source[0..], module_template);
    // Replace the marker word without depending on a formatter allocation.
    const marker = std.mem.indexOf(u8, module_template, "VALUE").?;
    @memcpy(first_source[marker .. marker + 5], "11   ");
    @memcpy(second_source[marker .. marker + 5], "22   ");
    try first.loadModule(&first_source, "isolation:first");
    try first.initState();
    try second.loadModule(&second_source, "isolation:second");
    try second.initState();
    const first_size = try first.stateSize();
    const second_size = try second.stateSize();
    const first_state = try gpa.alloc(u8, first_size);
    defer gpa.free(first_state);
    const second_state = try gpa.alloc(u8, second_size);
    defer gpa.free(second_state);
    _ = try first.snapshotState(first_state);
    _ = try second.snapshotState(second_state);
    try testing.expect(!std.mem.eql(u8, first_state, second_state));

    try testing.expectEqual(@as(i64, 1), try first.run("return foundry.world_destroy_entity(mine) and 1 or 0", .update));
    try testing.expectEqual(@as(u32, 0), fixture.world.entityCount());
}

const DeterministicRun = struct {
    snapshot: []u8,
    entities: []u64,
    category: script.Category,
    line: u32,

    fn deinit(self: *DeterministicRun) void {
        gpa.free(self.snapshot);
        gpa.free(self.entities);
    }
};

const deterministic_source =
    \\local template = foundry.id_from_string("demo:goblin")
    \\return {
    \\  state_version = 1,
    \\  init = function()
    \\    return { rng = foundry.rng(12345, 9), count = 0, rolls = {}, owned = {} }
    \\  end,
    \\  update = function(state, step)
    \\    state.count = state.count + 1
    \\    state.rolls[state.count] = state.rng:next_u32()
    \\    if step.tick % 3 == 0 then
    \\      state.owned[state.count / 3] = foundry.world_spawn(template)
    \\    end
    \\    if step.tick == 12 then error("deterministic stop") end
    \\  end,
    \\}
;

fn runDeterministicScenario(pacing: []const u8) !DeterministicRun {
    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();

    var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var runtime = try fixture.runtime(&ledger, .{});
    defer runtime.deinit();
    try runtime.loadModule(deterministic_source, "determinism:scenario");
    try runtime.initState();

    var tick: u64 = 0;
    for (pacing) |steps_this_frame| {
        for (0..steps_this_frame) |_| {
            tick += 1;
            if (runtime.update(.{ .tick = tick, .delta_ns = 16_666_667 })) |_| {
                try testing.expect(tick < 12);
            } else |err| {
                try testing.expectEqual(@as(u64, 12), tick);
                try testing.expectEqual(error.RuntimeFailed, err);
            }
        }
    }
    try testing.expectEqual(@as(u64, 12), tick);
    const category = runtime.category();
    const line = runtime.errorLine();

    const needed = try runtime.stateSize();
    const snapshot = try gpa.alloc(u8, needed);
    errdefer gpa.free(snapshot);
    _ = try runtime.snapshotState(snapshot);

    const entities = try gpa.alloc(u64, ledger.count);
    errdefer gpa.free(entities);
    for (entities, 0..) |*bits, index| bits.* = ledger.entities[index].bits;
    return .{ .snapshot = snapshot, .entities = entities, .category = category, .line = line };
}

test "fresh deterministic runs agree across different frame pacing" {
    const one_step_frames = [_]u8{ 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 };
    const uneven_frames = [_]u8{ 0, 3, 0, 2, 1, 0, 4, 2 };
    var first = try runDeterministicScenario(&one_step_frames);
    defer first.deinit();
    var second = try runDeterministicScenario(&uneven_frames);
    defer second.deinit();

    try testing.expectEqualSlices(u8, first.snapshot, second.snapshot);
    try testing.expectEqualSlices(u64, first.entities, second.entities);
    try testing.expectEqual(script.Category.runtime, first.category);
    try testing.expectEqual(first.category, second.category);
    try testing.expectEqual(first.line, second.line);
}

test "missing and escaping source keep old code until a confined revision recovers" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;

    var fixture: Fixture = undefined;
    try fixture.init(gpa);
    defer fixture.deinit();
    var manager = try script.Manager.init(gpa, @ptrCast(&Table.getApi), .{});
    defer manager.deinit();
    const slot = try manager.add(fixture.descriptor());
    manager.activateAll();

    const delta = core.time.Duration.fromNanos(16_666_667);
    fixture.world.update(.{ .tick = 3, .delta = delta });
    try testing.expectEqual(@as(u32, 1), fixture.world.entityCount());
    const accepted_revision = slot.source_revision;

    try fixture.tmp.dir.deleteFile(testing.io, "User Móds/demo/scripts/main.lua");
    try testing.expectError(error.SourceMissing, fixture.reloadSource());
    try testing.expectEqual(script.Reload.idle, manager.pollReload().outcome);
    try testing.expectEqual(accepted_revision, slot.source_revision);
    fixture.world.update(.{ .tick = 6, .delta = delta });
    try testing.expectEqual(@as(u32, 2), fixture.world.entityCount());

    const outside_name = try std.fmt.allocPrint(gpa, "outside-{s}.lua", .{fixture.tmp.sub_path});
    defer gpa.free(outside_name);
    try fixture.tmp.parent_dir.writeFile(testing.io, .{ .sub_path = outside_name, .data = cleanup_source });
    defer fixture.tmp.parent_dir.deleteFile(testing.io, outside_name) catch {};
    const escape_target = try std.fmt.allocPrint(gpa, "../../../../{s}", .{outside_name});
    defer gpa.free(escape_target);
    try fixture.tmp.dir.symLink(testing.io, escape_target, "User Móds/demo/scripts/main.lua", .{});
    try testing.expectError(error.SourceRejected, fixture.reloadSource());
    try testing.expectEqual(script.Reload.idle, manager.pollReload().outcome);
    fixture.world.update(.{ .tick = 9, .delta = delta });
    try testing.expectEqual(@as(u32, 3), fixture.world.entityCount());

    try fixture.tmp.dir.deleteFile(testing.io, "User Móds/demo/scripts/main.lua");
    const entry_path = try platform.os.joinPath(gpa, &.{ fixture.user_mods_dir, "demo", "scripts", "main.lua" });
    defer gpa.free(entry_path);
    try fixture.os.writeFile(entry_path, cleanup_source);
    try fixture.reloadSource();
    try testing.expectEqual(script.Reload.reloaded, manager.pollReload().outcome);
    fixture.world.update(.{ .tick = 10, .delta = delta });
    try testing.expectEqual(@as(u32, 2), fixture.world.entityCount());
}

// M47 Step 5's saves of a script's components and state run in this binary, which is the one
// that may import `script` (`saves.md` §6). So do M49's described calls (`lua-3d.md` §3).
test {
    _ = @import("script_saves.zig");
    _ = @import("script_described.zig");
    _ = @import("script_frame.zig");
    _ = @import("script_modules.zig");
    _ = @import("script_language.zig");
}
