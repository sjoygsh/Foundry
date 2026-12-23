//! Models by content ID: a compiled package to `render3d.Content`'s draws.
//!
//! `content.zig` reads records and composes assets that only exist once a package has been
//! compiled, mounted and loaded, so its tests are here, over the real compiler (the same one
//! `fpack` and the editor run), store, registry and renderer (`meshes.md` §8, §11 item 4).

const std = @import("std");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const rhi = @import("rhi");
const asset = @import("asset");
const author = @import("author");
const render3d = @import("render3d");
const app = @import("app");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;
const rgbaPng = @import("ui_theme.zig").rgbaPng;

pub const target_size = 32;
const target_bytes = target_size * target_size * 4;

const manifest =
    \\foundry:mod demo:content { name "test" version 1 license "Apache-2.0" }
;

/// A quad at z = -2 facing +Z, the same numbers the glTF below stores.
const quad_positions = [_]Vec3{ .init(-1, -1, -2), .init(1, -1, -2), .init(1, 1, -2), .init(-1, 1, -2) };
const quad_uvs = [_][2]f32{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } };
const quad_indices = [_]u16{ 0, 1, 2, 0, 2, 3 };

pub fn id(text: []const u8) ContentId {
    return ContentId.fromString(text);
}

/// Source tree, install tree, and every module between them, torn down in dependency order:
/// `Content` hands its assets back through the registry, which calls into the renderer.
pub const Stack = struct {
    gpa: Allocator,
    os: *platform.os.Os,
    tmp: std.testing.TmpDir,
    /// What an author edits.
    src: []u8,
    /// What an install holds: the compiler's generated assets, and the source files copied
    /// beside them, as the build stages a package. The registry mounts this.
    out: []u8,
    schemas: data.Registry,
    diags: data.Diagnostics,
    store: data.Store,
    bytes: std.ArrayList(u8) = .empty,
    device: *rhi.Device,
    renderer: render3d.Renderer,
    assets: asset.Registry,
    content: render3d.Content,

    pub fn init(samples: u32) !*Stack {
        const gpa = testing.allocator;
        const os = try platform.os.Os.init(gpa, .{ .app_name = "foundry-integration", .env = &.{} });
        errdefer os.deinit();
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path_len = try tmp.dir.realPath(testing.io, &path_buf);
        const src = try platform.os.joinPath(gpa, &.{ path_buf[0..path_len], "src" });
        errdefer gpa.free(src);
        const out = try platform.os.joinPath(gpa, &.{ path_buf[0..path_len], "out" });
        errdefer gpa.free(out);
        const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = target_size, .height = target_size } });
        errdefer device.deinit();

        const self = try gpa.create(Stack);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .os = os,
            .tmp = tmp,
            .src = src,
            .out = out,
            .schemas = .init(gpa, .default),
            .diags = .init(gpa, .default),
            .store = .init(gpa, .default),
            .device = device,
            .renderer = try render3d.Renderer.init(gpa, device, .{ .sample_count = samples }),
            .assets = undefined,
            .content = undefined,
        };
        self.assets = .init(gpa, os, &self.store, .{});
        self.content = .init(gpa, &self.renderer, &self.assets, .default);
        try self.write("mod.fdt", manifest);
        return self;
    }

    pub fn deinit(self: *Stack) void {
        self.content.deinit();
        self.assets.deinit(self.gpa);
        self.renderer.deinit();
        self.device.deinit();
        self.store.deinit(self.gpa);
        self.schemas.deinit(self.gpa);
        self.diags.deinit(self.gpa);
        self.bytes.deinit(self.gpa);
        self.gpa.free(self.src);
        self.gpa.free(self.out);
        self.os.deinit();
        self.tmp.cleanup();
        self.gpa.destroy(self);
    }

    pub fn writeUnder(self: *Stack, root: []const u8, rel: []const u8, contents: []const u8) !void {
        const path = try platform.os.joinPath(self.gpa, &.{ root, rel });
        defer self.gpa.free(path);
        if (std.fs.path.dirname(path)) |parent| try self.os.createDirPath(parent);
        try self.os.writeFile(path, contents);
    }

    /// An authoring file only: text, or a glTF and its buffer.
    pub fn write(self: *Stack, rel: []const u8, contents: []const u8) !void {
        try self.writeUnder(self.src, rel, contents);
    }

    /// A runtime file the install carries as it is: a PNG, an `.fmesh`.
    pub fn install(self: *Stack, rel: []const u8, contents: []const u8) !void {
        try self.writeUnder(self.src, rel, contents);
        try self.writeUnder(self.out, rel, contents);
    }

    /// Compiles `src` and loads it in place of whatever was loaded, as `app`'s package reload
    /// does: the store is replaced at the same address, and the registry remounted.
    pub fn build(self: *Stack) !void {
        var next: std.ArrayList(u8) = .empty;
        errdefer next.deinit(self.gpa);
        const identity = try author.compile(self.gpa, self.os, self.src, .{ .assets_out = self.out }, &self.schemas, &self.diags, &next);
        defer self.gpa.free(identity.name);

        self.assets.clearMounts();
        self.store.deinit(self.gpa);
        self.bytes.deinit(self.gpa);
        self.bytes = next;
        self.store = .init(self.gpa, .default);
        const handle = try self.store.add(self.gpa, "demo:content", self.bytes.items, &self.schemas, &self.diags);
        try self.assets.mount(self.gpa, handle, self.out);
    }

    /// `build`, then what a host does when the content generation moves.
    pub fn reload(self: *Stack) !void {
        try self.build();
        _ = self.assets.reloadAll(self.gpa);
        try self.content.contentChanged();
    }

    pub fn begin(self: *Stack) !void {
        try self.renderer.begin(.{
            .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 },
            .target_size = .{ .width = target_size, .height = target_size },
            .clear_color = .{ 0, 0, 1, 1 },
        });
    }

    /// Records what was submitted since `begin`, and reads the surface back when asked.
    pub fn finish(self: *Stack, pixels: ?*[target_bytes]u8) !void {
        const readback = if (pixels != null) try self.device.createBuffer(.{
            .label = "model content readback",
            .size = target_bytes,
            .usage = .{ .copy_dst = true },
            .memory = .readback,
        }) else rhi.BufferHandle.none;
        defer if (!readback.isNone()) self.device.destroyBuffer(readback);

        const frame = try self.device.beginFrame();
        var cmd = try self.device.beginCommandBuffer();
        try self.renderer.prepare(cmd, frame);
        try self.renderer.recordFrame(cmd, frame, false);
        if (pixels != null) {
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
            try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = target_size, .height = target_size }, .dst = readback });
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
        }
        try cmd.submit();
        try self.device.endFrame();
        if (pixels) |destination| {
            self.device.waitIdle();
            const mapped = try self.device.mapBuffer(readback);
            @memcpy(destination, mapped[0..target_bytes]);
            self.device.unmapBuffer(readback);
        }
    }

    pub fn violations(self: *Stack) usize {
        return if (rhi.backend == .null) self.device.violationCount() else 0;
    }

    pub fn materialDesc(self: *Stack, handle: render3d.MaterialHandle) render3d.MaterialDesc {
        return self.renderer.materials.getConst(handle).?.desc;
    }
};

pub const Pixels = [target_bytes]u8;

/// That a point of a frame shows `colour`, as the frame's tone map shows it. Nothing on the null
/// device, which draws no pixels: the bar's Metal run is where this proves anything.
pub fn expectColour(stack: *Stack, pixels: *const Pixels, x: usize, y: usize, colour: [3]f32) !void {
    if (rhi.backend == .null) return;
    const p = pixels[(y * target_size + x) * 4 ..][0..3].*;
    const got: [3]u8 = if (stack.device.capabilities().surface_format == .bgra8_unorm_srgb) .{ p[2], p[1], p[0] } else p;
    for (render3d.lighting.toneMap(colour), got) |linear, byte| {
        const encoded = if (linear <= 0.0031308) linear * 12.92 else 1.055 * std.math.pow(f32, linear, 1.0 / 2.4) - 0.055;
        const expected: i32 = @intFromFloat(@round(std.math.clamp(encoded, 0, 1) * 255));
        if (@abs(@as(i32, byte) - expected) > @as(i32, if (rhi.backend == .vulkan) 3 else 2)) {
            std.debug.print("({d}, {d}) is {any}, not {any}\n", .{ x, y, got, colour });
            return error.WrongPixel;
        }
    }
}

pub fn quadFile(gpa: Allocator) ![]u8 {
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 6 }};
    const streams = [_]asset.MeshStream{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&quad_positions) },
        .{ .semantic = .uv0, .format = .float32x2, .bytes = std.mem.sliceAsBytes(&quad_uvs) },
    };
    return asset.mesh_file.write(gpa, .{
        .vertex_count = quad_positions.len,
        .streams = &streams,
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&quad_indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&quad_positions),
    });
}

pub const animation_records =
    \\foundry:material demo:skin.material { base_color { r 0.6 g 0.3 b 0.1 a 1 } }
    \\foundry:model demo:skin.model {
    \\ slots [ { name "main" material demo:skin.material } ]
    \\ parts [ { mesh demo:skin.mesh submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } } ]
    \\ skeleton demo:skin.rig
    \\ clips [ { name "walk" clip demo:skin.walk } ]
    \\}
;

fn rigFile(gpa: Allocator, count: usize) ![]u8 {
    const parents = [_]u16{ asset.skeleton.no_parent, 0 };
    const rest = [_]core.math.Transform{ .{}, .{} };
    const inverse = [_]Mat4{ .identity, .identity };
    const names = [_][]const u8{ "root", "child" };
    return asset.skeleton.write(gpa, .{ .parents = parents[0..count], .rest = rest[0..count], .inverse_bind = inverse[0..count], .names = names[0..count] });
}

fn clipFile(gpa: Allocator, count: u32) ![]u8 {
    return asset.animation.write(gpa, .{ .duration = 1, .joint_count = count, .tracks = &.{} });
}

