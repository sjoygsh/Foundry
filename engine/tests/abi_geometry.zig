//! M48 Step 4: what a mod computes, drawn (`public-api-v10.md` §5): the exit, from C and read
//! back; every refusal; the limits, and room again after a destroy; and that no answer a system
//! can see depends on the upload pool.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const render = @import("render3d");
const rhi = @import("rhi");

const models = @import("model_content.zig");
const options = @import("mod_pipeline_options");

const t = std.testing;
const R = abi.Result;
const api = abi.TableOf(abi.Host).v10;
const g = abi.geometry_types;
const d3 = abi.public3d;
const Mat4 = core.math.Mat4;

const limited: abi.Limits = .{ .instances = 3, .geometry_bytes = 2048, .meshes = 2, .textures = 2, .materials = 2 };

fn policyFor(_: ?*anyopaque, id: core.ContentId) abi.Policy {
    return .{ .limits = if (id.eql(models.id("a:mod"))) limited else .{} };
}

const Fixture = struct {
    stack: *models.Stack,
    geometry: render.Geometry,
    set: render.Instances,
    host: abi.Host = .{},
    a: abi.Mod = .none,
    b: abi.Mod = .none,

    fn init(tasks: core.Tasks) !*Fixture {
        const f = try t.allocator.create(Fixture);
        const stack = try models.recordStack();
        f.* = .{ .stack = stack, .geometry = undefined, .set = try .init(t.allocator, .default) };
        f.geometry = .init(t.allocator, &stack.content, tasks, .{});
        f.set.geometry = &f.geometry;
        f.host = .{ .render3d_content = &stack.content, .render3d_instances = &f.set, .policy = .{ .of = &policyFor } };
        f.host.bind();
        f.a = try f.host.issueMod(models.id("a:mod"), "a:mod");
        f.b = try f.host.issueMod(models.id("b:mod"), "b:mod");
        return f;
    }

    fn deinit(f: *Fixture) void {
        f.host.unbind();
        f.set.deinit(&f.stack.content);
        f.geometry.deinit();
        f.stack.deinit();
        t.allocator.destroy(f);
    }

    fn pump(f: *Fixture) void {
        var budget: core.tasks.Budget = .unlimited;
        f.geometry.pump(&budget);
    }

    /// One whole frame, and its draws.
    fn frame(f: *Fixture, pixels: ?*Pixels) !u32 {
        f.pump();
        try f.stack.begin();
        try f.set.submit(&f.stack.content, &f.stack.renderer);
        try f.stack.finish(pixels);
        try t.expectEqual(@as(usize, 0), f.stack.violations());
        return f.stack.renderer.frameStats().draws;
    }
};

const Pixels = [models.target_size * models.target_size * 4]u8;

/// The colour at a point of the frame, as r, g, b.
fn at(f: *Fixture, pixels: *const Pixels, x: usize, y: usize) [3]u8 {
    const p = pixels[(y * models.target_size + x) * 4 ..][0..3].*;
    return if (f.stack.device.capabilities().surface_format == .bgra8_unorm_srgb) .{ p[2], p[1], p[0] } else p;
}

