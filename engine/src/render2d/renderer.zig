//! The renderer: what a game holds, and what turns its draw calls into GPU work.

const std = @import("std");
const core = @import("core");
const rhi = @import("rhi");
const asset = @import("asset");

const atlas_mod = @import("atlas.zig");
const glyphs_mod = @import("glyphs.zig");
const batch_mod = @import("batch.zig");
const camera_mod = @import("camera.zig");
const color_mod = @import("color.zig");
const sprite_mod = @import("sprite.zig");
const text_mod = @import("text.zig");
const tilemap_mod = @import("tilemap.zig");
const view_mod = @import("view.zig");
const texture_mod = @import("texture.zig");

const Allocator = std.mem.Allocator;
const AtlasHandle = atlas_mod.AtlasHandle;
const AtlasOptions = atlas_mod.AtlasOptions;
const BlendMode = color_mod.BlendMode;
const Camera2D = camera_mod.Camera2D;
const Color = color_mod.Color;
const Extent2D = texture_mod.Extent2D;
const Region = atlas_mod.Region;
const BitmapFont = text_mod.BitmapFont;
const Sprite = sprite_mod.Sprite;
const TextOptions = text_mod.TextOptions;
const TilemapLayer = tilemap_mod.TilemapLayer;
const ViewDesc = view_mod.ViewDesc;
const ViewId = view_mod.ViewId;
const TextureHandle = texture_mod.TextureHandle;
const Vertex = sprite_mod.Vertex;
const log = core.log.scoped(.render2d);

/// The shader the renderer draws with, compiled by the build and embedded (ADR-0019).
///
/// An engine-owned shader: the renderer cannot function without it, which makes it
/// machinery rather than content, so it does not wait for the content system.
const ShaderStages = struct {
    vertex: []const u8,
    vertex_entry: []const u8,
    fragment: []const u8,
    fragment_entry: []const u8,
};

const sprite_stages: ShaderStages = switch (rhi.backend) {
    // Metal libraries contain both entry points, so the neutral pair intentionally shares
    // one byte slice and one RHI handle. Vulkan consumes independent SPIR-V modules.
    .metal => .{
        .vertex = @embedFile("sprite_metallib"),
        .vertex_entry = "vertexMain",
        .fragment = @embedFile("sprite_metallib"),
        .fragment_entry = "fragmentMain",
    },
    .null => .{
        .vertex = "null-backend-shader",
        .vertex_entry = "vertexMain",
        .fragment = "null-backend-shader",
        .fragment_entry = "fragmentMain",
    },
    .vulkan => .{
        .vertex = @embedFile("sprite_vertex_spirv"),
        .vertex_entry = "main",
        .fragment = @embedFile("sprite_fragment_spirv"),
        .fragment_entry = "main",
    },
};

/// The glyph pipeline's stages (`text.md` §7). Its vertex stage is the sprite's: Metal's
/// library carries its own copy beside the fragment entry, and Vulkan reuses the sprite's
/// SPIR-V module bytes.
const glyph_stages: ShaderStages = switch (rhi.backend) {
    .metal => .{
        .vertex = @embedFile("glyph_metallib"),
        .vertex_entry = "vertexMain",
        .fragment = @embedFile("glyph_metallib"),
        .fragment_entry = "fragmentMain",
    },
    .null => .{
        .vertex = "null-backend-glyph-shader",
        .vertex_entry = "vertexMain",
        .fragment = "null-backend-glyph-shader",
        .fragment_entry = "fragmentMain",
    },
    .vulkan => .{
        .vertex = @embedFile("sprite_vertex_spirv"),
        .vertex_entry = "main",
        .fragment = @embedFile("glyph_fragment_spirv"),
        .fragment_entry = "main",
    },
};

/// The `glyph_sdf` pipeline's stages (`game-ui.md` §11.2): the sprite vertex again, and a
/// fragment that turns a sampled distance into coverage.
const glyph_sdf_stages: ShaderStages = switch (rhi.backend) {
    .metal => .{
        .vertex = @embedFile("glyph_sdf_metallib"),
        .vertex_entry = "vertexMain",
        .fragment = @embedFile("glyph_sdf_metallib"),
        .fragment_entry = "fragmentMain",
    },
    .null => .{
        .vertex = "null-backend-glyph-sdf-shader",
        .vertex_entry = "vertexMain",
        .fragment = "null-backend-glyph-sdf-shader",
        .fragment_entry = "fragmentMain",
    },
    .vulkan => .{
        .vertex = @embedFile("sprite_vertex_spirv"),
        .vertex_entry = "main",
        .fragment = @embedFile("glyph_sdf_fragment_spirv"),
        .fragment_entry = "main",
    },
};

/// The blank patch is larger than the region taken out of it so that filtering at the
/// edge of a drawn rectangle samples white on both sides. Both samples had independently
/// picked the same two numbers, which is the strongest argument that they belong here.
const blank_size: u32 = 8;
const blank_inset: u32 = 2;

pub const Error = error{
    /// A texture handle that never existed, or that has been destroyed.
    InvalidTexture,
    /// An atlas handle that never existed, or that has been destroyed.
    InvalidAtlas,
    /// Larger than the device can hold.
    TextureTooLarge,
    /// Drawing outside a `begin`/`record` pair.
    NotRecording,
    /// A face whose font handle is stale, or names an asset that is not a loaded
    /// `foundry:font`.
    InvalidFont,
} || glyphs_mod.Error || atlas_mod.Error || camera_mod.CameraError || tilemap_mod.Error || view_mod.Error ||
    rhi.ResourceError || rhi.MapError || rhi.CommandError || Allocator.Error;

pub const Config = struct {
    /// Quads per vertex buffer. A frame needing more simply uses more buffers, so this
    /// trades allocation granularity against draw-call count, and is not a limit.
    quads_per_buffer: u32 = 16 * 1024,
    /// Must match the value the device was created with. The per-slot vertex buffer pools
    /// are sized by it.
    frames_in_flight: u32 = 2,
    /// The explicit capability used only for disjoint vertex writes. Serial until a host
    /// hands the renderer its engine's workers; ordering and RHI recording stay on the
    /// calling thread (ADR-0036).
    jobs: core.Jobs = core.jobs.serial,
    /// Layers of the glyph array, 1024 by 1024 each, made the first time a glyph is drawn
    /// (`text.md` §6, ADR-0095). 1 to `glyphs.max_pages`.
    glyph_pages: u32 = glyphs_mod.default_pages,
    /// Face text larger than this many pixels is drawn from distance fields rather than
    /// rasterized at its size (`game-ui.md` §11.2, ADR-0098). Below it, coverage is sharper,
    /// so small text never changes.
    distance_above: u16 = 72,
};

/// What the camera contributes to a frame.
pub const FrameView = struct {
    camera: Camera2D,
    /// Framebuffer pixels per logical point, from `platform.WindowInfo`.
    ///
    /// `Camera2D.viewport` is in **logical points** — the same space as mouse input, so
    /// `screenToWorld` takes a mouse position directly — and the GPU viewport is in
    /// pixels. This is the one number that bridges them, and it is asked for rather than
    /// assumed because `render2d` does not depend on `platform` and cannot look it up.
    pixel_scale: f32 = 1,
};

/// Per-frame counters. Outputs only: statistics never feed simulation (I9).
pub const Stats = struct {
    sprites: u32 = 0,
    /// Glyphs are sprites too, and are counted in `sprites` as well. Separately here
    /// because a frame that is mostly text and a frame that is mostly sprites want
    /// different things done about them.
    glyphs: u32 = 0,
    /// Tiles, likewise counted in `sprites` as well. This is the number that decides
    /// whether a tilemap ever needs a chunk cache, so it is measured from the first day
    /// there is a tilemap rather than from the day somebody suspects one
    /// (`tilemaps-and-collision.md` §10).
    tiles: u32 = 0,
    batches: u32 = 0,
    draw_calls: u32 = 0,
    vertices: u32 = 0,
    vertex_bytes: u32 = 0,
    buffers_used: u32 = 0,
    textures_resident: u32 = 0,
    /// How many views the frame used. Its floor on the batch count, so a frame with more
    /// batches than expected is worth checking against this first.
    views: u32 = 0,
    /// Glyph pages holding a glyph (`text.md` §6).
    glyph_pages_used: u32 = 0,
    /// Glyphs this frame rasterized, pages it cleared to make room, and glyphs it could not
    /// place because every page was drawn from this frame. A dropped glyph is a page count too
    /// small for the frame's text.
    glyphs_rasterized: u32 = 0,
    glyph_evictions: u32 = 0,
    glyphs_dropped: u32 = 0,
};

/// One vertex buffer's worth of storage for one frame slot.
///
/// Two shapes, chosen by `unified_memory` at creation:
///
/// * **Unified** — one `upload` buffer, written by the CPU and read directly by the GPU
///   as vertices. No copy.
/// * **Discrete** — an `upload` staging buffer plus a `device_local` vertex buffer, with
///   one copy per frame. A GPU reading vertices across PCIe every frame is the slow path
///   that makes people conclude batching does not work.
///
/// Both paths are exercised: Metal on Apple Silicon reports unified, and the validation
/// backend reports **not** unified by default, so its rules check the barriers and
/// copies of the discrete path on every test run.
const SlotBuffer = struct {
    upload: rhi.BufferHandle,
    /// `.none` on unified memory, where the upload buffer *is* the vertex buffer.
    device: rhi.BufferHandle,
    /// Tracked so the per-frame barrier declares the truth (`rhi.md` §6).
    state: rhi.ResourceState,

    fn vertexSource(self: SlotBuffer) rhi.BufferHandle {
        return if (self.device.isNone()) self.upload else self.device;
    }
};

const Slot = struct {
    buffers: std.ArrayList(SlotBuffer) = .empty,
};

/// Quads per vertex-writing chunk. At 80 bytes per quad this is 320 KiB of sequential
/// output, large beside dispatch overhead while leaving thirteen chunks in M12's 50,000
/// sprite workload. Chosen independently of the worker count (ADR-0036).
const vertex_grain: u32 = 4 * 1024;

const VertexWrite = struct {
    items: []const batch_mod.Item,
    order: []const u32,
    buffers: []const []Vertex,
    views: []const view_mod.View,
    quads_per_buffer: u32,

    fn chunk(self: *const VertexWrite, range: core.jobs.Chunk) void {
        for (range.begin..range.end) |position| {
            const item = self.items[self.order[position]];
            const buffer_index = position / self.quads_per_buffer;
            const quad = position % self.quads_per_buffer;
            const at = quad * sprite_mod.vertices_per_quad;
            const y_axis: view_mod.YAxis = if (item.view.index() < self.views.len)
                self.views[item.view.index()].y_axis
            else
                .up;
            sprite_mod.writeQuad(
                item.sprite,
                y_axis,
                self.buffers[buffer_index][at..][0..sprite_mod.vertices_per_quad],
            );
        }
    }
};

/// What the renderer keeps for each live atlas: a texture it owns, and where the free
/// space is. The packer holds no GPU state, which is what makes it testable on its own.
/// The glyph array and what feeds it: one `d2_array` of `r8_unorm` coverage, the cache that
/// packs it, and a staging buffer per frame slot for the rectangles that changed.
const GlyphPages = struct {
    cache: glyphs_mod.Cache,
    texture: rhi.TextureHandle,
    state: rhi.ResourceState = .undefined,
    staging: []GlyphStaging,
    /// The `glyph` pipeline and what it binds: made with the array, since nothing else needs
    /// them. One group for the whole array, so a screen of scalable text binds one texture.
    draw: GlyphDraw,
};

const GlyphDraw = struct {
    vertex_shader: rhi.ShaderModuleHandle,
    fragment_shader: rhi.ShaderModuleHandle,
    group_layout: rhi.BindGroupLayoutHandle,
    pipeline_layout: rhi.PipelineLayoutHandle,
    pipelines: [BlendMode.count]rhi.RenderPipelineHandle,
    /// `glyph_sdf`: the same layout and group, a fragment that reads distance.
    sdf_vertex_shader: rhi.ShaderModuleHandle,
    sdf_fragment_shader: rhi.ShaderModuleHandle,
    sdf_pipelines: [BlendMode.count]rhi.RenderPipelineHandle,
    sampler: rhi.SamplerHandle,
    group: rhi.BindGroupHandle,

    fn init(device: *rhi.Device, texture: rhi.TextureHandle) Error!GlyphDraw {
        const shaders = try ShaderPair.init(device, glyph_stages, "render2d glyph");
        errdefer shaders.deinit(device);
        const sdf_shaders = try ShaderPair.init(device, glyph_sdf_stages, "render2d glyph_sdf");
        errdefer sdf_shaders.deinit(device);
        const group_layout = try device.createBindGroupLayout(.{
            .label = "render2d glyph pages",
            .entries = &.{
                .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true }, .dimension = .d2_array },
                .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(group_layout);
        const pipeline_layout = try device.createPipelineLayout(.{
            .label = "render2d glyph",
            .bind_group_layouts = &.{group_layout},
            .inline_constant_bytes = @sizeOf(core.math.Mat4),
        });
        errdefer device.destroyPipelineLayout(pipeline_layout);
        const pipelines = try createQuadPipelines(device, pipeline_layout, shaders, glyph_stages, "render2d glyph ");
        errdefer for (pipelines) |pl| device.destroyRenderPipeline(pl);
        const sdf_pipelines = try createQuadPipelines(device, pipeline_layout, sdf_shaders, glyph_sdf_stages, "render2d glyph_sdf ");
        errdefer for (sdf_pipelines) |pl| device.destroyRenderPipeline(pl);
        // Linear, so text drawn at a scale other than one face pixel a pixel stays smooth;
        // at one to one, sampling at texel centres is exact either way.
        const sampler = try device.createSampler(.{ .label = "render2d glyph pages", .min_filter = .linear, .mag_filter = .linear });
        errdefer device.destroySampler(sampler);
        const group = try device.createBindGroup(.{
            .label = "render2d glyph pages",
            .layout = group_layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = texture } },
                .{ .binding = 1, .resource = .{ .sampler = sampler } },
            },
        });
        return .{
            .vertex_shader = shaders.vertex,
            .fragment_shader = shaders.fragment,
            .group_layout = group_layout,
            .pipeline_layout = pipeline_layout,
            .pipelines = pipelines,
            .sdf_vertex_shader = sdf_shaders.vertex,
            .sdf_fragment_shader = sdf_shaders.fragment,
            .sdf_pipelines = sdf_pipelines,
            .sampler = sampler,
            .group = group,
        };
    }

    fn deinit(self: GlyphDraw, device: *rhi.Device) void {
        device.destroyBindGroup(self.group);
        device.destroySampler(self.sampler);
        for (self.sdf_pipelines) |pl| device.destroyRenderPipeline(pl);
        (ShaderPair{ .vertex = self.sdf_vertex_shader, .fragment = self.sdf_fragment_shader }).deinit(device);
        for (self.pipelines) |pl| device.destroyRenderPipeline(pl);
        device.destroyPipelineLayout(self.pipeline_layout);
        device.destroyBindGroupLayout(self.group_layout);
        (ShaderPair{ .vertex = self.vertex_shader, .fragment = self.fragment_shader }).deinit(device);
    }
};

/// A vertex and fragment module, one module when a backend's library holds both entries.
const ShaderPair = struct {
    vertex: rhi.ShaderModuleHandle,
    fragment: rhi.ShaderModuleHandle,

    fn init(device: *rhi.Device, stages: ShaderStages, comptime label: []const u8) Error!ShaderPair {
        const vertex = try device.createShaderModule(.{ .label = label ++ " vertex", .bytes = stages.vertex });
        errdefer device.destroyShaderModule(vertex);
        const shared = stages.vertex.ptr == stages.fragment.ptr and stages.vertex.len == stages.fragment.len;
        const fragment = if (shared) vertex else try device.createShaderModule(.{ .label = label ++ " fragment", .bytes = stages.fragment });
        return .{ .vertex = vertex, .fragment = fragment };
    }

    fn deinit(self: ShaderPair, device: *rhi.Device) void {
        if (!self.fragment.eql(self.vertex)) device.destroyShaderModule(self.fragment);
        device.destroyShaderModule(self.vertex);
    }
};

/// One pipeline per blend mode over the sprite vertex. The permutation count is exactly this
/// because the CPU premultiplies, so the modes differ only in blend factors.
fn createQuadPipelines(
    device: *rhi.Device,
    layout: rhi.PipelineLayoutHandle,
    shaders: ShaderPair,
    stages: ShaderStages,
    comptime label: []const u8,
) Error![BlendMode.count]rhi.RenderPipelineHandle {
    const caps = device.capabilities();
    var pipelines: [BlendMode.count]rhi.RenderPipelineHandle = undefined;
    var built: usize = 0;
    errdefer for (pipelines[0..built]) |p| device.destroyRenderPipeline(p);
    inline for (comptime std.enums.values(BlendMode), 0..) |mode, i| {
        pipelines[i] = try device.createRenderPipeline(.{
            .label = label ++ @tagName(mode),
            .layout = layout,
            .vertex_shader = shaders.vertex,
            .vertex_entry = stages.vertex_entry,
            .fragment_shader = shaders.fragment,
            .fragment_entry = stages.fragment_entry,
            .vertex_buffers = &.{.{
                .stride = @sizeOf(Vertex),
                .attributes = &.{
                    .{ .location = 0, .offset = @offsetOf(Vertex, "position"), .format = .float32x2 },
                    .{ .location = 1, .offset = @offsetOf(Vertex, "uv"), .format = .float32x2 },
                    .{ .location = 2, .offset = @offsetOf(Vertex, "color"), .format = .unorm8x4 },
                },
            }},
            .color_targets = &.{.{
                .format = caps.surface_format,
                .blend = switch (mode) {
                    .alpha => rhi.pipeline.BlendState.premultiplied_alpha,
                    .additive => rhi.pipeline.BlendState.additive,
                    .none => null,
                },
            }},
        });
        built += 1;
    }
    return pipelines;
}