pub fn animationStack(rig_count: usize, clip_count: u32, text: []const u8) !*Stack {
    const stack = try Stack.init(1);
    errdefer stack.deinit();
    const joints = [_][4]u8{.{ 0, 255, 255, 255 }} ** 4;
    const weights = [_][4]f32{.{ 1, 0, 0, 0 }} ** 4;
    const box = try asset.Mesh.computeBounds(&quad_positions);
    const mesh = try asset.mesh_file.write(stack.gpa, .{ .vertex_count = 4, .bounds = box, .joint_bounds = &.{box}, .streams = &.{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&quad_positions) },
        .{ .semantic = .joints, .format = .uint8x4, .bytes = std.mem.sliceAsBytes(&joints) },
        .{ .semantic = .weights, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&weights) },
    }, .index_format = .uint16, .indices = std.mem.sliceAsBytes(&quad_indices), .submeshes = &.{.{ .first_index = 0, .index_count = 6 }} });
    defer stack.gpa.free(mesh);
    try stack.install("skin/mesh.fmesh", mesh);
    const rig = try rigFile(stack.gpa, rig_count);
    defer stack.gpa.free(rig);
    try stack.install("skin/rig.fskel", rig);
    const clip = try clipFile(stack.gpa, clip_count);
    defer stack.gpa.free(clip);
    try stack.install("skin/walk.fanim", clip);
    try stack.write("skin.fdt", text);
    try stack.build();
    return stack;
}

test "M24 model animation assets are current handle borrows and palette refusals submit no parts" {
    const stack = try animationStack(1, 1, animation_records);
    defer stack.deinit();
    const model = try stack.content.acquireModel(id("demo:skin.model"));
    try testing.expectEqual(@as(usize, 1), stack.content.skeletonOf(model).?.parents.len);
    try testing.expectEqual(@as(u32, 1), stack.content.clipOf(model, "walk").?.joint_count);
    try testing.expect(stack.content.clipOf(model, "missing") == null);
    try stack.begin();
    try testing.expectError(error.MissingSkin, stack.content.drawModel(.{ .model = model, .world = .identity }));
    try testing.expectError(error.InvalidSkinCount, stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{ .identity, .identity } }));
    try testing.expectEqual(@as(usize, 0), stack.renderer.draws.items.len);
    try stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{.identity} });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 4), stack.renderer.frameStats().skinned_vertices);
    // A separately overridden clip can mismatch the unchanged model's rig. Refuse before
    // any submission, then follow a healthy reload through the same retained handles.
    const bad_clip = try clipFile(stack.gpa, 2);
    defer stack.gpa.free(bad_clip);
    try stack.writeUnder(stack.out, "skin/walk.fanim", bad_clip);
    _ = stack.assets.reloadAll(stack.gpa);
    try stack.begin();
    try testing.expectError(error.SkeletonMismatch, stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{.identity} }));
    try testing.expectEqual(@as(usize, 0), stack.renderer.draws.items.len);
    const good_clip = try clipFile(stack.gpa, 1);
    defer stack.gpa.free(good_clip);
    try stack.writeUnder(stack.out, "skin/walk.fanim", good_clip);
    _ = stack.assets.reloadAll(stack.gpa);
    try stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{.identity} });
    try stack.finish(null);
    // Skeleton override is checked independently of the clip and mesh.
    const renamed = try std.mem.replaceOwned(u8, stack.gpa, animation_records, "name \"walk\"", "name \"stride\"");
    defer stack.gpa.free(renamed);
    try stack.write("skin.fdt", renamed);
    try stack.reload();
    try testing.expect(stack.content.clipOf(model, "walk") == null);
    try testing.expectEqual(@as(u32, 1), stack.content.clipOf(model, "stride").?.joint_count);
    const bad_rig = try rigFile(stack.gpa, 2);
    defer stack.gpa.free(bad_rig);
    try stack.writeUnder(stack.out, "skin/rig.fskel", bad_rig);
    _ = stack.assets.reloadAll(stack.gpa);
    try stack.begin();
    try testing.expectError(error.SkeletonMismatch, stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{ .identity, .identity } }));
    try testing.expectEqual(@as(usize, 0), stack.renderer.draws.items.len);
    const good_rig = try rigFile(stack.gpa, 1);
    defer stack.gpa.free(good_rig);
    try stack.writeUnder(stack.out, "skin/rig.fskel", good_rig);
    _ = stack.assets.reloadAll(stack.gpa);
    // A caller can explicitly retire a resident handle. A still-retained asset payload
    // must not turn that stale renderer handle into an optional-unwrapping trap. The reload
    // inside this frame doomed the old mesh (`runtime-geometry.md` §4.2), so retire the live one.
    var meshes = stack.renderer.meshes.iterator();
    const live = while (meshes.next()) |entry| {
        if (!entry.value.doomed) break entry.id;
    } else unreachable;
    stack.renderer.destroyMesh(live);
    try testing.expectError(error.InvalidMesh, stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{.identity} }));
    try testing.expectEqual(@as(usize, 0), stack.renderer.draws.items.len);
    stack.content.releaseModel(model);
    try testing.expect(stack.content.skeletonOf(model) == null);
    try testing.expect(stack.content.clipOf(model, "stride") == null);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "M24 models refuse missing rigs incompatible assets duplicate names and clip limits" {
    for ([_][2]u32{ .{ 2, 1 }, .{ 1, 2 }, .{ 2, 2 } }) |counts| {
        const stack = try animationStack(counts[0], counts[1], animation_records);
        defer stack.deinit();
        try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:skin.model")));
        try testing.expectEqual(@as(u32, 0), stack.content.models.count());
    }
    for ([_]struct { from: []const u8, to: []const u8 }{
        .{ .from = " skeleton demo:skin.rig", .to = "" },
        .{ .from = "{ name \"walk\" clip demo:skin.walk }", .to = "{ name \"walk\" clip demo:skin.walk } { name \"walk\" clip demo:skin.walk }" },
        .{ .from = "name \"walk\"", .to = "name \"\"" },
    }) |edit| {
        const text = try std.mem.replaceOwned(u8, testing.allocator, animation_records, edit.from, edit.to);
        defer testing.allocator.free(text);
        const stack = try animationStack(1, 1, text);
        defer stack.deinit();
        try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:skin.model")));
    }
    const stack = try animationStack(1, 1, animation_records);
    defer stack.deinit();
    stack.content.limits.max_clips = 0;
    try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:skin.model")));
    stack.content.limits.max_clips = 1;
    stack.content.limits.max_clip_name_bytes = 3;
    try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:skin.model")));
}

// `light.md` §11: the compiler, real mod ordering and Content, not a code-material
// stand-in for an override. Both pixel values are checked against the same CPU oracle.
test "a compiled content mod changes a lit pixel through resolved package order" {
    for ([_]u32{ 1, 4 }) |samples| {
        var before: [4]u8 = undefined;
        for ([_]bool{ false, true }) |enabled| {
            const stack = try Stack.init(samples);
            defer stack.deinit();
            const normals = [_]Vec3{Vec3.init(0, 0, 1)} ** 4;
            const mesh = try asset.mesh_file.write(stack.gpa, .{
                .vertex_count = 4,
                .streams = &.{
                    .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&quad_positions) },
                    .{ .semantic = .normal, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&normals) },
                },
                .index_format = .uint16,
                .indices = std.mem.sliceAsBytes(&quad_indices),
                .submeshes = &.{.{ .first_index = 0, .index_count = 6 }},
                .bounds = try asset.Mesh.computeBounds(&quad_positions),
            });
            defer stack.gpa.free(mesh);
            try stack.install("meshes/lit.fmesh", mesh);
            try stack.write("content.fdt",
                \\foundry:mesh demo:meshes.lit { source "meshes/lit.fmesh" }
                \\foundry:material demo:materials.lit { shading foundry:shading.lit base_color { r 0.7 g 0.2 b 0.1 a 1 } roughness 0.7 }
                \\foundry:model demo:models.lit {
                \\ slots [{ name "lit" material demo:materials.lit }]
                \\ parts [{ mesh demo:meshes.lit submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } }]
                \\}
            );
            try stack.build();
            try stack.writeUnder(stack.out, "demo.fpk", stack.bytes.items);
            const base_path = try platform.os.joinPath(stack.gpa, &.{ stack.out, "demo.fpk" });
            defer stack.gpa.free(base_path);
            var deps = try author.dependency.Set.load(stack.gpa, stack.os, &.{.{ .path = base_path }}, .default, &stack.diags);
            defer deps.deinit();
            const mod_src = try platform.os.joinPath(stack.gpa, &.{ stack.src, "mod-source" });
            defer stack.gpa.free(mod_src);
            try stack.writeUnder(mod_src, "mod.fdt",
                \\foundry:mod dusk:content { name "Pixel dusk" version 1 license "Apache-2.0" requires [{ id demo:content }] }
                \\foundry:material demo:materials.lit { shading foundry:shading.lit base_color { r 0.1 g 0.25 b 0.8 a 1 } roughness 0.4 emissive { r 0 g 0 b 0.1 } emissive_strength 2 }
            );
            var mod_bytes: std.ArrayList(u8) = .empty;
            defer mod_bytes.deinit(stack.gpa);
            const identity = try author.compile(stack.gpa, stack.os, mod_src, .{ .dependencies = &deps }, &stack.schemas, &stack.diags, &mod_bytes);
            defer stack.gpa.free(identity.name);
            try stack.writeUnder(stack.out, "dusk.fpk", mod_bytes.items);
            var set = try app.ModSet.init(stack.gpa, stack.os, &.{.{ .dir = stack.out, .origin = .installed }}, .{ .required = &.{id("demo:content")} }, &stack.diags);
            defer set.deinit();
            const order = try set.start(if (enabled) &.{id("dusk:content")} else &.{}, &stack.diags);
            try testing.expectEqual(@as(usize, if (enabled) 2 else 1), order.order.len);
            if (enabled) {
                try testing.expect(order.order[0].id.eql(id("demo:content")));
            }
            stack.assets.clearMounts();
            stack.store.deinit(stack.gpa);
            stack.store = .init(stack.gpa, .default);
            for (order.order) |entry| {
                const bytes = if (entry.id.eql(id("demo:content"))) stack.bytes.items else mod_bytes.items;
                const handle = try stack.store.add(stack.gpa, entry.name, bytes, &stack.schemas, &stack.diags);
                try stack.assets.mount(stack.gpa, handle, stack.out);
            }
            const material = try stack.content.acquireMaterial(id("demo:materials.lit"));
            const desc = stack.materialDesc(material);
            try testing.expect(desc.shading.eql(render3d.lit_id));
            try testing.expectEqual(@as(f32, if (enabled) 0.1 else 0.7), desc.base_color[0]);
            const model = try stack.content.acquireModel(id("demo:models.lit"));
            try stack.renderer.begin(.{ .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 }, .target_size = .{ .width = target_size, .height = target_size }, .ambient = .{ 0.5, 0.5, 0.5 } });
            const light: render3d.Light = .{ .kind = .directional, .intensity = 1, .world = .identity };
            try stack.renderer.addLight(light);
            try stack.content.drawModel(.{ .model = model, .world = .identity });
            var pixels: [target_bytes]u8 = undefined;
            try stack.finish(&pixels);
            try testing.expectEqual(@as(usize, 0), stack.violations());
            if (rhi.backend != .null) {
                const expected = render3d.lighting.toneMap(render3d.lighting.shade(.{
                    .base = desc.base_color[0..3].*,
                    .metallic = desc.metallic,
                    .roughness = desc.roughness,
                    .emissive = .{ desc.emissive[0] * desc.emissive_strength, desc.emissive[1] * desc.emissive_strength, desc.emissive[2] * desc.emissive_strength },
                }, .init(0.0625, -0.0625, -2), .init(0, 0, 1), .zero, &.{light}, .{ 0.5, 0.5, 0.5 }, null));
                const pixel = pixels[(16 * target_size + 16) * 4 ..][0..4];
                for (expected, 0..) |linear, c| {
                    const encoded = if (linear <= 0.0031308) linear * 12.92 else 1.055 * std.math.pow(f32, linear, 1.0 / 2.4) - 0.055;
                    const byte: i32 = @intFromFloat(@round(std.math.clamp(encoded, 0, 1) * 255));
                    const channel = if (stack.device.capabilities().surface_format == .bgra8_unorm_srgb) 2 - c else c;
                    try testing.expect(@abs(@as(i32, pixel[channel]) - byte) <= if (rhi.backend == .vulkan) @as(i32, 3) else 2);
                }
                if (!enabled) @memcpy(&before, pixel) else try testing.expect(!std.mem.eql(u8, &before, pixel));
            }
            stack.content.releaseModel(model);
            stack.content.releaseMaterial(material);
        }
    }
}