test "abi_geometry: a C mod's computed mesh draws with its painted texture, within its limit" {
    const f = try Fixture.init(core.tasks.immediate);
    defer f.deinit();
    const name = try abi.libraryFileNameAlloc(t.allocator, "geometry_client");
    defer t.allocator.free(name);
    const rel = try std.fmt.allocPrint(t.allocator, "native/{s}", .{name});
    defer t.allocator.free(rel);
    const bytes = try f.stack.os.readFile(t.allocator, options.geometry_client_path, 64 << 20);
    defer t.allocator.free(bytes);
    try f.stack.writeUnder(f.stack.out, rel, bytes);
    var loader = abi.NativeLoaderOf(abi.Host).init(t.allocator, &f.host);
    defer loader.deinit();
    // `a:mod` again: the policy goes by content ID, and a 64x64 texture is past its 2,048 bytes.
    try loader.load(&.{.{ .id = models.id("a:mod"), .name = "a:mod", .base_dir = f.stack.out, .file = "", .root = "native", .version = 1, .abi = .{ .min = 10, .max = 10 }, .native = "geometry_client" }}, &f.stack.diags);
    const item = &loader.loaded.items[0];
    try t.expect(f.host.modId(item.self) != null);
    // Destroyed handles still count, because the instance still draws them.
    try t.expectEqual(@as(u64, 1), f.host.used(item.self, .meshes));
    try t.expectEqual(@as(u64, 4 * (12 + 8) + 6 * 4), f.host.used(item.self, .geometry_bytes) - 4 * 4 * 4);

    var pixels: Pixels = undefined;
    try t.expectEqual(@as(u32, 1), try f.frame(&pixels));
    try shows(f, &pixels, 11, 16, .{ 1, 0, 0 });
    try shows(f, &pixels, 20, 16, .{ 0, 1, 0 });
    try shows(f, &pixels, 2, 2, .{ 0, 0, 1 });
    const repaint = item.library.symbol(*const fn () callconv(.c) R, "geometry_client_repaint").?;
    {
        const scope = f.host.enterCaller(item.self);
        defer scope.restore();
        try t.expectEqual(R.ok, repaint());
    }
    try t.expectEqual(@as(u32, 1), try f.frame(&pixels));
    try shows(f, &pixels, 11, 16, .{ 1, 1, 1 });
    try shows(f, &pixels, 20, 16, .{ 0, 1, 0 });
    f.host.refuseMod(item.self);
    try t.expectEqual(@as(u32, 0), f.geometry.meshes.count() + f.geometry.textures.count() + f.geometry.materials.count());
}

/// That a point shows `colour`, as the frame's tone map shows it. Nothing on the null device,
/// which draws no pixels: `zig build abi-v10-test -Drhi=metal` is where this proves anything.
fn shows(f: *Fixture, pixels: *const Pixels, x: usize, y: usize, colour: [3]f32) !void {
    if (rhi.backend == .null) return;
    const got = at(f, pixels, x, y);
    for (render.lighting.toneMap(colour), got) |linear, byte| {
        const encoded = if (linear <= 0.0031308) linear * 12.92 else 1.055 * std.math.pow(f32, linear, 1.0 / 2.4) - 0.055;
        const expected: i32 = @intFromFloat(@round(std.math.clamp(encoded, 0, 1) * 255));
        if (@abs(@as(i32, byte) - expected) > @as(i32, if (rhi.backend == .vulkan) 3 else 2)) {
            std.debug.print("({d}, {d}) is {any}, not {any}\n", .{ x, y, got, colour });
            return error.WrongPixel;
        }
    }
}

const corners = [_]d3.Vec3{ .{ .x = -1, .y = -1, .z = -2 }, .{ .x = 1, .y = -1, .z = -2 }, .{ .x = 1, .y = 1, .z = -2 }, .{ .x = -1, .y = 1, .z = -2 } };
const facing = [_]d3.Vec3{.{ .x = 0, .y = 0, .z = 1 }} ** 4;
const uvs = [_][2]f32{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } };
const quad = [_]u32{ 0, 1, 2, 0, 2, 3 };
const identity: d3.Mat4 = @bitCast(Mat4.identity);
const red = [_]u8{ 255, 0, 0, 255 } ** 16;
const red_material: g.MaterialRef = .{ .content = models.id("demo:materials.red") };

fn quadDesc() g.MeshDesc {
    return .{ .positions = &corners, .uvs = &uvs, .indices = &quad, .vertex_count = 4, .index_count = 6 };
}
fn redDesc() g.TextureDesc {
    return .{ .width = 4, .height = 4, .pixels = &red, .pixel_bytes = red.len };
}