/// The font behind a face's handle, as the glyph pages key it, or null when the handle is
/// stale or is not a loaded `foundry:font`. The loader is checked, not only the schema, so a
/// payload is read as a `Font` only when the font loader made it.
pub fn resolveFont(assets: *asset.Registry, handle: asset.AssetHandle) ?glyphs_mod.FontRef {
    const found = assets.getIfLoader(handle, asset.font.fontLoader()) orelse return null;
    return .{
        .id = handle.bits(),
        .revision = assets.revisionOf(handle) orelse return null,
        .font = asset.font.fromPayload(found.payload),
    };
}

/// A face's fonts, resolved for one measure or draw: the face's own, then each fallback that
/// resolves, in order, at most `text.max_fallbacks` of them (`localization.md` §7). A fallback
/// that is stale or not a loaded font is skipped, as a missing glyph would be.
pub const ResolvedFace = struct {
    refs: [1 + text_mod.max_fallbacks]glyphs_mod.FontRef = undefined,
    fonts_buffer: [1 + text_mod.max_fallbacks]*const asset.font.Font = undefined,
    len: u8 = 0,

    /// The chain the walk takes: its indices are `refs`'.
    pub fn fonts(self: *const ResolvedFace) text_mod.Fonts {
        return .{ .first = self.fonts_buffer[0], .fallbacks = self.fonts_buffer[1..self.len] };
    }

    /// The face's own font.
    pub fn first(self: *const ResolvedFace) glyphs_mod.FontRef {
        return self.refs[0];
    }

    fn add(self: *ResolvedFace, ref: glyphs_mod.FontRef) void {
        self.refs[self.len] = ref;
        self.fonts_buffer[self.len] = ref.font;
        self.len += 1;
    }
};

/// The fonts behind `face`, or null when its own font does not resolve (`resolveFont`).
pub fn resolveFace(assets: *asset.Registry, face: text_mod.Face) ?ResolvedFace {
    var out: ResolvedFace = .{};
    out.add(resolveFont(assets, face.font) orelse return null);
    for (face.fallbacks) |handle| {
        if (out.len == out.refs.len) break;
        out.add(resolveFont(assets, handle) orelse continue);
    }
    return out;
}

const GlyphStaging = struct {
    buffer: rhi.BufferHandle = .none,
    size: u64 = 0,
};

const AtlasState = struct {
    texture: TextureHandle,
    size: Extent2D,
    packer: atlas_mod.Packer,
};