/// Four texels, each its own colour, so a flipped or resampled texture is visible.
pub fn checkerPng(gpa: Allocator, size: u32) ![]u8 {
    const pixels = try gpa.alloc(u8, @as(usize, size) * size * 4);
    defer gpa.free(pixels);
    const colors = [4][4]u8{ .{ 230, 40, 30, 255 }, .{ 40, 200, 60, 255 }, .{ 30, 60, 220, 255 }, .{ 240, 220, 50, 255 } };
    for (0..size) |y| for (0..size) |x| {
        const quadrant = @as(usize, @intFromBool(x >= size / 2)) + 2 * @as(usize, @intFromBool(y >= size / 2));
        @memcpy(pixels[(y * size + x) * 4 ..][0..4], &colors[quadrant]);
    };
    return rgbaPng(gpa, size, size, pixels);
}

// -- the records ------------------------------------------------------------------

pub const records =
    \\foundry:texture demo:textures.linear { source "textures/mask.png" color_space "linear" }
    \\foundry:mesh demo:meshes.gone { source "meshes/gone.fmesh" }
    \\
    \\foundry:material demo:materials.red   { base_color { r 1 g 0 b 0 a 1 } }
    \\foundry:material demo:materials.crate { base_color_texture demo:textures.crate }
    \\foundry:material demo:materials.bad_mode    { alpha_mode "additive" }
    \\foundry:material demo:materials.too_bright  { base_color { r 1.5 g 0 b 0 a 1 } }
    \\foundry:material demo:materials.linear      { base_color_texture demo:textures.linear }
    \\foundry:material demo:materials.bad_shading { shading demo:shading.absent }
    \\foundry:material demo:materials.no_texture  { base_color_texture demo:textures.absent }
    \\
    \\foundry:model demo:models.pair {
    \\    slots [ { name "red" material demo:materials.red } { name "crate" material demo:materials.crate } ]
    \\    parts [ { mesh demo:meshes.quad submesh 0 slot 0 translation { x -1 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 0.5 y 0.5 z 1 } }
    \\            { mesh demo:meshes.quad submesh 0 slot 1 translation { x 1 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 0.5 y 0.5 z 1 } }
    \\            { mesh demo:meshes.gone submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } }
    \\            { mesh demo:meshes.quad submesh 3 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } } ]
    \\}
    \\foundry:model demo:models.unresolved {
    \\    slots [ { name "a" material demo:materials.absent } ]
    \\    parts [ { mesh demo:meshes.quad submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } } ]
    \\}
    \\foundry:model demo:models.no_slot {
    \\    slots [ ]
    \\    parts [ { mesh demo:meshes.quad submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } scale { x 1 y 1 z 1 } } ]
    \\}
    \\foundry:model demo:models.bad_rotation {
    \\    slots [ { name "a" material demo:materials.red } ]
    \\    parts [ { mesh demo:meshes.quad submesh 0 slot 0 translation { x 0 y 0 z 0 } rotation { x 1 y 1 z 1 w 1 } scale { x 1 y 1 z 1 } } ]
    \\}
    \\
;

/// The package above, with its files: a quad, two PNGs and a mesh the install lacks.
pub fn recordStack() !*Stack {
    const stack = try Stack.init(1);
    errdefer stack.deinit();
    try installRecords(stack);
    try stack.build();
    return stack;
}

/// `recordStack`'s files, for a package with more in it.
pub fn installRecords(stack: *Stack) !void {
    const quad = try quadFile(stack.gpa);
    defer stack.gpa.free(quad);
    try stack.install("meshes/quad.fmesh", quad);
    // The compiler sees it; the install does not, so it fails to load at run time.
    try stack.write("meshes/gone.fmesh", quad);
    const png = try checkerPng(stack.gpa, 8);
    defer stack.gpa.free(png);
    try stack.install("textures/crate.png", png);
    try stack.install("textures/mask.png", png);
    try stack.write("content.fdt", records);
}

test "a model resolves by content ID, drops what does not load, and draws its parts in order" {
    const stack = try recordStack();
    defer stack.deinit();

    const pair = try stack.content.acquireModel(id("demo:models.pair"));
    // The same ID is the same model, with one more reference.
    try testing.expect(pair.eql(try stack.content.acquireModel(id("demo:models.pair"))));
    stack.content.releaseModel(pair);

    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity });
    try stack.finish(null);
    // Four parts: the missing mesh is dropped, and the out-of-range submesh is skipped.
    try testing.expectEqual(@as(u32, 2), stack.renderer.frameStats().draws);
    try testing.expectEqual(@as(usize, 0), stack.violations());

    // Each distinct mesh once (the quad; the gone mesh never loaded), and one texture.
    try testing.expectEqual(@as(usize, 1), stack.content.models.getConst(pair).?.meshes.len);
    try testing.expectEqual(@as(u32, 2), stack.content.materials.count());

    // Draws are record order: the red slot's part, then the crate's.
    const red = try stack.content.acquireMaterial(id("demo:materials.red"));
    defer stack.content.releaseMaterial(red);
    try testing.expect(stack.renderer.draws.items[0].material.eql(red));
    try testing.expectEqual(@as(f32, -1), stack.renderer.draws.items[0].world.cols[3][0]);
    try testing.expectEqual(@as(f32, 0.5), stack.renderer.draws.items[0].world.cols[0][0]);

    stack.content.releaseModel(pair);
    try testing.expectEqual(@as(u32, 0), stack.content.models.count());
    // The red material survives through `acquireMaterial`; the crate's went with the model.
    try testing.expectEqual(@as(u32, 1), stack.content.materials.count());
}

const lit_records =
    \\foundry:texture demo:textures.base { source "textures/lit.png" color_space "srgb" }
    \\foundry:texture demo:textures.data { source "textures/lit.png" color_space "linear" }
    \\foundry:material demo:materials.lit {
    \\ shading foundry:shading.lit
    \\ base_color { r 0.2 g 0.3 b 0.4 a 1 }
    \\ base_color_texture demo:textures.base
    \\ metallic 0.6 roughness 0.7 metallic_roughness_texture demo:textures.data
    \\ normal_texture demo:textures.data normal_scale -0.5
    \\ occlusion_texture demo:textures.data occlusion_strength 0.8
    \\ emissive { r 0.1 g 0.2 b 0.3 } emissive_texture demo:textures.base emissive_strength 12
    \\ casts_shadow false
    \\}
    \\foundry:material demo:materials.unread { metallic 0.7 normal_texture demo:textures.absent emissive_strength 2 }
    \\foundry:material demo:materials.bad_mr { shading foundry:shading.lit metallic_roughness_texture demo:textures.base }
    \\foundry:material demo:materials.bad_normal { shading foundry:shading.lit normal_texture demo:textures.base }
    \\foundry:material demo:materials.bad_ao { shading foundry:shading.lit occlusion_texture demo:textures.base }
    \\foundry:material demo:materials.bad_emission { shading foundry:shading.lit emissive_texture demo:textures.data }
    \\foundry:material demo:materials.bad_value { shading foundry:shading.lit metallic 2 }
;