test "abi_geometry: every wrong mesh, texture and material is refused and leaves nothing" {
    const f = try Fixture.init(core.tasks.immediate);
    defer f.deinit();
    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    const nan = std.math.nan(f32);

    var mesh: g.Mesh = .none;
    var bad_corners = corners;
    bad_corners[1].y = nan;
    const past = [_]u32{ 0, 1, 4 };
    const two = [_]g.Submesh{ .{ .first_index = 0, .index_count = 3 }, .{ .first_index = 3, .index_count = 6 } };
    var bad: [11]g.MeshDesc = @splat(quadDesc());
    bad[0].size = 8;
    bad[1].reserved = 1;
    bad[2].flags = 2;
    bad[3].positions = null;
    bad[4].vertex_count = 0;
    bad[5].positions = &bad_corners;
    bad[6].indices = &past;
    bad[6].index_count = 3;
    bad[7].index_count = 5;
    bad[8].submeshes = &two;
    bad[8].submesh_count = 2;
    bad[9].submesh_count = 1;
    bad[10].flags = g.mesh_generate_tangents; // no normals to make them from
    for (&bad, 0..) |*desc, i| t.expectEqual(R.invalid_argument, api.runtime_mesh_create(f.b, desc, &mesh)) catch |err| {
        std.debug.print("mesh {d}\n", .{i});
        return err;
    };

    var texture: g.Texture = .none;
    var wrong: [8]g.TextureDesc = @splat(redDesc());
    wrong[0].size = 8;
    wrong[1].width = 0;
    wrong[2].pixel_bytes = 63;
    wrong[3].color_space = 2;
    wrong[4].filter = 2;
    wrong[5].wrap = 3;
    wrong[6].mipmaps = 2;
    wrong[7].reserved = 1;
    for (&wrong) |*desc| try t.expectEqual(R.invalid_argument, api.runtime_texture_create(f.b, desc, &texture));

    var material: g.Material = .none;
    var odd: [7]g.MaterialDesc = @splat(.{});
    odd[0].size = 8;
    odd[1].flags = 4;
    odd[2].alpha_mode = 3;
    odd[3].base_color[2] = nan;
    odd[4].base_color[0] = 1.5;
    odd[5].alpha_cutoff = -1;
    odd[6].base_color_texture = .{ .content = models.id("demo:textures.crate"), .runtime = .{ .bits = 1 } };
    for (&odd) |*desc| try t.expectEqual(R.invalid_argument, api.runtime_material_create(f.b, desc, &material));
    try t.expectEqual(R.not_found, api.runtime_material_create(f.b, &.{ .shading = models.id("demo:shading.absent") }, &material));
    try t.expectEqual(R.not_found, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .content = models.id("demo:textures.absent") } }, &material));
    try t.expectEqual(R.invalid_handle, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .runtime = .{ .bits = 77 } } }, &material));

    // Refused before the texture has been anywhere near the device.
    var linear = redDesc();
    linear.color_space = 1;
    try t.expectEqual(R.ok, api.runtime_texture_create(f.b, &linear, &texture));
    try t.expectEqual(R.invalid_argument, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .runtime = texture } }, &material));
    // A region past an edge, an empty one, and one whose bytes disagree.
    for ([_][5]u32{ .{ 3, 0, 2, 1, 8 }, .{ 0, 0, 0, 1, 0 }, .{ 0, 0, 1, 1, 8 }, .{ 0xffff_ffff, 0, 1, 1, 4 } }) |w| {
        try t.expectEqual(R.invalid_argument, api.runtime_texture_write(texture, w[0], w[1], w[2], w[3], &red, w[4]));
    }
    try t.expectEqual(R.ok, api.runtime_texture_destroy(texture));
    try t.expectEqual(R.invalid_handle, api.runtime_texture_destroy(texture));

    const used: [4]u64 = .{ f.host.used(f.b, .meshes), f.host.used(f.b, .textures), f.host.used(f.b, .materials), f.host.used(f.b, .geometry_bytes) };
    try t.expectEqual([4]u64{ 0, 0, 0, 0 }, used);
    _ = try f.frame(null);
}