pub const Renderer = struct {
    gpa: Allocator,
    device: *rhi.Device,
    config: Config,
    unified: bool,
    /// What the texture loader's decode may read off the main thread: this device's limit,
    /// copied at `init`, so no background thread reaches the device (ADR-0061, decision 5).
    texture_limits: asset.texture_decode.Limits,

    vertex_shader: rhi.ShaderModuleHandle,
    fragment_shader: rhi.ShaderModuleHandle,
    group_layout: rhi.BindGroupLayoutHandle,
    pipeline_layout: rhi.PipelineLayoutHandle,
    /// One per blend mode. The permutation count is exactly this because the CPU
    /// premultiplies, so the modes differ only in blend factors.
    pipelines: [BlendMode.count]rhi.RenderPipelineHandle,
    indices: rhi.BufferHandle,

    textures: texture_mod.Pool,
    atlases: core.HandlePool(atlas_mod.Atlas, AtlasState),
    batcher: batch_mod.Batcher,
    /// How many items `batcher` held when `plan` last ordered them this frame, or null. Items
    /// are only appended between `begin` and `prepare`, so an equal count means the plan is
    /// still current.
    planned_items: ?u32 = null,
    /// This frame's spaces. Rebuilt by `begin`, so it never outlives the camera it was
    /// derived from.
    views: std.ArrayList(view_mod.View),
    current_view: ViewId,
    /// The scissor in force for subsequent draws, in screen points, or `null` for none.
    /// Renderer state rather than a parameter on every draw, for the same reason the view
    /// is: it changes per panel, not per sprite.
    current_clip: ?core.math.Rect,
    /// A white patch the renderer owns, so that no game has to build one to draw a filled
    /// rectangle. See `blankRegion`.
    blank: Region,
    slots: []Slot,
    /// The mapped view of every vertex buffer used by one `prepare`. Capacity is retained,
    /// but the slices themselves are cleared immediately after unmapping so no stale CPU
    /// pointer appears to survive the join.
    mapped_vertices: std.ArrayList([]Vertex),

    view: FrameView,
    recording: bool,
    frame: ?rhi.FrameContext,
    stats: Stats,
    last_stats: Stats,
    /// Generation of the current frame's view table. Zero is reserved for no frame, and
    /// every begin advances it so a public view cannot survive a renderer frame boundary.
    view_generation: u32,
    glyph_pages: ?GlyphPages = null,

    const Self = @This();

    pub fn init(gpa: Allocator, device: *rhi.Device, config: Config) Error!Self {
        std.debug.assert(config.quads_per_buffer > 0);
        std.debug.assert(config.frames_in_flight > 0);

        const caps = device.capabilities();

        const shaders = try ShaderPair.init(device, sprite_stages, "render2d sprite");
        errdefer shaders.deinit(device);

        // Group 0 is the material: a texture and its sampler. Ascending `binding` is what
        // §9's walk uses, which is what puts them at texture(0) and sampler(0).
        const group_layout = try device.createBindGroupLayout(.{
            .label = "render2d material",
            .entries = &.{
                .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(group_layout);

        const pipeline_layout = try device.createPipelineLayout(.{
            .label = "render2d",
            .bind_group_layouts = &.{group_layout},
            // The view-projection, and nothing else. It changes every frame and is 64
            // bytes, so it is command stream data rather than a resource that would need
            // its own ring buffering.
            .inline_constant_bytes = @sizeOf(core.math.Mat4),
        });
        errdefer device.destroyPipelineLayout(pipeline_layout);

        const pipelines = try createQuadPipelines(device, pipeline_layout, shaders, sprite_stages, "render2d sprite ");
        errdefer for (pipelines) |p| device.destroyRenderPipeline(p);

        const indices = try buildIndexBuffer(device, config.quads_per_buffer);
        errdefer device.destroyBuffer(indices);

        const slots = try gpa.alloc(Slot, config.frames_in_flight);
        errdefer gpa.free(slots);
        for (slots) |*slot| slot.* = .{};

        log.info("render2d up: {d} quads per buffer, {s} memory", .{
            config.quads_per_buffer,
            if (caps.unified_memory) "unified" else "discrete",
        });

        var self: Self = .{
            .gpa = gpa,
            .device = device,
            .config = config,
            .unified = caps.unified_memory,
            .texture_limits = .{ .max_dimension = caps.max_texture_dimension },
            .vertex_shader = shaders.vertex,
            .fragment_shader = shaders.fragment,
            .group_layout = group_layout,
            .pipeline_layout = pipeline_layout,
            .pipelines = pipelines,
            .indices = indices,
            .textures = .empty,
            .atlases = .empty,
            .batcher = .init(config.quads_per_buffer),
            .views = .empty,
            .current_view = .world,
            .current_clip = null,
            // Filled in below. `.none` rather than `undefined` because `destroyTexture`
            // compares against it, and it is called from inside the creation that sets it.
            .blank = .{ .texture = .none, .uv = .{}, .size_px = .{} },
            .slots = slots,
            .mapped_vertices = .empty,
            .view = .{ .camera = .{ .viewport = .init(0, 0, 1, 1) } },
            .recording = false,
            .frame = null,
            .stats = .{},
            .last_stats = .{},
            .view_generation = 0,
        };
        errdefer self.textures.deinit(gpa, device);

        self.blank = try self.createBlank();
        return self;
    }

    /// Releases everything.
    ///
    /// **Without waiting.** A renderer is destroyed before the device it borrows, often with
    /// the last frames still on the GPU. Destroying what they use is legal: the device keeps
    /// each object until the work that could use it has finished, and its own teardown waits
    /// for that (`rhi.md` §3). Idling the device here would only hide a lifetime bug.
    pub fn deinit(self: *Self) void {
        if (self.glyph_pages) |*g| {
            for (g.staging) |st| if (!st.buffer.isNone()) self.device.destroyBuffer(st.buffer);
            self.gpa.free(g.staging);
            g.draw.deinit(self.device);
            self.device.destroyTexture(g.texture);
            g.cache.deinit();
        }
        for (self.slots) |*slot| {
            for (slot.buffers.items) |buffer| {
                self.device.destroyBuffer(buffer.upload);
                if (!buffer.device.isNone()) self.device.destroyBuffer(buffer.device);
            }
            slot.buffers.deinit(self.gpa);
        }
        self.gpa.free(self.slots);
        self.mapped_vertices.deinit(self.gpa);

        self.batcher.deinit(self.gpa);
        self.views.deinit(self.gpa);
        {
            var it = self.atlases.iterator();
            while (it.next()) |entry| entry.value.packer.deinit(self.gpa);
            self.atlases.deinit(self.gpa);
        }
        self.textures.deinit(self.gpa, self.device);

        self.device.destroyBuffer(self.indices);
        for (self.pipelines) |p| self.device.destroyRenderPipeline(p);
        self.device.destroyPipelineLayout(self.pipeline_layout);
        self.device.destroyBindGroupLayout(self.group_layout);
        if (!self.fragment_shader.eql(self.vertex_shader)) self.device.destroyShaderModule(self.fragment_shader);
        self.device.destroyShaderModule(self.vertex_shader);
        self.* = undefined;
    }

    // -- resources -------------------------------------------------------------------

    /// Upload a decoded image and get back a handle a game can hold.
    pub fn createTexture(
        self: *Self,
        image: asset.Image,
        options: texture_mod.TextureOptions,
    ) Error!TextureHandle {
        const caps = self.device.capabilities();
        // The image came from a file, so the size is checked rather than asserted.
        if (image.width > caps.max_texture_dimension or image.height > caps.max_texture_dimension) {
            log.warn("texture '{s}' is {d}x{d}, larger than the device's {d}", .{
                options.label, image.width, image.height, caps.max_texture_dimension,
            });
            return error.TextureTooLarge;
        }

        const size: Extent2D = .{ .width = image.width, .height = image.height };
        if (!options.mipmaps) {
            const handle = try self.createEmptyTexture(size, options, 1);
            errdefer self.destroyTexture(handle);
            try self.uploadRegion(handle, image, .{});
            return handle;
        }

        // A chain of nothing has no level 0. The single-level path lets the device refuse an
        // empty size; this one has to say so before `asset.mips` asserts it.
        if (size.isEmpty()) return error.InvalidDescriptor;
        var chain = try asset.mips.generate(self.gpa, image, options.color_space);
        defer chain.deinit(self.gpa);
        return self.createTextureFromChain(chain, options);
    }

    /// Uploads a chain made by `asset.mips.generate` in `options.color_space`, every level:
    /// `createTexture`'s second half, and the texture loader's finish (`background.md` §7).
    /// The chain stays the caller's.
    pub fn createTextureFromChain(
        self: *Self,
        chain: asset.MipChain,
        options: texture_mod.TextureOptions,
    ) Error!TextureHandle {
        const base = chain.level(0);
        const caps = self.device.capabilities();
        if (base.width > caps.max_texture_dimension or base.height > caps.max_texture_dimension) {
            log.warn("texture '{s}' is {d}x{d}, larger than the device's {d}", .{
                options.label, base.width, base.height, caps.max_texture_dimension,
            });
            return error.TextureTooLarge;
        }
        const handle = try self.createEmptyTexture(.{ .width = base.width, .height = base.height }, options, chain.levelCount());
        errdefer self.destroyTexture(handle);
        try self.uploadChain(handle, chain);
        return handle;
    }

    /// The handle stops resolving immediately; the device keeps the GPU objects until the
    /// work that could use them has finished (`texture.Pool`). Legal with frames in flight,
    /// which is where a hot reload replaces a texture.
    pub fn destroyTexture(self: *Self, handle: TextureHandle) void {
        // The blank texture is the renderer's, not the caller's. Refused rather than
        // asserted: the caller is a game today and a mod from M7, and destroying it would
        // break every other consumer's panels rather than only the one that asked.
        if (handle.eql(self.blank.texture)) {
            log.warn("refusing to destroy the renderer's own blank texture", .{});
            return;
        }
        _ = self.textures.destroy(self.device, handle);
    }

    /// A region of solid white the renderer owns, for drawing filled rectangles: panels,
    /// outlines, bars, and everything the UI's draw list calls a `rect`.
    ///
    /// Engine-owned rather than content, the same category as ADR-0019's built-in shaders.
    /// A game may still draw a filled rectangle from its own sheet and nothing stops it;
    /// this exists so that no game *has* to — `samples/sandbox` and `samples/room` had each
    /// written the identical eight-pixel image, upload and inset by hand.
    ///
    /// It is the middle of a larger patch rather than the whole of a one-pixel texture, so
    /// that a filtered sample straying off the rectangle's edge lands on more white instead
    /// of on the clamp boundary.
    pub fn blankRegion(self: *const Self) Region {
        return self.blank;
    }

    pub fn textureSize(self: *Self, handle: TextureHandle) ?Extent2D {
        const state = self.textures.get(handle) orelse return null;
        return .{ .width = state.width, .height = state.height };
    }

    /// The whole texture, addressed as a `Region`.
    ///
    /// So that a game can pass a standalone texture wherever a packed one is expected —
    /// a font, for instance — and moving that image into an atlas later changes the
    /// creation call and nothing else.
    pub fn textureRegion(self: *Self, handle: TextureHandle) ?Region {
        const size = self.textureSize(handle) orelse return null;
        return .whole(handle, size);
    }

    // -- atlases ---------------------------------------------------------------------

    /// An empty atlas of `size` pixels, cleared to transparent.
    ///
    /// The atlas owns a texture of its own, destroyed with it. Nothing is drawn from an
    /// empty atlas, so the clear is not decoration: an uninitialised texture samples as
    /// noise, and the padding between packed images is sampled all the time.
    pub fn createAtlas(self: *Self, size: Extent2D, options: AtlasOptions) Error!AtlasHandle {
        const caps = self.device.capabilities();
        // An atlas size is a number a game or a mod chose, so it is checked and refused.
        if (size.isEmpty() or
            size.width > caps.max_texture_dimension or
            size.height > caps.max_texture_dimension)
        {
            log.warn("atlas '{s}' is {d}x{d}, which the device cannot hold (max {d})", .{
                options.label, size.width, size.height, caps.max_texture_dimension,
            });
            return error.TextureTooLarge;
        }

        // One level: an atlas changes region by region, and a chain would be stale after
        // every `add`.
        const handle = try self.createEmptyTexture(size, .{
            .filter = options.filter,
            .wrap = options.wrap,
            .label = options.label,
        }, 1);
        errdefer self.destroyTexture(handle);
        try self.clearTexture(handle, size);

        return self.atlases.add(self.gpa, .{
            .texture = handle,
            .size = size,
            .packer = .init(size, options.padding),
        });
    }

    /// Packs `image` into `atlas` and returns where it landed.
    ///
    /// `error.AtlasFull` is a **normal** answer — the caller makes another atlas — and is
    /// deliberately distinct from `error.RegionTooLarge`, which no atlas of this size will
    /// ever accept.
    ///
    /// Callable whenever a game may call the renderer, with frames in flight or without. The
    /// copy is submitted on its own and not waited for (`submitCopies`), and the images the
    /// atlas already holds are kept.
    ///
    /// **A failure takes nothing.** The space is claimed only once the upload has been
    /// submitted, so no region is published for pixels that never arrived, and the next
    /// image lands where this one would have.
    pub fn atlasAdd(self: *Self, handle: AtlasHandle, image: asset.Image) Error!Region {
        const state = self.atlases.get(handle) orelse return error.InvalidAtlas;
        if (self.textures.get(state.texture) == null) return error.InvalidTexture;

        const found = try state.packer.fit(self.gpa, image.width, image.height);
        const at = found.placement;
        try self.uploadRegion(state.texture, image, .{ .x = at.x, .y = at.y });
        state.packer.commit(found);

        const whole: Region = .whole(state.texture, state.size);
        return whole.sub(at.x, at.y, image.width, image.height);
    }

    /// The atlas as one region, which is how a font packed whole into one is addressed.
    pub fn atlasRegion(self: *Self, handle: AtlasHandle) ?Region {
        const state = self.atlases.get(handle) orelse return null;
        return .whole(state.texture, state.size);
    }

    pub fn atlasTexture(self: *Self, handle: AtlasHandle) ?TextureHandle {
        const state = self.atlases.get(handle) orelse return null;
        return state.texture;
    }

    /// The fraction of the atlas the packed images occupy. A diagnostic: it is the number
    /// that tells you an atlas is the wrong size.
    pub fn atlasFill(self: *Self, handle: AtlasHandle) ?f32 {
        const state = self.atlases.get(handle) orelse return null;
        return state.packer.fill();
    }

    /// Destroys the atlas and the texture it owns. Regions handed out from it stop
    /// resolving with it, because they name that texture (I1).
    pub fn destroyAtlas(self: *Self, handle: AtlasHandle) void {
        const state = self.atlases.get(handle) orelse return;
        self.destroyTexture(state.texture);
        state.packer.deinit(self.gpa);
        _ = self.atlases.remove(handle);
    }

    /// The texture, sampler and bind group, with no pixels written yet.
    ///
    /// Shared by `createTexture` and `createAtlas` so that a texture is built one way.
    fn createEmptyTexture(
        self: *Self,
        size: Extent2D,
        options: texture_mod.TextureOptions,
        mip_levels: u32,
    ) Error!TextureHandle {
        const gpu = try self.device.createTexture(.{
            .label = options.label,
            .size = .{ .width = size.width, .height = size.height },
            // An sRGB colour is sampled through an `_srgb` format, matching the surface, so
            // sampling returns linear light and the write encodes back. Linear data is read
            // as the numbers it stores (`meshes.md` §4.1).
            .format = switch (options.color_space) {
                .srgb => .rgba8_unorm_srgb,
                .linear => .rgba8_unorm,
            },
            .usage = .{ .sampled = true, .copy_dst = true },
            .mip_levels = mip_levels,
        });
        errdefer self.device.destroyTexture(gpu);

        const filter: rhi.resource.FilterMode = switch (options.filter) {
            .nearest => .nearest,
            .linear => .linear,
        };
        const address: rhi.resource.AddressMode = switch (options.wrap) {
            .clamp => .clamp_to_edge,
            .repeat => .repeat,
            .mirror => .mirror_repeat,
        };
        const sampler = try self.device.createSampler(.{
            .label = options.label,
            .min_filter = filter,
            .mag_filter = filter,
            // Between levels as within one. Irrelevant to a single level, so left alone there.
            .mip_filter = if (mip_levels > 1) filter else .nearest,
            .address_u = address,
            .address_v = address,
        });
        errdefer self.device.destroySampler(sampler);

        const group = try self.device.createBindGroup(.{
            .label = options.label,
            .layout = self.group_layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = gpu } },
                .{ .binding = 1, .resource = .{ .sampler = sampler } },
            },
        });
        errdefer self.device.destroyBindGroup(group);

        return self.textures.add(self.gpa, .{
            .gpu = gpu,
            .group = group,
            .sampler = sampler,
            .width = size.width,
            .height = size.height,
        });
    }

    /// Writes `image` into the texture at `origin`.
    ///
    /// A whole-texture upload is this with the default origin, and packing into an atlas
    /// is this with a computed one — one path, so an atlas cannot drift from a texture in
    /// how its pixels get there.
    fn uploadRegion(
        self: *Self,
        handle: TextureHandle,
        image: asset.Image,
        origin: rhi.Origin2D,
    ) Error!void {
        const staging = try self.device.createBuffer(.{
            .label = "render2d texture staging",
            .size = image.byteSize(),
            .usage = .{ .copy_src = true },
            .memory = .upload,
        });
        defer self.device.destroyBuffer(staging);

        {
            const bytes = try self.device.mapBuffer(staging);
            defer self.device.unmapBuffer(staging);
            @memcpy(bytes[0..image.byteSize()], image.pixels);
        }

        try self.submitCopies(handle, staging, &.{.{
            .origin = origin,
            .size = .{ .width = image.width, .height = image.height },
        }});
    }

    /// Writes every level of `chain` into a texture created with that many levels: one
    /// staging buffer holding the chain as `asset.mips` packed it, and one copy per level.
    fn uploadChain(self: *Self, handle: TextureHandle, chain: asset.MipChain) Error!void {
        const staging = try self.device.createBuffer(.{
            .label = "render2d mip chain staging",
            .size = chain.bytes.len,
            .usage = .{ .copy_src = true },
            .memory = .upload,
        });
        defer self.device.destroyBuffer(staging);

        {
            const bytes = try self.device.mapBuffer(staging);
            defer self.device.unmapBuffer(staging);
            @memcpy(bytes[0..chain.bytes.len], chain.bytes);
        }

        // A texture is at most 32 levels, so the copies fit on the stack.
        var copies: [32]LevelCopy = undefined;
        for (chain.levels, 0..) |level, i| copies[i] = .{
            .offset = level.offset,
            .level = @intCast(i),
            .size = .{ .width = level.width, .height = level.height },
        };
        try self.submitCopies(handle, staging, copies[0..chain.levels.len]);
    }

    /// Records and submits copies from `staging` into the texture, one recording between
    /// two barriers, and does not wait.
    ///
    /// **Asynchronous, and its callers destroy the staging buffer straight afterwards.** That
    /// is legal with or without frames in flight: the device keeps a destroyed buffer until
    /// every recording begun before the destroy has finished (`rhi.md` §3), and this copy is
    /// one of them. Being outside a frame says nothing about whether the GPU is idle, and a
    /// device-wide wait in every texture load would hide a lifetime bug rather than fix one.
    ///
    /// The first barrier declares the state the texture is tracked in, not `undefined`.
    /// `undefined` tells a backend the contents may be discarded, which is true of a new
    /// texture and false of an atlas with images already in it. The tracked state moves
    /// only once the copy has been submitted.
    /// One region of `staging`, at `offset`, into one level of a texture.
    const LevelCopy = struct {
        offset: u64 = 0,
        level: u32 = 0,
        origin: rhi.Origin2D = .{},
        size: Extent2D,
    };

    fn submitCopies(
        self: *Self,
        handle: TextureHandle,
        staging: rhi.BufferHandle,
        copies: []const LevelCopy,
    ) Error!void {
        const state = self.textures.get(handle) orelse return error.InvalidTexture;

        const cmd = try self.device.beginCommandBuffer();
        try cmd.textureBarrier(&.{.{ .texture = state.gpu, .from = state.state, .to = .copy_dst }});
        for (copies) |copy| try cmd.copyBufferToTexture(.{
            .src = staging,
            .src_offset = copy.offset,
            .dst = state.gpu,
            .dst_mip_level = copy.level,
            .dst_origin = copy.origin,
            .size = .{ .width = copy.size.width, .height = copy.size.height },
        });
        try cmd.textureBarrier(&.{.{ .texture = state.gpu, .from = .copy_dst, .to = .shader_read }});
        try cmd.submit();
        state.state = .shader_read;
    }

    /// Fills a whole texture with transparent black.
    ///
    /// Through a zeroed staging buffer rather than a render pass, which would need
    /// `render_target` usage and a pipeline for something that happens once per atlas.
    /// The buffer is the atlas's full size — four megabytes for 1024 squared — and is
    /// destroyed as soon as the copy is submitted.
    fn clearTexture(self: *Self, handle: TextureHandle, size: Extent2D) Error!void {
        const bytes_needed = @as(u64, size.width) * size.height * asset.Image.channels;
        const staging = try self.device.createBuffer(.{
            .label = "render2d atlas clear",
            .size = bytes_needed,
            .usage = .{ .copy_src = true },
            .memory = .upload,
        });
        defer self.device.destroyBuffer(staging);

        {
            const bytes = try self.device.mapBuffer(staging);
            defer self.device.unmapBuffer(staging);
            @memset(bytes[0..@intCast(bytes_needed)], 0);
        }

        try self.submitCopies(handle, staging, &.{.{ .size = size }});
    }

    // -- the frame -------------------------------------------------------------------

    /// Starts a frame's draw list. Called by the game, before any `drawSprite`.
    ///
    /// Fills views 0 and 1 — `world` from the camera, `screen` from the same rectangle in
    /// points — and selects `world`. A game that never mentions views therefore behaves
    /// exactly as it did before there were any.
    pub fn begin(self: *Self, view: FrameView) Error!void {
        try view.camera.validate();
        self.view_generation +%= 1;
        if (self.view_generation == 0) self.view_generation = 1;
        self.view = view;

        self.views.clearRetainingCapacity();
        try self.views.append(self.gpa, try view_mod.View.resolve(
            .{ .camera = view.camera },
            view.pixel_scale,
        ));
        // The screen view spans the camera's own viewport, so a screen point is a point in
        // the same space the mouse is reported in — which is what makes a HUD placeable
        // without any conversion at all.
        try self.views.append(self.gpa, try view_mod.View.resolve(
            .{ .screen = view.camera.viewport },
            view.pixel_scale,
        ));
        self.current_view = .world;
        self.current_clip = null;

        self.batcher.reset();
        self.planned_items = null;
        self.stats = .{};
        if (self.glyph_pages) |*g| g.cache.beginFrame();
        self.recording = true;
    }

    // -- glyph pages -----------------------------------------------------------------

    /// Where a glyph of `font` at `pixel_size` is in the glyph array, rasterizing it into a
    /// page on a miss (`text.md` §6, ADR-0095). Null when every page has been drawn from this
    /// frame and none has room: the glyph is dropped for this frame and counted. An entry
    /// with an empty placement draws nothing. Only between `begin` and `prepare`, which
    /// uploads what changed.
    pub fn glyph(self: *Self, font: glyphs_mod.FontRef, glyph_index: u16, pixel_size: u16) Error!?glyphs_mod.Entry {
        if (!self.recording) return error.NotRecording;
        const pages = try self.glyphPages();
        return pages.cache.lookup(font, glyph_index, pixel_size);
    }

    /// Where `glyph_index`'s distance field is in the glyph array, generated at
    /// `raster.distance_size` on a miss (`game-ui.md` §11.2). Null and empty as for `glyph`.
    pub fn glyphDistance(self: *Self, font: glyphs_mod.FontRef, glyph_index: u16) Error!?glyphs_mod.Entry {
        if (!self.recording) return error.NotRecording;
        const pages = try self.glyphPages();
        return pages.cache.lookupDistance(font, glyph_index);
    }

    /// Made on first need, so a game that never draws a scalable glyph holds no array.
    fn glyphPages(self: *Self) Error!*GlyphPages {
        if (self.glyph_pages) |*g| return g;
        var cache = try glyphs_mod.Cache.init(self.gpa, self.config.glyph_pages);
        errdefer cache.deinit();
        const texture = try self.device.createTexture(.{
            .label = "render2d glyph pages",
            .size = .{ .width = glyphs_mod.page_size, .height = glyphs_mod.page_size },
            .format = .r8_unorm,
            // `copy_src` so a page can be read back and compared with its shadow.
            .usage = .{ .sampled = true, .copy_dst = true, .copy_src = true },
            .kind = .d2_array,
            .layers = self.config.glyph_pages,
        });
        errdefer self.device.destroyTexture(texture);
        const draw = try GlyphDraw.init(self.device, texture);
        errdefer draw.deinit(self.device);
        const staging = try self.gpa.alloc(GlyphStaging, self.config.frames_in_flight);
        for (staging) |*st| st.* = .{};
        cache.beginFrame();
        self.glyph_pages = .{ .cache = cache, .texture = texture, .staging = staging, .draw = draw };
        return &self.glyph_pages.?;
    }

    /// Copies every page's changed rectangle from its shadow into the array, through this
    /// slot's staging buffer, before the frame's pass. Outside the submission window and in
    /// queue order after earlier frames' reads (ADR-0063). A rectangle is forgotten only once
    /// its copy is recorded, so a frame that fails here loses nothing.
    fn uploadGlyphs(self: *Self, cmd: *rhi.CommandBuffer, slot_index: u32) Error!void {
        const g: *GlyphPages = if (self.glyph_pages) |*pages| pages else return;
        var total: u64 = 0;
        for (0..g.cache.pages.len) |i| if (g.cache.dirty(@intCast(i))) |r| {
            total = std.mem.alignForward(u64, total, 4) + @as(u64, r.width) * r.height;
        };
        if (total == 0) return;

        const st = &g.staging[slot_index];
        if (st.size < total) {
            const size = std.mem.alignForward(u64, total, 64 * 1024);
            const buffer = try self.device.createBuffer(.{
                .label = "render2d glyph staging",
                .size = size,
                .usage = .{ .copy_src = true },
                .memory = .upload,
            });
            if (!st.buffer.isNone()) self.device.destroyBuffer(st.buffer);
            st.* = .{ .buffer = buffer, .size = size };
        }
        {
            const bytes = try self.device.mapBuffer(st.buffer);
            defer self.device.unmapBuffer(st.buffer);
            var at: u64 = 0;
            for (0..g.cache.pages.len) |i| if (g.cache.dirty(@intCast(i))) |r| {
                at = std.mem.alignForward(u64, at, 4);
                const page = g.cache.layer(@intCast(i));
                for (0..r.height) |row| {
                    const src = (r.y + row) * glyphs_mod.page_size + r.x;
                    @memcpy(bytes[@intCast(at + row * r.width)..][0..r.width], page[src..][0..r.width]);
                }
                at += @as(u64, r.width) * r.height;
            };
        }

        try cmd.textureBarrier(&.{.{ .texture = g.texture, .from = g.state, .to = .copy_dst }});
        var at: u64 = 0;
        for (0..g.cache.pages.len) |i| if (g.cache.dirty(@intCast(i))) |r| {
            at = std.mem.alignForward(u64, at, 4);
            try cmd.copyBufferToTexture(.{
                .src = st.buffer,
                .src_offset = at,
                .dst = g.texture,
                .dst_layer = @intCast(i),
                .dst_origin = .{ .x = r.x, .y = r.y },
                .size = .{ .width = r.width, .height = r.height },
            });
            at += @as(u64, r.width) * r.height;
        };
        try cmd.textureBarrier(&.{.{ .texture = g.texture, .from = .copy_dst, .to = .shader_read }});
        g.state = .shader_read;
        for (0..g.cache.pages.len) |i| g.cache.clearDirty(@intCast(i));
    }

    /// The generation attached to views issued by the current frame. The ABI uses this
    /// instead of an engine frame counter because a host may begin the renderer more than
    /// once per engine frame.
    pub fn viewGeneration(self: *const Self) u32 {
        return self.view_generation;
    }

    /// Adds a space for this frame and returns its id.
    ///
    /// The id is valid until the next `begin`, which is the only lifetime that makes sense
    /// for something derived from this frame's camera and window size. Views are ordered
    /// by id, so a view added later draws over one added earlier (`batch.zig`).
    pub fn addView(self: *Self, desc: ViewDesc) Error!ViewId {
        if (!self.recording) return error.NotRecording;
        if (self.views.items.len >= view_mod.max_views) return error.TooManyViews;

        const resolved = try view_mod.View.resolve(desc, self.view.pixel_scale);
        const id: ViewId = .fromIndex(self.views.items.len);
        try self.views.append(self.gpa, resolved);
        return id;
    }

    /// Selects the space subsequent draws are recorded in.
    ///
    /// Renderer state rather than a parameter on every draw: this changes per screenful,
    /// not per sprite, and a HUD is one call followed by a hundred draws. It resets to
    /// `world` with `begin`, which is the only place it could go stale.
    pub fn setView(self: *Self, id: ViewId) Error!void {
        if (!self.recording) return error.NotRecording;
        if (id.index() >= self.views.items.len) return error.InvalidView;
        self.current_view = id;
    }

    pub fn currentView(self: *const Self) ViewId {
        return self.current_view;
    }

    /// Clips subsequent draws to `rect`, or to nothing at all with `null`.
    ///
    /// **In screen points**, the same space `ViewId.screen` uses and the same space the
    /// mouse is reported in, converted to framebuffer pixels by the recorder — which is the
    /// only place that knows the pixel scale. Every other public rectangle in `render2d` is
    /// in points, and one API in pixels would put a scale factor at the call site.
    ///
    /// A scissor is a property of the render target rather than of a space, so a clip set
    /// while drawing in the world view still names a rectangle of the window. It is
    /// intersected with the view's viewport when recorded, so it can never reach outside
    /// what the frame is allowed to touch.
    ///
    /// A batch cannot span a clip change, so this costs one draw call per change — the
    /// number a person tuning a frame is already reading, which is why `Stats` gains
    /// nothing for it.
    pub fn setClip(self: *Self, rect: ?core.math.Rect) Error!void {
        if (!self.recording) return error.NotRecording;
        self.current_clip = if (rect) |r| sanitizeClip(r) else null;
    }

    pub fn currentClip(self: *const Self) ?core.math.Rect {
        return self.current_clip;
    }

    /// A clip may come from a content-driven layout and, from M7, from a mod, so a
    /// non-finite component is **rejected rather than asserted on** (CLAUDE.md §7). It
    /// collapses to an empty rectangle, which draws nothing — a failure that is visible
    /// immediately rather than one that leaks a panel over the rest of the screen.
    fn sanitizeClip(r: core.math.Rect) core.math.Rect {
        if (!std.math.isFinite(r.x) or !std.math.isFinite(r.y) or
            !std.math.isFinite(r.w) or !std.math.isFinite(r.h))
        {
            log.warn("clip rectangle is not finite; clipping everything away instead", .{});
            return .{};
        }
        return .init(r.x, r.y, @max(0, r.w), @max(0, r.h));
    }

    /// Which way `+y` points in a view. `.up` for anything the frame does not have, which
    /// cannot happen — `setView` refuses an unknown id — but is answered rather than
    /// asserted because the alternative is an out-of-bounds read.
    fn viewAxis(self: *const Self, id: ViewId) view_mod.YAxis {
        if (id.index() >= self.views.items.len) return .up;
        return self.views.items[id.index()].y_axis;
    }

    /// The rectangle of a view's space that it displays. Empty for anything the frame does
    /// not have, which culls everything rather than reading past the table — same
    /// reasoning as `viewAxis`, and `setView` already makes it unreachable.
    fn viewVisible(self: *const Self, id: ViewId) core.math.Rect {
        if (id.index() >= self.views.items.len) return .{};
        return self.views.items[id.index()].visible;
    }

    /// Appends one sprite to this frame's draw list. No GPU work happens here.
    pub fn drawSprite(self: *Self, sprite: Sprite) Error!void {
        if (!self.recording) return error.NotRecording;
        // Validated at submission rather than at draw time, so a stale handle is a clean
        // error at the call site that caused it — the payoff of I1.
        if (self.textures.get(sprite.texture) == null) return error.InvalidTexture;
        try self.batcher.add(self.gpa, sprite, self.current_view, self.current_clip);
    }

    /// Appends one string's glyphs to this frame's draw list.
    ///
    /// A glyph is a sprite, so this is a loop over `drawSprite`'s work and nothing more —
    /// same batcher, same sort key, same draw call. Text and sprites in one layer from one
    /// atlas cost one draw call, which is not a special case here but a consequence of
    /// there being no separate text path to make one.
    ///
    /// The bytes are untrusted and are never asserted on: invalid UTF-8 and codepoints the
    /// font lacks draw the substitution glyph (`text.Layout`).
    pub fn drawText(
        self: *Self,
        font: BitmapFont,
        string: []const u8,
        options: TextOptions,
    ) Error!void {
        if (!self.recording) return error.NotRecording;
        // Checked once, not once per glyph: every glyph comes from the same texture, and a
        // thousand-character line should not pay for a thousand lookups.
        if (self.textures.get(font.glyphs.texture) == null) return error.InvalidTexture;

        const y_axis = self.viewAxis(self.current_view);
        var layout: text_mod.Layout = .initIn(font, string, options, y_axis);
        while (layout.next()) |placed| {
            const region = placed.region orelse continue;
            try self.batcher.add(self.gpa, .{
                .texture = region.texture,
                .position = placed.position,
                .size = placed.size,
                .uv = region.uv,
                // Top-left, because that is where `TextOptions.position` is measured
                // from — which is `origin.y = 1` in a Y-up space and `0` in a Y-down one,
                // since `origin` is normalised against the space's own direction.
                .origin = .init(0, switch (y_axis) {
                    .up => 1,
                    .down => 0,
                }),
                .tint = options.tint,
                .layer = options.layer,
                .blend = options.blend,
            }, self.current_view, self.current_clip);
            self.stats.glyphs += 1;
        }
    }

    /// Appends one string of scalable text to this frame's draw list (`text.md` §7).
    ///
    /// `face.font` is resolved in `assets`, the registry holding it: the renderer holds no
    /// registry of its own. Each glyph is looked up in the glyph pages, rasterized on a miss,
    /// and drawn by the `glyph` pipeline as a quad with the sprite's vertex, so it sorts like
    /// any sprite, by view, layer and submission. A run of scalable text is one batch; a
    /// sprite between two runs breaks it, as a texture change does. A glyph with no outline
    /// advances and draws nothing, and a glyph the pages had to drop this frame is skipped
    /// and counted (`Stats.glyphs_dropped`).
    ///
    /// A codepoint the face's font lacks is drawn from the first of `face.fallbacks` that has
    /// it (ADR-0100), each font's glyphs keyed in the pages by its own handle.
    ///
    /// The bytes are untrusted and are never asserted on, as for `drawText`.
    pub fn drawFaceText(
        self: *Self,
        assets: *asset.Registry,
        face: text_mod.Face,
        string: []const u8,
        options: TextOptions,
    ) Error!void {
        if (!self.recording) return error.NotRecording;
        const fonts = resolveFace(assets, face) orelse return error.InvalidFont;
        return self.drawGlyphs(&fonts, face.pixel_size, string, options);
    }

    /// `drawFaceText` once its font is resolved: what the unit tests drive, since `render2d`
    /// is not granted the modules a registry needs.
    fn drawGlyphs(self: *Self, fonts: *const ResolvedFace, pixel_size: u16, string: []const u8, options: TextOptions) Error!void {
        if (!self.recording) return error.NotRecording;
        // Before any glyph, so a refused string draws nothing rather than part of itself.
        if (pixel_size < glyphs_mod.min_pixel_size or pixel_size > glyphs_mod.max_pixel_size) return error.InvalidPixelSize;

        const y_axis = self.viewAxis(self.current_view);
        const page: f32 = @floatFromInt(glyphs_mod.page_size);
        const distance = options.distance or pixel_size > self.config.distance_above;
        // A field's texel, in face pixels at this size.
        const magnify = @as(f32, @floatFromInt(pixel_size)) / @as(f32, @floatFromInt(asset.raster.distance_size));
        const down: f32 = switch (y_axis) {
            .up => -1,
            .down => 1,
        };
        var layout: text_mod.FaceLayout = .initIn(fonts.fonts(), pixel_size, string, options, y_axis);
        while (layout.next()) |placed| {
            if (placed.placement.texels() == 0) continue;
            const font = fonts.refs[placed.font];
            const entry = (if (distance)
                try self.glyphDistance(font, placed.glyph)
            else
                try self.glyph(font, placed.glyph, pixel_size)) orelse continue;
            if (!distance) std.debug.assert(std.meta.eql(entry.placement, placed.placement));
            // The coverage box the walk placed is at this size; a field is at its base size, so
            // its quad is its own box magnified about the same pen and baseline.
            const position: core.math.Vec2, const size: core.math.Vec2 = if (distance) blk: {
                const s = options.scale;
                const pen_x = placed.position.x - @as(f32, @floatFromInt(placed.placement.left)) * s;
                const baseline = placed.position.y - down * @as(f32, @floatFromInt(placed.placement.top)) * s;
                const field = entry.placement;
                break :blk .{
                    .init(pen_x + @as(f32, @floatFromInt(field.left)) * magnify * s, baseline + down * @as(f32, @floatFromInt(field.top)) * magnify * s),
                    .init(@as(f32, @floatFromInt(field.width)) * magnify * s, @as(f32, @floatFromInt(field.height)) * magnify * s),
                };
            } else .{ placed.position, placed.size };
            try self.batcher.addItem(self.gpa, .{
                .sprite = .{
                    .texture = .none,
                    .position = position,
                    .size = size,
                    // The page is the whole-number part of `u`; a cell's padding keeps its
                    // coverage strictly inside the page, so `u` never reaches the next one.
                    .uv = .{
                        .x = @as(f32, @floatFromInt(entry.layer)) + @as(f32, @floatFromInt(entry.x)) / page,
                        .y = @as(f32, @floatFromInt(entry.y)) / page,
                        .w = @as(f32, @floatFromInt(entry.placement.width)) / page,
                        .h = @as(f32, @floatFromInt(entry.placement.height)) / page,
                    },
                    .origin = .init(0, switch (y_axis) {
                        .up => 1,
                        .down => 0,
                    }),
                    .tint = options.tint,
                    .layer = options.layer,
                    .blend = options.blend,
                },
                .view = self.current_view,
                .clip = self.current_clip,
                .pipeline = if (distance) .glyph_sdf else .glyph,
            });
            self.stats.glyphs += 1;
        }
    }

    /// Appends one layer of a tilemap to this frame's draw list, culled to the current view.
    ///
    /// A tile is a sprite, so this is `drawText`'s shape again: a loop over a pure iterator,
    /// the same batcher, the same sort key. A layer is one texture at one sort layer and is
    /// therefore **one batch**, whatever its size — and because the iterator is culled first,
    /// what it costs is the screenful rather than the map (`tilemap.zig`).
    ///
    /// **The space is the current view, not a parameter**, exactly as it is for every other
    /// draw. `setView` is how the renderer has always been told which space to record in, and
    /// a per-call view argument on one entry point out of three is the kind of inconsistency
    /// that a frozen ABI makes permanent (CLAUDE.md §7).
    ///
    /// The layer is untrusted — every field of it can come from a content file — so a layer
    /// that could not be drawn anywhere is refused, while a tile id the sheet does not have
    /// simply draws nothing.
    pub fn drawTilemap(self: *Self, layer: TilemapLayer) Error!void {
        if (!self.recording) return error.NotRecording;
        // Once, not once per tile: every tile in a layer is from the same texture, and a
        // ten-thousand-cell map should not pay for ten thousand lookups.
        if (self.textures.get(layer.tiles.texture) == null) return error.InvalidTexture;

        const id = self.current_view;
        var tiles: tilemap_mod.Tiles = try .init(layer, self.viewVisible(id));
        while (tiles.next()) |tile| {
            try self.batcher.add(self.gpa, tile, id, self.current_clip);
            self.stats.tiles += 1;
        }
    }

    /// Orders the frame's draws and works out its draw calls: the first half of `prepare`,
    /// callable on its own so that `app` can time the two halves apart
    /// (`jobs-and-threading.md` §8).
    ///
    /// Never required: `prepare` plans itself if this was not called, or if anything was
    /// drawn after it was.
    pub fn plan(self: *Self) Error!void {
        try self.batcher.plan(self.gpa);
        self.planned_items = self.batcher.count();
    }

    /// Sorts, writes vertices, and records any copies the memory model needs.
    ///
    /// Called by `app`, not by the game: it takes a command buffer, and a game that could
    /// reach one would be reaching the RHI (CLAUDE.md §4.2).
    pub fn prepare(self: *Self, cmd: *rhi.CommandBuffer, frame: rhi.FrameContext) Error!void {
        self.frame = frame;

        const planned = if (self.planned_items) |n| n == self.batcher.count() else false;
        if (!planned) try self.plan();
        self.planned_items = null;

        const slot = &self.slots[frame.slot];
        const needed = self.batcher.bufferCount();
        while (slot.buffers.items.len < needed) {
            try slot.buffers.append(self.gpa, try self.createSlotBuffer(frame.slot));
        }

        const quads_per_buffer = self.config.quads_per_buffer;
        const written_quads = self.batcher.count();

        // Map on the calling thread before the split and unmap there after the join. A
        // worker only sees ordinary disjoint memory; it never calls the RHI. Mapped per
        // frame rather than persistently so validation rule 3 still checks the slot ring.
        self.mapped_vertices.clearRetainingCapacity();
        try self.mapped_vertices.ensureTotalCapacity(self.gpa, needed);
        var mapped: u32 = 0;
        {
            defer {
                for (slot.buffers.items[0..mapped]) |buffer| {
                    self.device.unmapBuffer(buffer.upload);
                }
                self.mapped_vertices.clearRetainingCapacity();
            }

            for (slot.buffers.items[0..needed], 0..) |buffer, i| {
                const first = @as(u32, @intCast(i)) * quads_per_buffer;
                const count = @min(quads_per_buffer, written_quads - first);
                const bytes = try self.device.mapBuffer(buffer.upload);
                mapped += 1;
                const aligned: []align(@alignOf(Vertex)) u8 = @alignCast(bytes);
                const vertices = std.mem.bytesAsSlice(Vertex, aligned);
                self.mapped_vertices.appendAssumeCapacity(
                    vertices[0 .. count * sprite_mod.vertices_per_quad],
                );
            }

            const write: VertexWrite = .{
                .items = self.batcher.items.items,
                .order = self.batcher.order.items,
                .buffers = self.mapped_vertices.items,
                .views = self.views.items,
                .quads_per_buffer = quads_per_buffer,
            };
            self.config.jobs.forChunks(written_quads, vertex_grain, &write, VertexWrite.chunk);
        }

        if (!self.unified and needed > 0) {
            try self.recordUploads(cmd, slot, needed);
        }

        self.stats.sprites = self.batcher.count();
        self.stats.batches = @intCast(self.batcher.batches.items.len);
        self.stats.buffers_used = needed;
        self.stats.vertices = written_quads * sprite_mod.vertices_per_quad;
        self.stats.vertex_bytes = self.stats.vertices * @sizeOf(Vertex);
        self.stats.textures_resident = self.textures.count();
        self.stats.views = @intCast(self.views.items.len);

        try self.uploadGlyphs(cmd, frame.slot);
        if (self.glyph_pages) |*g| {
            self.stats.glyph_pages_used = g.cache.pagesUsed();
            self.stats.glyphs_rasterized = g.cache.counters.rasterized;
            self.stats.glyph_evictions = g.cache.counters.evictions;
            self.stats.glyphs_dropped = g.cache.counters.dropped;
        }
    }

    /// Emits the draw calls. Called by `app`, into the pass it opened.
    pub fn record(self: *Self, pass: *rhi.RenderPass) Error!void {
        defer {
            self.recording = false;
            self.last_stats = self.stats;
        }
        if (self.batcher.batches.items.len == 0) return;

        const frame = self.frame orelse return error.NotRecording;
        const slot = &self.slots[frame.slot];

        var bound_pipeline: ?rhi.RenderPipelineHandle = null;
        var bound_group: ?rhi.BindGroupHandle = null;
        var bound_buffer: ?u32 = null;
        var bound_view: ?ViewId = null;
        var bound_clip: ?core.math.Rect = null;
        // A `?Rect` cannot say "nothing bound yet" on its own, since `null` already means
        // "no clip". The first batch of every frame therefore sets the scissor explicitly
        // rather than inheriting whatever the pass began with.
        var clip_bound = false;

        for (self.batcher.batches.items) |item| {
            const group: rhi.BindGroupHandle, const pipeline: rhi.RenderPipelineHandle = switch (item.pipeline) {
                .sprite => .{
                    (self.textures.get(item.texture) orelse continue).group,
                    self.pipelines[@intFromEnum(item.blend)],
                },
                // A glyph batch exists only once `glyph` has made the pages.
                .glyph => if (self.glyph_pages) |*g| .{ g.draw.group, g.draw.pipelines[@intFromEnum(item.blend)] } else continue,
                .glyph_sdf => if (self.glyph_pages) |*g| .{ g.draw.group, g.draw.sdf_pipelines[@intFromEnum(item.blend)] } else continue,
            };
            // Batches are grouped by view (`batch.zig`), so this changes a handful of
            // times a frame at most. A view whose id the frame no longer has cannot occur
            // — `setView` refused it — but the lookup is bounded rather than trusted.
            const view = if (item.view.index() < self.views.items.len)
                self.views.items[item.view.index()]
            else
                continue;

            const view_changed = bound_view == null or bound_view.? != item.view;
            if (view_changed) {
                pass.setViewport(view.viewport);
                bound_view = item.view;
            }

            // After the viewport, and re-sent when the view changes even if the rectangle
            // did not: the scissor is clamped to the viewport, so the same clip means a
            // different pixel rectangle in a different space.
            if (!clip_bound or view_changed or !batch_mod.clipEql(bound_clip, item.clip)) {
                pass.setScissor(self.scissorFor(view.viewport, item.clip));
                bound_clip = item.clip;
                clip_bound = true;
            }

            if (bound_pipeline == null or !bound_pipeline.?.eql(pipeline)) {
                pass.setPipeline(pipeline);
                bound_pipeline = pipeline;
                // Binding a pipeline invalidates inline constants when the layout differs
                // (`rhi.md` §9), so they are always re-set here rather than only when the
                // transform changed.
                pass.setInlineConstants(std.mem.asBytes(&view.view_projection));
            } else if (view_changed) {
                // Same pipeline, different space: the constants still have to change.
                pass.setInlineConstants(std.mem.asBytes(&view.view_projection));
            }
            // The glyph group is never a sprite's, so crossing between the two pipelines,
            // whose groups have different layouts, always binds the group again.
            if (bound_group == null or !bound_group.?.eql(group)) {
                pass.setBindGroup(0, group);
                bound_group = group;
            }
            if (bound_buffer == null or bound_buffer.? != item.buffer) {
                pass.setVertexBuffer(0, slot.buffers.items[item.buffer].vertexSource(), 0);
                pass.setIndexBuffer(self.indices, .uint32, 0);
                bound_buffer = item.buffer;
            }

            pass.drawIndexed(.{
                .index_count = item.quad_count * sprite_mod.indices_per_quad,
                .first_index = item.first_quad * sprite_mod.indices_per_quad,
            });
            self.stats.draw_calls += 1;
        }
    }

    /// The most recently completed frame's counters.
    pub fn frameStats(self: *const Self) Stats {
        return self.last_stats;
    }

    // -- internals -------------------------------------------------------------------

    /// A clip in screen points, resolved to framebuffer pixels and clamped to the viewport
    /// it will be applied inside. `null` is the viewport itself, which is what "no clip"
    /// means once a scissor has to be set to something.
    ///
    /// Clamping is not tidiness: a scissor reaching outside the render target is a
    /// validation error on Metal, and a clip rectangle is exactly the kind of number a
    /// content-driven layout gets slightly wrong.
    fn scissorFor(
        self: *const Self,
        viewport: rhi.command.Viewport,
        clip: ?core.math.Rect,
    ) rhi.command.ScissorRect {
        const left = viewport.x;
        const top = viewport.y;
        const right = viewport.x + viewport.width;
        const bottom = viewport.y + viewport.height;

        var x0 = left;
        var y0 = top;
        var x1 = right;
        var y1 = bottom;
        if (clip) |c| {
            const scale = self.view.pixel_scale;
            // Outward-rounded, so a rectangle on a half-pixel boundary keeps the pixel it
            // partly covers rather than clipping a column off its own edge.
            x0 = @max(left, @floor(c.x * scale));
            y0 = @max(top, @floor(c.y * scale));
            x1 = @min(right, @ceil((c.x + c.w) * scale));
            y1 = @min(bottom, @ceil((c.y + c.h) * scale));
        }

        return .{
            .x = toPixels(x0),
            .y = toPixels(y0),
            .width = toPixels(@max(0, x1 - x0)),
            .height = toPixels(@max(0, y1 - y0)),
        };
    }

    fn toPixels(v: f32) u32 {
        return @intFromFloat(@max(0, v));
    }

    /// The white patch behind `blankRegion`, built in memory rather than loaded: it is not
    /// content, and making it an asset would give the engine a content dependency for four
    /// pixels of white.
    fn createBlank(self: *Self) Error!Region {
        var image = try asset.Image.alloc(self.gpa, blank_size, blank_size);
        defer image.deinit(self.gpa);
        @memset(image.pixels, 0xFF);

        const handle = try self.createTexture(image, .{ .label = "render2d blank" });
        return self.textureRegion(handle).?.sub(
            blank_inset,
            blank_inset,
            blank_size - blank_inset * 2,
            blank_size - blank_inset * 2,
        );
    }

    fn createSlotBuffer(self: *Self, slot_index: u32) Error!SlotBuffer {
        const size = @as(u64, self.config.quads_per_buffer) *
            sprite_mod.vertices_per_quad * @sizeOf(Vertex);

        if (self.unified) {
            return .{
                .upload = try self.device.createBuffer(.{
                    .label = "render2d vertices",
                    .size = size,
                    .usage = .{ .vertex = true },
                    .memory = .upload,
                }),
                .device = .none,
                .state = .shader_read,
            };
        }

        const staging = try self.device.createBuffer(.{
            .label = "render2d vertex staging",
            .size = size,
            .usage = .{ .copy_src = true },
            .memory = .upload,
        });
        errdefer self.device.destroyBuffer(staging);

        const device_buffer = try self.device.createBuffer(.{
            .label = "render2d vertices",
            .size = size,
            .usage = .{ .vertex = true, .copy_dst = true },
            .memory = .device_local,
        });

        _ = slot_index;
        return .{ .upload = staging, .device = device_buffer, .state = .undefined };
    }

    /// The discrete-memory path: one barrier batch, the copies, one barrier batch back.
    ///
    /// Batched at the boundaries rather than issued per copy, which is the shape `rhi.md`
    /// §6 asks for — per-resource barriers between every command are what make Vulkan slow.
    fn recordUploads(self: *Self, cmd: *rhi.CommandBuffer, slot: *Slot, used: u32) Error!void {
        var to_copy: [8]rhi.command.BufferBarrier = undefined;
        var to_read: [8]rhi.command.BufferBarrier = undefined;

        var i: u32 = 0;
        while (i < used) {
            const chunk = @min(@as(u32, to_copy.len), used - i);
            for (0..chunk) |j| {
                const buffer = &slot.buffers.items[i + j];
                to_copy[j] = .{ .buffer = buffer.device, .from = buffer.state, .to = .copy_dst };
                to_read[j] = .{ .buffer = buffer.device, .from = .copy_dst, .to = .shader_read };
            }

            try cmd.bufferBarrier(to_copy[0..chunk]);
            for (0..chunk) |j| {
                const index = i + j;
                const first = @as(u32, @intCast(index)) * self.config.quads_per_buffer;
                const count = @min(self.config.quads_per_buffer, self.batcher.count() - first);
                const buffer = &slot.buffers.items[index];
                try cmd.copyBufferToBuffer(.{
                    .src = buffer.upload,
                    .dst = buffer.device,
                    // Only what was written, not the whole buffer.
                    .size = @as(u64, count) * sprite_mod.vertices_per_quad * @sizeOf(Vertex),
                });
                buffer.state = .shader_read;
            }
            try cmd.bufferBarrier(to_read[0..chunk]);

            i += chunk;
        }
    }

    fn buildIndexBuffer(device: *rhi.Device, quads: u32) Error!rhi.BufferHandle {
        const count = quads * sprite_mod.indices_per_quad;
        const size = @as(u64, count) * @sizeOf(u32);

        const staging = try device.createBuffer(.{
            .label = "render2d index staging",
            .size = size,
            .usage = .{ .copy_src = true },
            .memory = .upload,
        });
        // Destroyed while the copy below may still be queued, which is legal: the device
        // keeps it until that copy has finished (`submitCopies` says why nothing waits).
        defer device.destroyBuffer(staging);

        const indices = try device.createBuffer(.{
            .label = "render2d indices",
            .size = size,
            // `u32` rather than `u16`: `u16` would cap a draw at 16,384 quads and save two
            // bytes a vertex, and a cap that produces a rare size-dependent bug is a bad
            // trade for a buffer written once and never touched again.
            .usage = .{ .index = true, .copy_dst = true },
            .memory = .device_local,
        });
        errdefer device.destroyBuffer(indices);

        {
            const bytes = try device.mapBuffer(staging);
            defer device.unmapBuffer(staging);
            // Mapped GPU memory carries no Zig alignment guarantee, so this is checked
            // rather than assumed: `@alignCast` panics in a safe build if a backend ever
            // hands back something a `u32` cannot be written to.
            const aligned: []align(@alignOf(u32)) u8 = @alignCast(bytes[0..@intCast(size)]);
            sprite_mod.writeIndices(std.mem.bytesAsSlice(u32, aligned));
        }

        var cmd = try device.beginCommandBuffer();
        try cmd.bufferBarrier(&.{.{ .buffer = indices, .from = .undefined, .to = .copy_dst }});
        try cmd.copyBufferToBuffer(.{ .src = staging, .dst = indices, .size = size });
        // `shader_read` is the state for "the GPU reads this now"; the RHI does not
        // distinguish index fetch from shader read, because none of the three APIs needs
        // it to (`rhi.md` §6).
        try cmd.bufferBarrier(&.{.{ .buffer = indices, .from = .copy_dst, .to = .shader_read }});
        try cmd.submit();

        return indices;
    }
};