test "version 2 lit content resolves five slots with aliases and follows every texture reload" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    const png = try checkerPng(stack.gpa, 8);
    defer stack.gpa.free(png);
    try stack.install("textures/lit.png", png);
    try stack.write("lit.fdt", lit_records);
    try stack.build();
    const material = try stack.content.acquireMaterial(id("demo:materials.lit"));
    const before = stack.materialDesc(material);
    try testing.expect(before.shading.eql(render3d.lit_id));
    try testing.expectEqual(@as(f32, 0.6), before.metallic);
    try testing.expectEqual(@as(f32, 0.7), before.roughness);
    try testing.expectEqual(@as(f32, -0.5), before.normal_scale);
    try testing.expectEqual(@as(f32, 0.8), before.occlusion_strength);
    try testing.expectEqual([3]f32{ 0.1, 0.2, 0.3 }, before.emissive);
    try testing.expectEqual(@as(f32, 12), before.emissive_strength);
    try testing.expect(!before.casts_shadow);
    try testing.expect(!before.base_color_texture.isNone());
    try testing.expect(before.base_color_texture.eql(before.emissive_texture));
    try testing.expect(before.metallic_roughness_texture.eql(before.normal_texture));
    try testing.expect(before.normal_texture.eql(before.occlusion_texture));
    try testing.expectEqual(@as(u32, 2), stack.assets.count());
    // Move both texture payloads and re-read the records. Each slot holds its own
    // reference, even aliases; no old handle remains bound.
    try stack.reload();
    const after = stack.materialDesc(material);
    try testing.expect(!after.base_color_texture.eql(before.base_color_texture));
    try testing.expect(!after.normal_texture.eql(before.normal_texture));
    try testing.expect(after.emissive_texture.eql(after.base_color_texture));
    try testing.expect(after.metallic_roughness_texture.eql(after.occlusion_texture));
    stack.content.releaseMaterial(material);
    try testing.expectEqual(@as(u32, 2), stack.assets.evictUnused(stack.gpa));
    try testing.expectEqual(@as(u32, 0), stack.assets.count());
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "lit content refuses wrong slot spaces and ranges; unlit ignores unresolved lit references once" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    const png = try checkerPng(stack.gpa, 8);
    defer stack.gpa.free(png);
    try stack.install("textures/lit.png", png);
    try stack.write("lit.fdt", lit_records);
    try stack.build();
    const unread = try stack.content.acquireMaterial(id("demo:materials.unread"));
    try testing.expect(stack.materialDesc(unread).shading.eql(render3d.unlit_id));
    try testing.expectEqual(@as(f32, 0.7), stack.materialDesc(unread).metallic);
    try testing.expect(stack.materialDesc(unread).normal_texture.isNone());
    var entries = stack.content.materials.iterator();
    const entry = entries.next().?;
    try testing.expect(entry.value.reported_ignored);
    try stack.content.contentChanged();
    try testing.expect(entry.value.reported_ignored);
    try testing.expectEqual(@as(u32, 0), stack.assets.count());
    for ([_][]const u8{ "bad_mr", "bad_normal", "bad_ao", "bad_emission", "bad_value" }) |name| {
        const text = try std.fmt.allocPrint(stack.gpa, "demo:materials.{s}", .{name});
        defer stack.gpa.free(text);
        const material = try stack.content.acquireMaterial(id(text));
        try testing.expectEqual(render3d.content.placeholder.base_color, stack.materialDesc(material).base_color);
    }
    try testing.expectEqual(@as(u32, 2), stack.assets.evictUnused(stack.gpa));
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "a model record that cannot be resolved is refused, and holds nothing afterwards" {
    const stack = try recordStack();
    defer stack.deinit();

    try testing.expectError(error.ModelNotFound, stack.content.acquireModel(id("demo:models.absent")));
    try testing.expectError(error.NotAModel, stack.content.acquireModel(id("demo:materials.red")));
    try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:models.no_slot")));
    try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:models.bad_rotation")));
    try testing.expectError(error.MaterialNotFound, stack.content.acquireMaterial(id("demo:materials.absent")));
    try testing.expectError(error.NotAMaterial, stack.content.acquireMaterial(id("demo:models.pair")));
    try testing.expectEqual(@as(u32, 0), stack.content.models.count());
    try testing.expectEqual(@as(u32, 0), stack.content.materials.count());
    try testing.expectEqual(@as(u32, 0), stack.assets.count());
}

test "a material that fails to resolve is the magenta placeholder, and never a crash" {
    const stack = try recordStack();
    defer stack.deinit();

    const good = try stack.content.acquireMaterial(id("demo:materials.crate"));
    try testing.expect(!stack.materialDesc(good).base_color_texture.isNone());
    for ([_][]const u8{
        "demo:materials.bad_mode",
        "demo:materials.too_bright",
        "demo:materials.linear",
        "demo:materials.bad_shading",
        "demo:materials.no_texture",
    }) |name| {
        const handle = try stack.content.acquireMaterial(id(name));
        const desc = stack.materialDesc(handle);
        try testing.expectEqual(render3d.content.placeholder.base_color, desc.base_color);
        try testing.expect(desc.base_color_texture.isNone());
    }
    // A placeholder holds no texture: the linear one it tried is released, and evictable.
    try testing.expectEqual(@as(u32, 1), stack.assets.evictUnused(stack.gpa));
    try testing.expectEqual(@as(u32, 1), stack.assets.count());

    // A slot naming a record that does not exist resolves, and draws, as the placeholder.
    const unresolved = try stack.content.acquireModel(id("demo:models.unresolved"));
    try stack.begin();
    try stack.content.drawModel(.{ .model = unresolved, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draws);
    try testing.expectEqual(render3d.content.placeholder.base_color, stack.materialDesc(stack.renderer.draws.items[0].material).base_color);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "slot overrides replace one slot for one draw, and a refused draw records nothing" {
    const stack = try recordStack();
    defer stack.deinit();
    const pair = try stack.content.acquireModel(id("demo:models.pair"));
    const crate = try stack.content.acquireMaterial(id("demo:materials.crate"));
    const code_built = try stack.renderer.createMaterial(.{ .base_color = .{ 0, 1, 0, 1 } }, "override");
    defer stack.renderer.destroyMaterial(code_built);

    try stack.begin();
    try testing.expectError(error.InvalidOverride, stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{.{ .slot = 2, .material = crate }} }));
    try testing.expectError(error.InvalidOverride, stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{
        .{ .slot = 0, .material = crate },
        .{ .slot = 0, .material = code_built },
    } }));
    try testing.expectError(error.InvalidMaterial, stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{.{ .slot = 0, .material = .none }} }));
    var bad = Mat4.identity;
    bad.cols[3][1] = std.math.inf(f32);
    try testing.expectError(error.InvalidTransform, stack.content.drawModel(.{ .model = pair, .world = bad }));
    try testing.expectError(error.InvalidModel, stack.content.drawModel(.{ .model = .none, .world = .identity }));
    try testing.expectEqual(@as(usize, 0), stack.renderer.draws.items.len);

    // Content's own material and a code-built one are both valid overrides.
    try stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{
        .{ .slot = 0, .material = crate },
        .{ .slot = 1, .material = code_built },
    } });
    try stack.content.drawModel(.{ .model = pair, .world = Mat4.translation(.init(0, 0, -1)) });
    try testing.expect(stack.renderer.draws.items[0].material.eql(crate));
    try testing.expect(stack.renderer.draws.items[1].material.eql(code_built));
    try testing.expect(!stack.renderer.draws.items[2].material.eql(crate));
    try testing.expect(stack.renderer.draws.items[3].material.eql(crate));
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 4), stack.renderer.frameStats().draws);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "a reloaded texture, record or model is followed, and handles stay valid" {
    const stack = try recordStack();
    defer stack.deinit();
    const pair = try stack.content.acquireModel(id("demo:models.pair"));
    const red = try stack.content.acquireMaterial(id("demo:materials.red"));
    const crate = try stack.content.acquireMaterial(id("demo:materials.crate"));
    const before = stack.materialDesc(crate).base_color_texture;

    // A PNG edited on disk: the registry swaps the payload and destroys the old texture.
    // The draw must rebind first, or the null backend reports binding a destroyed resource.
    const smaller = try checkerPng(stack.gpa, 4);
    defer stack.gpa.free(smaller);
    try stack.writeUnder(stack.out, "textures/crate.png", smaller);
    // Since M27 a texture's loader is split, so the change reloads in the background and a
    // pump swaps it in; with no executor handed over, the first pump does both.
    _ = stack.assets.reloadChanged(stack.gpa);
    try testing.expectEqual(@as(u32, 1), stack.assets.pump(stack.gpa, .{}).reloaded);
    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(usize, 0), stack.violations());
    try testing.expect(!stack.materialDesc(crate).base_color_texture.eql(before));
    try testing.expect(stack.renderer.isMaterial(crate));

    // A colour and a part edited in the text: a package reload, which no file stamp shows.
    const edited = try std.mem.replaceOwned(u8, stack.gpa, records, "r 1 g 0 b 0 a 1 } }\n", "r 1 g 1 b 0 a 1 } }\n");
    defer stack.gpa.free(edited);
    const dropped = try std.mem.replaceOwned(u8, stack.gpa, edited, "            { mesh demo:meshes.quad submesh 3", "            { mesh demo:meshes.quad submesh 0");
    defer stack.gpa.free(dropped);
    try stack.write("content.fdt", dropped);
    try stack.reload();
    try testing.expectEqual([4]f32{ 1, 1, 0, 1 }, stack.materialDesc(red).base_color);
    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 3), stack.renderer.frameStats().draws);

    // A model whose record is gone keeps drawing what it had.
    const without_pair = try std.mem.replaceOwned(u8, stack.gpa, dropped, "foundry:model demo:models.pair", "foundry:model demo:models.renamed");
    defer stack.gpa.free(without_pair);
    try stack.write("content.fdt", without_pair);
    try stack.reload();
    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 3), stack.renderer.frameStats().draws);
    try testing.expectEqual(@as(usize, 0), stack.violations());

    // And a material whose record is gone becomes the placeholder behind the same handle.
    const without_red = try std.mem.replaceOwned(u8, stack.gpa, without_pair, "foundry:material demo:materials.red", "foundry:material demo:materials.renamed");
    defer stack.gpa.free(without_red);
    try stack.write("content.fdt", without_red);
    try stack.reload();
    try testing.expect(stack.renderer.isMaterial(red));
    try testing.expectEqual(render3d.content.placeholder.base_color, stack.materialDesc(red).base_color);
    stack.content.releaseMaterial(red);
    stack.content.releaseMaterial(crate);
}

// -- M28 Step 5: runtime materials beside records (`runtime-geometry.md` §7) --------

/// The compiled texture `Content` holds for a material's slot: what its references count.
fn boundTexture(stack: *Stack, material: render3d.MaterialHandle, slot: usize) asset.AssetHandle {
    var it = stack.content.materials.iterator();
    while (it.next()) |entry| if (entry.value.handle.eql(material)) return entry.value.textures[slot];
    unreachable;
}