test "abi_geometry: instances of a mesh, their materials, and moving many at once" {
    const f = try Fixture.init(core.tasks.immediate);
    defer f.deinit();
    var mesh: g.Mesh = .none;
    var foreign: g.Mesh = .none;
    var instances: [2]d3.Instance = @splat(.none);
    var blue: g.Material = .none;
    {
        const other = f.host.enterCaller(f.b);
        defer other.restore();
        try t.expectEqual(R.ok, api.runtime_mesh_create(f.b, &quadDesc(), &foreign));
    }
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var desc = quadDesc();
    const halves = [_]g.Submesh{ .{ .first_index = 0, .index_count = 3 }, .{ .first_index = 3, .index_count = 3 } };
    desc.submeshes = &halves;
    desc.submesh_count = 2;
    try t.expectEqual(R.ok, api.runtime_mesh_create(f.a, &desc, &mesh));
    try t.expectEqual(R.ok, api.runtime_material_create(f.a, &.{ .base_color = .{ 0, 0, 1, 1 } }, &blue));

    const refs = [_]g.MaterialRef{ red_material, .{ .runtime = blue } };
    const both = [_]g.MaterialRef{.{ .content = models.id("demo:materials.red"), .runtime = blue }};
    const neither = [_]g.MaterialRef{.{}};
    const absent = [_]g.MaterialRef{.{ .content = models.id("demo:materials.absent") }};
    var sheared = identity;
    sheared.elements[3] = 1;
    const out = &instances[0];
    try t.expectEqual(R.refused, api.render3d_instance_create_mesh(f.a, foreign, &refs, 1, &identity, out));
    try t.expectEqual(R.refused, api.runtime_mesh_destroy(foreign));
    try t.expectEqual(R.refused, api.runtime_mesh_update(foreign, &desc));
    try t.expectEqual(R.refused, api.render3d_instance_create_mesh(f.b, mesh, &refs, 1, &identity, out));
    try t.expectEqual(R.invalid_handle, api.render3d_instance_create_mesh(f.a, .none, &refs, 1, &identity, out));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_mesh(f.a, mesh, &refs, 0, &identity, out));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_mesh(f.a, mesh, &refs, 9, &identity, out));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_mesh(f.a, mesh, &both, 1, &identity, out));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_mesh(f.a, mesh, &neither, 1, &identity, out));
    try t.expectEqual(R.not_found, api.render3d_instance_create_mesh(f.a, mesh, &absent, 1, &identity, out));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_create_mesh(f.a, mesh, &refs, 1, &sheared, out));
    for (&instances) |*instance| try t.expectEqual(R.ok, api.render3d_instance_create_mesh(f.a, mesh, &refs, 2, &identity, instance));
    try t.expectEqual(@as(u32, 4), try f.frame(null));

    // Either kind of slot takes either kind of material, and gives its own back.
    var model: d3.Instance = .none;
    try t.expectEqual(R.ok, api.render3d_instance_create(f.a, models.id("demo:models.pair"), &identity, &model));
    try t.expectEqual(R.limit, api.render3d_instance_create_mesh(f.a, mesh, &refs, 2, &identity, out));
    try t.expectEqual(R.ok, api.render3d_instance_set_material_ex(model, 0, &refs[1]));
    try t.expectEqual(R.ok, api.render3d_instance_set_material_ex(instances[0], 0, &refs[1]));
    try t.expectEqual(R.ok, api.render3d_instance_set_material(instances[0], 1, models.id("demo:materials.crate")));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_set_material_ex(instances[0], 2, &refs[1]));
    try t.expectEqual(R.invalid_argument, api.render3d_instance_set_material_ex(instances[0], 0, &both[0]));
    try t.expectEqual(R.ok, api.runtime_material_destroy(blue));
    try t.expectEqual(R.invalid_handle, api.render3d_instance_set_material_ex(instances[1], 0, &refs[1]));
    try t.expectEqual(@as(u32, 6), try f.frame(null));
    try t.expectEqual(R.ok, api.render3d_instance_set_material_ex(instances[0], 0, &.{}));

    // All or none.
    var worlds = [2]d3.Mat4{ @bitCast(Mat4.translation(.init(3, 0, 0))), sheared };
    try t.expectEqual(R.invalid_argument, api.render3d_instances_set_worlds(f.a, &instances, &worlds, 2));
    worlds[1] = worlds[0];
    const stale = [2]d3.Instance{ instances[0], .{ .bits = 0xffff } };
    try t.expectEqual(R.invalid_handle, api.render3d_instances_set_worlds(f.a, &stale, &worlds, 2));
    try t.expectEqual(R.limit, api.render3d_instances_set_worlds(f.a, &instances, &worlds, 5000));
    const first = instances[0].unwrap(render.InstanceHandle);
    try t.expectEqual(@as(f32, 0), f.set.instances.getConst(first).?.world.cols[3][0]);
    try t.expectEqual(R.ok, api.render3d_instances_set_worlds(f.a, &instances, &worlds, 2));
    try t.expectEqual(@as(f32, 3), f.set.instances.getConst(first).?.world.cols[3][0]);
    try t.expectEqual(R.ok, api.render3d_instances_set_worlds(f.a, &instances, &worlds, 0));

    // A lit material needs normals: the instance is skipped and counted until the mesh has them.
    var lit: g.Material = .none;
    try t.expectEqual(R.ok, api.runtime_material_create(f.a, &.{ .shading = render.lit_id }, &lit));
    for (0..2) |slot| try t.expectEqual(R.ok, api.render3d_instance_set_material_ex(instances[1], @intCast(slot), &.{ .runtime = lit }));
    _ = try f.frame(null);
    try t.expectEqual(@as(u32, 1), f.stack.renderer.frameStats().instances_refused);
    desc.normals = &facing;
    desc.flags = g.mesh_generate_tangents;
    try t.expectEqual(R.ok, api.runtime_mesh_update(mesh, &desc));
    _ = try f.frame(null);
    try t.expectEqual(@as(u32, 0), f.stack.renderer.frameStats().instances_refused);

    // Everything the instances kept goes with them.
    try t.expectEqual(R.ok, api.runtime_mesh_destroy(mesh));
    try t.expectEqual(R.ok, api.runtime_material_destroy(lit));
    try t.expectEqual(@as(u64, 1), f.host.used(f.a, .meshes));
    for ([_]d3.Instance{ instances[0], instances[1], model }) |instance| try t.expectEqual(R.ok, api.render3d_instance_destroy(instance));
    try t.expectEqual(@as(u64, 0), f.host.used(f.a, .meshes) + f.host.used(f.a, .materials) + f.host.used(f.a, .geometry_bytes));
}