const testing = std.testing;

/// One complete frame, driven the way `app` drives it.
fn drawFrame(device: *rhi.Device, renderer: *Renderer) !void {
    const ctx = try device.beginFrame();
    const cmd = try device.beginCommandBuffer();
    try renderer.prepare(cmd, ctx);

    const pass = try cmd.beginRenderPass(.{
        .label = "test",
        .color = &.{.{
            .texture = ctx.surface_texture,
            .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
            .store = .store,
            .initial_state = .undefined,
            .final_state = .present,
        }},
    });
    try renderer.record(pass);
    pass.end();
    try cmd.submit();
    try device.endFrame();
}

/// A device, a renderer and one texture: the smallest thing that can draw.
///
/// Under `-Drhi=null` this runs against the validation backend with violation logging on,
/// so any of its rules broken anywhere in the renderer fails the test through the log
/// — including the barrier and copy discipline of the discrete-memory path, which is the
/// path the null backend takes because it deliberately reports memory as *not* unified.
const Fixture = struct {
    device: *rhi.Device,
    renderer: Renderer,
    texture: TextureHandle,
    other: TextureHandle,

    fn init(quads_per_buffer: u32) !Fixture {
        const device = try rhi.Device.init(testing.allocator, .{});
        errdefer device.deinit();

        var renderer = try Renderer.init(testing.allocator, device, .{
            .quads_per_buffer = quads_per_buffer,
        });
        errdefer renderer.deinit();

        var image = try asset.Image.alloc(testing.allocator, 2, 2);
        defer image.deinit(testing.allocator);
        @memset(image.pixels, 0xFF);

        const texture = try renderer.createTexture(image, .{ .label = "fixture a" });
        const other = try renderer.createTexture(image, .{ .label = "fixture b" });

        return .{ .device = device, .renderer = renderer, .texture = texture, .other = other };
    }

    fn deinit(self: *Fixture) void {
        self.renderer.deinit();
        self.device.deinit();
    }

    fn frame(self: *Fixture) !void {
        return drawFrame(self.device, &self.renderer);
    }

    fn sprite(self: *Fixture, which: TextureHandle, layer: i16, blend: BlendMode) Sprite {
        _ = self;
        return .{
            .texture = which,
            .position = .init(0, 0),
            .size = .init(10, 10),
            .layer = layer,
            .blend = blend,
        };
    }

    fn view(self: *Fixture) FrameView {
        _ = self;
        return .{ .camera = .{ .viewport = .init(0, 0, 1280, 720) } };
    }
};