test "a runtime material binds a compiled texture by ID, overrides a slot, and keeps its handle across reloads" {
    const stack = try recordStack();
    defer stack.deinit();
    const pair = try stack.content.acquireModel(id("demo:models.pair"));
    defer stack.content.releaseModel(pair);
    const runtime = try stack.content.createMaterial(.{ .base_color = .{ 0, 1, 0, 1 }, .base_color_texture = .{ .content = id("demo:textures.crate") } });
    // One reference for the model's crate material, and one for this.
    try testing.expectEqual(@as(?u32, 2), stack.assets.refCount(boundTexture(stack, runtime, 0)));
    const before = stack.materialDesc(runtime).base_color_texture;
    try testing.expect(!before.isNone());

    // Beside compiled content: it recolours the model's second slot for one draw, and a draw
    // with nothing changed rebuilds nothing.
    const group = stack.renderer.materials.getConst(runtime).?.group;
    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{.{ .slot = 1, .material = runtime }} });
    try testing.expect(stack.renderer.draws.items[1].material.eql(runtime));
    try stack.finish(null);
    try testing.expect(stack.renderer.materials.getConst(runtime).?.group.eql(group));

    // The PNG edited on disk: the registry swaps the texture, and the next draw rebinds the
    // runtime material first, or the null backend reports binding a destroyed texture.
    const smaller = try checkerPng(stack.gpa, 4);
    defer stack.gpa.free(smaller);
    try stack.writeUnder(stack.out, "textures/crate.png", smaller);
    _ = stack.assets.reloadChanged(stack.gpa);
    try testing.expectEqual(@as(u32, 1), stack.assets.pump(stack.gpa, .{}).reloaded);
    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{.{ .slot = 1, .material = runtime }} });
    try stack.finish(null);
    try testing.expectEqual(@as(usize, 0), stack.violations());
    const reloaded = stack.materialDesc(runtime).base_color_texture;
    try testing.expect(!reloaded.eql(before));
    try testing.expect(stack.renderer.isMaterial(runtime));

    // A package reload re-reads every material; this one keeps its handle, its values and
    // its texture, and holds it exactly once.
    try stack.reload();
    try testing.expect(stack.renderer.isMaterial(runtime));
    try testing.expectEqual([4]f32{ 0, 1, 0, 1 }, stack.materialDesc(runtime).base_color);
    try testing.expect(!stack.materialDesc(runtime).base_color_texture.isNone());
    try testing.expectEqual(@as(?u32, 2), stack.assets.refCount(boundTexture(stack, runtime, 0)));

    // A texture record gone in a reload: the placeholder behind the same handle.
    const without = try std.mem.replaceOwned(u8, stack.gpa, records, "foundry:material demo:materials.crate { base_color_texture demo:textures.crate }\n", "");
    defer stack.gpa.free(without);
    try stack.write("content.fdt", without);
    // The PNG leaves the source tree, so the compiler no longer makes its texture record.
    try stack.os.deleteFileConfined(stack.src, "textures/crate.png");
    try stack.reload();
    try testing.expect(stack.renderer.isMaterial(runtime));
    try testing.expectEqual(render3d.content.placeholder.base_color, stack.materialDesc(runtime).base_color);

    const entries = stack.content.materials.count();
    stack.content.releaseMaterial(runtime);
    try testing.expectEqual(entries - 1, stack.content.materials.count());
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "a runtime material binding a destroyed runtime texture still draws until it is released" {
    const stack = try recordStack();
    defer stack.deinit();
    const pair = try stack.content.acquireModel(id("demo:models.pair"));
    defer stack.content.releaseModel(pair);
    var green = [_]u8{ 0, 255, 0, 255 } ** 4;
    const texture = try stack.renderer.createTexture(.{ .width = 2, .height = 2, .pixels = &green }, .{});
    const runtime = try stack.content.createMaterial(.{ .base_color_texture = .{ .runtime = texture } });
    stack.renderer.destroyTexture(texture);
    // A package reload names nothing this material binds, so it is not rebuilt off its texture.
    try stack.reload();
    try stack.begin();
    try stack.content.drawModel(.{ .model = pair, .world = .identity, .overrides = &.{.{ .slot = 0, .material = runtime }} });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 2), stack.renderer.frameStats().draws);
    try testing.expect(stack.materialDesc(runtime).base_color_texture.eql(texture));
    try testing.expectEqual(@as(usize, 0), stack.violations());
    // Counted after the draw, which resolves the model's own textures after the reload.
    const live = if (rhi.backend == .null) stack.device.textures.count() else 0;

    // Released, its last binding goes, and the texture with it.
    stack.content.releaseMaterial(runtime);
    if (rhi.backend == .null) try testing.expectEqual(live - 1, stack.device.textures.count());
}

test "a runtime material is refused before anything is held" {
    const stack = try recordStack();
    defer stack.deinit();
    // The record's crate material holds the crate texture once; a refusal must leave it so.
    const crate = try stack.content.acquireMaterial(id("demo:materials.crate"));
    defer stack.content.releaseMaterial(crate);
    const crate_texture = boundTexture(stack, crate, 0);
    const materials = stack.content.materials.count();
    const renderer_materials = stack.renderer.materials.count();
    try testing.expectError(error.TextureNotFound, stack.content.createMaterial(.{ .base_color_texture = .{ .content = id("demo:textures.absent") } }));
    try testing.expectError(error.TextureNotFound, stack.content.createMaterial(.{ .base_color_texture = .{ .content = id("demo:materials.red") } }));
    // A compiled sRGB texture in a slot that reads linear data: acquired, refused, released.
    try testing.expectError(error.WrongColorSpace, stack.content.createMaterial(.{ .shading = render3d.lit_id, .metallic_roughness_texture = .{ .content = id("demo:textures.crate") } }));
    try testing.expectEqual(@as(?u32, 1), stack.assets.refCount(crate_texture));
    try testing.expectError(error.InvalidMaterialValue, stack.content.createMaterial(.{ .base_color = .{ 1.5, 0, 0, 1 }, .base_color_texture = .{ .content = id("demo:textures.crate") } }));
    try testing.expectEqual(@as(?u32, 1), stack.assets.refCount(crate_texture));
    var pixels = [_]u8{255} ** 4;
    const gone = try stack.renderer.createTexture(.{ .width = 1, .height = 1, .pixels = &pixels }, .{});
    stack.renderer.destroyTexture(gone);
    try testing.expectError(error.InvalidTexture, stack.content.createMaterial(.{ .base_color_texture = .{ .runtime = gone } }));
    try testing.expectError(error.UnknownShadingModel, stack.content.createMaterial(.{ .shading = id("demo:shading.absent") }));
    try testing.expectEqual(materials, stack.content.materials.count());
    try testing.expectEqual(renderer_materials, stack.renderer.materials.count());
    // No ID finds a runtime material, so a record's never resolves to one.
    const runtime = try stack.content.createMaterial(.{});
    const red = try stack.content.acquireMaterial(id("demo:materials.red"));
    try testing.expect(!red.eql(runtime));
    stack.content.releaseMaterial(red);
    stack.content.releaseMaterial(runtime);
}

// -- §11 item 4: nothing downstream knows it was glTF ------------------------------