test "abi_geometry: each limit is reached, and there is room again once something goes" {
    const f = try Fixture.init(core.tasks.immediate);
    defer f.deinit();
    const scope = f.host.enterCaller(f.a);
    defer scope.restore();
    var meshes: [3]g.Mesh = @splat(.none);
    var textures: [3]g.Texture = @splat(.none);
    var materials: [3]g.Material = @splat(.none);
    for (0..2) |i| {
        try t.expectEqual(R.ok, api.runtime_mesh_create(f.a, &quadDesc(), &meshes[i]));
        try t.expectEqual(R.ok, api.runtime_texture_create(f.a, &redDesc(), &textures[i]));
        try t.expectEqual(R.ok, api.runtime_material_create(f.a, &.{ .base_color_texture = .{ .runtime = textures[i] } }, &materials[i]));
    }
    try t.expectEqual(R.limit, api.runtime_mesh_create(f.a, &quadDesc(), &meshes[2]));
    try t.expectEqual(R.limit, api.runtime_texture_create(f.a, &redDesc(), &textures[2]));
    try t.expectEqual(R.limit, api.runtime_material_create(f.a, &.{}, &materials[2]));

    // Destroyed and still bound is still held. A material that lets go of it frees it.
    try t.expectEqual(R.ok, api.runtime_texture_destroy(textures[0]));
    try t.expectEqual(R.limit, api.runtime_texture_create(f.a, &redDesc(), &textures[2]));
    try t.expectEqual(R.ok, api.runtime_material_set(materials[0], &.{}));
    try t.expectEqual(R.ok, api.runtime_texture_create(f.a, &redDesc(), &textures[2]));
    try t.expectEqual(R.ok, api.runtime_mesh_destroy(meshes[0]));

    // Bytes. The counts are ones a mesh may have, but claimed far past these arrays: the limit
    // refuses them before reading.
    var huge = quadDesc();
    huge.vertex_count = 10_000_000;
    try t.expectEqual(R.limit, api.runtime_mesh_create(f.a, &huge, &meshes[2]));
    try t.expectEqual(R.limit, api.runtime_mesh_update(meshes[1], &huge));
    // A mesh counts as its largest contents, since the device keeps their room.
    const before = f.host.used(f.a, .geometry_bytes);
    var bigger = quadDesc();
    bigger.normals = &facing;
    try t.expectEqual(R.ok, api.runtime_mesh_update(meshes[1], &bigger));
    try t.expectEqual(before + 48, f.host.used(f.a, .geometry_bytes));
    try t.expectEqual(R.ok, api.runtime_mesh_update(meshes[1], &quadDesc()));
    try t.expectEqual(before + 48, f.host.used(f.a, .geometry_bytes));
    var mipped = redDesc();
    mipped.mipmaps = 1;
    try t.expectEqual(R.ok, api.runtime_texture_destroy(textures[2]));
    const room = f.host.used(f.a, .geometry_bytes);
    try t.expectEqual(R.ok, api.runtime_texture_create(f.a, &mipped, &textures[2]));
    try t.expectEqual(room + 4 * (16 + 4 + 1), f.host.used(f.a, .geometry_bytes));
    _ = try f.frame(null);
}