test "a frame with no sprites still completes, and draws nothing" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 0), stats.sprites);
    try testing.expectEqual(@as(u32, 0), stats.draw_calls);
    try testing.expectEqual(@as(u32, 0), stats.buffers_used);
}

test "sprites sharing a texture and blend mode become a single draw call" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    for (0..500) |_| try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 500), stats.sprites);
    try testing.expectEqual(@as(u32, 1), stats.batches);
    try testing.expectEqual(@as(u32, 1), stats.draw_calls);
    try testing.expectEqual(@as(u32, 2000), stats.vertices);
    // Two from the fixture and the renderer's own blank patch, which every renderer has.
    try testing.expectEqual(@as(u32, 3), stats.textures_resident);
}

test "a second texture and a second blend mode each cost a draw call" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.renderer.drawSprite(fx.sprite(fx.other, 0, .alpha));
    try fx.renderer.drawSprite(fx.sprite(fx.other, 0, .additive));
    try fx.frame();

    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().draw_calls);
}

test "more sprites than one buffer holds spill into the next one" {
    var fx = try Fixture.init(2);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    for (0..5) |_| try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.frame();

    const stats = fx.renderer.frameStats();
    // Five quads at two per buffer is three buffers, and a batch cannot span two.
    try testing.expectEqual(@as(u32, 3), stats.buffers_used);
    try testing.expectEqual(@as(u32, 3), stats.draw_calls);
    try testing.expectEqual(@as(u32, 5), stats.sprites);
}

test "frames cycle through slots without writing memory a frame may still read" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    // Six frames is three times round a two-slot ring. If the renderer wrote a slot the
    // GPU had not finished with, the validation backend's rule 3 would fire on the map
    // and fail this test through the log.
    for (0..6) |i| {
        try fx.renderer.begin(fx.view());
        for (0..(i + 1) * 10) |_| try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
        try fx.frame();
    }

    try testing.expectEqual(@as(u32, 60), fx.renderer.frameStats().sprites);
}

test "a destroyed texture is refused at the draw call that uses it" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    var image = try asset.Image.alloc(testing.allocator, 1, 1);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0x80);
    const doomed = try fx.renderer.createTexture(image, .{ .label = "doomed" });

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawSprite(fx.sprite(doomed, 0, .alpha));
    fx.renderer.destroyTexture(doomed);

    // The generation bump makes this a clean error at the call site rather than a draw
    // that samples freed GPU memory. That is the whole point of I1.
    try testing.expectError(error.InvalidTexture, fx.renderer.drawSprite(fx.sprite(doomed, 0, .alpha)));

    // The sprite submitted *before* the destroy is skipped rather than drawn from freed
    // memory: a batch whose texture no longer resolves is dropped.
    try fx.frame();
    try testing.expectEqual(@as(u32, 0), fx.renderer.frameStats().draw_calls);

    // The device keeps the GPU objects until the frames that could use them have finished,
    // so the frames after the destroy break no rule either.
    for (0..3) |_| {
        try fx.renderer.begin(fx.view());
        try fx.frame();
    }
}

test "drawing outside a begin is a caller error, not a crash" {
    var fx = try Fixture.init(64);
    defer fx.deinit();
    try testing.expectError(error.NotRecording, fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha)));
}

test "an unusable camera is refused before anything is recorded" {
    var fx = try Fixture.init(64);
    defer fx.deinit();
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(.{
        .camera = .{ .viewport = .init(0, 0, 800, 600), .zoom = 0 },
    }));
}

test "an oversized image is refused rather than truncated" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    const caps = fx.device.capabilities();
    // Only allocate a plausible buffer; the check is on the declared dimensions.
    var image: asset.Image = .{
        .width = caps.max_texture_dimension + 1,
        .height = 1,
        .pixels = &.{},
    };
    try testing.expectError(error.TextureTooLarge, fx.renderer.createTexture(image, .{}));
    image.width = 1;
}

test "an atlas packs several images into one texture, and one draw call" {
    // The whole point of an atlas, stated as the thing that is actually observable: the
    // batcher breaks on a texture change, and after packing there is no texture change.
    var fx = try Fixture.init(64);
    defer fx.deinit();

    const handle = try fx.renderer.createAtlas(.{ .width = 64, .height = 64 }, .{});

    var image = try asset.Image.alloc(testing.allocator, 8, 8);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);

    var regions: [4]Region = undefined;
    for (&regions) |*r| r.* = try fx.renderer.atlasAdd(handle, image);

    // Four regions, one texture.
    for (regions[1..]) |r| try testing.expectEqual(regions[0].texture, r.texture);

    try fx.renderer.begin(fx.view());
    for (regions) |r| {
        try fx.renderer.drawSprite(.{
            .texture = r.texture,
            .uv = r.uv,
            .position = .init(0, 0),
            .size = .init(8, 8),
        });
    }
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 4), stats.sprites);
    try testing.expectEqual(@as(u32, 1), stats.draw_calls);
}

test "an atlas reports how full it is, and refuses more than it can hold" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    // No padding, so the arithmetic is the packer's and not the padding's.
    const handle = try fx.renderer.createAtlas(.{ .width = 32, .height = 32 }, .{ .padding = 0 });
    try testing.expectEqual(@as(f32, 0), fx.renderer.atlasFill(handle).?);

    var image = try asset.Image.alloc(testing.allocator, 16, 16);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);

    for (0..4) |_| _ = try fx.renderer.atlasAdd(handle, image);
    try testing.expectApproxEqAbs(@as(f32, 1), fx.renderer.atlasFill(handle).?, 1e-6);

    // Full is a normal answer, and different from "no atlas this size will ever take it".
    try testing.expectError(error.AtlasFull, fx.renderer.atlasAdd(handle, image));

    var huge = try asset.Image.alloc(testing.allocator, 64, 8);
    defer huge.deinit(testing.allocator);
    try testing.expectError(error.RegionTooLarge, fx.renderer.atlasAdd(handle, huge));
}

test "destroying an atlas invalidates the regions cut from it" {
    // I1's payoff again: a region holds a texture handle, so a sprite still holding one
    // after the atlas went away is a clean error at the draw that uses it.
    var fx = try Fixture.init(64);
    defer fx.deinit();

    const handle = try fx.renderer.createAtlas(.{ .width = 32, .height = 32 }, .{});

    var image = try asset.Image.alloc(testing.allocator, 8, 8);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);
    const region = try fx.renderer.atlasAdd(handle, image);

    fx.renderer.destroyAtlas(handle);
    try testing.expect(fx.renderer.atlasFill(handle) == null);
    try testing.expect(fx.renderer.atlasRegion(handle) == null);
    // Destroying it twice is a no-op, the same as for a texture.
    fx.renderer.destroyAtlas(handle);

    try fx.renderer.begin(fx.view());
    try testing.expectError(error.InvalidTexture, fx.renderer.drawSprite(.{
        .texture = region.texture,
        .uv = region.uv,
        .position = .init(0, 0),
        .size = .init(8, 8),
    }));
}

test "an atlas larger than the device can hold is refused" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    const caps = fx.device.capabilities();
    try testing.expectError(error.TextureTooLarge, fx.renderer.createAtlas(
        .{ .width = caps.max_texture_dimension + 1, .height = 16 },
        .{},
    ));
    // And an empty one, which would otherwise create a zero-sized texture.
    try testing.expectError(error.TextureTooLarge, fx.renderer.createAtlas(.{}, .{}));
}

test "a stale atlas handle is refused rather than resolving to another atlas" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    const first = try fx.renderer.createAtlas(.{ .width = 32, .height = 32 }, .{});
    fx.renderer.destroyAtlas(first);
    _ = try fx.renderer.createAtlas(.{ .width = 32, .height = 32 }, .{});

    var image = try asset.Image.alloc(testing.allocator, 4, 4);
    defer image.deinit(testing.allocator);
    try testing.expectError(error.InvalidAtlas, fx.renderer.atlasAdd(first, image));
}

test "text and sprites from one atlas are one draw call" {
    // §10's claim, checked rather than asserted in prose. If text ever grows a pipeline of
    // its own this is the test that fails.
    var fx = try Fixture.init(256);
    defer fx.deinit();

    const handle = try fx.renderer.createAtlas(.{ .width = 256, .height = 256 }, .{});

    var sheet = try asset.Image.alloc(testing.allocator, 32, 32);
    defer sheet.deinit(testing.allocator);
    @memset(sheet.pixels, 0xFF);
    const art = try fx.renderer.atlasAdd(handle, sheet);

    var glyphs = try asset.Image.alloc(testing.allocator, 128, 48);
    defer glyphs.deinit(testing.allocator);
    @memset(glyphs.pixels, 0xFF);
    const font: BitmapFont = .{
        .glyphs = try fx.renderer.atlasAdd(handle, glyphs),
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 96,
    };

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawSprite(.{
        .texture = art.texture,
        .uv = art.uv,
        .position = .init(0, 0),
        .size = .init(32, 32),
    });
    try fx.renderer.drawText(font, "hello", .{ .position = .init(0, 0) });
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 5), stats.glyphs);
    // Six things drawn — one sprite and five glyphs — from one texture, so one batch.
    try testing.expectEqual(@as(u32, 6), stats.sprites);
    try testing.expectEqual(@as(u32, 1), stats.draw_calls);
}

test "a font on its own texture works the same way, and costs the batch break" {
    // The other half of the claim: moving a font into an atlas is a change to how it is
    // created and to nothing else. Here it is standalone, and the only difference is the
    // second draw call — which is exactly what the atlas exists to remove.
    var fx = try Fixture.init(256);
    defer fx.deinit();

    var glyphs = try asset.Image.alloc(testing.allocator, 128, 48);
    defer glyphs.deinit(testing.allocator);
    @memset(glyphs.pixels, 0xFF);
    const texture = try fx.renderer.createTexture(glyphs, .{ .label = "font" });

    const font: BitmapFont = .{
        .glyphs = fx.renderer.textureRegion(texture).?,
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 96,
    };

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.renderer.drawText(font, "hi", .{ .position = .init(0, 0) });
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 2), stats.glyphs);
    try testing.expectEqual(@as(u32, 2), stats.draw_calls);
}

test "text from a destroyed font is refused at the call that draws it" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    var glyphs = try asset.Image.alloc(testing.allocator, 128, 48);
    defer glyphs.deinit(testing.allocator);
    @memset(glyphs.pixels, 0xFF);
    const texture = try fx.renderer.createTexture(glyphs, .{});
    const font: BitmapFont = .{
        .glyphs = fx.renderer.textureRegion(texture).?,
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 96,
    };
    fx.renderer.destroyTexture(texture);

    try fx.renderer.begin(fx.view());
    try testing.expectError(error.InvalidTexture, fx.renderer.drawText(font, "x", .{
        .position = .init(0, 0),
    }));
}

test "drawing text outside a begin is a caller error, not a crash" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    const font: BitmapFont = .{
        .glyphs = .whole(fx.texture, .{ .width = 128, .height = 48 }),
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 96,
    };
    try testing.expectError(error.NotRecording, fx.renderer.drawText(font, "x", .{
        .position = .init(0, 0),
    }));
}

test "text a font cannot render still costs the frame nothing surprising" {
    // A font with no substitute draws nothing for a missing codepoint. The glyph count
    // reports what was actually drawn, which is the number worth having.
    var fx = try Fixture.init(64);
    defer fx.deinit();

    var glyphs = try asset.Image.alloc(testing.allocator, 128, 48);
    defer glyphs.deinit(testing.allocator);
    @memset(glyphs.pixels, 0xFF);
    const texture = try fx.renderer.createTexture(glyphs, .{});

    const font: BitmapFont = .{
        .glyphs = fx.renderer.textureRegion(texture).?,
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 96,
        .substitute = null,
    };

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawText(font, "a\u{2603}b", .{ .position = .init(0, 0) });
    try fx.frame();

    try testing.expectEqual(@as(u32, 2), fx.renderer.frameStats().glyphs);
}

