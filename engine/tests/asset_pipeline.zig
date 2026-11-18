//! Content on disk to a sprite on screen, through every module that is on the way.
//!
//! `.fdt` text and a `.png` become a package; the package becomes a store; a content ID
//! becomes a `TextureHandle`; the handle draws. Each of those steps is unit-tested where it
//! lives — what is only testable here is that they compose, because the modules involved
//! are deliberately blind to each other: `asset` is L2 and knows nothing about a GPU,
//! `render2d` is L3 and is not granted `data` at all.
//!
//! This runs headless on the null RHI backend, which is one of the reasons that backend
//! exists (CLAUDE.md §7): it enforces the strict rules Metal would forgive, so the frame at
//! the end is a real validation pass rather than a formality.

const std = @import("std");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const rhi = @import("rhi");
const asset = @import("asset");
const render2d = @import("render2d");

const testing = std.testing;
const Allocator = std.mem.Allocator;

/// A 1x1 RGBA PNG whose single pixel is (200, 40, 60, 255).
const one_pixel_png = [_]u8{
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
    0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0x38, 0xA1, 0x61, 0xF3,
    0x1F, 0x00, 0x05, 0x14, 0x02, 0x2C, 0xC2, 0x0E, 0x5D, 0x14, 0x00, 0x00,
    0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
};

const package_source =
    \\foundry:texture foundry:textures.sprites {
    \\    source "textures/sprites.png"
    \\    filter "linear"
    \\    wrap   "repeat"
    \\}
;

/// The whole stack, assembled the way `app` will assemble it at step 9.
///
/// **Teardown order is the load-bearing part.** The asset registry unloads through the
/// loaders it was given, so it must go before the renderer that registered one, which must
/// go before the device. `testing.allocator` and the null backend's validation together
/// notice if that is wrong.
const Stack = struct {
    gpa: Allocator,
    os: *platform.os.Os,
    tmp: std.testing.TmpDir,
    dir: []u8,
    schemas: data.Registry,
    diags: data.Diagnostics,
    store: data.Store,
    bytes: std.ArrayList(u8) = .empty,
    device: *rhi.Device,
    renderer: render2d.Renderer,
    assets: asset.Registry,

    fn init() !*Stack {
        return initWith(testing.allocator);
    }

    /// With every allocation in the stack coming from `gpa`, so a test can make one fail.
    fn initWith(gpa: Allocator) !*Stack {
        const os = try platform.os.Os.init(gpa, .{ .app_name = "foundry-integration", .env = &.{} });
        errdefer os.deinit();

        // `std`'s temporary directory, not `Os.tempDirAlloc`: this `Os` is handed no
        // environment, and on Windows only the environment names a temporary directory.
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path_len = try tmp.dir.realPath(testing.io, &path_buf);
        const dir = try platform.os.joinPath(gpa, &.{ path_buf[0..path_len], "foundry-asset-pipeline" });
        errdefer gpa.free(dir);

        const device = try rhi.Device.init(gpa, .{});
        errdefer device.deinit();

        const self = try gpa.create(Stack);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .os = os,
            .tmp = tmp,
            .dir = dir,
            .schemas = .init(gpa, .default),
            .diags = .init(gpa, .default),
            .store = .init(gpa, .default),
            .device = device,
            .renderer = try render2d.Renderer.init(gpa, device, .{ .quads_per_buffer = 64 }),
            .assets = undefined,
        };
        self.assets = .init(gpa, os, &self.store, .{});

        // The two registrations that make the engine able to load a texture at all, and
        // both are runtime calls a mod could make (I6): the record type, then the loader.
        try asset.schemas.registerAll(gpa, &self.schemas);
        try self.assets.registerLoader(gpa, render2d.textureLoader(&self.renderer));
        return self;
    }

    fn deinit(self: *Stack) void {
        self.assets.deinit(self.gpa);
        self.renderer.deinit();
        self.device.deinit();
        self.store.deinit(self.gpa);
        self.schemas.deinit(self.gpa);
        self.diags.deinit(self.gpa);
        self.bytes.deinit(self.gpa);
        self.gpa.free(self.dir);
        self.os.deinit();
        self.tmp.cleanup();
        self.gpa.destroy(self);
    }

    fn writeFile(self: *Stack, rel: []const u8, contents: []const u8) !void {
        const path = try platform.os.joinPath(self.gpa, &.{ self.dir, rel });
        defer self.gpa.free(path);
        if (std.fs.path.dirname(path)) |parent| try self.os.createDirPath(parent);
        try self.os.writeFile(path, contents);
    }

    /// Compiles text into a package and loads it, which is what `fpack` plus the engine do.
    fn loadPackage(self: *Stack, name: []const u8, source: []const u8) !void {
        var doc = try data.parser.parse(self.gpa, "content.fdt", source, .{
            .namespace = name[0..std.mem.indexOfScalar(u8, name, ':').?],
        }, &self.diags);
        defer doc.deinit(self.gpa);

        var pkg = try data.check.Package.init(self.gpa, name, 1, .default);
        defer pkg.deinit(self.gpa);
        try pkg.addDocument(self.gpa, &doc, &self.schemas, &self.diags);
        try data.fpk.write(self.gpa, &pkg, &self.schemas, &self.bytes);

        const handle = try self.store.add(self.gpa, name, self.bytes.items, &self.schemas, &self.diags);
        try self.assets.mount(self.gpa, handle, self.dir);
    }

    /// One complete frame, driven the way `app` drives it.
    fn frame(self: *Stack, sprite: ?render2d.Sprite) !void {
        try self.renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, 1280, 720) } });
        if (sprite) |s| try self.renderer.drawSprite(s);
        try self.submit();
    }

    /// The rest of a frame, after its draws.
    fn submit(self: *Stack) !void {
        const ctx = try self.device.beginFrame();
        const cmd = try self.device.beginCommandBuffer();
        try self.renderer.prepare(cmd, ctx);

        const pass = try cmd.beginRenderPass(.{
            .label = "integration",
            .color = &.{.{
                .texture = ctx.surface_texture,
                .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
                .store = .store,
                .initial_state = .undefined,
                .final_state = .present,
            }},
        });
        try self.renderer.record(pass);
        pass.end();
        try cmd.submit();
        try self.device.endFrame();
    }
};