/// The same calls whatever the pool does, and every answer they gave.
fn story(f: *Fixture, mipmaps: u32, seen: *std.ArrayList(R), step: *const fn (*Fixture) anyerror!void) !void {
    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    var mesh: g.Mesh = .none;
    var texture: g.Texture = .none;
    var material: g.Material = .none;
    var instance: d3.Instance = .none;
    var desc = redDesc();
    desc.mipmaps = mipmaps;
    desc.filter = 1;
    const white = [_]u8{255} ** 16;
    try seen.append(t.allocator, api.runtime_mesh_create(f.b, &quadDesc(), &mesh));
    try seen.append(t.allocator, api.runtime_texture_create(f.b, &desc, &texture));
    try seen.append(t.allocator, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .runtime = texture } }, &material));
    try seen.append(t.allocator, api.render3d_instance_create_mesh(f.b, mesh, &.{.{ .runtime = material }}, 1, &identity, &instance));
    for (0..6) |i| {
        try step(f);
        // Replaced before it may have arrived, or even been sent.
        for (0..2) |_| {
            var next = quadDesc();
            if (i % 2 == 0) next.normals = &facing;
            try seen.append(t.allocator, api.runtime_mesh_update(mesh, &next));
            try seen.append(t.allocator, api.runtime_texture_write(texture, @intCast(i % 3), 0, 2, 2, &white, white.len));
            try seen.append(t.allocator, api.runtime_texture_write(texture, 3, 3, 1, 1, &white, 4));
        }
        try seen.append(t.allocator, api.runtime_material_set(material, &.{ .roughness = 0.5, .base_color_texture = .{ .runtime = texture } }));
    }
    try seen.append(t.allocator, api.runtime_texture_destroy(texture));
    try seen.append(t.allocator, api.runtime_mesh_destroy(mesh));
    try step(f);
}