test "a frame has a world view and a screen view without being asked" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    // The default is world, so a game that has never heard of views is in the one it
    // expects.
    try testing.expectEqual(ViewId.world, fx.renderer.currentView());
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));

    try fx.renderer.setView(.screen);
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 2), stats.views);
    // Same texture, same blend, same layer: the only difference is the space, and that is
    // a different transform on the GPU.
    try testing.expectEqual(@as(u32, 2), stats.draw_calls);
}

test "the screen view does not move when the camera does" {
    // The property a HUD is for. Checked on the transform rather than on pixels, because
    // the transform is what the recorder binds.
    var fx = try Fixture.init(64);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    const before = fx.renderer.views.items[ViewId.screen.index()].view_projection;
    const world_before = fx.renderer.views.items[ViewId.world.index()].view_projection;

    var moved = fx.view();
    moved.camera.center = .init(500, -250);
    moved.camera.zoom = 3;
    try fx.renderer.begin(moved);

    const after = fx.renderer.views.items[ViewId.screen.index()].view_projection;
    try testing.expectEqualSlices([4]f32, &before.cols, &after.cols);
    // And the world view did change, so the test is not passing because nothing moved.
    const world_after = fx.renderer.views.items[ViewId.world.index()].view_projection;
    try testing.expect(!std.mem.eql(u8, std.mem.asBytes(&world_before), std.mem.asBytes(&world_after)));
}

test "a view added this frame draws over the ones before it" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    const minimap = try fx.renderer.addView(.{ .camera = .{
        .viewport = .init(1000, 20, 260, 200),
        .zoom = 0.1,
    } });
    try testing.expectEqual(@as(usize, 2), minimap.index());

    // Submitted last-first, to show that the ordering is by view id and not by when the
    // draw happened.
    try fx.renderer.setView(minimap);
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.renderer.setView(.world);
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 3), stats.views);
    try testing.expectEqual(@as(u32, 2), stats.draw_calls);
    try testing.expectEqual(ViewId.world, fx.renderer.batcher.batches.items[0].view);
    try testing.expectEqual(minimap, fx.renderer.batcher.batches.items[1].view);
}

test "a view id the frame does not have is refused" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try testing.expectError(error.InvalidView, fx.renderer.setView(.fromIndex(9)));
    // And the current view is unchanged, so a refused selection cannot silently redirect
    // the next hundred draws.
    try testing.expectEqual(ViewId.world, fx.renderer.currentView());
}

test "a view that cannot be drawn is refused, and the table is bounded" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try testing.expectError(error.InvalidCamera, fx.renderer.addView(.{ .screen = .init(0, 0, 0, 10) }));

    // `addView` is reachable from a mod, so the table has a bound and the failure is an
    // error rather than growth until something else breaks.
    while (fx.renderer.views.items.len < view_mod.max_views) {
        _ = try fx.renderer.addView(.{ .screen = .init(0, 0, 8, 8) });
    }
    try testing.expectError(error.TooManyViews, fx.renderer.addView(.{ .screen = .init(0, 0, 8, 8) }));
}

test "views are a frame's business, not the renderer's" {
    var fx = try Fixture.init(64);
    defer fx.deinit();

    // Outside a frame there is no camera to derive one from, so both are refused rather
    // than answered from a stale table.
    try testing.expectError(error.NotRecording, fx.renderer.addView(.{ .screen = .init(0, 0, 8, 8) }));
    try testing.expectError(error.NotRecording, fx.renderer.setView(.screen));

    // And a view added in one frame does not survive into the next.
    try fx.renderer.begin(fx.view());
    const extra = try fx.renderer.addView(.{ .screen = .init(0, 0, 8, 8) });
    try fx.frame();

    try fx.renderer.begin(fx.view());
    try testing.expectError(error.InvalidView, fx.renderer.setView(extra));
}

test "text goes wherever the current view is" {
    // `drawText` takes no view of its own: that is the point of the current view being
    // renderer state rather than a field on every draw struct.
    var fx = try Fixture.init(64);
    defer fx.deinit();

    var glyphs = try asset.Image.alloc(testing.allocator, 128, 48);
    defer glyphs.deinit(testing.allocator);
    @memset(glyphs.pixels, 0xFF);
    const texture = try fx.renderer.createTexture(glyphs, .{});
    const font: BitmapFont = .{
        .glyphs = fx.renderer.textureRegion(texture).?,
        .cell = .{ .width = 8, .height = 8 },
        .columns = 16,
        .glyph_count = 96,
    };

    try fx.renderer.begin(fx.view());
    try fx.renderer.setView(.screen);
    try fx.renderer.drawText(font, "hud", .{ .position = .init(8, 8) });
    try fx.frame();

    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().glyphs);
    try testing.expectEqual(ViewId.screen, fx.renderer.batcher.batches.items[0].view);
}

test "a tilemap layer costs one batch and only the tiles the camera can see" {
    var fx = try Fixture.init(16 * 1024);
    defer fx.deinit();

    // A thousand cells on a side is a million tiles. The camera is at the origin and so is
    // the map's corner, so it sees the 40 by 23 cells of the map's bottom-left quadrant that
    // fit in 640 by 360 points — and not the other 999,080.
    const map = try testing.allocator.alloc(u16, 1000 * 1000);
    defer testing.allocator.free(map);
    @memset(map, 0);

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawTilemap(.{
        .tiles = fx.renderer.textureRegion(fx.texture).?,
        .tile_size = .{ .width = 1, .height = 1 },
        .columns = 2,
        .map = map,
        .width = 1000,
        .height = 1000,
        .cell = .init(16, 16),
    });
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 40 * 23), stats.tiles);
    // Counted as sprites too, because that is what they are.
    try testing.expectEqual(stats.tiles, stats.sprites);
    // One texture, one layer, one view: one batch and one draw call, whatever the map size.
    try testing.expectEqual(@as(u32, 1), stats.batches);
    try testing.expectEqual(@as(u32, 1), stats.draw_calls);
}

test "a tilemap is recorded in the current view, like every other draw" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    const map = [_]u16{ 0, 1, 2, 3 };
    const layer: TilemapLayer = .{
        .tiles = fx.renderer.textureRegion(fx.texture).?,
        .tile_size = .{ .width = 1, .height = 1 },
        .columns = 2,
        .map = &map,
        .width = 2,
        .height = 2,
        .cell = .init(16, 16),
    };

    try fx.renderer.begin(fx.view());
    // The world camera is centred on the origin, so all four cells of a map at the origin
    // are visible; the screen view is 1280x720 with its origin at the top-left, and the
    // same map placed at the same coordinates is inside it as well.
    try fx.renderer.drawTilemap(layer);
    try fx.renderer.setView(.screen);
    try fx.renderer.drawTilemap(layer);
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 8), stats.tiles);
    // Two views cannot share a batch, which is the sort key doing its job.
    try testing.expectEqual(@as(u32, 2), stats.batches);
}

test "a tilemap is refused the way every other untrusted draw is" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    const map = [_]u16{ 0, 1, 2, 3 };
    var layer: TilemapLayer = .{
        .tiles = fx.renderer.textureRegion(fx.texture).?,
        .tile_size = .{ .width = 1, .height = 1 },
        .columns = 2,
        .map = &map,
        .width = 2,
        .height = 2,
        .cell = .init(16, 16),
    };

    // Outside a frame.
    try testing.expectError(error.NotRecording, fx.renderer.drawTilemap(layer));

    try fx.renderer.begin(fx.view());
    // A texture this renderer never made, or has destroyed — the same check `drawSprite`
    // makes, and made once rather than once per tile.
    layer.tiles.texture = .none;
    try testing.expectError(error.InvalidTexture, fx.renderer.drawTilemap(layer));

    layer.tiles = fx.renderer.textureRegion(fx.texture).?;
    layer.width = 3; // claims six cells, carries four
    try testing.expectError(error.InvalidTilemap, fx.renderer.drawTilemap(layer));

    try fx.frame();
    try testing.expectEqual(@as(u32, 0), fx.renderer.frameStats().tiles);
}

test "the renderer owns a blank region, so no game has to build one" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    const blank = fx.renderer.blankRegion();
    try testing.expect(!blank.texture.isNone());
    // The middle of a larger patch, so filtering at a drawn rectangle's edge samples white
    // on both sides: four pixels out of eight.
    try testing.expectEqual(@as(u32, 4), blank.size_px.width);
    try testing.expectEqual(@as(u32, 4), blank.size_px.height);

    // And it draws like any other region.
    try fx.renderer.begin(fx.view());
    try fx.renderer.drawSprite(.{
        .texture = blank.texture,
        .uv = blank.uv,
        .position = .init(0, 0),
        .size = .init(100, 20),
    });
    try fx.frame();
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().draw_calls);
}

test "a game cannot destroy the renderer's blank texture" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    const blank = fx.renderer.blankRegion();
    fx.renderer.destroyTexture(blank.texture);

    // Still resolvable, and still drawable: the request was refused, not deferred.
    try testing.expect(fx.renderer.textureRegion(blank.texture) != null);
}

test "a clip change costs a draw call and clearing it costs another" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.renderer.setClip(.init(10, 10, 100, 100));
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.renderer.setClip(null);
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.frame();

    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 4), stats.sprites);
    // One texture, one blend, one view: the scissor is the only thing that changed, and it
    // shows up as batches rather than as a counter of its own.
    try testing.expectEqual(@as(u32, 3), stats.batches);
    try testing.expectEqual(@as(u32, 3), stats.draw_calls);
}

test "the clip resets with the frame, so it cannot leak into the next one" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try fx.renderer.setClip(.init(0, 0, 10, 10));
    try testing.expect(fx.renderer.currentClip() != null);
    try fx.frame();

    try fx.renderer.begin(fx.view());
    try testing.expectEqual(@as(?core.math.Rect, null), fx.renderer.currentClip());
    try fx.frame();
}

test "a clip cannot be set outside a frame" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();
    try testing.expectError(error.NotRecording, fx.renderer.setClip(.init(0, 0, 1, 1)));
}

test "a clip that is not a finite rectangle clips everything away" {
    // Untrusted input: a layout driven by content, and from M7 by a mod, can produce one.
    // It collapses to an empty rectangle rather than being asserted on, so the failure is
    // visible immediately instead of leaking a panel across the screen.
    var fx = try Fixture.init(1024);
    defer fx.deinit();

    try fx.renderer.begin(fx.view());
    try fx.renderer.setClip(.init(std.math.nan(f32), 0, 100, 100));
    try testing.expect(fx.renderer.currentClip().?.isEmpty());
    try fx.renderer.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try fx.frame();

    // The sprite is still submitted and still drawn — clipping is the pass's business, not
    // the batcher's — but the scissor it is drawn under is empty.
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().draw_calls);
}

test "a clip is clamped to the viewport it is recorded in" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();
    const viewport: rhi.command.Viewport = .{ .x = 0, .y = 0, .width = 1280, .height = 720 };

    // Hanging off the right and the bottom: clamped, never larger than the target.
    const over = fx.renderer.scissorFor(viewport, .init(1200, 700, 400, 400));
    try testing.expectEqual(@as(u32, 1200), over.x);
    try testing.expectEqual(@as(u32, 80), over.width);
    try testing.expectEqual(@as(u32, 20), over.height);

    // Entirely outside: empty rather than inverted.
    const away = fx.renderer.scissorFor(viewport, .init(4000, 4000, 10, 10));
    try testing.expectEqual(@as(u32, 0), away.width);
    try testing.expectEqual(@as(u32, 0), away.height);

    // No clip is the viewport itself, which is what a scissor has to be set to when the
    // answer is "none".
    const none = fx.renderer.scissorFor(viewport, null);
    try testing.expectEqual(@as(u32, 1280), none.width);
    try testing.expectEqual(@as(u32, 720), none.height);
}

test "a clip is in screen points and is scaled to pixels when recorded" {
    var fx = try Fixture.init(1024);
    defer fx.deinit();
    // A retina window: the viewport is in pixels, the clip is in the points the mouse is
    // reported in, and the pixel scale is the only thing that bridges them.
    fx.renderer.view = .{ .camera = .{ .viewport = .init(0, 0, 640, 480) }, .pixel_scale = 2 };
    const viewport: rhi.command.Viewport = .{ .x = 0, .y = 0, .width = 1280, .height = 960 };

    const scissor = fx.renderer.scissorFor(viewport, .init(10, 20, 100, 50));
    try testing.expectEqual(@as(u32, 20), scissor.x);
    try testing.expectEqual(@as(u32, 40), scissor.y);
    try testing.expectEqual(@as(u32, 200), scissor.width);
    try testing.expectEqual(@as(u32, 100), scissor.height);
}

test "adding to an atlas keeps the images already in it" {
    // Only the validation backend can see a discard: it counts each transition declaring
    // `undefined` over contents it has tracked. Metal keeps no such state, which is why an
    // upload that declared the whole atlas `undefined` went unnoticed there.
    if (rhi.backend != .null) return error.SkipZigTest;

    var fx = try Fixture.init(64);
    defer fx.deinit();

    var image = try asset.Image.alloc(testing.allocator, 4, 4);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);

    const atlas = try fx.renderer.createAtlas(.{ .width = 32, .height = 32 }, .{ .label = "kept" });
    const gpu = fx.renderer.textures.get(fx.renderer.atlasTexture(atlas).?).?.gpu;
    // Clearing a new texture discards nothing, because there was nothing in it.
    try testing.expectEqual(@as(?u32, 0), fx.device.contentsDiscarded(gpu));

    // Before any frame, between frames with one in flight, and back to back.
    _ = try fx.renderer.atlasAdd(atlas, image);
    try fx.renderer.begin(fx.view());
    try fx.frame();
    _ = try fx.renderer.atlasAdd(atlas, image);
    _ = try fx.renderer.atlasAdd(atlas, image);
    try testing.expectEqual(@as(?u32, 0), fx.device.contentsDiscarded(gpu));
}

test "prepare plans for itself unless a plan is current, and a draw after planning makes it stale" {
    const device = try rhi.Device.init(testing.allocator, .{});
    defer device.deinit();
    var renderer = try Renderer.init(testing.allocator, device, .{ .quads_per_buffer = 64 });
    defer renderer.deinit();

    var image = try asset.Image.alloc(testing.allocator, 4, 4);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);
    const atlas = try renderer.createAtlas(.{ .width = 32, .height = 32 }, .{ .label = "plan" });
    const region = try renderer.atlasAdd(atlas, image);

    const view: FrameView = .{ .camera = .{ .viewport = .init(0, 0, 1280, 720) } };
    const Draw = struct {
        fn at(r: *Renderer, texture: TextureHandle, uv: core.math.Rect, layer: i16) !void {
            try r.drawSprite(.{ .texture = texture, .uv = uv, .position = .init(0, 0), .size = .init(4, 4), .layer = layer });
        }
    };

    // Planned with two sprites, then a third drawn: `prepare` must order all three, and the
    // third — layer 0, submitted last — sorts between the first two.
    try renderer.begin(view);
    try Draw.at(&renderer, region.texture, region.uv, 1);
    try Draw.at(&renderer, region.texture, region.uv, 0);
    try renderer.plan();
    try Draw.at(&renderer, region.texture, region.uv, 0);
    try drawFrame(device, &renderer);
    try testing.expectEqual(@as(u32, 3), renderer.frameStats().sprites);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 0 }, renderer.batcher.order.items);

    // Planned after the last draw: the same order, whether or not `prepare` plans again.
    try renderer.begin(view);
    try Draw.at(&renderer, region.texture, region.uv, 1);
    try Draw.at(&renderer, region.texture, region.uv, 0);
    try Draw.at(&renderer, region.texture, region.uv, 0);
    try renderer.plan();
    try drawFrame(device, &renderer);
    try testing.expectEqual(@as(u32, 3), renderer.frameStats().sprites);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 0 }, renderer.batcher.order.items);

    // And never planned at all, which is every caller from before M12.
    try renderer.begin(view);
    try Draw.at(&renderer, region.texture, region.uv, 1);
    try Draw.at(&renderer, region.texture, region.uv, 0);
    try Draw.at(&renderer, region.texture, region.uv, 0);
    try drawFrame(device, &renderer);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 0 }, renderer.batcher.order.items);
}

test "a failed atlas upload publishes no region, and the next image lands where it would have" {
    // Failures are injected into the allocator the device and renderer share, which only
    // reaches every step of an upload on the validation backend; Metal's buffers are not
    // allocated from it.
    if (rhi.backend != .null) return error.SkipZigTest;

    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    const device = try rhi.Device.init(gpa, .{});
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{ .quads_per_buffer = 64 });
    defer renderer.deinit();

    var image = try asset.Image.alloc(testing.allocator, 4, 4);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0xFF);

    const size: Extent2D = .{ .width = 32, .height = 32 };
    const atlas = try renderer.createAtlas(size, .{ .label = "failing" });
    const first = try renderer.atlasAdd(atlas, image);
    const fill = renderer.atlasFill(atlas).?;

    // Where the second image belongs, according to a packer nothing has failed on.
    var reference: atlas_mod.Packer = .init(size, (AtlasOptions{}).padding);
    defer reference.deinit(testing.allocator);
    _ = try reference.add(testing.allocator, 4, 4);
    const expected = try reference.add(testing.allocator, 4, 4);

    const view: FrameView = .{ .camera = .{ .viewport = .init(0, 0, 1280, 720) } };
    var failures: usize = 0;
    const second = while (true) : (failures += 1) {
        // A frame in flight on every attempt, drawing what the atlas already holds.
        try renderer.begin(view);
        try renderer.drawSprite(.{
            .texture = first.texture,
            .uv = first.uv,
            .position = .init(0, 0),
            .size = .init(4, 4),
        });
        try drawFrame(device, &renderer);
        try testing.expectEqual(@as(u32, 1), renderer.frameStats().draw_calls);

        failing.fail_index = failing.alloc_index + failures;
        const result = renderer.atlasAdd(atlas, image);
        failing.fail_index = std.math.maxInt(usize);
        break result catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(fill, renderer.atlasFill(atlas).?);
            continue;
        };
    };

    try testing.expect(failures > 0);
    try testing.expectEqual(renderer.atlasRegion(atlas).?.sub(expected.x, expected.y, 4, 4), second);
}