const sprites_id = core.ContentId.fromString("foundry:textures.sprites");

test "a content id becomes a texture, and the texture draws" {
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", package_source);

    // The only thing the caller names is the ID. Not a path, not a file, not a package —
    // which is the whole of ADR-0021 in one line.
    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);

    // The payload came back through a module that has no idea what a GPU texture is.
    const texture = stack.assets.payloadOf(handle).?.asHandle(render2d.TextureHandle);
    const size = stack.renderer.textureSize(texture).?;
    try testing.expectEqual(@as(u32, 1), size.width);
    try testing.expectEqual(@as(u32, 1), size.height);

    try stack.frame(.{
        .texture = texture,
        .position = .init(0, 0),
        .size = .init(64, 64),
    });
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);
}

test "eviction returns the texture to the renderer that made it" {
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", package_source);

    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    const texture = stack.assets.payloadOf(handle).?.asHandle(render2d.TextureHandle);
    stack.assets.release(handle);

    try testing.expectEqual(@as(u32, 1), stack.assets.evictUnused(stack.gpa));
    // The renderer's handle is stale, not dangling: I1 at the seam between two modules
    // that were compiled without either knowing the other's storage.
    try testing.expect(stack.renderer.textureSize(texture) == null);

    // The GPU objects retire behind the frames that could still reference them, so the
    // null backend's rules have to hold across the frames after an eviction too.
    for (0..3) |_| try stack.frame(null);
}

test "a sampler mode nobody recognises still draws, and says so" {
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core",
        \\foundry:texture foundry:textures.sprites {
        \\    source "textures/sprites.png"
        \\    filter "sideways"
        \\}
    );

    // The checker cannot catch this — the type list is closed, so `filter` is a string and
    // its domain is only knowable in the loader. Answering a typo with a missing sprite
    // would be the least diagnosable outcome available, so the loader warns and falls back.
    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);
    const texture = stack.assets.payloadOf(handle).?.asHandle(render2d.TextureHandle);
    try testing.expect(stack.renderer.textureSize(texture) != null);
}