test "abi_geometry: no answer depends on the pool, and the newest contents arrive in any order" {
    const Step = struct {
        var manual: ?*core.tasks.Manual = null;
        fn frame(f: *Fixture) !void {
            _ = try f.frame(null);
        }
        fn none(_: *Fixture) !void {}
        fn all(f: *Fixture) !void {
            _ = try f.frame(null);
            while (manual.?.held.items.len != 0) manual.?.runLast();
        }
        fn one(f: *Fixture) !void {
            _ = try f.frame(null);
            if (manual.?.held.items.len != 0) manual.?.runLast();
        }
    };
    for ([_]u32{ 0, 1 }) |mipmaps| {
        var expected: std.ArrayList(R) = .empty;
        defer expected.deinit(t.allocator);
        var picture: Pixels = @splat(0);
        {
            const f = try Fixture.init(core.tasks.immediate);
            defer f.deinit();
            try story(f, mipmaps, &expected, Step.frame);
            for (expected.items) |r| try t.expectEqual(R.ok, r);
            try t.expectEqual(@as(u32, 1), try f.frame(&picture));
            // Both writes of a pair arrived, and nothing between them changed.
            for ([_][2]usize{ .{ 10, 10 }, .{ 22, 22 } }) |p| try shows(f, &picture, p[0], p[1], .{ 1, 1, 1 });
            try shows(f, &picture, 10, 22, .{ 1, 0, 0 });
        }
        for ([_]*const fn (*Fixture) anyerror!void{ Step.none, Step.all, Step.one }) |step| {
            var manual: core.tasks.Manual = try .init(t.allocator, 64);
            defer manual.deinit();
            Step.manual = &manual;
            const f = try Fixture.init(manual.tasks());
            defer f.deinit();
            var seen: std.ArrayList(R) = .empty;
            defer seen.deinit(t.allocator);
            try story(f, mipmaps, &seen, step);
            try t.expectEqualSlices(R, expected.items, seen.items);
            for (0..12) |_| {
                f.pump();
                while (manual.held.items.len != 0) manual.runLast();
            }
            f.pump();
            var pixels: Pixels = @splat(0);
            try t.expectEqual(@as(u32, 1), try f.frame(&pixels));
            if (rhi.backend != .null) try t.expectEqualSlices(u8, &picture, &pixels);
            // The last mesh sent has no normals: positions and uvs alone.
            var meshes = f.geometry.meshes.iterator();
            const drawn = f.geometry.drawnMesh(meshes.next().?.id).?;
            try t.expectEqual(@as(u8, 0b1001), f.stack.renderer.meshes.getConst(drawn).?.stream_mask);
            // Nothing was made and forgotten.
            var left = f.set.instances.iterator();
            try f.set.destroy(&f.stack.content, left.next().?.id);
            while (manual.held.items.len != 0) manual.runLast();
            f.pump();
            while (manual.held.items.len != 0) manual.runLast();
            f.pump();
            try t.expectEqual(@as(u32, 0), f.stack.renderer.meshes.count() + f.geometry.uploads.requests.count());
        }
    }
}

test "abi_geometry: a mipmapped texture is itself from a distance, before and after a write" {
    const f = try Fixture.init(core.tasks.immediate);
    defer f.deinit();
    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    var mesh: g.Mesh = .none;
    var texture: g.Texture = .none;
    var material: g.Material = .none;
    var instance: d3.Instance = .none;
    var desc = redDesc();
    desc.mipmaps = 1;
    try t.expectEqual(R.ok, api.runtime_mesh_create(f.b, &quadDesc(), &mesh));
    try t.expectEqual(R.ok, api.runtime_texture_create(f.b, &desc, &texture));
    try t.expectEqual(R.ok, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .runtime = texture } }, &material));
    // Two pixels across: only the smallest levels are sampled.
    const small: d3.Mat4 = @bitCast(Mat4.trs(.init(0, 0, -1), .identity, .init(0.15, 0.15, 1)));
    try t.expectEqual(R.ok, api.render3d_instance_create_mesh(f.b, mesh, &.{.{ .runtime = material }}, 1, &small, &instance));
    var pixels: Pixels = undefined;
    _ = try f.frame(&pixels);
    try shows(f, &pixels, 16, 16, .{ 1, 0, 0 });
    const green = [_]u8{ 0, 255, 0, 255 } ** 16;
    try t.expectEqual(R.ok, api.runtime_texture_write(texture, 0, 0, 4, 4, &green, green.len));
    _ = try f.frame(&pixels);
    try shows(f, &pixels, 16, 16, .{ 0, 1, 0 });
}