/// The GPU texture and sampler behind `handle`, as the validation backend recorded them.
fn describedTexture(fx: *Fixture, handle: TextureHandle) struct { rhi.resource.TextureDesc, rhi.resource.SamplerDesc } {
    const state = fx.renderer.textures.get(handle).?;
    return .{ fx.device.textures.getConst(state.gpu).?.desc, fx.device.samplers.getConst(state.sampler).?.desc };
}

test "a texture that asks for nothing is the texture 2D always had" {
    if (rhi.backend != .null) return error.SkipZigTest;
    var fx = try Fixture.init(8);
    defer fx.deinit();

    const texture, const sampler = describedTexture(&fx, fx.texture);
    try testing.expectEqual(rhi.TextureFormat.rgba8_unorm_srgb, texture.format);
    try testing.expectEqual(@as(u32, 1), texture.mip_levels);
    try testing.expectEqual(rhi.resource.FilterMode.nearest, sampler.mip_filter);
    try testing.expectEqual(rhi.resource.AddressMode.clamp_to_edge, sampler.address_u);
}

test "a mipmapped texture has every level, each written, and samples between them as it filters" {
    if (rhi.backend != .null) return error.SkipZigTest;
    var fx = try Fixture.init(8);
    defer fx.deinit();

    var image = try asset.Image.alloc(testing.allocator, 13, 7);
    defer image.deinit(testing.allocator);
    @memset(image.pixels, 0x40);

    for ([_]texture_mod.Filter{ .nearest, .linear }) |filter| {
        const handle = try fx.renderer.createTexture(image, .{
            .label = "chain",
            .mipmaps = true,
            .filter = filter,
            .wrap = .mirror,
            .color_space = .linear,
        });
        const texture, const sampler = describedTexture(&fx, handle);
        try testing.expectEqual(rhi.TextureFormat.rgba8_unorm, texture.format);
        // 13x7, 6x3, 3x1, 1x1: `rhi.Extent2D.mipLevel`'s chain, which `asset.mips` restates.
        try testing.expectEqual(@as(u32, 4), texture.mip_levels);
        try testing.expectEqual(@as(rhi.resource.FilterMode, switch (filter) {
            .nearest => .nearest,
            .linear => .linear,
        }), sampler.mip_filter);
        try testing.expectEqual(rhi.resource.AddressMode.mirror_repeat, sampler.address_u);
        try testing.expectEqual(rhi.resource.AddressMode.mirror_repeat, sampler.address_v);

        try fx.renderer.begin(fx.view());
        try fx.renderer.drawSprite(fx.sprite(handle, 0, .alpha));
        try fx.frame();
    }
    // Every copy named a level the texture has and a size that level is; any other would be
    // a violation, and the frames sampled a texture the copies left readable.
    try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a chain of an empty image is refused, not asserted" {
    var fx = try Fixture.init(8);
    defer fx.deinit();
    var none: [0]u8 = .{};
    const empty: asset.Image = .{ .width = 0, .height = 0, .pixels = &none };
    try testing.expectError(error.InvalidDescriptor, fx.renderer.createTexture(empty, .{ .mipmaps = true }));
}

/// Everything the renderer creates, draws with and destroys, in one pass that a failing
/// allocator can cut short anywhere.
fn createDrawAndDestroy(gpa: Allocator) !void {
    const device = try rhi.Device.init(gpa, .{});
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{ .quads_per_buffer = 8 });
    defer renderer.deinit();

    var image = try asset.Image.alloc(gpa, 2, 2);
    defer image.deinit(gpa);
    @memset(image.pixels, 0xFF);

    const texture = try renderer.createTexture(image, .{ .label = "sweep" });
    var test_font = try GlyphTestFont.init();
    defer test_font.deinit();
    // An odd size, so the chain's allocation, its staging buffer and all three copies are
    // each a place to fail.
    var odd = try asset.Image.alloc(gpa, 5, 3);
    defer odd.deinit(gpa);
    @memset(odd.pixels, 0x80);
    const mipped = try renderer.createTexture(odd, .{ .label = "sweep chain", .mipmaps = true, .filter = .linear });
    const atlas = try renderer.createAtlas(.{ .width = 16, .height = 16 }, .{ .label = "sweep" });
    const region = try renderer.atlasAdd(atlas, image);

    const view: FrameView = .{ .camera = .{ .viewport = .init(0, 0, 64, 64) } };
    try renderer.begin(view);
    try renderer.drawSprite(.{ .texture = texture, .position = .init(0, 0), .size = .init(2, 2) });
    // The glyph array is made here, on first need, and uploaded in `prepare`.
    _ = try renderer.glyph(test_font.ref(), 2, 16);
    try renderer.drawSprite(.{ .texture = mipped, .position = .init(0, 4), .size = .init(2, 1) });
    try renderer.drawSprite(.{
        .texture = region.texture,
        .uv = region.uv,
        .position = .init(4, 0),
        .size = .init(2, 2),
    });
    try drawFrame(device, &renderer);

    // With that frame still in flight. Neither may allocate: a destroy has no error to
    // report a failure with, so one that tried would surface as a swallowed failure.
    renderer.destroyTexture(texture);
    renderer.destroyTexture(mipped);
    renderer.destroyAtlas(atlas);
    try renderer.begin(view);
    try drawFrame(device, &renderer);
}

test "no allocation failure in creating, drawing or destroying leaks, and no destroy swallows one" {
    if (rhi.backend != .null) return error.SkipZigTest;
    try testing.checkAllAllocationFailures(testing.allocator, createDrawAndDestroy, .{});
}

test "both memory paths submit a command stream that respects every declared usage" {
    // The validation backend reports discrete memory unless told otherwise, so both branches
    // are chosen here rather than left to the host: without this, the branch Apple Silicon
    // takes would never be checked by rule 11 at all.
    if (rhi.backend != .null) return error.SkipZigTest;

    for ([_]bool{ false, true }) |unified| {
        const device = try rhi.Device.init(testing.allocator, .{});
        defer device.deinit();
        device.unified_memory = unified;
        var renderer = try Renderer.init(testing.allocator, device, .{ .quads_per_buffer = 2 });
        defer renderer.deinit();
        try testing.expectEqual(unified, renderer.unified);

        var image = try asset.Image.alloc(testing.allocator, 2, 2);
        defer image.deinit(testing.allocator);
        @memset(image.pixels, 0xFF);
        const texture = try renderer.createTexture(image, .{ .label = "memory path" });
        const atlas = try renderer.createAtlas(.{ .width = 8, .height = 8 }, .{ .label = "memory path" });
        const region = try renderer.atlasAdd(atlas, image);

        // Spilling into a second buffer, and round both slots, so every buffer is bound.
        for (0..4) |_| {
            try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, 64, 64) } });
            for (0..2) |_| try renderer.drawSprite(.{ .texture = texture, .position = .init(0, 0), .size = .init(4, 4) });
            try renderer.drawSprite(.{ .texture = region.texture, .uv = region.uv, .position = .init(8, 0), .size = .init(2, 2) });
            try drawFrame(device, &renderer);
        }
        try testing.expectEqual(@as(u32, 2), renderer.frameStats().buffers_used);
        try testing.expectEqual(@as(usize, 0), device.violationCount());
    }
}

// -- glyph pages ---------------------------------------------------------------------

/// The fixture font of `asset.sfnt_fixture`, compiled and read as a game would.
const GlyphTestFont = struct {
    font: asset.font.Font,

    fn init() !GlyphTestFont {
        return initSpec(asset.sfnt_fixture.basic());
    }

    /// The fixture with "AA" kerned by −100 units, as `text.zig`'s tests have it.
    fn initKerned() !GlyphTestFont {
        var spec = asset.sfnt_fixture.basic();
        spec.kern = &.{.{ .left = 2, .right = 2, .adjust = -100 }};
        return initSpec(spec);
    }

    fn initSpec(spec: asset.sfnt_fixture.Spec) !GlyphTestFont {
        const gpa = testing.allocator;
        const ttf = try asset.sfnt_fixture.build(gpa, spec);
        defer gpa.free(ttf);
        return initTtf(ttf);
    }

    /// A real font, compiled as `fpack` would.
    fn initTtf(ttf: []const u8) !GlyphTestFont {
        const gpa = testing.allocator;
        var failure: asset.sfnt.ParseFailure = undefined;
        var compiled = try asset.sfnt.compile(gpa, ttf, &failure);
        defer compiled.deinit(gpa);
        const bytes = try asset.font.write(gpa, compiled.description());
        defer gpa.free(bytes);
        return .{ .font = try asset.font.read(gpa, bytes) };
    }

    fn deinit(self: *GlyphTestFont) void {
        self.font.deinit(testing.allocator);
    }

    fn ref(self: *const GlyphTestFont) glyphs_mod.FontRef {
        return .{ .id = 1, .revision = 0, .font = &self.font };
    }

    fn chain(self: *const GlyphTestFont) ResolvedFace {
        var out: ResolvedFace = .{};
        out.add(self.ref());
        return out;
    }
};

test "glyph pages are made on first need, upload only what changed, and read back as their shadow" {
    const gpa = testing.allocator;
    var font = try GlyphTestFont.init();
    defer font.deinit();
    const device = try rhi.Device.init(gpa, .{});
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{ .glyph_pages = 2 });
    defer renderer.deinit();
    const view: FrameView = .{ .camera = .{ .viewport = .init(0, 0, 64, 64) } };

    try testing.expectError(error.NotRecording, renderer.glyph(font.ref(), 2, 16));
    try testing.expect(renderer.glyph_pages == null);

    // Frame 1: four glyphs at four sizes, all onto page 0.
    try renderer.begin(view);
    for ([_]u16{ 12, 24, 48, 96 }) |size| for ([_]u16{ 0, 2, 3, 4 }) |g| {
        const entry = (try renderer.glyph(font.ref(), g, size)).?;
        try testing.expectEqual(@as(u16, 0), entry.layer);
    };
    _ = (try renderer.glyph(font.ref(), 1, 24)).?; // a space: empty, no room
    try drawFrame(device, &renderer);
    var stats = renderer.frameStats();
    try testing.expectEqual(@as(u32, 16), stats.glyphs_rasterized);
    try testing.expectEqual(@as(u32, 1), stats.glyph_pages_used);
    try testing.expectEqual(@as(u32, 0), stats.glyphs_dropped);
    try testing.expectEqual(@as(?glyphs_mod.Rect, null), renderer.glyph_pages.?.cache.dirty(0));

    // Frame 2: the same glyphs cost nothing, and nothing is uploaded.
    try renderer.begin(view);
    for ([_]u16{ 12, 24, 48, 96 }) |size| _ = (try renderer.glyph(font.ref(), 2, size)).?;
    try testing.expectEqual(@as(?glyphs_mod.Rect, null), renderer.glyph_pages.?.cache.dirty(0));
    try drawFrame(device, &renderer);
    stats = renderer.frameStats();
    try testing.expectEqual(@as(u32, 0), stats.glyphs_rasterized);

    // Frame 3: one more glyph, partway along an existing shelf, and only its cell is
    // uploaded, so the copy's origin is not the page's corner.
    try renderer.begin(view);
    const late = (try renderer.glyph(font.ref(), 2, 11)).?;
    try testing.expect(late.x > glyphs_mod.padding);
    const cell = renderer.glyph_pages.?.cache.dirty(0).?;
    try testing.expectEqual(glyphs_mod.Rect{ .x = late.x - glyphs_mod.padding, .y = late.y - glyphs_mod.padding, .width = late.placement.width + 2, .height = late.placement.height + 2 }, cell);
    try drawFrame(device, &renderer);
    try testing.expectEqual(@as(u32, 1), renderer.frameStats().glyphs_rasterized);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), device.violationCount());

    // The shadow is pinned; the page read back from the device is the shadow, byte for byte,
    // wherever a cell was uploaded (the rest of a page is never sampled and never defined).
    const shadow = renderer.glyph_pages.?.cache.layer(0);
    try testing.expectEqual(@as(u64, 0x15f91d0c91c823c), std.hash.Wyhash.hash(0, shadow));
    device.waitIdle();
    const readback = try device.createBuffer(.{ .size = glyphs_mod.page_size * glyphs_mod.page_size, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer device.destroyBuffer(readback);
    const g = &renderer.glyph_pages.?;
    const cmd = try device.beginCommandBuffer();
    try cmd.textureBarrier(&.{.{ .texture = g.texture, .from = .shader_read, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = g.texture, .src_layer = 0, .size = .{ .width = glyphs_mod.page_size, .height = glyphs_mod.page_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = g.texture, .from = .copy_src, .to = .shader_read }});
    try cmd.submit();
    device.waitIdle();
    if (rhi.backend == .null) {
        try testing.expectEqual(@as(usize, 0), device.violationCount());
        return;
    }
    const bytes = try device.mapBuffer(readback);
    defer device.unmapBuffer(readback);
    var it = g.cache.map.iterator();
    var compared: usize = 0;
    while (it.next()) |e| {
        const entry = e.value_ptr.*;
        if (entry.isEmpty() or entry.layer != 0) continue;
        const p = entry.placement;
        for (entry.y - glyphs_mod.padding..entry.y + p.height + glyphs_mod.padding) |row| {
            const at = row * glyphs_mod.page_size + entry.x - glyphs_mod.padding;
            const width = p.width + 2 * glyphs_mod.padding;
            try testing.expectEqualSlices(u8, shadow[at..][0..width], bytes[at..][0..width]);
            compared += width;
        }
    }
    try testing.expect(compared > 0);
}

test "a glyph page count out of range is refused when the array is first needed" {
    var font = try GlyphTestFont.init();
    defer font.deinit();
    const device = try rhi.Device.init(testing.allocator, .{});
    defer device.deinit();
    for ([_]u32{ 0, glyphs_mod.max_pages + 1 }) |pages| {
        var renderer = try Renderer.init(testing.allocator, device, .{ .glyph_pages = pages });
        defer renderer.deinit();
        try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, 8, 8) } });
        try testing.expectError(error.InvalidPageCount, renderer.glyph(font.ref(), 2, 16));
        try testing.expect(renderer.glyph_pages == null);
        try drawFrame(device, &renderer);
    }
}

test "scalable text is drawn by the glyph pipeline, one batch a run, and a sprite between runs breaks it" {
    var font = try GlyphTestFont.initKerned();
    defer font.deinit();
    var fx = try Fixture.init(64);
    defer fx.deinit();
    const r = &fx.renderer;

    try testing.expectError(error.NotRecording, r.drawGlyphs(&font.chain(), 20, "A", .{ .position = .init(0, 0) }));
    try r.begin(fx.view());
    // Refused before any glyph: nothing is added and no page is made.
    try testing.expectError(error.InvalidPixelSize, r.drawGlyphs(&font.chain(), 3, "A", .{ .position = .init(0, 0) }));
    try testing.expectError(error.InvalidPixelSize, r.drawGlyphs(&font.chain(), 257, "A", .{ .position = .init(0, 0) }));
    try testing.expectEqual(@as(u32, 0), r.batcher.count());
    try testing.expect(r.glyph_pages == null);

    try r.drawGlyphs(&font.chain(), 20, "AA A", .{ .position = .init(0, 0) });
    try r.drawSprite(fx.sprite(fx.texture, 0, .alpha));
    try r.drawGlyphs(&font.chain(), 20, "B", .{ .position = .init(0, 0), .blend = .additive });
    try r.drawGlyphs(&font.chain(), 20, "C", .{ .position = .init(0, 0), .blend = .additive });
    // A space draws nothing, so three glyphs, then the sprite, then two more glyphs.
    try testing.expectEqual(@as(u32, 6), r.batcher.count());
    try drawFrame(fx.device, r);

    const stats = r.frameStats();
    try testing.expectEqual(@as(u32, 5), stats.glyphs);
    try testing.expectEqual(@as(u32, 3), stats.batches);
    try testing.expectEqual(@as(u32, 3), stats.draw_calls);
    // 'A', 'B' and 'C' (the last two composites), each rasterized once.
    try testing.expectEqual(@as(u32, 3), stats.glyphs_rasterized);
    const batches = r.batcher.batches.items;
    try testing.expectEqual(batch_mod.Pipeline.glyph, batches[0].pipeline);
    try testing.expectEqual(@as(u32, 3), batches[0].quad_count);
    try testing.expectEqual(batch_mod.Pipeline.sprite, batches[1].pipeline);
    try testing.expectEqual(batch_mod.Pipeline.glyph, batches[2].pipeline);
    try testing.expectEqual(BlendMode.additive, batches[2].blend);
    try testing.expectEqual(@as(u32, 2), batches[2].quad_count);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());

    // Each glyph's quad is the layout's placement, and its page coordinates are the cache's:
    // the page in the whole part of `u`, the cell inside it.
    var layout: text_mod.FaceLayout = .initIn(.one(&font.font), 20, "AA A", .{ .position = .init(0, 0) }, .up);
    var quad: usize = 0;
    while (layout.next()) |placed| {
        if (placed.placement.texels() == 0) continue;
        const item = r.batcher.items.items[quad];
        try testing.expectEqual(placed.position, item.sprite.position);
        try testing.expectEqual(placed.size, item.sprite.size);
        const entry = r.glyph_pages.?.cache.map.get(.{ .id = 1, .revision = 0, .glyph = placed.glyph, .size = 20 }).?;
        try testing.expectEqual(@as(f32, @floatFromInt(entry.layer)), @floor(item.sprite.uv.x));
        try testing.expectEqual(@as(f32, @floatFromInt(entry.x)) / 1024, item.sprite.uv.x - @floor(item.sprite.uv.x));
        quad += 1;
    }
    try testing.expectEqual(@as(usize, 3), quad);
}

