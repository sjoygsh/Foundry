//! M48 Step 3's exit (`public-api-v10.md` §4.3): a C mod draws text and a button in a host with no
//! code for it, and cannot change the world from there. The host here is a real engine, renderer
//! and UI; the rules themselves are `engine/src/abi/frame_tests.zig`'s.

const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const platform = @import("platform");
const scene = @import("scene");
const ui = @import("ui");

const manager = @import("abi_mod_manager.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const viewport: core.math.Rect = .init(0, 0, 640, 360);

/// One frame as an ordinary game has one, with one line in it for mods.
fn frame(f: *manager.Themes, input: ui.Input) !struct { sprites: usize, commands: usize } {
    f.context.begin(input, viewport);
    try f.renderer.begin(.{ .camera = .{ .viewport = viewport } });
    f.host.frame(.{ .extent = .{ .x = 640, .y = 360 }, .delta = 0.016 });
    f.context.end();
    // `begin` drops an unprepared frame's sprites, so each call here counts its own.
    return .{ .sprites = f.renderer.batcher.items.items.len, .commands = f.context.list.commands.items.len };
}

test "a C mod draws text and a button in a host that has no code for it, and cannot spawn there" {
    const f = try manager.Themes.init();
    defer f.deinit();
    f.host.calls_frames = true;
    var schemas: data.Registry = .init(t.allocator, .default);
    defer schemas.deinit(t.allocator);
    var world: scene.World = .init(t.allocator, &schemas, .default);
    defer world.deinit();
    f.host.world = &world;

    const name = try abi.libraryFileNameAlloc(t.allocator, "frame_client");
    defer t.allocator.free(name);
    const path = try platform.os.joinPath(t.allocator, &.{ f.dir, "native", name });
    defer t.allocator.free(path);
    const bytes = try f.os.readFile(t.allocator, options.frame_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try f.os.createDirPath(std.fs.path.dirname(path).?);
    try f.os.writeFile(path, bytes);

    const before = try frame(f, .{});
    var diags: data.Diagnostics = .init(t.allocator, .default);
    defer diags.deinit(t.allocator);
    var loader = abi.NativeLoaderOf(manager.Host).init(t.allocator, &f.host);
    defer loader.deinit();
    try loader.load(&.{.{ .id = .fromString("a:mod"), .name = "a:mod", .base_dir = f.dir, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "frame_client" }}, &diags);
    try t.expectEqual(@as(usize, 1), loader.loaded.items.len);
    const item = &loader.loaded.items[0];
    try t.expect(f.host.modId(item.self) != null);
    const report = item.library.symbol(*const [4]u32, "frame_client_report").?;

    const after = try frame(f, .{});
    // Five letters, and a panel with a button in the UI's list.
    try t.expectEqual(before.sprites + 5, after.sprites);
    try t.expect(after.commands >= before.commands + 3);

    const over: core.math.Vec2 = .init(112, 62);
    _ = try frame(f, .at(over, .up));
    _ = try frame(f, .at(over, .pressed));
    _ = try frame(f, .at(over, .released));
    _ = try frame(f, .at(over, .up));
    try t.expectEqual([4]u32{ 5, 1, 5, 0 }, report.*);
    try t.expectEqual(@as(u32, 0), world.entityCount());

    // Stopped, it is never called again.
    loader.shutdown();
    _ = try frame(f, .{});
    try t.expectEqual(@as(u32, 5), report[0]);
}
