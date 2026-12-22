//! M48 Step 7's exit (`public-api-v10.md` §7): a C mod's agents cross a mesh built from its own
//! recipe. Each call's refusals are `abi/nav_tests.zig`'s. `app.NavRecipe`, which the mods and both
//! samples build by, is held here too, over the real compiler.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const nav = @import("nav");
const physics = @import("physics3d");
const platform = @import("platform");
const rhi = @import("rhi");
const scene = @import("scene");

const models = @import("model_content.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const id = models.id;
const Engine = app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device);
const Host = abi.HostOf(Engine);
const Vec3 = core.math.Vec3;

const ground = [4]Vec3{ .init(0, 0, 0), .init(0, 0, 6), .init(12, 0, 6), .init(12, 0, 0) };
const quad = [6]u32{ 0, 1, 2, 0, 2, 3 };
const agent = "agent_radius 0.3 agent_height 1.8 agent_climb 0.35 agent_slope 0.785398";
const records = "foundry:collision_mesh demo:c.yard { source \"yard.fcol\" }\n" ++
    "foundry:collision_mesh demo:c.gone { source \"gone.fcol\" }\n" ++
    "foundry:nav_area demo:a.mud { cost 4 }\nfoundry:nav_area demo:a.sand { cost 2 }\n" ++
    "foundry:nav_mesh demo:nav.yard { sources [ demo:c.yard ] " ++ agent ++ " }\n" ++
    "foundry:nav_mesh demo:nav.parts { sources [ demo:c.gone demo:c.yard ] " ++ agent ++ "\n" ++
    " volumes [ { area demo:a.mud min { x 1 y 0 z 1 } max { x 2 y 1 z 2 } } { area demo:a.sand min { x 3 y 0 z 1 } max { x 4 y 1 z 2 } } { area demo:a.mud min { x 5 y 0 z 1 } max { x 6 y 1 z 2 } } ]\n" ++
    " links [ { kind \"drop\" from { x 1 y 0 z 1 } to { x 3 y 0 z 1 } } ] }\n";

fn yard() !*models.Stack {
    const stack = try models.Stack.init(1);
    errdefer stack.deinit();
    try stack.write("content.fdt", records);
    const bytes = try asset.collision_mesh.write(t.allocator, &ground, &quad);
    defer t.allocator.free(bytes);
    try stack.install("yard.fcol", bytes);
    try stack.build();
    return stack;
}

const Crossed = struct { report: [5]u32, near: f32, hash: u64 };