const gltf_json =
    \\{"asset":{"version":"2.0"},
    \\ "buffers":[{"uri":"quad.bin","byteLength":92}],
    \\ "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":32},{"buffer":0,"byteOffset":80,"byteLength":12}],
    \\ "accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-1,-1,-2],"max":[1,1,-2]},
    \\              {"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},
    \\              {"bufferView":2,"componentType":5123,"count":6,"type":"SCALAR"}],
    \\ "images":[{"uri":"quad.png","mimeType":"image/png"}],
    \\ "textures":[{"source":0}],
    \\ "materials":[{"name":"Paper","extensions":{"KHR_materials_unlit":{}},"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],
    \\ "meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"indices":2,"material":0}]}],
    \\ "nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}],"scene":0}
;

fn quadBin() [92]u8 {
    var bytes: [92]u8 = undefined;
    @memcpy(bytes[0..48], std.mem.sliceAsBytes(&quad_positions));
    @memcpy(bytes[48..80], std.mem.sliceAsBytes(&quad_uvs));
    @memcpy(bytes[80..92], std.mem.sliceAsBytes(&quad_indices));
    return bytes;
}

fn readOut(stack: *Stack, rel: []const u8) ![]u8 {
    const path = try platform.os.joinPath(stack.gpa, &.{ stack.out, rel });
    defer stack.gpa.free(path);
    return stack.os.readFile(stack.gpa, path, 1 << 20);
}

test "an imported textured quad is the code-built quad, in bytes, in records and in pixels" {
    for ([_]u32{ 1, 4 }) |samples| {
        const stack = try Stack.init(samples);
        defer stack.deinit();
        const bin = quadBin();
        try stack.write("models/quad.bin", &bin);
        try stack.write("models/quad.gltf", gltf_json);
        const png = try checkerPng(stack.gpa, 8);
        defer stack.gpa.free(png);
        try stack.install("models/quad.png", png);
        try stack.build();

        // The generated mesh is the one code writes, byte for byte.
        const imported_mesh = try readOut(stack, "models/quad/mesh0.fmesh");
        defer stack.gpa.free(imported_mesh);
        const code_mesh = try quadFile(stack.gpa);
        defer stack.gpa.free(code_mesh);
        try testing.expectEqualSlices(u8, code_mesh, imported_mesh);

        // The generated records hold the values code passes below.
        const texture = stack.store.lookup(id("demo:models.quad.texture0")).?;
        try testing.expectEqualStrings("linear", asset.schemas.stringField(texture, asset.schemas.texture, asset.schemas.filter_field).?);
        try testing.expectEqualStrings("repeat", asset.schemas.stringField(texture, asset.schemas.texture, asset.schemas.wrap_field).?);
        try testing.expectEqualStrings("srgb", asset.schemas.stringField(texture, asset.schemas.texture, asset.schemas.color_space_field).?);
        try testing.expect(asset.schemas.boolField(texture, asset.schemas.texture, asset.schemas.mipmaps_field).?);
        const material = try stack.content.acquireMaterial(id("demo:models.quad.material0"));
        defer stack.content.releaseMaterial(material);
        const desc = stack.materialDesc(material);
        try testing.expectEqual([4]f32{ 1, 1, 1, 1 }, desc.base_color);
        try testing.expectEqual(render3d.AlphaMode.@"opaque", desc.alpha_mode);
        try testing.expect(desc.shading.eql(render3d.unlit_id) and !desc.double_sided);

        const model = try stack.content.acquireModel(id("demo:models.quad"));
        const entry = stack.content.models.getConst(model).?;
        try testing.expectEqual(@as(usize, 1), entry.parts.len);
        try testing.expect(entry.parts[0].local.approxEql(.identity, 0));

        // The same quad from code: its own mesh, texture and material.
        var image = try asset.png.decode(stack.gpa, png, .{});
        defer image.deinit(stack.gpa);
        const code_texture = try stack.renderer.createTexture(image, .{ .filter = .linear, .wrap = .repeat, .color_space = .srgb, .mipmaps = true });
        const code_material = try stack.renderer.createMaterial(.{ .base_color_texture = code_texture }, "code quad");
        defer stack.renderer.destroyMaterial(code_material);
        var code_view = try asset.mesh_file.read(code_mesh, .default);
        const code_quad = try stack.renderer.createMesh(code_view.mesh(), "code quad");

        var imported_pixels: [target_bytes]u8 = undefined;
        try stack.begin();
        try stack.content.drawModel(.{ .model = model, .world = .identity });
        try stack.finish(&imported_pixels);
        var code_pixels: [target_bytes]u8 = undefined;
        try stack.begin();
        try stack.renderer.drawMesh(.{ .mesh = code_quad, .material = code_material, .world = .identity });
        try stack.finish(&code_pixels);
        try testing.expectEqual(@as(usize, 0), stack.violations());

        if (rhi.backend != .null) {
            try testing.expectEqualSlices(u8, &code_pixels, &imported_pixels);
            // And it drew something: the centre is not the clear colour.
            const centre = (16 * target_size + 16) * 4;
            try testing.expect(!std.mem.eql(u8, imported_pixels[centre..][0..4], imported_pixels[0..4]));
        }
    }
}

// -- M27 Step 5: the same bytes through a request as through acquire -----------------------

/// A gradient that is different in every texel, so a level copied wrong cannot hide.
fn gradientPng(gpa: Allocator, width: u32, height: u32) ![]u8 {
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    defer gpa.free(pixels);
    for (0..height) |y| for (0..width) |x| {
        const at = (y * width + x) * 4;
        pixels[at..][0..4].* = .{ @intCast(x * 255 / (width - 1)), @intCast(y * 255 / (height - 1)), @intCast((x * 7 + y * 13) % 256), 255 };
    };
    return rgbaPng(gpa, width, height, pixels);
}

/// Every level of `texture`, read back from the device into one buffer, largest first.
fn readTexture(stack: *Stack, texture: render3d.TextureHandle, width: u32, height: u32, levels: u32) ![]u8 {
    const gpu = stack.renderer.textures.get(texture).?.gpu;
    var total: u64 = 0;
    for (0..levels) |i| {
        const size = asset.mips.levelSize(width, height, @intCast(i));
        total += @as(u64, size.width) * size.height * 4;
    }
    const buffer = try stack.device.createBuffer(.{ .label = "texture readback", .size = total, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer stack.device.destroyBuffer(buffer);
    var cmd = try stack.device.beginCommandBuffer();
    try cmd.textureBarrier(&.{.{ .texture = gpu, .from = .shader_read, .to = .copy_src }});
    var offset: u64 = 0;
    for (0..levels) |i| {
        const size = asset.mips.levelSize(width, height, @intCast(i));
        try cmd.copyTextureToBuffer(.{ .src = gpu, .src_mip_level = @intCast(i), .size = .{ .width = size.width, .height = size.height }, .dst = buffer, .dst_offset = offset });
        offset += @as(u64, size.width) * size.height * 4;
    }
    try cmd.textureBarrier(&.{.{ .texture = gpu, .from = .copy_src, .to = .shader_read }});
    try cmd.submit();
    stack.device.waitIdle();
    const mapped = try stack.device.mapBuffer(buffer);
    defer stack.device.unmapBuffer(buffer);
    return stack.gpa.dupe(u8, mapped[0..@intCast(total)]);
}

/// Loads `which` through `loader` synchronously or by request on `pool`, and hands it back
/// with the loader's entries unloaded afterwards by the caller.
fn loadThrough(stack: *Stack, which: ContentId, loader: asset.Loader, pool: *platform.Background, background: bool) !asset.AssetHandle {
    if (!background) return stack.assets.acquireWith(stack.gpa, which, loader);
    stack.assets.useTasks(pool.tasks());
    defer stack.assets.useTasks(core.tasks.immediate);
    const handle = try stack.assets.requestWith(stack.gpa, which, loader);
    // Until nothing is in flight: a texture is ready at its finish, and its chain is freed
    // on the pool after.
    while (stack.assets.busy()) {
        _ = stack.assets.pump(stack.gpa, .{});
        pool.tasks().wait();
    }
    try testing.expectEqual(asset.State.ready, stack.assets.state(handle).?);
    return handle;
}

test "a texture's levels and a mesh are the same through a request on the pool as through acquire, read back from the device" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    const pool = try stack.os.startBackground(stack.gpa, .{ .count = 2 });
    defer pool.deinit();
    const png = try gradientPng(stack.gpa, 40, 24);
    defer stack.gpa.free(png);
    try stack.install("textures/gradient.png", png);
    const quad = try quadFile(stack.gpa);
    defer stack.gpa.free(quad);
    try stack.install("meshes/quad.fmesh", quad);
    try stack.write("content.fdt",
        \\foundry:texture demo:textures.mipped { source "textures/gradient.png" mipmaps true }
        \\foundry:texture demo:textures.flat { source "textures/gradient.png" color_space "linear" }
        \\foundry:texture demo:textures.data { source "textures/gradient.png" color_space "linear" mipmaps true }
        \\foundry:mesh demo:meshes.quad { source "meshes/quad.fmesh" }
    );
    try stack.build();

    const textures = render3d.textureLoader(&stack.renderer);
    const Case = struct { name: []const u8, levels: u32, space: asset.ColorSpace, hash: u64 };
    // Pinned (M27 Step 5): the bytes the CPU makes of the image, every level, which a device
    // that keeps texture contents must read back exactly, whichever path uploaded them.
    const cases = [_]Case{
        .{ .name = "demo:textures.mipped", .levels = 6, .space = .srgb, .hash = 0x64b56f963c423089 },
        .{ .name = "demo:textures.flat", .levels = 1, .space = .linear, .hash = 0xd73f519507e3037d },
        // Averaged as numbers, not as colours: a chain made in the wrong space differs here.
        .{ .name = "demo:textures.data", .levels = 6, .space = .linear, .hash = 0xdfc24b10be58e500 },
    };
    for (cases) |case| {
        var got: [2][]u8 = undefined;
        for ([_]bool{ false, true }, &got) |background, *bytes| {
            const handle = try loadThrough(stack, id(case.name), textures, pool, background);
            const texture = render3d.textureOf(&stack.assets, handle, &stack.renderer).?;
            try testing.expectEqual(case.levels > 1, stack.renderer.textures.get(texture).?.mipmaps);
            bytes.* = try readTexture(stack, texture, 40, 24, case.levels);
            stack.assets.release(handle);
            _ = stack.assets.unloadWith(stack.gpa, textures);
        }
        defer for (got) |bytes| stack.gpa.free(bytes);
        try testing.expectEqualSlices(u8, got[0], got[1]);
        var image = try asset.png.decode(stack.gpa, png, .{});
        defer image.deinit(stack.gpa);
        var chain = try asset.mips.generate(stack.gpa, image, case.space);
        defer chain.deinit(stack.gpa);
        const cpu = if (case.levels > 1) chain.bytes else image.pixels;
        try testing.expectEqual(case.hash, std.hash.Fnv1a_64.hash(cpu));
        // The null backend keeps no texel memory, and reads back zeros; Metal and Vulkan
        // read back what was uploaded.
        if (rhi.backend != .null) try testing.expectEqualSlices(u8, cpu, got[0]);
    }

    // A mesh: the same buffers' layout, bounds and submesh boxes either way.
    const meshes = render3d.meshLoader(&stack.renderer);
    var states: [2]struct { bounds: asset.MeshAabb, submeshes: usize, mask: u8, box: asset.MeshAabb } = undefined;
    for ([_]bool{ false, true }, &states) |background, *state| {
        const handle = try loadThrough(stack, id("demo:meshes.quad"), meshes, pool, background);
        const mesh = stack.renderer.meshes.get(render3d.meshOf(&stack.assets, handle, &stack.renderer).?).?;
        state.* = .{ .bounds = mesh.bounds, .submeshes = mesh.submeshes.len, .mask = mesh.stream_mask, .box = mesh.submesh_bounds[0] };
        stack.assets.release(handle);
        _ = stack.assets.unloadWith(stack.gpa, meshes);
    }
    try testing.expectEqualDeep(states[0], states[1]);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

// -- requested models (M27 Step 6) --------------------------------------------------

/// How a request's background work is completed in a test.
const Order = enum { immediate, reversed, pool };

/// Runs every request to its end under `order`, one pump at a time, as frames would.
fn settleUnder(stack: *Stack, order: Order, manual: *core.tasks.Manual, pool: *platform.Background) void {
    while (stack.assets.busy()) {
        switch (order) {
            .immediate => {},
            // Newest first: the most adversarial order that needs no threads.
            .reversed => while (manual.pending() > 0) manual.runLast(),
            .pool => pool.tasks().wait(),
        }
        _ = stack.assets.pump(stack.gpa, .{});
    }
}

fn tasksFor(order: Order, manual: *core.tasks.Manual, pool: *platform.Background) core.Tasks {
    return switch (order) {
        .immediate => core.tasks.immediate,
        .reversed => manual.tasks(),
        .pool => pool.tasks(),
    };
}

/// What one part's draw submitted, with the handles that differ between two loads of the
/// same asset left out.
const Drawn = struct { submesh: u32, world: Mat4, desc: render3d.MaterialDesc, textured: bool };

fn drawn(stack: *Stack, out: []Drawn) []Drawn {
    for (stack.renderer.draws.items, out[0..stack.renderer.draws.items.len]) |item, *d| {
        var desc = stack.materialDesc(item.material);
        const textured = !desc.base_color_texture.isNone();
        desc.base_color_texture = .none;
        d.* = .{ .submesh = item.submesh, .world = item.world, .desc = desc, .textured = textured };
    }
    return out[0..stack.renderer.draws.items.len];
}

test "a requested model draws nothing until every part is here, then exactly what an acquired one draws, in any completion order" {
    const stack = try recordStack();
    defer stack.deinit();
    const pool = try stack.os.startBackground(stack.gpa, .{ .count = 2 });
    defer pool.deinit();
    var manual = try core.tasks.Manual.init(stack.gpa, 16);
    defer manual.deinit();

    // The synchronous answer, then everything it loaded handed back, so each request below
    // loads afresh.
    var expected_buf: [4]Drawn = undefined;
    const acquired = try stack.content.acquireModel(id("demo:models.pair"));
    try testing.expectEqual(render3d.ModelState.ready, (try stack.content.modelState(acquired)).?);
    try stack.begin();
    try stack.content.drawModel(.{ .model = acquired, .world = .identity });
    try stack.finish(null);
    const expected = drawn(stack, &expected_buf);
    try testing.expectEqual(@as(usize, 2), expected.len);
    stack.content.releaseModel(acquired);
    _ = stack.assets.unloadWith(stack.gpa, render3d.meshLoader(&stack.renderer));
    _ = stack.assets.unloadWith(stack.gpa, render3d.textureLoader(&stack.renderer));

    for ([_]Order{ .immediate, .reversed, .pool }) |order| {
        stack.assets.useTasks(tasksFor(order, &manual, pool));
        defer stack.assets.useTasks(core.tasks.immediate);

        const model = try stack.content.requestModel(id("demo:models.pair"));
        try testing.expectEqual(render3d.ModelState.pending, (try stack.content.modelState(model)).?);
        try testing.expect(!try stack.content.modelReady(model));
        // A pending model is not an error to draw: it submits nothing and is counted.
        try stack.begin();
        try stack.content.drawModel(.{ .model = model, .world = .identity });
        try stack.finish(null);
        try testing.expectEqual(@as(u32, 0), stack.renderer.frameStats().draws);
        try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().pending_models);
        // The same ID is the same model, pending or not.
        const again = try stack.content.requestModel(id("demo:models.pair"));
        try testing.expect(again.eql(model));
        stack.content.releaseModel(again);

        settleUnder(stack, order, &manual, pool);
        try testing.expect(try stack.content.modelReady(model));
        try stack.begin();
        try stack.content.drawModel(.{ .model = model, .world = .identity });
        try stack.finish(null);
        try testing.expectEqual(@as(u32, 0), stack.renderer.frameStats().pending_models);
        var got_buf: [4]Drawn = undefined;
        try testing.expectEqualDeep(expected, drawn(stack, &got_buf));
        try testing.expectEqual(@as(usize, 0), stack.violations());
        // The mesh whose file is not installed failed, and the join still completed: its
        // parts were dropped, as `acquireModel` drops them.
        try testing.expectEqual(@as(usize, 1), stack.content.models.getConst(model).?.meshes.len);
        // And what failed is not held: a failed part is released, as one never acquired.
        var listing = stack.assets.assets();
        while (listing.next()) |info| if (info.state == .failed) try testing.expectEqual(@as(u32, 0), info.refs);

        stack.content.releaseModel(model);
        try testing.expectEqual(@as(u32, 0), stack.content.models.count());
        try testing.expectEqual(@as(u32, 0), stack.content.materials.count());
        _ = stack.assets.unloadWith(stack.gpa, render3d.meshLoader(&stack.renderer));
        _ = stack.assets.unloadWith(stack.gpa, render3d.textureLoader(&stack.renderer));
    }
}

test "a requested model whose texture fails is drawn with the placeholder there, and one whose skeleton fails is never drawn" {
    {
        const stack = try recordStack();
        defer stack.deinit();
        // The record compiled; the installed file is not a PNG.
        try stack.writeUnder(stack.out, "textures/crate.png", "not a png");
        const model = try stack.content.requestModel(id("demo:models.pair"));
        while (stack.assets.busy()) _ = stack.assets.pump(stack.gpa, .{});
        try testing.expectEqual(render3d.ModelState.ready, (try stack.content.modelState(model)).?);
        try stack.begin();
        try stack.content.drawModel(.{ .model = model, .world = .identity });
        try stack.finish(null);
        try testing.expectEqual(@as(u32, 2), stack.renderer.frameStats().draws);
        try testing.expectEqualDeep(render3d.content.placeholder, stack.materialDesc(stack.renderer.draws.items[1].material));
        stack.content.releaseModel(model);
    }
    {
        const stack = try animationStack(2, 2, animation_records);
        defer stack.deinit();
        try stack.writeUnder(stack.out, "skin/rig.fskel", "not a skeleton");
        const model = try stack.content.requestModel(id("demo:skin.model"));
        while (stack.assets.busy()) _ = stack.assets.pump(stack.gpa, .{});
        try testing.expectEqual(render3d.ModelState.failed, (try stack.content.modelState(model)).?);
        try stack.begin();
        // Not drawn, not pending, and not an error: it was said when it failed.
        try stack.content.drawModel(.{ .model = model, .world = .identity, .skin = &.{ .identity, .identity } });
        try stack.finish(null);
        try testing.expectEqual(@as(u32, 0), stack.renderer.frameStats().draws);
        try testing.expectEqual(@as(u32, 0), stack.renderer.frameStats().pending_models);
        stack.content.releaseModel(model);
    }
}

test "acquiring a model that is still pending completes it on the calling thread" {
    const stack = try recordStack();
    defer stack.deinit();
    var manual = try core.tasks.Manual.init(stack.gpa, 16);
    defer manual.deinit();
    stack.assets.useTasks(manual.tasks());
    defer stack.assets.useTasks(core.tasks.immediate);

    const requested = try stack.content.requestModel(id("demo:models.pair"));
    // A pump starts the decodes, and the executor holds them unrun.
    _ = stack.assets.pump(stack.gpa, .{});
    try testing.expect(manual.pending() > 0);
    try testing.expectEqual(render3d.ModelState.pending, (try stack.content.modelState(requested)).?);
    const acquired = try stack.content.acquireModel(id("demo:models.pair"));
    try testing.expect(acquired.eql(requested));
    // Nothing the pool held ran: the parts were loaded here.
    try testing.expectEqual(render3d.ModelState.ready, (try stack.content.modelState(acquired)).?);
    try stack.begin();
    try stack.content.drawModel(.{ .model = acquired, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 2), stack.renderer.frameStats().draws);
    stack.content.releaseModel(acquired);
    stack.content.releaseModel(requested);
    // What was detached is still held by the executor; once run, a pump frees it.
    while (stack.assets.busy()) {
        manual.runAll();
        _ = stack.assets.pump(stack.gpa, .{});
    }
}

test "a content reload keeps a pending model requested, and it is ready once its parts are" {
    const stack = try recordStack();
    defer stack.deinit();
    var manual = try core.tasks.Manual.init(stack.gpa, 16);
    defer manual.deinit();
    stack.assets.useTasks(manual.tasks());
    defer stack.assets.useTasks(core.tasks.immediate);

    const model = try stack.content.requestModel(id("demo:models.pair"));
    _ = stack.assets.pump(stack.gpa, .{});
    // What `app` does before it replaces the packages records are borrowed from.
    stack.assets.quiesce();
    try stack.reload();
    // Rebuilt from the new record, and still waiting: a reload is no reason to load here.
    try testing.expectEqual(render3d.ModelState.pending, (try stack.content.modelState(model)).?);
    while (stack.assets.busy() or (try stack.content.modelState(model)).? == .pending) {
        while (manual.pending() > 0) manual.runLast();
        _ = stack.assets.pump(stack.gpa, .{});
    }
    try testing.expectEqual(render3d.ModelState.ready, (try stack.content.modelState(model)).?);
    try stack.begin();
    try stack.content.drawModel(.{ .model = model, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 2), stack.renderer.frameStats().draws);
    stack.content.releaseModel(model);
}

test "a requested model waits for its materials' textures as well as its meshes" {
    const stack = try recordStack();
    defer stack.deinit();
    var manual = try core.tasks.Manual.init(stack.gpa, 16);
    defer manual.deinit();
    stack.assets.useTasks(manual.tasks());
    defer stack.assets.useTasks(core.tasks.immediate);

    const model = try stack.content.requestModel(id("demo:models.pair"));
    _ = stack.assets.pump(stack.gpa, .{});
    // Requested in record order, slots before parts: the crate's texture, then two meshes.
    try testing.expectEqual(@as(u32, 3), manual.pending());
    manual.runLast();
    manual.runLast();
    _ = stack.assets.pump(stack.gpa, .{});
    // Every mesh has finished or failed; the texture has not, so neither has the model.
    try testing.expectEqual(@as(u32, 1), manual.pending());
    try testing.expectEqual(render3d.ModelState.pending, (try stack.content.modelState(model)).?);
    manual.runAll();
    _ = stack.assets.pump(stack.gpa, .{});
    // Decoded and its staging reserved, but not yet filled on the executor (M27 Step 10).
    try testing.expectEqual(@as(u32, 1), manual.pending());
    try testing.expectEqual(render3d.ModelState.pending, (try stack.content.modelState(model)).?);
    manual.runAll();
    _ = stack.assets.pump(stack.gpa, .{});
    try testing.expectEqual(render3d.ModelState.ready, (try stack.content.modelState(model)).?);
    try stack.begin();
    try stack.content.drawModel(.{ .model = model, .world = .identity });
    try stack.finish(null);
    try testing.expect(!stack.materialDesc(stack.renderer.draws.items[1].material).base_color_texture.isNone());
    // The texture's chain is still to be freed, on the executor.
    while (stack.assets.busy()) {
        manual.runAll();
        _ = stack.assets.pump(stack.gpa, .{});
    }
    stack.content.releaseModel(model);
}

// -- M41 Step 3: lights a model places (`environment.md` §6, ADR-0085) --------------

const light_records =
    \\foundry:light demo:lights.lamp { kind "spot" color { r 1 g 0.8 b 0.6 } intensity 40 range 8 inner_cone 0.3 outer_cone 0.6 casts_shadow true source_radius 0.05 }
    \\foundry:light demo:lights.sun { kind "directional" color { r 1 g 1 b 1 } intensity 1000 }
    \\foundry:material demo:materials.plain {}
    \\foundry:model demo:models.lamp {
    \\ slots [] parts []
    \\ lights [
    \\  { light demo:lights.lamp translation { x 0 y 2 z 0 } rotation { x 0 y 0.70710678 z 0 w 0.70710678 } }
    \\  { light demo:materials.plain translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } }
    \\  { light demo:lights.absent translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } }
    \\  { light demo:lights.sun translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 1 } }
    \\ ]
    \\}
    \\foundry:model demo:models.twisted {
    \\ slots [] parts []
    \\ lights [ { light demo:lights.lamp translation { x 0 y 0 z 0 } rotation { x 0 y 0 z 0 w 2 } } ]
    \\}