test "a texture the content never named is a value, not a crash" {
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", package_source);

    try testing.expectError(error.AssetNotFound, stack.assets.acquire(
        stack.gpa,
        core.ContentId.fromString("foundry:textures.missing"),
    ));
    // A mod naming a texture that is not installed must not take the frame with it.
    try stack.frame(null);
}

fn spriteOf(texture: render2d.TextureHandle) render2d.Sprite {
    return .{ .texture = texture, .position = .init(0, 0), .size = .init(64, 64) };
}

fn textureOf(stack: *Stack, handle: asset.AssetHandle) render2d.TextureHandle {
    return stack.assets.payloadOf(handle).?.asHandle(render2d.TextureHandle);
}

test "a texture replaced while frames are in flight keeps drawing, and the old one waits for them" {
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", package_source);
    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);

    // Through the registry and the registered loader, as a hot reload does it, and with no
    // wait anywhere: every replacement happens with the frame that drew the old texture
    // still unfinished.
    var most_retained: usize = 0;
    for (0..6) |_| {
        const before = textureOf(stack, handle);
        try stack.frame(spriteOf(before));

        try stack.assets.reload(stack.gpa, handle);
        const after = textureOf(stack, handle);
        try testing.expect(!after.eql(before));
        try testing.expect(stack.renderer.textureSize(before) == null);
        // The texture, sampler and group the frame drew with are dead but still held.
        try testing.expect(stack.device.retiredCount() >= 3);
        most_retained = @max(most_retained, stack.device.retiredCount());

        try stack.frame(spriteOf(after));
        try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);
    }

    // Repetition does not accumulate: at most two replacements' objects — a texture, its
    // sampler, its group and the staging buffer each — are waiting at once, because each
    // slot's wait releases what the frame before it outlived.
    try testing.expect(most_retained <= 8);
    stack.device.waitIdle();
    try testing.expectEqual(@as(usize, 0), stack.device.retiredCount());
}

test "a replacement that fails leaves the texture that worked, and the next good file replaces it" {
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", package_source);
    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);

    const good = textureOf(stack, handle);
    try stack.frame(spriteOf(good));

    // Half-written, as a file mid-save is.
    try stack.writeFile("textures/sprites.png", one_pixel_png[0..40]);
    try testing.expectError(error.InvalidAsset, stack.assets.reload(stack.gpa, handle));
    try testing.expect(textureOf(stack, handle).eql(good));
    try stack.frame(spriteOf(good));
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.assets.reload(stack.gpa, handle);
    const replaced = textureOf(stack, handle);
    try testing.expect(!replaced.eql(good));
    try stack.frame(spriteOf(replaced));
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);

    stack.device.waitIdle();
    try testing.expectEqual(@as(usize, 0), stack.device.retiredCount());
}

test "every allocation a replacement makes can fail, and each failure leaves the old texture drawing" {
    // Injected into the allocator the whole stack shares. On Metal the device's objects do
    // not come from it, so only the validation backend reaches every step this way.
    if (rhi.backend != .null) return error.SkipZigTest;

    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const stack = try Stack.initWith(failing.allocator());
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", package_source);
    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);

    // Reading the source, decoding it, the device's texture, sampler, group and staging
    // buffer, the recording, and the renderer's own slot: each is failed in turn, with the
    // old texture's last frame in flight each time.
    const good = textureOf(stack, handle);
    var failures: usize = 0;
    while (true) : (failures += 1) {
        try stack.frame(spriteOf(good));

        failing.fail_index = failing.alloc_index + failures;
        const result = stack.assets.reload(stack.gpa, handle);
        failing.fail_index = std.math.maxInt(usize);
        result catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expect(textureOf(stack, handle).eql(good));
            try stack.frame(spriteOf(good));
            try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);
            continue;
        };
        break;
    }
    try testing.expect(failures > 0);

    const replaced = textureOf(stack, handle);
    try testing.expect(!replaced.eql(good));
    try stack.frame(spriteOf(replaced));
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);

    // Nothing a failed candidate created is left behind once the work has finished.
    stack.device.waitIdle();
    try testing.expectEqual(@as(usize, 0), stack.device.retiredCount());
}