fn cross(threads: u16) !Crossed {
    const stack = try yard();
    defer stack.deinit();
    const engine = try Engine.init(t.allocator, .{ .headless = true, .hot_reload = false, .log_capture = null });
    defer engine.deinit();
    const package = try engine.store.add(t.allocator, "demo:content", stack.bytes.items, &engine.schemas, &stack.diags);
    try engine.assets.mount(t.allocator, package, stack.out);
    engine.assets.registerLoader(t.allocator, asset.collisionMeshLoader()) catch |err| if (err != error.DuplicateLoader) return err;

    var collision: physics.World = .{};
    defer collision.deinit(t.allocator);
    const floor = try collision.addMesh(t.allocator, &ground, &quad);
    _ = try collision.addBody(t.allocator, .{ .shape = .{ .mesh = floor }, .pose = .identity });
    var world: scene.World = .init(t.allocator, &engine.schemas, .default);
    defer world.deinit();

    const pool = if (threads == 0) null else try stack.os.startBackground(t.allocator, .{ .count = threads });
    defer if (pool) |p| p.deinit();
    var host: Host = .{
        .engine = engine,
        .world = &world,
        .collision3d = &collision,
        .collision3d_allocator = t.allocator,
        .tasks = if (pool) |p| p.tasks() else core.tasks.immediate,
        .tasks_allocator = t.allocator,
    };
    host.bind();
    defer host.unbind();
    var loader = abi.NativeLoaderOf(Host).init(t.allocator, &host);
    defer loader.deinit();
    const name = try abi.libraryFileNameAlloc(t.allocator, "nav_client");
    defer t.allocator.free(name);
    const rel = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
    defer t.allocator.free(rel);
    const bytes = try stack.os.readFile(t.allocator, options.nav_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try stack.writeUnder(stack.out, rel, bytes);
    try loader.load(&.{.{ .id = id("a:mod"), .name = "a:mod", .base_dir = stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "nav_client" }}, &stack.diags);
    const item = &loader.loaded.items[0];
    try t.expect(host.modId(item.self) != null);

    for (0..900) |tick| {
        host.pump();
        world.update(.{ .tick = tick, .delta = .{ .ns = 16_666_667 } });
    }
    const out: Crossed = .{
        .report = item.library.symbol(*const [5]u32, "nav_client_report").?.*,
        .near = @sqrt(item.library.symbol(*const f32, "nav_client_near").?.*),
        .hash = item.library.symbol(*const u64, "nav_client_hash").?.*,
    };
    {
        const scope = host.enterCaller(item.self);
        defer scope.restore();
        try t.expectEqual([3]u64{ 1, 1, 16 }, .{ host.used(item.self, .nav_meshes), host.used(item.self, .crowds), host.used(item.self, .agents) });
        try t.expectEqual(R.ok, item.library.symbol(*const fn () callconv(.c) R, "nav_client_leave").?());
    }
    try t.expectEqual([3]u64{ 0, 0, 0 }, .{ host.used(item.self, .nav_meshes), host.used(item.self, .crowds), host.used(item.self, .agents) });
    loader.shutdown();
    return out;
}

test "abi_nav: a C mod's people change ends of a yard on a mesh from its recipe, the same on any thread" {
    const here = try cross(0);
    // Nine hundred ticks, the mesh on the third, all four across, and nothing refused.
    try t.expectEqual([5]u32{ 900, 3, 4, 0, 0 }, here.report);
    // Two of them met two others in a gap two metres wide, and kept apart as `sandbox3d`'s pawns do.
    try t.expect(here.near > 0.75 * 0.6 and here.near < 1.5);
    try t.expectEqual(here, try cross(2));
}

test "abi_nav: a recipe is read whole: its areas by number, its links, and a source that is not there" {
    const stack = try yard();
    defer stack.deinit();
    stack.assets.registerLoader(t.allocator, asset.collisionMeshLoader()) catch |err| if (err != error.DuplicateLoader) return err;
    const gpa = t.allocator;
    const NavRecipe = app.NavRecipe;
    try t.expectError(error.MissingRecipe, NavRecipe.read(gpa, &stack.store, &stack.assets, id("demo:nav.none")));
    try t.expectError(error.WrongKind, NavRecipe.read(gpa, &stack.store, &stack.assets, id("demo:a.mud")));

    var parts = try NavRecipe.read(gpa, &stack.store, &stack.assets, id("demo:nav.parts"));
    defer parts.deinit(gpa, &stack.assets);
    try t.expectEqual(@as(usize, 1), parts.sources.items.len);
    try t.expectEqual(@as(u32, 1), parts.omitted);
    try t.expectEqualSlices(core.ContentId, &.{ id("demo:a.mud"), id("demo:a.sand") }, parts.areas());
    const f = parts.features();
    try t.expectEqualSlices(f32, &.{ 1, 4, 2 }, f.costs);
    try t.expectEqual([3]u8{ 1, 2, 1 }, .{ f.volumes[0].area, f.volumes[1].area, f.volumes[2].area });
    try t.expectEqual(nav.LinkKind.drop, f.links[0].kind);
    try t.expectEqual(@as(f32, 0.3), parts.config.agent_radius);

    var plain = try NavRecipe.read(gpa, &stack.store, &stack.assets, id("demo:nav.yard"));
    defer plain.deinit(gpa, &stack.assets);
    try t.expectEqual([3]usize{ 0, 0, 0 }, .{ plain.areas().len, plain.features().volumes.len, plain.features().links.len });
    // One more, after its own.
    var box: nav.BoxGeometry = undefined;
    try plain.append(gpa, nav.boxSource(.init(1, 1, 1), .{ .position = .zero, .rotation = .identity }, &box));
    try t.expectEqual(@as(usize, 2), plain.sources.items.len);
    try t.expectEqual(@as(usize, 4), plain.sources.items[0].positions.len);
}