;

fn lightStack() !*Stack {
    const stack = try Stack.init(1);
    errdefer stack.deinit();
    try stack.write("content.fdt", light_records);
    try stack.build();
    return stack;
}

test "a model's lights are its records' values at its world matrix, and a broken one is dropped" {
    const stack = try lightStack();
    defer stack.deinit();
    const lamp = try stack.content.acquireModel(id("demo:models.lamp"));
    defer stack.content.releaseModel(lamp);

    // The material and the absent ID are dropped and said; the lamp and the sun remain.
    try testing.expectEqual(@as(?u32, 2), stack.content.lightCount(lamp));
    var out: [4]render3d.Light = undefined;
    const world = Mat4.translation(.init(5, 0, -1));
    const lights = try stack.content.modelLights(lamp, world, &out);
    try testing.expectEqual(@as(usize, 2), lights.len);

    const spot = lights[0];
    try testing.expectEqual(.spot, spot.kind);
    try testing.expectEqual([3]f32{ 1, 0.8, 0.6 }, spot.color);
    try testing.expectEqual(@as(f32, 40), spot.intensity);
    try testing.expectEqual(@as(f32, 8), spot.range);
    try testing.expectEqual(@as(f32, 0.3), spot.inner_cone);
    try testing.expectEqual(@as(f32, 0.6), spot.outer_cone);
    try testing.expect(spot.casts_shadow);
    try testing.expectEqual(@as(f32, 0.05), spot.source_radius);
    // At world · placement: (5, 2, -1), turned a quarter about +y, so it looks along -x.
    try testing.expectApproxEqAbs(@as(f32, 5), spot.world.cols[3][0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 2), spot.world.cols[3][1], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, -1), spot.world.cols[3][2], 1e-6);
    const axis = render3d.lighting.direction(spot.world);
    try testing.expectApproxEqAbs(@as(f32, -1), axis.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0), axis.z, 1e-6);
    try testing.expectEqual(.directional, lights[1].kind);

    // The game submits them like any other light.
    try stack.begin();
    for (lights) |light| {
        try testing.expect(render3d.lighting.valid(light));
        try stack.renderer.addLight(light);
    }
    try stack.finish(null);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

