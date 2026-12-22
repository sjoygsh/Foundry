//! Saves from outside, in C (`docs/design/saves.md` §10, M47 Step 4).
//!
//! `fixtures/saves_client.c` is a C99 dynamic library compiled against `foundry.h` alone,
//! loaded through the ordinary native loader and handed `FoundryApi_v9`. Its init calls every
//! save refusal, then registers `t:spin` by a layout with a converter from version 1, and its
//! storage `t:memory` the same way.
//!
//! This test is its host, three times over:
//! 1. a session with no mod at all writes a save at version 1 of both schemas, under a package
//!    set holding the client at version 1 and `gone:content`, whose one component type this
//!    build never registers;
//! 2. a session with the client at version 2 loads it: both converters run, the report says
//!    `gone:content` is missing and the client changed, the client writes through the setters,
//!    and the game saves again;
//! 3. a fresh session loads that save: nothing to convert, nothing to report, the client's
//!    writes intact, and a re-save byte for byte the file it loaded.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const rhi = @import("rhi");
const mod = @import("mod");
const scene = @import("scene");
const app = @import("app");
const abi = @import("abi");
const options = @import("mod_pipeline_options");

const testing = std.testing;
const gpa = testing.allocator;

const TestEngine = app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device);
const TestHost = abi.HostOf(TestEngine);
const Package = data.package_set.Package;
const Field = data.Field;

fn sid(text: []const u8) data.SchemaId {
    return data.SchemaId.fromStringUnchecked(text);
}

fn pkg(comptime name: []const u8, version: u32) Package {
    return .{ .id = core.ContentId.fromString(name), .name = name, .version = version };
}

const spin_v1 = [_]Field{.{ .name = "rate", .type = .f32 }};
const spin_v2 = [_]Field{
    .{ .name = "speed", .type = .f32 },
    .{ .name = "turns", .type = .u32 },
    .{ .name = "lucky", .type = .bool },
    .{ .name = "home", .type = .id },
};
const memory_v1 = [_]Field{.{ .name = "count", .type = .u32 }};
const memory_v2 = [_]Field{ .{ .name = "launches", .type = .u32 }, .{ .name = "seed", .type = .u64 } };
const marker = [_]Field{.{ .name = "n", .type = .u32 }};
const named = [_]Field{.{ .name = "label", .type = .string }};
const plain = [_]Field{.{ .name = "n", .type = .u32 }};

const set_v1 = [_]Package{ pkg("t:base", 1), pkg("t:saves_client", 1), pkg("gone:content", 1) };
const set_v2 = [_]Package{ pkg("t:base", 1), pkg("t:saves_client", 2) };

const entry: mod.Entry = .{
    .id = core.ContentId.fromString("t:saves_client"),
    .name = "t:saves_client",
    .base_dir = "",
    .file = "",
    .root = "lib",
    .version = 2,
    .abi = .{ .min = 9, .max = 9 },
    .native = "saves_client",
};

/// A layout type for one of session one's schemas, as a native mod's would be.
fn layoutType(world: *scene.World, name: []const u8, size: u32) !scene.ComponentType {
    const schema = world.schemas.lookup(sid(name)).?;
    const arena = world.arena.allocator();
    const shape = try scene.layout.natural(arena, schema.fields);
    return world.registerComponent(try scene.layout.componentType(arena, .{
        .schema = schema.*,
        .name = name,
        .size = size,
        .alignment = 4,
    }, shape));
}

/// Session one: no mod, both schemas at version 1.
fn writeVersionOne() !std.ArrayList(u8) {
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    _ = try registry.register(gpa, .{ .id = sid("t:spin"), .version = 1, .fields = &spin_v1 });
    _ = try registry.register(gpa, .{ .id = sid("t:memory"), .version = 1, .fields = &memory_v1 });
    _ = try registry.register(gpa, .{ .id = sid("gone:marker"), .version = 1, .fields = &marker });
    var world: scene.World = .init(gpa, &registry, .default);
    defer world.deinit();
    const spin = try layoutType(&world, "t:spin", 4);
    const gone = try layoutType(&world, "gone:marker", 4);

    const a = try world.create();
    const b = try world.create();
    _ = try world.addComponent(a, spin, std.mem.asBytes(&@as(f32, 1.5)));
    _ = try world.addComponent(b, spin, std.mem.asBytes(&@as(f32, 0.25)));
    _ = try world.addComponent(b, gone, std.mem.asBytes(&@as(u32, 9)));

    var storages: scene.Storages = .init(gpa);
    defer storages.deinit();
    try storages.register(.{
        .package = set_v1[1].id,
        .schema = registry.lookup(sid("t:memory")).?.*,
        .layout = &.{.{ .name = "count", .offset = 0 }},
        .size = 4,
    });
    std.mem.writeInt(u32, storages.bytes(set_v1[1].id).?[0..4], 41, .little);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try world.saveWith(try storages.extras(arena.allocator(), &set_v1), &out);
    return out;
}

const CheckFn = *const fn (u32, u32) callconv(.c) i32;
const BumpFn = *const fn () callconv(.c) i32;

/// A session with the client loaded: its schemas at version 2, `bytes` loaded, then `body`.
fn session(bytes: []const u8, body: anytype) !void {
    return sessionOn(.engine, bytes, body);
}

/// Whose registry the world borrows: the engine's, as most hosts do, or one of its own, as
/// sandbox3d's orrery does. Either way the client's schemas are its package's, in the engine's.
const Registry = enum { engine, own };