test "abi_geometry: state is for the screen, and a waiting instance draws nothing rather than part" {
    var manual: core.tasks.Manual = try .init(t.allocator, 64);
    defer manual.deinit();
    const f = try Fixture.init(manual.tasks());
    defer f.deinit();
    const scope = f.host.enterCaller(f.b);
    defer scope.restore();
    var mesh: g.Mesh = .none;
    var texture: g.Texture = .none;
    var material: g.Material = .none;
    var instance: d3.Instance = .none;
    var state: u32 = 9;
    try t.expectEqual(R.ok, api.runtime_mesh_create(f.b, &quadDesc(), &mesh));
    try t.expectEqual(R.ok, api.runtime_texture_create(f.b, &redDesc(), &texture));
    try t.expectEqual(R.ok, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .runtime = texture } }, &material));
    try t.expectEqual(R.ok, api.render3d_instance_create_mesh(f.b, mesh, &.{.{ .runtime = material }}, 1, &identity, &instance));
    try t.expectEqual(@as(u32, 0), try f.frame(null));
    try t.expectEqual(@as(u32, 1), f.stack.renderer.frameStats().pending_models);
    try t.expectEqual(R.ok, api.runtime_material_state(material, &state));
    try t.expectEqual(g.pending, state);
    // The mesh alone has arrived: still nothing.
    manual.runNext();
    try t.expectEqual(@as(u32, 0), try f.frame(null));
    try t.expectEqual(R.ok, api.runtime_mesh_state(mesh, &state));
    try t.expectEqual(g.ready, state);
    try t.expectEqual(R.ok, api.runtime_texture_state(texture, &state));
    try t.expectEqual(g.pending, state);
    while (manual.held.items.len != 0) manual.runNext();
    try t.expectEqual(@as(u32, 1), try f.frame(null));
    try t.expectEqual(R.ok, api.runtime_material_state(material, &state));
    try t.expectEqual(g.ready, state);

    // A model whose slot waits for a material draws nothing, not its own material for a moment.
    var late: g.Texture = .none;
    var waiting: g.Material = .none;
    var model: d3.Instance = .none;
    try t.expectEqual(R.ok, api.runtime_texture_create(f.b, &redDesc(), &late));
    try t.expectEqual(R.ok, api.runtime_material_create(f.b, &.{ .base_color_texture = .{ .runtime = late } }, &waiting));
    try t.expectEqual(R.ok, api.render3d_instance_create(f.b, models.id("demo:models.pair"), &identity, &model));
    try t.expectEqual(R.ok, api.render3d_instance_set_material_ex(model, 0, &.{ .runtime = waiting }));
    try t.expectEqual(@as(u32, 1), try f.frame(null));
    const counts = f.stack.renderer.frameStats();
    try t.expectEqual([2]u32{ 1, 0 }, [2]u32{ counts.pending_models, counts.instances_refused });
    while (manual.held.items.len != 0) manual.runNext();
    try t.expectEqual(@as(u32, 3), try f.frame(null));
    try t.expectEqual(R.ok, api.render3d_instance_destroy(model));

    // Changed again: pending, and the old contents draw meanwhile.
    try t.expectEqual(R.ok, api.runtime_mesh_update(mesh, &quadDesc()));
    try t.expectEqual(@as(u32, 1), try f.frame(null));
    try t.expectEqual(R.ok, api.runtime_mesh_state(mesh, &state));
    try t.expectEqual(g.pending, state);

    const Look = struct {
        var mesh_: g.Mesh = .none;
        var texture_: g.Texture = .none;
        var material_: g.Material = .none;
        var got: [3]R = @splat(.ok);
        fn update(_: ?*anyopaque, _: ?*const abi.Step) callconv(.c) void {
            var out: u32 = 0;
            got = .{ api.runtime_mesh_state(mesh_, &out), api.runtime_texture_state(texture_, &out), api.runtime_material_state(material_, &out) };
        }
    };
    Look.mesh_ = mesh;
    Look.texture_ = texture;
    Look.material_ = material;
    const slot = f.host.openSystem(f.b, .{ .ctx = null, .update = Look.update }) orelse return error.TestUnexpectedResult;
    defer f.host.closeSystem(slot);
    var world: @import("scene").World = undefined; // never read: the ABI drops it
    abi.Host.systemUpdate(slot, &world, .{ .tick = 0, .delta = .{ .ns = 1 } });
    try t.expectEqual([3]R{ .refused, .refused, .refused }, Look.got);
    while (manual.held.items.len != 0) manual.runNext();
    f.pump();
    while (manual.held.items.len != 0) manual.runNext();
}