test "a wrapped, centred paragraph reads back its pinned frame, inside its measured box" {
    const gpa = testing.allocator;
    var font = try GlyphTestFont.initKerned();
    defer font.deinit();
    const size = 64;
    const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = size, .height = size } });
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{});
    defer renderer.deinit();
    const readback = try device.createBuffer(.{ .size = size * size * 4, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer device.destroyBuffer(readback);

    // At 20 px in a width of 40 the words break "AA" / "A" / "AAA" (game-ui.md §3): each a
    // line, each centred on a whole pixel.
    const options: TextOptions = .{ .position = .init(12, 2), .tint = .white, .wrap_width = 40, .alignment = .center };
    const text = "AA A AAA";
    try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, size, size) } });
    try renderer.setView(.screen);
    try renderer.drawGlyphs(&font.chain(), 20, text, options);

    const ctx = try device.beginFrame();
    const cmd = try device.beginCommandBuffer();
    try renderer.prepare(cmd, ctx);
    const pass = try cmd.beginRenderPass(.{
        .label = "paragraph frame",
        .color = &.{.{
            .texture = ctx.surface_texture,
            .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
            .store = .store,
            .initial_state = .undefined,
            .final_state = .present,
        }},
    });
    try renderer.record(pass);
    pass.end();
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = ctx.surface_texture, .size = .{ .width = size, .height = size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try device.endFrame();
    // Six 'A's; the two spaces at the breaks are consumed, not drawn.
    try testing.expectEqual(@as(u32, 6), renderer.frameStats().glyphs);
    if (rhi.backend == .null) {
        try testing.expectEqual(@as(usize, 0), device.violationCount());
        return;
    }
    device.waitIdle();

    const box = text_mod.measureFace(.one(&font.font), .{ .font = .none, .pixel_size = 20 }, text, options);
    try testing.expectEqual(core.math.Vec2.init(40, 60), box);
    const bytes = try device.mapBuffer(readback);
    defer device.unmapBuffer(readback);
    var lit: usize = 0;
    // Each line's lit columns, to see each centred.
    var rows_min = [_]usize{size} ** 3;
    var rows_max = [_]usize{0} ** 3;
    for (0..size) |y| for (0..size) |x| {
        const texel = bytes[(y * size + x) * 4 ..][0..4];
        if (texel[0] == 0 and texel[1] == 0 and texel[2] == 0) continue;
        lit += 1;
        try testing.expect(x >= 12 and x < 12 + 40);
        try testing.expect(y >= 2 and y < 2 + 60);
        const line = (y - 2) / 20;
        rows_min[line] = @min(rows_min[line], x);
        rows_max[line] = @max(rows_max[line], x);
    };
    try testing.expect(lit > 0);
    // Lines 24, 13 and 34 wide in 40 move 8, 13 and 3 (rounded down). The ink is centred to
    // within two pixels: rounding down, and a glyph's ink reaching a pixel past its advance.
    for (rows_min, rows_max) |lo, hi| {
        const left: i64 = @intCast(lo - 12);
        const right: i64 = @intCast(12 + 40 - 1 - hi);
        try testing.expect(@abs(right - left) <= 2);
    }
    try testing.expectEqual([3]usize{ 20, 25, 15 }, rows_min);
    // Each backend's frame, pinned: Vulkan's on the Arc A750 (`game-ui.md` Step 12).
    const pin: ?u64 = switch (rhi.backend) {
        .metal => 0xe73d783b2f1e473b,
        .vulkan => 0xb32c4abf47fa458c,
        else => null,
    };
    if (pin) |hash| try testing.expectEqual(hash, std.hash.Wyhash.hash(0, bytes[0 .. size * size * 4]));
}

/// `text` in Go Regular at `pixel_size`, drawn at (8, 8) into a `size`-square frame by a
/// renderer whose distance threshold is `distance_above`, and read back. Null on the null
/// backend, after checking it recorded cleanly and drew `glyphs` glyphs by `pipeline`.
fn goFrame(gpa: Allocator, comptime size: u32, text: []const u8, pixel_size: u16, distance_above: u16, glyphs: u32, pipeline: batch_mod.Pipeline) !?[]u8 {
    var go = try GlyphTestFont.initTtf(asset.test_fonts.go_regular);
    defer go.deinit();
    const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = size, .height = size } });
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{ .distance_above = distance_above });
    defer renderer.deinit();
    const readback = try device.createBuffer(.{ .size = size * size * 4, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer device.destroyBuffer(readback);

    try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, size, size) } });
    try renderer.setView(.screen);
    try renderer.drawGlyphs(&go.chain(), pixel_size, text, .{ .position = .init(8, 8), .tint = .white });
    try renderer.plan();
    const batches = renderer.batcher.batches.items;
    try testing.expectEqual(@as(usize, 1), batches.len);
    try testing.expectEqual(pipeline, batches[0].pipeline);

    const ctx = try device.beginFrame();
    const cmd = try device.beginCommandBuffer();
    try renderer.prepare(cmd, ctx);
    const pass = try cmd.beginRenderPass(.{
        .label = "go frame",
        .color = &.{.{
            .texture = ctx.surface_texture,
            .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
            .store = .store,
            .initial_state = .undefined,
            .final_state = .present,
        }},
    });
    try renderer.record(pass);
    pass.end();
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = ctx.surface_texture, .size = .{ .width = size, .height = size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try device.endFrame();
    try testing.expectEqual(glyphs, renderer.frameStats().glyphs);
    if (rhi.backend == .null) {
        try testing.expectEqual(@as(usize, 0), device.violationCount());
        return null;
    }
    device.waitIdle();
    const bytes = try device.mapBuffer(readback);
    defer device.unmapBuffer(readback);
    return try gpa.dupe(u8, bytes[0 .. size * size * 4]);
}

test "large text is magnified from distance fields: one raster for every size, placed as coverage is" {
    const gpa = testing.allocator;
    var go = try GlyphTestFont.initTtf(asset.test_fonts.go_regular);
    defer go.deinit();
    const device = try rhi.Device.init(gpa, .{});
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{});
    defer renderer.deinit();
    try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, 640, 480) } });
    try renderer.setView(.screen);
    // 72 pixels and below is coverage at its size; above it, and at any size when asked, the
    // one field at the base size.
    try renderer.drawGlyphs(&go.chain(), 72, "AV", .{ .position = .init(0, 0) });
    try renderer.drawGlyphs(&go.chain(), 96, "AV", .{ .position = .init(0, 100) });
    try renderer.drawGlyphs(&go.chain(), 200, "AV", .{ .position = .init(0, 200) });
    try renderer.drawGlyphs(&go.chain(), 24, "AV", .{ .position = .init(300, 0), .distance = true });
    const cache = &renderer.glyph_pages.?.cache;
    // "A" and "V" at 72 by coverage, and once each as fields for the three other sizes.
    try testing.expectEqual(@as(u32, 4), cache.counters.rasterized);
    try renderer.plan();
    const batches = renderer.batcher.batches.items;
    try testing.expectEqual(batch_mod.Pipeline.glyph, batches[0].pipeline);
    try testing.expectEqual(batch_mod.Pipeline.glyph_sdf, batches[1].pipeline);
    try testing.expectEqual(@as(usize, 2), batches.len);
    try testing.expectEqual(@as(u32, 6), batches[1].quad_count);
}

test "a magnified \"AV\" reads back its pinned frame, and matches the same text rasterized at its size" {
    const gpa = testing.allocator;
    const size = 160;
    // 120 pixels: above the threshold by default, so magnified from 48; and the same text
    // with the threshold raised past it, so rasterized at 120 by coverage.
    const field = try goFrame(gpa, size, "AV", 120, 72, 2, .glyph_sdf) orelse {
        _ = try goFrame(gpa, size, "AV", 120, 256, 2, .glyph);
        return;
    };
    defer gpa.free(field);
    const coverage = (try goFrame(gpa, size, "AV", 120, 256, 2, .glyph)).?;
    defer gpa.free(coverage);

    // The two agree but at corners, which one channel of distance rounds when magnified (here
    // 2.5 times): the apex of the A, where its bar meets its legs, the V's top corners. Measured
    // on Metal: 16 pixels of 25,600 differ by more than half the range, and the mean is 0.4/255.
    var far: usize = 0;
    var total: u64 = 0;
    var lit: usize = 0;
    for (0..size * size) |i| {
        const a = field[i * 4];
        const b = coverage[i * 4];
        const d = if (a > b) a - b else b - a;
        total += d;
        if (d > 128) far += 1;
        if (b > 128) lit += 1;
    }
    try testing.expect(lit > 2000);
    try testing.expect(far * 100 < lit);
    try testing.expect(total <= size * size);
    // Every backend draws Metal's field within 3/255 a channel (`game-ui.md` Step 12's exit):
    // `testdata/distance_frame.gray` is its one channel, read back on Metal, the tint white over
    // black.
    const reference = @embedFile("testdata/distance_frame.gray");
    var worst: u8 = 0;
    for (0..size * size) |i| {
        const texel = field[i * 4 ..][0..4];
        for (texel[0..3]) |channel| worst = @max(worst, @max(channel, reference[i]) - @min(channel, reference[i]));
        try testing.expectEqual(@as(u8, 255), texel[3]);
    }
    try testing.expect(worst <= 3);
    // And each backend's own frame, pinned: Vulkan's on the Arc A750 (Step 12).
    const pin: ?u64 = switch (rhi.backend) {
        .metal => 0xc1314e1926f786c4,
        .vulkan => 0xa38eafe654a88735,
        else => null,
    };
    if (pin) |hash| try testing.expectEqual(hash, std.hash.Wyhash.hash(0, field));
}

test "a kerned two-line string reads back its pinned frame, inside its measured box" {
    const gpa = testing.allocator;
    var font = try GlyphTestFont.initKerned();
    defer font.deinit();
    const size = 64;
    const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = size, .height = size } });
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{});
    defer renderer.deinit();
    const readback = try device.createBuffer(.{ .size = size * size * 4, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer device.destroyBuffer(readback);

    const options: TextOptions = .{ .position = .init(5, 6), .tint = .white };
    // The kerned line is the wider, so the kerning decides the box.
    const text = "AA\nC";
    try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, size, size) } });
    try renderer.setView(.screen);
    try renderer.drawGlyphs(&font.chain(), 20, text, options);

    const ctx = try device.beginFrame();
    const cmd = try device.beginCommandBuffer();
    try renderer.prepare(cmd, ctx);
    const pass = try cmd.beginRenderPass(.{
        .label = "glyph frame",
        .color = &.{.{
            .texture = ctx.surface_texture,
            .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
            .store = .store,
            .initial_state = .undefined,
            .final_state = .present,
        }},
    });
    try renderer.record(pass);
    pass.end();
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = ctx.surface_texture, .size = .{ .width = size, .height = size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try device.endFrame();
    try testing.expectEqual(@as(u32, 3), renderer.frameStats().glyphs);
    if (rhi.backend == .null) {
        try testing.expectEqual(@as(usize, 0), device.violationCount());
        return;
    }
    device.waitIdle();

    // The measured box: 24 wide (the first line's kerned advance), two 20-pixel lines.
    const box = text_mod.measureFace(.one(&font.font), .{ .font = .none, .pixel_size = 20 }, text, options);
    try testing.expectEqual(core.math.Vec2.init(24, 40), box);
    const bytes = try device.mapBuffer(readback);
    defer device.unmapBuffer(readback);
    var lit: usize = 0;
    var min_x: usize = size;
    var max_x: usize = 0;
    var min_y: usize = size;
    var max_y: usize = 0;
    for (0..size) |y| for (0..size) |x| {
        const texel = bytes[(y * size + x) * 4 ..][0..4];
        if (texel[0] == 0 and texel[1] == 0 and texel[2] == 0) continue;
        lit += 1;
        min_x = @min(min_x, x);
        max_x = @max(max_x, x);
        min_y = @min(min_y, y);
        max_y = @max(max_y, y);
    };
    try testing.expect(lit > 0);
    // Every lit pixel is inside the measured box at the string's position. Unkerned, the
    // second 'A' would reach column 5 + 25 and the box would be 26 wide.
    try testing.expect(min_x >= 5 and max_x < 5 + 24);
    try testing.expect(min_y >= 6 and max_y < 6 + 40);
    try testing.expectEqual(@as(usize, 5 + 23), max_x);
    // Every backend draws Metal's frame within 3/255 a channel (text.md Step 7's exit). The
    // tint is white over black, so the frame is grey: `testdata/glyph_frame.gray` is its one
    // channel, read back on Metal.
    const reference = @embedFile("testdata/glyph_frame.gray");
    var worst: u8 = 0;
    for (0..size * size) |i| {
        const texel = bytes[i * 4 ..][0..4];
        for (texel[0..3]) |channel| worst = @max(worst, @max(channel, reference[i]) - @min(channel, reference[i]));
        try testing.expectEqual(@as(u8, 255), texel[3]);
    }
    try testing.expect(worst <= 3);
    // And each backend's own frame, pinned: Vulkan's on the Arc A750 (text.md Step 7).
    const pin: ?u64 = switch (rhi.backend) {
        .metal => 0xd0cd82defcf10cf0,
        .vulkan => 0xcb5c44c3f6fc4bf9,
        else => null,
    };
    if (pin) |hash| try testing.expectEqual(hash, std.hash.Wyhash.hash(0, bytes[0 .. size * size * 4]));
}

test "a mixed Latin and Georgian line takes Georgian from the fallback, and reads back its pinned frame" {
    const gpa = testing.allocator;
    var go = try GlyphTestFont.initTtf(asset.test_fonts.go_regular);
    defer go.deinit();
    var georgian = try GlyphTestFont.initSpec(asset.sfnt_fixture.georgian());
    defer georgian.deinit();
    // Go Regular has no Georgian, so ა and ბ fall to the fixture, keyed by its own handle.
    var chain: ResolvedFace = .{};
    chain.add(go.ref());
    chain.add(.{ .id = 2, .revision = 0, .font = &georgian.font });
    const size = 64;
    const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = size, .height = size } });
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{});
    defer renderer.deinit();
    const readback = try device.createBuffer(.{ .size = size * size * 4, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer device.destroyBuffer(readback);

    const options: TextOptions = .{ .position = .init(4, 8), .tint = .white };
    const text = "K\u{10D0}a\u{10D1}1";
    try renderer.begin(.{ .camera = .{ .viewport = .init(0, 0, size, size) } });
    try renderer.setView(.screen);
    try renderer.drawGlyphs(&chain, 20, text, options);
    // The pages hold the fallback's two glyphs under its handle, and no `.notdef` of either.
    const cache = &renderer.glyph_pages.?.cache;
    try testing.expect(cache.map.contains(.{ .id = 2, .revision = 0, .glyph = 2, .size = 20 }));
    try testing.expect(cache.map.contains(.{ .id = 2, .revision = 0, .glyph = 3, .size = 20 }));
    try testing.expect(!cache.map.contains(.{ .id = 1, .revision = 0, .glyph = 0, .size = 20 }));
    try testing.expect(!cache.map.contains(.{ .id = 2, .revision = 0, .glyph = 0, .size = 20 }));

    const ctx = try device.beginFrame();
    const cmd = try device.beginCommandBuffer();
    try renderer.prepare(cmd, ctx);
    const pass = try cmd.beginRenderPass(.{
        .label = "fallback frame",
        .color = &.{.{
            .texture = ctx.surface_texture,
            .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
            .store = .store,
            .initial_state = .undefined,
            .final_state = .present,
        }},
    });
    try renderer.record(pass);
    pass.end();
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = ctx.surface_texture, .size = .{ .width = size, .height = size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = ctx.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try device.endFrame();
    try testing.expectEqual(@as(u32, 5), renderer.frameStats().glyphs);
    if (rhi.backend == .null) {
        try testing.expectEqual(@as(usize, 0), device.violationCount());
        return;
    }
    device.waitIdle();

    const box = text_mod.measureFace(chain.fonts(), .{ .font = .none, .pixel_size = 20 }, text, options);
    const bytes = try device.mapBuffer(readback);
    defer device.unmapBuffer(readback);
    var max_x: usize = 0;
    var min_x: usize = size;
    for (0..size) |y| for (0..size) |x| {
        const texel = bytes[(y * size + x) * 4 ..][0..4];
        if (texel[0] == 0 and texel[1] == 0 and texel[2] == 0) continue;
        min_x = @min(min_x, x);
        max_x = @max(max_x, x);
    };
    // The ink is inside the measured width, which the walk drew.
    try testing.expect(min_x >= 4 and @as(f32, @floatFromInt(max_x)) < 4 + box.x);
    // Each Georgian glyph is the fixture's solid shape: its middle is fully lit.
    var layout: text_mod.FaceLayout = .initIn(chain.fonts(), 20, text, options, .down);
    var fallen: usize = 0;
    while (layout.next()) |placed| {
        if (placed.font != 1) continue;
        fallen += 1;
        const cx: usize = @intFromFloat(placed.position.x + placed.size.x / 2);
        const cy: usize = @intFromFloat(placed.position.y + placed.size.y / 2);
        try testing.expectEqual(@as(u8, 255), bytes[(cy * size + cx) * 4]);
    }
    try testing.expectEqual(@as(usize, 2), fallen);
    // Every backend draws Metal's frame within 3/255 a channel (`localization.md` §11.2):
    // `testdata/fallback_frame.gray` is its one channel, read back on Metal.
    const reference = @embedFile("testdata/fallback_frame.gray");
    var worst: u8 = 0;
    for (0..size * size) |i| {
        const texel = bytes[i * 4 ..][0..4];
        for (texel[0..3]) |channel| worst = @max(worst, @max(channel, reference[i]) - @min(channel, reference[i]));
    }
    try testing.expect(worst <= 3);
    // And each backend's own frame, pinned: Vulkan's on the Arc A750 (Step 8).
    const pin: ?u64 = switch (rhi.backend) {
        .metal => 0xc7c316ff267c86dd,
        .vulkan => 0x6b871ab69f7c3fed,
        else => null,
    };
    if (pin) |hash| try testing.expectEqual(hash, std.hash.Wyhash.hash(0, bytes[0 .. size * size * 4]));
}