test "modelLights refuses a stale handle, a non-finite world and a short slice, and writes nothing" {
    const stack = try lightStack();
    defer stack.deinit();
    const lamp = try stack.content.acquireModel(id("demo:models.lamp"));
    var out: [4]render3d.Light = undefined;
    @memset(std.mem.sliceAsBytes(&out), 0xAA);
    const before = out;
    try testing.expectError(error.TooManyLights, stack.content.modelLights(lamp, .identity, out[0..1]));
    var bad = Mat4.identity;
    bad.cols[3][0] = std.math.nan(f32);
    try testing.expectError(error.InvalidTransform, stack.content.modelLights(lamp, bad, &out));
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&before), std.mem.sliceAsBytes(&out));
    stack.content.releaseModel(lamp);
    try testing.expectError(error.InvalidModel, stack.content.modelLights(lamp, .identity, &out));
    try testing.expectEqual(@as(?u32, null), stack.content.lightCount(lamp));
    // A placement that cannot be one refuses the model, as a part's does.
    try testing.expectError(error.InvalidModelRecord, stack.content.acquireModel(id("demo:models.twisted")));
}

test "a light record's override is followed by the model that places it" {
    const stack = try lightStack();
    defer stack.deinit();
    const lamp = try stack.content.acquireModel(id("demo:models.lamp"));
    defer stack.content.releaseModel(lamp);
    const edited = try std.mem.replaceOwned(u8, stack.gpa, light_records, "intensity 40", "intensity 75");
    defer stack.gpa.free(edited);
    try stack.write("content.fdt", edited);
    try stack.reload();
    var out: [2]render3d.Light = undefined;
    const lights = try stack.content.modelLights(lamp, .identity, &out);
    try testing.expectEqual(@as(f32, 75), lights[0].intensity);
}

test "a light the renderer would refuse does not compile, by its field" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    try stack.write("content.fdt", "foundry:light demo:lights.wide { kind \"spot\" color { r 1 g 1 b 1 } intensity 1 outer_cone 2 }");
    try testing.expectError(error.ContentInvalid, stack.build());
    var found = false;
    for (stack.diags.items.items) |diag| {
        if (std.mem.indexOf(u8, diag.message, "outer_cone") != null) found = true;
    }
    try testing.expect(found);
}

test "an environment the prefilter would refuse does not compile, by its field" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    try stack.write("content.fdt",
        \\foundry:environment demo:environments.odd {
        \\    kind "gradient"
        \\    zenith { r 1 g 1 b 1 l 1 }  horizon { r 1 g 1 b 1 l 1 }  ground { r 1 g 1 b 1 l 1 }
        \\    size 100
        \\}
    );
    try testing.expectError(error.ContentInvalid, stack.build());
    var found = false;
    for (stack.diags.items.items) |diag| {
        if (std.mem.indexOf(u8, diag.message, "environment") != null and std.mem.indexOf(u8, diag.message, "size") != null) found = true;
    }
    try testing.expect(found);
}

test "asset.light's rules are render3d.lighting.valid's, for every light a record can hold" {
    // The two rule sets cannot see each other (ADR-0085); this stands above both.
    const kinds = [_]asset.light.Kind{ .directional, .point, .spot };
    const values = [_]f32{ -1, 0, 0.1, 0.3926990817, 0.4, 0.785398, 1, 1.5707963, 1.6, 8, std.math.inf(f32), std.math.nan(f32) };
    var checked: usize = 0;
    for (kinds) |kind| for (values) |a| for (values) |b| for (values) |c| {
        const cases = [_]asset.light.Light{
            .{ .kind = kind, .intensity = a, .range = b, .source_radius = c },
            .{ .kind = kind, .intensity = 1, .inner_cone = a, .outer_cone = b, .range = c },
            .{ .kind = kind, .intensity = 1, .color = .{ a, b, c } },
        };
        for (cases) |value| {
            var light = render3d.content.lightOf(value);
            light.world = .identity;
            const ok = if (value.validate()) |_| true else |_| false;
            try testing.expectEqual(render3d.lighting.valid(light), ok);
            checked += 1;
        }
    };
    try testing.expect(checked > 1000);
}

const lamp_gltf =
    \\{"asset":{"version":"2.0"},
    \\ "extensionsUsed":["KHR_lights_punctual"],
    \\ "extensions":{"KHR_lights_punctual":{"lights":[{"name":"Bulb","type":"point","color":[1,0.9,0.8],"intensity":25,"range":6}]}},
    \\ "buffers":[{"uri":"quad.bin","byteLength":92}],
    \\ "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":32},{"buffer":0,"byteOffset":80,"byteLength":12}],
    \\ "accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-1,-1,-2],"max":[1,1,-2]},
    \\              {"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},
    \\              {"bufferView":2,"componentType":5123,"count":6,"type":"SCALAR"}],
    \\ "materials":[{"name":"Shade","extensions":{"KHR_materials_unlit":{}}}],
    \\ "meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"indices":2,"material":0}]}],
    \\ "nodes":[{"mesh":0,"children":[1]},{"translation":[0,1,0],"extensions":{"KHR_lights_punctual":{"light":0}}}],
    \\ "scenes":[{"nodes":[0]}],"scene":0}
;

test "a glTF lamp's light compiles to a record the model places, submitted at the model's world" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    const bin = quadBin();
    try stack.write("models/quad.bin", &bin);
    try stack.write("models/lamp.gltf", lamp_gltf);
    try stack.write("lamp.fdt", "foundry:model_import demo:models.lamp { source \"models/lamp.gltf\" lights [ { name \"Bulb\" casts_shadow true source_radius 0.05 } ] }");
    try stack.build();

    const lamp = try stack.content.acquireModel(id("demo:models.lamp"));
    defer stack.content.releaseModel(lamp);
    var out: [1]render3d.Light = undefined;
    const lights = try stack.content.modelLights(lamp, Mat4.translation(.init(2, 0, 0)), &out);
    try testing.expectEqual(@as(usize, 1), lights.len);
    const bulb = lights[0];
    try testing.expectEqual(.point, bulb.kind);
    try testing.expectEqual([3]f32{ 1, 0.9, 0.8 }, bulb.color);
    try testing.expectEqual(@as(f32, 25), bulb.intensity);
    try testing.expectEqual(@as(f32, 6), bulb.range);
    try testing.expect(bulb.casts_shadow);
    try testing.expectEqual(@as(f32, 0.05), bulb.source_radius);
    try testing.expectEqual([4]f32{ 2, 1, 0, 1 }, bulb.world.cols[3]);

    try stack.begin();
    try stack.content.drawModel(.{ .model = lamp, .world = Mat4.translation(.init(2, 0, 0)) });
    try stack.renderer.addLight(bulb);
    try stack.finish(null);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}

const tile_gltf =
    \\{"asset":{"version":"2.0"},
    \\ "buffers":[{"uri":"tile.bin","byteLength":140}],
    \\ "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":48},{"buffer":0,"byteOffset":96,"byteLength":32},{"buffer":0,"byteOffset":128,"byteLength":12}],
    \\ "accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-1,-1,-2],"max":[1,1,-2]},
    \\              {"bufferView":1,"componentType":5126,"count":4,"type":"VEC3"},
    \\              {"bufferView":2,"componentType":5126,"count":4,"type":"VEC2"},
    \\              {"bufferView":3,"componentType":5123,"count":6,"type":"SCALAR"}],
    \\ "images":[{"uri":"bumps.png","mimeType":"image/png"}],
    \\ "textures":[{"source":0}],
    \\ "materials":[{"name":"Bumpy","normalTexture":{"index":0}}],
    \\ "meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]}],
    \\ "nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}],"scene":0}
;

test "a normal-mapped glTF without tangents compiles, and its mesh draws lit with a tangent stream" {
    const stack = try Stack.init(1);
    defer stack.deinit();
    var bin: [140]u8 = undefined;
    const normals = [_][3]f32{.{ 0, 0, 1 }} ** 4;
    @memcpy(bin[0..48], std.mem.sliceAsBytes(&quad_positions));
    @memcpy(bin[48..96], std.mem.sliceAsBytes(&normals));
    @memcpy(bin[96..128], std.mem.sliceAsBytes(&quad_uvs));
    @memcpy(bin[128..140], std.mem.sliceAsBytes(&quad_indices));
    try stack.write("models/tile.bin", &bin);
    try stack.write("models/tile.gltf", tile_gltf);
    const png = try checkerPng(stack.gpa, 4);
    defer stack.gpa.free(png);
    try stack.install("models/bumps.png", png);
    try stack.build();
    var noted = false;
    for (stack.diags.items.items) |diag| {
        if (diag.severity == .note and std.mem.indexOf(u8, diag.message, "tangents were generated") != null) noted = true;
    }
    try testing.expect(noted);

    const bytes = try readOut(stack, "models/tile/mesh0.fmesh");
    defer stack.gpa.free(bytes);
    var view = try asset.mesh_file.read(bytes, .default);
    var has_tangent = false;
    for (view.mesh().streams) |stream| has_tangent = has_tangent or stream.semantic == .tangent;
    try testing.expect(has_tangent);

    const tile = try stack.content.acquireModel(id("demo:models.tile"));
    defer stack.content.releaseModel(tile);
    try stack.begin();
    try stack.content.drawModel(.{ .model = tile, .world = .identity });
    try stack.finish(null);
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draws);
    try testing.expectEqual(@as(usize, 0), stack.violations());
}