// -- M20 Step 3: the record's colour space and mip chain reach the GPU ----------------------

/// The GPU texture and sampler the loader made for `id`'s record, as the null backend holds them.
fn describe(stack: *Stack, handle: asset.AssetHandle) struct { rhi.resource.TextureDesc, rhi.resource.SamplerDesc } {
    const state = stack.renderer.textures.get(textureOf(stack, handle)).?;
    return .{
        stack.device.textures.getConst(state.gpu).?.desc,
        stack.device.samplers.getConst(state.sampler).?.desc,
    };
}

test "a record's colour space and mip chain become the texture's format, levels and sampler" {
    if (rhi.backend != .null) return error.SkipZigTest;
    const stack = try Stack.init();
    defer stack.deinit();

    const png = try @import("ui_theme.zig").solidPng(stack.gpa, 13, 7);
    defer stack.gpa.free(png);
    try stack.writeFile("textures/sprites.png", png);
    try stack.loadPackage("foundry:core",
        \\foundry:texture foundry:textures.sprites {
        \\    source      "textures/sprites.png"
        \\    filter      "linear"
        \\    wrap        "mirror"
        \\    color_space "linear"
        \\    mipmaps     true
        \\}
    );

    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);
    const texture, const sampler = describe(stack, handle);
    try testing.expectEqual(rhi.TextureFormat.rgba8_unorm, texture.format);
    try testing.expectEqual(@as(u32, 4), texture.mip_levels);
    try testing.expectEqual(rhi.resource.FilterMode.linear, sampler.mip_filter);
    try testing.expectEqual(rhi.resource.AddressMode.mirror_repeat, sampler.address_u);

    try stack.frame(spriteOf(textureOf(stack, handle)));
    try testing.expectEqual(@as(usize, 0), stack.device.violationCount());
}

test "a record that names neither field loads exactly as 2D always has" {
    if (rhi.backend != .null) return error.SkipZigTest;
    const stack = try Stack.init();
    defer stack.deinit();

    const png = try @import("ui_theme.zig").solidPng(stack.gpa, 8, 8);
    defer stack.gpa.free(png);
    try stack.writeFile("textures/sprites.png", png);
    try stack.loadPackage("foundry:core", package_source);

    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);
    const texture, const sampler = describe(stack, handle);
    try testing.expectEqual(rhi.TextureFormat.rgba8_unorm_srgb, texture.format);
    try testing.expectEqual(@as(u32, 1), texture.mip_levels);
    try testing.expectEqual(rhi.resource.FilterMode.nearest, sampler.mip_filter);
}

test "a colour space nobody recognises is sRGB, and says so" {
    if (rhi.backend != .null) return error.SkipZigTest;
    const stack = try Stack.init();
    defer stack.deinit();

    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core",
        \\foundry:texture foundry:textures.sprites {
        \\    source      "textures/sprites.png"
        \\    color_space "linaer"
        \\}
    );

    const handle = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(handle);
    const texture, _ = describe(stack, handle);
    try testing.expectEqual(rhi.TextureFormat.rgba8_unorm_srgb, texture.format);
}