fn sessionOn(registry: Registry, bytes: []const u8, body: anytype) !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const base = path_buf[0..try tmp.dir.realPath(testing.io, &path_buf)];
    var os = try platform.Os.init(gpa, .{ .app_name = "foundry-abi-saves", .env = &.{} });
    defer os.deinit();
    const library_dir = try platform.os.joinPath(gpa, &.{ base, "lib" });
    defer gpa.free(library_dir);
    try os.createDirPath(library_dir);
    const name = try abi.libraryFileNameAlloc(gpa, "saves_client");
    defer gpa.free(name);
    const destination = try platform.os.joinPath(gpa, &.{ library_dir, name });
    defer gpa.free(destination);
    const library_bytes = try os.readFile(gpa, options.saves_client_path, 64 << 20);
    defer gpa.free(library_bytes);
    try os.writeFile(destination, library_bytes);

    const engine = try TestEngine.init(gpa, .{ .headless = true, .hot_reload = false, .log_capture = null });
    defer engine.deinit();
    // The client's package would carry these; registered as a package's schemas are.
    _ = try engine.schemas.register(gpa, .{ .id = sid("t:spin"), .version = 2, .fields = &spin_v2 });
    _ = try engine.schemas.register(gpa, .{ .id = sid("t:memory"), .version = 2, .fields = &memory_v2 });
    _ = try engine.schemas.register(gpa, .{ .id = sid("t:named"), .version = 1, .fields = &named });
    _ = try engine.schemas.register(gpa, .{ .id = sid("t:plain"), .version = 1, .fields = &plain });

    var own: data.Registry = .init(gpa, .default);
    defer own.deinit(gpa);
    var world: scene.World = .init(gpa, if (registry == .own) &own else &engine.schemas, .default);
    defer world.deinit();
    var storages: scene.Storages = .init(gpa);
    defer storages.deinit();
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);

    var host: TestHost = .{ .engine = engine, .world = &world, .storages = &storages };
    host.bind();
    defer host.unbind();
    var loader = abi.NativeLoaderOf(TestHost).init(gpa, &host);
    defer loader.deinit();
    var here = entry;
    here.base_dir = base;
    try loader.load(&.{here}, &diags);
    for (diags.items.items) |d| std.debug.print("{s}\n", .{d.message});
    // Loaded means its init answered FOUNDRY_OK: every refusal and registration passed.
    try testing.expectEqual(@as(usize, 1), loader.loaded.items.len);
    defer loader.shutdown();
    const library = &loader.loaded.items[0].library;

    var saved: scene.save.Saved = .init(gpa);
    defer saved.deinit();
    const summary = try world.loadWith(bytes, .default, &saved);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report = try scene.save.compare(arena.allocator(), &saved, &set_v2);
    host.package_report = &report;
    const restored = storages.restore(&saved);

    try body.run(.{
        .world = &world,
        .storages = &storages,
        .summary = summary,
        .restored = restored,
        .check = library.symbol(CheckFn, "foundry_test_check").?,
        .bump = library.symbol(BumpFn, "foundry_test_bump").?,
        .report = library.symbol(CheckFn, "foundry_test_report").?,
        .arena = arena.allocator(),
    });
}

const Session = struct {
    world: *scene.World,
    storages: *scene.Storages,
    summary: scene.SaveSummary,
    restored: scene.storage.Restored,
    check: CheckFn,
    bump: BumpFn,
    report: CheckFn,
    arena: std.mem.Allocator,

    fn save(self: Session, out: *std.ArrayList(u8)) !void {
        try self.world.saveWith(try self.storages.extras(self.arena, &set_v2), out);
    }
};

test "a C client's layout component, storage and converters round-trip through two saves" {
    var first = try writeVersionOne();
    defer first.deinit(gpa);

    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(gpa);
    try session(first.items, struct {
        out: *std.ArrayList(u8),
        fn run(self: @This(), s: Session) !void {
            // The component converted, the marker of the missing package skipped.
            try testing.expectEqual(@as(u32, 1), s.summary.migrated_types);
            try testing.expectEqual(@as(u32, 1), s.summary.skipped_types);
            try testing.expectEqual(@as(u32, 0), s.summary.unmigrated_types);
            try testing.expectEqual(@as(u32, 1), s.restored.migrated);
            try testing.expectEqual(@as(i32, 0), s.check(7, 41));
            try testing.expectEqual(@as(i32, 0), s.report(1, 1));
            try testing.expectEqual(@as(i32, 0), s.bump());
            try testing.expectEqual(@as(i32, 0), s.check(8, 42));
            try s.save(self.out);
            // Two saves of one world are byte-identical.
            var again: std.ArrayList(u8) = .empty;
            defer again.deinit(gpa);
            try s.save(&again);
            try testing.expectEqualSlices(u8, self.out.items, again.items);
        }
    }{ .out = &second });

    try session(second.items, struct {
        loaded: []const u8,
        fn run(self: @This(), s: Session) !void {
            try testing.expectEqual(@as(u32, 0), s.summary.migrated_types);
            try testing.expectEqual(@as(u32, 0), s.summary.skipped_types);
            try testing.expectEqual(@as(u32, 1), s.restored.filled);
            try testing.expectEqual(@as(i32, 0), s.report(0, 0));
            try testing.expectEqual(@as(i32, 0), s.check(8, 42));
            var again: std.ArrayList(u8) = .empty;
            defer again.deinit(gpa);
            try s.save(&again);
            try testing.expectEqualSlices(u8, self.loaded, again.items);
        }
    }{ .loaded = second.items });
}

test "a world with a registry of its own still finds the client's schemas in its package" {
    var first = try writeVersionOne();
    defer first.deinit(gpa);
    try sessionOn(.own, first.items, struct {
        fn run(_: @This(), s: Session) !void {
            try testing.expectEqual(@as(u32, 1), s.summary.migrated_types);
            try testing.expectEqual(@as(u32, 1), s.restored.migrated);
            try testing.expectEqual(@as(i32, 0), s.check(7, 41));
        }
    }{});
}