test "a texture requested on the background pool is the texture acquire makes, levels, format and sampler" {
    if (rhi.backend != .null) return error.SkipZigTest;
    const stack = try Stack.init();
    defer stack.deinit();
    const pool = try stack.os.startBackground(stack.gpa, .{ .count = 2 });
    defer pool.deinit();
    defer stack.assets.useTasks(core.tasks.immediate);

    const png = try @import("ui_theme.zig").solidPng(stack.gpa, 13, 7);
    defer stack.gpa.free(png);
    try stack.writeFile("textures/sprites.png", png);
    try stack.loadPackage("foundry:core",
        \\foundry:texture foundry:textures.sprites {
        \\    source      "textures/sprites.png"
        \\    filter      "linear"
        \\    wrap        "mirror"
        \\    color_space "linear"
        \\    mipmaps     true
        \\}
    );

    const sync = try stack.assets.acquire(stack.gpa, sprites_id);
    const texture, const sampler = describe(stack, sync);
    stack.assets.release(sync);
    try testing.expectEqual(@as(u32, 1), stack.assets.evictUnused(stack.gpa));

    stack.assets.useTasks(pool.tasks());
    const requested = try stack.assets.request(stack.gpa, sprites_id);
    defer stack.assets.release(requested);
    // Until nothing is in flight: the texture is ready at its finish, and its chain is
    // freed on the pool after.
    while (stack.assets.busy()) {
        _ = stack.assets.pump(stack.gpa, .{});
        pool.tasks().wait();
    }
    const texture_bg, const sampler_bg = describe(stack, requested);
    try testing.expectEqualDeep(texture, texture_bg);
    try testing.expectEqualDeep(sampler, sampler_bg);
    try testing.expectEqual(@as(u32, 4), texture_bg.mip_levels);
    try stack.frame(spriteOf(textureOf(stack, requested)));
    try testing.expectEqual(@as(usize, 0), stack.device.violationCount());
}

const font_source =
    \\foundry:font foundry:fonts.body { source "fonts/body.ffnt" }
    \\foundry:texture foundry:textures.sprites { source "textures/sprites.png" }
;

/// `asset.sfnt_fixture`'s font as the `.ffnt` the compiler would write for it.
fn fixtureFont(gpa: Allocator) ![]u8 {
    const ttf = try asset.sfnt_fixture.build(gpa, asset.sfnt_fixture.basic());
    defer gpa.free(ttf);
    var failure: asset.sfnt.ParseFailure = undefined;
    var compiled = try asset.sfnt.compile(gpa, ttf, &failure);
    defer compiled.deinit(gpa);
    return asset.font.write(gpa, compiled.description());
}

test "a face's font resolves through the registry, draws, and anything else is refused" {
    const stack = try Stack.init();
    defer stack.deinit();
    const ffnt = try fixtureFont(stack.gpa);
    defer stack.gpa.free(ffnt);
    try stack.writeFile("fonts/body.ffnt", ffnt);
    try stack.writeFile("textures/sprites.png", &one_pixel_png);
    try stack.loadPackage("foundry:core", font_source);
    try stack.assets.registerLoader(stack.gpa, asset.font.fontLoader());

    const font = try stack.assets.acquire(stack.gpa, core.ContentId.fromString("foundry:fonts.body"));
    const texture = try stack.assets.acquire(stack.gpa, sprites_id);
    defer stack.assets.release(texture);
    const resolved = render2d.resolveFont(&stack.assets, font).?;
    try testing.expectEqual(font.bits(), resolved.id);
    try testing.expectEqual(@as(u16, 2), resolved.font.glyphFor('A'));

    try stack.renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, 1280, 720) } });
    try stack.renderer.drawFaceText(&stack.assets, .{ .font = font, .pixel_size = 20 }, "AB", .{ .position = .init(0, 0) });
    // A texture is not a font, whatever its handle, and nor is no handle at all.
    try testing.expectError(error.InvalidFont, stack.renderer.drawFaceText(&stack.assets, .{ .font = texture, .pixel_size = 20 }, "A", .{ .position = .init(0, 0) }));
    try testing.expectError(error.InvalidFont, stack.renderer.drawFaceText(&stack.assets, .{ .font = .none, .pixel_size = 20 }, "A", .{ .position = .init(0, 0) }));
    try stack.submit();
    try testing.expectEqual(@as(u32, 2), stack.renderer.frameStats().glyphs);
    try testing.expectEqual(@as(u32, 1), stack.renderer.frameStats().draw_calls);

    // A reload is a new revision, so its glyphs are new glyphs.
    try stack.assets.reload(stack.gpa, font);
    try testing.expect(render2d.resolveFont(&stack.assets, font).?.revision != resolved.revision);

    // Released and evicted, the handle is stale.
    stack.assets.release(font);
    _ = stack.assets.evictUnused(stack.gpa);
    try testing.expect(render2d.resolveFont(&stack.assets, font) == null);
}
