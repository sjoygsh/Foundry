//! Foundry's 3D renderer: registered shading models, resident resources and ordered draws.
//!
//! Design: `docs/design/meshes.md` §7, ADR-0049 and ADR-0054.

const std = @import("std");
const core = @import("core");
const rhi = @import("rhi");
const asset = @import("asset");
const skinning = @import("skinning.zig");

const camera_mod = @import("camera.zig");
const frustum_mod = @import("frustum.zig");
const lighting = @import("lighting.zig");
const tone_mod = @import("tone.zig");
const capture_mod = @import("capture.zig");
const shadow_atlas = @import("shadow_atlas.zig");
pub const Light = lighting.Light;
pub const max_lights = lighting.max_lights;
const Allocator = std.mem.Allocator;
const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.render3d);

pub const lit_id = core.ContentId.fromString("foundry:shading.lit");

pub const unlit_id = core.ContentId.fromString("foundry:shading.unlit");
/// M29's particle model (`particles.md` §5, ADR-0064).
pub const particle_id = core.ContentId.fromString("foundry:shading.particle");

pub const StreamSet = struct {
    bits: u8 = 0,

    pub fn has(self: StreamSet, semantic: asset.MeshSemantic) bool {
        return self.bits & (@as(u8, 1) << @intCast(semantic.slot())) != 0;
    }

    pub fn contains(self: StreamSet, required: StreamSet) bool {
        return self.bits & required.bits == required.bits;
    }

    pub fn of(comptime semantics: []const asset.MeshSemantic) StreamSet {
        var bits: u8 = 0;
        inline for (semantics) |semantic| bits |= @as(u8, 1) << @intCast(semantic.slot());
        return .{ .bits = bits };
    }
};

pub const MaterialFields = packed struct(u8) {
    base_color: bool = false,
    base_color_texture: bool = false,
    alpha: bool = false,
    metallic_roughness: bool = false,
    normal: bool = false,
    occlusion: bool = false,
    emissive: bool = false,
    casts_shadow: bool = false,
};

pub const ShaderStage = struct {
    bytes: []const u8,
    entry: []const u8,
};

pub const ShadingVariants = struct {
    /// Optional subsets in colour, UV0, tangent order (required streams add no bit).
    /// Stage byte/entry storage is borrowed; registration copies the descriptor slices.
    vertex: []const ShaderStage,
    /// Opaque/blend share index 0; mask is index 1; normal mapping adds 2.
    fragment: []const ShaderStage,
};

pub const ShadingFeatures = struct {
    normal_mapping: bool = false,
    /// Never culled, whatever a material's `double_sided` says: a particle's quad may face
    /// away (`particles.md` §5).
    two_sided: bool = false,
};

pub const ShadingModel = struct {
    id: core.ContentId,
    requires: StreamSet,
    optional: StreamSet = .{},
    reads: MaterialFields = .{},
    features: ShadingFeatures = .{},
    variants: ShadingVariants,
};

pub const AlphaMode = enum { @"opaque", mask, blend };
pub const Filter = enum { nearest, linear };
pub const Wrap = enum { clamp, repeat, mirror };

pub const Texture = opaque {};
pub const TextureHandle = core.Handle(Texture);
pub const TextureOptions = struct {
    filter: Filter = .linear,
    wrap: Wrap = .repeat,
    color_space: asset.ColorSpace = .srgb,
    mipmaps: bool = false,
    label: []const u8 = "render3d texture",
};

/// A rectangle of a texture's level 0, in texels from its top-left corner.
pub const TextureRegion = struct {
    x: u32 = 0,
    y: u32 = 0,
    width: u32,
    height: u32,
};

pub const Material = opaque {};
pub const MaterialHandle = core.Handle(Material);
pub const MaterialDesc = struct {
    shading: core.ContentId = unlit_id,
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    base_color_texture: TextureHandle = .none,
    alpha_mode: AlphaMode = .@"opaque",
    alpha_cutoff: f32 = 0.5,
    double_sided: bool = false,
    metallic: f32 = 0,
    roughness: f32 = 1,
    metallic_roughness_texture: TextureHandle = .none,
    normal_texture: TextureHandle = .none,
    normal_scale: f32 = 1,
    occlusion_texture: TextureHandle = .none,
    occlusion_strength: f32 = 1,
    emissive: [3]f32 = .{ 0, 0, 0 },
    emissive_texture: TextureHandle = .none,
    emissive_strength: f32 = 1,
    casts_shadow: bool = true,
};

fn builtinStage(comptime name: []const u8, comptime metal_entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("unlit_metallib"), .entry = metal_entry },
        .null => .{ .bytes = "null-backend-shader", .entry = metal_entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}

fn toneStage(comptime name: []const u8, comptime metal_entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("tone_metallib"), .entry = metal_entry },
        .null => .{ .bytes = "null-backend-shader", .entry = metal_entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}

/// The bloom chain's two fragment stages (`tone.md` §6), drawn by its own full-screen vertex.
fn bloomStage(comptime name: []const u8, comptime metal_entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("bloom_metallib"), .entry = metal_entry },
        .null => .{ .bytes = "null-backend-shader", .entry = metal_entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}

/// The sky pass's two stages (`environment.md` §9), engine-owned and embedded (ADR-0019).
fn skyStage(comptime name: []const u8, comptime metal_entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("sky_metallib"), .entry = metal_entry },
        .null => .{ .bytes = "null-backend-shader", .entry = metal_entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}

fn unlitModel() ShadingModel {
    return .{
        .id = unlit_id,
        .requires = StreamSet.of(&.{.position}),
        .optional = StreamSet.of(&.{ .uv0, .color }),
        .reads = .{ .base_color = true, .base_color_texture = true, .alpha = true, .casts_shadow = true },
        .variants = .{
            .vertex = comptime &.{
                builtinStage("unlit_vertex_spirv", "vertexMain"),
                builtinStage("unlit_color_vertex_spirv", "vertexColor"),
                builtinStage("unlit_uv_vertex_spirv", "vertexUv"),
                builtinStage("unlit_uv_color_vertex_spirv", "vertexUvColor"),
            },
            .fragment = comptime &.{
                builtinStage("unlit_fragment_spirv", "fragmentMain"),
                builtinStage("unlit_mask_fragment_spirv", "fragmentMask"),
            },
        },
    };
}

fn particleStage(comptime name: []const u8, comptime entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("particle_metallib"), .entry = entry },
        .null => .{ .bytes = "null-backend-shader", .entry = entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}

/// Premultiplied vertex colour, emission plus ambient, pre-exposed; no shadows, no culling
/// (`particles.md` §5). Its vertex stage is unlit's position-UV-colour one, unchanged.
fn particleModel() ShadingModel {
    return .{
        .id = particle_id,
        .requires = StreamSet.of(&.{ .position, .uv0, .color }),
        .reads = .{ .base_color = true, .base_color_texture = true, .alpha = true, .emissive = true },
        .features = .{ .two_sided = true },
        .variants = .{
            .vertex = comptime &.{builtinStage("unlit_uv_color_vertex_spirv", "vertexUvColor")},
            .fragment = comptime &.{
                particleStage("particle_fragment_0_spirv", "fragmentParticle"),
                particleStage("particle_fragment_1_spirv", "fragmentParticleMask"),
            },
        },
    };
}

fn litStage(comptime name: []const u8, comptime entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("lit_metallib"), .entry = entry },
        .null => .{ .bytes = "null-backend-shader", .entry = entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}

fn shadowStage(comptime name: []const u8, comptime entry: []const u8) ShaderStage {
    return switch (rhi.backend) {
        .metal => .{ .bytes = @embedFile("shadow_metallib"), .entry = entry },
        .null => .{ .bytes = "null-backend-shader", .entry = entry },
        .vulkan => .{ .bytes = @embedFile(name), .entry = "main" },
    };
}
fn shadowVertexStages() [4]ShaderStage {
    return .{ shadowStage("shadow_vertex_0_spirv", "vertexMain"), shadowStage("shadow_vertex_1_spirv", "vertexColor"), shadowStage("shadow_vertex_2_spirv", "vertexUv"), shadowStage("shadow_vertex_3_spirv", "vertexUvColor") };
}
fn shadowFragmentStages() [3]ShaderStage {
    return .{ shadowStage("shadow_fragment_0_spirv", "fragmentMain"), shadowStage("shadow_fragment_1_spirv", "fragmentMask"), shadowStage("shadow_fragment_2_spirv", "fragmentTranslucent") };
}

fn litModel() ShadingModel {
    return .{
        .id = lit_id,
        .requires = StreamSet.of(&.{ .position, .normal }),
        .optional = StreamSet.of(&.{ .color, .uv0, .tangent }),
        .reads = .{ .base_color = true, .base_color_texture = true, .alpha = true, .metallic_roughness = true, .normal = true, .occlusion = true, .emissive = true, .casts_shadow = true },
        .features = .{ .normal_mapping = true },
        .variants = .{
            .vertex = comptime &.{
                litStage("lit_vertex_0_spirv", "vertexLit0"),
                litStage("lit_vertex_1_spirv", "vertexLit1"),
                litStage("lit_vertex_2_spirv", "vertexLit2"),
                litStage("lit_vertex_3_spirv", "vertexLit3"),
                litStage("lit_vertex_4_spirv", "vertexLit4"),
                litStage("lit_vertex_5_spirv", "vertexLit5"),
                litStage("lit_vertex_6_spirv", "vertexLit6"),
                litStage("lit_vertex_7_spirv", "vertexLit7"),
            },
            .fragment = comptime &.{
                litStage("lit_fragment_0_spirv", "fragmentLit0"),
                litStage("lit_fragment_1_spirv", "fragmentLit1"),
                litStage("lit_fragment_2_spirv", "fragmentLit2"),
                litStage("lit_fragment_3_spirv", "fragmentLit3"),
            },
        },
    };
}

pub const Extent2D = struct {
    width: u32,
    height: u32,

    pub fn isEmpty(self: Extent2D) bool {
        return self.width == 0 or self.height == 0;
    }

    pub fn eql(a: Extent2D, b: Extent2D) bool {
        return a.width == b.width and a.height == b.height;
    }
};

pub const Config = struct {
    jobs: core.Jobs = core.jobs.serial,
    max_skinned_vertices: u32 = 262_144,
    frames_in_flight: u32 = 2,
    sample_count: u32 = 4,
    /// Frustum culling (§7.6). Off exists for the equivalence test and a sample's
    /// `--cull=off`; it is not a game setting, because culling never changes a pixel.
    cull: bool = true,
    shadow_size: u32 = 2048,
    /// Reversed-Z depth moves away from the light with negative raster bias.
    shadow_bias_constant: f32 = -1,
    shadow_bias_slope: f32 = -1,
    shadow_bias_clamp: f32 = 0,
    /// Receiver offset in world-space shadow texels, along its geometric normal.
    shadow_normal_offset: f32 = 1.5,
    /// Cascades for the directional caster, 1 to 4, each a `shadow_size` tile of one atlas
    /// (`shadows-cascaded.md` §3, §4, ADR-0079). One is M22's single map. `shadow_size = 0`
    /// still turns shadows off.
    shadow_cascades: u32 = 4,
    /// The practical split's weight, 0 (uniform) to 1 (logarithmic).
    shadow_split_lambda: f32 = 0.75,
    /// The fraction of each cascade's depth range blended with the next, 0 to 0.5.
    shadow_cascade_blend: f32 = 0.1,
    /// The atlas's square pages, each `2 * shadow_size` a side, 1 to 4 (`shadows-local.md` §4):
    /// one holds the four cascades, the rest local tiles. Its width must fit the device.
    shadow_atlas_pages: u32 = 2,
    /// A local light's tile side, powers of two from 128 to a page's side, min at most max (§5).
    shadow_local_min: u32 = 256,
    shadow_local_max: u32 = 1024,
    /// A local tile's near plane, and its far plane when the light's range is 0, metres (§6).
    shadow_local_near: f32 = 0.05,
    shadow_local_far: f32 = 50,
    /// The depth bias of spot tiles and point faces, beside the cascades' (§3).
    shadow_local_bias_constant: f32 = -1,
    shadow_local_bias_slope: f32 = -1,
    shadow_local_bias_clamp: f32 = 0,
    /// Blended materials cast coloured shadows through a colour atlas made on first need (§9).
    shadow_translucent: bool = true,
    /// The widest penumbra, in texels, 1.5 to 32 (§10); local tiles widen by it.
    shadow_penumbra_max: f32 = 12,
    /// Anisotropic filtering for linear, mipmapped material textures, 1 (none) to 16: a floor
    /// seen at a grazing angle stays sharp instead of blurring to its smallest level. A device
    /// that has less samples with what it has (`rhi.resource.SamplerDesc.max_anisotropy`).
    max_anisotropy: u8 = 8,
};

pub const FrameView = struct {
    camera: camera_mod.Camera,
    target_size: Extent2D,
    clear_color: [4]f32 = .{ 0, 0, 0, 1 },
    exposure_ev100: ?f32 = null,
    ambient: [3]f32 = .{ 0, 0, 0 },
    shadow_distance: f32 = 25,
    /// Colour each receiver by the cascade it reads (`shadows-cascaded.md` §5), a debug view.
    shadow_tint: bool = false,
    /// Point and spot lights cast (`shadows-local.md` §11); false draws M39's frame, so a
    /// sample can compare.
    local_shadows: bool = true,
    /// The one environment lighting this frame (`environment.md` §4): its harmonics and its
    /// specular cube light every lit draw, added to `ambient`. Null is M40's frame exactly. An
    /// environment not yet written lights nothing.
    environment: ?EnvironmentHandle = null,
    /// Scales the environment's light, 0 to 65504.
    environment_intensity: f32 = 1,
    /// Radians about +Y that the environment is turned by.
    environment_rotation: f32 = 0,
    /// The camera's response this frame (`tone.md` §8): its curve, grade and table. Null is
    /// M41's frame exactly, Neutral with no grade.
    tone: ?ToneHandle = null,
};

/// A prefiltered environment on the GPU (`environment.md` §7.4): its specular cube and its
/// harmonics, owned by its creator, written whole and replaced in place behind its handle.
pub const Environment = opaque {};
pub const EnvironmentHandle = core.Handle(Environment);

/// A camera's response on the GPU (`tone.md` §8, ADR-0093): its curve, its grade folded into
/// the tone pass's constants, and its display table as a `d2` strip. Owned by its creator.
pub const Tone = opaque {};
pub const ToneHandle = core.Handle(Tone);

/// What a tone is made from. The renderer copies everything: the caller may free `lut` at once.
pub const ToneDesc = struct {
    /// What `Stats` reports while this tone draws a frame, `Content`'s record ID.
    name: ?core.ContentId = null,
    curve: asset.tone.Curve = .neutral,
    /// Null grades nothing; `tone.fold` makes one from a `foundry:color_grade`.
    grade: ?tone_mod.Folded = null,
    lut: ?*const asset.color_lut.ColorLut = null,
    /// Null, or a strength of 0, draws no chain (`tone.md` §6).
    bloom: ?asset.tone.Bloom = null,
    /// Non-null measures each frame drawn with this tone (`tone.md` §5.1): an automatic
    /// exposure's percentiles and centre weight.
    metering: ?tone_mod.Metering = null,
};

/// One granted tile, as a host reports it (`shadows-local.md` §11).
pub const ShadowTile = struct {
    /// The light's submission index.
    light: u32,
    kind: enum { cascade, spot, face },
    /// The cascade's index, or the face's (+X, -X, +Y, -Y, +Z, -Z), or 0 for a spot.
    index: u32,
    tile: shadow_atlas.Tile,
};

pub const Mesh = opaque {};
pub const MeshHandle = core.Handle(Mesh);

pub const MeshDraw = struct {
    mesh: MeshHandle,
    submesh: u32 = 0,
    material: MaterialHandle,
    world: Mat4,
    /// Copied at submission; required exactly for a skinned mesh.
    skin: ?[]const Mat4 = null,
};

pub const Stats = struct {
    draws: u32 = 0,
    triangles: u32 = 0,
    pipeline_binds: u32 = 0,
    culled: u32 = 0,
    blended: u32 = 0,
    lights: u32 = 0,
    /// Every caster draw into the atlas: the cascades', the local tiles' and the translucent.
    shadow_draws: u32 = 0,
    /// Casters culled, once for each tile that culled them.
    shadow_culled: u32 = 0,
    /// Cascades fitted this frame, 0 when nothing casts.
    shadow_cascades: u32 = 0,
    shadow_cascade_draws: [lighting.max_cascades]u32 = @splat(0),
    /// Tiles granted this frame, cascades included (`shadows-local.md` §11).
    shadow_tiles: u32 = 0,
    /// Point and spot lights granted tiles, those the camera cannot see, and those the atlas or
    /// the tile limit had no room for (§5).
    shadow_local_lights: u32 = 0,
    shadow_lights_unseen: u32 = 0,
    shadow_lights_dropped: u32 = 0,
    /// Caster draws into local tiles, and translucent caster draws (§9); both are in
    /// `shadow_draws`.
    shadow_local_draws: u32 = 0,
    shadow_translucent_draws: u32 = 0,
    skinned_draws: u32 = 0,
    skinned_vertices: u32 = 0,
    skin_budget_dropped: u32 = 0,
    /// Retained lights the frame had no room for (`Instances.submit`).
    instance_lights_dropped: u32 = 0,
    /// Retained directional lights that asked for the frame's one directional shadow after it
    /// was taken, and lit without it (`Instances.submit`).
    instance_shadows_dropped: u32 = 0,
    /// Retained instances a reload left undrawable this frame (`Instances.submit`).
    instances_refused: u32 = 0,
    /// Draws of a requested model whose parts were still loading (`Content.drawModel`), which
    /// submitted nothing.
    pending_models: u32 = 0,
    /// Since the previous `begin` (`runtime-geometry.md` §4.3): uploads happen between frames,
    /// so they are counted into the frame that follows them.
    mesh_updates: u32 = 0,
    texture_writes: u32 = 0,
    uploaded_bytes: u64 = 0,
    /// `Particles.prepare` before `begin` (`particles.md` §6), folded in as uploads are.
    particle_emitters: u32 = 0,
    particles: u32 = 0,
    particle_emitters_culled: u32 = 0,
    /// Spawns a full store refused since the previous frame.
    particles_dropped: u32 = 0,
    /// Instances whose record or material a reload removed or broke.
    particle_emitters_refused: u32 = 0,
    /// The content ID of the environment that lit the frame (`environment.md` §10): null when
    /// none did, an empty or pending one included, or when it was made without one.
    environment: ?core.ContentId = null,
    /// Whether the sky pass drew: exactly when a written environment lit the frame.
    sky_drawn: bool = false,
    /// The frame's tone (`tone.md` §9): its content ID, null when none or made without one;
    /// its curve, null when no tone; the exposure the frame drew with; the latest measurement's
    /// mean luminance in cd/m² and how many frames ago it was drawn, null before the first; and
    /// how many bloom levels were drawn, down to the measured one when only measuring.
    tone: ?core.ContentId = null,
    curve: ?asset.tone.Curve = null,
    exposure_ev100: ?f32 = null,
    measured_luminance: ?f32 = null,
    measurement_age: ?u64 = null,
    bloom_levels: u32 = 0,
};

/// What `Particles.prepare` reports for the frame that follows it.
pub const ParticleCounts = struct {
    emitters: u32 = 0,
    particles: u32 = 0,
    culled: u32 = 0,
    dropped: u32 = 0,
    refused: u32 = 0,
};

/// What `begin` folds into the frame's `Stats`.
const UploadCounts = struct {
    mesh_updates: u32 = 0,
    texture_writes: u32 = 0,
    uploaded_bytes: u64 = 0,
};

pub const Error = error{
    InvalidConfig,
    InvalidCamera,
    InvalidMesh,
    InvalidMaterial,
    InvalidTexture,
    InvalidSubmesh,
    InvalidTransform,
    InvalidFrameSlot,
    InvalidLight,
    TooManyLights,
    InvalidShadowCaster,
    MissingStream,
    UnknownShadingModel,
    DuplicateShadingModel,
    InvalidShadingModel,
    InvalidMaterialValue,
    WrongColorSpace,
    TextureTooLarge,
    NotRecording,
    DepthFormatUnsupported,
    InvalidSkinCount,
    InvalidSkinMatrix,
    UnexpectedSkin,
    MissingSkin,
    /// A write between `begin` and the end of `recordFrame` (`runtime-geometry.md` §4.2).
    InFrame,
    /// `writeTexture` on a mipmapped texture, whose chain one region cannot keep consistent.
    HasMips,
    /// `writeTextureChain` on a texture made without mips.
    NoMips,
    InvalidRegion,
    InvalidPixelLength,
    TextureSizeMismatch,
    InvalidMipChain,
    /// A stale environment handle, or a prefiltered environment whose shape is not one
    /// `asset.environment.prefilter` makes (`environment.md` §7.4).
    InvalidEnvironment,
    /// A stale tone handle, or a grade whose values are not finite, or a table whose size is
    /// not 2 to 64 or whose texels disagree with it (`tone.md` §8).
    InvalidTone,
    /// A picture with a side outside `capture.min_side` to `capture.max_side`.
    InvalidCaptureSize,
    /// A picture is already asked for and its answer not yet taken: one at a time.
    CaptureInFlight,
} || asset.MeshError || rhi.ResourceError || rhi.MapError || rhi.CommandError || rhi.VertexUpdateError || Allocator.Error;

/// A kept upload buffer (M27 Step 10). `reusable_from` is the first frame in which no
/// submitted copy can still be reading it.
const Staging = struct {
    buffer: rhi.BufferHandle,
    size: u64,
    reserved: bool = false,
    mapped: bool = false,
    reusable_from: u64 = 0,
};

/// Mapped upload memory a staged load holds from its prepare to its finish.
pub const StagingReservation = struct {
    buffer: rhi.BufferHandle,
    bytes: []u8,
};

/// What the staging buffers kept between loads may hold: a few 2048² chains, which the gallery
/// loads two at a time on the default pool.
const max_kept_staging: u64 = 64 << 20;
/// Frames without a reservation after which every idle staging buffer is given back.
const staging_idle_frames: u64 = 300;
/// Where each of a mesh's streams starts in its staging buffer: a multiple of every texel and
/// index size, and of the 4 bytes Vulkan asks of a copy's offset.
const staging_alignment: u64 = 16;

const MeshState = struct {
    vertex_buffers: [rhi.pipeline.max_vertex_buffers]rhi.BufferHandle = @splat(.none),
    /// What each vertex buffer holds, which an update may fill with fewer bytes (§5.1).
    vertex_capacity: [rhi.pipeline.max_vertex_buffers]u64 = @splat(0),
    formats: [rhi.pipeline.max_vertex_buffers]?asset.MeshVertexFormat = @splat(null),
    stream_mask: u8,
    index_buffer: rhi.BufferHandle,
    index_capacity: u64 = 0,
    index_format: asset.MeshIndexFormat,
    submeshes: []asset.Submesh,
    bounds: asset.MeshAabb,
    /// One box per submesh, over the positions its indices reach: what a rigid draw is culled
    /// and sorted by, since one draw is one submesh. Computed at upload (`meshes.md` §13).
    submesh_bounds: []asset.MeshAabb = &.{},
    skin: ?skinning.Bind = null,
    /// Destroyed inside a frame's submission window: no longer drawable, still recorded for
    /// the draws already submitted, and freed when the window closes (§4.2).
    doomed: bool = false,
};

/// Each submesh's box, over exactly the positions its indices reach. `mesh` is validated, so
/// every index is in range and every position finite. Pure: `Uploads` runs it on the pool,
/// with `validate`, so a large mesh's finish does neither on the main thread (§6).
pub fn submeshBounds(gpa: Allocator, mesh: asset.Mesh) Allocator.Error![]asset.MeshAabb {
    const positions = for (mesh.streams) |stream| {
        if (stream.semantic == .position) break stream.bytes;
    } else unreachable; // `validate` requires a position stream.
    const out = try gpa.alloc(asset.MeshAabb, mesh.submeshes.len);
    const width = mesh.index_format.size();
    for (mesh.submeshes, out) |submesh, *box| {
        var first = true;
        for (0..submesh.index_count) |n| {
            const at = (@as(usize, submesh.first_index) + n) * width;
            const index: usize = switch (mesh.index_format) {
                .uint16 => std.mem.readInt(u16, mesh.indices[at..][0..2], .little),
                .uint32 => std.mem.readInt(u32, mesh.indices[at..][0..4], .little),
            };
            const bytes = positions[index * 12 ..][0..12];
            const p = Vec3.init(
                @bitCast(std.mem.readInt(u32, bytes[0..4], .little)),
                @bitCast(std.mem.readInt(u32, bytes[4..8], .little)),
                @bitCast(std.mem.readInt(u32, bytes[8..12], .little)),
            );
            if (first) {
                box.* = .{ .min = p, .max = p };
                first = false;
            } else {
                box.min = Vec3.init(@min(box.min.x, p.x), @min(box.min.y, p.y), @min(box.min.z, p.z));
                box.max = Vec3.init(@max(box.max.x, p.x), @max(box.max.y, p.y), @max(box.max.z, p.z));
            }
        }
        // A submesh with no index draws nothing; the mesh's box is the safe answer.
        if (first) box.* = mesh.bounds;
    }
    return out;
}

/// What a caller has already worked out about a mesh, off the main thread: that it validates,
/// and its submeshes' boxes (`submeshBounds`). `uploadMesh` then does neither again.
pub const PreparedMesh = struct { submesh_bounds: []const asset.MeshAabb };

/// One stream, or the indices (`slot == null`), and where it starts in a mesh's staging.
const MeshPiece = struct { slot: ?usize, bytes: []const u8, offset: u64 };
const MeshPieces = [rhi.pipeline.max_vertex_buffers + 1]MeshPiece;

/// What of `mesh` reaches the GPU, in order, and the staging it needs: every stream but the
/// influences, and none of a skinned mesh's first three, which skinning writes per frame
/// (M24); then the indices. A pure function of the mesh, so a fill on another thread lays
/// out exactly what `uploadMesh` copies (§6).
fn meshPieces(mesh: asset.Mesh, out: *MeshPieces) struct { count: usize, size: u64 } {
    var count: usize = 0;
    var size: u64 = 0;
    for (mesh.streams) |stream| {
        const slot: usize = stream.semantic.slot();
        if (stream.semantic == .joints or stream.semantic == .weights) continue;
        if (mesh.joint_bounds.len != 0 and slot <= 2) continue;
        out[count] = .{ .slot = slot, .bytes = stream.bytes, .offset = size };
        count += 1;
        size += std.mem.alignForward(u64, stream.bytes.len, staging_alignment);
    }
    out[count] = .{ .slot = null, .bytes = mesh.indices, .offset = size };
    return .{ .count = count + 1, .size = size + mesh.indices.len };
}

/// Whether each of `chain`'s levels is the size `size`'s level of that index is, with its
/// bytes inside the chain. A chain is untrusted input: nothing else checks its offsets.
fn chainShaped(chain: asset.MipChain, size: rhi.resource.Extent2D) bool {
    for (chain.levels, 0..) |level, i| {
        const expected = size.mipLevel(@intCast(i));
        if (level.width != expected.width or level.height != expected.height) return false;
        if (level.offset > chain.bytes.len or level.byteSize() > chain.bytes.len - level.offset) return false;
    }
    return true;
}

/// The staging bytes a validated mesh's upload needs (§6): what `Uploads` reserves.
pub fn meshStagingSize(mesh: asset.Mesh) u64 {
    var pieces: MeshPieces = undefined;
    return meshPieces(mesh, &pieces).size;
}

/// Copies a validated mesh into staging laid out as `uploadMesh` reads it. Pure, and safe on
/// any thread: `Uploads` runs it on the pool.
pub fn fillMeshStaging(mesh: asset.Mesh, bytes: []u8) void {
    var pieces: MeshPieces = undefined;
    const layout = meshPieces(mesh, &pieces);
    std.debug.assert(bytes.len >= layout.size);
    for (pieces[0..layout.count]) |piece| @memcpy(bytes[piece.offset..][0..piece.bytes.len], piece.bytes);
}

const TextureState = struct {
    gpu: rhi.TextureHandle,
    sampler: rhi.SamplerHandle,
    color_space: asset.ColorSpace,
    mipmaps: bool,
    /// Fixed for the texture's life: a write changes texels, never these (§5.2).
    size: rhi.resource.Extent2D,
    levels: u32,
    /// Live materials whose bind group names this texture (`runtime-geometry.md` §4.1).
    binds: u32 = 0,
    /// Destroyed while bound: its handle answers nothing, and its GPU object goes with the
    /// last material that binds it.
    released: bool = false,
};

const SamplerKey = struct { filter: Filter, wrap: Wrap, mipmaps: bool };
const SamplerState = struct { key: SamplerKey, handle: rhi.SamplerHandle };

const MaterialUniform = extern struct {
    base_color: [4]f32,
    alpha_cutoff: f32,
    _padding: [3]f32 = @splat(0),
    surface: [4]f32,
    emissive_strength: [4]f32,
};

const MaterialState = struct {
    model: u32,
    desc: MaterialDesc,
    uniform: rhi.BufferHandle,
    group: rhi.BindGroupHandle,
    /// The textures `group` names, defaults included; each holds one of their `binds`.
    bound: [5]TextureHandle,
    /// As `MeshState.doomed`.
    doomed: bool = false,
};

const ModelState = struct {
    desc: ShadingModel,
    vertex: [8]rhi.ShaderModuleHandle,
    fragment: [4]rhi.ShaderModuleHandle,
};

const Cull = enum { back_ccw, back_cw, none };
const PipelineKey = struct {
    model: u32,
    /// Colour, UV0, float colour, required normal, tangent; not the variant index.
    vertex_layout: u5,
    normal_map: bool = false,
    shadow: bool = false,
    alpha: AlphaMode,
    cull: Cull,

    fn eql(a: PipelineKey, b: PipelineKey) bool {
        return a.model == b.model and a.vertex_layout == b.vertex_layout and a.alpha == b.alpha and a.cull == b.cull and a.normal_map == b.normal_map and a.shadow == b.shadow;
    }
};

const PipelineState = struct { key: PipelineKey, pipeline: rhi.RenderPipelineHandle };

/// The transmittance atlas's blend (`shadows-local.md` §9): colour `src·0 + dst·src`, a
/// multiply, and alpha `max`, the translucent depth nearest the light in reversed-Z.
const translucent_blend: rhi.pipeline.BlendState = .{
    .color = .{ .src = .zero, .dst = .src_color, .op = .add },
    .alpha = .{ .src = .one, .dst = .one, .op = .max },
};

const FrameSlot = struct {
    uniform: rhi.BufferHandle,
    group: rhi.BindGroupHandle,
    shadow_group: rhi.BindGroupHandle = .none,
    /// The cube both groups bind at binding 5: an environment's, or the black fallback. A cube
    /// no environment owns any more is destroyed once no slot binds it (`orphan_cubes`).
    bound_cube: rhi.TextureHandle,
    /// Where this slot's frame copied its measured level (`tone.md` §5.1), and what it needs to
    /// be read when the slot comes round again.
    readback: rhi.BufferHandle = .none,
    readback_bytes: u64 = 0,
    pending: ?PendingMeasurement = null,
};

const PendingMeasurement = struct {
    frame: u64,
    width: u32,
    height: u32,
    exposure_scale: f32,
    metering: tone_mod.Metering,
};

/// One environment (`environment.md` §7.4). `cube` is `.none` until it is first written, and
/// such an environment lights nothing.
const EnvironmentState = struct {
    /// What `Stats.environment` reports while this environment lights a frame; never how it is
    /// found, which is its handle (ADR-0063).
    name: ?core.ContentId = null,
    cube: rhi.TextureHandle = .none,
    levels: u32 = 0,
    harmonics: asset.environment.Harmonics = @splat(.{ 0, 0, 0 }),
    doomed: bool = false,
};

const ToneState = struct {
    name: ?core.ContentId = null,
    constants: ToneConstants,
    /// `.none` without a table; the pass then binds the fallback.
    lut: rhi.TextureHandle = .none,
    lut_group: rhi.BindGroupHandle = .none,
    /// The tent's radius in its source level's texels; `constants.bloom[0]` is the strength.
    bloom_radius: f32 = 1,
    curve: asset.tone.Curve = .neutral,
    metering: ?tone_mod.Metering = null,
    doomed: bool = false,
};

/// The tone pass's inline constants, `tone.metal`'s and `tone.frag.glsl`'s `ToneConstants`:
/// the white balance's rows with contrast and saturation in their fourth components, ASC CDL's
/// three, `mode`: the curve (0 Neutral, 1 AgX), whether to grade, and the table's size (0
/// for none), and `bloom`: the strength and, filled when a frame is recorded, one over the
/// chain's level count. `mode`'s last is a picture's reads to a side (`capture.Plan.taps`), 0 for
/// the surface's one. All zero is M41's pass.
pub const ToneConstants = extern struct {
    white_balance: [3][4]f32 = @splat(@splat(0)),
    slope: [4]f32 = @splat(0),
    offset: [4]f32 = @splat(0),
    power: [4]f32 = @splat(0),
    mode: [4]u32 = @splat(0),
    bloom: [4]f32 = @splat(0),

    pub const none: ToneConstants = .{};
};

pub fn toneConstants(desc: ToneDesc) ToneConstants {
    var out: ToneConstants = .{};
    out.mode[0] = @intFromEnum(desc.curve);
    if (desc.grade) |g| {
        out.mode[1] = 1;
        for (0..3) |i| out.white_balance[i] = .{ g.white_balance[i][0], g.white_balance[i][1], g.white_balance[i][2], 0 };
        out.white_balance[0][3] = g.contrast;
        out.white_balance[1][3] = g.saturation;
        out.slope = .{ g.slope[0], g.slope[1], g.slope[2], 0 };
        out.offset = .{ g.offset[0], g.offset[1], g.offset[2], 0 };
        out.power = .{ g.power[0], g.power[1], g.power[2], 0 };
    }
    if (desc.lut) |l| out.mode[2] = l.size;
    if (desc.bloom) |b| out.bloom[0] = b.strength;
    return out;
}

fn validMetering(m: tone_mod.Metering) bool {
    return std.math.isFinite(m.low_percent) and std.math.isFinite(m.high_percent) and m.low_percent >= 0 and
        m.low_percent < m.high_percent and m.high_percent <= 100 and
        std.math.isFinite(m.centre_weight) and m.centre_weight >= 0 and m.centre_weight <= 1;
}

fn validBloom(b: asset.tone.Bloom) bool {
    return std.math.isFinite(b.strength) and b.strength >= 0 and b.strength <= 1 and
        std.math.isFinite(b.radius) and b.radius >= 0.25 and b.radius <= 4;
}

/// The bloom chain's inline constants, `bloom.metal`'s and the GLSL stages' `BloomConstants`:
/// the tent's radius in its source's texels, and 1 for Karis's average on the first level.
const BloomConstants = extern struct {
    parameters: [4]f32,
};

/// Half-size `rgba16_float` levels down from a source (`tone.md` §6), each with a group binding
/// it and the chain's linear sampler, and a group binding the source the same way. Made for a
/// size and remade with the HDR target; level 0 here is the design's level 1.
///
/// The up chain writes its own textures, `ups`, never the down levels: up level `k` is down level
/// `k` plus the tent of up level `k + 1` (or of the smallest down level), read by one shader with
/// no blend and no load. Accumulating into the down levels, which an earlier pass of the same
/// command buffer had sampled, read wrong on Windows/Vulkan (Step 8's Resolution); written once
/// from undefined, every level only ever goes from attachment to sampled.
const BloomChain = struct {
    count: u32 = 0,
    size: Extent2D = .{ .width = 0, .height = 0 },
    levels: [tone_mod.bloom_max_levels]rhi.TextureHandle = @splat(.none),
    groups: [tone_mod.bloom_max_levels]rhi.BindGroupHandle = @splat(.none),
    source: rhi.BindGroupHandle = .none,
    /// Up level `k`, for `k` below `count - 1`; the smallest has none, being its own down level.
    ups: [tone_mod.bloom_max_levels]rhi.TextureHandle = @splat(.none),
    /// Each up pass's inputs: its down level, the sampler, and the next smaller up level.
    up_inputs: [tone_mod.bloom_max_levels]rhi.BindGroupHandle = @splat(.none),
    /// Up level 0 for the tone pass to read, in the tone pass's first group's shape.
    result: rhi.BindGroupHandle = .none,
    up_count: u32 = 0,

    fn init(device: *rhi.Device, layout: rhi.BindGroupLayoutHandle, up_layout: rhi.BindGroupLayoutHandle, sampler: rhi.SamplerHandle, source: rhi.TextureHandle, size: Extent2D) Error!BloomChain {
        var chain: BloomChain = .{ .size = size };
        errdefer chain.deinit(device);
        chain.source = try device.createBindGroup(.{
            .label = "render3d bloom source",
            .layout = layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = source } },
                .{ .binding = 1, .resource = .{ .sampler = sampler } },
            },
        });
        const count = tone_mod.bloomLevels(size.width, size.height);
        while (chain.count < count) : (chain.count += 1) {
            const side = tone_mod.bloomSize(size.width, size.height, chain.count + 1);
            const i = chain.count;
            chain.levels[i] = try device.createTexture(.{
                .label = "render3d bloom level",
                .size = .{ .width = side[0], .height = side[1] },
                .format = .rgba16_float,
                .usage = .{ .render_target = true, .sampled = true, .copy_src = true },
            });
            chain.groups[i] = device.createBindGroup(.{
                .label = "render3d bloom level",
                .layout = layout,
                .entries = &.{
                    .{ .binding = 0, .resource = .{ .sampled_texture = chain.levels[i] } },
                    .{ .binding = 1, .resource = .{ .sampler = sampler } },
                },
            }) catch |err| {
                device.destroyTexture(chain.levels[i]);
                chain.levels[i] = .none;
                return err;
            };
        }
        // From the smallest up, so each up pass's smaller input already exists.
        var k = count -| 1;
        while (k > 0) {
            k -= 1;
            const side = tone_mod.bloomSize(size.width, size.height, k + 1);
            chain.ups[k] = try device.createTexture(.{
                .label = "render3d bloom up",
                .size = .{ .width = side[0], .height = side[1] },
                .format = .rgba16_float,
                .usage = .{ .render_target = true, .sampled = true, .copy_src = true },
            });
            chain.up_count += 1;
            const smaller = if (k + 1 == count - 1) chain.levels[k + 1] else chain.ups[k + 1];
            chain.up_inputs[k] = try device.createBindGroup(.{
                .label = "render3d bloom up",
                .layout = up_layout,
                .entries = &.{
                    .{ .binding = 0, .resource = .{ .sampled_texture = chain.levels[k] } },
                    .{ .binding = 1, .resource = .{ .sampler = sampler } },
                    .{ .binding = 2, .resource = .{ .sampled_texture = smaller } },
                },
            });
        }
        if (count > 1) chain.result = try device.createBindGroup(.{
            .label = "render3d bloom result",
            .layout = layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = chain.ups[0] } },
                .{ .binding = 1, .resource = .{ .sampler = sampler } },
            },
        });
        return chain;
    }

    /// What the tone pass samples: up level 0, or the one down level when there is only one.
    fn resultTexture(self: BloomChain) rhi.TextureHandle {
        return if (self.count > 1) self.ups[0] else self.levels[0];
    }

    fn resultGroup(self: BloomChain) rhi.BindGroupHandle {
        return if (self.count > 1) self.result else self.groups[0];
    }

    fn deinit(self: *BloomChain, device: *rhi.Device) void {
        if (!self.result.isNone()) device.destroyBindGroup(self.result);
        for (self.up_inputs) |g| if (!g.isNone()) device.destroyBindGroup(g);
        for (self.ups) |t| if (!t.isNone()) device.destroyTexture(t);
        for (self.groups[0..self.count]) |g| device.destroyBindGroup(g);
        for (self.levels[0..self.count]) |t| device.destroyTexture(t);
        if (!self.source.isNone()) device.destroyBindGroup(self.source);
        self.* = .{};
    }

    fn levelSize(self: BloomChain, i: u32) Extent2D {
        const side = tone_mod.bloomSize(self.size.width, self.size.height, i + 1);
        return .{ .width = side[0], .height = side[1] };
    }
};

fn validGrade(g: tone_mod.Folded) bool {
    for (g.white_balance) |row| for (row) |v| if (!std.math.isFinite(v)) return false;
    inline for (.{ g.slope, g.offset, g.power }) |v3| for (v3) |v| if (!std.math.isFinite(v)) return false;
    for (g.power) |v| if (v <= 0) return false;
    return std.math.isFinite(g.contrast) and std.math.isFinite(g.saturation);
}

fn validLut(lut: asset.color_lut.ColorLut) bool {
    if (lut.size < asset.color_lut.min_size or lut.size > asset.color_lut.max_size) return false;
    return lut.texels.len == @as(usize, lut.size) * lut.size * lut.size * 4;
}

/// A single-level `rgba16_float` 2D texture from tightly packed rows, top first: one staging
/// buffer, one copy, one submit, the buffer retired behind the copy.
fn createTexture2d(device: *rhi.Device, label: []const u8, width: u32, height: u32, bytes: []const u8) Error!rhi.TextureHandle {
    const texture = try device.createTexture(.{
        .label = label,
        .size = .{ .width = width, .height = height },
        .format = .rgba16_float,
        .usage = .{ .sampled = true, .copy_dst = true },
    });
    errdefer device.destroyTexture(texture);
    const staging = try device.createBuffer(.{ .label = label, .size = bytes.len, .usage = .{ .copy_src = true }, .memory = .upload });
    defer device.destroyBuffer(staging);
    const mapped = try device.mapBuffer(staging);
    @memcpy(mapped[0..bytes.len], bytes);
    device.unmapBuffer(staging);
    const cmd = try device.beginCommandBuffer();
    var consumed = false;
    errdefer if (!consumed) cmd.discard();
    try cmd.textureBarrier(&.{.{ .texture = texture, .from = .undefined, .to = .copy_dst }});
    try cmd.copyBufferToTexture(.{ .src = staging, .dst = texture, .size = .{ .width = width, .height = height } });
    try cmd.textureBarrier(&.{.{ .texture = texture, .from = .copy_dst, .to = .shader_read }});
    consumed = true;
    try cmd.submit();
    return texture;
}

/// The table as the pass reads it (`tone.md` §7.2): `size²` wide and `size` high, blue slices
/// side by side, so texel `(r + size·b, g)` is entry `(r, g, b)`. The caller owns the bytes.
pub fn lutStripBytes(gpa: Allocator, lut: asset.color_lut.ColorLut) Allocator.Error![]u8 {
    const n: usize = lut.size;
    const out = try gpa.alloc(u8, n * n * n * 8);
    const source = lut.bytes();
    for (0..n) |b| for (0..n) |g| for (0..n) |r| {
        const from = ((b * n + g) * n + r) * 8;
        const to = (g * n * n + b * n + r) * 8;
        @memcpy(out[to..][0..8], source[from..][0..8]);
    };
    return out;
}

const DrawConstants = extern struct {
    world: Mat4,
    cofactor: [3][4]f32,
};

/// The sky's inline constants: the view ray is rebuilt from the inverse view-projection
/// (`environment.md` §9), which the frame uniform does not carry.
const SkyConstants = extern struct {
    inverse_view_projection: Mat4,
};

/// A cube of `levels` levels from `size`, its faces' bytes laid out as
/// `asset.environment.Prefiltered.bytes` is: level by level, face by face, rows top first. One
/// staging buffer, one copy a face a level, one submit; the buffer is retired behind the copy.
fn createCube(device: *rhi.Device, label: []const u8, size: u32, levels: u32, bytes: []const u8) Error!rhi.TextureHandle {
    const cube = try device.createTexture(.{
        .label = label,
        .size = .{ .width = size, .height = size },
        .format = .rgba16_float,
        .usage = .{ .sampled = true, .copy_dst = true, .copy_src = true },
        .mip_levels = levels,
        .kind = .cube,
        .layers = 6,
    });
    errdefer device.destroyTexture(cube);
    const staging = try device.createBuffer(.{ .label = label, .size = bytes.len, .usage = .{ .copy_src = true }, .memory = .upload });
    defer device.destroyBuffer(staging);
    const mapped = try device.mapBuffer(staging);
    @memcpy(mapped[0..bytes.len], bytes);
    device.unmapBuffer(staging);
    const cmd = try device.beginCommandBuffer();
    var consumed = false;
    errdefer if (!consumed) cmd.discard();
    try cmd.textureBarrier(&.{.{ .texture = cube, .from = .undefined, .to = .copy_dst }});
    var offset: u64 = 0;
    for (0..levels) |level| {
        const side = size >> @intCast(level);
        for (0..6) |face| {
            try cmd.copyBufferToTexture(.{
                .src = staging,
                .src_offset = offset,
                .dst = cube,
                .dst_mip_level = @intCast(level),
                .dst_layer = @intCast(face),
                .size = .{ .width = side, .height = side },
            });
            offset += @as(u64, side) * side * asset.environment.Prefiltered.bytes_per_texel;
        }
    }
    try cmd.textureBarrier(&.{.{ .texture = cube, .from = .copy_dst, .to = .shader_read }});
    consumed = true;
    try cmd.submit();
    return cube;
}

/// Six `rgba16_float` texels of black, alpha 1 (f16 1.0 is 0x3c00).
fn blackTexels() [6 * asset.environment.Prefiltered.bytes_per_texel]u8 {
    var texels: [6 * asset.environment.Prefiltered.bytes_per_texel]u8 = @splat(0);
    for (0..6) |face| std.mem.writeInt(u16, texels[face * 8 + 6 ..][0..2], 0x3c00, .little);
    return texels;
}

/// What `asset.environment.prefilter` makes, and nothing else: a size it allows, the level
/// count that size has, exactly the bytes those levels need, and finite harmonics. The bytes
/// themselves are half floats the GPU reads whatever they hold.
fn validPrefiltered(p: asset.environment.Prefiltered) bool {
    const env = asset.environment;
    if (p.size < env.min_size or p.size > env.max_size or !std.math.isPowerOfTwo(p.size)) return false;
    if (p.levels != env.levelsFor(p.size)) return false;
    var expected: usize = 0;
    for (0..p.levels) |level| {
        const side: usize = p.size >> @intCast(level);
        expected += 6 * side * side * env.Prefiltered.bytes_per_texel;
    }
    if (p.bytes.len != expected) return false;
    for (p.harmonics) |h| for (h) |v| if (!std.math.isFinite(v)) return false;
    return true;
}

fn unitValue(value: f32) bool {
    return std.math.isFinite(value) and value >= 0 and value <= 1;
}

/// A page's side: two cascade tiles, so page 0 holds M39's four (`shadows-local.md` §4).
fn shadowPageSide(config: Config) u32 {
    return 2 * config.shadow_size;
}

/// The atlas's larger side, its width: `shadow_atlas_pages` pages in a row.
fn shadowAtlasSide(config: Config) u64 {
    return @as(u64, shadowPageSide(config)) * config.shadow_atlas_pages;
}

fn shadowAtlasExtent(config: Config) Extent2D {
    return .{ .width = shadowPageSide(config) * config.shadow_atlas_pages, .height = shadowPageSide(config) };
}

/// A granted tile in atlas UV: origin xy, far corner zw.
fn shadowTileRect(config: Config, tile: shadow_atlas.Tile) [4]f32 {
    const atlas = shadowAtlasExtent(config);
    const w: f32 = @floatFromInt(atlas.width);
    const h: f32 = @floatFromInt(atlas.height);
    const x: f32 = @floatFromInt(tile.x);
    const y: f32 = @floatFromInt(tile.y);
    const side: f32 = @floatFromInt(tile.side);
    return .{ x / w, y / h, (x + side) / w, (y + side) / h };
}

/// The cascade and local fields are in range, and the atlas they imply fits the device.
fn validShadows(config: Config, max_texture_dimension: u32) bool {
    if (config.shadow_cascades < 1 or config.shadow_cascades > lighting.max_cascades) return false;
    if (!(config.shadow_split_lambda >= 0 and config.shadow_split_lambda <= 1)) return false;
    if (!(config.shadow_cascade_blend >= 0 and config.shadow_cascade_blend <= 0.5)) return false;
    if (config.shadow_atlas_pages < 1 or config.shadow_atlas_pages > shadow_atlas.max_pages) return false;
    for ([_]u32{ config.shadow_local_min, config.shadow_local_max }) |side| {
        if (side < shadow_atlas.min_side or !std.math.isPowerOfTwo(side)) return false;
        if (config.shadow_size != 0 and side > shadowPageSide(config)) return false;
    }
    if (config.shadow_local_min > config.shadow_local_max) return false;
    if (!std.math.isFinite(config.shadow_local_near) or !std.math.isFinite(config.shadow_local_far)) return false;
    if (!(config.shadow_local_near > 0 and config.shadow_local_near < config.shadow_local_far)) return false;
    for ([_]f32{ config.shadow_local_bias_constant, config.shadow_local_bias_slope, config.shadow_local_bias_clamp }) |value| {
        if (!std.math.isFinite(value)) return false;
    }
    if (!(config.shadow_penumbra_max >= 1.5 and config.shadow_penumbra_max <= 32)) return false;
    return config.shadow_size == 0 or shadowAtlasSide(config) <= max_texture_dimension;
}

fn drawConstants(world: Mat4) DrawConstants {
    const x = Vec3.init(world.cols[0][0], world.cols[0][1], world.cols[0][2]);
    const y = Vec3.init(world.cols[1][0], world.cols[1][1], world.cols[1][2]);
    const z = Vec3.init(world.cols[2][0], world.cols[2][1], world.cols[2][2]);
    const columns = [3]Vec3{ Vec3.cross(y, z), Vec3.cross(z, x), Vec3.cross(x, y) };
    var result: DrawConstants = .{ .world = world, .cofactor = undefined };
    for (columns, 0..) |column, i| result.cofactor[i] = .{ column.x, column.y, column.z, 0 };
    return result;
}

const DrawItem = struct {
    mesh: MeshHandle,
    submesh: u32,
    world: Mat4,
    material: MaterialHandle,
    pipeline_key: PipelineKey,
    alpha: AlphaMode,
    depth: f32,
    bounds: frustum_mod.Bounds,
    submission: u32,
    palette_offset: usize = 0,
    skin_offset: ?u32 = null,
    kept: bool = false,
    budget_dropped: bool = false,
    /// The tiles this caster is drawn into, bit `t` for tile `t`, cascades first.
    shadow_tiles: u32 = 0,
};

pub const Renderer = struct {
    gpa: Allocator,
    device: *rhi.Device,
    config: Config,
    surface_format: rhi.TextureFormat,
    /// What the texture loader's decode may read off the main thread: this device's limit,
    /// copied at `init`, so no background thread reaches the device (ADR-0061, decision 5).
    texture_limits: asset.texture_decode.Limits,

    frame_layout: rhi.BindGroupLayoutHandle,
    material_layout: rhi.BindGroupLayoutHandle,
    pipeline_layout: rhi.PipelineLayoutHandle,
    slots: []FrameSlot,
    shadow_fallback: rhi.TextureHandle,
    shadow_sampler: rhi.SamplerHandle,
    shadow_target: rhi.TextureHandle = .none,
    shadow_vertex: [4]rhi.ShaderModuleHandle = @splat(.none),
    shadow_fragment: [3]rhi.ShaderModuleHandle = @splat(.none),
    /// The transmittance twin of the atlas (`shadows-local.md` §9, ADR-0081), made the first
    /// frame a translucent caster is drawn; its 1x1 white fallback, alpha 0; its point sampler.
    translucent_target: rhi.TextureHandle = .none,
    translucent_fallback: rhi.TextureHandle,
    translucent_sampler: rhi.SamplerHandle,
    /// This frame's translucent casters, which a second pass draws into the colour atlas.
    translucent_order: std.ArrayList(u32) = .empty,
    /// This frame's cascades, cascade 0 nearest; null when nothing casts.
    shadow_fit: ?lighting.CascadeFit = null,
    /// The atlas's allocator, rebuilt each frame, and this frame's grants in order: the cascades
    /// first (`shadows-local.md` §4).
    shadow_atlas: shadow_atlas.Atlas,
    shadow_tiles: [shadow_atlas.max_tiles]shadow_atlas.Tile = undefined,
    shadow_tile_count: u32 = 0,
    /// Each tile's light matrix to clip space, and what it belongs to.
    shadow_clip: [shadow_atlas.max_tiles]Mat4 = undefined,
    shadow_tile_info: [shadow_atlas.max_tiles]ShadowTile = undefined,
    /// Each tile's normal offset, kind and penumbra scale, as the uniform's
    /// `shadow_tile_parameters` x, y and z.
    shadow_tile_offset: [shadow_atlas.max_tiles][3]f32 = undefined,
    /// Each light's first tile and count; count 0 casts nothing this frame.
    light_tiles: [max_lights][2]u32 = undefined,
    shadow_order: std.ArrayList(u32) = .empty,
    tone_layout: rhi.BindGroupLayoutHandle,
    /// The tone pass's second group: the display table and its linear sampler (`tone.md` §7.2).
    tone_lut_layout: rhi.BindGroupLayoutHandle,
    tone_lut_sampler: rhi.SamplerHandle,
    /// One texel, bound when a frame's tone has no table, so the group's shape never varies.
    tone_lut_fallback: rhi.TextureHandle,
    tone_lut_fallback_group: rhi.BindGroupHandle,
    tone_pipeline_layout: rhi.PipelineLayoutHandle,
    tone_vertex: rhi.ShaderModuleHandle,
    tone_fragment: rhi.ShaderModuleHandle,
    tone_pipeline: rhi.RenderPipelineHandle,
    /// The tone pass into a picture (`second3d.md` §8). Made here and not on the first request: a
    /// driver that has never seen it compiles it, which would hold that frame for many of its own.
    picture_pipeline: rhi.RenderPipelineHandle,
    tone_sampler: rhi.SamplerHandle,
    tone_group: rhi.BindGroupHandle,
    /// The bloom chain's passes (`tone.md` §6): one layout, the tone pass's first group's shape
    /// and 16 bytes of constants, a downsample and an additive upsample, and a linear sampler.
    bloom_pipeline_layout: rhi.PipelineLayoutHandle,
    /// The up pass's: its down level, the sampler and the next smaller up level.
    bloom_up_layout: rhi.BindGroupLayoutHandle,
    bloom_up_pipeline_layout: rhi.PipelineLayoutHandle,
    bloom_vertex: rhi.ShaderModuleHandle,
    bloom_down_fragment: rhi.ShaderModuleHandle,
    bloom_up_fragment: rhi.ShaderModuleHandle,
    bloom_down_pipeline: rhi.RenderPipelineHandle,
    bloom_up_pipeline: rhi.RenderPipelineHandle,
    bloom_sampler: rhi.SamplerHandle,
    /// The tone pass's third group when a frame draws no bloom: the empty table's texel.
    bloom_fallback_group: rhi.BindGroupHandle,
    /// Made on the first frame that blooms or measures, for the HDR target's size, and dropped
    /// with it.
    bloom: BloomChain = .{},
    /// The latest measurement read back (`tone.md` §5.1), and a buffer to convert it in.
    latest_measurement: ?tone_mod.Measurement = null,
    measure_texels: std.ArrayList([3]f32) = .empty,
    /// The one picture asked for (`second3d.md` §8); no target of it is made before the first.
    capture: capture_mod.State = .{},
    /// The sky pass (`environment.md` §9): the frame group alone and the inverse
    /// view-projection, so it needs no material group bound.
    sky_pipeline_layout: rhi.PipelineLayoutHandle,
    sky_vertex: rhi.ShaderModuleHandle,
    sky_fragment: rhi.ShaderModuleHandle,
    sky_pipeline: rhi.RenderPipelineHandle,

    models: std.ArrayList(ModelState),
    pipelines: std.ArrayList(PipelineState),
    samplers: std.ArrayList(SamplerState),
    meshes: core.HandlePool(Mesh, MeshState),
    textures: core.HandlePool(Texture, TextureState),
    materials: core.HandlePool(Material, MaterialState),
    white_texture: TextureHandle,
    linear_white: TextureHandle,
    flat_normal: TextureHandle,
    draws: std.ArrayList(DrawItem),
    order: std.ArrayList(u32),
    planned_draws: ?u32,
    palettes: std.ArrayList(Mat4) = .empty,
    skin_buffer: ?rhi.FrameVertexBuffer = null,
    skin_bytes: []align(16) u8 = &.{},
    skin_vertex: rhi.BufferHandle = .none,
    skin_frame: ?u64 = null,
    /// Upload buffers a staged texture load copied through, kept for the next (M27 Step 10).
    staging: std.ArrayList(Staging) = .empty,
    /// The newest frame this renderer has prepared: what a staging buffer's reuse is timed by.
    latest_frame: u64 = 0,
    /// The frame of the last reservation, so a burst's buffers are given back after it.
    last_reservation: u64 = 0,
    /// Meshes and materials destroyed inside the submission window, freed when it closes.
    doomed_meshes: std.ArrayList(MeshHandle) = .empty,
    doomed_materials: std.ArrayList(MaterialHandle) = .empty,
    doomed_environments: std.ArrayList(EnvironmentHandle) = .empty,
    environments: core.HandlePool(Environment, EnvironmentState) = .empty,
    doomed_tones: std.ArrayList(ToneHandle) = .empty,
    tones: core.HandlePool(Tone, ToneState) = .empty,
    /// One black texel a face, one level: what binding 5 holds with no environment, so the
    /// frame group's shape never varies (`environment.md` §8).
    environment_fallback: rhi.TextureHandle,
    /// Trilinear and clamped: a level between two is their blend, as the oracle reads it.
    environment_sampler: rhi.SamplerHandle,
    /// Cubes replaced or destroyed while a slot's groups still bound them.
    orphan_cubes: std.ArrayList(rhi.TextureHandle) = .empty,
    uploads: UploadCounts = .{},
    particle_counts: ParticleCounts = .{},

    color_target: rhi.TextureHandle,
    hdr_target: rhi.TextureHandle,
    depth_target: rhi.TextureHandle,
    target_size: Extent2D,
    pass_color: [1]rhi.command.ColorAttachment,

    view: FrameView,
    view_matrix: Mat4,
    view_projection: Mat4,
    frustum: frustum_mod.Frustum,
    recording: bool,
    frame: ?rhi.FrameContext,
    stats: Stats,
    last_stats: Stats,
    lights: [max_lights]Light,
    light_count: u32,
    has_shadow_caster: bool,

    const Self = @This();

    /// HDR world targets and a tone map to the device's surface format are renderer-owned.
    pub fn init(gpa: Allocator, device: *rhi.Device, config: Config) Error!Self {
        var self = try initResources(gpa, device, config);
        errdefer self.deinit();
        try self.registerShadingModel(unlitModel());
        try self.registerShadingModel(litModel());
        try self.registerShadingModel(particleModel());
        const white = asset.Image{ .width = 1, .height = 1, .pixels = @constCast(&[_]u8{ 255, 255, 255, 255 }) };
        self.white_texture = try self.createTexture(white, .{ .filter = .nearest, .wrap = .clamp, .label = "render3d white" });
        self.linear_white = try self.createTexture(white, .{ .color_space = .linear, .filter = .nearest, .wrap = .clamp });
        const normal = asset.Image{ .width = 1, .height = 1, .pixels = @constCast(&[_]u8{ 128, 128, 255, 255 }) };
        self.flat_normal = try self.createTexture(normal, .{ .color_space = .linear, .filter = .nearest, .wrap = .clamp });
        return self;
    }

    /// Resource ownership transfers once: later model/texture failures use `deinit`,
    /// never both `deinit` and these construction errdefers.
    fn initResources(gpa: Allocator, device: *rhi.Device, config: Config) Error!Self {
        if (config.frames_in_flight == 0 or !rhi.isValidSampleCount(config.sample_count) or @as(u64, config.max_skinned_vertices) * 40 > std.math.maxInt(usize)) {
            return error.InvalidConfig;
        }
        if (config.shadow_size != 0 and config.shadow_size != 1024 and config.shadow_size != 2048 and config.shadow_size != 4096) return error.InvalidConfig;
        if (config.max_anisotropy < 1 or config.max_anisotropy > rhi.resource.SamplerDesc.max_anisotropy_limit) return error.InvalidConfig;
        for ([_]f32{ config.shadow_bias_constant, config.shadow_bias_slope, config.shadow_bias_clamp, config.shadow_normal_offset }) |value| {
            if (!std.math.isFinite(value)) return error.InvalidConfig;
        }
        if (!validShadows(config, device.capabilities().max_texture_dimension)) return error.InvalidConfig;
        const surface_format = device.capabilities().surface_format;

        const frame_layout = try device.createBindGroupLayout(.{
            .label = "render3d frame",
            .entries = &.{
                .{ .binding = 0, .type = .uniform_buffer, .visibility = .{ .vertex = true, .fragment = true } },
                .{ .binding = 1, .type = .sampled_texture, .texture = .depth, .visibility = .{ .fragment = true } },
                .{ .binding = 2, .type = .sampler, .sampler = .comparison, .visibility = .{ .fragment = true } },
                // The transmittance atlas and its point sampler (`shadows-local.md` §9).
                .{ .binding = 3, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 4, .type = .sampler, .visibility = .{ .fragment = true } },
                // The environment's specular cube and its sampler (`environment.md` §8).
                .{ .binding = 5, .type = .sampled_texture, .dimension = .cube, .visibility = .{ .fragment = true } },
                .{ .binding = 6, .type = .sampler, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(frame_layout);

        const material_layout = try device.createBindGroupLayout(.{
            .label = "render3d material",
            .entries = &.{
                .{ .binding = 0, .type = .uniform_buffer, .visibility = .{ .fragment = true } },
                .{ .binding = 1, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 2, .type = .sampler, .visibility = .{ .fragment = true } },
                .{ .binding = 3, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 4, .type = .sampler, .visibility = .{ .fragment = true } },
                .{ .binding = 5, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 6, .type = .sampler, .visibility = .{ .fragment = true } },
                .{ .binding = 7, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 8, .type = .sampler, .visibility = .{ .fragment = true } },
                .{ .binding = 9, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 10, .type = .sampler, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(material_layout);

        const pipeline_layout = try device.createPipelineLayout(.{
            .label = "render3d shading model",
            .bind_group_layouts = &.{ frame_layout, .none, material_layout },
            .inline_constant_bytes = @sizeOf(DrawConstants),
        });
        errdefer device.destroyPipelineLayout(pipeline_layout);

        const shadow_fallback = try device.createTexture(.{
            .label = "render3d empty shadow",
            .size = .{ .width = 1, .height = 1 },
            .format = .depth32_float,
            .usage = .{ .depth_stencil = true, .sampled = true },
        });
        errdefer device.destroyTexture(shadow_fallback);
        const shadow_sampler = try device.createSampler(.{ .label = "render3d shadow comparison", .compare = .greater_equal, .min_filter = .linear, .mag_filter = .linear });
        errdefer device.destroySampler(shadow_sampler);
        // White and alpha 0, the cleared atlas: full transmittance, and no translucent depth.
        const translucent_fallback = try device.createTexture(.{
            .label = "render3d empty transmittance",
            .size = .{ .width = 1, .height = 1 },
            .format = .rgba16_float,
            .usage = .{ .render_target = true, .sampled = true },
        });
        errdefer device.destroyTexture(translucent_fallback);
        const translucent_sampler = try device.createSampler(.{ .label = "render3d transmittance" });
        errdefer device.destroySampler(translucent_sampler);
        const black: [6 * asset.environment.Prefiltered.bytes_per_texel]u8 = blackTexels();
        const environment_fallback = try createCube(device, "render3d empty environment", 1, 1, &black);
        errdefer device.destroyTexture(environment_fallback);
        const environment_sampler = try device.createSampler(.{ .label = "render3d environment", .min_filter = .linear, .mag_filter = .linear, .mip_filter = .linear });
        errdefer device.destroySampler(environment_sampler);
        // Initialise even though Step 3's uniform always disables shadow lookup.
        const shadow_cmd = try device.beginCommandBuffer();
        var shadow_consumed = false;
        errdefer if (!shadow_consumed) shadow_cmd.discard();
        const shadow_pass = try shadow_cmd.beginRenderPass(.{
            .label = "render3d empty shadow",
            .color = &.{.{ .texture = translucent_fallback, .load = .{ .clear = .{ .color = .{ 1, 1, 1, 0 } } }, .store = .store, .initial_state = .undefined, .final_state = .shader_read }},
            .depth = .{ .texture = shadow_fallback, .load = .{ .clear = .{ .depth_stencil = .{ .depth = 0 } } }, .store = .store, .initial_state = .undefined, .final_state = .shader_read },
        });
        shadow_pass.end();
        shadow_consumed = true;
        try shadow_cmd.submit();

        const tone_layout = try device.createBindGroupLayout(.{
            .label = "render3d tone map",
            .entries = &.{
                .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(tone_layout);
        const tone_lut_layout = try device.createBindGroupLayout(.{
            .label = "render3d tone table",
            .entries = &.{
                .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(tone_lut_layout);
        const tone_lut_sampler = try device.createSampler(.{ .label = "render3d tone table", .min_filter = .linear, .mag_filter = .linear });
        errdefer device.destroySampler(tone_lut_sampler);
        const tone_lut_fallback = try createTexture2d(device, "render3d empty tone table", 1, 1, &blackTexels()[0..8].*);
        errdefer device.destroyTexture(tone_lut_fallback);
        const tone_lut_fallback_group = try device.createBindGroup(.{
            .label = "render3d empty tone table",
            .layout = tone_lut_layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = tone_lut_fallback } },
                .{ .binding = 1, .resource = .{ .sampler = tone_lut_sampler } },
            },
        });
        errdefer device.destroyBindGroup(tone_lut_fallback_group);
        const tone_pipeline_layout = try device.createPipelineLayout(.{
            .label = "render3d tone map",
            .bind_group_layouts = &.{ tone_layout, tone_lut_layout, tone_layout },
            .inline_constant_bytes = @sizeOf(ToneConstants),
        });
        errdefer device.destroyPipelineLayout(tone_pipeline_layout);
        const tone_vertex_stage = toneStage("tone_vertex_spirv", "toneVertex");
        const tone_fragment_stage = toneStage("tone_fragment_spirv", "toneFragment");
        const tone_vertex = try device.createShaderModule(.{ .label = "render3d tone vertex", .bytes = tone_vertex_stage.bytes });
        errdefer device.destroyShaderModule(tone_vertex);
        const tone_fragment = try device.createShaderModule(.{ .label = "render3d tone fragment", .bytes = tone_fragment_stage.bytes });
        errdefer device.destroyShaderModule(tone_fragment);
        var tone_pipeline_desc: rhi.pipeline.RenderPipelineDesc = .{
            .label = "render3d tone map",
            .layout = tone_pipeline_layout,
            .vertex_shader = tone_vertex,
            .vertex_entry = tone_vertex_stage.entry,
            .fragment_shader = tone_fragment,
            .fragment_entry = tone_fragment_stage.entry,
            .vertex_buffers = &.{},
            .color_targets = &.{.{ .format = surface_format }},
            .primitive = .{ .cull_mode = .none },
            .sample_count = 1,
        };
        const tone_pipeline = try device.createRenderPipeline(tone_pipeline_desc);
        errdefer device.destroyRenderPipeline(tone_pipeline);
        tone_pipeline_desc.label = "render3d picture";
        tone_pipeline_desc.color_targets = &.{.{ .format = capture_mod.format }};
        const picture_pipeline = try device.createRenderPipeline(tone_pipeline_desc);
        errdefer device.destroyRenderPipeline(picture_pipeline);
        const tone_sampler = try device.createSampler(.{ .label = "render3d HDR sampler" });
        errdefer device.destroySampler(tone_sampler);

        // The bloom chain (`tone.md` §6): full-screen triangles into half-size levels, down
        // replacing and up adding, each reading one level through a linear, clamped sampler.
        const bloom_sampler = try device.createSampler(.{ .label = "render3d bloom", .min_filter = .linear, .mag_filter = .linear });
        errdefer device.destroySampler(bloom_sampler);
        const bloom_fallback_group = try device.createBindGroup(.{
            .label = "render3d no bloom",
            .layout = tone_layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = tone_lut_fallback } },
                .{ .binding = 1, .resource = .{ .sampler = bloom_sampler } },
            },
        });
        errdefer device.destroyBindGroup(bloom_fallback_group);
        const bloom_pipeline_layout = try device.createPipelineLayout(.{
            .label = "render3d bloom",
            .bind_group_layouts = &.{tone_layout},
            .inline_constant_bytes = @sizeOf(BloomConstants),
        });
        errdefer device.destroyPipelineLayout(bloom_pipeline_layout);
        const bloom_up_layout = try device.createBindGroupLayout(.{
            .label = "render3d bloom up",
            .entries = &.{
                .{ .binding = 0, .type = .sampled_texture, .visibility = .{ .fragment = true } },
                .{ .binding = 1, .type = .sampler, .visibility = .{ .fragment = true } },
                .{ .binding = 2, .type = .sampled_texture, .visibility = .{ .fragment = true } },
            },
        });
        errdefer device.destroyBindGroupLayout(bloom_up_layout);
        const bloom_up_pipeline_layout = try device.createPipelineLayout(.{
            .label = "render3d bloom up",
            .bind_group_layouts = &.{bloom_up_layout},
            .inline_constant_bytes = @sizeOf(BloomConstants),
        });
        errdefer device.destroyPipelineLayout(bloom_up_pipeline_layout);
        const bloom_vertex_stage = bloomStage("tone_vertex_spirv", "bloomVertex");
        const bloom_down_stage = bloomStage("bloom_down_spirv", "bloomDown");
        const bloom_up_stage = bloomStage("bloom_up_spirv", "bloomUp");
        const bloom_vertex = try device.createShaderModule(.{ .label = "render3d bloom vertex", .bytes = bloom_vertex_stage.bytes });
        errdefer device.destroyShaderModule(bloom_vertex);
        const bloom_down_fragment = try device.createShaderModule(.{ .label = "render3d bloom down", .bytes = bloom_down_stage.bytes });
        errdefer device.destroyShaderModule(bloom_down_fragment);
        const bloom_up_fragment = try device.createShaderModule(.{ .label = "render3d bloom up", .bytes = bloom_up_stage.bytes });
        errdefer device.destroyShaderModule(bloom_up_fragment);
        var bloom_pipelines: [2]rhi.RenderPipelineHandle = undefined;
        var bloom_made: usize = 0;
        errdefer for (bloom_pipelines[0..bloom_made]) |p| device.destroyRenderPipeline(p);
        for ([_]struct { fragment: rhi.ShaderModuleHandle, entry: []const u8, layout: rhi.PipelineLayoutHandle }{
            .{ .fragment = bloom_down_fragment, .entry = bloom_down_stage.entry, .layout = bloom_pipeline_layout },
            .{ .fragment = bloom_up_fragment, .entry = bloom_up_stage.entry, .layout = bloom_up_pipeline_layout },
        }) |pass| {
            bloom_pipelines[bloom_made] = try device.createRenderPipeline(.{
                .label = "render3d bloom",
                .layout = pass.layout,
                .vertex_shader = bloom_vertex,
                .vertex_entry = bloom_vertex_stage.entry,
                .fragment_shader = pass.fragment,
                .fragment_entry = pass.entry,
                .vertex_buffers = &.{},
                .color_targets = &.{.{ .format = .rgba16_float }},
                .primitive = .{ .cull_mode = .none },
                .sample_count = 1,
            });
            bloom_made += 1;
        }

        // The sky: a full-screen triangle at reversed-Z's far plane, tested `greater_equal`
        // against the cleared depth and writing none, so it colours only what nothing opaque
        // covered, at the frame's sample count (`environment.md` §9).
        const sky_pipeline_layout = try device.createPipelineLayout(.{
            .label = "render3d sky",
            .bind_group_layouts = &.{frame_layout},
            .inline_constant_bytes = @sizeOf(SkyConstants),
        });
        errdefer device.destroyPipelineLayout(sky_pipeline_layout);
        const sky_vertex_stage = skyStage("sky_vertex_spirv", "skyVertex");
        const sky_fragment_stage = skyStage("sky_fragment_spirv", "skyFragment");
        const sky_vertex = try device.createShaderModule(.{ .label = "render3d sky vertex", .bytes = sky_vertex_stage.bytes });
        errdefer device.destroyShaderModule(sky_vertex);
        const sky_fragment = try device.createShaderModule(.{ .label = "render3d sky fragment", .bytes = sky_fragment_stage.bytes });
        errdefer device.destroyShaderModule(sky_fragment);
        const sky_pipeline = try device.createRenderPipeline(.{
            .label = "render3d sky",
            .layout = sky_pipeline_layout,
            .vertex_shader = sky_vertex,
            .vertex_entry = sky_vertex_stage.entry,
            .fragment_shader = sky_fragment,
            .fragment_entry = sky_fragment_stage.entry,
            .vertex_buffers = &.{},
            .color_targets = &.{.{ .format = .rgba16_float }},
            .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = false, .depth_compare = .greater_equal },
            .primitive = .{ .cull_mode = .none },
            .sample_count = config.sample_count,
        });
        errdefer device.destroyRenderPipeline(sky_pipeline);

        const slots = try gpa.alloc(FrameSlot, config.frames_in_flight);
        errdefer gpa.free(slots);
        var built_slots: usize = 0;
        errdefer for (slots[0..built_slots]) |slot| {
            device.destroyBindGroup(slot.group);
            device.destroyBuffer(slot.uniform);
        };
        for (slots) |*slot| {
            const uniform = try device.createBuffer(.{
                .label = "render3d frame uniform",
                .size = @sizeOf(lighting.FrameUniform),
                .usage = .{ .uniform = true },
                .memory = .upload,
            });
            errdefer device.destroyBuffer(uniform);
            const group = try device.createBindGroup(.{
                .label = "render3d frame",
                .layout = frame_layout,
                .entries = &.{
                    .{ .binding = 0, .resource = .{ .uniform_buffer = .{ .buffer = uniform, .size = @sizeOf(lighting.FrameUniform) } } },
                    .{ .binding = 1, .resource = .{ .sampled_texture = shadow_fallback } },
                    .{ .binding = 2, .resource = .{ .sampler = shadow_sampler } },
                    .{ .binding = 3, .resource = .{ .sampled_texture = translucent_fallback } },
                    .{ .binding = 4, .resource = .{ .sampler = translucent_sampler } },
                    .{ .binding = 5, .resource = .{ .sampled_texture = environment_fallback } },
                    .{ .binding = 6, .resource = .{ .sampler = environment_sampler } },
                },
            });
            slot.* = .{ .uniform = uniform, .group = group, .bound_cube = environment_fallback };
            built_slots += 1;
        }

        return .{
            .gpa = gpa,
            .device = device,
            .config = config,
            .surface_format = surface_format,
            .texture_limits = .{ .max_dimension = device.capabilities().max_texture_dimension },
            .frame_layout = frame_layout,
            .material_layout = material_layout,
            .pipeline_layout = pipeline_layout,
            .slots = slots,
            .shadow_fallback = shadow_fallback,
            .shadow_sampler = shadow_sampler,
            .translucent_fallback = translucent_fallback,
            .environment_fallback = environment_fallback,
            .environment_sampler = environment_sampler,
            .translucent_sampler = translucent_sampler,
            // With shadows off nothing is granted, but the allocator still has a valid shape.
            .shadow_atlas = .init(@max(shadowPageSide(config), 2 * shadow_atlas.min_side), config.shadow_atlas_pages),
            .tone_layout = tone_layout,
            .tone_lut_layout = tone_lut_layout,
            .tone_lut_sampler = tone_lut_sampler,
            .tone_lut_fallback = tone_lut_fallback,
            .tone_lut_fallback_group = tone_lut_fallback_group,
            .tone_pipeline_layout = tone_pipeline_layout,
            .tone_vertex = tone_vertex,
            .tone_fragment = tone_fragment,
            .tone_pipeline = tone_pipeline,
            .picture_pipeline = picture_pipeline,
            .tone_sampler = tone_sampler,
            .tone_group = .none,
            .bloom_pipeline_layout = bloom_pipeline_layout,
            .bloom_up_layout = bloom_up_layout,
            .bloom_up_pipeline_layout = bloom_up_pipeline_layout,
            .bloom_vertex = bloom_vertex,
            .bloom_down_fragment = bloom_down_fragment,
            .bloom_up_fragment = bloom_up_fragment,
            .bloom_down_pipeline = bloom_pipelines[0],
            .bloom_up_pipeline = bloom_pipelines[1],
            .bloom_sampler = bloom_sampler,
            .bloom_fallback_group = bloom_fallback_group,
            .sky_pipeline_layout = sky_pipeline_layout,
            .sky_vertex = sky_vertex,
            .sky_fragment = sky_fragment,
            .sky_pipeline = sky_pipeline,
            .models = .empty,
            .pipelines = .empty,
            .samplers = .empty,
            .meshes = .empty,
            .textures = .empty,
            .materials = .empty,
            .white_texture = .none,
            .linear_white = .none,
            .flat_normal = .none,
            .draws = .empty,
            .order = .empty,
            .planned_draws = null,
            .color_target = .none,
            .hdr_target = .none,
            .depth_target = .none,
            .target_size = .{ .width = 0, .height = 0 },
            .pass_color = undefined,
            .view = .{ .camera = .{}, .target_size = .{ .width = 1, .height = 1 } },
            .view_matrix = .identity,
            .view_projection = .identity,
            .frustum = .fromViewProjection(.identity),
            .recording = false,
            .frame = null,
            .stats = .{},
            .last_stats = .{},
            .lights = undefined,
            .light_count = 0,
            .has_shadow_caster = false,
        };
    }

    /// Frees every entry directly, doomed or not, rather than through the destroys: a destroy
    /// passes over a doomed entry, so a teardown built on it would never empty its pool.
    pub fn deinit(self: *Self) void {
        self.recording = false;
        self.doomed_meshes.deinit(self.gpa);
        self.doomed_materials.deinit(self.gpa);
        self.doomed_environments.deinit(self.gpa);
        self.doomed_tones.deinit(self.gpa);
        var tones = self.tones.iterator();
        while (tones.next()) |entry| self.destroyToneState(entry.value);
        self.tones.deinit(self.gpa);
        self.capture.deinit(self.device);
        self.bloom.deinit(self.device);
        self.device.destroyBindGroup(self.bloom_fallback_group);
        self.device.destroyRenderPipeline(self.bloom_down_pipeline);
        self.device.destroyRenderPipeline(self.bloom_up_pipeline);
        self.device.destroyShaderModule(self.bloom_vertex);
        self.device.destroyShaderModule(self.bloom_down_fragment);
        self.device.destroyShaderModule(self.bloom_up_fragment);
        self.device.destroyPipelineLayout(self.bloom_pipeline_layout);
        self.device.destroyPipelineLayout(self.bloom_up_pipeline_layout);
        self.device.destroyBindGroupLayout(self.bloom_up_layout);
        self.device.destroySampler(self.bloom_sampler);
        self.device.destroyBindGroup(self.tone_lut_fallback_group);
        self.device.destroyTexture(self.tone_lut_fallback);
        self.device.destroySampler(self.tone_lut_sampler);
        self.device.destroyBindGroupLayout(self.tone_lut_layout);
        var environments = self.environments.iterator();
        while (environments.next()) |entry| if (!entry.value.cube.isNone()) self.device.destroyTexture(entry.value.cube);
        self.environments.deinit(self.gpa);
        for (self.orphan_cubes.items) |cube| self.device.destroyTexture(cube);
        self.orphan_cubes.deinit(self.gpa);
        if (self.skin_buffer) |*buffer| buffer.deinit();
        self.gpa.free(self.skin_bytes);
        self.palettes.deinit(self.gpa);
        for (self.staging.items) |entry| {
            // The registry is torn down first, and gives back every reservation it held.
            std.debug.assert(!entry.reserved);
            self.device.destroyBuffer(entry.buffer);
        }
        self.staging.deinit(self.gpa);
        while (self.materials.count() != 0) {
            var it = self.materials.iterator();
            const entry = it.next().?;
            self.destroyMaterialState(entry.value);
            _ = self.materials.remove(entry.id);
        }
        self.materials.deinit(self.gpa);
        while (self.textures.count() != 0) {
            var it = self.textures.iterator();
            const entry = it.next().?;
            self.destroyTextureState(entry.value);
            _ = self.textures.remove(entry.id);
        }
        self.textures.deinit(self.gpa);
        for (self.samplers.items) |sampler| self.device.destroySampler(sampler.handle);
        self.samplers.deinit(self.gpa);
        while (self.meshes.count() != 0) {
            var it = self.meshes.iterator();
            const entry = it.next().?;
            self.destroyMeshState(entry.value);
            _ = self.meshes.remove(entry.id);
        }
        self.meshes.deinit(self.gpa);
        self.draws.deinit(self.gpa);
        self.order.deinit(self.gpa);
        self.shadow_order.deinit(self.gpa);
        self.translucent_order.deinit(self.gpa);
        for (self.pipelines.items) |entry| self.device.destroyRenderPipeline(entry.pipeline);
        self.pipelines.deinit(self.gpa);
        for (self.models.items) |model| self.destroyModel(model);
        self.models.deinit(self.gpa);
        for (self.shadow_vertex) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
        for (self.shadow_fragment) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);

        if (!self.color_target.isNone()) self.device.destroyTexture(self.color_target);
        if (!self.tone_group.isNone()) self.device.destroyBindGroup(self.tone_group);
        if (!self.hdr_target.isNone()) self.device.destroyTexture(self.hdr_target);
        if (!self.depth_target.isNone()) self.device.destroyTexture(self.depth_target);
        self.measure_texels.deinit(self.gpa);
        for (self.slots) |slot| {
            if (!slot.readback.isNone()) self.device.destroyBuffer(slot.readback);
            self.device.destroyBindGroup(slot.group);
            if (!slot.shadow_group.isNone()) self.device.destroyBindGroup(slot.shadow_group);
            self.device.destroyBuffer(slot.uniform);
        }
        self.gpa.free(self.slots);
        if (!self.shadow_target.isNone()) self.device.destroyTexture(self.shadow_target);
        self.device.destroyTexture(self.shadow_fallback);
        self.device.destroySampler(self.shadow_sampler);
        if (!self.translucent_target.isNone()) self.device.destroyTexture(self.translucent_target);
        self.device.destroyTexture(self.translucent_fallback);
        self.device.destroySampler(self.translucent_sampler);
        self.device.destroyTexture(self.environment_fallback);
        self.device.destroySampler(self.environment_sampler);
        self.device.destroyRenderPipeline(self.picture_pipeline);
        self.device.destroyRenderPipeline(self.tone_pipeline);
        self.device.destroyShaderModule(self.tone_vertex);
        self.device.destroyShaderModule(self.tone_fragment);
        self.device.destroyPipelineLayout(self.tone_pipeline_layout);
        self.device.destroyBindGroupLayout(self.tone_layout);
        self.device.destroySampler(self.tone_sampler);
        self.device.destroyRenderPipeline(self.sky_pipeline);
        self.device.destroyShaderModule(self.sky_vertex);
        self.device.destroyShaderModule(self.sky_fragment);
        self.device.destroyPipelineLayout(self.sky_pipeline_layout);
        self.device.destroyPipelineLayout(self.pipeline_layout);
        self.device.destroyBindGroupLayout(self.material_layout);
        self.device.destroyBindGroupLayout(self.frame_layout);
        self.* = undefined;
    }

    pub fn registerShadingModel(self: *Self, model: ShadingModel) Error!void {
        for (self.models.items) |existing| if (existing.desc.id.eql(model.id)) return error.DuplicateShadingModel;
        if (model.requires.bits == 0 or model.requires.bits & model.optional.bits != 0 or
            !model.requires.has(.position) or
            (model.requires.bits | model.optional.bits) & ~StreamSet.of(&.{ .position, .normal, .tangent, .uv0, .color }).bits != 0)
        {
            return error.InvalidShadingModel;
        }

        if (model.optional.bits & ~StreamSet.of(&.{ .uv0, .color, .tangent }).bits != 0 or
            model.variants.vertex.len != (@as(usize, 1) << @intCast(@popCount(model.optional.bits))) or
            model.variants.fragment.len != (if (model.features.normal_mapping) @as(usize, 4) else 2) or
            (model.features.normal_mapping and !model.requires.has(.normal))) return error.InvalidShadingModel;
        var owned = model;
        owned.variants.vertex = try self.gpa.dupe(ShaderStage, model.variants.vertex);
        errdefer self.gpa.free(owned.variants.vertex);
        owned.variants.fragment = try self.gpa.dupe(ShaderStage, model.variants.fragment);
        // destroyModel owns both slices once the state is constructed.
        var state: ModelState = .{ .desc = owned, .vertex = @splat(.none), .fragment = @splat(.none) };
        errdefer {
            for (state.vertex) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
            for (state.fragment) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
            self.gpa.free(owned.variants.fragment);
        }
        for (model.variants.vertex, 0..) |stage, i| {
            state.vertex[i] = try self.device.createShaderModule(.{ .label = "render3d vertex variant", .bytes = stage.bytes });
        }
        for (model.variants.fragment, 0..) |stage, i| {
            state.fragment[i] = try self.device.createShaderModule(.{ .label = "render3d fragment variant", .bytes = stage.bytes });
        }
        try self.models.append(self.gpa, state);
    }

    /// Uploads a decoded image, generating its mip chain first if `options.mipmaps` asks:
    /// `asset.mips.generate` followed by `createTextureFromChain`, which is what the texture
    /// loader's decode and finish do on their two threads (`background.md` §7).
    pub fn createTexture(self: *Self, image: asset.Image, options: TextureOptions) Error!TextureHandle {
        try self.checkTextureSize(image.width, image.height);
        if (!options.mipmaps) return self.uploadTexture(image.width, image.height, image.pixels, null, null, options);
        var chain = try asset.mips.generate(self.gpa, image, options.color_space);
        defer chain.deinit(self.gpa);
        return self.createTextureFromChain(chain, options);
    }

    /// Uploads a chain made by `asset.mips.generate` in `options.color_space`: every level,
    /// one staging copy and one submit. The chain stays the caller's.
    pub fn createTextureFromChain(self: *Self, chain: asset.MipChain, options: TextureOptions) Error!TextureHandle {
        const base = chain.level(0);
        try self.checkTextureSize(base.width, base.height);
        return self.uploadTexture(base.width, base.height, chain.bytes, chain, null, options);
    }

    /// A texture whose bytes are already in `staged`, which `reserveStaging` made and a fill
    /// wrote off the main thread (M27 Step 10). The reservation is consumed whatever this
    /// returns: so is every reservation handed to a finish.
    pub fn createTextureFromStaged(self: *Self, width: u32, height: u32, chain: ?asset.MipChain, staged: StagingReservation, options: TextureOptions) Error!TextureHandle {
        self.checkTextureSize(width, height) catch |err| {
            self.returnStaging(staged, false);
            return err;
        };
        return self.uploadTexture(width, height, &.{}, chain, staged, options);
    }

    /// Mapped upload memory of at least `size` bytes, for a fill to write on another thread.
    /// A kept buffer is reused once the frame ring has passed every frame that could have
    /// read it, and a new one is made only when none is free.
    pub fn reserveStaging(self: *Self, label: []const u8, size: usize) Error!StagingReservation {
        self.last_reservation = self.latest_frame;
        var best: ?usize = null;
        for (self.staging.items, 0..) |entry, i| {
            if (entry.reserved or entry.size < size or entry.reusable_from > self.latest_frame) continue;
            if (best == null or entry.size < self.staging.items[best.?].size) best = i;
        }
        const index = best orelse made: {
            try self.staging.ensureUnusedCapacity(self.gpa, 1);
            const buffer = try self.device.createBuffer(.{ .label = label, .size = size, .usage = .{ .copy_src = true }, .memory = .upload });
            self.staging.appendAssumeCapacity(.{ .buffer = buffer, .size = size });
            break :made self.staging.items.len - 1;
        };
        const entry = &self.staging.items[index];
        // Not reserved if this fails, so it is kept or trimmed like any idle buffer.
        const mapped = try self.device.mapBuffer(entry.buffer);
        entry.reserved = true;
        entry.mapped = true;
        return .{ .buffer = entry.buffer, .bytes = mapped[0..size] };
    }

    /// Gives a reservation back. `used` says a submitted copy may read it, so it waits out the
    /// frame ring; otherwise it is free at once.
    pub fn returnStaging(self: *Self, staged: StagingReservation, used: bool) void {
        const entry = for (self.staging.items) |*entry| {
            if (entry.buffer.eql(staged.buffer)) break entry;
        } else unreachable; // Only `reserveStaging` makes one.
        std.debug.assert(entry.reserved);
        self.unmapStaging(staged);
        entry.reserved = false;
        // A copy submitted now is ordered before the submission of the frame after the newest
        // one prepared, and one queue completes in order (`rhi/lifetime.zig`). That frame's
        // slot is waited for by the frame `frames_in_flight` after it (`FrameContext.slot`).
        if (used) entry.reusable_from = self.latest_frame + 1 + self.slots.len;
        self.trimStaging(max_kept_staging);
    }

    /// Ends a reservation's mapping, once: before its copy is recorded, or when it is given back.
    fn unmapStaging(self: *Self, staged: StagingReservation) void {
        for (self.staging.items) |*entry| if (entry.buffer.eql(staged.buffer)) {
            if (entry.mapped) self.device.unmapBuffer(entry.buffer);
            entry.mapped = false;
        };
    }

    /// Keeps at most `limit` bytes of buffers nobody has reserved, giving back the ones that
    /// can be reused last first. A destroy is deferred past their copies (ADR-0035).
    fn trimStaging(self: *Self, limit: u64) void {
        while (true) {
            var kept: u64 = 0;
            var last: ?usize = null;
            for (self.staging.items, 0..) |entry, i| {
                if (entry.reserved) continue;
                kept += entry.size;
                if (last == null or entry.reusable_from >= self.staging.items[last.?].reusable_from) last = i;
            }
            if (kept <= limit) return;
            self.device.destroyBuffer(self.staging.items[last.?].buffer);
            _ = self.staging.swapRemove(last.?);
        }
    }

    /// Records the newest frame, and once a burst of reservations is long over gives every
    /// idle staging buffer back, so a finished load does not hold upload memory for good.
    fn seeFrame(self: *Self, index: u64) void {
        self.latest_frame = @max(self.latest_frame, index);
        if (self.staging.items.len != 0 and self.latest_frame - self.last_reservation > staging_idle_frames) self.trimStaging(0);
    }

    fn checkTextureSize(self: *Self, width: u32, height: u32) Error!void {
        const caps = self.device.capabilities();
        if (width == 0 or height == 0 or width > caps.max_texture_dimension or height > caps.max_texture_dimension) {
            return error.TextureTooLarge;
        }
    }

    fn uploadTexture(self: *Self, width: u32, height: u32, pixels: []const u8, chain: ?asset.MipChain, staged: ?StagingReservation, options: TextureOptions) Error!TextureHandle {
        // Consumed on every path: unused if nothing was submitted, used once something was.
        var submitted = false;
        defer if (staged) |reservation| self.returnStaging(reservation, submitted);
        const levels: u32 = if (chain) |value| value.levelCount() else 1;

        const gpu = try self.device.createTexture(.{
            .label = options.label,
            .size = .{ .width = width, .height = height },
            .format = switch (options.color_space) {
                .srgb => .rgba8_unorm_srgb,
                .linear => .rgba8_unorm,
            },
            // `copy_src` so a texture's levels can be read back and compared: M27 Step 5 pins
            // that both loading paths upload the same bytes.
            .usage = .{ .sampled = true, .copy_dst = true, .copy_src = true },
            .mip_levels = levels,
        });
        errdefer self.device.destroyTexture(gpu);
        const sampler = try self.samplerFor(.{ .filter = options.filter, .wrap = options.wrap, .mipmaps = levels > 1 }, options.label);
        const staging = if (staged) |reservation| reservation.buffer else try self.stagingBuffer(options.label, pixels);
        defer if (staged == null) self.device.destroyBuffer(staging);
        if (staged) |reservation| self.unmapStaging(reservation);

        const cmd = try self.device.beginCommandBuffer();
        try cmd.textureBarrier(&.{.{ .texture = gpu, .from = .undefined, .to = .copy_dst }});
        if (chain) |value| {
            for (value.levels, 0..) |level, i| try cmd.copyBufferToTexture(.{
                .src = staging,
                .src_offset = level.offset,
                .dst = gpu,
                .dst_mip_level = @intCast(i),
                .size = .{ .width = level.width, .height = level.height },
            });
        } else {
            try cmd.copyBufferToTexture(.{ .src = staging, .dst = gpu, .size = .{ .width = width, .height = height } });
        }
        try cmd.textureBarrier(&.{.{ .texture = gpu, .from = .copy_dst, .to = .shader_read }});
        // Whatever `submit` answers, the queue may have the copy.
        submitted = true;
        try cmd.submit();
        self.uploads.uploaded_bytes += if (staged) |reservation| reservation.bytes.len else if (chain) |value| value.bytes.len else pixels.len;

        return self.textures.add(self.gpa, .{
            .gpu = gpu,
            .sampler = sampler,
            .color_space = options.color_space,
            .mipmaps = levels > 1,
            .size = .{ .width = width, .height = height },
            .levels = levels,
        });
    }

    /// Writes an RGBA8 rectangle into a texture made without mips (`runtime-geometry.md` §5.2).
    /// `pixels` is exactly `region.width * region.height * 4` bytes, rows top first. The GPU
    /// texture is the same object afterwards, so every material that binds it stays valid.
    /// Refused inside a frame's submission window (§4.2); a refusal writes nothing.
    pub fn writeTexture(self: *Self, handle: TextureHandle, region: TextureRegion, pixels: []const u8) Error!void {
        if (self.recording) return error.InFrame;
        const state = self.writableTexture(handle) orelse return error.InvalidTexture;
        // One region of a chain cannot be kept consistent without regenerating every level.
        if (state.mipmaps) return error.HasMips;
        const right = @as(u64, region.x) + region.width;
        const bottom = @as(u64, region.y) + region.height;
        if (region.width == 0 or region.height == 0 or right > state.size.width or bottom > state.size.height) return error.InvalidRegion;
        if (pixels.len != @as(u64, region.width) * region.height * asset.Image.channels) return error.InvalidPixelLength;
        const levels = [1]asset.mips.Level{.{ .width = region.width, .height = region.height, .offset = 0 }};
        try self.copyIntoTexture(state.*, pixels, &levels, .{ .x = region.x, .y = region.y }, null);
    }

    /// Replaces every level of a mipmapped texture with `chain`, made by `asset.mips.generate`
    /// in `color_space` from an image of the texture's own size (§5.2). Size, format and
    /// colour space never change; a texture that must is made new. Refused inside a frame's
    /// submission window (§4.2); a refusal writes nothing.
    pub fn writeTextureChain(self: *Self, handle: TextureHandle, chain: asset.MipChain, color_space: asset.ColorSpace) Error!void {
        if (self.recording) return error.InFrame;
        const state = try self.checkTextureChain(handle, chain, color_space);
        try self.copyIntoTexture(state.*, chain.bytes, chain.levels, .{}, null);
    }

    /// `writeTextureChain` from staging that already holds `chain.bytes` (§6). `staged` is
    /// consumed whatever this returns.
    pub fn writeTextureChainFromStaged(self: *Self, handle: TextureHandle, chain: asset.MipChain, color_space: asset.ColorSpace, staged: StagingReservation) Error!void {
        const state = (if (self.recording) error.InFrame else self.checkTextureChain(handle, chain, color_space)) catch |err| {
            self.returnStaging(staged, false);
            return err;
        };
        try self.copyIntoTexture(state.*, chain.bytes, chain.levels, .{}, staged);
    }

    /// What `writeTextureChain` refuses, checked without writing: also what `Uploads` checks
    /// at a request, before it reserves anything.
    pub fn checkTextureChain(self: *Self, handle: TextureHandle, chain: asset.MipChain, color_space: asset.ColorSpace) Error!*TextureState {
        const state = self.writableTexture(handle) orelse return error.InvalidTexture;
        if (!state.mipmaps) return error.NoMips;
        if (color_space != state.color_space) return error.WrongColorSpace;
        if (chain.levels.len == 0) return error.InvalidMipChain;
        if (chain.levels[0].width != state.size.width or chain.levels[0].height != state.size.height) return error.TextureSizeMismatch;
        if (chain.levels.len != state.levels or !chainShaped(chain, state.size)) return error.InvalidMipChain;
        return state;
    }

    /// What a chain for a new texture must be (§6): one level, or every level
    /// `asset.mips.generate` makes, each the size it should be and inside the chain's bytes.
    pub fn checkNewTextureChain(self: *Self, chain: asset.MipChain) Error!void {
        if (chain.levels.len == 0) return error.InvalidMipChain;
        const size: rhi.resource.Extent2D = .{ .width = chain.levels[0].width, .height = chain.levels[0].height };
        try self.checkTextureSize(size.width, size.height);
        const full = std.math.log2_int(u32, @max(size.width, size.height)) + 1;
        if (chain.levels.len != 1 and chain.levels.len != full) return error.InvalidMipChain;
        if (!chainShaped(chain, size)) return error.InvalidMipChain;
    }

    /// A live texture a caller made: the renderer's own defaults are every material's fallback,
    /// so writing one would recolour materials that never named it.
    fn writableTexture(self: *Self, handle: TextureHandle) ?*TextureState {
        if (handle.eql(self.white_texture) or handle.eql(self.linear_white) or handle.eql(self.flat_normal)) return null;
        return self.liveTexture(handle);
    }

    /// Copies `levels` of `bytes` into `state`'s texture through one kept staging buffer. Its
    /// barrier from `shader_read` waits, on one queue, for every earlier submission's reads.
    fn copyIntoTexture(self: *Self, state: TextureState, bytes: []const u8, levels: []const asset.mips.Level, origin: rhi.resource.Origin2D, prefilled: ?StagingReservation) Error!void {
        const staged = prefilled orelse filled: {
            const reservation = try self.reserveStaging("render3d texture write", bytes.len);
            @memcpy(reservation.bytes, bytes);
            break :filled reservation;
        };
        var submitted = false;
        defer self.returnStaging(staged, submitted);
        std.debug.assert(staged.bytes.len >= bytes.len);
        self.unmapStaging(staged);

        const cmd = try self.device.beginCommandBuffer();
        var consumed = false;
        errdefer if (!consumed) cmd.discard();
        try cmd.textureBarrier(&.{.{ .texture = state.gpu, .from = .shader_read, .to = .copy_dst }});
        for (levels, 0..) |level, i| try cmd.copyBufferToTexture(.{
            .src = staged.buffer,
            .src_offset = level.offset,
            .dst = state.gpu,
            .dst_mip_level = @intCast(i),
            .dst_origin = origin,
            .size = .{ .width = level.width, .height = level.height },
        });
        try cmd.textureBarrier(&.{.{ .texture = state.gpu, .from = .copy_dst, .to = .shader_read }});
        consumed = true;
        submitted = true;
        try cmd.submit();
        self.uploads.texture_writes += 1;
        self.uploads.uploaded_bytes += bytes.len;
    }

    /// The handle answers nothing from now on. **A texture a live material binds keeps its GPU
    /// object** until the last such material is destroyed or rebuilt without it (§4.1), so a
    /// caller may destroy textures and materials in either order.
    pub fn destroyTexture(self: *Self, handle: TextureHandle) void {
        if (handle.eql(self.white_texture) or handle.eql(self.linear_white) or handle.eql(self.flat_normal)) return;
        const state = self.liveTexture(handle) orelse return;
        if (state.binds != 0) {
            state.released = true;
            return;
        }
        self.destroyTextureState(state);
        _ = self.textures.remove(handle);
    }

    /// A texture a caller may still name: issued, and not destroyed.
    fn liveTexture(self: *Self, handle: TextureHandle) ?*TextureState {
        const state = self.textures.get(handle) orelse return null;
        return if (state.released) null else state;
    }

    /// One material no longer binds `handle`; a released texture goes with its last binding.
    fn unbindTexture(self: *Self, handle: TextureHandle) void {
        const state = self.textures.get(handle).?; // A binding keeps its entry.
        state.binds -= 1;
        if (!state.released or state.binds != 0) return;
        self.destroyTextureState(state);
        _ = self.textures.remove(handle);
    }

    pub fn createMaterial(self: *Self, desc: MaterialDesc, label: []const u8) Error!MaterialHandle {
        var state = try self.buildMaterial(desc, label);
        errdefer self.destroyMaterialState(&state);
        return self.materials.add(self.gpa, state);
    }

    /// Replaces a live material's description, keeping its handle.
    ///
    /// **Validated exactly as `createMaterial` is, and a refusal changes nothing**: the new
    /// uniform and bind group are built before the old ones are released. This is how an
    /// owner that follows content — `Content`, after a record or its texture reloads —
    /// keeps the handle it gave out. A draw already submitted this frame keeps its pipeline
    /// key and binds the new group when it is recorded.
    pub fn updateMaterial(self: *Self, handle: MaterialHandle, desc: MaterialDesc, label: []const u8) Error!void {
        if (!self.isMaterial(handle)) return error.InvalidMaterial;
        const state = try self.buildMaterial(desc, label);
        const slot = self.materials.get(handle).?;
        self.destroyMaterialState(slot);
        slot.* = state;
    }

    /// Issued and not destroyed, so a draw may name it.
    /// What `Particles` must know of a material: whether it blends, so its quads are sorted,
    /// and the streams its model requires, which a particle mesh must cover.
    pub const MaterialShape = struct { alpha_mode: AlphaMode, requires: StreamSet };

    pub fn materialShape(self: *const Self, handle: MaterialHandle) ?MaterialShape {
        const material = self.materials.getConst(handle) orelse return null;
        return .{ .alpha_mode = material.desc.alpha_mode, .requires = self.models.items[material.model].desc.requires };
    }

    /// Particle counters for the next frame's `Stats`, added to any already noted.
    pub fn noteParticles(self: *Self, counts: ParticleCounts) void {
        inline for (@typeInfo(ParticleCounts).@"struct".fields) |field| {
            @field(self.particle_counts, field.name) +|= @field(counts, field.name);
        }
    }

    /// A material casts only when its model reads `casts_shadow`: the particle model does not,
    /// so no particle material joins the shadow pass, whatever it says (`particles.md` §5).
    fn castsShadow(self: *const Self, material: *const MaterialState) bool {
        return material.desc.casts_shadow and self.models.items[material.model].desc.reads.casts_shadow;
    }

    pub fn isMaterial(self: *const Self, handle: MaterialHandle) bool {
        const state = self.materials.getConst(handle) orelse return false;
        return !state.doomed;
    }

    fn buildMaterial(self: *Self, desc: MaterialDesc, label: []const u8) Error!MaterialState {
        const model = self.modelIndex(desc.shading) orelse return error.UnknownShadingModel;
        for (desc.base_color) |channel| if (!std.math.isFinite(channel) or channel < 0 or channel > 1) return error.InvalidMaterialValue;
        if (!std.math.isFinite(desc.alpha_cutoff) or desc.alpha_cutoff < 0 or desc.alpha_cutoff > 1) return error.InvalidMaterialValue;

        const reads = self.models.items[model].desc.reads;
        if (reads.metallic_roughness and (!unitValue(desc.metallic) or !unitValue(desc.roughness))) return error.InvalidMaterialValue;
        if (reads.normal and !std.math.isFinite(desc.normal_scale)) return error.InvalidMaterialValue;
        if (reads.occlusion and !unitValue(desc.occlusion_strength)) return error.InvalidMaterialValue;
        if (reads.emissive) {
            for (desc.emissive) |channel| if (!unitValue(channel)) return error.InvalidMaterialValue;
            if (!std.math.isFinite(desc.emissive_strength) or desc.emissive_strength < 0) return error.InvalidMaterialValue;
        }
        const requested = [5]TextureHandle{
            if (reads.base_color_texture) desc.base_color_texture else .none,
            if (reads.metallic_roughness) desc.metallic_roughness_texture else .none,
            if (reads.normal) desc.normal_texture else .none,
            if (reads.occlusion) desc.occlusion_texture else .none,
            if (reads.emissive) desc.emissive_texture else .none,
        };
        const defaults = [5]TextureHandle{ self.white_texture, self.linear_white, self.flat_normal, self.linear_white, self.white_texture };
        var textures: [5]TextureState = undefined;
        var bound: [5]TextureHandle = undefined;
        for (requested, defaults, 0..) |handle, fallback, i| {
            bound[i] = if (handle.isNone()) fallback else handle;
            const texture = self.liveTexture(bound[i]) orelse return error.InvalidTexture;
            const expected: asset.ColorSpace = if (i == 0 or i == 4) .srgb else .linear;
            if (texture.color_space != expected) return error.WrongColorSpace;
            textures[i] = texture.*;
        }
        const uniform = try self.device.createBuffer(.{
            .label = label,
            .size = @sizeOf(MaterialUniform),
            .usage = .{ .uniform = true },
            .memory = .upload,
        });
        errdefer self.device.destroyBuffer(uniform);
        const mapped = try self.device.mapBuffer(uniform);
        const value: MaterialUniform = .{
            .base_color = desc.base_color,
            .alpha_cutoff = desc.alpha_cutoff,
            .surface = .{ desc.metallic, desc.roughness, desc.normal_scale, desc.occlusion_strength },
            .emissive_strength = .{ desc.emissive[0], desc.emissive[1], desc.emissive[2], desc.emissive_strength },
        };
        @memcpy(mapped[0..@sizeOf(MaterialUniform)], std.mem.asBytes(&value));
        self.device.unmapBuffer(uniform);

        var entries: [11]rhi.pipeline.BindGroupEntry = undefined;
        entries[0] = .{ .binding = 0, .resource = .{ .uniform_buffer = .{ .buffer = uniform, .size = @sizeOf(MaterialUniform) } } };
        for (textures, 0..) |texture, i| {
            entries[1 + 2 * i] = .{ .binding = @intCast(1 + 2 * i), .resource = .{ .sampled_texture = texture.gpu } };
            entries[2 + 2 * i] = .{ .binding = @intCast(2 + 2 * i), .resource = .{ .sampler = texture.sampler } };
        }
        const group = try self.device.createBindGroup(.{
            .label = label,
            .layout = self.material_layout,
            .entries = &entries,
        });
        // Nothing after this can fail, so a refusal never leaves a binding counted.
        for (bound) |handle| self.textures.get(handle).?.binds += 1;
        return .{ .model = model, .desc = desc, .uniform = uniform, .group = group, .bound = bound };
    }

    /// Inside a frame's submission window the material is only doomed: a draw already
    /// submitted with it is still recorded, a new one is refused, and it is freed when the
    /// window closes (§4.2).
    pub fn destroyMaterial(self: *Self, handle: MaterialHandle) void {
        const state = self.materials.get(handle) orelse return;
        if (state.doomed) return;
        if (self.recording) {
            if (self.doomed_materials.append(self.gpa, handle)) |_| {
                state.doomed = true;
                return;
            } else |_| {
                // No room to remember it: freed now, and a draw already submitted with it is
                // skipped at recording, as any draw of a gone material is.
                log.warn("material destroyed mid-frame without room to defer it; freed now", .{});
            }
        }
        self.destroyMaterialState(state);
        _ = self.materials.remove(handle);
    }

    fn destroyMaterialState(self: *Self, state: *MaterialState) void {
        self.device.destroyBindGroup(state.group);
        self.device.destroyBuffer(state.uniform);
        for (state.bound) |texture| self.unbindTexture(texture);
    }

    pub fn materialFields(self: *const Self, id: core.ContentId) ?MaterialFields {
        return self.models.items[self.modelIndex(id) orelse return null].desc.reads;
    }

    fn modelIndex(self: *const Self, id: core.ContentId) ?u32 {
        for (self.models.items, 0..) |model, i| if (model.desc.id.eql(id)) return @intCast(i);
        return null;
    }

    fn destroyModel(self: *Self, model: ModelState) void {
        self.gpa.free(model.desc.variants.vertex);
        self.gpa.free(model.desc.variants.fragment);
        for (model.vertex) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
        for (model.fragment) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
    }

    fn destroyTextureState(self: *Self, state: *TextureState) void {
        self.device.destroyTexture(state.gpu);
    }

    fn samplerFor(self: *Self, key: SamplerKey, label: []const u8) Error!rhi.SamplerHandle {
        for (self.samplers.items) |entry| if (std.meta.eql(entry.key, key)) return entry.handle;
        const filter: rhi.resource.FilterMode = switch (key.filter) {
            .nearest => .nearest,
            .linear => .linear,
        };
        const address: rhi.resource.AddressMode = switch (key.wrap) {
            .clamp => .clamp_to_edge,
            .repeat => .repeat,
            .mirror => .mirror_repeat,
        };
        const handle = try self.device.createSampler(.{
            .label = label,
            .min_filter = filter,
            .mag_filter = filter,
            .mip_filter = if (key.mipmaps) filter else .nearest,
            .address_u = address,
            .address_v = address,
            // Only a linear, mipmapped texture has a footprint to filter along; a nearest
            // texture is pixel art and keeps its texels.
            .max_anisotropy = if (key.filter == .linear and key.mipmaps) self.config.max_anisotropy else 1,
        });
        errdefer self.device.destroySampler(handle);
        try self.samplers.append(self.gpa, .{ .key = key, .handle = handle });
        return handle;
    }

    pub fn createMesh(self: *Self, mesh: asset.Mesh, label: []const u8) Error!MeshHandle {
        return self.createMeshWith(mesh, label, null);
    }

    /// `createMesh` from staging `fillMeshStaging` already wrote (§6), for a mesh `prepared`
    /// says was validated and measured. `staged` is consumed whatever this returns.
    pub fn createMeshFromStaged(self: *Self, mesh: asset.Mesh, label: []const u8, staged: StagingReservation, prepared: PreparedMesh) Error!MeshHandle {
        return self.createMeshWith(mesh, label, .{ .staged = staged, .prepared = prepared });
    }

    fn createMeshWith(self: *Self, mesh: asset.Mesh, label: []const u8, prefilled: ?Prefilled) Error!MeshHandle {
        var state = try self.uploadMesh(mesh, label, null, prefilled);
        errdefer self.destroyMeshState(&state);
        return self.meshes.add(self.gpa, state);
    }

    /// Replaces a mesh's contents and keeps its handle (`runtime-geometry.md` §5.1). `mesh` may
    /// differ in every respect. A stream that fits its buffer — same slot and format, no more
    /// bytes than it holds — is copied into it; any other is given a new buffer, and the old
    /// one is retired behind ADR-0035's deferral. **A refusal changes nothing.** Refused inside
    /// a frame's submission window, where a draw validated against the old contents may still
    /// be recorded (§4.2).
    pub fn updateMesh(self: *Self, handle: MeshHandle, mesh: asset.Mesh, label: []const u8) Error!void {
        return self.updateMeshWith(handle, mesh, label, null);
    }

    /// `updateMesh` from staging `fillMeshStaging` already wrote (§6), as
    /// `createMeshFromStaged`. `staged` is consumed whatever this returns.
    pub fn updateMeshFromStaged(self: *Self, handle: MeshHandle, mesh: asset.Mesh, label: []const u8, staged: StagingReservation, prepared: PreparedMesh) Error!void {
        return self.updateMeshWith(handle, mesh, label, .{ .staged = staged, .prepared = prepared });
    }

    /// Staging already filled, and what was worked out alongside it.
    const Prefilled = struct { staged: StagingReservation, prepared: PreparedMesh };

    fn updateMeshWith(self: *Self, handle: MeshHandle, mesh: asset.Mesh, label: []const u8, prefilled: ?Prefilled) Error!void {
        // Refusals before the upload give `prefilled` back; the upload consumes it otherwise.
        const refusal: ?Error = if (self.recording) error.InFrame else if (self.meshes.get(handle) == null) error.InvalidMesh else null;
        if (refusal) |err| {
            if (prefilled) |p| self.returnStaging(p.staged, false);
            return err;
        }
        // A mesh is doomed only inside the window, so one reached here never is.
        const old = self.meshes.get(handle).?;
        const next = try self.uploadMesh(mesh, label, old, prefilled);
        for (old.vertex_buffers, next.vertex_buffers) |was, now| {
            if (!was.isNone() and !was.eql(now)) self.device.destroyBuffer(was);
        }
        if (!old.index_buffer.eql(next.index_buffer)) self.device.destroyBuffer(old.index_buffer);
        if (old.skin) |bind| bind.deinit(self.gpa);
        self.gpa.free(old.submeshes);
        self.gpa.free(old.submesh_bounds);
        old.* = next;
        self.uploads.mesh_updates += 1;
    }

    /// A validated mesh's GPU and CPU state, its bytes copied through one kept staging buffer
    /// (§5.3). With `reuse`, a stream that fits that mesh's buffer is copied into it; the
    /// caller retires the buffers the result no longer names. `prefilled`, when given, already
    /// holds `fillMeshStaging`'s bytes (§6) and is consumed whatever this returns; its mesh was
    /// validated where it was prepared, so it is not validated again. On failure, only what
    /// this made is freed, and `reuse` is untouched.
    fn uploadMesh(self: *Self, mesh: asset.Mesh, label: []const u8, reuse: ?*const MeshState, prefilled: ?Prefilled) Error!MeshState {
        var staged: ?StagingReservation = if (prefilled) |p| p.staged else null;
        // Consumed on every path: unused if nothing was submitted, used once something was.
        var submitted = false;
        defer if (staged) |reservation| self.returnStaging(reservation, submitted);
        if (prefilled) |p| {
            if (p.prepared.submesh_bounds.len != mesh.submeshes.len) return error.InvalidSubmesh;
        } else try mesh.validate();
        // Owned by `state` from here on; its errdefer frees it, so this one must not.
        const submeshes = try self.gpa.alloc(asset.Submesh, mesh.submeshes.len);
        for (mesh.submeshes, submeshes) |source, *destination| destination.* = source;

        var state: MeshState = .{
            .stream_mask = 0,
            .index_buffer = .none,
            .index_format = mesh.index_format,
            .submeshes = submeshes,
            .bounds = mesh.bounds,
        };
        // Buffers this call made, as opposed to ones `reuse` lends it.
        var made: [rhi.pipeline.max_vertex_buffers + 1]rhi.BufferHandle = @splat(.none);
        errdefer {
            for (made) |buffer| if (!buffer.isNone()) self.device.destroyBuffer(buffer);
            if (state.skin) |bind| bind.deinit(self.gpa);
            self.gpa.free(state.submeshes);
            self.gpa.free(state.submesh_bounds);
        }
        state.submesh_bounds = if (prefilled) |p| try self.gpa.dupe(asset.MeshAabb, p.prepared.submesh_bounds) else try submeshBounds(self.gpa, mesh);
        if (mesh.joint_bounds.len != 0) state.skin = skinning.Bind.init(self.gpa, mesh) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidSkinCount,
        };

        var pieces: MeshPieces = undefined;
        const layout = meshPieces(mesh, &pieces);
        // Whether each piece's destination is reused, so its contents are what earlier frames read.
        var kept: [rhi.pipeline.max_vertex_buffers + 1]bool = @splat(false);
        for (mesh.streams) |stream| {
            const slot: usize = stream.semantic.slot();
            state.formats[slot] = stream.format;
            if (stream.semantic == .joints or stream.semantic == .weights) continue;
            state.stream_mask |= @as(u8, 1) << @intCast(slot);
        }
        for (pieces[0..layout.count]) |piece| {
            const slot = piece.slot orelse continue;
            const fits = if (reuse) |old|
                !old.vertex_buffers[slot].isNone() and old.formats[slot] == state.formats[slot] and piece.bytes.len <= old.vertex_capacity[slot]
            else
                false;
            if (fits) {
                state.vertex_buffers[slot] = reuse.?.vertex_buffers[slot];
                state.vertex_capacity[slot] = reuse.?.vertex_capacity[slot];
                kept[slot] = true;
            } else {
                state.vertex_buffers[slot] = try self.device.createBuffer(.{
                    .label = label,
                    .size = piece.bytes.len,
                    .usage = .{ .vertex = true, .copy_dst = true },
                    .memory = .device_local,
                });
                state.vertex_capacity[slot] = piece.bytes.len;
                made[slot] = state.vertex_buffers[slot];
            }
        }
        const index_at = made.len - 1;
        if (reuse != null and mesh.indices.len <= reuse.?.index_capacity) {
            state.index_buffer = reuse.?.index_buffer;
            state.index_capacity = reuse.?.index_capacity;
            kept[index_at] = true;
        } else {
            state.index_buffer = try self.device.createBuffer(.{
                .label = label,
                .size = mesh.indices.len,
                .usage = .{ .index = true, .copy_dst = true },
                .memory = .device_local,
            });
            state.index_capacity = mesh.indices.len;
            made[index_at] = state.index_buffer;
        }

        if (staged == null) {
            staged = try self.reserveStaging(label, layout.size);
            fillMeshStaging(mesh, staged.?.bytes);
        }
        const reservation = staged.?;
        std.debug.assert(reservation.bytes.len >= layout.size);
        self.unmapStaging(reservation);

        // A kept buffer was last left for shaders to read; on one queue its barrier waits for
        // every earlier submission's reads, so a frame already submitted never sees this copy.
        var barriers: [rhi.pipeline.max_vertex_buffers + 1]rhi.command.BufferBarrier = undefined;
        for (pieces[0..layout.count], 0..) |piece, i| {
            const at = piece.slot orelse index_at;
            const destination = if (piece.slot) |slot| state.vertex_buffers[slot] else state.index_buffer;
            barriers[i] = .{ .buffer = destination, .from = if (kept[at]) .shader_read else .undefined, .to = .copy_dst };
        }
        const cmd = try self.device.beginCommandBuffer();
        var consumed = false;
        errdefer if (!consumed) cmd.discard();
        try cmd.bufferBarrier(barriers[0..layout.count]);
        for (pieces[0..layout.count], barriers[0..layout.count]) |piece, barrier| {
            try cmd.copyBufferToBuffer(.{
                .src = reservation.buffer,
                .src_offset = piece.offset,
                .dst = barrier.buffer,
                .size = piece.bytes.len,
            });
        }
        for (barriers[0..layout.count]) |*barrier| {
            barrier.from = .copy_dst;
            barrier.to = .shader_read;
        }
        try cmd.bufferBarrier(barriers[0..layout.count]);
        consumed = true;
        // Whatever `submit` answers, the queue may have the copy.
        submitted = true;
        try cmd.submit();
        for (pieces[0..layout.count]) |piece| self.uploads.uploaded_bytes += piece.bytes.len;
        return state;
    }

    /// Inside a frame's submission window the mesh is only doomed, as `destroyMaterial`'s is.
    pub fn destroyMesh(self: *Self, handle: MeshHandle) void {
        const state = self.meshes.get(handle) orelse return;
        if (state.doomed) return;
        if (self.recording) {
            if (self.doomed_meshes.append(self.gpa, handle)) |_| {
                state.doomed = true;
                return;
            } else |_| {
                log.warn("mesh destroyed mid-frame without room to defer it; freed now", .{});
            }
        }
        self.destroyMeshState(state);
        _ = self.meshes.remove(handle);
    }

    // -- tones (`tone.md` §8) ---------------------------------------------------------

    /// A tone from `desc`, its table uploaded now. Refused inside a frame's submission window,
    /// and for a grade or table `validGrade` and `validLut` refuse; a refusal holds nothing.
    pub fn createTone(self: *Self, desc: ToneDesc) Error!ToneHandle {
        var state = try self.toneState(desc);
        errdefer self.destroyToneState(&state);
        return self.tones.add(self.gpa, state);
    }

    /// Replaces the tone behind `handle` with `desc`'s, keeping the handle, as a reload of its
    /// record does. Refused as `createTone` is, and for a stale handle; a refusal changes nothing.
    /// The old table is retired by the device once no frame in flight reads it (ADR-0035).
    pub fn writeTone(self: *Self, handle: ToneHandle, desc: ToneDesc) Error!void {
        if (self.recording) return error.InFrame;
        const current = self.tones.get(handle) orelse return error.InvalidTone;
        if (current.doomed) return error.InvalidTone;
        var next = try self.toneState(desc);
        self.destroyToneState(current);
        current.* = next;
        next = undefined;
    }

    fn toneState(self: *Self, desc: ToneDesc) Error!ToneState {
        if (self.recording) return error.InFrame;
        if (desc.grade) |g| if (!validGrade(g)) return error.InvalidTone;
        if (desc.bloom) |b| if (!validBloom(b)) return error.InvalidTone;
        if (desc.metering) |m| if (!validMetering(m)) return error.InvalidTone;
        var state: ToneState = .{
            .name = desc.name,
            .constants = toneConstants(desc),
            .bloom_radius = if (desc.bloom) |b| b.radius else 1,
            .curve = desc.curve,
            .metering = desc.metering,
        };
        if (desc.lut) |lut| {
            if (!validLut(lut.*)) return error.InvalidTone;
            const strip = try lutStripBytes(self.gpa, lut.*);
            defer self.gpa.free(strip);
            state.lut = try createTexture2d(self.device, "render3d tone table", lut.size * lut.size, lut.size, strip);
            errdefer self.device.destroyTexture(state.lut);
            self.uploads.uploaded_bytes += strip.len;
            state.lut_group = try self.device.createBindGroup(.{
                .label = "render3d tone table",
                .layout = self.tone_lut_layout,
                .entries = &.{
                    .{ .binding = 0, .resource = .{ .sampled_texture = state.lut } },
                    .{ .binding = 1, .resource = .{ .sampler = self.tone_lut_sampler } },
                },
            });
        }
        return state;
    }

    /// The content ID a live tone was made with, for `Stats` and the overlay.
    pub fn toneName(self: *const Self, handle: ToneHandle) ?core.ContentId {
        const state = self.tones.getConst(handle) orelse return null;
        return state.name;
    }

    /// Inside a frame's submission window the tone is only doomed: the frame naming it still
    /// draws with it, and it is freed when the window closes, as an environment is.
    pub fn destroyTone(self: *Self, handle: ToneHandle) void {
        const state = self.tones.get(handle) orelse return;
        if (state.doomed) return;
        if (self.recording) {
            if (self.doomed_tones.append(self.gpa, handle)) |_| {
                state.doomed = true;
                return;
            } else |_| {
                log.warn("tone destroyed mid-frame without room to defer it; freed now", .{});
                if (self.view.tone) |named| if (named.eql(handle)) {
                    self.view.tone = null;
                };
            }
        }
        self.freeTone(handle);
    }

    /// Whether a tone handle is live: false for one destroyed or never made.
    pub fn toneLive(self: *const Self, handle: ToneHandle) bool {
        const state = self.tones.getConst(handle) orelse return false;
        return !state.doomed;
    }

    /// Its group and table go now; the device retires them once no frame in flight reads them
    /// (ADR-0035).
    fn freeTone(self: *Self, handle: ToneHandle) void {
        self.destroyToneState(self.tones.get(handle).?);
        _ = self.tones.remove(handle);
    }

    fn destroyToneState(self: *Self, state: *ToneState) void {
        if (!state.lut_group.isNone()) self.device.destroyBindGroup(state.lut_group);
        if (!state.lut.isNone()) self.device.destroyTexture(state.lut);
        state.lut_group = .none;
        state.lut = .none;
    }

    // -- environments (`environment.md` §7.4) ------------------------------------------

    /// An environment with nothing written yet: a frame naming it lights nothing until
    /// `writeEnvironment` fills it. Its handle is stable across every write.
    /// An empty environment, which lights nothing until it is written. `name` is what
    /// `Stats.environment` reports while it lights a frame, `Content`'s record ID.
    pub fn createEnvironment(self: *Self, name: ?core.ContentId) Error!EnvironmentHandle {
        return self.environments.add(self.gpa, .{ .name = name });
    }

    /// Replaces the environment's cube and harmonics with `prefiltered`'s, which the renderer
    /// copies: the caller may free it at once. The new cube is a new GPU texture, so its size
    /// may change; the old one is destroyed once no frame slot binds it. Refused inside a frame's
    /// submission window (`runtime-geometry.md` §4.2); a refusal changes nothing.
    pub fn writeEnvironment(self: *Self, handle: EnvironmentHandle, prefiltered: *const asset.environment.Prefiltered, label: []const u8) Error!void {
        if (self.recording) return error.InFrame;
        const state = self.environments.get(handle) orelse return error.InvalidEnvironment;
        if (state.doomed) return error.InvalidEnvironment;
        if (!validPrefiltered(prefiltered.*)) return error.InvalidEnvironment;
        try self.orphan_cubes.ensureUnusedCapacity(self.gpa, 1);
        const cube = try createCube(self.device, label, prefiltered.size, prefiltered.levels, prefiltered.bytes);
        self.uploads.uploaded_bytes += prefiltered.bytes.len;
        if (!state.cube.isNone()) self.orphan_cubes.appendAssumeCapacity(state.cube);
        state.* = .{ .name = state.name, .cube = cube, .levels = prefiltered.levels, .harmonics = prefiltered.harmonics };
    }

    /// Whether the environment has been written: false for one only created. Null for a handle
    /// this renderer does not hold, or one destroyed.
    pub fn environmentWritten(self: *const Self, handle: EnvironmentHandle) ?bool {
        const state = self.environments.getConst(handle) orelse return null;
        if (state.doomed) return null;
        return !state.cube.isNone();
    }

    /// Inside a frame's submission window the environment is only doomed: the frame that names
    /// it still draws with it, a new `begin` naming it is refused, and it is freed when the
    /// window closes, as `destroyMaterial`'s is.
    pub fn destroyEnvironment(self: *Self, handle: EnvironmentHandle) void {
        const state = self.environments.get(handle) orelse return;
        if (state.doomed) return;
        if (self.recording) {
            if (self.doomed_environments.append(self.gpa, handle)) |_| {
                state.doomed = true;
                return;
            } else |_| {
                // No room to defer it: the frame naming it draws as if it had none.
                log.warn("environment destroyed mid-frame without room to defer it; freed now", .{});
                if (self.view.environment) |named| if (named.eql(handle)) {
                    self.view.environment = null;
                };
            }
        }
        self.freeEnvironment(handle);
    }

    /// Its cube joins the orphans, whatever binds it, and the handle answers nothing more.
    fn freeEnvironment(self: *Self, handle: EnvironmentHandle) void {
        const state = self.environments.get(handle).?;
        if (!state.cube.isNone()) {
            self.orphan_cubes.append(self.gpa, state.cube) catch {
                // No room to wait for the slots: rebind each to the fallback now, which only
                // a device failure stops, and destroy the cube.
                for (self.slots) |*slot| if (slot.bound_cube.eql(state.cube)) {
                    self.bindCube(slot, self.environment_fallback) catch log.warn("an environment's cube could not be unbound; it is destroyed anyway", .{});
                };
                self.device.destroyTexture(state.cube);
            };
        }
        _ = self.environments.remove(handle);
    }

    /// Binds `cube` in `slot`'s world and caster groups, rebuilding them only if it is not what
    /// they bind, then destroys each orphaned cube no slot binds any more. The replaced groups
    /// and cubes are retired by the device once no frame in flight reads them (ADR-0035).
    fn bindCube(self: *Self, slot: *FrameSlot, cube: rhi.TextureHandle) Error!void {
        if (!slot.bound_cube.eql(cube)) {
            const shadow = if (self.shadow_target.isNone()) self.shadow_fallback else self.shadow_target;
            const translucent = if (self.translucent_target.isNone()) self.translucent_fallback else self.translucent_target;
            const world = try self.frameGroup(slot.uniform, shadow, translucent, cube);
            errdefer self.device.destroyBindGroup(world);
            const caster = if (slot.shadow_group.isNone()) rhi.BindGroupHandle.none else try self.frameGroup(slot.uniform, self.shadow_fallback, self.translucent_fallback, cube);
            self.device.destroyBindGroup(slot.group);
            slot.group = world;
            if (!caster.isNone()) {
                self.device.destroyBindGroup(slot.shadow_group);
                slot.shadow_group = caster;
            }
            slot.bound_cube = cube;
        }
        var i: usize = 0;
        while (i < self.orphan_cubes.items.len) {
            const orphan = self.orphan_cubes.items[i];
            const bound = for (self.slots) |other| {
                if (other.bound_cube.eql(orphan)) break true;
            } else false;
            if (bound) {
                i += 1;
                continue;
            }
            self.device.destroyTexture(orphan);
            _ = self.orphan_cubes.swapRemove(i);
        }
    }

    fn frameGroup(self: *Self, uniform: rhi.BufferHandle, shadow: rhi.TextureHandle, translucent: rhi.TextureHandle, cube: rhi.TextureHandle) Error!rhi.BindGroupHandle {
        return self.device.createBindGroup(.{ .label = "render3d frame", .layout = self.frame_layout, .entries = &.{
            .{ .binding = 0, .resource = .{ .uniform_buffer = .{ .buffer = uniform, .size = @sizeOf(lighting.FrameUniform) } } },
            .{ .binding = 1, .resource = .{ .sampled_texture = shadow } },
            .{ .binding = 2, .resource = .{ .sampler = self.shadow_sampler } },
            .{ .binding = 3, .resource = .{ .sampled_texture = translucent } },
            .{ .binding = 4, .resource = .{ .sampler = self.translucent_sampler } },
            .{ .binding = 5, .resource = .{ .sampled_texture = cube } },
            .{ .binding = 6, .resource = .{ .sampler = self.environment_sampler } },
        } });
    }

    /// Frees what was destroyed inside the window, once nothing can still record it: when
    /// `recordFrame` ends, when a frame is abandoned by the next `begin`, and at `deinit`.
    fn freeDoomed(self: *Self) void {
        for (self.doomed_materials.items) |handle| {
            const state = self.materials.get(handle).?;
            self.destroyMaterialState(state);
            _ = self.materials.remove(handle);
        }
        self.doomed_materials.clearRetainingCapacity();
        for (self.doomed_meshes.items) |handle| {
            const state = self.meshes.get(handle).?;
            self.destroyMeshState(state);
            _ = self.meshes.remove(handle);
        }
        self.doomed_meshes.clearRetainingCapacity();
        for (self.doomed_environments.items) |handle| self.freeEnvironment(handle);
        self.doomed_environments.clearRetainingCapacity();
        for (self.doomed_tones.items) |handle| self.freeTone(handle);
        self.doomed_tones.clearRetainingCapacity();
    }

    pub fn begin(self: *Self, view: FrameView) Error!void {
        if (!view.camera.isValid() or view.target_size.isEmpty()) return error.InvalidCamera;
        for (view.clear_color) |channel| {
            if (!std.math.isFinite(channel) or channel < 0 or channel > 65504) return error.InvalidCamera;
        }
        if (view.clear_color[3] > 1) return error.InvalidCamera;
        if (view.exposure_ev100) |ev| {
            const scale = lighting.exposureScale(ev);
            if (!std.math.isFinite(ev) or !std.math.isFinite(scale) or scale <= 0) return error.InvalidCamera;
        }
        for (view.ambient) |channel| if (!std.math.isFinite(channel) or channel < 0) return error.InvalidCamera;
        if (!std.math.isFinite(view.shadow_distance) or view.shadow_distance <= 0) return error.InvalidCamera;
        if (!std.math.isFinite(view.environment_intensity) or view.environment_intensity < 0 or view.environment_intensity > 65504 or
            !std.math.isFinite(view.environment_rotation)) return error.InvalidCamera;
        // A frame begun and never recorded is abandoned: nothing will record its draws.
        self.freeDoomed();
        // `freeDoomed` has just freed every environment destroyed inside the last window, so a
        // destroyed handle is stale here and no doomed one survives to be named.
        if (view.environment) |handle| {
            if (self.environments.getConst(handle) == null) return error.InvalidEnvironment;
        }
        if (view.tone) |handle| {
            if (self.tones.getConst(handle) == null) return error.InvalidTone;
        }
        self.view = view;
        self.view_matrix = view.camera.viewMatrix();
        self.view_projection = view.camera.viewProjection(view.target_size.width, view.target_size.height);
        self.frustum = .fromViewProjection(self.view_projection);
        self.draws.clearRetainingCapacity();
        self.palettes.clearRetainingCapacity();
        self.skin_frame = null;
        self.skin_vertex = .none;
        self.order.clearRetainingCapacity();
        self.planned_draws = null;
        self.frame = null;
        self.stats = .{
            .mesh_updates = self.uploads.mesh_updates,
            .texture_writes = self.uploads.texture_writes,
            .uploaded_bytes = self.uploads.uploaded_bytes,
            .particle_emitters = self.particle_counts.emitters,
            .particles = self.particle_counts.particles,
            .particle_emitters_culled = self.particle_counts.culled,
            .particles_dropped = self.particle_counts.dropped,
            .particle_emitters_refused = self.particle_counts.refused,
            .exposure_ev100 = view.exposure_ev100,
        };
        if (view.tone) |handle| {
            const state = self.tones.getConst(handle).?;
            self.stats.tone = state.name;
            self.stats.curve = state.curve;
        }
        self.uploads = .{};
        self.particle_counts = .{};
        self.light_count = 0;
        self.has_shadow_caster = false;
        self.recording = true;
    }

    /// Submission-order values; every refusal leaves the frame untouched.
    pub fn addLight(self: *Self, light: Light) Error!void {
        if (!self.recording or self.planned_draws != null or self.frame != null or self.skin_frame != null) return error.NotRecording;
        if (!lighting.valid(light)) return error.InvalidLight;
        // One casting directional light; any number of casting spots and point lights, which
        // the frame's tiles are shared among (`shadows-local.md` §5).
        if (light.casts_shadow and light.kind == .directional and self.has_shadow_caster) return error.InvalidShadowCaster;
        if (self.light_count == max_lights) return error.TooManyLights;
        self.lights[self.light_count] = light;
        self.light_count += 1;
        self.has_shadow_caster = self.has_shadow_caster or (light.casts_shadow and light.kind == .directional);
        self.stats.lights = self.light_count;
        self.planned_draws = null;
    }

    pub fn drawMesh(self: *Self, draw: MeshDraw) Error!void {
        if (!self.recording or self.frame != null or self.skin_frame != null) return error.NotRecording;
        const mesh = self.liveMesh(draw.mesh) orelse return error.InvalidMesh;
        const material = self.materials.getConst(draw.material) orelse return error.InvalidMaterial;
        if (material.doomed) return error.InvalidMaterial;
        const model = self.models.items[material.model].desc;
        if (draw.submesh >= mesh.submeshes.len) return error.InvalidSubmesh;
        if (!matrixFinite(draw.world)) return error.InvalidTransform;
        if (!(StreamSet{ .bits = mesh.stream_mask }).contains(model.requires)) return error.MissingStream;
        try self.validateSkin(draw.mesh, draw.skin);

        const has_uv = (model.optional.has(.uv0) or model.requires.has(.uv0)) and mesh.stream_mask & (@as(u8, 1) << @intFromEnum(asset.MeshSemantic.uv0)) != 0;
        const has_color = (model.optional.has(.color) or model.requires.has(.color)) and mesh.stream_mask & (@as(u8, 1) << @intFromEnum(asset.MeshSemantic.color)) != 0;
        const float_color = has_color and mesh.formats[@intFromEnum(asset.MeshSemantic.color)].? == .float32x4;
        const has_normal = model.requires.has(.normal);
        const has_tangent = (model.optional.has(.tangent) or model.requires.has(.tangent)) and mesh.stream_mask & 4 != 0;
        const normal_map = model.features.normal_mapping and !material.desc.normal_texture.isNone();
        if (normal_map and !has_tangent) return error.MissingStream;
        const vertex_layout: u5 = @as(u5, @intFromBool(has_color)) |
            (@as(u5, @intFromBool(has_uv)) << 1) |
            (@as(u5, @intFromBool(float_color)) << 2) |
            (@as(u5, @intFromBool(has_normal)) << 3) |
            (@as(u5, @intFromBool(has_tangent)) << 4);
        const cull: Cull = if (material.desc.double_sided or model.features.two_sided)
            .none
        else if (draw.world.determinant() < 0)
            .back_cw
        else
            .back_ccw;

        const bounds = if (mesh.skin) |bind| skinning.posedBounds(bind.bounds, draw.skin.?, draw.world) else frustum_mod.Bounds.transformed(mesh.submesh_bounds[draw.submesh], draw.world);
        const view_center = self.view_matrix.mulPoint(bounds.center);
        const sort_depth = if (std.math.isFinite(view_center.z)) -view_center.z else std.math.inf(f32);
        try self.draws.ensureUnusedCapacity(self.gpa, 1);
        const palette_offset = self.palettes.items.len;
        if (draw.skin) |matrices| try self.palettes.appendSlice(self.gpa, matrices);
        self.draws.appendAssumeCapacity(.{
            .mesh = draw.mesh,
            .submesh = draw.submesh,
            .world = draw.world,
            .material = draw.material,
            .pipeline_key = .{ .model = material.model, .vertex_layout = vertex_layout, .normal_map = normal_map, .alpha = material.desc.alpha_mode, .cull = cull },
            .alpha = material.desc.alpha_mode,
            .depth = sort_depth,
            .bounds = bounds,
            .submission = @intCast(self.draws.items.len),
            .palette_offset = palette_offset,
        });
        self.planned_draws = null;
    }

    pub fn plan(self: *Self) Error!void {
        if (!self.recording or self.frame != null or self.skin_frame != null) return error.NotRecording;
        for (self.draws.items) |*item| {
            item.kept = false;
            item.skin_offset = null;
            item.budget_dropped = false;
        }
        self.order.clearRetainingCapacity();
        try self.order.ensureTotalCapacity(self.gpa, self.draws.items.len);
        var culled: u32 = 0;
        for (self.draws.items, 0..) |item, i| {
            if (self.config.cull and self.frustum.excludes(item.bounds)) {
                culled += 1;
                continue;
            }
            self.order.appendAssumeCapacity(@intCast(i));
        }
        std.mem.sort(u32, self.order.items, self.draws.items, drawLessThan);
        self.stats.culled = culled;
        self.shadow_fit = null;
        self.shadow_order.clearRetainingCapacity();
        self.translucent_order.clearRetainingCapacity();
        self.stats.shadow_culled = 0;
        self.stats.shadow_cascades = 0;
        self.stats.shadow_tiles = 0;
        self.stats.shadow_local_lights = 0;
        self.stats.shadow_lights_unseen = 0;
        self.stats.shadow_lights_dropped = 0;
        self.shadow_atlas.reset();
        self.shadow_tile_count = 0;
        for (&self.light_tiles) |*t| t.* = .{ 0, 0 };
        if (self.config.shadow_size != 0) try self.placeShadowTiles();
        if (self.shadow_tile_count != 0) {
            var light_frusta: [shadow_atlas.max_tiles]frustum_mod.Frustum = undefined;
            for (self.shadow_clip[0..self.shadow_tile_count], 0..) |clip, t| light_frusta[t] = .fromViewProjection(clip);
            // Each tile's casters are culled against its own frustum (`shadows-cascaded.md` §4,
            // `shadows-local.md` §6); a caster in two tiles is drawn into both, and one culled
            // from two is counted twice.
            try self.shadow_order.ensureTotalCapacity(self.gpa, self.draws.items.len);
            try self.translucent_order.ensureTotalCapacity(self.gpa, self.draws.items.len);
            for (self.draws.items, 0..) |*item, i| {
                const material = self.materials.getConst(item.material) orelse continue;
                if (!self.castsShadow(material)) continue;
                // A blend caster filters light through the second pass, or casts nothing when
                // the host turned translucent shadows off (`shadows-local.md` §9).
                const translucent = item.alpha == .blend;
                if (translucent and !self.config.shadow_translucent) continue;
                var mask: u32 = 0;
                for (light_frusta[0..self.shadow_tile_count], 0..) |light_frustum, t| {
                    if (self.config.cull and light_frustum.excludes(item.bounds)) {
                        self.stats.shadow_culled += 1;
                    } else mask |= @as(u32, 1) << @intCast(t);
                }
                item.shadow_tiles = mask;
                if (mask != 0) (if (translucent) &self.translucent_order else &self.shadow_order).appendAssumeCapacity(@intCast(i));
            }
            self.stats.shadow_tiles = self.shadow_tile_count;
        }
        for (self.order.items) |i| self.draws.items[i].kept = true;
        for (self.shadow_order.items) |i| self.draws.items[i].kept = true;
        for (self.translucent_order.items) |i| self.draws.items[i].kept = true;
        self.stats.skinned_draws = 0;
        self.stats.skinned_vertices = 0;
        self.stats.skin_budget_dropped = 0;
        // Budget order is submission order, never the pipeline/depth sort or worker order.
        for (self.draws.items) |*item| {
            if (!item.kept) continue;
            const mesh = self.meshes.getConst(item.mesh) orelse continue;
            const bind = mesh.skin orelse continue;
            const count: u32 = @intCast(bind.positions.len);
            if (count > self.config.max_skinned_vertices - self.stats.skinned_vertices) {
                item.budget_dropped = true;
                self.stats.skin_budget_dropped += 1;
                continue;
            }
            item.skin_offset = self.stats.skinned_vertices;
            self.stats.skinned_vertices += count;
            self.stats.skinned_draws += 1;
        }
        self.removeBudgetDrops(&self.order);
        self.removeBudgetDrops(&self.shadow_order);
        self.removeBudgetDrops(&self.translucent_order);
        self.planned_draws = @intCast(self.draws.items.len);
    }

    pub fn validateSkin(self: *const Self, handle: MeshHandle, matrices: ?[]const Mat4) Error!void {
        const mesh = self.liveMesh(handle) orelse return error.InvalidMesh;
        if (mesh.skin) |bind| {
            try skinning.validate(matrices orelse return error.MissingSkin, bind.bounds.len);
        } else if (matrices != null) return error.UnexpectedSkin;
    }

    pub fn submeshCount(self: *const Self, handle: MeshHandle) ?u32 {
        return @intCast((self.meshes.getConst(handle) orelse return null).submeshes.len);
    }

    pub fn meshJointCount(self: *const Self, handle: MeshHandle) ?usize {
        const mesh = self.liveMesh(handle) orelse return null;
        return if (mesh.skin) |bind| bind.bounds.len else 0;
    }

    /// A doomed mesh answers nothing, as a destroyed one does; only recording still reads it.
    fn liveMesh(self: *const Self, handle: MeshHandle) ?*const MeshState {
        const state = self.meshes.getConst(handle) orelse return null;
        return if (state.doomed) null else state;
    }

    fn removeBudgetDrops(self: *Self, order: *std.ArrayList(u32)) void {
        var len: usize = 0;
        for (order.items) |i| if (!self.draws.items[i].budget_dropped) {
            order.items[len] = i;
            len += 1;
        };
        order.items.len = len;
    }

    /// Optional host timing seam; `prepare` also calls it, without repeating completed work.
    /// It joins all jobs and submits copies before any pass is opened.
    /// Skins this frame's admitted vertices on the CPU and records their copy into `cmd`, the
    /// frame's own command buffer, ahead of the passes recorded after it.
    pub fn prepareSkin(self: *Self, cmd: *rhi.CommandBuffer, frame: rhi.FrameContext) Error!void {
        if (!self.recording) return error.NotRecording;
        if (frame.slot >= self.slots.len) return error.InvalidFrameSlot;
        if (!self.device.in_frame or frame.index != self.device.frame_index or frame.slot != self.device.frame_slot or !frame.surface_texture.eql(self.device.surface_texture)) return error.InvalidFrame;
        if (self.skin_frame) |index| {
            if (index != frame.index) return error.InvalidFrame;
            if (self.stats.skinned_vertices != 0 and self.skin_vertex.isNone()) return error.NotRecording;
            return;
        }
        if (self.planned_draws == null or self.planned_draws.? != self.draws.items.len) try self.plan();
        const count = self.stats.skinned_vertices;
        if (count != 0) {
            if (self.skin_buffer == null) {
                const bytes = try self.gpa.alignedAlloc(u8, .@"16", @as(usize, self.config.max_skinned_vertices) * 40);
                errdefer self.gpa.free(bytes);
                const buffer = try rhi.FrameVertexBuffer.init(self.device, bytes.len);
                self.skin_bytes = bytes;
                self.skin_buffer = buffer;
            }
            // Separate contiguous streams, packed to this frame's admitted vertex count.
            const positions = std.mem.bytesAsSlice([3]f32, self.skin_bytes[0 .. @as(usize, count) * 12]);
            const normals = std.mem.bytesAsSlice([3]f32, @as([]align(4) u8, @alignCast(self.skin_bytes[@as(usize, count) * 12 .. @as(usize, count) * 24])));
            const tangents = std.mem.bytesAsSlice([4]f32, @as([]align(4) u8, @alignCast(self.skin_bytes[@as(usize, count) * 24 .. @as(usize, count) * 40])));
            @memset(self.skin_bytes[0 .. @as(usize, count) * 40], 0);
            for (self.draws.items) |item| {
                const offset = item.skin_offset orelse continue;
                const mesh = self.meshes.getConst(item.mesh) orelse continue;
                const bind = mesh.skin.?;
                const end = offset + bind.positions.len;
                const write: skinning.Write = .{
                    .input = bind.input(),
                    .matrices = self.palettes.items[item.palette_offset..][0..bind.bounds.len],
                    .output = .{ .positions = positions[offset..end], .normals = if (bind.normals != null) normals[offset..end] else null, .tangents = if (bind.tangents != null) tangents[offset..end] else null },
                };
                self.config.jobs.forChunks(@intCast(bind.positions.len), skinning.grain, &write, skinning.Write.chunk);
            }
            // Failure is consumed, just like the underlying frame helper's update.
            self.skin_frame = frame.index;
            self.skin_vertex = try self.skin_buffer.?.updateIn(cmd, frame, self.skin_bytes[0 .. @as(usize, count) * 40]);
        }
        self.skin_frame = frame.index;
    }

    pub fn prepare(self: *Self, cmd: *rhi.CommandBuffer, frame: rhi.FrameContext) Error!void {
        if (!self.recording) return error.NotRecording;
        if (frame.slot >= self.slots.len) return error.InvalidFrameSlot;
        self.seeFrame(frame.index);
        if (self.planned_draws == null or self.planned_draws.? != self.draws.items.len) try self.plan();
        try self.prepareSkin(cmd, frame);
        try self.ensureTargets(self.view.target_size);
        // The slot's last frame is complete (`beginFrame` waited for it): its copy can be read.
        self.collectMeasurement(&self.slots[frame.slot]);
        self.capture.arrive(frame);
        if (self.latest_measurement) |m| {
            self.stats.measured_luminance = m.luminance();
            self.stats.measurement_age = frame.index -| m.frame;
        }
        if ((self.bloomStrength() > 0 or self.frameMetering() != null) and self.bloom.count == 0) {
            self.bloom = try BloomChain.init(self.device, self.tone_layout, self.bloom_up_layout, self.bloom_sampler, self.hdr_target, self.target_size);
        }
        self.prepareCapture();
        for (self.order.items) |draw_index| _ = try self.ensurePipeline(self.draws.items[draw_index].pipeline_key);
        if (self.shadow_tile_count != 0) {
            try self.ensureShadowResources();
            for (self.shadow_order.items) |i| _ = try self.ensurePipeline(self.shadowKey(self.draws.items[i]));
            if (self.translucent_order.items.len != 0) {
                try self.ensureTranslucentResources();
                for (self.translucent_order.items) |i| _ = try self.ensurePipeline(self.shadowKey(self.draws.items[i]));
            }
        }

        const slot = self.slots[frame.slot];
        const bytes = try self.device.mapBuffer(slot.uniform);
        var uniform = lighting.packFrame(self.view_projection, self.view.camera.position, self.view.exposure_ev100, self.view.ambient, self.lights[0..self.light_count]);
        if (self.shadow_tile_count != 0) {
            const atlas = shadowAtlasExtent(self.config);
            const forward = Mat4.fromQuat(self.view.camera.rotation).mulPoint(Vec3.forward);
            uniform.counts[2] = @intFromBool(self.view.shadow_tint);
            // The lit shaders read the transmittance atlas only in a frame that drew into it.
            if (self.translucent_order.items.len != 0) uniform.counts[3] |= lighting.frame_translucent;
            uniform.camera_forward = .{ forward.x, forward.y, forward.z, self.config.shadow_cascade_blend };
            const texel_u = 1 / @as(f32, @floatFromInt(atlas.width));
            const texel_v = 1 / @as(f32, @floatFromInt(atlas.height));
            uniform.shadow_parameters = .{ texel_u, texel_v, 2 * texel_u, 2 * texel_v };
            // The widest penumbra, in texels, where the uniform has a free lane (§10).
            uniform.ambient[3] = self.config.shadow_penumbra_max;
            if (self.shadow_fit) |cascades| {
                uniform.counts[1] = cascades.count;
                for (0..cascades.count) |c| uniform.shadow_splits[c] = cascades.splits[c + 1];
            }
            for (0..self.shadow_tile_count) |t| {
                const rect = shadowTileRect(self.config, self.shadow_tiles[t]);
                uniform.shadow_tiles[t] = rect;
                uniform.shadow_tile_parameters[t] = .{ self.shadow_tile_offset[t][0], self.shadow_tile_offset[t][1], self.shadow_tile_offset[t][2], lighting.translucent_bias };
                uniform.shadow_matrices[t] = lighting.tileMatrix(self.shadow_clip[t], rect);
            }
            for (self.light_tiles[0..self.light_count], 0..) |tiles, li| {
                if (tiles[1] == 0) continue;
                uniform.lights[li].cone_shadow[2] = @floatFromInt(tiles[0] + 1);
                uniform.lights[li].cone_shadow[3] = @floatFromInt(tiles[1]);
            }
        }
        // The environment's lanes and bit, and its cube bound in this slot's groups (§8).
        var cube = self.environment_fallback;
        if (self.view.environment) |handle| {
            const state = self.environments.getConst(handle).?; // `begin` checked it; a destroy since is deferred.
            if (!state.cube.isNone()) {
                lighting.packEnvironment(&uniform, state.harmonics, state.levels, self.view.environment_intensity, self.view.environment_rotation);
                cube = state.cube;
                self.stats.environment = state.name;
            }
        }
        @memcpy(bytes[0..@sizeOf(lighting.FrameUniform)], std.mem.asBytes(&uniform));
        self.device.unmapBuffer(slot.uniform);
        try self.bindCube(&self.slots[frame.slot], cube);
        self.frame = frame;
    }

    fn worldPassDesc(self: *Self) rhi.RenderPassDesc {
        if (self.config.sample_count == 1) {
            self.pass_color[0] = .{
                .texture = self.hdr_target,
                .load = .{ .clear = .{ .color = self.view.clear_color } },
                .store = .store,
                .initial_state = .undefined,
                .final_state = .shader_read,
            };
        } else {
            self.pass_color[0] = .{
                .texture = self.color_target,
                .load = .{ .clear = .{ .color = self.view.clear_color } },
                .store = .discard,
                .initial_state = .undefined,
                .final_state = .render_target,
                .resolve = .{
                    .texture = self.hdr_target,
                    .initial_state = .undefined,
                    .final_state = .shader_read,
                },
            };
        }
        return .{
            .label = "render3d world",
            .color = &self.pass_color,
            .depth = .{
                .texture = self.depth_target,
                .load = .{ .clear = .{ .depth_stencil = .{ .depth = 0 } } },
                .store = .discard,
                .initial_state = .undefined,
                .final_state = .depth_stencil,
            },
        };
    }

    pub fn recordFrame(self: *Self, cmd: *rhi.CommandBuffer, frame: rhi.FrameContext, overlay: bool) Error!void {
        if (!self.recording) return error.NotRecording;
        const prepared = self.frame orelse return error.NotRecording;
        if (prepared.slot != frame.slot or prepared.index != frame.index or !prepared.surface_texture.eql(frame.surface_texture)) return error.InvalidFrameSlot;
        defer {
            self.recording = false;
            self.last_stats = self.stats;
            self.freeDoomed();
        }
        if (self.shadow_tile_count != 0) {
            const translucent = self.translucent_order.items.len != 0;
            {
                const shadow_pass = try cmd.beginRenderPass(.{
                    .label = "render3d shadow",
                    .color = &.{},
                    .depth = .{ .texture = self.shadow_target, .load = .{ .clear = .{ .depth_stencil = .{ .depth = 0 } } }, .store = .store, .initial_state = .undefined, .final_state = if (translucent) .depth_stencil else .shader_read },
                });
                defer shadow_pass.end();
                try self.recordShadow(shadow_pass);
            }
            // The translucent casters, over the depth the first pass left, which they test and
            // never write (`shadows-local.md` §9).
            if (translucent) {
                const pass = try cmd.beginRenderPass(.{
                    .label = "render3d translucent shadow",
                    .color = &.{.{ .texture = self.translucent_target, .load = .{ .clear = .{ .color = .{ 1, 1, 1, 0 } } }, .store = .store, .initial_state = .undefined, .final_state = .shader_read }},
                    .depth = .{ .texture = self.shadow_target, .load = .load, .store = .store, .initial_state = .depth_stencil, .final_state = .shader_read },
                });
                defer pass.end();
                try self.recordTranslucent(pass);
            }
        }
        {
            const pass = try cmd.beginRenderPass(self.worldPassDesc());
            defer pass.end();
            try self.recordWorld(pass);
        }
        const bloom = self.bloomStrength() > 0 and self.bloom.count != 0;
        const metering = if (self.bloom.count != 0) self.frameMetering() else null;
        if (bloom or metering != null) {
            const state = self.tones.getConst(self.view.tone.?).?;
            const measured = tone_mod.measureLevel(self.bloom.size.width, self.bloom.size.height);
            // Only measuring: the chain down as far as the measured level, and no further.
            const down = if (bloom) self.bloom.count else measured + 1;
            try self.recordBloomDown(cmd, &self.bloom, down, true);
            if (metering) |m| try self.copyMeasurement(cmd, frame, measured, m);
            if (bloom) try self.recordBloomUp(cmd, &self.bloom, state.bloom_radius);
            self.stats.bloom_levels = down;
        }
        if (self.capture.phase == .prepared) try self.recordCapture(cmd, frame, bloom);
        const tone = try cmd.beginRenderPass(.{
            .label = "render3d tone map",
            .color = &.{.{ .texture = frame.surface_texture, .load = .discard, .store = .store, .initial_state = .undefined, .final_state = if (overlay) .render_target else .present }},
        });
        defer tone.end();
        tone.setViewport(.{ .width = @floatFromInt(self.view.target_size.width), .height = @floatFromInt(self.view.target_size.height) });
        tone.setScissor(.{ .width = self.view.target_size.width, .height = self.view.target_size.height });
        self.drawTone(tone, self.tone_pipeline, self.tone_group, if (bloom) self.bloom.resultGroup() else null, 0);
    }

    /// The tone pass's one draw: the frame's tone over `hdr`, mixed with `glow`, the bloom
    /// chain's result, when the frame blooms. The surface and a picture of it are both this.
    fn drawTone(self: *Self, pass: *rhi.RenderPass, pipeline: rhi.RenderPipelineHandle, hdr: rhi.BindGroupHandle, glow: ?rhi.BindGroupHandle, taps: u32) void {
        pass.setPipeline(pipeline);
        pass.setBindGroup(0, hdr);
        const named = if (self.view.tone) |handle| self.tones.getConst(handle) else null;
        const lut_group = if (named) |t| (if (t.lut_group.isNone()) self.tone_lut_fallback_group else t.lut_group) else self.tone_lut_fallback_group;
        pass.setBindGroup(1, lut_group);
        pass.setBindGroup(2, glow orelse self.bloom_fallback_group);
        var constants = if (named) |t| t.constants else ToneConstants.none;
        if (glow != null) constants.bloom[1] = 1 / @as(f32, @floatFromInt(self.bloom.count)) else constants.bloom[0] = 0;
        constants.mode[3] = taps;
        pass.setInlineConstants(std.mem.asBytes(&constants));
        pass.draw(.{ .vertex_count = 3 });
    }

    /// The frame's tone's bloom strength: 0 with no tone, no bloom, or a chain the target is too
    /// small for.
    fn bloomStrength(self: *const Self) f32 {
        const handle = self.view.tone orelse return 0;
        const state = self.tones.getConst(handle) orelse return 0;
        if (tone_mod.bloomLevels(self.view.target_size.width, self.view.target_size.height) == 0) return 0;
        return state.constants.bloom[0];
    }

    /// The frame's tone's metering, when it measures and the target has a chain.
    fn frameMetering(self: *const Self) ?tone_mod.Metering {
        const handle = self.view.tone orelse return null;
        const state = self.tones.getConst(handle) orelse return null;
        if (tone_mod.bloomLevels(self.view.target_size.width, self.view.target_size.height) == 0) return null;
        return state.metering;
    }

    /// Copies chain level `level` into the slot's readback buffer, grown to fit, and records what
    /// reading it needs: the frame, the size and the exposure scale it was drawn with.
    fn copyMeasurement(self: *Self, cmd: *rhi.CommandBuffer, frame: rhi.FrameContext, level: u32, metering: tone_mod.Metering) Error!void {
        const slot = &self.slots[frame.slot];
        const size = self.bloom.levelSize(level);
        const bytes = @as(u64, size.width) * size.height * 8;
        if (slot.readback_bytes < bytes) {
            const buffer = try self.device.createBuffer(.{ .label = "render3d measurement", .size = bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
            if (!slot.readback.isNone()) self.device.destroyBuffer(slot.readback);
            slot.readback = buffer;
            slot.readback_bytes = bytes;
        }
        const texture = self.bloom.levels[level];
        try cmd.textureBarrier(&.{.{ .texture = texture, .from = .shader_read, .to = .copy_src }});
        try cmd.copyTextureToBuffer(.{ .src = texture, .size = .{ .width = size.width, .height = size.height }, .dst = slot.readback });
        try cmd.textureBarrier(&.{.{ .texture = texture, .from = .copy_src, .to = .shader_read }});
        slot.pending = .{
            .frame = frame.index,
            .width = size.width,
            .height = size.height,
            .exposure_scale = lighting.exposureScale(self.view.exposure_ev100),
            .metering = metering,
        };
    }

    /// Reads the slot's copy, if its frame made one, into `latest_measurement`. A copy that
    /// meters nothing (all black, say) leaves the last measurement standing.
    fn collectMeasurement(self: *Self, slot: *FrameSlot) void {
        const pending = slot.pending orelse return;
        slot.pending = null;
        const count = @as(usize, pending.width) * pending.height;
        self.measure_texels.resize(self.gpa, count) catch {
            log.warn("no memory to read a measurement; the last one stands", .{});
            return;
        };
        const mapped = self.device.mapBuffer(slot.readback) catch {
            log.warn("a measurement's buffer could not be mapped; the last one stands", .{});
            return;
        };
        defer self.device.unmapBuffer(slot.readback);
        for (self.measure_texels.items, 0..) |*t, i| {
            const texel = std.mem.bytesAsValue([4]f16, mapped[i * 8 ..][0..8]).*;
            t.* = .{ texel[0], texel[1], texel[2] };
        }
        if (tone_mod.measure(self.measure_texels.items, pending.width, pending.height, pending.exposure_scale, pending.metering, pending.frame)) |m| {
            self.latest_measurement = m;
        }
    }

    /// The latest frame's luminance read back (`tone.md` §5.1), `frames_in_flight` frames after
    /// it was drawn; null before the first. Read it once a frame; it changes only what is drawn.
    pub fn measurement(self: *const Self) ?tone_mod.Measurement {
        return self.latest_measurement;
    }

    // -- pictures (`second3d.md` §8) ---------------------------------------------------

    /// Asks for a picture of the next frame prepared, `size` pixels, cropped from the frame's
    /// middle to `size`'s shape: the frame's own exposure, bloom, grade and curve, and nothing
    /// 2D, which is drawn afterwards. `takeCapture` gives it some frames later. Refused outside
    /// `capture.min_side` to `capture.max_side`, and while an earlier one is unanswered.
    pub fn requestCapture(self: *Self, size: Extent2D) Error!void {
        if (!capture_mod.validSize(size)) return error.InvalidCaptureSize;
        if (self.capture.phase != .idle) return error.CaptureInFlight;
        self.capture.phase = .asked;
        self.capture.size = size;
        self.capture.polls = 0;
    }

    /// The picture asked for, once its frame's slot has come round, its bytes in `gpa`'s memory;
    /// or that it is pending; or why there will be none. Call it once a frame: the
    /// `capture.patience`th call with no answer ends the request, so a minimised window or a
    /// lost device cannot keep a caller waiting. Every answer but `pending` ends the request.
    pub fn takeCapture(self: *Self, gpa: Allocator) capture_mod.Capture {
        switch (self.capture.phase) {
            .idle => return .idle,
            .asked, .prepared, .drawn => |phase| {
                self.capture.polls += 1;
                if (self.capture.polls < capture_mod.patience) return .pending;
                // Its frame may still run, and must not write into the next picture's buffer.
                if (phase == .drawn) self.capture.dropTargets(self.device);
                self.capture.phase = .idle;
                return .{ .no_picture = .no_frame };
            },
            .ready => {
                self.capture.phase = .idle;
                return self.readCapture(gpa);
            },
            .failed => {
                self.capture.phase = .idle;
                return .{ .no_picture = self.capture.why };
            },
        }
    }

    fn readCapture(self: *Self, gpa: Allocator) capture_mod.Capture {
        const c = &self.capture;
        const len: usize = @intCast(c.bytes());
        const mapped = self.device.mapBuffer(c.readback) catch return .{ .no_picture = .frame_failed };
        defer self.device.unmapBuffer(c.readback);
        // The null backend's copies move no bytes, a ticket's included.
        if (rhi.backend != .null and std.mem.readInt(u64, mapped[len..][0..8], .little) != c.frame) return .{ .no_picture = .frame_failed };
        // Not `Image.alloc`: a safe build fills what that returns, which here took longer than the
        // copy that writes over every byte of it.
        const pixels = gpa.rawAlloc(len, .of(u8), @returnAddress()) orelse return .{ .no_picture = .no_memory };
        const image: asset.Image = .{ .width = c.size.width, .height = c.size.height, .pixels = pixels[0..len] };
        copyOpaque(image.pixels, mapped[0..len]);
        return .{ .picture = .{ .frame = c.frame, .image = image } };
    }

    /// Copies whole texels, each made opaque: the tone pass passes on the frame's alpha, which is
    /// the clear colour's or a blend's. Sixteen texels at a time, since a texel at a time took
    /// longer than drawing the picture did.
    fn copyOpaque(out: []u8, in: []const u8) void {
        const wide = 64;
        const alpha: [wide]u8 = comptime @bitCast(@as([wide / 4][4]u8, @splat(.{ 0, 0, 0, 255 })));
        var at: usize = 0;
        while (at + wide <= in.len) : (at += wide) {
            const texels: @Vector(wide, u8) = in[at..][0..wide].*;
            out[at..][0..wide].* = texels | @as(@Vector(wide, u8), alpha);
        }
        while (at < in.len) : (at += 4) out[at..][0..4].* = .{ in[at], in[at + 1], in[at + 2], 255 };
    }

    /// Makes what the picture asked for needs, before its frame records. A picture that cannot
    /// be made is over, and its frame is drawn as any other.
    fn prepareCapture(self: *Self) void {
        const c = &self.capture;
        if (c.phase != .asked and c.phase != .prepared) return;
        c.plan = capture_mod.Plan.of(self.target_size, c.size, self.device.capabilities().max_texture_dimension) orelse return c.fail(.frame_shape);
        self.makeCapture() catch |err| {
            log.warn("no picture of this frame: its targets could not be made ({t})", .{err});
            return c.fail(.no_memory);
        };
        c.phase = .prepared;
    }

    fn makeCapture(self: *Self) Error!void {
        const c = &self.capture;
        try c.makeTargets(self.device);
        try c.makeSource(self.device, self.tone_layout, self.bloom_sampler, self.hdr_target);
    }

    /// The picture's pass and its copies, after the frame's bloom and before its tone pass. An
    /// error here is the frame's, as any recording error is, and ends the request too.
    fn recordCapture(self: *Self, cmd: *rhi.CommandBuffer, frame: rhi.FrameContext, bloom: bool) Error!void {
        const c = &self.capture;
        errdefer c.fail(.frame_failed);
        {
            const pass = try cmd.beginRenderPass(.{
                .label = "render3d picture",
                .color = &.{.{ .texture = c.target, .load = .discard, .store = .store, .initial_state = .undefined, .final_state = .copy_src }},
            });
            defer pass.end();
            // The whole frame over a picture that shows its middle: the crop is the viewport's.
            pass.setViewport(c.plan.viewport);
            pass.setScissor(.{ .width = c.size.width, .height = c.size.height });
            self.drawTone(pass, self.picture_pipeline, c.lit, if (bloom) self.bloom.resultGroup() else null, c.plan.taps);
        }
        const mapped = try self.device.mapBuffer(c.ticket);
        std.mem.writeInt(u64, mapped[0..8], frame.index, .little);
        self.device.unmapBuffer(c.ticket);
        try cmd.copyTextureToBuffer(.{ .src = c.target, .size = .{ .width = c.size.width, .height = c.size.height }, .dst = c.readback });
        try cmd.copyBufferToBuffer(.{ .src = c.ticket, .dst = c.readback, .dst_offset = c.bytes(), .size = @sizeOf(u64) });
        c.phase = .drawn;
        c.slot = frame.slot;
        c.frame = frame.index;
    }

    /// `chain`'s passes over its source (`tone.md` §6): each level from the one above it, the
    /// first with Karis's average when `karis`, then from the smallest each level's tent added
    /// into the next larger, ending at level 0, every level left in `shader_read`.
    fn recordBloom(self: *Self, cmd: *rhi.CommandBuffer, chain: *const BloomChain, radius: f32, karis: bool) Error!void {
        try self.recordBloomDown(cmd, chain, chain.count, karis);
        try self.recordBloomUp(cmd, chain, radius);
    }

    /// The first `levels` of the down chain.
    fn recordBloomDown(self: *Self, cmd: *rhi.CommandBuffer, chain: *const BloomChain, levels: u32, karis: bool) Error!void {
        for (0..levels) |i| {
            try self.recordDown(cmd, "render3d bloom down", chain.levels[i], chain.levelSize(@intCast(i)), if (i == 0) chain.source else chain.groups[i - 1], karis and i == 0);
        }
    }

    /// One downsample of what `source` binds into the whole of `target`.
    fn recordDown(self: *Self, cmd: *rhi.CommandBuffer, label: []const u8, target: rhi.TextureHandle, size: Extent2D, source: rhi.BindGroupHandle, karis: bool) Error!void {
        const pass = try cmd.beginRenderPass(.{
            .label = label,
            .color = &.{.{ .texture = target, .load = .discard, .store = .store, .initial_state = .undefined, .final_state = .shader_read }},
        });
        defer pass.end();
        pass.setViewport(.{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) });
        pass.setScissor(.{ .width = size.width, .height = size.height });
        pass.setPipeline(self.bloom_down_pipeline);
        pass.setBindGroup(0, source);
        const constants: BloomConstants = .{ .parameters = .{ 0, if (karis) 1 else 0, 0, 0 } };
        pass.setInlineConstants(std.mem.asBytes(&constants));
        pass.draw(.{ .vertex_count = 3 });
    }

    /// From the smallest level up: each up level, its down level plus the next smaller's tent.
    fn recordBloomUp(self: *Self, cmd: *rhi.CommandBuffer, chain: *const BloomChain, radius: f32) Error!void {
        var k = chain.up_count;
        while (k > 0) {
            k -= 1;
            const size = chain.levelSize(k);
            const pass = try cmd.beginRenderPass(.{
                .label = "render3d bloom up",
                .color = &.{.{ .texture = chain.ups[k], .load = .discard, .store = .store, .initial_state = .undefined, .final_state = .shader_read }},
            });
            defer pass.end();
            pass.setViewport(.{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) });
            pass.setScissor(.{ .width = size.width, .height = size.height });
            pass.setPipeline(self.bloom_up_pipeline);
            pass.setBindGroup(0, chain.up_inputs[k]);
            const constants: BloomConstants = .{ .parameters = .{ radius, 0, 0, 0 } };
            pass.setInlineConstants(std.mem.asBytes(&constants));
            pass.draw(.{ .vertex_count = 3 });
        }
    }

    fn recordWorld(self: *Self, pass: *rhi.RenderPass) Error!void {
        const frame = self.frame orelse return error.NotRecording;
        // The sky goes after the opaque and masked draws and before the blended ones, so glass
        // in front of it blends over it (`environment.md` §9). It is recorded only when a
        // written environment lights the frame; otherwise the clear colour stays behind.
        const sky = self.view.environment != null and !self.slots[frame.slot].bound_cube.eql(self.environment_fallback);
        if (self.order.items.len == 0 and !sky) return;
        var sky_pending = sky;

        pass.setViewport(.{
            .width = @floatFromInt(self.view.target_size.width),
            .height = @floatFromInt(self.view.target_size.height),
        });
        pass.setScissor(.{
            .width = self.view.target_size.width,
            .height = self.view.target_size.height,
        });
        var bound_pipeline = rhi.RenderPipelineHandle.none;

        for (self.order.items) |draw_index| {
            const item = self.draws.items[draw_index];
            if (sky_pending and item.alpha == .blend) {
                self.recordSky(pass, frame);
                sky_pending = false;
                bound_pipeline = .none;
            }
            const mesh = self.meshes.getConst(item.mesh) orelse continue;
            if (item.submesh >= mesh.submeshes.len) continue;
            const submesh = mesh.submeshes[item.submesh];
            const material = self.materials.getConst(item.material) orelse continue;
            const pipeline = self.pipelineFor(item.pipeline_key) orelse continue;

            if (!pipeline.eql(bound_pipeline)) {
                pass.setPipeline(pipeline);
                const slot = self.slots[frame.slot];
                pass.setBindGroup(0, if (self.shadow_tile_count == 0 and !slot.shadow_group.isNone()) slot.shadow_group else slot.group);
                bound_pipeline = pipeline;
                self.stats.pipeline_binds += 1;
            }
            pass.setBindGroup(2, material.group);

            const constants = drawConstants(item.world);
            pass.setInlineConstants(std.mem.asBytes(&constants));
            self.bindStream(pass, mesh, item, 0);
            if (item.pipeline_key.vertex_layout & 8 != 0) self.bindStream(pass, mesh, item, 1);
            if (item.pipeline_key.vertex_layout & 16 != 0) self.bindStream(pass, mesh, item, 2);
            if (item.pipeline_key.vertex_layout & 2 != 0) pass.setVertexBuffer(3, mesh.vertex_buffers[3], 0);
            if (item.pipeline_key.vertex_layout & 1 != 0) pass.setVertexBuffer(5, mesh.vertex_buffers[5], 0);
            pass.setIndexBuffer(mesh.index_buffer, switch (mesh.index_format) {
                .uint16 => .uint16,
                .uint32 => .uint32,
            }, 0);
            pass.drawIndexed(.{
                .index_count = submesh.index_count,
                .first_index = submesh.first_index,
            });
            self.stats.draws += 1;
            self.stats.triangles += submesh.index_count / 3;
            if (item.alpha == .blend) self.stats.blended += 1;
        }
        if (sky_pending) self.recordSky(pass, frame);
    }

    /// One full-screen triangle; the next draw binds its own pipeline and groups again.
    fn recordSky(self: *Self, pass: *rhi.RenderPass, frame: rhi.FrameContext) void {
        const slot = self.slots[frame.slot];
        // The view-projection of a valid camera is invertible; a frame whose is not draws no sky.
        const inverse = self.view_projection.inverse() orelse return;
        pass.setPipeline(self.sky_pipeline);
        // The group the world pass binds: a shadowless frame's is the caster group, which binds
        // the cube too (M40, Step 5).
        pass.setBindGroup(0, if (self.shadow_tile_count == 0 and !slot.shadow_group.isNone()) slot.shadow_group else slot.group);
        const constants: SkyConstants = .{ .inverse_view_projection = inverse };
        pass.setInlineConstants(std.mem.asBytes(&constants));
        pass.draw(.{ .vertex_count = 3 });
        self.stats.pipeline_binds += 1;
        self.stats.sky_drawn = true;
    }

    fn shadowKey(self: *const Self, item: DrawItem) PipelineKey {
        const mesh = self.meshes.getConst(item.mesh).?;
        // A masked caster's alpha and a translucent caster's filter colour read its texture and
        // vertex colour; an opaque caster reads neither.
        const reads = item.alpha != .@"opaque";
        const color = reads and mesh.stream_mask & (1 << 5) != 0;
        const uv = reads and mesh.stream_mask & (1 << 3) != 0;
        return .{ .model = item.pipeline_key.model, .vertex_layout = @as(u5, @intFromBool(color)) | (@as(u5, @intFromBool(uv)) << 1) | (@as(u5, @intFromBool(color and mesh.formats[5].? == .float32x4)) << 2), .alpha = item.alpha, .cull = item.pipeline_key.cull, .shadow = true };
    }

    fn ensureShadowResources(self: *Self) Error!void {
        if (!self.shadow_target.isNone()) return;
        // Build a complete candidate before replacing any live group. The caster
        // group samples the fallback, avoiding attachment/sampling feedback even
        // on the strict null backend; the world group samples the real map.
        const atlas = shadowAtlasExtent(self.config);
        const target = try self.device.createTexture(.{ .label = "render3d shadow atlas", .size = .{ .width = atlas.width, .height = atlas.height }, .format = .depth32_float, .usage = .{ .depth_stencil = true, .sampled = true } });
        errdefer self.device.destroyTexture(target);
        const groups = try self.gpa.alloc(rhi.BindGroupHandle, self.slots.len);
        defer self.gpa.free(groups);
        var built: usize = 0;
        errdefer for (groups[0..built]) |group| self.device.destroyBindGroup(group);
        for (self.slots, groups) |slot, *group| {
            group.* = try self.device.createBindGroup(.{ .layout = self.frame_layout, .entries = &.{
                .{ .binding = 0, .resource = .{ .uniform_buffer = .{ .buffer = slot.uniform, .size = @sizeOf(lighting.FrameUniform) } } },
                .{ .binding = 1, .resource = .{ .sampled_texture = target } },
                .{ .binding = 2, .resource = .{ .sampler = self.shadow_sampler } },
                .{ .binding = 3, .resource = .{ .sampled_texture = self.translucent_fallback } },
                .{ .binding = 4, .resource = .{ .sampler = self.translucent_sampler } },
                .{ .binding = 5, .resource = .{ .sampled_texture = slot.bound_cube } },
                .{ .binding = 6, .resource = .{ .sampler = self.environment_sampler } },
            } });
            built += 1;
        }
        var vertex: [4]rhi.ShaderModuleHandle = @splat(.none);
        var fragment: [3]rhi.ShaderModuleHandle = @splat(.none);
        errdefer {
            for (vertex) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
            for (fragment) |shader| if (!shader.isNone()) self.device.destroyShaderModule(shader);
        }
        for (shadowVertexStages(), &vertex) |stage, *shader| shader.* = try self.device.createShaderModule(.{ .bytes = stage.bytes });
        // An opaque caster's shadow pipeline is depth-only: its fragment stage shaded nothing
        // (`fragmentMain` was empty), so it has none, and `fragment[0]` stays `.none`. Only a
        // masked caster, whose alpha test discards, keeps one (`light.md` §14).
        fragment[1] = try self.device.createShaderModule(.{ .bytes = shadowFragmentStages()[1].bytes });
        // A translucent caster's fragment stage writes its filter colour and depth (§9).
        fragment[2] = try self.device.createShaderModule(.{ .bytes = shadowFragmentStages()[2].bytes });
        for (self.slots, groups) |*slot, group| {
            slot.shadow_group = slot.group;
            slot.group = group;
        }
        self.shadow_vertex = vertex;
        self.shadow_fragment = fragment;
        self.shadow_target = target;
    }

    /// The transmittance atlas, made the first frame a translucent caster is drawn and kept
    /// (`shadows-local.md` §9): the atlas's size, `rgba16_float`. Each world group is rebuilt
    /// to read it; the caster groups keep the fallbacks, so no pass samples what it draws.
    fn ensureTranslucentResources(self: *Self) Error!void {
        if (!self.translucent_target.isNone()) return;
        const atlas = shadowAtlasExtent(self.config);
        const target = try self.device.createTexture(.{ .label = "render3d transmittance atlas", .size = .{ .width = atlas.width, .height = atlas.height }, .format = .rgba16_float, .usage = .{ .render_target = true, .sampled = true } });
        errdefer self.device.destroyTexture(target);
        const groups = try self.gpa.alloc(rhi.BindGroupHandle, self.slots.len);
        defer self.gpa.free(groups);
        var built: usize = 0;
        errdefer for (groups[0..built]) |group| self.device.destroyBindGroup(group);
        for (self.slots, groups) |slot, *group| {
            group.* = try self.device.createBindGroup(.{ .layout = self.frame_layout, .entries = &.{
                .{ .binding = 0, .resource = .{ .uniform_buffer = .{ .buffer = slot.uniform, .size = @sizeOf(lighting.FrameUniform) } } },
                .{ .binding = 1, .resource = .{ .sampled_texture = self.shadow_target } },
                .{ .binding = 2, .resource = .{ .sampler = self.shadow_sampler } },
                .{ .binding = 3, .resource = .{ .sampled_texture = target } },
                .{ .binding = 4, .resource = .{ .sampler = self.translucent_sampler } },
                .{ .binding = 5, .resource = .{ .sampled_texture = slot.bound_cube } },
                .{ .binding = 6, .resource = .{ .sampler = self.environment_sampler } },
            } });
            built += 1;
        }
        // The replaced groups are retired by the device once no frame in flight reads them.
        for (self.slots, groups) |*slot, group| {
            self.device.destroyBindGroup(slot.group);
            slot.group = group;
        }
        self.translucent_target = target;
    }

    /// This frame's tiles (`shadows-local.md` §4, §5): the directional light's cascades first,
    /// on M39's tiles, then each seen casting spot or point light, nearest first, sized by its
    /// coverage: one tile for a spot to `max_spot_cone`, six faces otherwise.
    fn placeShadowTiles(self: *Self) Error!void {
        const aspect = @as(f32, @floatFromInt(self.view.target_size.width)) / @as(f32, @floatFromInt(self.view.target_size.height));
        for (self.lights[0..self.light_count], 0..) |light, li| {
            if (!light.casts_shadow or light.kind != .directional) continue;
            var cascades = lighting.fitCascades(self.view.camera, aspect, self.view.shadow_distance, light.world, self.config.shadow_size, self.config.shadow_cascades, self.config.shadow_split_lambda);
            // Inspect ALL submissions, not the camera's visible order: off-camera
            // objects above the receiver volume can still cast into it.
            for (self.draws.items) |item| {
                const material = self.materials.getConst(item.material) orelse continue;
                if ((item.alpha != .blend or self.config.shadow_translucent) and self.castsShadow(material)) cascades.includeCaster(item.bounds);
            }
            for (cascades.fits[0..cascades.count], 0..) |fit, c| {
                if (!matrixFinite(fit.matrix()) or !std.math.isFinite(fit.radius) or !std.math.isFinite(fit.max_z - fit.min_z) or !std.math.isFinite(fit.min_z) or !std.math.isFinite(fit.max_z) or !std.math.isFinite(fit.texel) or fit.texel <= 0) return error.InvalidCamera;
                if (!std.math.isFinite(self.config.shadow_normal_offset * fit.texel)) return error.InvalidConfig;
                // The cascades are the allocator's first requests, so on an empty page 0 they
                // are granted M39's tiles: column `c mod 2`, row `c / 2`.
                self.shadow_tiles[c] = self.shadow_atlas.allocate(self.config.shadow_size).?;
                self.shadow_clip[c] = fit.matrix();
                const penumbra = lighting.orthographicPenumbraScale(light.source_radius, fit.max_z - fit.min_z, fit.texel);
                if (!std.math.isFinite(penumbra)) return error.InvalidCamera;
                self.shadow_tile_offset[c] = .{ self.config.shadow_normal_offset * fit.texel, 0, penumbra };
                self.shadow_tile_info[c] = .{ .light = @intCast(li), .kind = .cascade, .index = @intCast(c), .tile = self.shadow_tiles[c] };
            }
            self.shadow_tile_count = cascades.count;
            self.light_tiles[li] = .{ 0, cascades.count };
            self.shadow_fit = cascades;
            self.stats.shadow_cascades = cascades.count;
        }
        if (!self.view.local_shadows) return;
        const view_frustum: frustum_mod.Frustum = .fromViewProjection(self.view_projection);
        const limits: shadow_atlas.Limits = .{ .min = self.config.shadow_local_min, .max = self.config.shadow_local_max };
        var requests: [max_lights]shadow_atlas.Request = undefined;
        var n: usize = 0;
        for (self.lights[0..self.light_count], 0..) |light, li| {
            if (!light.casts_shadow or light.kind == .directional) continue;
            if (shadow_atlas.requestFor(light, @intCast(li), self.view.camera, view_frustum, self.view.target_size.width, self.view.target_size.height, self.config.shadow_local_near, limits)) |request| {
                requests[n] = request;
                n += 1;
            } else self.stats.shadow_lights_unseen += 1;
        }
        shadow_atlas.order(requests[0..n]);
        const placement = shadow_atlas.place(&self.shadow_atlas, requests[0..n], limits, &self.shadow_tiles, &self.shadow_tile_count);
        self.stats.shadow_lights_dropped = placement.dropped;
        self.stats.shadow_local_lights = placement.count;
        for (placement.placed[0..placement.count]) |placed| {
            const light = self.lights[placed.request.light];
            const far = lighting.localFar(light, self.config.shadow_local_far);
            const near = self.config.shadow_local_near;
            const footprint = self.config.shadow_penumbra_max;
            const side: f32 = @floatFromInt(placed.side);
            if (placed.request.faces == 1) {
                const t = placed.first_tile;
                const tangent = lighting.widenedTangent(@tan(light.outer_cone), placed.side, footprint);
                self.shadow_clip[t] = lighting.spotMatrix(light, near, far, placed.side, footprint);
                // The texel at one metre along the axis, so the shader scales it by axial depth (§6).
                self.shadow_tile_offset[t] = .{ self.config.shadow_normal_offset * 2 * tangent / side, 1, lighting.perspectivePenumbraScale(light.source_radius, tangent, placed.side, near, far) };
                self.shadow_tile_info[t] = .{ .light = placed.request.light, .kind = .spot, .index = 0, .tile = self.shadow_tiles[t] };
            } else {
                // A point light, or a spot wider than `max_spot_cone`: six widened faces in
                // face order, each its own tile, the same side and offset (§7).
                const eye = Vec3.init(light.world.cols[3][0], light.world.cols[3][1], light.world.cols[3][2]);
                const tangent = lighting.widenedTangent(1, placed.side, footprint);
                const penumbra = lighting.perspectivePenumbraScale(light.source_radius, tangent, placed.side, near, far);
                for (0..shadow_atlas.face_count) |f| {
                    const t = placed.first_tile + @as(u32, @intCast(f));
                    self.shadow_clip[t] = lighting.faceMatrix(eye, @intCast(f), near, far, placed.side, footprint);
                    self.shadow_tile_offset[t] = .{ self.config.shadow_normal_offset * 2 * tangent / side, 1, penumbra };
                    self.shadow_tile_info[t] = .{ .light = placed.request.light, .kind = .face, .index = @intCast(f), .tile = self.shadow_tiles[t] };
                }
            }
            self.light_tiles[placed.request.light] = .{ placed.first_tile, placed.request.faces };
        }
    }

    /// One pass over the whole atlas, cleared once: each cascade's casters into its own tile,
    /// its light matrix folded into each draw's constants, so no shadow shader reads the frame
    /// uniform (`shadows-cascaded.md` §4).
    fn recordShadow(self: *Self, pass: *rhi.RenderPass) Error!void {
        const frame = self.frame orelse return error.NotRecording;
        const cascades: u32 = if (self.shadow_fit) |fit| fit.count else 0;
        const local_bias: rhi.pipeline.DepthBias = .{ .constant = self.config.shadow_local_bias_constant, .slope = self.config.shadow_local_bias_slope, .clamp = self.config.shadow_local_bias_clamp, .dynamic = true };
        for (self.shadow_tiles[0..self.shadow_tile_count], self.shadow_clip[0..self.shadow_tile_count], 0..) |tile, clip, t| {
            pass.setViewport(.{ .x = @floatFromInt(tile.x), .y = @floatFromInt(tile.y), .width = @floatFromInt(tile.side), .height = @floatFromInt(tile.side) });
            pass.setScissor(.{ .x = tile.x, .y = tile.y, .width = tile.side, .height = tile.side });
            const local = t >= cascades;
            for (self.shadow_order.items) |i| {
                const item = self.draws.items[i];
                if (item.shadow_tiles & (@as(u32, 1) << @intCast(t)) == 0) continue;
                const mesh = self.meshes.getConst(item.mesh) orelse continue;
                const material = self.materials.getConst(item.material) orelse continue;
                const key = self.shadowKey(item);
                pass.setPipeline(self.pipelineFor(key).?);
                // Binding a pipeline restores the cascades' bias; a local tile sets its own
                // after it (`shadows-local.md` §3).
                if (local) pass.setDepthBias(local_bias);
                pass.setBindGroup(0, self.slots[frame.slot].shadow_group);
                pass.setBindGroup(2, material.group);
                const constants: DrawConstants = .{ .world = clip.mul(item.world), .cofactor = std.mem.zeroes([3][4]f32) };
                pass.setInlineConstants(std.mem.asBytes(&constants));
                self.bindStream(pass, mesh, item, 0);
                if (key.vertex_layout & 2 != 0) pass.setVertexBuffer(3, mesh.vertex_buffers[3], 0);
                if (key.vertex_layout & 1 != 0) pass.setVertexBuffer(5, mesh.vertex_buffers[5], 0);
                pass.setIndexBuffer(mesh.index_buffer, if (mesh.index_format == .uint16) .uint16 else .uint32, 0);
                const submesh = mesh.submeshes[item.submesh];
                pass.drawIndexed(.{ .index_count = submesh.index_count, .first_index = submesh.first_index });
                self.stats.shadow_draws += 1;
                if (local) self.stats.shadow_local_draws += 1 else self.stats.shadow_cascade_draws[t] += 1;
            }
        }
    }

    /// Each translucent caster into each tile its frustum meets, multiplying its filter colour
    /// into the light's transmittance (`shadows-local.md` §9). Its pipeline has no bias: the
    /// lookup's translucent bias, per tile, answers "behind the glass or not".
    fn recordTranslucent(self: *Self, pass: *rhi.RenderPass) Error!void {
        const frame = self.frame orelse return error.NotRecording;
        for (self.shadow_tiles[0..self.shadow_tile_count], self.shadow_clip[0..self.shadow_tile_count], 0..) |tile, clip, t| {
            pass.setViewport(.{ .x = @floatFromInt(tile.x), .y = @floatFromInt(tile.y), .width = @floatFromInt(tile.side), .height = @floatFromInt(tile.side) });
            pass.setScissor(.{ .x = tile.x, .y = tile.y, .width = tile.side, .height = tile.side });
            for (self.translucent_order.items) |i| {
                const item = self.draws.items[i];
                if (item.shadow_tiles & (@as(u32, 1) << @intCast(t)) == 0) continue;
                const mesh = self.meshes.getConst(item.mesh) orelse continue;
                const material = self.materials.getConst(item.material) orelse continue;
                const key = self.shadowKey(item);
                pass.setPipeline(self.pipelineFor(key).?);
                pass.setBindGroup(0, self.slots[frame.slot].shadow_group);
                pass.setBindGroup(2, material.group);
                const constants: DrawConstants = .{ .world = clip.mul(item.world), .cofactor = std.mem.zeroes([3][4]f32) };
                pass.setInlineConstants(std.mem.asBytes(&constants));
                self.bindStream(pass, mesh, item, 0);
                if (key.vertex_layout & 2 != 0) pass.setVertexBuffer(3, mesh.vertex_buffers[3], 0);
                if (key.vertex_layout & 1 != 0) pass.setVertexBuffer(5, mesh.vertex_buffers[5], 0);
                pass.setIndexBuffer(mesh.index_buffer, if (mesh.index_format == .uint16) .uint16 else .uint32, 0);
                const submesh = mesh.submeshes[item.submesh];
                pass.drawIndexed(.{ .index_count = submesh.index_count, .first_index = submesh.first_index });
                self.stats.shadow_translucent_draws += 1;
            }
        }
    }

    pub fn frameStats(self: *const Self) Stats {
        return self.last_stats;
    }

    /// The cascades the last prepared frame fitted, cascade 0 nearest, or null when nothing
    /// cast: their splits and texels are what a host reports (`shadows-cascaded.md` §8).
    pub fn shadowCascades(self: *const Self) ?lighting.CascadeFit {
        return self.shadow_fit;
    }

    /// The tiles the last prepared frame granted, cascades first (`shadows-local.md` §11).
    pub fn shadowTiles(self: *const Self) []const ShadowTile {
        return self.shadow_tile_info[0..self.shadow_tile_count];
    }

    fn bindStream(self: *const Self, pass: *rhi.RenderPass, mesh: *const MeshState, item: DrawItem, slot: u32) void {
        if (item.skin_offset) |offset| {
            const count: u64 = self.stats.skinned_vertices;
            const byte_offset: u64 = switch (slot) {
                0 => @as(u64, offset) * 12,
                1 => (count + offset) * 12,
                2 => count * 24 + @as(u64, offset) * 16,
                else => unreachable,
            };
            pass.setVertexBuffer(slot, self.skin_vertex, byte_offset);
        } else pass.setVertexBuffer(slot, mesh.vertex_buffers[slot], 0);
    }

    fn stagingBuffer(self: *Self, label: []const u8, contents: []const u8) Error!rhi.BufferHandle {
        const staging = try self.device.createBuffer(.{
            .label = label,
            .size = contents.len,
            .usage = .{ .copy_src = true },
            .memory = .upload,
        });
        errdefer self.device.destroyBuffer(staging);
        const mapped = try self.device.mapBuffer(staging);
        @memcpy(mapped[0..contents.len], contents);
        self.device.unmapBuffer(staging);
        return staging;
    }

    fn ensurePipeline(self: *Self, key: PipelineKey) Error!rhi.RenderPipelineHandle {
        if (self.pipelineFor(key)) |pipeline| return pipeline;
        const model = self.models.items[key.model];
        var variant: usize = 0;
        var variant_bit: u3 = 0;
        inline for (.{ .{ asset.MeshSemantic.color, @as(u5, 1) }, .{ asset.MeshSemantic.uv0, @as(u5, 2) }, .{ asset.MeshSemantic.tangent, @as(u5, 16) } }) |item| {
            if (model.desc.optional.has(item[0])) {
                if (key.vertex_layout & item[1] != 0) variant |= @as(usize, 1) << variant_bit;
                variant_bit += 1;
            }
        }
        if (key.shadow) variant = @as(usize, key.vertex_layout & 3);
        const fragment_variant: usize = if (key.shadow) switch (key.alpha) {
            .@"opaque" => 0,
            .mask => 1,
            .blend => 2,
        } else @as(usize, @intFromBool(key.alpha == .mask)) + 2 * @as(usize, @intFromBool(key.normal_map));
        // A translucent caster multiplies its filter into the colour atlas and keeps the depth
        // nearest the light in alpha by `max`, tested against the depth atlas and writing none
        // (`shadows-local.md` §9).
        const translucent = key.shadow and key.alpha == .blend;
        var layouts: [5]rhi.pipeline.VertexBufferLayout = undefined;
        var count: usize = 0;
        layouts[count] = .{
            .slot = @intFromEnum(asset.MeshSemantic.position),
            .stride = 12,
            .attributes = &.{.{ .location = 0, .offset = 0, .format = .float32x3 }},
        };
        count += 1;
        if (key.vertex_layout & 8 != 0) {
            layouts[count] = .{ .slot = 1, .stride = 12, .attributes = &.{.{ .location = 1, .offset = 0, .format = .float32x3 }} };
            count += 1;
        }
        if (key.vertex_layout & 16 != 0) {
            layouts[count] = .{ .slot = 2, .stride = 16, .attributes = &.{.{ .location = 2, .offset = 0, .format = .float32x4 }} };
            count += 1;
        }
        if (key.vertex_layout & 2 != 0) {
            layouts[count] = .{
                .slot = @intFromEnum(asset.MeshSemantic.uv0),
                .stride = 8,
                .attributes = &.{.{ .location = 3, .offset = 0, .format = .float32x2 }},
            };
            count += 1;
        }
        if (key.vertex_layout & 1 != 0) {
            const float_color = key.vertex_layout & 4 != 0;
            layouts[count] = .{
                .slot = @intFromEnum(asset.MeshSemantic.color),
                .stride = if (float_color) 16 else 4,
                .attributes = &.{.{ .location = 5, .offset = 0, .format = if (float_color) .float32x4 else .unorm8x4 }},
            };
            count += 1;
        }
        const pipeline = try self.device.createRenderPipeline(.{
            .label = "render3d shading variant",
            .layout = self.pipeline_layout,
            .vertex_shader = if (key.shadow) self.shadow_vertex[variant] else model.vertex[variant],
            .vertex_entry = if (key.shadow) shadowVertexStages()[variant].entry else model.desc.variants.vertex[variant].entry,
            .fragment_shader = if (key.shadow) self.shadow_fragment[fragment_variant] else model.fragment[fragment_variant],
            .fragment_entry = if (key.shadow) shadowFragmentStages()[fragment_variant].entry else model.desc.variants.fragment[fragment_variant].entry,
            .vertex_buffers = layouts[0..count],
            .color_targets = if (translucent) &.{.{
                .format = .rgba16_float,
                .blend = translucent_blend,
            }} else if (key.shadow) &.{} else &.{.{
                .format = .rgba16_float,
                .blend = if (key.alpha == .blend) rhi.pipeline.BlendState.premultiplied_alpha else null,
            }},
            .depth_stencil = .{
                .format = .depth32_float,
                .depth_write_enabled = key.alpha != .blend,
                .depth_compare = .greater_equal,
                .bias = if (key.shadow and !translucent) .{ .constant = self.config.shadow_bias_constant, .slope = self.config.shadow_bias_slope, .clamp = self.config.shadow_bias_clamp, .dynamic = true } else .{},
            },
            .primitive = .{
                .topology = .triangle_list,
                .cull_mode = if (key.cull == .none) .none else .back,
                .front_face = if (key.cull == .back_cw) .clockwise else .counter_clockwise,
            },
            .sample_count = if (key.shadow) 1 else self.config.sample_count,
        });
        errdefer self.device.destroyRenderPipeline(pipeline);
        try self.pipelines.append(self.gpa, .{ .key = key, .pipeline = pipeline });
        return pipeline;
    }

    fn pipelineFor(self: *const Self, key: PipelineKey) ?rhi.RenderPipelineHandle {
        for (self.pipelines.items) |entry| if (entry.key.eql(key)) return entry.pipeline;
        return null;
    }

    fn destroyMeshState(self: *Self, state: *MeshState) void {
        if (state.skin) |bind| bind.deinit(self.gpa);
        for (state.vertex_buffers) |buffer| if (!buffer.isNone()) self.device.destroyBuffer(buffer);
        if (!state.index_buffer.isNone()) self.device.destroyBuffer(state.index_buffer);
        self.gpa.free(state.submeshes);
        self.gpa.free(state.submesh_bounds);
    }

    fn ensureTargets(self: *Self, size: Extent2D) Error!void {
        if (self.target_size.eql(size) and !self.depth_target.isNone()) return;

        const depth = self.device.createTexture(.{
            .label = "render3d depth",
            .size = .{ .width = size.width, .height = size.height },
            .format = .depth32_float,
            .usage = .{ .depth_stencil = true },
            .sample_count = self.config.sample_count,
        }) catch |err| switch (err) {
            error.UnsupportedFormat => return error.DepthFormatUnsupported,
            else => return err,
        };
        errdefer self.device.destroyTexture(depth);

        const color = if (self.config.sample_count == 1)
            rhi.TextureHandle.none
        else
            try self.device.createTexture(.{
                .label = "render3d multisampled colour",
                .size = .{ .width = size.width, .height = size.height },
                .format = .rgba16_float,
                .usage = .{ .render_target = true },
                .sample_count = self.config.sample_count,
            });
        errdefer if (!color.isNone()) self.device.destroyTexture(color);

        const hdr = try self.device.createTexture(.{
            .label = "render3d HDR",
            .size = .{ .width = size.width, .height = size.height },
            .format = .rgba16_float,
            .usage = .{ .render_target = true, .sampled = true },
        });
        errdefer self.device.destroyTexture(hdr);
        const tone_group = try self.device.createBindGroup(.{
            .label = "render3d tone map",
            .layout = self.tone_layout,
            .entries = &.{
                .{ .binding = 0, .resource = .{ .sampled_texture = hdr } },
                .{ .binding = 1, .resource = .{ .sampler = self.tone_sampler } },
            },
        });

        if (!self.color_target.isNone()) self.device.destroyTexture(self.color_target);
        if (!self.depth_target.isNone()) self.device.destroyTexture(self.depth_target);
        if (!self.tone_group.isNone()) self.device.destroyBindGroup(self.tone_group);
        if (!self.hdr_target.isNone()) self.device.destroyTexture(self.hdr_target);
        // The chain read the old target; the next frame that blooms remakes it (`tone.md` §6).
        self.bloom.deinit(self.device);
        // A picture already drawn is in a buffer of its own, and survives the change.
        self.capture.dropSource(self.device);
        self.hdr_target = hdr;
        self.tone_group = tone_group;
        self.color_target = color;
        self.depth_target = depth;
        self.target_size = size;
    }
};

fn matrixFinite(matrix: Mat4) bool {
    for (matrix.cols) |column| for (column) |value| {
        if (!std.math.isFinite(value)) return false;
    };
    return true;
}

fn drawLessThan(draws: []const DrawItem, a: u32, b: u32) bool {
    const left = draws[a];
    const right = draws[b];
    const left_blend = left.alpha == .blend;
    const right_blend = right.alpha == .blend;
    if (left_blend != right_blend) return !left_blend;
    if (left.depth != right.depth) return if (left_blend) left.depth > right.depth else left.depth < right.depth;
    return left.submission < right.submission;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

const TestFixture = struct {
    device: *rhi.Device,
    renderer: Renderer,
    material: MaterialHandle,

    fn init(samples: u32, size: u32) !TestFixture {
        return initConfig(.{ .frames_in_flight = 2, .sample_count = samples }, size);
    }

    fn initConfig(config: Config, size: u32) !TestFixture {
        const device = try rhi.Device.init(testing.allocator, .{
            .surface_size = .{ .width = size, .height = size },
            .frames_in_flight = 2,
        });
        errdefer device.deinit();
        var renderer = try Renderer.init(testing.allocator, device, config);
        errdefer renderer.deinit();
        return .{
            .device = device,
            .material = try renderer.createMaterial(.{}, "test material"),
            .renderer = renderer,
        };
    }

    fn deinit(self: *TestFixture) void {
        self.renderer.deinit();
        self.device.deinit();
    }
};

fn testMesh(renderer: *Renderer, include_color: bool) !MeshHandle {
    const positions = [_]Vec3{
        .init(-1, -1, -2),
        .init(1, -1, -2),
        .init(0, 1, -2),
    };
    const colors = [_][4]u8{
        .{ 255, 0, 0, 255 },
        .{ 0, 255, 0, 255 },
        .{ 0, 0, 255, 255 },
    };
    const indices = [_]u16{ 0, 1, 2 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 3 }};
    var streams = [_]asset.MeshStream{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
        .{ .semantic = .color, .format = .unorm8x4, .bytes = std.mem.sliceAsBytes(&colors) },
    };
    return renderer.createMesh(.{
        .vertex_count = positions.len,
        .streams = streams[0..if (include_color) 2 else 1],
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "render3d test mesh");
}

fn testView(size: u32) FrameView {
    return .{
        .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 100 },
        .target_size = .{ .width = size, .height = size },
        .clear_color = .{ 0.02, 0.03, 0.04, 1 },
    };
}

fn finishTestFrame(fx: *TestFixture) !void {
    const frame = try fx.device.beginFrame();
    var cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.submit();
    try fx.device.endFrame();
}

const strip_palette = [2]Mat4{ .identity, .{ .cols = .{ .{ 0.8, 0.6, 0, 0 }, .{ -0.6, 0.8, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0.5, 0, 0, 1 } } } };

/// Six vertices with a blended middle row. The rigid reference is computed independently
/// from the two-joint weighted transform, not by calling the skinning kernel under test.
fn testStrip(renderer: *Renderer, reference: bool) !MeshHandle {
    var positions = [_][3]f32{ .{ -0.6, -1, -3 }, .{ 0.6, -1, -3 }, .{ -0.6, 0, -3 }, .{ 0.6, 0, -3 }, .{ -0.6, 1, -3 }, .{ 0.6, 1, -3 } };
    var normals = [_][3]f32{.{ 0, 0.6, 0.8 }} ** 6;
    var tangents = [_][4]f32{.{ 1, 0, 0, -1 }} ** 6;
    const joints = [_][4]u8{.{ 0, 1, 0, 0 }} ** 6;
    const weights = [_][4]f32{ .{ 1, 0, 0, 0 }, .{ 1, 0, 0, 0 }, .{ 0.5, 0.5, 0, 0 }, .{ 0.5, 0.5, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 1, 0, 0 } };
    if (reference) for (&positions, &normals, &tangents, weights) |*p, *n, *t, w| {
        const a = 1 - 0.2 * w[1];
        const b = 0.6 * w[1];
        const x = p[0];
        const y = p[1];
        p.* = .{ a * x - b * y + 0.5 * w[1], b * x + a * y, p[2] };
        const direction = Vec3.init(-b * 0.6, a * 0.6, 0.8).normalize();
        n.* = .{ direction.x, direction.y, direction.z };
        const tangent = Vec3.init(a, b, 0).normalize();
        t.* = .{ tangent.x, tangent.y, tangent.z, -1 };
    };
    const indices = [_]u16{ 0, 1, 2, 1, 3, 2, 2, 3, 4, 3, 5, 4 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = indices.len }};
    const boxes = [_]asset.MeshAabb{
        .{ .min = .init(-0.6, -1, -3), .max = .init(0.6, 0, -3) },
        .{ .min = .init(-0.6, 0, -3), .max = .init(0.6, 1, -3) },
    };
    var streams = [_]asset.MeshStream{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
        .{ .semantic = .normal, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&normals) },
        .{ .semantic = .tangent, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&tangents) },
        .{ .semantic = .joints, .format = .uint8x4, .bytes = std.mem.sliceAsBytes(&joints) },
        .{ .semantic = .weights, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&weights) },
    };
    const position_vectors: []const Vec3 = @ptrCast(&positions);
    return renderer.createMesh(.{ .vertex_count = positions.len, .streams = streams[0..if (reference) 3 else 5], .index_format = .uint16, .indices = std.mem.sliceAsBytes(&indices), .submeshes = &submeshes, .bounds = try asset.Mesh.computeBounds(position_vectors), .joint_bounds = if (reference) &.{} else &boxes }, "bent strip");
}

test "M24 camera and shadow survivors share one budgeted skin evaluation in submission order" {
    for ([_]u32{ 0, 6, 12 }) |budget| {
        // M22's one map: the counts below are one shadow draw per survivor.
        var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 1024, .shadow_cascades = 1, .max_skinned_vertices = budget }, 32);
        defer fx.deinit();
        const mesh = try testStrip(&fx.renderer, false);
        try fx.renderer.begin(testView(32));
        try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .world = .identity, .casts_shadow = true });
        // Shadow-only survivor first; camera-only optimization must not lose it.
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, 100)), .skin = &strip_palette });
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity, .skin = &strip_palette });
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(1000, 0, 0)), .skin = &strip_palette });
        try finishTestFrame(&fx);
        const stats = fx.renderer.frameStats();
        try testing.expectEqual(budget / 6, stats.skinned_draws);
        try testing.expectEqual(budget, stats.skinned_vertices);
        try testing.expectEqual(2 - budget / 6, stats.skin_budget_dropped);
        try testing.expectEqual(budget / 6, stats.shadow_draws);
        try testing.expectEqual(@as(u32, @intFromBool(budget == 12)), stats.draws);
        if (budget != 0) {
            const input = fx.renderer.meshes.getConst(mesh).?.skin.?;
            var expected: [6][3]f32 = undefined;
            var expected_n: [6][3]f32 = undefined;
            var expected_t: [6][4]f32 = undefined;
            @import("anim").skin(input.input(), &strip_palette, 0, 6, .{ .positions = &expected, .normals = &expected_n, .tangents = &expected_t });
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&expected), fx.renderer.skin_bytes[0..72]);
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&expected_n), fx.renderer.skin_bytes[@as(usize, budget) * 12 ..][0..72]);
            try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&expected_t), fx.renderer.skin_bytes[@as(usize, budget) * 24 ..][0..96]);
        } else try testing.expect(fx.renderer.skin_buffer == null);
        if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    }
}

test "M24 posed culling keeps a skin moved inside and culls one moved outside" {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 0, .max_skinned_vertices = 12 }, 32);
    defer fx.deinit();
    const mesh = try testStrip(&fx.renderer, false);
    try fx.renderer.begin(testView(32));
    const to_left = [_]Mat4{Mat4.translation(.init(-10, 0, 0))} ** 2;
    const to_right = [_]Mat4{Mat4.translation(.init(10, 0, 0))} ** 2;
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(10, 0, 0)), .skin = &to_left });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity, .skin = &to_right });
    try fx.renderer.plan();
    try testing.expectEqualSlices(u32, &.{0}, fx.renderer.order.items);
    // Same bound centre is used for transparent sorting, not the original bind box.
    try testing.expectApproxEqAbs(@as(f32, 0), fx.renderer.draws.items[0].bounds.center.x, 0.02);
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 6), fx.renderer.frameStats().skinned_vertices);
}

test "M24 posed bounds cover tolerance endpoints under translated reflected placement" {
    const box = asset.MeshAabb{ .min = .init(10000, 0, -3), .max = .init(10000, 0, -3) };
    const world = Mat4.mul(Mat4.translation(.init(-10000, 0, 0)), Mat4.scaling(.init(-1, 2, 1)));
    const bound = skinning.posedBounds(&.{box}, &.{.identity}, world);
    for ([_]f32{ 0.999, 1.001 }) |sum| {
        const p = world.mulPoint(box.min.scale(sum));
        try testing.expect(@abs(p.x - bound.center.x) <= bound.extent.x);
        try testing.expect(@abs(p.z - bound.center.z) <= bound.extent.z);
    }
}

test "M24 transparent skins sort by posed centres and prepared palettes cannot be changed" {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 0, .max_skinned_vertices = 12 }, 32);
    defer fx.deinit();
    const mesh = try testStrip(&fx.renderer, false);
    const material = try fx.renderer.createMaterial(.{ .alpha_mode = .blend, .casts_shadow = false }, "skin blend");
    try fx.renderer.begin(testView(32));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity, .skin = &strip_palette });
    const farther = [_]Mat4{Mat4.translation(.init(0, 0, -3))} ** 2;
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity, .skin = &farther });
    try fx.renderer.plan();
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, fx.renderer.order.items);
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepareSkin(cmd, frame);
    try fx.renderer.prepareSkin(cmd, frame);
    try testing.expectError(error.NotRecording, fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity, .skin = &strip_palette }));
    try testing.expectError(error.NotRecording, fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .world = .identity }));
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.submit();
    try fx.device.endFrame();
    try testing.expectEqual(@as(u32, 2), fx.renderer.frameStats().blended);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

fn skinAllocationProof(gpa: Allocator) !void {
    const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = 8, .height = 8 } });
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{ .sample_count = 1, .shadow_size = 0, .max_skinned_vertices = 6 });
    defer renderer.deinit();
    const material = try renderer.createMaterial(.{}, "skin OOM");
    const mesh = try testStrip(&renderer, false);
    try renderer.begin(testView(8));
    try renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity, .skin = &strip_palette });
    const frame = try device.beginFrame();
    var ended = false;
    defer if (!ended) device.endFrame() catch {}; // Preserve the allocation refusal.
    const cmd = try device.beginCommandBuffer();
    var consumed = false;
    defer if (!consumed) cmd.discard();
    try renderer.prepare(cmd, frame);
    try renderer.recordFrame(cmd, frame, false);
    consumed = true;
    try cmd.submit();
    ended = true;
    try device.endFrame();
}

test "M24 skin residency palette and frame storage clean up every allocation refusal" {
    if (rhi.backend != .null) return;
    try testing.checkAllAllocationFailures(testing.allocator, skinAllocationProof, .{});
}

test "M24 a failed vertex submission cannot be retried as a prepared skin" {
    if (rhi.backend != .null) return;
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 0, .max_skinned_vertices = 6 }, 8);
    defer fx.deinit();
    const mesh = try testStrip(&fx.renderer, false);
    try fx.renderer.begin(testView(8));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity, .skin = &strip_palette });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    // The copy is recorded into the frame's own command buffer (M26 Step 12), so a submission
    // that fails is that frame's, and the skin it carried is not prepared a second time.
    try fx.renderer.prepareSkin(cmd, frame);
    try fx.renderer.prepareSkin(cmd, frame);
    try testing.expectError(error.AlreadyUpdated, fx.renderer.skin_buffer.?.updateIn(cmd, frame, fx.renderer.skin_bytes[0..40]));
    fx.device.faults.submit = error.DeviceLost;
    try testing.expectError(error.DeviceLost, cmd.submit());
    fx.device.faults.submit = null;
    try fx.device.endFrame();
    try fx.renderer.begin(testView(8));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity, .skin = &strip_palette });
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

fn stripReadback(fx: *TestFixture, mesh: MeshHandle, reference: bool, shadow: bool, shifted: bool) ![material_test_bytes]u8 {
    const material = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .double_sided = true }, "strip lit");
    defer fx.renderer.destroyMaterial(material);
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    var view = testView(material_test_size);
    view.ambient = .{ 0.2, 0.3, 0.4 };
    view.shadow_distance = 6;
    try fx.renderer.begin(view);
    const light: Light = .{ .kind = .directional, .intensity = 2, .casts_shadow = shadow, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, 0, -1), .up).?) };
    try fx.renderer.addLight(light);
    if (shadow) {
        const receiver = try litQuad(&fx.renderer, 0);
        defer fx.renderer.destroyMesh(receiver);
        // Keep it alive through command recording below, so retirement is exercised too.
        try fx.renderer.drawMesh(.{ .mesh = receiver, .material = material, .world = Mat4.mul(Mat4.translation(.init(0, 0, -2)), Mat4.scaling(.init(3, 3, 1))) });
        // Cannot destroy a submitted-but-not-yet-recorded handle.
        try stripFrame(fx, mesh, material, reference, shadow, shifted, readback);
    } else try stripFrame(fx, mesh, material, reference, shadow, shifted, readback);
    fx.device.waitIdle();
    var pixels: [material_test_bytes]u8 = undefined;
    const mapped = try fx.device.mapBuffer(readback);
    @memcpy(&pixels, mapped[0..pixels.len]);
    fx.device.unmapBuffer(readback);
    return pixels;
}

fn stripFrame(fx: *TestFixture, mesh: MeshHandle, material: MaterialHandle, reference: bool, shadow: bool, shifted: bool, readback: rhi.BufferHandle) !void {
    var palette = strip_palette;
    if (shifted) for (&palette) |*matrix| {
        matrix.* = Mat4.mul(Mat4.translation(.init(5, 0, 0)), matrix.*);
    };
    const world = if (shadow) Mat4.translation(.init(3, 0, 2)) else Mat4.identity;
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = if (reference and shifted) Mat4.mul(world, Mat4.translation(.init(5, 0, 0))) else world, .skin = if (reference) null else &palette });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "M24 bent strip pixels match the independent CPU reference lit and in shadow at 1x and 4x" {
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.initConfig(.{ .sample_count = samples, .shadow_size = 1024, .max_skinned_vertices = 6 }, material_test_size);
        defer fx.deinit();
        const mesh = try testStrip(&fx.renderer, false);
        const reference = try testStrip(&fx.renderer, true);
        for ([_]bool{ false, true }) |shadow| {
            const expected = try stripReadback(&fx, reference, true, shadow, false);
            const actual = try stripReadback(&fx, mesh, false, shadow, false);
            const moved = try stripReadback(&fx, mesh, false, shadow, true);
            if (rhi.backend != .null) {
                for (0..material_test_size) |y| for (0..material_test_size) |x| {
                    const e = materialTexel(&expected, x, y);
                    const a = materialTexel(&actual, x, y);
                    try expectDisplayTexel(e, a);
                };
                // Positive witnesses: a lit strip covers pixels, and its posed shadow
                // changes receiver pixels. A blank render cannot satisfy this proof.
                try testing.expect(!std.mem.eql(u8, &actual, &moved));
            }
            // More than two frames across both passes reuses the waited ring slots.
            const again = try stripReadback(&fx, mesh, false, shadow, false);
            try testing.expectEqualSlices(u8, &actual, &again);
        }
    }
}

test "M24 distinct skin instances bind their own position normal and tangent prefixes" {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 0, .max_skinned_vertices = 12 }, material_test_size);
    defer fx.deinit();
    const mesh = try testStrip(&fx.renderer, false);
    const reference = try testStrip(&fx.renderer, true);
    const material = try fx.renderer.createMaterial(.{ .shading = lit_id, .double_sided = true }, "skin instances");
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    var images: [2][material_test_bytes]u8 = undefined;
    for ([_]bool{ true, false }, &images) |rigid, *image| {
        var view = testView(material_test_size);
        view.ambient = .{ 0.4, 0.3, 0.2 };
        try fx.renderer.begin(view);
        try fx.renderer.addLight(.{ .kind = .directional, .intensity = 2, .world = .identity });
        for ([_]f32{ -1.1, 1.1 }) |x| {
            var palette = strip_palette;
            for (&palette) |*matrix| matrix.* = Mat4.mul(Mat4.translation(.init(x, 0, 0)), matrix.*);
            try fx.renderer.drawMesh(.{ .mesh = if (rigid) reference else mesh, .material = material, .world = if (rigid) Mat4.translation(.init(x, 0, 0)) else .identity, .skin = if (rigid) null else &palette });
        }
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        try fx.renderer.recordFrame(cmd, frame, false);
        try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
        try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
        try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
        try cmd.submit();
        try fx.device.endFrame();
        fx.device.waitIdle();
        const bytes = try fx.device.mapBuffer(readback);
        @memcpy(image, bytes[0..image.len]);
        fx.device.unmapBuffer(readback);
    }
    if (rhi.backend != .null) for (0..material_test_size) |y| for (0..material_test_size) |x| {
        try expectDisplayTexel(materialTexel(&images[0], x, y), materialTexel(&images[1], x, y));
    };
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "renderer configuration is bounded, and the tone map targets the surface's format" {
    const device = try rhi.Device.init(testing.allocator, .{});
    defer device.deinit();
    try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, device, .{
        .frames_in_flight = 0,
    }));
    try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, device, .{
        .sample_count = 2,
    }));
    var renderer = try Renderer.init(testing.allocator, device, .{});
    defer renderer.deinit();
    try testing.expectEqual(device.capabilities().surface_format, renderer.surface_format);
}

test "M24 skin residency owns bind data and refuses missing wrong unexpected or invalid palettes" {
    var fx = try TestFixture.init(1, 8);
    defer fx.deinit();
    const positions = [_]Vec3{ .init(-1, -1, -2), .init(1, -1, -2), .init(0, 1, -2) };
    const joints = [_][4]u8{.{ 0, 255, 255, 255 }} ** 3;
    const weights = [_][4]f32{.{ 1, 0, 0, 0 }} ** 3;
    const indices = [_]u16{ 0, 1, 2 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 3 }};
    const bounds = try asset.Mesh.computeBounds(&positions);
    const mesh = try fx.renderer.createMesh(.{
        .vertex_count = 3,
        .streams = &.{
            .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
            .{ .semantic = .joints, .format = .uint8x4, .bytes = std.mem.sliceAsBytes(&joints) },
            .{ .semantic = .weights, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&weights) },
        },
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = bounds,
        .joint_bounds = &.{bounds},
    }, "resident skin");
    try fx.renderer.begin(testView(8));
    const base: MeshDraw = .{ .mesh = mesh, .material = fx.material, .world = .identity };
    try testing.expectError(error.MissingSkin, fx.renderer.drawMesh(base));
    var draw = base;
    draw.skin = &.{};
    try testing.expectError(error.InvalidSkinCount, fx.renderer.drawMesh(draw));
    var invalid = Mat4.identity;
    invalid.cols[0][3] = 1;
    draw.skin = &.{invalid};
    try testing.expectError(error.InvalidSkinMatrix, fx.renderer.drawMesh(draw));
    invalid = .identity;
    invalid.cols[0][0] = std.math.nan(f32);
    draw.skin = &.{invalid};
    try testing.expectError(error.InvalidSkinMatrix, fx.renderer.drawMesh(draw));
    const rigid = try testMesh(&fx.renderer, false);
    draw.mesh = rigid;
    draw.skin = &.{.identity};
    try testing.expectError(error.UnexpectedSkin, fx.renderer.drawMesh(draw));
    try testing.expectEqual(@as(usize, 0), fx.renderer.draws.items.len);
    draw.mesh = mesh;
    const submitted = Mat4.translation(.init(0.5, 0, 0));
    var palette = [_]Mat4{submitted};
    draw.skin = &palette;
    try fx.renderer.drawMesh(draw);
    palette[0] = Mat4.translation(.init(100, 0, 0));
    try testing.expectEqual(submitted, fx.renderer.palettes.items[0]);
    const bind = fx.renderer.meshes.getConst(mesh).?.skin.?;
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&positions), std.mem.sliceAsBytes(bind.positions));
    try testing.expect(@intFromPtr(bind.positions.ptr) != @intFromPtr(&positions));
    for (fx.renderer.meshes.getConst(mesh).?.vertex_buffers) |buffer| try testing.expect(buffer.isNone());
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().skinned_vertices);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "resident mesh records a depth pass and reports the completed work" {
    var fx = try TestFixture.init(1, 64);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, true);

    try fx.renderer.begin(testView(64));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
    try finishTestFrame(&fx);

    // The first frame also carries every upload before it: the renderer's three 1×1
    // defaults and the mesh's position, colour and index bytes (`runtime-geometry.md` §4.3).
    try testing.expectEqual(Stats{ .draws = 1, .triangles = 1, .pipeline_binds = 1, .uploaded_bytes = 3 * 4 + 36 + 12 + 6 }, fx.renderer.frameStats());
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "planning is front-to-back with submission order as the exact tie break" {
    var fx = try TestFixture.init(1, 64);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, true);

    try fx.renderer.begin(testView(64));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -8)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -1)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -1)) });
    try fx.renderer.plan();

    try testing.expectEqualSlices(u32, &.{ 1, 2, 0 }, fx.renderer.order.items);
}

test "shading models are data registrations and duplicate or malformed entries are refused" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    try testing.expectEqual(@as(usize, 3), fx.renderer.models.items.len); // unlit, lit and particle
    try testing.expectError(error.DuplicateShadingModel, fx.renderer.registerShadingModel(unlitModel()));

    var malformed = unlitModel();
    malformed.id = core.ContentId.fromString("test:shading.malformed");
    malformed.requires = .{};
    try testing.expectError(error.InvalidShadingModel, fx.renderer.registerShadingModel(malformed));
    try testing.expectEqual(@as(usize, 3), fx.renderer.models.items.len);
}

test "material creation validates its model values texture and colour space" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    try testing.expectError(error.UnknownShadingModel, fx.renderer.createMaterial(.{
        .shading = core.ContentId.fromString("test:shading.absent"),
    }, "unknown"));
    try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(.{
        .base_color = .{ 1, 1, 1, 1.1 },
    }, "bad colour"));
    try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(.{
        .alpha_cutoff = std.math.nan(f32),
    }, "bad cutoff"));
    try testing.expectError(error.InvalidTexture, fx.renderer.createMaterial(.{
        .base_color_texture = TextureHandle.fromBits(0x0000_0001_ffff_ffff),
    }, "stale texture"));

    var pixels = [_]u8{ 255, 255, 255, 255 };
    const linear = try fx.renderer.createTexture(.{ .width = 1, .height = 1, .pixels = &pixels }, .{ .color_space = .linear });
    defer fx.renderer.destroyTexture(linear);
    try testing.expectError(error.WrongColorSpace, fx.renderer.createMaterial(.{ .base_color_texture = linear }, "linear texture"));
}

test "planning places transparent draws last and back to front, and reflection changes only cull winding" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, true);
    const mask = try fx.renderer.createMaterial(.{ .alpha_mode = .mask }, "mask");
    const blend = try fx.renderer.createMaterial(.{ .alpha_mode = .blend }, "blend");
    const double_sided = try fx.renderer.createMaterial(.{ .double_sided = true }, "double sided");
    defer fx.renderer.destroyMaterial(mask);
    defer fx.renderer.destroyMaterial(blend);
    defer fx.renderer.destroyMaterial(double_sided);

    try fx.renderer.begin(testView(32));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = blend, .world = Mat4.translation(.init(0, 0, -2)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -4)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = mask, .world = Mat4.translation(.init(0, 0, -1)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = blend, .world = Mat4.translation(.init(0, 0, -8)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.scaling(.init(-1, 1, 1)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = double_sided, .world = Mat4.translation(.init(0, 0, -3)) });
    try fx.renderer.plan();
    try testing.expectEqualSlices(u32, &.{ 4, 2, 5, 1, 3, 0 }, fx.renderer.order.items);
    try testing.expectEqual(Cull.back_cw, fx.renderer.draws.items[4].pipeline_key.cull);
    try testing.expectEqual(Cull.back_ccw, fx.renderer.draws.items[1].pipeline_key.cull);
    try testing.expectEqual(Cull.none, fx.renderer.draws.items[5].pipeline_key.cull);

    try finishTestFrame(&fx);
    try testing.expectEqual(@as(usize, 5), fx.renderer.pipelines.items.len);
    var saw_mask = false;
    var saw_blend = false;
    var saw_clockwise = false;
    var saw_double_sided = false;
    for (fx.renderer.pipelines.items) |entry| {
        saw_mask = saw_mask or entry.key.alpha == .mask;
        saw_blend = saw_blend or entry.key.alpha == .blend;
        saw_clockwise = saw_clockwise or entry.key.cull == .back_cw;
        saw_double_sided = saw_double_sided or entry.key.cull == .none;
    }
    try testing.expect(saw_mask and saw_blend and saw_clockwise and saw_double_sided);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "draw submission refuses stale handles materials submeshes and transforms" {
    var fx = try TestFixture.init(1, 64);
    defer fx.deinit();
    const colored = try testMesh(&fx.renderer, true);
    const no_color = try testMesh(&fx.renderer, false);

    try testing.expectError(error.NotRecording, fx.renderer.drawMesh(.{ .mesh = colored, .material = fx.material, .world = .identity }));
    try fx.renderer.begin(testView(64));
    try testing.expectError(error.InvalidMesh, fx.renderer.drawMesh(.{ .mesh = .none, .material = fx.material, .world = .identity }));
    try testing.expectError(error.InvalidMaterial, fx.renderer.drawMesh(.{ .mesh = colored, .material = .none, .world = .identity }));
    try testing.expectError(error.InvalidSubmesh, fx.renderer.drawMesh(.{ .mesh = colored, .material = fx.material, .submesh = 1, .world = .identity }));
    var bad = Mat4.identity;
    bad.cols[2][1] = std.math.nan(f32);
    try testing.expectError(error.InvalidTransform, fx.renderer.drawMesh(.{ .mesh = colored, .material = fx.material, .world = bad }));
    try fx.renderer.drawMesh(.{ .mesh = no_color, .material = fx.material, .world = .identity });

    var uv_model = unlitModel();
    uv_model.id = core.ContentId.fromString("test:shading.requires_uv");
    uv_model.requires = StreamSet.of(&.{ .position, .uv0 });
    uv_model.optional = StreamSet.of(&.{.color});
    uv_model.variants.vertex = uv_model.variants.vertex[0..2];
    try fx.renderer.registerShadingModel(uv_model);
    const uv_material = try fx.renderer.createMaterial(.{ .shading = uv_model.id }, "requires uv");
    defer fx.renderer.destroyMaterial(uv_material);
    try testing.expectError(error.MissingStream, fx.renderer.drawMesh(.{
        .mesh = no_color,
        .material = uv_material,
        .world = .identity,
    }));

    fx.renderer.destroyMesh(colored);
    try testing.expectError(error.InvalidMesh, fx.renderer.drawMesh(.{ .mesh = colored, .material = fx.material, .world = .identity }));
    try testing.expectEqual(@as(usize, 1), fx.renderer.draws.items.len);
}

test "begin refuses malformed cameras targets and clear colours" {
    var fx = try TestFixture.init(1, 64);
    defer fx.deinit();

    var view = testView(64);
    view.camera.near = 0;
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    view = testView(64);
    view.target_size.width = 0;
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    view = testView(64);
    view.clear_color[0] = std.math.inf(f32);
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -200, 200 }) |ev| {
        view = testView(64);
        view.exposure_ev100 = ev;
        try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    }
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -1 }) |bad| {
        view = testView(64);
        view.ambient[1] = bad;
        try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
        view = testView(64);
        view.shadow_distance = bad;
        try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    }
    view = testView(64);
    view.shadow_distance = 0;
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    view = testView(64);
    view.clear_color[0] = -1;
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    view.clear_color[0] = 65505;
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    view = testView(64);
    view.clear_color[3] = 2;
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
}

test "light refusals leave the submitted frame unchanged" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const good: Light = .{ .kind = .directional, .intensity = 400, .world = .identity };
    try testing.expectError(error.NotRecording, fx.renderer.addLight(good));
    try fx.renderer.begin(testView(32));
    try fx.renderer.addLight(good);
    const saved = fx.renderer.lights[0];
    const saved_stats = fx.renderer.stats;
    var cases = [_]Light{good} ** 17;
    cases[0].color[0] = -1;
    cases[1].color[1] = 2;
    cases[2].color[2] = std.math.nan(f32);
    cases[3].intensity = -1;
    cases[4].intensity = std.math.inf(f32);
    cases[5].range = -1;
    cases[6].range = std.math.nan(f32);
    cases[7].inner_cone = -1;
    cases[8].inner_cone = cases[8].outer_cone;
    cases[9].inner_cone = std.math.nan(f32);
    cases[10].outer_cone = std.math.pi;
    cases[11].outer_cone = std.math.inf(f32);
    cases[12].world.cols[2] = .{ 0, 0, 0, 0 };
    cases[13].world.cols[3][0] = std.math.inf(f32);
    cases[14].world.cols[0][1] = std.math.nan(f32);
    cases[15].outer_cone = 0;
    cases[16].inner_cone = cases[16].outer_cone + 0.1;
    for (cases) |bad| {
        try testing.expectError(error.InvalidLight, fx.renderer.addLight(bad));
        try testing.expectEqual(@as(u32, 1), fx.renderer.light_count);
        try testing.expectEqualDeep(saved, fx.renderer.lights[0]);
        try testing.expectEqual(saved_stats, fx.renderer.stats);
        try testing.expect(!fx.renderer.has_shadow_caster);
        try testing.expectEqual(@as(usize, 0), fx.renderer.draws.items.len);
        try testing.expect(fx.renderer.planned_draws == null);
    }
    var shadow = good;
    shadow.casts_shadow = true;
    // Casting point lights and spots of any width are accepted, and set no directional
    // caster; a second casting directional light is still refused.
    shadow.kind = .point;
    try fx.renderer.addLight(shadow);
    shadow.kind = .spot;
    shadow.outer_cone = 1.2;
    try fx.renderer.addLight(shadow);
    shadow.outer_cone = good.outer_cone;
    try testing.expect(!fx.renderer.has_shadow_caster);
    try testing.expectEqual(@as(u32, 3), fx.renderer.light_count);
    shadow.kind = .directional;
    try fx.renderer.addLight(shadow);
    try testing.expectError(error.InvalidShadowCaster, fx.renderer.addLight(shadow));
    try testing.expectEqual(@as(u32, 4), fx.renderer.light_count);
    for (4..max_lights) |i| {
        var light = good;
        light.intensity = @floatFromInt(i);
        try fx.renderer.addLight(light);
    }
    try testing.expectError(error.TooManyLights, fx.renderer.addLight(good));
    try testing.expectEqual(@as(u32, max_lights), fx.renderer.light_count);
    for (4..max_lights) |i| try testing.expectEqual(@as(f32, @floatFromInt(i)), fx.renderer.lights[i].intensity);
    try fx.renderer.plan();
    try testing.expectError(error.NotRecording, fx.renderer.addLight(good));
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, max_lights), fx.renderer.frameStats().lights);
    try testing.expectError(error.NotRecording, fx.renderer.addLight(good));
    try fx.renderer.begin(testView(32));
    try testing.expectEqual(@as(u32, 0), fx.renderer.light_count);
    try testing.expect(!fx.renderer.has_shadow_caster);
}

test "light direction packing survives finite extreme scales" {
    for ([_]f32{ 1e30, 1e-30 }) |scale| {
        const light: Light = .{ .kind = .directional, .intensity = 1, .world = Mat4.scaling(.init(scale, scale, scale)) };
        try testing.expect(lighting.valid(light));
        try testing.expectEqual(Vec3.forward, lighting.direction(light.world));
    }
}

test "the shadow atlas is a row of pages, and the cascades land on M39's tiles, by texel" {
    for (1..5) |cascades| for (1..5) |pages| {
        const config: Config = .{ .shadow_size = 1024, .shadow_cascades = @intCast(cascades), .shadow_atlas_pages = @intCast(pages) };
        const extent = shadowAtlasExtent(config);
        try testing.expectEqual(Extent2D{ .width = 2048 * @as(u32, @intCast(pages)), .height = 2048 }, extent);
        try testing.expectEqual(@as(u64, extent.width), shadowAtlasSide(config));
        var atlas = shadow_atlas.Atlas.init(shadowPageSide(config), config.shadow_atlas_pages);
        for (0..cascades) |c| {
            const tile = atlas.allocate(config.shadow_size).?;
            // M39's table: column c mod 2, row c / 2, in texels.
            try testing.expectEqual(shadow_atlas.Tile{ .x = @as(u32, @intCast(c % 2)) * 1024, .y = @as(u32, @intCast(c / 2)) * 1024, .side = 1024 }, tile);
            const w: f32 = @floatFromInt(extent.width);
            try testing.expectEqual([4]f32{ @as(f32, @floatFromInt(tile.x)) / w, @as(f32, @floatFromInt(tile.y)) / 2048, @as(f32, @floatFromInt(tile.x + 1024)) / w, @as(f32, @floatFromInt(tile.y + 1024)) / 2048 }, shadowTileRect(config, tile));
        }
    };
}

test "a shadowed frame uploads every cascade's tile, folded matrix, offset, split and the tint switch" {
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024, .shadow_cascades = 4 }, 32);
    defer fx.deinit();
    const mesh = try litQuad(&fx.renderer, 0);
    var view = testView(32);
    view.shadow_distance = 6;
    view.shadow_tint = true;
    try fx.renderer.begin(view);
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, -2, -1), .up).?) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
    var uniform: lighting.FrameUniform = undefined;
    @memcpy(std.mem.asBytes(&uniform), mapped[0..@sizeOf(lighting.FrameUniform)]);
    fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
    cmd.discard();
    try fx.device.endFrame();
    const cascades = fx.renderer.shadow_fit.?;
    try testing.expectEqual(@as(u32, 4), uniform.counts[1]);
    try testing.expectEqual(@as(u32, 1), uniform.counts[2]);
    try testing.expectEqual([4]f32{ 0, 0, -1, 0.1 }, uniform.camera_forward);
    // The reciprocal atlas, then the clamp's two-texel inset.
    try testing.expectEqual([4]f32{ 1.0 / 4096.0, 1.0 / 2048.0, 2.0 / 4096.0, 2.0 / 2048.0 }, uniform.shadow_parameters);
    for (0..4) |c| {
        const rect = shadowTileRect(fx.renderer.config, fx.renderer.shadow_tiles[c]);
        try testing.expectEqual(rect, uniform.shadow_tiles[c]);
        try testing.expectEqual(cascades.splits[c + 1], uniform.shadow_splits[c]);
        try testing.expectEqual([4]f32{ 1.5 * cascades.fits[c].texel, 0, 0, lighting.translucent_bias }, uniform.shadow_tile_parameters[c]);
        try testing.expectEqual(lighting.tileMatrix(cascades.fits[c].matrix(), rect), uniform.shadow_matrices[c]);
        if (c > 0) {
            try testing.expect(uniform.shadow_splits[c] > uniform.shadow_splits[c - 1]);
            try testing.expect(uniform.shadow_tile_parameters[c][0] > uniform.shadow_tile_parameters[c - 1][0]);
        }
    }
    // The directional light's tiles are 0 to 3: first plus one, then the count.
    try testing.expectEqual(@as(f32, 1), uniform.lights[0].cone_shadow[2]);
    try testing.expectEqual(@as(f32, 4), uniform.lights[0].cone_shadow[3]);
    try testing.expectEqual(@as(f32, 6), uniform.shadow_splits[3]);
    try testing.expectEqual([4]f32{ 0.25, 0.5, 0.5, 1 }, uniform.shadow_tiles[3]);
    if (rhi.backend == .null) {
        const atlas = fx.device.textures.getConst(fx.renderer.shadow_target).?.desc.size;
        try testing.expectEqual(@as(u32, 4096), atlas.width);
        try testing.expectEqual(@as(u32, 2048), atlas.height);
    }
}

test "each cascade draws only the casters its own light box holds, and the counts add up" {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 1024, .shadow_cascades = 4 }, 32);
    defer fx.deinit();
    const mesh = try litQuad(&fx.renderer, 0);
    const blend = try fx.renderer.createMaterial(.{ .alpha_mode = .blend }, "translucent caster");
    const disabled = try fx.renderer.createMaterial(.{ .casts_shadow = false }, "disabled caster");
    var view = testView(32);
    view.camera.vertical_fov = std.math.pi / 3.2;
    view.shadow_distance = 80;
    try fx.renderer.begin(view);
    // Straight down: each cascade's box is a column over its own slice.
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0, -1, 0), .init(0, 0, -1)).?) });
    // Near the camera; across the 5.4 m split; far out; one translucent, which only the
    // second pass draws; and one that never casts.
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, -1, 0)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, -1, -3.4)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, -1, -70)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = blend, .world = .identity });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = disabled, .world = .identity });
    try fx.renderer.plan();
    const items = fx.renderer.draws.items;
    const cascades = fx.renderer.shadow_fit.?;
    try testing.expect(cascades.splits[1] > 5 and cascades.splits[1] < 6);
    try testing.expect(items[0].shadow_tiles & 1 != 0 and items[0].shadow_tiles & 8 == 0);
    try testing.expect(items[1].shadow_tiles & 3 == 3);
    try testing.expect(items[2].shadow_tiles & 8 != 0 and items[2].shadow_tiles & 1 == 0);
    try testing.expect(items[3].shadow_tiles != 0);
    try testing.expectEqual(@as(u32, 0), items[4].shadow_tiles);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, fx.renderer.shadow_order.items);
    try testing.expectEqualSlices(u32, &.{3}, fx.renderer.translucent_order.items);
    try finishTestFrame(&fx);
    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 4), stats.shadow_cascades);
    var drawn: u32 = 0;
    var masks: [4]u32 = @splat(0);
    for (items[0..3]) |item| for (0..4) |c| {
        if (item.shadow_tiles & (@as(u32, 1) << @intCast(c)) != 0) masks[c] += 1;
    };
    for (stats.shadow_cascade_draws, masks) |count, expected| {
        try testing.expectEqual(expected, count);
        drawn += count;
    }
    try testing.expectEqual(drawn, stats.shadow_draws);
    // Every cascade culls what it does not draw, once each, the translucent caster included.
    try testing.expectEqual(@popCount(items[3].shadow_tiles), stats.shadow_translucent_draws);
    try testing.expectEqual(4 * 4 - drawn - stats.shadow_translucent_draws, stats.shadow_culled);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "frame preparation uploads the pinned lighting uniform" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var view = testView(32);
    view.ambient = .{ 3, 4, 5 };
    view.exposure_ev100 = 15;
    try fx.renderer.begin(view);
    try fx.renderer.addLight(.{ .kind = .point, .intensity = 70, .world = Mat4.translation(.init(1, 2, 3)) });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
    const expected = lighting.packFrame(fx.renderer.view_projection, view.camera.position, 15, view.ambient, fx.renderer.lights[0..1]);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&expected), mapped[0..@sizeOf(lighting.FrameUniform)]);
    fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
    var wrong = frame;
    wrong.slot += 1;
    try testing.expectError(error.InvalidFrameSlot, fx.renderer.recordFrame(cmd, wrong, true));
    wrong = frame;
    wrong.index += 1;
    try testing.expectError(error.InvalidFrameSlot, fx.renderer.recordFrame(cmd, wrong, true));
    wrong = frame;
    wrong.surface_texture = .none;
    try testing.expectError(error.InvalidFrameSlot, fx.renderer.recordFrame(cmd, wrong, true));
    try fx.renderer.recordFrame(cmd, frame, true);
    // Loading the surface and sampling HDR proves the two final states on null.
    const overlay = try cmd.beginRenderPass(.{ .color = &.{.{ .texture = frame.surface_texture, .load = .load, .initial_state = .render_target, .final_state = .present }} });
    overlay.end();
    try cmd.submit();
    try fx.device.endFrame();
}

test "targets follow sample count and rebuild on resize" {
    var single = try TestFixture.init(1, 64);
    defer single.deinit();
    try single.renderer.begin(testView(64));
    const single_frame = try single.device.beginFrame();
    var single_cmd = try single.device.beginCommandBuffer();
    try single.renderer.prepare(single_cmd, single_frame);
    try testing.expect(single.renderer.color_target.isNone());
    try testing.expect(!single.renderer.hdr_target.isNone());
    try testing.expect(!single.renderer.depth_target.isNone());
    single_cmd.discard();
    try single.device.endFrame();

    var multi = try TestFixture.init(4, 64);
    defer multi.deinit();
    try multi.renderer.begin(testView(64));
    const first_frame = try multi.device.beginFrame();
    var first_cmd = try multi.device.beginCommandBuffer();
    try multi.renderer.prepare(first_cmd, first_frame);
    const old_color = multi.renderer.color_target;
    const old_depth = multi.renderer.depth_target;
    const old_hdr = multi.renderer.hdr_target;
    const old_group = multi.renderer.tone_group;
    try testing.expect(!old_color.isNone());
    try testing.expect(!old_depth.isNone());
    first_cmd.discard();
    try multi.device.endFrame();

    try multi.renderer.begin(testView(32));
    const second_frame = try multi.device.beginFrame();
    var second_cmd = try multi.device.beginCommandBuffer();
    try multi.renderer.prepare(second_cmd, second_frame);
    try testing.expect(!multi.renderer.color_target.eql(old_color));
    try testing.expect(!multi.renderer.depth_target.eql(old_depth));
    try testing.expect(!multi.renderer.hdr_target.eql(old_hdr));
    try testing.expect(!multi.renderer.tone_group.eql(old_group));
    second_cmd.discard();
    try multi.device.endFrame();
}

test "a mesh that fails after upload releases everything exactly once" {
    var fx = try TestFixture.init(1, 64);
    defer fx.deinit();
    // The submesh copy succeeds and the handle pool's first growth fails, after the upload
    // has been submitted. The testing allocator reports a leak or a double free.
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    fx.renderer.gpa = failing.allocator();
    defer fx.renderer.gpa = testing.allocator;
    try testing.expectError(error.OutOfMemory, testMesh(&fx.renderer, true));
    try testing.expectEqual(@as(usize, 0), fx.renderer.meshes.count());
}

test "destroying a resident mesh invalidates its handle immediately" {
    var fx = try TestFixture.init(1, 64);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, true);
    fx.renderer.destroyMesh(mesh);
    fx.renderer.destroyMesh(mesh);
    try fx.renderer.begin(testView(64));
    try testing.expectError(error.InvalidMesh, fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity }));
}

const material_test_size = 32;
const material_test_bytes = material_test_size * material_test_size * 4;

/// Four vertices on a plane, optional semantic subsets in the registry's bit order.
fn litQuad(renderer: *Renderer, optional: u3) !MeshHandle {
    return litQuadAlpha(renderer, optional, 1);
}

fn litQuadAlpha(renderer: *Renderer, optional: u3, alpha: f32) !MeshHandle {
    const positions = [_]Vec3{ .init(-1, -1, -2), .init(1, -1, -2), .init(1, 1, -2), .init(-1, 1, -2) };
    const normals = [_]Vec3{.init(0, 0, 1)} ** 4;
    const tangents = [_][4]f32{.{ 1, 0, 0, 1 }} ** 4;
    const uvs = [_][2]f32{.{ 0.5, 0.5 }} ** 4;
    const colors = [_][4]f32{.{ 1, 1, 1, alpha }} ** 4;
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    var streams: [5]asset.MeshStream = undefined;
    streams[0] = .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) };
    streams[1] = .{ .semantic = .normal, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&normals) };
    var count: usize = 2;
    if (optional & 1 != 0) {
        streams[count] = .{ .semantic = .color, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&colors) };
        count += 1;
    }
    if (optional & 2 != 0) {
        streams[count] = .{ .semantic = .uv0, .format = .float32x2, .bytes = std.mem.sliceAsBytes(&uvs) };
        count += 1;
    }
    if (optional & 4 != 0) {
        streams[count] = .{ .semantic = .tangent, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&tangents) };
        count += 1;
    }
    return renderer.createMesh(.{
        .vertex_count = 4,
        .streams = streams[0..count],
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &.{.{ .first_index = 0, .index_count = 6 }},
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "lit reference plane");
}

test "lit registration bounds variant slices before creating shaders" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var model = litModel();
    model.id = core.ContentId.fromString("test:shading.variant_guard");
    model.variants.vertex = model.variants.vertex[0..7];
    try testing.expectError(error.InvalidShadingModel, fx.renderer.registerShadingModel(model));
    model = litModel();
    model.id = core.ContentId.fromString("test:shading.variant_guard");
    model.variants.fragment = model.variants.fragment[0..3];
    try testing.expectError(error.InvalidShadingModel, fx.renderer.registerShadingModel(model));
    model = litModel();
    model.id = core.ContentId.fromString("test:shading.variant_guard");
    model.requires = StreamSet.of(&.{.position});
    try testing.expectError(error.InvalidShadingModel, fx.renderer.registerShadingModel(model));
    try testing.expectEqual(@as(usize, 3), fx.renderer.models.items.len);
    try testing.expectEqual(@as(usize, 64), @sizeOf(MaterialUniform));
    try testing.expectEqual(@as(usize, 32), @offsetOf(MaterialUniform, "surface"));
    try testing.expectEqual(@as(usize, 48), @offsetOf(MaterialUniform, "emissive_strength"));
}

test "lit values and all texture colour spaces are checked while unlit ignores unread fields" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    inline for (.{ "metallic", "roughness", "occlusion_strength", "emissive_strength", "normal_scale" }) |field| {
        var desc: MaterialDesc = .{ .shading = lit_id };
        @field(desc, field) = std.math.nan(f32);
        try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(desc, "not finite"));
    }
    inline for (.{ "metallic", "roughness", "occlusion_strength" }) |field| {
        for ([_]f32{ -0.1, 1.1 }) |value| {
            var desc: MaterialDesc = .{ .shading = lit_id };
            @field(desc, field) = value;
            try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(desc, "not unit"));
        }
    }
    try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(.{ .shading = lit_id, .emissive_strength = -1 }, "negative emission"));
    try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(.{ .shading = lit_id, .emissive = .{ 0, 1.01, 0 } }, "emission factor"));
    inline for (.{ "base_color_texture", "metallic_roughness_texture", "normal_texture", "occlusion_texture", "emissive_texture" }, 0..) |field, i| {
        var desc: MaterialDesc = .{ .shading = lit_id };
        @field(desc, field) = if (i == 0 or i == 4) fx.renderer.linear_white else fx.renderer.white_texture;
        try testing.expectError(error.WrongColorSpace, fx.renderer.createMaterial(desc, "wrong colour space"));
        @field(desc, field) = TextureHandle.fromBits(0x0000_0001_ffff_ffff);
        try testing.expectError(error.InvalidTexture, fx.renderer.createMaterial(desc, "stale slot"));
    }
    const ignored = try fx.renderer.createMaterial(.{ .metallic = std.math.nan(f32), .normal_texture = TextureHandle.fromBits(0x0000_0001_ffff_ffff) }, "unread");
    defer fx.renderer.destroyMaterial(ignored);
    const valid = try fx.renderer.createMaterial(.{ .shading = lit_id, .roughness = 0, .normal_scale = -1, .emissive_strength = 100000 }, "finite extended ranges");
    defer fx.renderer.destroyMaterial(valid);
}

test "lit draws require normals and mapped draws require tangents; every variant records" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const no_normal = try testMesh(&fx.renderer, false);
    const material = try fx.renderer.createMaterial(.{ .shading = lit_id }, "lit");
    const mapped = try fx.renderer.createMaterial(.{ .shading = lit_id, .normal_texture = fx.renderer.flat_normal }, "mapped");
    defer fx.renderer.destroyMaterial(material);
    defer fx.renderer.destroyMaterial(mapped);
    try fx.renderer.begin(testView(32));
    try testing.expectError(error.MissingStream, fx.renderer.drawMesh(.{ .mesh = no_normal, .material = material, .world = .identity }));
    for (0..8) |i| {
        const mesh = try litQuad(&fx.renderer, @intCast(i));
        if (i & 4 == 0) try testing.expectError(error.MissingStream, fx.renderer.drawMesh(.{ .mesh = mesh, .material = mapped, .world = .identity }));
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
        if (i & 4 != 0) try fx.renderer.drawMesh(.{ .mesh = mesh, .material = mapped, .world = .identity });
    }
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(usize, 12), fx.renderer.pipelines.items.len);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

fn materialQuad(renderer: *Renderer) !MeshHandle {
    const positions = [_]Vec3{
        .init(-0.8, -0.8, -2), .init(0.8, -0.8, -2),
        .init(0.8, 0.8, -2),   .init(-0.8, 0.8, -2),
    };
    const uvs = [_][2]f32{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } };
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 6 }};
    const streams = [_]asset.MeshStream{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
        .{ .semantic = .uv0, .format = .float32x2, .bytes = std.mem.sliceAsBytes(&uvs) },
    };
    return renderer.createMesh(.{
        .vertex_count = positions.len,
        .streams = &streams,
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "material readback quad");
}

test "shadow configuration accepts only bounded map sizes and finite biases" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    for ([_]u32{ 1, 512, 2049, 8192 }) |size| {
        try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, fx.device, .{ .shadow_size = size }));
    }
    inline for (.{ "shadow_bias_constant", "shadow_bias_slope", "shadow_bias_clamp", "shadow_normal_offset" }) |field| {
        var config: Config = .{};
        @field(config, field) = std.math.nan(f32);
        try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, fx.device, config));
    }
    for ([_]u32{ 0, 1024, 2048, 4096 }) |size| {
        var renderer = try Renderer.init(testing.allocator, fx.device, .{ .shadow_size = size });
        renderer.deinit();
    }
}

test "cascade configuration accepts 1 to 4 cascades, a weight in [0, 1], a band in [0, 0.5] and an atlas the device holds" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const Case = struct { field: []const u8, value: f32 };
    for ([_]u32{ 0, 5, 64 }) |count| {
        try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, fx.device, .{ .shadow_cascades = count }));
    }
    for ([_]Case{
        .{ .field = "lambda", .value = -0.01 },             .{ .field = "lambda", .value = 1.01 },
        .{ .field = "lambda", .value = std.math.nan(f32) }, .{ .field = "lambda", .value = std.math.inf(f32) },
        .{ .field = "blend", .value = -0.01 },              .{ .field = "blend", .value = 0.51 },
        .{ .field = "blend", .value = std.math.nan(f32) },  .{ .field = "blend", .value = std.math.inf(f32) },
    }) |case| {
        var config: Config = .{};
        if (std.mem.eql(u8, case.field, "lambda")) config.shadow_split_lambda = case.value else config.shadow_cascade_blend = case.value;
        try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, fx.device, config));
    }
    for ([_]u32{ 1, 2, 3, 4 }) |count| for ([_]f32{ 0, 1 }) |lambda| for ([_]f32{ 0, 0.5 }) |blend| {
        var renderer = try Renderer.init(testing.allocator, fx.device, .{ .shadow_cascades = count, .shadow_split_lambda = lambda, .shadow_cascade_blend = blend });
        renderer.deinit();
    };
    // The atlas's width against a device's limit: pages of 2 s, whatever the cascade count.
    try testing.expect(validShadows(.{ .shadow_size = 2048, .shadow_atlas_pages = 1 }, 4096));
    try testing.expect(!validShadows(.{ .shadow_size = 2048, .shadow_atlas_pages = 2 }, 4096));
    try testing.expect(!validShadows(.{ .shadow_size = 2048, .shadow_cascades = 1, .shadow_atlas_pages = 2 }, 4096));
    try testing.expect(validShadows(.{ .shadow_size = 2048, .shadow_atlas_pages = 2 }, 8192));
    try testing.expect(validShadows(.{ .shadow_size = 4096, .shadow_atlas_pages = 2 }, 16384));
    try testing.expect(!validShadows(.{ .shadow_size = 4096, .shadow_atlas_pages = 4 }, 16384));
    try testing.expect(validShadows(.{ .shadow_size = 0, .shadow_atlas_pages = 4 }, 1));
}

test "local shadow configuration refuses pages, sides, planes, biases and penumbrae out of range" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for ([_]Config{
        .{ .shadow_atlas_pages = 0 },                       .{ .shadow_atlas_pages = 5 },
        .{ .shadow_local_min = 64 },                        .{ .shadow_local_min = 300 },
        .{ .shadow_local_max = 8192 },                      .{ .shadow_local_min = 1024, .shadow_local_max = 512 },
        .{ .shadow_size = 1024, .shadow_local_max = 4096 }, .{ .shadow_local_near = 0 },
        .{ .shadow_local_near = -1 },                       .{ .shadow_local_near = nan },
        .{ .shadow_local_far = 0.05 },                      .{ .shadow_local_far = inf },
        .{ .shadow_local_bias_constant = nan },             .{ .shadow_local_bias_slope = inf },
        .{ .shadow_local_bias_clamp = nan },                .{ .shadow_penumbra_max = 1.4 },
        .{ .shadow_penumbra_max = 32.5 },                   .{ .shadow_penumbra_max = nan },
    }) |config| try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, fx.device, config));
    for ([_]Config{
        .{},                                                   .{ .shadow_atlas_pages = 1 },
        .{ .shadow_atlas_pages = 4, .shadow_size = 1024 },     .{ .shadow_local_min = 128, .shadow_local_max = 4096 },
        .{ .shadow_local_min = 512, .shadow_local_max = 512 }, .{ .shadow_penumbra_max = 1.5 },
        .{ .shadow_penumbra_max = 32 },                        .{ .shadow_translucent = false },
        .{ .shadow_size = 0, .shadow_local_max = 8192 },
    }) |config| {
        var renderer = try Renderer.init(testing.allocator, fx.device, config);
        renderer.deinit();
    }
}

test "anisotropy is configured 1 to 16 and asked for only by linear mipmapped textures" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    for ([_]u8{ 0, 17 }) |n| {
        try testing.expectError(error.InvalidConfig, Renderer.init(testing.allocator, fx.device, .{ .max_anisotropy = n }));
    }
    for ([_]u8{ 1, 16 }) |n| {
        var renderer = try Renderer.init(testing.allocator, fx.device, .{ .max_anisotropy = n });
        renderer.deinit();
    }
    if (rhi.backend != .null) return;
    var renderer = try Renderer.init(testing.allocator, fx.device, .{ .max_anisotropy = 4 });
    defer renderer.deinit();
    var pixels = [_]u8{255} ** (4 * 4 * 4);
    const image = asset.Image{ .width = 4, .height = 4, .pixels = &pixels };
    const Case = struct { filter: Filter, mipmaps: bool, want: u8 };
    for ([_]Case{
        .{ .filter = .linear, .mipmaps = true, .want = 4 },
        .{ .filter = .linear, .mipmaps = false, .want = 1 },
        .{ .filter = .nearest, .mipmaps = true, .want = 1 },
    }) |case| {
        const handle = try renderer.createTexture(image, .{ .filter = case.filter, .mipmaps = case.mipmaps, .wrap = .repeat });
        const state = renderer.textures.get(handle).?;
        try testing.expectEqual(case.want, fx.device.samplers.getConst(state.sampler).?.desc.max_anisotropy);
    }
}

test "disabled shadow map and abandoned caster preparation leave healthy unshadowed frames" {
    for ([_]u32{ 0, 1024 }) |size| {
        var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = size }, 32);
        defer fx.deinit();
        const mesh = try litQuad(&fx.renderer, 0);
        try fx.renderer.begin(testView(32));
        try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = .identity });
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        cmd.discard();
        try fx.device.endFrame();
        try testing.expectEqual(size == 0, fx.renderer.shadow_fit == null);
        try testing.expectEqual(size == 0, fx.renderer.shadow_target.isNone());
        try fx.renderer.begin(testView(32));
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
        try finishTestFrame(&fx);
        if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    }
}

fn shadowAllocationProof(gpa: Allocator) !void {
    const device = try rhi.Device.init(gpa, .{ .surface_size = .{ .width = 32, .height = 32 } });
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{ .sample_count = 1, .shadow_size = 1024 });
    defer renderer.deinit();
    // Includes per-slot replacement groups, all shaders, and candidate rollback.
    try renderer.ensureShadowResources();
}

test "shadow resource construction releases each partial candidate on allocation failure" {
    if (rhi.backend != .null) return;
    try testing.checkAllAllocationFailures(testing.allocator, shadowAllocationProof, .{});
}

test "unrepresentable shadow fit and receiver offset are refused before upload" {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_size = 1024, .shadow_normal_offset = std.math.floatMax(f32) }, 32);
    defer fx.deinit();
    var view = testView(32);
    view.camera.far = 1e31;
    view.shadow_distance = 1e30;
    try fx.renderer.begin(view);
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = .identity });
    try testing.expectError(error.InvalidCamera, fx.renderer.plan());
    view.camera.far = 2000;
    view.shadow_distance = 1000;
    try fx.renderer.begin(view);
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = .identity });
    try testing.expectError(error.InvalidConfig, fx.renderer.plan());
}

test "the depth pass selects off-camera opaque and masked casters but never blend or disabled material" {
    // M22's one map; per-cascade selection has its own test.
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .shadow_cascades = 1 }, 32);
    defer fx.deinit();
    const mesh = try litQuad(&fx.renderer, 3);
    const mask = try fx.renderer.createMaterial(.{ .alpha_mode = .mask }, "mask caster");
    const blend = try fx.renderer.createMaterial(.{ .alpha_mode = .blend }, "translucent caster");
    const disabled = try fx.renderer.createMaterial(.{ .casts_shadow = false }, "disabled caster");
    try fx.renderer.begin(testView(32));
    // Both are behind the camera; the first reaches the receiver box along light Z.
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, 100)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(1000, 0, 100)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = mask, .world = .identity });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = blend, .world = .identity });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = disabled, .world = .identity });
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .world = .identity, .casts_shadow = true });
    try fx.renderer.plan();
    try finishTestFrame(&fx);
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, fx.renderer.shadow_order.items);
    // The blend material casts through the translucent pass instead (`shadows-local.md` §9).
    try testing.expectEqualSlices(u32, &.{3}, fx.renderer.translucent_order.items);
    try testing.expectEqual(@as(u32, 2), fx.renderer.frameStats().shadow_draws);
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().shadow_culled);
    try testing.expectEqual(@as(u32, 2), fx.renderer.frameStats().culled);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    // No-caster next frame skips both the pass and lookup, even after map creation.
    try fx.renderer.begin(testView(32));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 0), fx.renderer.frameStats().shadow_draws);
    try testing.expect(fx.renderer.shadow_fit == null);
}

test "directional shadow readbacks track off-camera masked mirrored moving occluders at 1x and 4x" {
    if (rhi.backend == .null) return;
    // One cascade is M22's map; four put cascade 0 in the corner of a 2 x 2 atlas, so the
    // folded tile matrix and the atlas-sized tap spacing are what the pixels prove.
    for ([_]u32{ 1, 4 }) |cascades| for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = samples, .shadow_cascades = cascades }, 32);
        defer fx.deinit();
        const mesh = try litQuad(&fx.renderer, 3);
        const vertex_hole = try litQuadAlpha(&fx.renderer, 3, 0.2);
        const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
        const receiver = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7 }, "receiver");
        const light: Light = .{ .kind = .directional, .intensity = 2, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, 0, -1), .up).?) };
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        var hole_pixel = [_]u8{ 255, 255, 255, 0 };
        const hole = try fx.renderer.createTexture(.{ .width = 1, .height = 1, .pixels = &hole_pixel }, .{ .filter = .nearest });
        for ([_]struct { mode: AlphaMode = .@"opaque", hole: bool = false, vertex_hole: bool = false, factor_hole: bool = false, mirror: bool = false, moved: bool = false, casts: bool = true, disabled: bool = false }{
            .{},                                     .{ .mirror = true },                     .{ .mode = .mask }, .{ .mode = .mask, .hole = true },
            .{ .mode = .blend },                     .{ .casts = false },                     .{ .moved = true }, .{ .disabled = true },
            .{ .mode = .mask, .vertex_hole = true }, .{ .mode = .mask, .factor_hole = true },
        }) |case| {
            const caster = try fx.renderer.createMaterial(.{ .base_color = .{ 1, 1, 1, if (case.factor_hole) 0.2 else 1 }, .base_color_texture = if (case.hole) hole else .none, .alpha_mode = case.mode, .casts_shadow = case.casts }, "occluder");
            defer fx.renderer.destroyMaterial(caster);
            var view = testView(32);
            view.ambient = .{ 0.2, 0.3, 0.4 };
            view.shadow_distance = 6;
            try fx.renderer.begin(view);
            var submitted = light;
            submitted.casts_shadow = !case.disabled;
            try fx.renderer.addLight(submitted);
            try fx.renderer.drawMesh(.{ .mesh = mesh, .material = receiver, .world = Mat4.mul(Mat4.translation(.init(0, 0, -2)), Mat4.scaling(.init(3, 3, 1))) });
            // x=3,z=-1 is wholly outside the camera, but casts at x=0,z=-4.
            try fx.renderer.drawMesh(.{ .mesh = if (case.vertex_hole) vertex_hole else mesh, .material = caster, .world = Mat4.mul(Mat4.translation(.init(if (case.moved) 4.5 else 3, 0, 1)), Mat4.scaling(.init(if (case.mirror) -0.5 else 0.5, 0.8, 1))) });
            const frame = try fx.device.beginFrame();
            const cmd = try fx.device.beginCommandBuffer();
            try fx.renderer.prepare(cmd, frame);
            try fx.renderer.recordFrame(cmd, frame, false);
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
            try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = 32, .height = 32 }, .dst = readback });
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
            try cmd.submit();
            try fx.device.endFrame();
            fx.device.waitIdle();
            const bytes = try fx.device.mapBuffer(readback);
            defer fx.device.unmapBuffer(readback);
            const occluded = !case.hole and !case.vertex_hole and !case.factor_hole and case.mode != .blend and case.casts and !case.disabled;
            for ([_]usize{ 16, 22 }) |x| {
                const p = Vec3.init(((@as(f32, @floatFromInt(x)) + 0.5) / 16 - 1) * 4, -4.0 / 32.0, -4);
                const shadowed = occluded and (if (case.moved) x == 22 else x == 16);
                const expected = lighting.shade(surface, p, .init(0, 0, 1), .zero, if (shadowed) &.{} else &.{light}, view.ambient, null);
                try expectDisplayTexel(displayTexel(fx.device.capabilities().surface_format, expected), bytes[(16 * 32 + x) * 4 ..][0..4].*);
            }
        }
    };
}

/// One frame of the cascade readbacks into `readback`, the uniform optionally patched between
/// `prepare` and recording so a test can aim cascade 0's lookup.
fn cascadeReadback(fx: *TestFixture, readback: rhi.BufferHandle, cascade0: ?Mat4) ![material_test_bytes]u8 {
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    if (cascade0) |matrix| {
        const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
        @memcpy(mapped[@offsetOf(lighting.FrameUniform, "shadow_matrices")..][0..@sizeOf(Mat4)], std.mem.asBytes(&matrix));
        fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
    }
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();
    const bytes = try fx.device.mapBuffer(readback);
    defer fx.device.unmapBuffer(readback);
    return bytes[0..material_test_bytes].*;
}

fn readTexel(bytes: *const [material_test_bytes]u8, x: usize, y: usize) [4]u8 {
    return bytes[(y * material_test_size + x) * 4 ..][0..4].*;
}

/// The samples' field of view, square: a 32-pixel target's pixel (x, y) looks along
/// ((x + .5) / 16 - 1, 1 - (y + .5) / 16) times this tangent, per metre of depth.
const cascade_fov = std.math.pi / 3.2;

fn cascadeView(distance: f32, tint: bool) FrameView {
    var view = testView(material_test_size);
    view.camera.vertical_fov = cascade_fov;
    view.ambient = .{ 0.2, 0.3, 0.4 };
    view.shadow_distance = distance;
    view.shadow_tint = tint;
    return view;
}

/// The world point pixel (x, y) sees on the plane y = `height`.
fn groundPoint(x: usize, y: usize, height: f32) Vec3 {
    const tangent: f32 = @tan(cascade_fov * 0.5);
    const ndc_x = (@as(f32, @floatFromInt(x)) + 0.5) / 16 - 1;
    const ndc_y = 1 - (@as(f32, @floatFromInt(y)) + 0.5) / 16;
    const depth = height / (ndc_y * tangent);
    return .init(ndc_x * tangent * depth, height, -depth);
}

/// `litQuad` laid flat, facing up, at height `height`, `half` metres each way about (0, z).
fn groundWorld(height: f32, z: f32, half: f32) Mat4 {
    const flat = Mat4.fromQuat(core.math.Quat.fromAxisAngle(.init(1, 0, 0), -std.math.pi / 2.0));
    return Mat4.translation(.init(0, height + 2, z)).mul(Mat4.scaling(.init(half, 1, half))).mul(flat);
}

test "far cascades: a canopy shadows a wall to the last split, fading across the last band, and the tint marks each cascade" {
    if (rhi.backend == .null) return;
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1 }, material_test_size);
    defer fx.deinit();
    const quad = try litQuad(&fx.renderer, 0);
    const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
    const receiver = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7 }, "receiver");
    const canopy = try fx.renderer.createMaterial(.{ .shading = lit_id }, "canopy");
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    const format = fx.device.capabilities().surface_format;
    const tangent: f32 = @tan(cascade_fov * 0.5);
    // From above and behind the camera, so a wall facing it is lit.
    const light: Light = .{ .kind = .directional, .intensity = 2, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0, -1, -1), .up).?) };
    // A wall at `depth`, and a canopy 3 m above the eye whose shadow covers the wall from 10 m
    // below the eye to 10 m above: 9 m is in cascade 1, 20 m in cascade 2, 64 and 72 m inside
    // the last cascade, 76 m in its band (74.6 to 80 m), 83.2 m past the last split.
    for ([_]f32{ 9, 20, 64, 72, 76, 83.2 }) |depth| {
        try fx.renderer.begin(cascadeView(80, false));
        try fx.renderer.addLight(light);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = receiver, .world = Mat4.translation(.init(0, 0, 2 - depth)).mul(Mat4.scaling(.init(60, 60, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = canopy, .world = groundWorld(3, 3 - depth, 10) });
        const bytes = try cascadeReadback(&fx, readback, null);
        const cascades = fx.renderer.shadow_fit.?;
        var far: [4]f32 = undefined;
        for (&far, 0..) |*split, c| split.* = cascades.splits[c + 1];
        const choice = lighting.chooseCascade(depth, far, cascades.count, fx.renderer.config.shadow_cascade_blend);
        switch (@as(u32, @intFromFloat(depth))) {
            9 => try testing.expectEqual(lighting.CascadeChoice{ .index = 1, .next = 0 }, choice),
            20 => try testing.expectEqual(lighting.CascadeChoice{ .index = 2, .next = 0 }, choice),
            64, 72 => try testing.expectEqual(lighting.CascadeChoice{ .index = 3, .next = 0 }, choice),
            76 => try testing.expect(choice.index == 3 and choice.next > 0.2 and choice.next < 0.3),
            else => try testing.expectEqual(@as(u32, 4), choice.index),
        }
        // Under the canopy only the fade lets light through: none inside a cascade, a part in
        // the last one's band, all of it past the last split.
        var lit = light;
        lit.intensity *= if (choice.index >= cascades.count) 1 else if (choice.index == cascades.count - 1) choice.next else 0;
        const p = Vec3.init(depth * tangent / 32, -depth * tangent / 32, -depth);
        try expectDisplayTexel(displayTexel(format, lighting.shade(surface, p, .init(0, 0, 1), .zero, &.{lit}, fx.renderer.view.ambient, null)), readTexel(&bytes, 16, 16));
        // Above the canopy's shadow, the wall is lit.
        if (depth == 64) {
            const above = Vec3.init(depth * tangent / 32, (1 - 4.5 / 16.0) * tangent * depth, -depth);
            try testing.expect(above.y > 20);
            try expectDisplayTexel(displayTexel(format, lighting.shade(surface, above, .init(0, 0, 1), .zero, &.{light}, fx.renderer.view.ambient, null)), readTexel(&bytes, 16, 4));
        }
    }

    // The tint: the ground seen by row 16 at 64 m puts rows 23, 19, 17 and 16 in cascades 0 to
    // 3, and row 22 in cascade 0's band. Lit from above, nothing shadows it.
    const overhead: Light = .{ .kind = .directional, .intensity = 2, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-0.3, -1, 0), .init(0, 0, -1)).?) };
    const height = 64 * tangent / 32;
    try fx.renderer.begin(cascadeView(80, true));
    try fx.renderer.addLight(overhead);
    try fx.renderer.drawMesh(.{ .mesh = quad, .material = receiver, .world = groundWorld(-height, -60, 120) });
    const bytes = try cascadeReadback(&fx, readback, null);
    const cascades = fx.renderer.shadow_fit.?;
    var far: [4]f32 = undefined;
    for (&far, 0..) |*split, c| split.* = cascades.splits[c + 1];
    for ([_]usize{ 23, 22, 19, 17, 16 }, [_]u32{ 0, 0, 1, 2, 3 }) |row, want| {
        const p = groundPoint(16, row, -height);
        const choice = lighting.chooseCascade(-p.z, far, cascades.count, fx.renderer.config.shadow_cascade_blend);
        try testing.expectEqual(want, choice.index);
        try testing.expect((row == 22) == (choice.next > 0));
        var expected = lighting.shade(surface, p, .init(0, 1, 0), .zero, &.{overhead}, fx.renderer.view.ambient, null);
        for (&expected, lighting.cascadeTint(choice, cascades.count)) |*e, t| e.* *= t;
        try expectDisplayTexel(displayTexel(format, expected), readTexel(&bytes, 16, row));
    }
}

test "four cascades resolve a 2 cm pole's shadow 3 m from the camera that one 80 m map loses" {
    if (rhi.backend == .null) return;
    for ([_]u32{ 4, 1 }) |count| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_cascades = count }, material_test_size);
        defer fx.deinit();
        const quad = try litQuad(&fx.renderer, 0);
        const cube = try litCube(&fx.renderer, .zero, 0.5);
        const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
        const wall = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7 }, "wall");
        const pole = try fx.renderer.createMaterial(.{ .shading = lit_id }, "pole");
        const light: Light = .{ .kind = .directional, .intensity = 2, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, 0, -1), .up).?) };
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const view = cascadeView(80, false);
        // Pixel (16, 13) sees the wall at 4 m, 0.62 m above the eye: away from the tile's
        // middle row, so a flipped v would read the empty mirror of the pole's shadow.
        const tangent: f32 = @tan(cascade_fov * 0.5);
        const p = Vec3.init((16.5 / 16.0 - 1) * tangent * 4, (1 - 13.5 / 16.0) * tangent * 4, -4);
        // The lookup reads at the receiver moved along its normal by cascade 0's offset, so the
        // pole stands on the light's ray through that point, 3 m out, turned face-on to it.
        const fit = lighting.fitCascades(view.camera, 1, view.shadow_distance, light.world, fx.renderer.config.shadow_size, count, fx.renderer.config.shadow_split_lambda).fits[0];
        const offset = fx.renderer.config.shadow_normal_offset * fit.texel;
        const lookup = p.add(Vec3.init(0, 0, offset));
        const axis = Vec3.init(lookup.x + (-3 - lookup.z), lookup.y, -3);
        const turn = Mat4.fromQuat(core.math.Quat.fromAxisAngle(.init(0, 1, 0), std.math.pi / 4.0));
        try fx.renderer.begin(view);
        try fx.renderer.addLight(light);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(.init(0, 0, -2)).mul(Mat4.scaling(.init(4, 4, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = cube, .material = pole, .world = Mat4.translation(axis).mul(turn).mul(Mat4.scaling(.init(0.02, 0.4, 0.02))) });
        const bytes = try cascadeReadback(&fx, readback, null);
        const format = fx.device.capabilities().surface_format;
        const actual = readTexel(&bytes, 16, 13);
        if (count == 4) {
            // The cascade's texel is 4 mm: the whole filter falls inside the pole's shadow.
            try testing.expect(fit.texel < 0.005);
            try expectDisplayTexel(displayTexel(format, lighting.shade(surface, p, .init(0, 0, 1), .zero, &.{}, view.ambient, null)), actual);
        } else {
            // One map's texel is 6 cm, wider than the pole: at least two thirds of the light
            // gets through, where the cascades let none.
            try testing.expect(fit.texel > 0.04);
            var half = light;
            half.intensity *= 0.5;
            const midway = displayTexel(format, lighting.shade(surface, p, .init(0, 0, 1), .zero, &.{half}, view.ambient, null));
            const red: usize = if (format == .bgra8_unorm or format == .bgra8_unorm_srgb) 2 else 0;
            try testing.expect(actual[red] > midway[red]);
        }
    }
}

test "a filter at its tile's edge never reads the neighbouring cascade's depth" {
    if (rhi.backend == .null) return;
    // Two cascades side by side and no band, so cascade 0 alone is read. A receiver's lookup is
    // aimed one texel inside tile 0's right edge, beside a caster that fills tile 1's left
    // column: unclamped, the right-hand taps would straddle the seam.
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024, .shadow_cascades = 2, .shadow_cascade_blend = 0 }, material_test_size);
    defer fx.deinit();
    const quad = try litQuad(&fx.renderer, 0);
    const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
    const receiver = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .casts_shadow = false }, "receiver");
    const light: Light = .{ .kind = .directional, .intensity = 2, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, -1, -1), .up).?) };
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    var view = testView(material_test_size);
    view.ambient = .{ 0.2, 0.3, 0.4 };
    view.shadow_distance = 6;
    const fit = lighting.fitCascades(view.camera, 1, view.shadow_distance, light.world, 1024, 2, fx.renderer.config.shadow_split_lambda).fits[1];
    const edge = fit.right.scale(fit.center.x - fit.radius + 3 * fit.texel).add(fit.up.scale(fit.center.y)).add(fit.toward.scale(fit.center.z));
    const cube = try litCube(&fx.renderer, .zero, 4 * fit.texel);
    const format = fx.device.capabilities().surface_format;
    const p = Vec3.init(1.0 / 32.0, -1.0 / 32.0, -1);
    const lit = displayTexel(format, lighting.shade(surface, p, .init(0, 0, 1), .zero, &.{light}, view.ambient, null));
    // Every receiver pixel reads the same atlas point, nearly at the light's far end: one texel
    // inside tile 0's right edge, at its middle row. The atlas is two 2,048 pages wide
    // (`shadows-local.md` §4), so that edge is u = 0.25 and a texel 1/4,096.
    const atlas = shadowAtlasExtent(fx.renderer.config);
    try testing.expectEqual(Extent2D{ .width = 4096, .height = 2048 }, atlas);
    var aimed = Mat4.identity;
    aimed.cols = .{ .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0.25 - 1.0 / 4096.0, 0.25, 0.001, 1 } };
    for ([_]bool{ false, true }) |with_caster| {
        try fx.renderer.begin(view);
        try fx.renderer.addLight(light);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = receiver, .world = Mat4.translation(.init(0, 0, 1)) });
        if (with_caster) try fx.renderer.drawMesh(.{ .mesh = cube, .material = fx.material, .world = Mat4.translation(edge) });
        try fx.renderer.plan();
        if (with_caster) try testing.expectEqual(@as(u32, 2), fx.renderer.draws.items[1].shadow_tiles);
        const bytes = try cascadeReadback(&fx, readback, aimed);
        try expectDisplayTexel(lit, readTexel(&bytes, 16, 16));
    }
}

test "a casting spot takes a tile after the cascades, culled per tile, and the uniform points the light at it" {
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024 }, 32);
    defer fx.deinit();
    const mesh = try litQuad(&fx.renderer, 0);
    var view = testView(32);
    view.shadow_distance = 6;
    try fx.renderer.begin(view);
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, -2, -1), .up).?) });
    // A spot 3 m ahead looking down, and one behind the camera that it cannot see.
    var spot_world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0, -1, 0), .init(0, 0, -1)).?);
    spot_world.cols[3] = .{ 0, 2, -3, 1 };
    const spot: Light = .{ .kind = .spot, .intensity = 50, .range = 6, .outer_cone = 0.6, .casts_shadow = true, .world = spot_world };
    try fx.renderer.addLight(spot);
    var behind = spot;
    behind.world.cols[3] = .{ 0, 2, 20, 1 };
    try fx.renderer.addLight(behind);
    // A caster under the spot, and one far off to the side that its tile culls.
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -3)) });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(30, 0, -3)) });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
    var uniform: lighting.FrameUniform = undefined;
    @memcpy(std.mem.asBytes(&uniform), mapped[0..@sizeOf(lighting.FrameUniform)]);
    fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
    cmd.discard();
    try fx.device.endFrame();
    const tiles = fx.renderer.shadowTiles();
    try testing.expectEqual(@as(usize, 5), tiles.len);
    for (tiles[0..4], 0..) |tile, c| try testing.expect(tile.kind == .cascade and tile.index == c and tile.light == 0);
    try testing.expect(tiles[4].kind == .spot and tiles[4].light == 1);
    // Its sphere holds the camera's view of a 32-pixel target: the smallest side, on page 1.
    try testing.expectEqual(shadow_atlas.Tile{ .x = 2048, .y = 0, .side = 256 }, tiles[4].tile);
    try testing.expectEqual(@as(u32, 1), fx.renderer.stats.shadow_local_lights);
    try testing.expectEqual(@as(u32, 1), fx.renderer.stats.shadow_lights_unseen);
    try testing.expectEqual(@as(u32, 5), fx.renderer.stats.shadow_tiles);
    // The light points at tile 4, one of it; the unseen one casts nothing.
    try testing.expectEqual(@as(f32, 5), uniform.lights[1].cone_shadow[2]);
    try testing.expectEqual(@as(f32, 1), uniform.lights[1].cone_shadow[3]);
    try testing.expectEqual(@as(f32, 0), uniform.lights[2].cone_shadow[2]);
    const rect = shadowTileRect(fx.renderer.config, tiles[4].tile);
    try testing.expectEqual(rect, uniform.shadow_tiles[4]);
    const clip = lighting.spotMatrix(spot, 0.05, 6, 256, 12);
    try testing.expectEqual(lighting.tileMatrix(clip, rect), uniform.shadow_matrices[4]);
    const tangent = lighting.widenedTangent(@tan(@as(f32, 0.6)), 256, 12);
    try testing.expectEqual([4]f32{ 1.5 * 2 * tangent / 256, 1, 0, lighting.translucent_bias }, uniform.shadow_tile_parameters[4]);
    // The near caster is in the spot's tile; the far one only in cascades whose boxes hold it.
    const items = fx.renderer.draws.items;
    try testing.expect(items[0].shadow_tiles & (1 << 4) != 0);
    try testing.expect(items[1].shadow_tiles & (1 << 4) == 0);
}

test "local shadows off, a full atlas or a wide spot: nothing local is drawn, and each is counted" {
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024, .shadow_atlas_pages = 1 }, 32);
    defer fx.deinit();
    const mesh = try litQuad(&fx.renderer, 0);
    var spot_world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0, -1, 0), .init(0, 0, -1)).?);
    spot_world.cols[3] = .{ 0, 2, -3, 1 };
    const spot: Light = .{ .kind = .spot, .intensity = 50, .range = 6, .outer_cone = 0.6, .casts_shadow = true, .world = spot_world };
    const sun: Light = .{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, -2, -1), .up).?) };
    // One page: four cascades fill it, so the spot is dropped.
    try fx.renderer.begin(testView(32));
    try fx.renderer.addLight(sun);
    try fx.renderer.addLight(spot);
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -3)) });
    try finishTestFrame(&fx);
    var stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 1), stats.shadow_lights_dropped);
    try testing.expectEqual(@as(u32, 0), stats.shadow_local_lights);
    try testing.expectEqual(@as(u32, 0), stats.shadow_local_draws);
    try testing.expectEqual(@as(u32, 4), stats.shadow_tiles);
    // Without the sun, the spot alone has the page; with local shadows off, nothing casts.
    for ([_]bool{ true, false }) |local| {
        var view = testView(32);
        view.local_shadows = local;
        try fx.renderer.begin(view);
        try fx.renderer.addLight(spot);
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, -3)) });
        try finishTestFrame(&fx);
        stats = fx.renderer.frameStats();
        try testing.expectEqual(@as(u32, @intFromBool(local)), stats.shadow_local_lights);
        try testing.expectEqual(@as(u32, @intFromBool(local)), stats.shadow_tiles);
        try testing.expectEqual(@as(u32, @intFromBool(local)), stats.shadow_local_draws);
        try testing.expectEqual(stats.shadow_local_draws, stats.shadow_draws);
    }
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a spot shadows a wall where the oracle says, lights it beside the shadow, and nothing outside its cone" {
    if (rhi.backend == .null) return;
    // Pixel (16, 13) sees a wall at 4 m; a cube halfway from the spot to that point shadows it.
    // Pixel (16, 20) is inside the cone and unoccluded; pixel (0, 16) is outside the cone.
    // With a local bias large enough to push every caster to the far plane, the spot casts
    // nothing, which only the per-tile bias command can do (`shadows-local.md` §3).
    for ([_]f32{ -1, -1e9 }) |local_bias| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_local_bias_constant = local_bias }, material_test_size);
        defer fx.deinit();
        const quad = try litQuad(&fx.renderer, 0);
        const cube = try litCube(&fx.renderer, .zero, 0.15);
        const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
        const wall = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .casts_shadow = false }, "wall");
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const format = fx.device.capabilities().surface_format;
        const tangent: f32 = @tan(cascade_fov * 0.5);
        const at = struct {
            fn wallPoint(x: f32, y: f32, t: f32) Vec3 {
                return .init(((x + 0.5) / 16 - 1) * t * 4, (1 - (y + 0.5) / 16) * t * 4, -4);
            }
        };
        const eye = Vec3.init(1.5, 0, -1);
        const axis = Vec3.init(-0.3, 0, -1).normalize();
        var world = Mat4.fromQuat(core.math.Quat.lookRotation(axis, .up).?);
        world.cols[3] = .{ eye.x, eye.y, eye.z, 1 };
        const spot: Light = .{ .kind = .spot, .intensity = 40, .range = 10, .inner_cone = 0.4, .outer_cone = 0.5, .casts_shadow = true, .world = world };
        const shadowed = at.wallPoint(16, 13, tangent);
        const caster = eye.add(shadowed.sub(eye).scale(0.5));
        try fx.renderer.begin(cascadeView(80, false));
        try fx.renderer.addLight(spot);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(.init(0, 0, -2)).mul(Mat4.scaling(.init(4, 4, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = cube, .material = fx.material, .world = Mat4.translation(caster) });
        const bytes = try cascadeReadback(&fx, readback, null);
        try testing.expectEqual(@as(u32, 1), fx.renderer.stats.shadow_local_lights);
        try testing.expect(fx.renderer.shadowTiles()[0].kind == .spot);
        const n = Vec3.init(0, 0, 1);
        const ambient = fx.renderer.view.ambient;
        const dark = displayTexel(format, lighting.shade(surface, shadowed, n, .zero, &.{}, ambient, null));
        const lit = displayTexel(format, lighting.shade(surface, shadowed, n, .zero, &.{spot}, ambient, null));
        try testing.expect(!texelMatches(dark, lit));
        try expectDisplayTexel(if (local_bias == -1) dark else lit, readTexel(&bytes, 16, 13));
        const beside = at.wallPoint(16, 20, tangent);
        try expectDisplayTexel(displayTexel(format, lighting.shade(surface, beside, n, .zero, &.{spot}, ambient, null)), readTexel(&bytes, 16, 20));
        const outside = at.wallPoint(0, 16, tangent);
        try testing.expect(Vec3.dot(outside.sub(eye).normalize(), axis) < @cos(spot.outer_cone));
        try expectDisplayTexel(displayTexel(format, lighting.shade(surface, outside, n, .zero, &.{}, ambient, null)), readTexel(&bytes, 0, 16));
    }
}

test "a casting point light and a wide spot take six face tiles each, culled per face, and the uniform points each at its faces" {
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024 }, 32);
    defer fx.deinit();
    const cube = try litCube(&fx.renderer, .zero, 0.15);
    try fx.renderer.begin(testView(32));
    // A point light whose sphere holds the camera, and a spot wider than pi/3 farther off.
    const eye = Vec3.init(0, 1, -3);
    const point: Light = .{ .kind = .point, .intensity = 50, .range = 6, .casts_shadow = true, .world = Mat4.translation(eye) };
    try fx.renderer.addLight(point);
    var wide_world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0, -1, 0), .init(0, 0, -1)).?);
    wide_world.cols[3] = .{ 0, 1, -10, 1 };
    const wide: Light = .{ .kind = .spot, .intensity = 50, .range = 4, .inner_cone = 1, .outer_cone = 1.2, .casts_shadow = true, .world = wide_world };
    try fx.renderer.addLight(wide);
    // A crate on the point light's +X axis, and one on the diagonal between +X and +Y.
    try fx.renderer.drawMesh(.{ .mesh = cube, .material = fx.material, .world = Mat4.translation(eye.add(.init(2, 0, 0))) });
    try fx.renderer.drawMesh(.{ .mesh = cube, .material = fx.material, .world = Mat4.translation(eye.add(.init(1.5, 1.5, 0))) });
    const frame = try fx.device.beginFrame();
    var cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
    var uniform: lighting.FrameUniform = undefined;
    @memcpy(std.mem.asBytes(&uniform), mapped[0..@sizeOf(lighting.FrameUniform)]);
    fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.submit();
    try fx.device.endFrame();
    const tiles = fx.renderer.shadowTiles();
    try testing.expectEqual(@as(usize, 12), tiles.len);
    // Nearest sphere first: the point light's faces are tiles 0 to 5, the spot's 6 to 11.
    for (tiles, 0..) |tile, t| {
        try testing.expect(tile.kind == .face);
        try testing.expectEqual(@as(u32, @intCast(t / 6)), tile.light);
        try testing.expectEqual(@as(u32, @intCast(t % 6)), tile.index);
        try testing.expectEqual(@as(u32, 256), tile.tile.side);
        for (tiles[0..t]) |other| try testing.expect(!other.tile.overlaps(tile.tile));
    }
    try testing.expectEqualDeep([2]f32{ 1, 6 }, uniform.lights[0].cone_shadow[2..4].*);
    try testing.expectEqualDeep([2]f32{ 7, 6 }, uniform.lights[1].cone_shadow[2..4].*);
    const tangent = lighting.widenedTangent(1, 256, 12);
    for (0..12) |t| {
        const light = if (t < 6) point else wide;
        const at = Vec3.init(light.world.cols[3][0], light.world.cols[3][1], light.world.cols[3][2]);
        const rect = shadowTileRect(fx.renderer.config, tiles[t].tile);
        try testing.expectEqual(rect, uniform.shadow_tiles[t]);
        const clip = lighting.faceMatrix(at, @intCast(t % 6), 0.05, light.range, 256, 12);
        try testing.expectEqual(lighting.tileMatrix(clip, rect), uniform.shadow_matrices[t]);
        try testing.expectEqual([4]f32{ 1.5 * 2 * tangent / 256, 1, 0, lighting.translucent_bias }, uniform.shadow_tile_parameters[t]);
    }
    // The axis crate is in the +X face alone, the diagonal one in +X and +Y; neither reaches
    // the spot's faces, out of its range. Every face bit is one local draw.
    const items = fx.renderer.draws.items;
    try testing.expectEqual(@as(u32, 1 << 0), items[0].shadow_tiles);
    try testing.expectEqual(@as(u32, (1 << 0) | (1 << 2)), items[1].shadow_tiles);
    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 2), stats.shadow_local_lights);
    try testing.expectEqual(@as(u32, 12), stats.shadow_tiles);
    try testing.expectEqual(@as(u32, @popCount(items[0].shadow_tiles) + @popCount(items[1].shadow_tiles)), stats.shadow_local_draws);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a point light shadows a wall through each of its six faces where the oracle says, and lights it beside the shadow" {
    if (rhi.backend == .null) return;
    // One scene, turned about the camera so the light-to-wall axis is each face's in turn: a
    // point light 1.5 m before a wall and to one side, so the camera sees past the cube halfway
    // to the point pixel (16, 13) sees. The cube is inside that face's widened frustum alone,
    // so reading any other face reads the point lit.
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1 }, material_test_size);
    defer fx.deinit();
    const quad = try litQuad(&fx.renderer, 0);
    const cube = try litCube(&fx.renderer, .zero, 0.1);
    const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
    const wall = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .casts_shadow = false }, "wall");
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    const format = fx.device.capabilities().surface_format;
    const tangent: f32 = @tan(cascade_fov * 0.5);
    const eye = Vec3.init(-0.8, 0, -2.5);
    const shadowed = shadowWallPoint(16, 13, tangent);
    const beside = shadowWallPoint(16, 20, tangent);
    const caster = eye.add(shadowed.sub(eye).scale(0.5));
    for (lighting.face_axes, 0..) |axes, f| {
        const hint: Vec3 = if (@abs(axes[0].y) == 1) .init(0, 0, 1) else .up;
        const turn = core.math.Quat.lookRotation(axes[0], hint).?;
        const rotation = Mat4.fromQuat(turn);
        const light: Light = .{ .kind = .point, .intensity = 10, .range = 10, .casts_shadow = true, .world = Mat4.translation(rotation.mulPoint(eye)) };
        var view = cascadeView(80, false);
        view.camera.rotation = turn;
        try fx.renderer.begin(view);
        try fx.renderer.addLight(light);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = rotation.mul(Mat4.translation(.init(0, 0, -2))).mul(Mat4.scaling(.init(4, 4, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = cube, .material = fx.material, .world = rotation.mul(Mat4.translation(caster)) });
        const bytes = try cascadeReadback(&fx, readback, null);
        try testing.expectEqual(@as(u32, 1), fx.renderer.stats.shadow_local_lights);
        try testing.expectEqual(lighting.chooseFace(rotation.mulPoint(shadowed).sub(rotation.mulPoint(eye))), @as(u32, @intCast(f)));
        try testing.expectEqual(@as(u32, 1) << @intCast(f), fx.renderer.draws.items[1].shadow_tiles);
        const n = rotation.mulPoint(.init(0, 0, 1));
        const ambient = fx.renderer.view.ambient;
        const p = rotation.mulPoint(shadowed);
        const dark = displayTexel(format, lighting.shade(surface, p, n, .zero, &.{}, ambient, null));
        const lit = displayTexel(format, lighting.shade(surface, p, n, .zero, &.{light}, ambient, null));
        try testing.expect(!texelMatches(dark, lit));
        try expectDisplayTexel(dark, readTexel(&bytes, 16, 13));
        try expectDisplayTexel(displayTexel(format, lighting.shade(surface, rotation.mulPoint(beside), n, .zero, &.{light}, ambient, null)), readTexel(&bytes, 16, 20));
    }
}

test "a bar's shadow crossing from a point light's -Z face to its +X face has no step at the seam" {
    if (rhi.backend == .null) return;
    // The light is 1 m before the wall and 1.5 m up, so the seam between -Z and +X falls on the
    // wall at x = 1, pixel column 23. A thin bar halfway casts a band along row 9 from x = 0 to
    // past 2, below where the camera sees the bar itself.
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1 }, material_test_size);
    defer fx.deinit();
    const quad = try litQuad(&fx.renderer, 0);
    const bar = try litCube(&fx.renderer, .zero, 0.5);
    const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
    const wall = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .casts_shadow = false }, "wall");
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    const format = fx.device.capabilities().surface_format;
    const tangent: f32 = @tan(cascade_fov * 0.5);
    const eye = Vec3.init(0, 1.5, -3);
    const light: Light = .{ .kind = .point, .intensity = 4, .range = 10, .casts_shadow = true, .world = Mat4.translation(eye) };
    try fx.renderer.begin(cascadeView(80, false));
    try fx.renderer.addLight(light);
    try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(.init(0, 0, -2)).mul(Mat4.scaling(.init(4, 4, 1))) });
    try fx.renderer.drawMesh(.{ .mesh = bar, .material = fx.material, .world = Mat4.translation(.init(0.55, 1.185, -3.5)).mul(Mat4.scaling(.init(1.1, 0.3, 0.04))) });
    const bytes = try cascadeReadback(&fx, readback, null);
    try testing.expect(fx.renderer.draws.items[1].shadow_tiles & 1 != 0);
    try testing.expect(fx.renderer.draws.items[1].shadow_tiles & (1 << 5) != 0);
    const n = Vec3.init(0, 0, 1);
    const ambient = fx.renderer.view.ambient;
    try testing.expectEqual(@as(u32, 5), lighting.chooseFace(shadowWallPoint(22, 9, tangent).sub(eye)));
    try testing.expectEqual(@as(u32, 0), lighting.chooseFace(shadowWallPoint(23, 9, tangent).sub(eye)));
    for (17..30) |x| {
        // In the band, on both faces and at the seam, every pixel is the oracle's ambient;
        // above and below it, every pixel is lit as the oracle says.
        const p = shadowWallPoint(@floatFromInt(x), 9, tangent);
        try expectDisplayTexel(displayTexel(format, lighting.shade(surface, p, n, .zero, &.{}, ambient, null)), readTexel(&bytes, x, 9));
        for ([_]usize{ 2, 14 }) |y| {
            const q = shadowWallPoint(@floatFromInt(x), @floatFromInt(y), tangent);
            try expectDisplayTexel(displayTexel(format, lighting.shade(surface, q, n, .zero, &.{light}, ambient, null)), readTexel(&bytes, x, y));
        }
    }
}

/// The point pixel (x, y) sees on `cascadeView`'s wall at z = -4.
fn shadowWallPoint(x: f32, y: f32, tangent: f32) Vec3 {
    return .init(((x + 0.5) / 16 - 1) * tangent * 4, (1 - (y + 0.5) / 16) * tangent * 4, -4);
}

test "a translucent caster is drawn by a second pass into a colour atlas made on first need, and the switch turns it off" {
    for ([_]bool{ true, false }) |enabled| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024, .shadow_translucent = enabled }, 32);
        defer fx.deinit();
        const mesh = try litQuad(&fx.renderer, 0);
        const glass = try fx.renderer.createMaterial(.{ .alpha_mode = .blend, .base_color = .{ 0.2, 0.4, 1, 0.6 } }, "glass");
        const sun: Light = .{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, -2, -1), .up).?) };
        // An opaque frame first: no colour atlas is made, and the shaders are told not to read it.
        for ([_]bool{ false, true, false }) |translucent| {
            try fx.renderer.begin(testView(32));
            try fx.renderer.addLight(sun);
            try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, -1, 0)) });
            if (translucent) try fx.renderer.drawMesh(.{ .mesh = mesh, .material = glass, .world = .identity });
            const frame = try fx.device.beginFrame();
            var cmd = try fx.device.beginCommandBuffer();
            try fx.renderer.prepare(cmd, frame);
            const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
            var uniform: lighting.FrameUniform = undefined;
            @memcpy(std.mem.asBytes(&uniform), mapped[0..@sizeOf(lighting.FrameUniform)]);
            fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
            try fx.renderer.recordFrame(cmd, frame, false);
            try cmd.submit();
            try fx.device.endFrame();
            const drawn = translucent and enabled;
            const stats = fx.renderer.frameStats();
            try testing.expectEqual(@as(u32, @intFromBool(drawn)), uniform.counts[3]);
            try testing.expectEqual(@as(usize, @intFromBool(drawn)), fx.renderer.translucent_order.items.len);
            // The glass is drawn into every cascade its box meets; it is never a depth caster.
            try testing.expectEqual(if (drawn) @as(u32, @popCount(fx.renderer.draws.items[1].shadow_tiles)) else 0, stats.shadow_translucent_draws);
            if (drawn) try testing.expect(stats.shadow_translucent_draws != 0);
            try testing.expectEqual(@as(u32, @popCount(fx.renderer.draws.items[0].shadow_tiles)), stats.shadow_draws);
            for (0..4) |t| try testing.expectEqual(lighting.translucent_bias, uniform.shadow_tile_parameters[t][3]);
        }
        // Made once, the first frame it was needed, the atlas's size, and kept.
        try testing.expectEqual(!enabled, fx.renderer.translucent_target.isNone());
        if (enabled and rhi.backend == .null) {
            const desc = fx.device.textures.getConst(fx.renderer.translucent_target).?.desc;
            try testing.expectEqual(rhi.TextureFormat.rgba16_float, desc.format);
            try testing.expectEqual(shadowAtlasExtent(fx.renderer.config).width, desc.size.width);
            try testing.expectEqual(shadowAtlasExtent(fx.renderer.config).height, desc.size.height);
        }
        if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    }
}

test "glass tints the wall behind it by its filter colour, not a receiver before it, and not itself" {
    if (rhi.backend == .null) return;
    // A spot shines through a blue pane, 0.6 of the way to the wall point pixel (12, 16) sees,
    // and past a small receiver 0.3 of the way, which is between the light and the pane. The
    // camera sees all three apart. With the switch off, the pane casts nothing.
    const filter = [3]f32{ 1 - 0.6 * 0.8, 1 - 0.6 * 0.6, 1 };
    var pane_on: [4]u8 = undefined;
    for ([_]bool{ true, false }) |enabled| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_translucent = enabled }, material_test_size);
        defer fx.deinit();
        const quad = try litQuad(&fx.renderer, 0);
        const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
        const wall = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .casts_shadow = false }, "wall");
        const glass = try fx.renderer.createMaterial(.{ .shading = lit_id, .alpha_mode = .blend, .base_color = .{ 0.2, 0.4, 1, 0.6 }, .roughness = 0.7 }, "glass");
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const format = fx.device.capabilities().surface_format;
        const tangent: f32 = @tan(cascade_fov * 0.5);
        const eye = Vec3.init(-0.6, 0.5, -1);
        const behind = shadowWallPoint(12, 16, tangent);
        const axis = behind.sub(eye).normalize();
        var world = Mat4.fromQuat(core.math.Quat.lookRotation(axis, .up).?);
        world.cols[3] = .{ eye.x, eye.y, eye.z, 1 };
        const spot: Light = .{ .kind = .spot, .intensity = 40, .range = 10, .inner_cone = 0.4, .outer_cone = 0.5, .casts_shadow = true, .world = world };
        const pane = eye.add(behind.sub(eye).scale(0.6));
        const before = eye.add(behind.sub(eye).scale(0.3));
        try fx.renderer.begin(cascadeView(80, false));
        try fx.renderer.addLight(spot);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(.init(0, 0, -2)).mul(Mat4.scaling(.init(4, 4, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(before.add(.init(0, 0, 2))).mul(Mat4.scaling(.init(0.1, 0.1, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = glass, .world = Mat4.translation(pane.add(.init(0, 0, 2))).mul(Mat4.scaling(.init(0.15, 0.15, 1))) });
        const bytes = try cascadeReadback(&fx, readback, null);
        try testing.expectEqual(@as(u32, @intFromBool(enabled)), fx.renderer.stats.shadow_translucent_draws);
        const n = Vec3.init(0, 0, 1);
        const ambient = fx.renderer.view.ambient;
        var tinted = spot;
        tinted.color = filter;
        // Behind the glass: the light times the filter, and plainly not the untinted light.
        const lit = displayTexel(format, lighting.shade(surface, behind, n, .zero, &.{spot}, ambient, null));
        const through = displayTexel(format, lighting.shade(surface, behind, n, .zero, &.{tinted}, ambient, null));
        try testing.expect(!texelMatches(lit, through));
        try expectDisplayTexel(if (enabled) through else lit, readTexel(&bytes, 12, 16));
        // Between the light and the glass: untinted either way.
        const near = Vec3.init((7.5 / 16.0 - 1) * tangent * -before.z, (1 - 10.5 / 16.0) * tangent * -before.z, before.z);
        try expectDisplayTexel(displayTexel(format, lighting.shade(surface, near, n, .zero, &.{spot}, ambient, null)), readTexel(&bytes, 7, 10));
        // The pane itself, where the camera sees it, is the same with its shadow on or off.
        if (enabled) pane_on = readTexel(&bytes, 10, 14) else try expectDisplayTexel(readTexel(&bytes, 10, 14), pane_on);
    }
}

/// `shadows-local.md` §10's filter on the CPU, along atlas U, for a straight caster edge: the
/// atlas holds `z_caster` in every texel whose centre lies left of atlas column `edge`, and 0
/// (nothing) elsewhere, so rows do not matter. A zero scale is M39's 3x3 filter.
fn edgeVisibility(q: [3]f32, edge: f32, z_caster: f32, scale: f32, limit: f32, width: f32, lo: f32, hi: f32) f32 {
    const atlas = struct {
        fn stored(i: f32, e: f32, z: f32) f32 {
            return if (i + 0.5 < e) z else 0;
        }
        fn compare(u: f32, w: f32, r: f32, e: f32, z: f32) f32 {
            const s = u * w - 0.5;
            const i = @floor(s);
            const f = s - i;
            const a: f32 = if (r >= stored(i, e, z)) 1 else 0;
            const b: f32 = if (r >= stored(i + 1, e, z)) 1 else 0;
            return a * (1 - f) + b * f;
        }
    };
    if (scale == 0) {
        var sum: f32 = 0;
        for ([_]f32{ -1, 0, 1 }) |x| sum += atlas.compare(std.math.clamp(q[0] + x / width, lo, hi), width, q[2], edge, z_caster);
        return sum / 3;
    }
    const search = lighting.blockerSearchWidth(q[2], scale, limit);
    var total: f32 = 0;
    var found: f32 = 0;
    for (lighting.penumbra_disc) |d| {
        const u = std.math.clamp(q[0] + d[0] * search / width, lo, hi);
        const depth = atlas.stored(@floor(u * width), edge, z_caster);
        if (depth > q[2]) {
            total += depth;
            found += 1;
        }
    }
    if (found == 0) return 1;
    const half = lighting.penumbraWidth(q[2], total / found, scale, limit);
    var sum: f32 = 0;
    for (lighting.penumbra_disc) |d| sum += atlas.compare(std.math.clamp(q[0] + d[0] * half / width, lo, hi), width, q[2], edge, z_caster);
    return sum / 16;
}

test "a sized light's tiles carry its penumbra scale, a size of zero none, and the uniform the widest penumbra" {
    for ([_]f32{ 1, 0 }) |size| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024, .shadow_cascades = 2, .shadow_penumbra_max = 20 }, 32);
        defer fx.deinit();
        const cube = try litCube(&fx.renderer, .zero, 0.15);
        try fx.renderer.begin(testView(32));
        const sun: Light = .{ .kind = .directional, .intensity = 1, .casts_shadow = true, .source_radius = 0.0047 * size, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(-1, -2, -1), .up).?) };
        var spot_world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0, 0, -1), .up).?);
        spot_world.cols[3] = .{ 0, 0, -1, 1 };
        const spot: Light = .{ .kind = .spot, .intensity = 50, .range = 8, .inner_cone = 0.4, .outer_cone = 0.5, .casts_shadow = true, .source_radius = 0.2 * size, .world = spot_world };
        const point: Light = .{ .kind = .point, .intensity = 50, .range = 6, .casts_shadow = true, .source_radius = 0.05 * size, .world = Mat4.translation(.init(0, 1, -3)) };
        try fx.renderer.addLight(sun);
        try fx.renderer.addLight(spot);
        try fx.renderer.addLight(point);
        try fx.renderer.drawMesh(.{ .mesh = cube, .material = fx.material, .world = Mat4.translation(.init(0, 0, -3)) });
        const frame = try fx.device.beginFrame();
        var cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
        var uniform: lighting.FrameUniform = undefined;
        @memcpy(std.mem.asBytes(&uniform), mapped[0..@sizeOf(lighting.FrameUniform)]);
        fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
        try fx.renderer.recordFrame(cmd, frame, false);
        try cmd.submit();
        try fx.device.endFrame();
        try testing.expectEqual(@as(f32, 20), uniform.ambient[3]);
        const fit = fx.renderer.shadow_fit.?;
        const tiles = fx.renderer.shadowTiles();
        try testing.expectEqual(@as(usize, 2 + 1 + 6), tiles.len);
        for (tiles, 0..) |tile, t| {
            const lights = [_]Light{ sun, spot, point };
            const light = lights[tile.light];
            const expected: f32 = switch (tile.kind) {
                .cascade => lighting.orthographicPenumbraScale(light.source_radius, fit.fits[tile.index].max_z - fit.fits[tile.index].min_z, fit.fits[tile.index].texel),
                .spot => lighting.perspectivePenumbraScale(light.source_radius, lighting.widenedTangent(@tan(light.outer_cone), tile.tile.side, 20), tile.tile.side, 0.05, light.range),
                .face => lighting.perspectivePenumbraScale(light.source_radius, lighting.widenedTangent(1, tile.tile.side, 20), tile.tile.side, 0.05, light.range),
            };
            try testing.expectEqual(expected, uniform.shadow_tile_parameters[t][2]);
            if (size == 0) try testing.expectEqual(@as(f32, 0), uniform.shadow_tile_parameters[t][2]) else try testing.expect(uniform.shadow_tile_parameters[t][2] > 0);
        }
        if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    }
}

test "a penumbra widens with the gap between caster and receiver as the oracle's does, from M39's 1.5 texels, and radius 0 is M39's filter" {
    if (rhi.backend == .null) return;
    // A 0.9 m spot 6 m before a wall, looking straight at it, and a plate whose right edge
    // throws its shadow's edge to x = 1.5 m on the wall, 0.2 m, 1.5 m and 3 m before it. The
    // camera stands 2 m to the right, so it sees the wall past the plate's edge.
    const Case = struct { radius: f32, blocker: f32 };
    const cases = [_]Case{ .{ .radius = 0.9, .blocker = 5.8 }, .{ .radius = 0.9, .blocker = 4.5 }, .{ .radius = 0.9, .blocker = 3 }, .{ .radius = 0, .blocker = 3 } };
    var transitions: [cases.len]u32 = undefined;
    for (cases, 0..) |case, ci| {
        var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_local_min = 256, .shadow_local_max = 256, .shadow_penumbra_max = 32 }, material_test_size);
        defer fx.deinit();
        const quad = try litQuad(&fx.renderer, 0);
        const surface: lighting.Surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.7 };
        const wall = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.6, 0.3, 0.1, 1 }, .roughness = 0.7, .casts_shadow = false }, "wall");
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const format = fx.device.capabilities().surface_format;
        const tangent: f32 = @tan(cascade_fov * 0.5);
        const eye = Vec3.init(0, 0, 2);
        const spot: Light = .{ .kind = .spot, .intensity = 60, .range = 10, .inner_cone = 0.45, .outer_cone = 0.5, .casts_shadow = true, .source_radius = case.radius, .world = Mat4.translation(eye) };
        const plate_z = eye.z - case.blocker;
        const plate_x = 1.5 * case.blocker / 6;
        var view = cascadeView(80, false);
        const camera = Vec3.init(2, 0, 0);
        view.camera.position = camera;
        try fx.renderer.begin(view);
        try fx.renderer.addLight(spot);
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(.init(2, 0, -2)).mul(Mat4.scaling(.init(4, 4, 1))) });
        try fx.renderer.drawMesh(.{ .mesh = quad, .material = fx.material, .world = Mat4.translation(.init(plate_x - 3, 0, plate_z + 2)).mul(Mat4.scaling(.init(3, 4, 1))) });
        const bytes = try cascadeReadback(&fx, readback, null);
        const tiles = fx.renderer.shadowTiles();
        try testing.expectEqual(@as(usize, 1), tiles.len);
        try testing.expectEqual(@as(u32, 256), tiles[0].tile.side);
        const atlas = shadowAtlasExtent(fx.renderer.config);
        const width: f32 = @floatFromInt(atlas.width);
        const rect = shadowTileRect(fx.renderer.config, tiles[0].tile);
        const widened = lighting.widenedTangent(@tan(spot.outer_cone), 256, 32);
        const matrix = lighting.tileMatrix(lighting.spotMatrix(spot, 0.05, 10, 256, 32), rect);
        const project = struct {
            fn at(m: Mat4, p: Vec3) [3]f32 {
                const h = m.mulVec4(.{ .x = p.x, .y = p.y, .z = p.z, .w = 1 });
                return .{ h.x / h.w, h.y / h.w, h.z / h.w };
            }
        };
        const edge = project.at(matrix, .init(plate_x, 0, plate_z));
        const scale = lighting.perspectivePenumbraScale(case.radius, widened, 256, 0.05, 10);
        const n = Vec3.init(0, 0, 1);
        const offset = 1.5 * 2 * widened / 256;
        const ambient = fx.renderer.view.ambient;
        const dark = displayTexel(format, lighting.shade(surface, .init(1.5, 0, -4), n, camera, &.{}, ambient, null));
        const lit = displayTexel(format, lighting.shade(surface, .init(1.5, 0, -4), n, camera, &.{spot}, ambient, null));
        try testing.expect(!texelMatches(dark, lit));
        // The receiver's penumbra at the edge, from the plate's own depth: M39's 1.5 texels at
        // 0.2 m, then wider with the gap, as §10's ratio says.
        const at_edge = project.at(matrix, Vec3.init(1.5, 0, -4).add(n.scale(offset * 6)));
        const half = lighting.penumbraWidth(at_edge[2], edge[2], scale, 32);
        if (case.radius != 0 and case.blocker == 5.8) try testing.expectEqual(lighting.penumbra_min, half);
        var count: u32 = 0;
        for (0..material_test_size) |x| {
            const point = Vec3.init(camera.x + ((@as(f32, @floatFromInt(x)) + 0.5) / 16 - 1) * tangent * 4, (1 - 16.5 / 16.0) * tangent * 4, -4);
            // Where the camera sees the plate before the wall, the wall is not the receiver.
            if (plate_z < 0 and camera.x + (point.x - camera.x) * (-plate_z / 4) <= plate_x) continue;
            const axial = eye.z - point.z;
            const q = project.at(matrix, point.add(n.scale(offset * axial)));
            const visibility = edgeVisibility(q, edge[0] * width, edge[2], scale, 32, width, rect[0] + 2 / width, rect[2] - 2 / width);
            var dimmed = spot;
            dimmed.intensity *= visibility;
            const expected = displayTexel(format, lighting.shade(surface, point, n, camera, &.{dimmed}, ambient, null));
            const actual = readTexel(&bytes, x, 16);
            if (!texelMatches(expected, actual)) {
                std.debug.print("case {d} x {d} vis {d:.4} expected {any} actual {any}\n", .{ ci, x, visibility, expected, actual });
            }
            try expectDisplayTexel(expected, actual);
            // In the penumbra: neither this point's own unlit nor its own lit value.
            const own_dark = displayTexel(format, lighting.shade(surface, point, n, camera, &.{}, ambient, null));
            const own_lit = displayTexel(format, lighting.shade(surface, point, n, camera, &.{spot}, ambient, null));
            if (!texelMatches(own_dark, actual) and !texelMatches(own_lit, actual)) count += 1;
        }
        transitions[ci] = count;
    }
    // Wider with the gap, and at contact no wider than M39's filter.
    try testing.expect(transitions[0] < transitions[1] and transitions[1] < transitions[2]);
    try testing.expect(transitions[0] <= transitions[3] + 1);
    try testing.expect(transitions[3] < transitions[2]);
}

fn litBox(renderer: *Renderer) !MeshHandle {
    return litCube(renderer, .init(0, 0, -2.2), 0.4);
}

/// An axis-aligned cube of half-size `half` about `center`, one normal per face.
fn litCube(renderer: *Renderer, center: Vec3, half: f32) !MeshHandle {
    var positions: [24]Vec3 = undefined;
    var normals: [24]Vec3 = undefined;
    var indices: [36]u16 = undefined;
    const axes = [_]Vec3{ .init(0, 0, 1), .init(0, 0, -1), .init(1, 0, 0), .init(-1, 0, 0), .init(0, 1, 0), .init(0, -1, 0) };
    for (axes, 0..) |n, face| {
        const t = if (@abs(n.y) == 1) Vec3.init(1, 0, 0) else Vec3.cross(.init(0, 1, 0), n);
        const b = Vec3.cross(n, t);
        for ([_][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } }, 0..) |corner, i| {
            positions[4 * face + i] = Vec3.add(center, Vec3.scale(Vec3.add(n, Vec3.add(Vec3.scale(t, corner[0]), Vec3.scale(b, corner[1]))), half));
            normals[4 * face + i] = n;
        }
        for ([_]u16{ 0, 1, 2, 0, 2, 3 }, 0..) |index, i| indices[6 * face + i] = @intCast(4 * face + index);
    }
    return renderer.createMesh(.{
        .vertex_count = 24,
        .streams = &.{
            .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
            .{ .semantic = .normal, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&normals) },
        },
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &.{.{ .first_index = 0, .index_count = 36 }},
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "lit reference box");
}

test "lit reference plane and box match CPU dielectric metal emission ambient and exposure" {
    if (rhi.backend == .null) return;
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const plane = try litQuad(&fx.renderer, 0);
        const box = try litBox(&fx.renderer);
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const cases = [_]struct { surface: lighting.Surface, ambient: [3]f32 = .{ 0.2, 0.3, 0.4 }, ev: ?f32 = null, mirror: bool = false }{
            .{ .surface = .{ .base = .{ 0.6, 0.2, 0.1 }, .roughness = 0.7 } },
            .{ .surface = .{ .base = .{ 0.7, 0.5, 0.2 }, .metallic = 1, .roughness = 0.45 } },
            .{ .surface = .{ .base = .{ 0.2, 0.5, 0.7 }, .metallic = 0.4, .roughness = 0.8 }, .mirror = true },
            .{ .surface = .{ .base = .{ 0, 0, 0 }, .emissive = .{ 12, 2, 0.3 } }, .ev = 2 },
            .{ .surface = .{ .base = .{ 0.5, 0.4, 0.3 }, .metallic = 1 }, .ev = -1 },
            .{ .surface = .{ .base = .{ 0, 0, 0 }, .metallic = 1 } },
        };
        const lights = [_]Light{
            .{ .kind = .directional, .color = .{ 1, 0.9, 0.8 }, .intensity = 2, .world = .identity },
            .{ .kind = .point, .color = .{ 0.3, 0.6, 1 }, .intensity = 3, .range = 5, .world = Mat4.translation(.init(0, 0.5, -0.5)) },
            .{ .kind = .spot, .color = .{ 0.7, 0.2, 0.1 }, .intensity = 2, .range = 4, .world = .identity },
        };
        for (cases) |case| {
            const material = try fx.renderer.createMaterial(.{
                .shading = lit_id,
                .base_color = .{ case.surface.base[0], case.surface.base[1], case.surface.base[2], 1 },
                .metallic = case.surface.metallic,
                .roughness = case.surface.roughness,
                .emissive = if (case.surface.emissive[0] != 0) .{ 1, 1.0 / 6.0, 0.025 } else .{ 0, 0, 0 },
                .emissive_strength = 12,
            }, "lit reference");
            defer fx.renderer.destroyMaterial(material);
            var view = testView(material_test_size);
            view.ambient = case.ambient;
            view.exposure_ev100 = case.ev;
            try fx.renderer.begin(view);
            for (lights) |light| try fx.renderer.addLight(light);
            const sign: f32 = if (case.mirror) -1 else 1;
            try fx.renderer.drawMesh(.{ .mesh = plane, .material = material, .world = Mat4.mul(Mat4.translation(.init(0.65, 0, 0)), Mat4.scaling(.init(0.45 * sign, 0.8, 1))) });
            try fx.renderer.drawMesh(.{ .mesh = box, .material = material, .world = Mat4.mul(Mat4.translation(.init(-0.65, 0, 0)), Mat4.scaling(.init(sign, 1, 1))) });
            const frame = try fx.device.beginFrame();
            const cmd = try fx.device.beginCommandBuffer();
            try fx.renderer.prepare(cmd, frame);
            try fx.renderer.recordFrame(cmd, frame, false);
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
            try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
            try cmd.submit();
            try fx.device.endFrame();
            fx.device.waitIdle();
            const bytes = try fx.device.mapBuffer(readback);
            defer fx.device.unmapBuffer(readback);
            for ([_]struct { x: usize, depth: f32 }{ .{ .x = 22, .depth = 2 }, .{ .x = 10, .depth = 1.8 } }) |pixel| {
                const p = Vec3.init(((@as(f32, @floatFromInt(pixel.x)) + 0.5) / 16 - 1) * pixel.depth, -pixel.depth / 32, -pixel.depth);
                const expected = lighting.shade(case.surface, p, .init(0, 0, 1), .zero, &lights, case.ambient, case.ev);
                try expectDisplayTexel(displayTexel(fx.device.capabilities().surface_format, expected), bytes[(16 * material_test_size + pixel.x) * 4 ..][0..4].*);
            }
        }
    }
}

test "lit five texture slots and all fragment variants match effective CPU texels" {
    if (rhi.backend == .null) return;
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const mesh = try litQuad(&fx.renderer, 7);
    const pixels = [_][4]u8{ .{ 180, 120, 60, 255 }, .{ 255, 160, 190, 255 }, .{ 128, 190, 240, 255 }, .{ 70, 0, 0, 255 }, .{ 100, 160, 220, 255 } };
    var textures: [5]TextureHandle = undefined;
    for (pixels, &textures, 0..) |pixel, *texture, i| {
        var bytes = pixel;
        texture.* = try fx.renderer.createTexture(.{ .width = 1, .height = 1, .pixels = &bytes }, .{ .color_space = if (i == 0 or i == 4) .srgb else .linear });
    }
    defer for (textures) |texture| fx.renderer.destroyTexture(texture);
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    const light = Light{ .kind = .directional, .intensity = 2, .world = .identity };
    for ([_]struct { mode: AlphaMode, coverage: f32 }{
        .{ .mode = .@"opaque", .coverage = 1 },
        .{ .mode = .mask, .coverage = 1 },
        .{ .mode = .mask, .coverage = 0.25 },
        .{ .mode = .blend, .coverage = 0.4 },
    }) |alpha_case| for ([_]bool{ false, true }) |mapped| for ([_]bool{ false, true }) |mirror| {
        const alpha = alpha_case.mode;
        const material = try fx.renderer.createMaterial(.{
            .shading = lit_id,
            .base_color = .{ 0.7, 0.8, 0.9, alpha_case.coverage },
            .base_color_texture = textures[0],
            .metallic = 0.6,
            .roughness = 0.9,
            .metallic_roughness_texture = textures[1],
            .normal_texture = if (mapped) textures[2] else .none,
            .normal_scale = 0.7,
            .occlusion_texture = textures[3],
            .occlusion_strength = 0.8,
            .emissive = .{ 0.2, 0.3, 0.4 },
            .emissive_texture = textures[4],
            .emissive_strength = 2,
            .alpha_mode = alpha,
        }, "five slot lit");
        defer fx.renderer.destroyMaterial(material);
        var view = testView(material_test_size);
        view.ambient = .{ 0.3, 0.4, 0.5 };
        try fx.renderer.begin(view);
        try fx.renderer.addLight(light);
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = Mat4.scaling(.init(if (mirror) -1 else 1, 1, 1)) });
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        try fx.renderer.recordFrame(cmd, frame, false);
        try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
        try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
        try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
        try cmd.submit();
        try fx.device.endFrame();
        fx.device.waitIdle();
        var surface: lighting.Surface = .{ .metallic = 0.6 * 190 / 255.0, .roughness = 0.9 * 160 / 255.0, .occlusion = 1 + 0.8 * (70.0 / 255.0 - 1) };
        for (&surface.base, pixels[0][0..3], [_]f32{ 0.7, 0.8, 0.9 }) |*value, byte, factor| value.* = srgbToLinear(byte) * factor;
        for (&surface.emissive, pixels[4][0..3], [_]f32{ 0.2, 0.3, 0.4 }) |*value, byte, factor| value.* = srgbToLinear(byte) * factor * 2;
        const normal: Vec3 = if (mapped) .init((128.0 / 255.0 * 2 - 1) * 0.7 * (if (mirror) @as(f32, -1) else 1), (190.0 / 255.0 * 2 - 1) * 0.7, 240.0 / 255.0 * 2 - 1) else .init(0, 0, 1);
        var expected = lighting.shade(surface, .init(0.0625, -0.0625, -2), normal, .zero, &.{light}, view.ambient, null);
        if (alpha == .blend) for (&expected, view.clear_color[0..3]) |*value, clear| {
            value.* = value.* * 0.4 + clear * 0.6;
        };
        if (alpha == .mask and alpha_case.coverage < 0.5) expected = view.clear_color[0..3].*;
        const bytes = try fx.device.mapBuffer(readback);
        defer fx.device.unmapBuffer(readback);
        try expectDisplayTexel(displayTexel(fx.device.capabilities().surface_format, expected), bytes[(16 * material_test_size + 16) * 4 ..][0..4].*);
    };
}

fn srgbToLinear(byte: u8) f32 {
    const v = @as(f32, @floatFromInt(byte)) / 255;
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

const MaterialCase = enum { mask, blend, mirrored };
const MaterialImage = struct { pixels: [material_test_bytes]u8, format: rhi.TextureFormat };

fn renderMaterialCase(samples: u32, case: MaterialCase) !MaterialImage {
    var fx = try TestFixture.init(samples, material_test_size);
    defer fx.deinit();
    const mesh = try materialQuad(&fx.renderer);

    var texture_pixels = [_]u8{ 255, 0, 0, 0, 0, 255, 0, 255 };
    const texture = try fx.renderer.createTexture(.{ .width = 2, .height = 1, .pixels = &texture_pixels }, .{
        .filter = .nearest,
        .wrap = .clamp,
    });
    defer fx.renderer.destroyTexture(texture);
    const material = switch (case) {
        .mask => try fx.renderer.createMaterial(.{
            .base_color_texture = texture,
            .alpha_mode = .mask,
            .alpha_cutoff = 0.5,
            .double_sided = true,
        }, "mask readback"),
        .blend => try fx.renderer.createMaterial(.{
            .base_color = .{ 1, 0, 0, 0.5 },
            .alpha_mode = .blend,
            .double_sided = true,
        }, "blend readback"),
        .mirrored => try fx.renderer.createMaterial(.{
            .base_color = .{ 0, 1, 0, 1 },
        }, "mirrored readback"),
    };
    defer fx.renderer.destroyMaterial(material);

    const readback = try fx.device.createBuffer(.{
        .label = "material readback",
        .size = material_test_bytes,
        .usage = .{ .copy_dst = true },
        .memory = .readback,
    });
    defer fx.device.destroyBuffer(readback);

    try fx.renderer.begin(.{
        .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 },
        .target_size = .{ .width = material_test_size, .height = material_test_size },
        // Blue, so a discarded fragment is told apart from the black of an unmasked,
        // premultiplied transparent texel.
        .clear_color = .{ 0, 0, 1, 1 },
    });
    try fx.renderer.drawMesh(.{
        .mesh = mesh,
        .material = material,
        .world = if (case == .mirrored) Mat4.scaling(.init(-1, 1, 1)) else .identity,
    });
    const frame = try fx.device.beginFrame();
    var cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{
        .src = frame.surface_texture,
        .size = .{ .width = material_test_size, .height = material_test_size },
        .dst = readback,
    });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();

    var pixels: [material_test_bytes]u8 = undefined;
    const mapped = try fx.device.mapBuffer(readback);
    @memcpy(&pixels, mapped[0..material_test_bytes]);
    fx.device.unmapBuffer(readback);
    return .{ .pixels = pixels, .format = fx.device.capabilities().surface_format };
}

fn materialTexel(image: *const [material_test_bytes]u8, x: usize, y: usize) [4]u8 {
    const offset = (y * material_test_size + x) * 4;
    return image[offset..][0..4].*;
}

fn displayTexel(format: rhi.TextureFormat, linear: [3]f32) [4]u8 {
    const mapped = lighting.toneMap(linear);
    var out: [4]u8 = .{ 0, 0, 0, 255 };
    const srgb = format == .rgba8_unorm_srgb or format == .bgra8_unorm_srgb;
    for (mapped, 0..) |v, i| {
        const encoded = if (!srgb) v else if (v <= 0.0031308) 12.92 * v else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
        out[i] = @intFromFloat(@round(std.math.clamp(encoded, 0, 1) * 255));
    }
    if (format == .bgra8_unorm or format == .bgra8_unorm_srgb) std.mem.swap(u8, &out[0], &out[2]);
    return out;
}

fn texelMatches(expected: [4]u8, actual: [4]u8) bool {
    const tolerance: i16 = if (rhi.backend == .vulkan) 3 else 2;
    for (expected[0..3], actual[0..3]) |e, a| if (@abs(@as(i16, e) - @as(i16, a)) > tolerance) return false;
    return expected[3] == actual[3];
}

fn expectDisplayTexel(expected: [4]u8, actual: [4]u8) !void {
    try testing.expect(texelMatches(expected, actual));
}

test "HDR tone map reads back toe midtones highlights and unexposed unlit output" {
    if (rhi.backend == .null) return;
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const mesh = try testMesh(&fx.renderer, false);
        defer fx.renderer.destroyMesh(mesh);
        const material = try fx.renderer.createMaterial(.{ .base_color = .{ 0.4, 0.2, 0.1, 1 } }, "unexposed unlit");
        defer fx.renderer.destroyMaterial(material);
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const cases = [_]struct { color: [3]f32, ev: ?f32 }{
            .{ .color = .{ 0.04, 0.04, 0.04 }, .ev = null },
            .{ .color = .{ 0.5, 0.3, 0.2 }, .ev = 0 },
            .{ .color = .{ 1, 1, 1 }, .ev = 15 },
            .{ .color = .{ 100, 10, 1 }, .ev = -4 },
        };
        for (cases) |case| {
            var view = testView(material_test_size);
            view.clear_color = .{ case.color[0], case.color[1], case.color[2], 1 };
            view.exposure_ev100 = case.ev;
            try fx.renderer.begin(view);
            try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
            const frame = try fx.device.beginFrame();
            const cmd = try fx.device.beginCommandBuffer();
            try fx.renderer.prepare(cmd, frame);
            try fx.renderer.recordFrame(cmd, frame, false);
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
            try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
            try cmd.submit();
            try fx.device.endFrame();
            fx.device.waitIdle();
            const bytes = try fx.device.mapBuffer(readback);
            defer fx.device.unmapBuffer(readback);
            const format = fx.device.capabilities().surface_format;
            try expectDisplayTexel(displayTexel(format, case.color), bytes[0..4].*);
            const centre = (16 * material_test_size + 16) * 4;
            try expectDisplayTexel(displayTexel(format, .{ 0.4, 0.2, 0.1 }), bytes[centre..][0..4].*);
            // The lower wide part of the triangle must not be flipped into its narrow top.
            const lower = (20 * material_test_size + 21) * 4;
            const upper = (10 * material_test_size + 21) * 4;
            try expectDisplayTexel(displayTexel(format, .{ 0.4, 0.2, 0.1 }), bytes[lower..][0..4].*);
            try expectDisplayTexel(displayTexel(format, case.color), bytes[upper..][0..4].*);
        }
    }
}

/// Renders the tone-map readback's scene (a cleared HDR colour behind an unlit triangle) at four
/// colours and exposures and hashes every byte the surface held. M42 pins it on Metal from tag
/// `m41`'s shader, so a frame naming no tone is M41's frame bit for bit (`tone.md` §3).
fn toneSceneHash(samples: u32, tone: ?ToneHandle, fx: *TestFixture) !u64 {
    const mesh = try testMesh(&fx.renderer, false);
    defer fx.renderer.destroyMesh(mesh);
    const material = try fx.renderer.createMaterial(.{ .base_color = .{ 0.4, 0.2, 0.1, 1 } }, "unexposed unlit");
    defer fx.renderer.destroyMaterial(material);
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    _ = samples;
    var hasher = std.hash.Wyhash.init(0);
    const cases = [_]struct { color: [3]f32, ev: ?f32 }{
        .{ .color = .{ 0.04, 0.04, 0.04 }, .ev = null },
        .{ .color = .{ 0.5, 0.3, 0.2 }, .ev = 0 },
        .{ .color = .{ 1, 1, 1 }, .ev = 15 },
        .{ .color = .{ 100, 10, 1 }, .ev = -4 },
    };
    for (cases) |case| {
        var view = testView(material_test_size);
        view.clear_color = .{ case.color[0], case.color[1], case.color[2], 1 };
        view.exposure_ev100 = case.ev;
        view.tone = tone;
        try fx.renderer.begin(view);
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        try fx.renderer.recordFrame(cmd, frame, false);
        try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
        try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
        try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
        try cmd.submit();
        try fx.device.endFrame();
        fx.device.waitIdle();
        const bytes = try fx.device.mapBuffer(readback);
        defer fx.device.unmapBuffer(readback);
        hasher.update(bytes[0..material_test_bytes]);
    }
    return hasher.final();
}

test "a frame naming no tone is tag m41's frame bit for bit on Metal" {
    if (rhi.backend != .metal) return;
    for ([_]struct { samples: u32, hash: u64 }{ .{ .samples = 1, .hash = 0xe1059dc091493fb9 }, .{ .samples = 4, .hash = 0x2f12d08685906bbe } }) |case| {
        var fx = try TestFixture.init(case.samples, material_test_size);
        defer fx.deinit();
        const got = try toneSceneHash(case.samples, null, &fx);
        try testing.expectEqual(case.hash, got);
    }
}

/// A texel of already-toned linear output as the surface stores it.
fn displayToned(format: rhi.TextureFormat, toned: [3]f32) [4]u8 {
    var out: [4]u8 = .{ 0, 0, 0, 255 };
    const srgb = format == .rgba8_unorm_srgb or format == .bgra8_unorm_srgb;
    for (toned, 0..) |v, i| {
        const encoded = if (srgb) tone_mod.srgbEncode(v) else std.math.clamp(v, 0, 1);
        out[i] = @intFromFloat(@round(encoded * 255));
    }
    if (format == .bgra8_unorm or format == .bgra8_unorm_srgb) std.mem.swap(u8, &out[0], &out[2]);
    return out;
}

fn toneTestLut(c: [3]f32) [3]f32 {
    return .{ @min(c[0] * 1.1, 1), c[1] * c[1], 0.2 + 0.6 * c[2] };
}

fn makeTestLut(gpa: Allocator, size: u32) !asset.color_lut.ColorLut {
    const rgb = try gpa.alloc([3]f32, @as(usize, size) * size * size);
    defer gpa.free(rgb);
    const top: f32 = @floatFromInt(size - 1);
    for (rgb, 0..) |*e, i| e.* = toneTestLut(.{
        @as(f32, @floatFromInt(i % size)) / top,
        @as(f32, @floatFromInt((i / size) % size)) / top,
        @as(f32, @floatFromInt(i / (size * size))) / top,
    });
    const bytes = try asset.color_lut.write(gpa, size, rgb);
    defer gpa.free(bytes);
    return asset.color_lut.read(gpa, bytes);
}

test "each curve, the grade and the table read back as their CPU references at 1x and 4x" {
    if (rhi.backend == .null) return;
    var lut = try makeTestLut(testing.allocator, 17);
    defer lut.deinit(testing.allocator);
    const graded = tone_mod.fold(.{ .temperature = 3200, .tint = 0.2, .contrast = 1.2, .saturation = 0.8, .slope = .{ 1.1, 1, 0.9 }, .offset = .{ 0.01, 0, -0.01 }, .power = .{ 1, 1.1, 0.9 } });
    const descs = [_]ToneDesc{
        .{ .curve = .agx },
        .{ .curve = .neutral, .grade = graded },
        .{ .curve = .agx, .grade = graded, .lut = &lut },
        .{ .curve = .neutral, .lut = &lut },
    };
    const colors = [_][3]f32{ .{ 0.01, 0.01, 0.01 }, .{ 0.18, 0.18, 0.18 }, .{ 0.5, 0.3, 0.2 }, .{ 2, 1, 0.5 }, .{ 16, 0, 0 }, .{ 100, 10, 1 } };
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const format = fx.device.capabilities().surface_format;
        for (descs) |desc| {
            const handle = try fx.renderer.createTone(desc);
            defer fx.renderer.destroyTone(handle);
            for (colors) |color| {
                var view = testView(material_test_size);
                view.clear_color = .{ color[0], color[1], color[2], 1 };
                view.tone = handle;
                try fx.renderer.begin(view);
                const frame = try fx.device.beginFrame();
                const cmd = try fx.device.beginCommandBuffer();
                try fx.renderer.prepare(cmd, frame);
                try fx.renderer.recordFrame(cmd, frame, false);
                try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
                try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
                try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
                try cmd.submit();
                try fx.device.endFrame();
                fx.device.waitIdle();
                const bytes = try fx.device.mapBuffer(readback);
                defer fx.device.unmapBuffer(readback);
                const expected = displayToned(format, tone_mod.tonePixel(desc.curve, desc.grade, if (desc.lut) |l| l.* else null, color));
                if (!texelMatches(expected, bytes[0..4].*)) {
                    std.debug.print("tone readback: curve {s} grade {} lut {} colour {any}: expected {any}, read {any}\n", .{ @tagName(desc.curve), desc.grade != null, desc.lut != null, color, expected, bytes[0..4].* });
                    return error.TestUnexpectedResult;
                }
            }
        }
    }
}

test "a tone with no grade and no table draws the no-tone frame bit for bit" {
    if (rhi.backend != .metal) return;
    for ([_]struct { samples: u32, hash: u64 }{ .{ .samples = 1, .hash = 0xe1059dc091493fb9 }, .{ .samples = 4, .hash = 0x2f12d08685906bbe } }) |case| {
        var fx = try TestFixture.init(case.samples, material_test_size);
        defer fx.deinit();
        const plain = try fx.renderer.createTone(.{});
        defer fx.renderer.destroyTone(plain);
        try testing.expectEqual(case.hash, try toneSceneHash(case.samples, plain, &fx));
    }
}

/// A square image, black but for a `block`-sided square of `value` just short of its centre.
fn bloomTestImage(gpa: Allocator, size: u32, block: u32, value: [3]f32) !tone_mod.Image {
    const image = try tone_mod.Image.init(gpa, size, size);
    const start = size / 2 - 4;
    for (0..block) |dy| for (0..block) |dx| {
        image.texels[(start + dy) * size + start + dx] = value;
    };
    return image;
}

/// Runs a chain over `source` on the GPU and reads its level 1 back, divided by the level count
/// as the tone pass divides it: what `tone.bloomChain` answers.
fn gpuBloom(fx: *TestFixture, source: tone_mod.Image, radius: f32, karis: bool) !tone_mod.Image {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, source.texels.len * 8);
    defer gpa.free(bytes);
    for (source.texels, 0..) |t, i| {
        const texel = [4]f16{ @floatCast(t[0]), @floatCast(t[1]), @floatCast(t[2]), 1 };
        @memcpy(bytes[i * 8 ..][0..8], std.mem.asBytes(&texel));
    }
    const texture = try createTexture2d(fx.device, "bloom test source", source.width, source.height, bytes);
    defer fx.device.destroyTexture(texture);
    var chain = try BloomChain.init(fx.device, fx.renderer.tone_layout, fx.renderer.bloom_up_layout, fx.renderer.bloom_sampler, texture, .{ .width = source.width, .height = source.height });
    defer chain.deinit(fx.device);
    const size = chain.levelSize(0);
    const readback = try fx.device.createBuffer(.{ .size = @as(u64, size.width) * size.height * 8, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.recordBloom(cmd, &chain, radius, karis);
    try cmd.textureBarrier(&.{.{ .texture = chain.resultTexture(), .from = .shader_read, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = chain.resultTexture(), .size = .{ .width = size.width, .height = size.height }, .dst = readback });
    try cmd.submit();
    fx.device.waitIdle();
    const out = try tone_mod.Image.init(gpa, size.width, size.height);
    const mapped = try fx.device.mapBuffer(readback);
    defer fx.device.unmapBuffer(readback);
    const inverse = 1 / @as(f32, @floatFromInt(chain.count));
    for (out.texels, 0..) |*t, i| {
        const texel = std.mem.bytesAsValue([4]f16, mapped[i * 8 ..][0..8]).*;
        t.* = .{ @as(f32, texel[0]) * inverse, @as(f32, texel[1]) * inverse, @as(f32, texel[2]) * inverse };
    }
    return out;
}

test "the bloom chain reads back as its CPU reference: it spreads, keeps its energy and bounds a firefly" {
    if (rhi.backend == .null) return;
    const gpa = testing.allocator;
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const cases = [_]struct { block: u32, value: [3]f32, radius: f32, karis: bool }{
        .{ .block = 1, .value = .{ 8, 4, 2 }, .radius = 1, .karis = false },
        .{ .block = 4, .value = .{ 8, 4, 2 }, .radius = 0.5, .karis = false },
        .{ .block = 4, .value = .{ 2, 2, 2 }, .radius = 2.5, .karis = true },
        .{ .block = 1, .value = .{ 10000, 10000, 10000 }, .radius = 1, .karis = true },
    };
    for (cases) |case| {
        const source = try bloomTestImage(gpa, 128, case.block, case.value);
        defer source.deinit(gpa);
        const expected = (try tone_mod.bloomChain(gpa, source, case.radius, case.karis)).?;
        defer expected.deinit(gpa);
        const got = try gpuBloom(&fx, source, case.radius, case.karis);
        defer got.deinit(gpa);
        var peak: f32 = 0;
        for (expected.texels) |t| peak = @max(peak, t[0]);
        for (expected.texels, got.texels, 0..) |e, g, i| for (e, g) |ev, gv| {
            if (@abs(ev - gv) > 2e-3 * peak + 1e-2 * @abs(ev)) {
                std.debug.print("bloom readback: case {any} texel {d}: expected {d}, read {d}\n", .{ case, i, ev, gv });
                return error.TestUnexpectedResult;
            }
        };
        if (!case.karis) try testing.expectApproxEqRel(@as(f64, 1), got.energy(4) / source.energy(1), 0.01);
        // The glow reaches sixteen of the frame's texels from the square.
        try testing.expect(got.at(30 + 8, 30)[0] > 0);
        if (case.value[0] == 10000) try testing.expect(peak < 0.25);
    }
}

test "a bloom tone mixes its chain into the frame: a uniform frame is unchanged, an edge glows" {
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const handle = try fx.renderer.createTone(.{ .bloom = .{ .strength = 0.5, .radius = 1 } });
        defer fx.renderer.destroyTone(handle);
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const format = fx.device.capabilities().surface_format;
        for ([_][3]f32{ .{ 0.18, 0.18, 0.18 }, .{ 2, 1, 0.5 } }) |color| {
            var view = testView(material_test_size);
            view.clear_color = .{ color[0], color[1], color[2], 1 };
            view.tone = handle;
            try fx.renderer.begin(view);
            const frame = try fx.device.beginFrame();
            const cmd = try fx.device.beginCommandBuffer();
            try fx.renderer.prepare(cmd, frame);
            try fx.renderer.recordFrame(cmd, frame, false);
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
            try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
            try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
            try cmd.submit();
            try fx.device.endFrame();
            fx.device.waitIdle();
            // Made with the target on the first frame that blooms: 16 and 8 texels a side.
            try testing.expectEqual(@as(u32, 2), fx.renderer.bloom.count);
            if (rhi.backend == .null) continue;
            const bytes = try fx.device.mapBuffer(readback);
            defer fx.device.unmapBuffer(readback);
            const expected = displayToned(format, tone_mod.tonePixel(.neutral, null, null, tone_mod.bloomMix(color, color, 0.5)));
            for ([_]usize{ 0, 16 * material_test_size + 16, material_test_size * material_test_size - 1 }) |at| {
                try testing.expect(texelMatches(expected, bytes[at * 4 ..][0..4].*));
            }
        }
        // A new size drops the chain, and the next frame that blooms remakes it for that size.
        try fx.renderer.ensureTargets(.{ .width = 64, .height = 64 });
        try testing.expectEqual(@as(u32, 0), fx.renderer.bloom.count);
        if (rhi.backend == .metal) {
            const glowing = try toneSceneHash(samples, handle, &fx);
            try testing.expectEqual(@as(u32, 2), fx.renderer.bloom.count);
            try testing.expect(glowing != try toneSceneHash(samples, null, &fx));
        }
    }
}

test "a target too small for one bloom level draws its tone without bloom" {
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const handle = try fx.renderer.createTone(.{ .bloom = .{ .strength = 0.5 } });
    defer fx.renderer.destroyTone(handle);
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    var view = testView(12);
    view.clear_color = .{ 0.5, 0.3, 0.2, 1 };
    view.tone = handle;
    try fx.renderer.begin(view);
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();
    try testing.expectEqual(@as(u32, 0), fx.renderer.bloom.count);
    if (rhi.backend == .null) return;
    const bytes = try fx.device.mapBuffer(readback);
    defer fx.device.unmapBuffer(readback);
    const expected = displayToned(fx.device.capabilities().surface_format, tone_mod.tonePixel(.neutral, null, null, .{ 0.5, 0.3, 0.2 }));
    try testing.expect(texelMatches(expected, bytes[(5 * material_test_size + 5) * 4 ..][0..4].*));
}

/// A sky the same in every direction: a gradient whose three colours are one white.
fn uniformSky(gpa: Allocator) !asset.environment.Prefiltered {
    const white: asset.environment.Colour = .{ .rgb = .{ 1, 1, 1 }, .l = 1 };
    return asset.environment.prefilter(gpa, .{ .source = .{ .gradient = .{ .zenith = white, .horizon = white, .ground = white, .sharpness = 1 } }, .size = 16 }, &.{});
}

test "a measuring tone reads a uniform frame's luminance back within 1%, two frames after it is drawn" {
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        var sky = try uniformSky(testing.allocator);
        defer sky.deinit(testing.allocator);
        const environment = try fx.renderer.createEnvironment(null);
        defer fx.renderer.destroyEnvironment(environment);
        try fx.renderer.writeEnvironment(environment, &sky, "uniform sky");
        const radiance = sky.sample(.{ 0, 1, 0 }, 0);
        const unit = tone_mod.luma[0] * radiance[0] + tone_mod.luma[1] * radiance[1] + tone_mod.luma[2] * radiance[2];
        const tone = try fx.renderer.createTone(.{ .name = .fromString("test:tones.metered"), .curve = .agx, .metering = .{} });
        defer fx.renderer.destroyTone(tone);
        try testing.expect(fx.renderer.measurement() == null);
        // Three luminances a hundredfold apart, each drawn at its own exposure, so the
        // measurement is right only if it divides by the scale its own frame used.
        for ([_]struct { intensity: f32, ev: f32 }{ .{ .intensity = 1, .ev = 0 }, .{ .intensity = 100, .ev = 6 }, .{ .intensity = 10000, .ev = 12 } }) |case| {
            var first: u64 = 0;
            for (0..4) |n| {
                var view = testView(material_test_size);
                view.environment = environment;
                view.environment_intensity = case.intensity;
                view.exposure_ev100 = case.ev;
                view.tone = tone;
                try fx.renderer.begin(view);
                const frame = try fx.device.beginFrame();
                if (n == 0) first = frame.index;
                const cmd = try fx.device.beginCommandBuffer();
                try fx.renderer.prepare(cmd, frame);
                const m = fx.renderer.measurement();
                if (n >= 2) {
                    // With two frames in flight, a frame's copy is read when its slot returns.
                    try testing.expectEqual(first + n - 2, m.?.frame);
                    if (rhi.backend != .null) try testing.expectApproxEqRel(unit * case.intensity, m.?.luminance(), 0.01);
                } else if (m) |earlier| try testing.expect(earlier.frame < first);
                try fx.renderer.recordFrame(cmd, frame, false);
                try cmd.submit();
                try fx.device.endFrame();
                fx.device.waitIdle();
                const stats = fx.renderer.frameStats();
                try testing.expectEqual(core.ContentId.fromString("test:tones.metered"), stats.tone.?);
                try testing.expectEqual(asset.tone.Curve.agx, stats.curve.?);
                try testing.expectEqual(case.ev, stats.exposure_ev100.?);
                // Only measuring: the chain down to level 1, which is 16 texels wide here.
                try testing.expectEqual(@as(u32, 1), stats.bloom_levels);
                if (n >= 2) try testing.expectEqual(@as(u64, 2), stats.measurement_age.?);
            }
        }
        if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    }
}

test "a frame that does not measure leaves the measurement standing and makes no chain" {
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const plain = try fx.renderer.createTone(.{});
    defer fx.renderer.destroyTone(plain);
    for ([_]?ToneHandle{ null, plain }) |tone| {
        var view = testView(material_test_size);
        view.tone = tone;
        try fx.renderer.begin(view);
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        try fx.renderer.recordFrame(cmd, frame, false);
        try cmd.submit();
        try fx.device.endFrame();
        fx.device.waitIdle();
        try testing.expect(fx.renderer.measurement() == null);
        try testing.expectEqual(@as(u32, 0), fx.renderer.bloom.count);
        const stats = fx.renderer.frameStats();
        try testing.expectEqual(@as(u32, 0), stats.bloom_levels);
        try testing.expectEqual(tone != null, stats.curve != null);
        try testing.expect(stats.tone == null and stats.measured_luminance == null);
    }
}

test "a tone refuses metering outside its record's ranges" {
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    for ([_]tone_mod.Metering{
        .{ .low_percent = 60, .high_percent = 50 },
        .{ .low_percent = -1 },
        .{ .high_percent = 101 },
        .{ .low_percent = std.math.nan(f32) },
        .{ .centre_weight = 1.5 },
    }) |metering| try testing.expectError(error.InvalidTone, fx.renderer.createTone(.{ .metering = metering }));
}

test "a tone whose bloom has no strength draws the no-tone frame bit for bit and makes no chain" {
    if (rhi.backend != .metal) return;
    for ([_]struct { samples: u32, hash: u64 }{ .{ .samples = 1, .hash = 0xe1059dc091493fb9 }, .{ .samples = 4, .hash = 0x2f12d08685906bbe } }) |case| {
        var fx = try TestFixture.init(case.samples, material_test_size);
        defer fx.deinit();
        const dark = try fx.renderer.createTone(.{ .bloom = .{ .strength = 0, .radius = 2 } });
        defer fx.renderer.destroyTone(dark);
        try testing.expectEqual(case.hash, try toneSceneHash(case.samples, dark, &fx));
        try testing.expectEqual(@as(u32, 0), fx.renderer.bloom.count);
    }
}

test "a tone refuses a bloom outside its record's ranges" {
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    for ([_]asset.tone.Bloom{
        .{ .strength = -0.1 },
        .{ .strength = 1.5 },
        .{ .strength = std.math.nan(f32) },
        .{ .radius = 0.1 },
        .{ .radius = 5 },
        .{ .radius = std.math.inf(f32) },
    }) |bloom| try testing.expectError(error.InvalidTone, fx.renderer.createTone(.{ .bloom = bloom }));
    const fine = try fx.renderer.createTone(.{ .bloom = .{ .strength = 1, .radius = 4 } });
    fx.renderer.destroyTone(fine);
}

test "a tone refuses a bad grade, a bad table, a stale handle and the submission window" {
    var fx = try TestFixture.init(1, 8);
    defer fx.deinit();
    var bad = tone_mod.Folded.identity;
    bad.contrast = std.math.nan(f32);
    try testing.expectError(error.InvalidTone, fx.renderer.createTone(.{ .grade = bad }));
    bad = tone_mod.Folded.identity;
    bad.power = .{ 1, 0, 1 };
    try testing.expectError(error.InvalidTone, fx.renderer.createTone(.{ .grade = bad }));
    var texels = [_]u16{0} ** 8;
    const tiny: asset.color_lut.ColorLut = .{ .size = 1, .texels = &texels };
    try testing.expectError(error.InvalidTone, fx.renderer.createTone(.{ .lut = &tiny }));
    const short: asset.color_lut.ColorLut = .{ .size = 2, .texels = &texels };
    try testing.expectError(error.InvalidTone, fx.renderer.createTone(.{ .lut = &short }));

    const handle = try fx.renderer.createTone(.{ .curve = .agx });
    try testing.expect(fx.renderer.toneLive(handle));
    var view = testView(8);
    view.tone = handle;
    try fx.renderer.begin(view);
    // Inside the window: refused to make, doomed rather than freed, and still drawn.
    try testing.expectError(error.InFrame, fx.renderer.createTone(.{}));
    fx.renderer.destroyTone(handle);
    try testing.expect(!fx.renderer.toneLive(handle));
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.submit();
    try fx.device.endFrame();
    try testing.expectError(error.InvalidTone, fx.renderer.begin(view));
}

test "the table's strip puts slice b's row g at texels (r + size b, g)" {
    var lut = try makeTestLut(testing.allocator, 3);
    defer lut.deinit(testing.allocator);
    const strip = try lutStripBytes(testing.allocator, lut);
    defer testing.allocator.free(strip);
    for (0..3) |b| for (0..3) |g| for (0..3) |r| {
        const at = (g * 9 + b * 3 + r) * 8;
        const want = lut.texels[((b * 3 + g) * 3 + r) * 4 ..][0..4];
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(want), strip[at..][0..8]);
    };
    // The bloom lane fills the 128 bytes every backend guarantees (`rhi.max_inline_constant_bytes`).
    try testing.expectEqual(@as(usize, rhi.max_inline_constant_bytes), @sizeOf(ToneConstants));
    try testing.expectEqual(@as(usize, 96), @offsetOf(ToneConstants, "mode"));
    try testing.expectEqual(@as(usize, 112), @offsetOf(ToneConstants, "bloom"));
    try testing.expectEqual(@as(f32, 0.3), toneConstants(.{ .bloom = .{ .strength = 0.3 } }).bloom[0]);
    try testing.expectEqual(@as(usize, 16), @sizeOf(BloomConstants));
    const constants = toneConstants(.{ .curve = .agx, .grade = tone_mod.Folded.identity, .lut = &lut });
    try testing.expectEqual([4]u32{ 1, 1, 3, 0 }, constants.mode);
    try testing.expectEqual(@as(f32, 1), constants.white_balance[0][3]);
    try testing.expectEqual(ToneConstants.none, toneConstants(.{}));
}

test "draw constants pin the world and cofactor columns including singular transforms" {
    try testing.expectEqual(@as(usize, 112), @sizeOf(DrawConstants));
    try testing.expectEqual(@as(usize, 64), @offsetOf(DrawConstants, "cofactor"));
    const reflected = drawConstants(Mat4.scaling(.init(-2, 3, 4)));
    try testing.expectEqual([3][4]f32{ .{ 12, 0, 0, 0 }, .{ 0, -8, 0, 0 }, .{ 0, 0, -6, 0 } }, reflected.cofactor);
    const singular = drawConstants(Mat4.scaling(.init(0, 3, 4)));
    try testing.expectEqual(@as(f32, 12), singular.cofactor[0][0]);
    for (singular.cofactor) |column| for (column) |v| try testing.expect(std.math.isFinite(v));
}

fn initAllocationProof(gpa: Allocator) !void {
    const device = try rhi.Device.init(testing.allocator, .{});
    defer device.deinit();
    var renderer = try Renderer.init(gpa, device, .{});
    defer renderer.deinit();
}

test "renderer construction releases resources at every allocator failure" {
    if (rhi.backend != .null) return;
    try testing.checkAllAllocationFailures(testing.allocator, initAllocationProof, .{});
}

test "an HDR target rebuild failure preserves the live targets and group" {
    if (rhi.backend != .null) return;
    var fx = try TestFixture.init(4, 32);
    defer fx.deinit();
    try fx.renderer.ensureTargets(.{ .width = 32, .height = 32 });
    const old_hdr = fx.renderer.hdr_target;
    const old_color = fx.renderer.color_target;
    const old_depth = fx.renderer.depth_target;
    const old_group = fx.renderer.tone_group;
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    fx.device.gpa = failing.allocator();
    defer fx.device.gpa = testing.allocator;
    try testing.expectError(error.OutOfMemory, fx.renderer.ensureTargets(.{ .width = 64, .height = 64 }));
    try testing.expectEqual(old_hdr, fx.renderer.hdr_target);
    try testing.expectEqual(old_color, fx.renderer.color_target);
    try testing.expectEqual(old_depth, fx.renderer.depth_target);
    try testing.expectEqual(old_group, fx.renderer.tone_group);
    try testing.expectEqual(Extent2D{ .width = 32, .height = 32 }, fx.renderer.target_size);
}

test "textured mask blend and mirrored winding read back at 1x and 4x" {
    if (rhi.backend == .null) return;
    for ([_]u32{ 1, 4 }) |samples| {
        const masked = try renderMaterialCase(samples, .mask);
        const clear = displayTexel(masked.format, .{ 0, 0, 1 });
        const green = displayTexel(masked.format, .{ 0, 1, 0 });
        try expectDisplayTexel(clear, materialTexel(&masked.pixels, 12, 16));
        try expectDisplayTexel(green, materialTexel(&masked.pixels, 20, 16));
        // At 1x a cutout has no edge blend: every pixel is the clear colour or the texel.
        if (samples == 1) for (0..material_test_size) |y| for (0..material_test_size) |x| {
            const texel = materialTexel(&masked.pixels, x, y);
            try testing.expect(texelMatches(clear, texel) or texelMatches(green, texel));
        };

        const blended = try renderMaterialCase(samples, .blend);
        const pixel = materialTexel(&blended.pixels, 16, 16);
        try expectDisplayTexel(displayTexel(blended.format, .{ 0.5, 0, 0.5 }), pixel);

        const mirrored = try renderMaterialCase(samples, .mirrored);
        try expectDisplayTexel(green, materialTexel(&mirrored.pixels, 16, 16));
        try expectDisplayTexel(clear, materialTexel(&mirrored.pixels, 1, 1));
    }
}

const grazing_size = 64;
const grazing_bytes = grazing_size * grazing_size * 4;

/// A floor running away from the camera, textured with 2-texel stripes across it, read back
/// at the given anisotropy (`meshes.md` §13). Between 2.7 and 8 m away a pixel covers about
/// one texel across the stripes and four along the floor.
fn renderGrazing(max_anisotropy: u8) ![grazing_bytes]u8 {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1, .max_anisotropy = max_anisotropy }, grazing_size);
    defer fx.deinit();
    const positions = [_]Vec3{ .init(-8, -1, -0.5), .init(8, -1, -0.5), .init(8, -1, -40), .init(-8, -1, -40) };
    // Two repeats over 16 m across (8 texels a metre), and 8 texels a metre along.
    const uvs = [_][2]f32{ .{ 0, 0.5 / 8.0 }, .{ 2, 0.5 / 8.0 }, .{ 2, 40.0 / 8.0 }, .{ 0, 40.0 / 8.0 } };
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 6 }};
    const streams = [_]asset.MeshStream{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
        .{ .semantic = .uv0, .format = .float32x2, .bytes = std.mem.sliceAsBytes(&uvs) },
    };
    const mesh = try fx.renderer.createMesh(.{
        .vertex_count = positions.len,
        .streams = &streams,
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "grazing floor");
    var stripes: [64 * 64 * 4]u8 = undefined;
    for (0..64) |y| for (0..64) |x| {
        const v: u8 = if ((x / 2) % 2 == 0) 255 else 0;
        stripes[(y * 64 + x) * 4 ..][0..4].* = .{ v, v, v, 255 };
    };
    const texture = try fx.renderer.createTexture(.{ .width = 64, .height = 64, .pixels = &stripes }, .{
        .filter = .linear,
        .mipmaps = true,
        .wrap = .repeat,
    });
    defer fx.renderer.destroyTexture(texture);
    const material = try fx.renderer.createMaterial(.{ .base_color_texture = texture, .double_sided = true }, "grazing stripes");
    defer fx.renderer.destroyMaterial(material);
    const readback = try fx.device.createBuffer(.{ .label = "grazing readback", .size = grazing_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);

    try fx.renderer.begin(.{
        .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 100 },
        .target_size = .{ .width = grazing_size, .height = grazing_size },
        .clear_color = .{ 0, 0, 0, 1 },
    });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
    const frame = try fx.device.beginFrame();
    var cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = grazing_size, .height = grazing_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();
    var pixels: [grazing_bytes]u8 = undefined;
    const mapped = try fx.device.mapBuffer(readback);
    @memcpy(&pixels, mapped[0..grazing_bytes]);
    fx.device.unmapBuffer(readback);
    return pixels;
}

/// The summed difference between neighbouring pixels' first channel, across rows 36 to 44:
/// the floor 8 to 2.7 m away, where the stripes are what changes along a row.
fn grazingContrast(pixels: *const [grazing_bytes]u8) u32 {
    var total: u32 = 0;
    for (36..45) |y| for (1..grazing_size) |x| {
        const a: i32 = pixels[(y * grazing_size + x) * 4];
        const b: i32 = pixels[(y * grazing_size + x - 1) * 4];
        total += @abs(a - b);
    };
    return total;
}

test "anisotropic filtering keeps a grazing floor's stripes that isotropic filtering blurs away" {
    if (rhi.backend == .null) return;
    const isotropic = try renderGrazing(1);
    const anisotropic = try renderGrazing(16);
    const flat = grazingContrast(&isotropic);
    const sharp = grazingContrast(&anisotropic);
    std.log.scoped(.render3d).info("grazing stripe contrast: isotropic {d}, anisotropic {d}", .{ flat, sharp });
    try testing.expect(sharp > flat * 2);
}

const crossing_size = 64;
const crossing_bytes = crossing_size * crossing_size * 4;

fn crossingMesh(renderer: *Renderer, red: bool) !MeshHandle {
    // fov=90, aspect=1: x/y multiplied by distance project exactly to these NDC edges.
    // The two depth planes cross at x=32.3 px, away from the pixel centre and every 4x
    // sample position. No sample tie can make submission order observable.
    const left_distance: f32 = if (red) 1.0 else 3.0;
    const right_distance: f32 = if (red) 3.0 else 1.01296;
    const positions = [_]Vec3{
        .init(-left_distance, -left_distance, -left_distance),
        .init(right_distance, -right_distance, -right_distance),
        .init(right_distance, right_distance, -right_distance),
        .init(-left_distance, left_distance, -left_distance),
    };
    const rgba = if (red) [4]u8{ 255, 0, 0, 255 } else [4]u8{ 0, 0, 255, 255 };
    const colors = [_][4]u8{ rgba, rgba, rgba, rgba };
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 6 }};
    const streams = [_]asset.MeshStream{
        .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
        .{ .semantic = .color, .format = .unorm8x4, .bytes = std.mem.sliceAsBytes(&colors) },
    };
    return renderer.createMesh(.{
        .vertex_count = positions.len,
        .streams = &streams,
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, if (red) "red crossing quad" else "blue crossing quad");
}

const CrossingImage = struct {
    pixels: [crossing_bytes]u8,
    format: rhi.TextureFormat,
};

fn renderCrossing(samples: u32, red_first: bool) !CrossingImage {
    var fx = try TestFixture.init(samples, crossing_size);
    defer fx.deinit();
    const red = try crossingMesh(&fx.renderer, true);
    const blue = try crossingMesh(&fx.renderer, false);
    const readback = try fx.device.createBuffer(.{
        .label = "render3d crossing readback",
        .size = crossing_bytes,
        .usage = .{ .copy_dst = true },
        .memory = .readback,
    });
    defer fx.device.destroyBuffer(readback);

    try fx.renderer.begin(.{
        .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 },
        .target_size = .{ .width = crossing_size, .height = crossing_size },
    });
    const order = if (red_first) [2]MeshHandle{ red, blue } else [2]MeshHandle{ blue, red };
    for (order) |mesh| try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });

    const frame = try fx.device.beginFrame();
    var cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{
        .texture = frame.surface_texture,
        .from = .present,
        .to = .copy_src,
    }});
    try cmd.copyTextureToBuffer(.{
        .src = frame.surface_texture,
        .size = .{ .width = crossing_size, .height = crossing_size },
        .dst = readback,
    });
    try cmd.textureBarrier(&.{.{
        .texture = frame.surface_texture,
        .from = .copy_src,
        .to = .present,
    }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();

    var result: [crossing_bytes]u8 = undefined;
    const mapped = try fx.device.mapBuffer(readback);
    @memcpy(&result, mapped[0..crossing_bytes]);
    fx.device.unmapBuffer(readback);
    return .{ .pixels = result, .format = fx.device.capabilities().surface_format };
}

fn crossingTexel(image: *const [crossing_bytes]u8, x: usize, y: usize) [4]u8 {
    const offset = (y * crossing_size + x) * 4;
    return image[offset..][0..4].*;
}

fn solidTexel(format: rhi.TextureFormat, red: bool) [4]u8 {
    return displayTexel(format, if (red) .{ 1, 0, 0 } else .{ 0, 0, 1 });
}

test "depth decides the crossing at 1x and 4x independently of submission order" {
    // The null backend proves the command contract above; pixels are the distinct evidence
    // supplied by Metal here and Vulkan on the Windows qualification target.
    if (rhi.backend == .null) return;

    for ([_]u32{ 1, 4 }) |samples| {
        const red_first = try renderCrossing(samples, true);
        const blue_first = try renderCrossing(samples, false);
        try testing.expectEqual(red_first.format, blue_first.format);
        try testing.expectEqualSlices(u8, &red_first.pixels, &blue_first.pixels);

        const surface_format = red_first.format;
        const red = solidTexel(surface_format, true);
        const blue = solidTexel(surface_format, false);
        for (0..crossing_size) |y| {
            try expectDisplayTexel(red, crossingTexel(&red_first.pixels, 8, y));
            try expectDisplayTexel(blue, crossingTexel(&red_first.pixels, 55, y));
        }

        const crossing = crossingTexel(&red_first.pixels, 32, crossing_size / 2);
        if (samples == 1) {
            try expectDisplayTexel(blue, crossing);
        } else {
            const red_channel: usize = if (surface_format == .bgra8_unorm_srgb) 2 else 0;
            const blue_channel: usize = if (surface_format == .bgra8_unorm_srgb) 0 else 2;
            try testing.expect(crossing[red_channel] > 0 and crossing[red_channel] < 255);
            try testing.expect(crossing[blue_channel] > 0 and crossing[blue_channel] < 255);
            try testing.expectEqual(@as(u8, 255), crossing[3]);
        }
    }
}

test "culling drops only draws wholly outside the frustum, and counts them" {
    for ([_]bool{ true, false }) |cull| {
        var fx = try TestFixture.initConfig(.{ .sample_count = 1, .cull = cull }, 64);
        defer fx.deinit();
        const mesh = try testMesh(&fx.renderer, true);

        try fx.renderer.begin(testView(64));
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
        // Behind the camera, and far to the left: wholly outside one plane each.
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(0, 0, 10)) });
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(-50, 0, 0)) });
        // Straddling the left plane at z = -2 (x = -2).
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(.init(-2, 0, 0)) });
        try finishTestFrame(&fx);

        const stats = fx.renderer.frameStats();
        if (cull) {
            try testing.expectEqual(@as(u32, 2), stats.culled);
            try testing.expectEqual(@as(u32, 2), stats.draws);
            try testing.expectEqualSlices(u32, &.{ 0, 3 }, fx.renderer.order.items);
        } else {
            try testing.expectEqual(@as(u32, 0), stats.culled);
            try testing.expectEqual(@as(u32, 4), stats.draws);
        }
        if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
    }
}

test "a submesh is culled by its own bounds, not the whole mesh's" {
    var fx = try TestFixture.initConfig(.{ .sample_count = 1 }, 64);
    defer fx.deinit();
    // Two triangles in one mesh: one in front of the camera, one 50 m to its left.
    const positions = [_]Vec3{
        .init(-1, -1, -2),  .init(1, -1, -2),   .init(0, 1, -2),
        .init(-51, -1, -2), .init(-49, -1, -2), .init(-50, 1, -2),
    };
    const indices = [_]u32{ 0, 1, 2, 3, 4, 5 };
    const submeshes = [_]asset.Submesh{ .{ .first_index = 0, .index_count = 3 }, .{ .first_index = 3, .index_count = 3 } };
    var streams = [_]asset.MeshStream{.{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) }};
    const mesh = try fx.renderer.createMesh(.{
        .vertex_count = positions.len,
        .streams = &streams,
        .index_format = .uint32,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "render3d two submeshes");
    const state = fx.renderer.meshes.get(mesh).?;
    try testing.expectEqual(Vec3.init(-1, -1, -2), state.submesh_bounds[0].min);
    try testing.expectEqual(Vec3.init(-49, 1, -2), state.submesh_bounds[1].max);

    try fx.renderer.begin(testView(64));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .submesh = 0, .material = fx.material, .world = .identity });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .submesh = 1, .material = fx.material, .world = .identity });
    try finishTestFrame(&fx);
    const stats = fx.renderer.frameStats();
    try testing.expectEqual(@as(u32, 1), stats.culled);
    try testing.expectEqual(@as(u32, 1), stats.draws);
    try testing.expectEqualSlices(u32, &.{0}, fx.renderer.order.items);
}

test "updating a material keeps its handle, and a refused update changes nothing" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const handle = try fx.renderer.createMaterial(.{ .base_color = .{ 1, 0, 0, 1 } }, "update");
    try fx.renderer.updateMaterial(handle, .{ .base_color = .{ 0, 1, 0, 1 }, .alpha_mode = .blend }, "update");
    try testing.expectEqual(AlphaMode.blend, fx.renderer.materials.getConst(handle).?.desc.alpha_mode);

    var pixels = [_]u8{ 255, 255, 255, 255 };
    const linear = try fx.renderer.createTexture(.{ .width = 1, .height = 1, .pixels = &pixels }, .{ .color_space = .linear });
    const before = fx.renderer.materials.getConst(handle).?.*;
    try testing.expectError(error.WrongColorSpace, fx.renderer.updateMaterial(handle, .{ .base_color_texture = linear }, "update"));
    try testing.expectError(error.InvalidMaterialValue, fx.renderer.updateMaterial(handle, .{ .alpha_cutoff = 2 }, "update"));
    const after = fx.renderer.materials.getConst(handle).?.*;
    try testing.expect(before.group.eql(after.group) and before.uniform.eql(after.uniform));
    try testing.expectEqual(AlphaMode.blend, after.desc.alpha_mode);

    try testing.expectError(error.InvalidMaterial, fx.renderer.updateMaterial(.none, .{}, "update"));
    fx.renderer.destroyMaterial(handle);
    try testing.expect(!fx.renderer.isMaterial(handle));
    try testing.expectError(error.InvalidMaterial, fx.renderer.updateMaterial(handle, .{}, "update"));
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

const cull_size = 32;
const cull_bytes = cull_size * cull_size * 4;

fn renderCullScene(samples: u32, cull: bool) !struct { pixels: [cull_bytes]u8, culled: u32 } {
    var fx = try TestFixture.initConfig(.{ .sample_count = samples, .cull = cull }, cull_size);
    defer fx.deinit();
    const device = fx.device;
    const mesh = try testMesh(&fx.renderer, true);
    const readback = try device.createBuffer(.{
        .label = "cull equivalence readback",
        .size = cull_bytes,
        .usage = .{ .copy_dst = true },
        .memory = .readback,
    });
    defer device.destroyBuffer(readback);

    try fx.renderer.begin(testView(cull_size));
    // Inside, straddling the right edge, and three wholly outside: behind, beyond far, above.
    for ([_]Vec3{ .init(0, 0, 0), .init(2, 0, 0), .init(0, 0, 4), .init(0, 0, -200), .init(0, 40, 0) }) |at| {
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = Mat4.translation(at) });
    }
    const frame = try device.beginFrame();
    var cmd = try device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = cull_size, .height = cull_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try device.endFrame();
    device.waitIdle();

    var pixels: [cull_bytes]u8 = undefined;
    const mapped = try device.mapBuffer(readback);
    @memcpy(&pixels, mapped[0..cull_bytes]);
    device.unmapBuffer(readback);
    return .{ .pixels = pixels, .culled = fx.renderer.frameStats().culled };
}

test "culling changes no pixel: a scene reads back identically with it on and off" {
    if (rhi.backend == .null) return;
    for ([_]u32{ 1, 4 }) |samples| {
        const on = try renderCullScene(samples, true);
        const off = try renderCullScene(samples, false);
        try testing.expectEqual(@as(u32, 3), on.culled);
        try testing.expectEqual(@as(u32, 0), off.culled);
        try testing.expectEqualSlices(u8, &off.pixels, &on.pixels);
        // The straddling draw reached the image: its right half is clipped, not culled.
        const background = on.pixels[0..4];
        var lit: usize = 0;
        for (0..cull_size) |y| {
            const offset = (y * cull_size + cull_size - 2) * 4;
            if (!std.mem.eql(u8, on.pixels[offset..][0..4], background)) lit += 1;
        }
        try testing.expect(lit > 0);
    }
}

test "a staging buffer is reused only once the frame ring has passed its copy, and idle ones are given back" {
    var fx = try TestFixture.init(1, 16);
    defer fx.deinit();
    const r = &fx.renderer;
    const ring: u64 = @intCast(r.slots.len);

    // A copy may read the first until the frame after the next one's slot is waited for.
    const first = try r.reserveStaging("first", 64);
    r.returnStaging(first, true);
    const second = try r.reserveStaging("second", 64);
    try testing.expect(!second.buffer.eql(first.buffer));
    // Never submitted: free at once.
    r.returnStaging(second, false);
    const again = try r.reserveStaging("again", 64);
    try testing.expect(again.buffer.eql(second.buffer));
    r.returnStaging(again, true);

    // One frame short of the ring, neither is free; at it, both are, and the smaller of what
    // fits is taken.
    r.seeFrame(ring);
    const third = try r.reserveStaging("third", 64);
    try testing.expectEqual(@as(usize, 3), r.staging.items.len);
    r.returnStaging(third, false);
    r.seeFrame(ring + 1);
    const reused = try r.reserveStaging("reused", 32);
    try testing.expectEqual(@as(usize, 3), r.staging.items.len);
    try testing.expectEqual(@as(usize, 32), reused.bytes.len);
    r.returnStaging(reused, false);

    // Kept to a byte limit, giving back what would be free last.
    const big = try r.reserveStaging("big", 256);
    r.returnStaging(big, true);
    r.trimStaging(3 * 64);
    try testing.expectEqual(@as(usize, 3), r.staging.items.len);
    for (r.staging.items) |entry| try testing.expect(!entry.buffer.eql(big.buffer));

    // And once no load has reserved for long enough, every idle one goes.
    r.seeFrame(r.last_reservation + staging_idle_frames + 1);
    try testing.expectEqual(@as(usize, 0), r.staging.items.len);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

// -- M28 Step 2: lifetime and the write window (`runtime-geometry.md` §4) -------------

fn whiteTexture(renderer: *Renderer) !TextureHandle {
    var pixels = [_]u8{ 255, 255, 255, 255 };
    return renderer.createTexture(.{ .width = 1, .height = 1, .pixels = &pixels }, .{});
}

test "a texture a material binds outlives its handle until its last material goes" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const texture = try whiteTexture(&fx.renderer);
    const first = try fx.renderer.createMaterial(.{ .base_color_texture = texture }, "first");
    const second = try fx.renderer.createMaterial(.{ .base_color_texture = texture }, "second");
    const live = fx.device.textures.count();

    fx.renderer.destroyTexture(texture);
    // The handle answers nothing at once; the GPU object is still there for both materials.
    try testing.expectError(error.InvalidTexture, fx.renderer.createMaterial(.{ .base_color_texture = texture }, "late"));
    try testing.expectEqual(live, fx.device.textures.count());
    fx.renderer.destroyTexture(texture); // Twice is nothing.
    try testing.expectEqual(live, fx.device.textures.count());

    fx.renderer.destroyMaterial(first);
    try testing.expectEqual(live, fx.device.textures.count());
    // Rebuilt without it, the last binding goes, and the texture with it.
    try fx.renderer.updateMaterial(second, .{}, "second");
    try testing.expectEqual(live - 1, fx.device.textures.count());
    fx.renderer.destroyMaterial(second);
}

test "an unbound texture goes at once, and a refused material counts no binding" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const texture = try whiteTexture(&fx.renderer);
    const live = fx.device.textures.count();
    // Refused after the texture was found: the binding must not have been counted.
    try testing.expectError(error.InvalidMaterialValue, fx.renderer.createMaterial(.{ .base_color_texture = texture, .alpha_cutoff = 2 }, "refused"));
    try testing.expectError(error.WrongColorSpace, fx.renderer.createMaterial(.{ .base_color_texture = fx.renderer.linear_white }, "wrong space"));
    fx.renderer.destroyTexture(texture);
    try testing.expectEqual(live - 1, fx.device.textures.count());
}

test "a material rebuilt onto a texture binds the new one before it lets go of the old" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const texture = try whiteTexture(&fx.renderer);
    const material = try fx.renderer.createMaterial(.{ .base_color_texture = texture }, "material");
    fx.renderer.destroyTexture(texture);
    const live = fx.device.textures.count();
    // The same released texture cannot be named again, so a rebuild onto it is refused and
    // changes nothing: the old binding still holds it.
    try testing.expectError(error.InvalidTexture, fx.renderer.updateMaterial(material, .{ .base_color_texture = texture }, "material"));
    try testing.expectEqual(live, fx.device.textures.count());
    fx.renderer.destroyMaterial(material);
    try testing.expectEqual(live - 1, fx.device.textures.count());
}

test "a mesh and a material destroyed inside the window still record their submitted draw" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, false);
    const material = try fx.renderer.createMaterial(.{}, "doomed");
    const index_buffer = fx.renderer.meshes.getConst(mesh).?.index_buffer;
    const group = fx.renderer.materials.getConst(material).?.group;

    try fx.renderer.begin(testView(32));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
    fx.renderer.destroyMesh(mesh);
    fx.renderer.destroyMaterial(material);
    // No longer drawable, and still present for the draw already submitted.
    try testing.expectError(error.InvalidMesh, fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity }));
    try testing.expectError(error.InvalidMaterial, fx.renderer.drawMesh(.{ .mesh = try testMesh(&fx.renderer, false), .material = material, .world = .identity }));
    try testing.expect(!fx.renderer.isMaterial(material));
    try testing.expectError(error.InvalidMaterial, fx.renderer.updateMaterial(material, .{}, "doomed"));
    // A doomed mesh answers queries as a destroyed one does.
    try testing.expectEqual(@as(?usize, null), fx.renderer.meshJointCount(mesh));
    try testing.expectError(error.InvalidMesh, fx.renderer.validateSkin(mesh, null));
    try testing.expect(fx.device.bind_groups.getConst(group) != null);
    try testing.expect(fx.device.buffers.getConst(index_buffer) != null);
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().draws);
    // Freed when the window closed.
    try testing.expect(fx.device.bind_groups.getConst(group) == null);
    try testing.expect(fx.device.buffers.getConst(index_buffer) == null);
    try testing.expect(fx.renderer.meshes.getConst(mesh) == null);
    try testing.expect(fx.renderer.materials.getConst(material) == null);
    // Destroying them again, now gone, is nothing.
    fx.renderer.destroyMesh(mesh);
    fx.renderer.destroyMaterial(material);
}

test "a destroy outside the window is immediate, and an abandoned frame frees what it doomed" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const material = try fx.renderer.createMaterial(.{}, "now");
    const now_group = fx.renderer.materials.getConst(material).?.group;
    fx.renderer.destroyMaterial(material);
    try testing.expect(fx.device.bind_groups.getConst(now_group) == null);

    const doomed = try fx.renderer.createMaterial(.{}, "abandoned");
    const group = fx.renderer.materials.getConst(doomed).?.group;
    try fx.renderer.begin(testView(32));
    fx.renderer.destroyMaterial(doomed);
    try testing.expect(fx.device.bind_groups.getConst(group) != null);
    // Begun again without recording: nothing will record the first frame's draws.
    try fx.renderer.begin(testView(32));
    try testing.expect(fx.device.bind_groups.getConst(group) == null);
    try finishTestFrame(&fx);
}

test "deinit frees what a frame left doomed" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, false);
    try fx.renderer.begin(testView(32));
    fx.renderer.destroyMesh(mesh);
    // The testing allocator reports anything `deinit` leaves behind.
}

test "uploads are counted into the frame that follows them" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    // The first frame carries the renderer's own defaults; the second carries nothing.
    for ([_]u64{ 3 * 4, 0 }) |want| {
        try fx.renderer.begin(testView(32));
        try finishTestFrame(&fx);
        try testing.expectEqual(want, fx.renderer.frameStats().uploaded_bytes);
    }

    _ = try testMesh(&fx.renderer, true); // 36 + 12 + 6 bytes
    _ = try whiteTexture(&fx.renderer); // 4 bytes
    try fx.renderer.begin(testView(32));
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u64, 36 + 12 + 6 + 4), fx.renderer.frameStats().uploaded_bytes);
    try fx.renderer.begin(testView(32));
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u64, 0), fx.renderer.frameStats().uploaded_bytes);
}

test "destroying a material leaves a texture that is still live untouched" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const texture = try whiteTexture(&fx.renderer);
    const material = try fx.renderer.createMaterial(.{ .base_color_texture = texture }, "material");
    const live = fx.device.textures.count();
    fx.renderer.destroyMaterial(material);
    try testing.expectEqual(live, fx.device.textures.count());
    fx.renderer.destroyMaterial(try fx.renderer.createMaterial(.{ .base_color_texture = texture }, "again"));
    fx.renderer.destroyTexture(texture);
    try testing.expectEqual(live - 1, fx.device.textures.count());
}

// -- M28 Step 3: changes that keep the handle (`runtime-geometry.md` §5) --------------

/// A triangle, or with `quad` a square, of positions only, optionally with a colour stream.
fn shapeMesh(positions: []const Vec3, indices: []const u16, colors: ?[]const [4]u8, streams: *[2]asset.MeshStream, submeshes: *[1]asset.Submesh) !asset.Mesh {
    streams[0] = .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(positions) };
    if (colors) |values| streams[1] = .{ .semantic = .color, .format = .unorm8x4, .bytes = std.mem.sliceAsBytes(values) };
    submeshes[0] = .{ .first_index = 0, .index_count = @intCast(indices.len) };
    return .{
        .vertex_count = @intCast(positions.len),
        .streams = streams[0..if (colors != null) 2 else 1],
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(indices),
        .submeshes = submeshes,
        .bounds = try asset.Mesh.computeBounds(positions),
    };
}

const small_triangle = [_]Vec3{ .init(-0.5, -0.5, -2), .init(0.5, -0.5, -2), .init(0, 0.5, -2) };
const triangle_indices = [_]u16{ 0, 1, 2 };
const wide_quad = [_]Vec3{ .init(-1, -1, -3), .init(1, -1, -3), .init(1, 1, -3), .init(-1, 1, -3) };
const quad_indices = [_]u16{ 0, 1, 2, 0, 2, 3 };

test "an updated mesh keeps its handle, fits in place or reallocates, and retires what it replaced" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, false);
    const color_slot = asset.MeshSemantic.color.slot();
    const first = fx.renderer.meshes.getConst(mesh).?.*;
    var streams: [2]asset.MeshStream = undefined;
    var submeshes: [1]asset.Submesh = undefined;

    // The same counts fit: the same buffers, the new bounds.
    try fx.renderer.updateMesh(mesh, try shapeMesh(&small_triangle, &triangle_indices, null, &streams, &submeshes), "fit");
    var now = fx.renderer.meshes.getConst(mesh).?.*;
    try testing.expect(now.vertex_buffers[0].eql(first.vertex_buffers[0]));
    try testing.expect(now.index_buffer.eql(first.index_buffer));
    try testing.expectEqual(@as(f32, 0.5), now.bounds.max.y);
    // Copied in place, waiting on what earlier frames read rather than discarding it.
    if (rhi.backend == .null) {
        try testing.expectEqual(@as(?u32, 0), fx.device.bufferContentsDiscarded(now.vertex_buffers[0]));
        try testing.expectEqual(@as(?u32, 0), fx.device.bufferContentsDiscarded(now.index_buffer));
    }

    // More vertices and indices, and a new stream: new buffers, the old ones retired.
    const colors = [_][4]u8{@splat(255)} ** 4;
    try fx.renderer.updateMesh(mesh, try shapeMesh(&wide_quad, &quad_indices, &colors, &streams, &submeshes), "grow");
    now = fx.renderer.meshes.getConst(mesh).?.*;
    try testing.expect(!now.vertex_buffers[0].eql(first.vertex_buffers[0]));
    try testing.expect(!now.index_buffer.eql(first.index_buffer));
    try testing.expect(fx.device.buffers.getConst(first.vertex_buffers[0]) == null);
    try testing.expect(fx.device.buffers.getConst(first.index_buffer) == null);
    try testing.expect(!now.vertex_buffers[color_slot].isNone());
    try testing.expectEqual(@as(usize, 6), now.submeshes[0].index_count);
    const grown = now;

    // Fewer again fits into the larger buffers, and a stream left out goes.
    try fx.renderer.updateMesh(mesh, try shapeMesh(&small_triangle, &triangle_indices, null, &streams, &submeshes), "shrink");
    now = fx.renderer.meshes.getConst(mesh).?.*;
    try testing.expect(now.vertex_buffers[0].eql(grown.vertex_buffers[0]));
    try testing.expect(now.index_buffer.eql(grown.index_buffer));
    try testing.expectEqual(grown.vertex_capacity[0], now.vertex_capacity[0]);
    try testing.expect(now.vertex_buffers[color_slot].isNone());
    try testing.expect(fx.device.buffers.getConst(grown.vertex_buffers[color_slot]) == null);
    try testing.expect(!StreamSet.has(.{ .bits = now.stream_mask }, .color));

    // A draw of the updated mesh records cleanly, and the next frame counts the updates.
    try fx.renderer.begin(testView(32));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 3), fx.renderer.frameStats().mesh_updates);
    try testing.expect(fx.renderer.frameStats().uploaded_bytes > 0);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a refused mesh update changes nothing, and none is accepted inside the window" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, true);
    const before = fx.renderer.meshes.getConst(mesh).?.*;
    const before_submesh = before.submeshes[0];
    const buffers = fx.device.buffers.count();
    var streams: [2]asset.MeshStream = undefined;
    var submeshes: [1]asset.Submesh = undefined;
    const valid = try shapeMesh(&wide_quad, &quad_indices, null, &streams, &submeshes);

    var broken = valid;
    const out_of_range = [_]u16{ 0, 1, 9 };
    broken.indices = std.mem.sliceAsBytes(&out_of_range);
    broken.submeshes = &.{.{ .first_index = 0, .index_count = 3 }};
    try testing.expectError(error.IndexOutOfRange, fx.renderer.updateMesh(mesh, broken, "broken"));

    try fx.renderer.begin(testView(32));
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
    try testing.expectError(error.InFrame, fx.renderer.updateMesh(mesh, valid, "in frame"));
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().draws);

    // Nothing moved: the same buffers, streams, counts and boxes, and no buffer was made.
    const after = fx.renderer.meshes.getConst(mesh).?.*;
    try testing.expect(std.meta.eql(before.vertex_buffers, after.vertex_buffers));
    try testing.expect(before.index_buffer.eql(after.index_buffer));
    try testing.expectEqual(before.stream_mask, after.stream_mask);
    try testing.expectEqual(before_submesh, after.submeshes[0]);
    try testing.expect(std.meta.eql(before.bounds, after.bounds));
    try testing.expectEqual(buffers, fx.device.buffers.count());

    // Outside the window the same update is accepted; a gone or doomed handle never is.
    try fx.renderer.updateMesh(mesh, valid, "after");
    try testing.expectError(error.InvalidMesh, fx.renderer.updateMesh(.none, valid, "none"));
    try fx.renderer.begin(testView(32));
    fx.renderer.destroyMesh(mesh);
    try finishTestFrame(&fx);
    try testing.expectError(error.InvalidMesh, fx.renderer.updateMesh(mesh, valid, "gone"));
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "kept staging serves a mesh rewritten every frame without making new buffers" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    const mesh = try testMesh(&fx.renderer, false);
    var streams: [2]asset.MeshStream = undefined;
    var submeshes: [1]asset.Submesh = undefined;
    const update = try shapeMesh(&small_triangle, &triangle_indices, null, &streams, &submeshes);
    var settled: ?usize = null;
    for (0..12) |frame| {
        try fx.renderer.updateMesh(mesh, update, "water");
        try fx.renderer.begin(testView(32));
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = fx.material, .world = .identity });
        try finishTestFrame(&fx);
        // Once the ring has turned, the same few buffers are reused and nothing is made.
        if (frame == 2 * fx.renderer.slots.len) settled = fx.device.buffers.count();
        if (settled) |count| try testing.expectEqual(count, fx.device.buffers.count());
    }
    try testing.expect(fx.renderer.staging.items.len <= fx.renderer.slots.len + 2);
}

test "a texture region write keeps the texture and its materials, and refuses what it cannot write" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var pixels: [4 * 4 * 4]u8 = @splat(255);
    const texture = try fx.renderer.createTexture(.{ .width = 4, .height = 4, .pixels = &pixels }, .{});
    const material = try fx.renderer.createMaterial(.{ .base_color_texture = texture }, "canvas");
    const gpu = fx.renderer.textures.getConst(texture).?.gpu;
    const group = fx.renderer.materials.getConst(material).?.group;
    const red = [_]u8{ 255, 0, 0, 255 } ** 4;
    var mipped_pixels: [4 * 4 * 4]u8 = @splat(255);
    const mipped = try fx.renderer.createTexture(.{ .width = 4, .height = 4, .pixels = &mipped_pixels }, .{ .mipmaps = true });
    // A frame, so the next counts the write alone and not the creations' uploads.
    try fx.renderer.begin(testView(32));
    try finishTestFrame(&fx);

    try fx.renderer.writeTexture(texture, .{ .x = 2, .y = 2, .width = 2, .height = 2 }, &red);
    try testing.expect(fx.renderer.textures.getConst(texture).?.gpu.eql(gpu));
    // The texels outside the region are kept: the write discards nothing.
    if (rhi.backend == .null) try testing.expectEqual(@as(?u32, 0), fx.device.contentsDiscarded(gpu));
    try testing.expect(fx.renderer.materials.getConst(material).?.group.eql(group));

    try testing.expectError(error.InvalidRegion, fx.renderer.writeTexture(texture, .{ .x = 3, .y = 2, .width = 2, .height = 2 }, &red));
    try testing.expectError(error.InvalidRegion, fx.renderer.writeTexture(texture, .{ .x = 0, .y = 3, .width = 1, .height = 2 }, red[0..8]));
    try testing.expectError(error.InvalidRegion, fx.renderer.writeTexture(texture, .{ .x = std.math.maxInt(u32), .width = 2, .height = 1 }, red[0..8]));
    try testing.expectError(error.InvalidRegion, fx.renderer.writeTexture(texture, .{ .width = 0, .height = 2 }, &.{}));
    try testing.expectError(error.InvalidPixelLength, fx.renderer.writeTexture(texture, .{ .width = 2, .height = 2 }, red[0..12]));
    try testing.expectError(error.InvalidTexture, fx.renderer.writeTexture(fx.renderer.white_texture, .{ .width = 1, .height = 1 }, red[0..4]));
    try testing.expectError(error.InvalidTexture, fx.renderer.writeTexture(.none, .{ .width = 1, .height = 1 }, red[0..4]));

    try testing.expectError(error.HasMips, fx.renderer.writeTexture(mipped, .{ .width = 1, .height = 1 }, red[0..4]));

    try fx.renderer.begin(testView(32));
    try testing.expectError(error.InFrame, fx.renderer.writeTexture(texture, .{ .width = 1, .height = 1 }, red[0..4]));
    try finishTestFrame(&fx);
    // One write was accepted, and the frame after it counts it.
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().texture_writes);
    try testing.expectEqual(@as(u64, red.len), fx.renderer.frameStats().uploaded_bytes);

    // A destroyed texture a material still binds keeps its GPU object, never its writes.
    fx.renderer.destroyTexture(texture);
    try testing.expectError(error.InvalidTexture, fx.renderer.writeTexture(texture, .{ .width = 1, .height = 1 }, red[0..4]));
    fx.renderer.destroyMaterial(material);
    fx.renderer.destroyTexture(mipped);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a chain write replaces every level, and refuses another size, colour space or shape" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var pixels: [4 * 4 * 4]u8 = @splat(255);
    const texture = try fx.renderer.createTexture(.{ .width = 4, .height = 4, .pixels = &pixels }, .{ .mipmaps = true });
    const gpu = fx.renderer.textures.getConst(texture).?.gpu;
    var green: [4 * 4 * 4]u8 = undefined;
    for (0..16) |i| green[i * 4 ..][0..4].* = .{ 0, 255, 0, 255 };
    var chain = try asset.mips.generate(testing.allocator, .{ .width = 4, .height = 4, .pixels = &green }, .srgb);
    defer chain.deinit(testing.allocator);
    var flat_pixels: [4 * 4 * 4]u8 = @splat(255);
    const flat = try fx.renderer.createTexture(.{ .width = 4, .height = 4, .pixels = &flat_pixels }, .{});
    try fx.renderer.begin(testView(32));
    try finishTestFrame(&fx);

    try fx.renderer.writeTextureChain(texture, chain, .srgb);
    try testing.expect(fx.renderer.textures.getConst(texture).?.gpu.eql(gpu));

    try testing.expectError(error.WrongColorSpace, fx.renderer.writeTextureChain(texture, chain, .linear));
    var larger_pixels: [8 * 8 * 4]u8 = @splat(0);
    var larger = try asset.mips.generate(testing.allocator, .{ .width = 8, .height = 8, .pixels = &larger_pixels }, .srgb);
    defer larger.deinit(testing.allocator);
    try testing.expectError(error.TextureSizeMismatch, fx.renderer.writeTextureChain(texture, larger, .srgb));

    // A chain that lies about itself: a level missing, the wrong size, bytes past the end.
    var short = chain;
    short.levels = chain.levels[0 .. chain.levels.len - 1];
    try testing.expectError(error.InvalidMipChain, fx.renderer.writeTextureChain(texture, short, .srgb));
    var levels: [3]asset.mips.Level = chain.levels[0..3].*;
    var lying = chain;
    lying.levels = &levels;
    levels[1].width = 1;
    try testing.expectError(error.InvalidMipChain, fx.renderer.writeTextureChain(texture, lying, .srgb));
    levels[1].width = 2;
    levels[2].offset = chain.bytes.len;
    try testing.expectError(error.InvalidMipChain, fx.renderer.writeTextureChain(texture, lying, .srgb));
    var empty = chain;
    empty.levels = &.{};
    try testing.expectError(error.InvalidMipChain, fx.renderer.writeTextureChain(texture, empty, .srgb));

    try testing.expectError(error.NoMips, fx.renderer.writeTextureChain(flat, chain, .srgb));

    try fx.renderer.begin(testView(32));
    try testing.expectError(error.InFrame, fx.renderer.writeTextureChain(texture, chain, .srgb));
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(u32, 1), fx.renderer.frameStats().texture_writes);
    try testing.expectEqual(@as(u64, chain.bytes.len), fx.renderer.frameStats().uploaded_bytes);
    fx.renderer.destroyTexture(texture);
    fx.renderer.destroyTexture(flat);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

const write_size = 32;
const write_bytes = write_size * write_size * 4;

/// Records and submits one frame of `mesh` with `material`, copying the surface into
/// `readback`, and does not wait: the next write lands while this frame may still be running.
fn submitWriteFrame(fx: *TestFixture, mesh: MeshHandle, material: MaterialHandle, readback: rhi.BufferHandle) !void {
    try fx.renderer.begin(.{
        .camera = .{ .vertical_fov = std.math.pi / 2.0, .near = 0.1, .far = 10 },
        .target_size = .{ .width = write_size, .height = write_size },
        .clear_color = .{ 0, 0, 1, 1 },
    });
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
    const frame = try fx.device.beginFrame();
    var cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = write_size, .height = write_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
}

fn writeTexel(fx: *TestFixture, readback: rhi.BufferHandle, x: usize, y: usize) ![4]u8 {
    const mapped = try fx.device.mapBuffer(readback);
    defer fx.device.unmapBuffer(readback);
    return mapped[(y * write_size + x) * 4 ..][0..4].*;
}

test "a frame submitted before a write reads back unchanged, and the next one shows it" {
    // The null backend proves the commands and refusals above; pixels are Metal's evidence
    // here, and Vulkan's on the Windows target (Step 7).
    if (rhi.backend == .null) return;
    var fx = try TestFixture.init(1, write_size);
    defer fx.deinit();
    const format = fx.device.capabilities().surface_format;
    var readbacks: [6]rhi.BufferHandle = undefined;
    for (&readbacks) |*readback| readback.* = try fx.device.createBuffer(.{
        .label = "write readback",
        .size = write_bytes,
        .usage = .{ .copy_dst = true },
        .memory = .readback,
    });
    defer for (readbacks) |readback| fx.device.destroyBuffer(readback);
    const red = try fx.renderer.createMaterial(.{ .base_color = .{ 1, 0, 0, 1 }, .double_sided = true }, "red");
    var streams: [2]asset.MeshStream = undefined;
    var submeshes: [1]asset.Submesh = undefined;

    // A mesh: the left half, then the right half, in the same buffers.
    const left = [_]Vec3{ .init(-2, -2, -1), .init(0, -2, -1), .init(0, 2, -1), .init(-2, 2, -1) };
    const right = [_]Vec3{ .init(0, -2, -1), .init(2, -2, -1), .init(2, 2, -1), .init(0, 2, -1) };
    const mesh = try fx.renderer.createMesh(try shapeMesh(&left, &quad_indices, null, &streams, &submeshes), "moving half");
    try submitWriteFrame(&fx, mesh, red, readbacks[0]);
    try fx.renderer.updateMesh(mesh, try shapeMesh(&right, &quad_indices, null, &streams, &submeshes), "moving half");
    try submitWriteFrame(&fx, mesh, red, readbacks[1]);

    // A region: the right texel of a 2×1 white texture turned green.
    const quad = try materialQuad(&fx.renderer);
    var white = [_]u8{255} ** 8;
    const canvas = try fx.renderer.createTexture(.{ .width = 2, .height = 1, .pixels = &white }, .{ .filter = .nearest, .wrap = .clamp });
    const painted = try fx.renderer.createMaterial(.{ .base_color_texture = canvas, .double_sided = true }, "canvas");
    try submitWriteFrame(&fx, quad, painted, readbacks[2]);
    try fx.renderer.writeTexture(canvas, .{ .x = 1, .width = 1, .height = 1 }, &.{ 0, 255, 0, 255 });
    try submitWriteFrame(&fx, quad, painted, readbacks[3]);

    // A chain: a mipmapped white texture replaced whole by red.
    var white_square = [_]u8{255} ** (4 * 4 * 4);
    const mipped = try fx.renderer.createTexture(.{ .width = 4, .height = 4, .pixels = &white_square }, .{ .filter = .nearest, .mipmaps = true });
    const chained = try fx.renderer.createMaterial(.{ .base_color_texture = mipped, .double_sided = true }, "chained");
    var red_square: [4 * 4 * 4]u8 = undefined;
    for (0..16) |i| red_square[i * 4 ..][0..4].* = .{ 255, 0, 0, 255 };
    var chain = try asset.mips.generate(testing.allocator, .{ .width = 4, .height = 4, .pixels = &red_square }, .srgb);
    defer chain.deinit(testing.allocator);
    try submitWriteFrame(&fx, quad, chained, readbacks[4]);
    try fx.renderer.writeTextureChain(mipped, chain, .srgb);
    try submitWriteFrame(&fx, quad, chained, readbacks[5]);
    fx.device.waitIdle();

    const blue = displayTexel(format, .{ 0, 0, 1 });
    const solid_red = displayTexel(format, .{ 1, 0, 0 });
    const solid_white = displayTexel(format, .{ 1, 1, 1 });
    const solid_green = displayTexel(format, .{ 0, 1, 0 });
    try expectDisplayTexel(solid_red, try writeTexel(&fx, readbacks[0], 4, 16));
    try expectDisplayTexel(blue, try writeTexel(&fx, readbacks[0], 27, 16));
    try expectDisplayTexel(blue, try writeTexel(&fx, readbacks[1], 4, 16));
    try expectDisplayTexel(solid_red, try writeTexel(&fx, readbacks[1], 27, 16));
    // The quad spans about x 10 to 22; its texture's left texel is drawn left of 16.
    try expectDisplayTexel(solid_white, try writeTexel(&fx, readbacks[2], 19, 16));
    try expectDisplayTexel(solid_white, try writeTexel(&fx, readbacks[3], 13, 16));
    try expectDisplayTexel(solid_green, try writeTexel(&fx, readbacks[3], 19, 16));
    try expectDisplayTexel(solid_white, try writeTexel(&fx, readbacks[4], 16, 16));
    try expectDisplayTexel(solid_red, try writeTexel(&fx, readbacks[5], 16, 16));

    fx.renderer.destroyMaterial(painted);
    fx.renderer.destroyMaterial(chained);
    fx.renderer.destroyMaterial(red);
    fx.renderer.destroyTexture(canvas);
    fx.renderer.destroyTexture(mipped);
}

test "a prepared mesh whose boxes do not match its submeshes is refused, and its staging given back" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var streams: [2]asset.MeshStream = undefined;
    var submeshes: [1]asset.Submesh = undefined;
    const mesh = try shapeMesh(&wide_quad, &quad_indices, null, &streams, &submeshes);
    const meshes = fx.renderer.meshes.count();
    const staged = try fx.renderer.reserveStaging("prepared", meshStagingSize(mesh));
    fillMeshStaging(mesh, staged.bytes);
    try testing.expectError(error.InvalidSubmesh, fx.renderer.createMeshFromStaged(mesh, "prepared", staged, .{ .submesh_bounds = &.{} }));
    try testing.expectEqual(meshes, fx.renderer.meshes.count());
    for (fx.renderer.staging.items) |entry| try testing.expect(!entry.reserved);
    // Matching boxes, as `Uploads` measures them on the pool, are used as they are.
    const boxes = try submeshBounds(testing.allocator, mesh);
    defer testing.allocator.free(boxes);
    const again = try fx.renderer.reserveStaging("prepared", meshStagingSize(mesh));
    fillMeshStaging(mesh, again.bytes);
    const handle = try fx.renderer.createMeshFromStaged(mesh, "prepared", again, .{ .submesh_bounds = boxes });
    try testing.expectEqualSlices(asset.MeshAabb, boxes, fx.renderer.meshes.getConst(handle).?.submesh_bounds);
    fx.renderer.destroyMesh(handle);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

// -- M29: the particle shading model (`particles.md` §5) -------------------------------

/// A square quad of `particles.Expander`'s shape: position, UV0 and premultiplied float
/// colour, centred at (x, 0, z) with half-side `half`.
fn particleQuad(renderer: *Renderer, x: f32, z: f32, half: f32, color: [4]f32) !MeshHandle {
    const positions = [_]Vec3{ .init(x - half, -half, z), .init(x + half, -half, z), .init(x + half, half, z), .init(x - half, half, z) };
    const uvs = [_][2]f32{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } };
    const colors = [_][4]f32{color} ** 4;
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    const submeshes = [_]asset.Submesh{.{ .first_index = 0, .index_count = 6 }};
    return renderer.createMesh(.{
        .vertex_count = 4,
        .streams = &.{
            .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
            .{ .semantic = .uv0, .format = .float32x2, .bytes = std.mem.sliceAsBytes(&uvs) },
            .{ .semantic = .color, .format = .float32x4, .bytes = std.mem.sliceAsBytes(&colors) },
        },
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &submeshes,
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "particle quad");
}

/// Emission of exactly 1 and no ambient, so a particle's output is its vertex colour.
const plain_particle: MaterialDesc = .{ .shading = particle_id, .alpha_mode = .blend, .emissive = .{ 1, 1, 1 }, .emissive_strength = 1, .casts_shadow = false };

/// One frame of `draws` at the test size, read back.
fn particleFrame(fx: *TestFixture, view: FrameView, draws: []const MeshDraw) ![material_test_bytes]u8 {
    const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer fx.device.destroyBuffer(readback);
    try fx.renderer.begin(view);
    for (draws) |draw| try fx.renderer.drawMesh(draw);
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .present, .to = .copy_src }});
    try cmd.copyTextureToBuffer(.{ .src = frame.surface_texture, .size = .{ .width = material_test_size, .height = material_test_size }, .dst = readback });
    try cmd.textureBarrier(&.{.{ .texture = frame.surface_texture, .from = .copy_src, .to = .present }});
    try cmd.submit();
    try fx.device.endFrame();
    fx.device.waitIdle();
    var pixels: [material_test_bytes]u8 = undefined;
    const mapped = try fx.device.mapBuffer(readback);
    @memcpy(&pixels, mapped[0..pixels.len]);
    fx.device.unmapBuffer(readback);
    return pixels;
}

test "the particle model is registered, needs UV0 and colour, is never culled and never casts" {
    var fx = try TestFixture.initConfig(.{ .frames_in_flight = 2, .sample_count = 1, .shadow_size = 1024 }, material_test_size);
    defer fx.deinit();
    try testing.expect(fx.renderer.modelIndex(particle_id) != null);
    const mask = try fx.renderer.createMaterial(.{ .shading = particle_id, .alpha_mode = .mask, .casts_shadow = true }, "masked particle");
    defer fx.renderer.destroyMaterial(mask);
    const quad = try particleQuad(&fx.renderer, 0, -2, 1, .{ 1, 1, 1, 1 });
    defer fx.renderer.destroyMesh(quad);
    const no_uv = try testMesh(&fx.renderer, true);
    defer fx.renderer.destroyMesh(no_uv);
    const caster = try litQuad(&fx.renderer, 0);
    defer fx.renderer.destroyMesh(caster);
    const lit = try fx.renderer.createMaterial(.{ .shading = lit_id }, "lit caster");
    defer fx.renderer.destroyMaterial(lit);

    try fx.renderer.begin(testView(material_test_size));
    try fx.renderer.addLight(.{ .kind = .directional, .intensity = 2, .casts_shadow = true, .world = .identity });
    try testing.expectError(error.MissingStream, fx.renderer.drawMesh(.{ .mesh = no_uv, .material = mask, .world = .identity }));
    try fx.renderer.drawMesh(.{ .mesh = quad, .material = mask, .world = .identity });
    try fx.renderer.drawMesh(.{ .mesh = caster, .material = lit, .world = Mat4.translation(.init(0, 0, -3)) });
    // Neither its material nor a reflected world culls it.
    try testing.expectEqual(Cull.none, fx.renderer.draws.items[0].pipeline_key.cull);
    try fx.renderer.drawMesh(.{ .mesh = quad, .material = mask, .world = Mat4.scaling(.init(-1, 1, 1)) });
    try testing.expectEqual(Cull.none, fx.renderer.draws.items[2].pipeline_key.cull);
    try fx.renderer.plan();
    // A masked particle saying `casts_shadow` is still not a caster; the lit quad is.
    try testing.expectEqual(@as(usize, 1), fx.renderer.shadow_order.items.len);
    try testing.expectEqual(@as(u32, 1), fx.renderer.shadow_order.items[0]);
    try finishTestFrame(&fx);
}

test "particle readbacks: nearer covers farther in either order, additive adds, mask writes depth" {
    if (rhi.backend == .null) return;
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const format = fx.device.capabilities().surface_format;
    const blended = try fx.renderer.createMaterial(plain_particle, "blended particle");
    defer fx.renderer.destroyMaterial(blended);
    const backdrop_material = try fx.renderer.createMaterial(.{ .base_color = .{ 0.5, 0.5, 0.5, 1 } }, "grey backdrop");
    defer fx.renderer.destroyMaterial(backdrop_material);
    const backdrop = try particleQuad(&fx.renderer, 0, -5, 6, .{ 1, 1, 1, 1 });
    defer fx.renderer.destroyMesh(backdrop);
    const far = try particleQuad(&fx.renderer, 0, -3, 1.5, .{ 0, 0, 0.5, 0.5 });
    defer fx.renderer.destroyMesh(far);
    const near = try particleQuad(&fx.renderer, 0, -2, 1, .{ 0.6, 0, 0, 0.6 });
    defer fx.renderer.destroyMesh(near);
    const glow = try particleQuad(&fx.renderer, 0, -2, 1, .{ 0.3, 0.1, 0, 0 });
    defer fx.renderer.destroyMesh(glow);
    const view = testView(material_test_size);
    const centre = (16 * material_test_size + 16) * 4;

    // Premultiplied composite over the unlit grey: far blue, then near red.
    const behind = [3]f32{ 0 + 0.5 * 0.5, 0 + 0.5 * 0.5, 0.5 + 0.5 * 0.5 };
    const expected = [3]f32{ 0.6 + 0.4 * behind[0], 0.4 * behind[1], 0.4 * behind[2] };
    const backdrop_draw: MeshDraw = .{ .mesh = backdrop, .material = backdrop_material, .world = .identity };
    const far_draw: MeshDraw = .{ .mesh = far, .material = blended, .world = .identity };
    const near_draw: MeshDraw = .{ .mesh = near, .material = blended, .world = .identity };
    const near_last = try particleFrame(&fx, view, &.{ backdrop_draw, far_draw, near_draw });
    const near_first = try particleFrame(&fx, view, &.{ backdrop_draw, near_draw, far_draw });
    try testing.expectEqualSlices(u8, &near_last, &near_first);
    try expectDisplayTexel(displayTexel(format, expected), near_last[centre..][0..4].*);

    // Alpha zero keeps its colour: it adds to the grey.
    const added = try particleFrame(&fx, view, &.{ backdrop_draw, .{ .mesh = glow, .material = blended, .world = .identity } });
    try expectDisplayTexel(displayTexel(format, .{ 0.8, 0.6, 0.5 }), added[centre..][0..4].*);

    // A masked particle whose texture is opaque on the left and empty on the right: it writes
    // depth where it is drawn, so the farther opaque quad shows only through the hole.
    var texels = [_]u8{ 255, 255, 255, 255, 255, 255, 255, 0 };
    const half_hole = try fx.renderer.createTexture(.{ .width = 2, .height = 1, .pixels = &texels }, .{ .filter = .nearest });
    defer fx.renderer.destroyTexture(half_hole);
    var masked_desc = plain_particle;
    masked_desc.alpha_mode = .mask;
    masked_desc.base_color_texture = half_hole;
    const masked = try fx.renderer.createMaterial(masked_desc, "masked particle");
    defer fx.renderer.destroyMaterial(masked);
    const red = try particleQuad(&fx.renderer, 0, -2, 1.5, .{ 1, 0, 0, 1 });
    defer fx.renderer.destroyMesh(red);
    const green_material = try fx.renderer.createMaterial(.{ .base_color = .{ 0, 1, 0, 1 } }, "green");
    defer fx.renderer.destroyMaterial(green_material);
    const masked_frame = try particleFrame(&fx, view, &.{ .{ .mesh = backdrop, .material = green_material, .world = .identity }, .{ .mesh = red, .material = masked, .world = .identity } });
    try expectDisplayTexel(displayTexel(format, .{ 1, 0, 0 }), masked_frame[(16 * material_test_size + 10) * 4 ..][0..4].*);
    try expectDisplayTexel(displayTexel(format, .{ 0, 1, 0 }), masked_frame[(16 * material_test_size + 22) * 4 ..][0..4].*);
}

test "particle light is exposed emission plus ambient times base colour, as lit emission is" {
    if (rhi.backend == .null) return;
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const format = fx.device.capabilities().surface_format;
    const quad = try particleQuad(&fx.renderer, 0, -2, 1.5, .{ 1, 1, 1, 1 });
    defer fx.renderer.destroyMesh(quad);
    const plane = try litQuad(&fx.renderer, 0);
    defer fx.renderer.destroyMesh(plane);
    const emission = [3]f32{ 1, 0.5, 0.25 };
    const strength: f32 = 200;
    const particle = try fx.renderer.createMaterial(.{ .shading = particle_id, .base_color = .{ 0, 0, 0, 1 }, .emissive = emission, .emissive_strength = strength }, "emissive particle");
    defer fx.renderer.destroyMaterial(particle);
    const surface = try fx.renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0, 0, 0, 1 }, .emissive = emission, .emissive_strength = strength }, "emissive surface");
    defer fx.renderer.destroyMaterial(surface);
    const centre = (16 * material_test_size + 16) * 4;
    for ([_]f32{ 8, 12 }) |ev| {
        var view = testView(material_test_size);
        view.exposure_ev100 = ev;
        const scale = lighting.exposureScale(ev);
        const expected = displayTexel(format, .{ emission[0] * strength * scale, emission[1] * strength * scale, emission[2] * strength * scale });
        const from_particle = try particleFrame(&fx, view, &.{.{ .mesh = quad, .material = particle, .world = .identity }});
        const from_surface = try particleFrame(&fx, view, &.{.{ .mesh = plane, .material = surface, .world = Mat4.mul(Mat4.translation(.init(0, 0, -2)), Mat4.scaling(.init(3, 3, 1))) }});
        try expectDisplayTexel(expected, from_particle[centre..][0..4].*);
        try expectDisplayTexel(from_surface[centre..][0..4].*, from_particle[centre..][0..4].*);
    }

    // No emission: the frame's ambient times the base colour, which darkens with the room.
    const smoke = try fx.renderer.createMaterial(.{ .shading = particle_id, .base_color = .{ 0.5, 0.25, 1, 1 } }, "smoke");
    defer fx.renderer.destroyMaterial(smoke);
    var view = testView(material_test_size);
    view.ambient = .{ 0.4, 0.8, 0.2 };
    const lit_by_room = try particleFrame(&fx, view, &.{.{ .mesh = quad, .material = smoke, .world = .identity }});
    try expectDisplayTexel(displayTexel(format, .{ 0.2, 0.2, 0.2 }), lit_by_room[centre..][0..4].*);
}

// -- environments (`environment.md` §7.4, §8) ----------------------------------------------

/// A face colour a channel at a time: high or low, so each face reads as its own pattern.
const env_face_colours = [6][3]u8{ .{ 255, 40, 40 }, .{ 40, 255, 40 }, .{ 40, 40, 255 }, .{ 255, 255, 40 }, .{ 255, 40, 255 }, .{ 40, 255, 255 } };

/// Six solid faces of `env_face_colours`, or the yard-like gradient, prefiltered at `size`.
fn testEnvironment(gpa: Allocator, faces: bool, size: u32) !asset.environment.Prefiltered {
    const env = asset.environment;
    if (!faces) return env.prefilter(gpa, .{ .source = .{ .gradient = .{
        .zenith = .{ .rgb = .{ 0.25, 0.45, 1 }, .l = 0.9 },
        .horizon = .{ .rgb = .{ 0.85, 0.9, 1 }, .l = 0.7 },
        .ground = .{ .rgb = .{ 0.35, 0.3, 0.22 }, .l = 0.4 },
        .sharpness = 3,
    } }, .size = size }, &.{});
    var images: [6]asset.Image = undefined;
    var made: usize = 0;
    defer for (images[0..made]) |*image| image.deinit(gpa);
    var list: [6]env.Face = undefined;
    for (&images, &list, env_face_colours) |*image, *face, colour| {
        image.* = try asset.Image.alloc(gpa, size, size);
        made += 1;
        for (0..size) |y| for (0..size) |x| {
            image.pixel(@intCast(x), @intCast(y)).* = .{ colour[0], colour[1], colour[2], 255 };
        };
        face.* = .{ .image = image.*, .color_space = .srgb };
    }
    return env.prefilter(gpa, .{ .source = .{ .faces = @splat(.none) }, .luminance = 0.6, .size = size }, &list);
}

/// A unit quad on z = 0 facing +Z, placed by its draw's world matrix.
fn envQuad(renderer: *Renderer) !MeshHandle {
    const positions = [_]Vec3{ .init(-1, -1, 0), .init(1, -1, 0), .init(1, 1, 0), .init(-1, 1, 0) };
    const normals = [_]Vec3{.init(0, 0, 1)} ** 4;
    const indices = [_]u16{ 0, 1, 2, 0, 2, 3 };
    return renderer.createMesh(.{
        .vertex_count = 4,
        .streams = &.{
            .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&positions) },
            .{ .semantic = .normal, .format = .float32x3, .bytes = std.mem.sliceAsBytes(&normals) },
        },
        .index_format = .uint16,
        .indices = std.mem.sliceAsBytes(&indices),
        .submeshes = &.{.{ .first_index = 0, .index_count = 6 }},
        .bounds = try asset.Mesh.computeBounds(&positions),
    }, "environment plane");
}

test "an environment is written whole, refused by shape and inside the window, and changes nothing when refused" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var good = try testEnvironment(testing.allocator, false, 16);
    defer good.deinit(testing.allocator);
    const handle = try fx.renderer.createEnvironment(null);
    try testing.expectEqual(@as(?bool, false), fx.renderer.environmentWritten(handle));

    // Each shape `prefilter` cannot make, refused before anything is made.
    var bad = good;
    bad.size = 24;
    try testing.expectError(error.InvalidEnvironment, fx.renderer.writeEnvironment(handle, &bad, "bad"));
    bad = good;
    bad.levels += 1;
    try testing.expectError(error.InvalidEnvironment, fx.renderer.writeEnvironment(handle, &bad, "bad"));
    // One level short, its bytes cut to match: only the level count refuses it.
    bad = good;
    bad.levels -= 1;
    bad.bytes = good.bytes[0..good.faceOffset(good.levels - 1, 0)];
    try testing.expectError(error.InvalidEnvironment, fx.renderer.writeEnvironment(handle, &bad, "bad"));
    bad = good;
    bad.bytes = good.bytes[0 .. good.bytes.len - 8];
    try testing.expectError(error.InvalidEnvironment, fx.renderer.writeEnvironment(handle, &bad, "bad"));
    bad = good;
    bad.harmonics[4][1] = std.math.nan(f32);
    try testing.expectError(error.InvalidEnvironment, fx.renderer.writeEnvironment(handle, &bad, "bad"));
    try testing.expectEqual(@as(?bool, false), fx.renderer.environmentWritten(handle));
    try testing.expect(fx.renderer.environments.getConst(handle).?.cube.isNone());

    try fx.renderer.writeEnvironment(handle, &good, "good");
    try testing.expectEqual(@as(?bool, true), fx.renderer.environmentWritten(handle));
    try testing.expectEqual(@as(usize, 0), fx.renderer.orphan_cubes.items.len);

    // Inside the window a write is refused; a stale handle anywhere.
    var view = testView(32);
    view.environment = handle;
    try fx.renderer.begin(view);
    try testing.expectError(error.InFrame, fx.renderer.writeEnvironment(handle, &good, "good"));
    try finishTestFrame(&fx);
    const gone = try fx.renderer.createEnvironment(null);
    fx.renderer.destroyEnvironment(gone);
    try testing.expectError(error.InvalidEnvironment, fx.renderer.writeEnvironment(gone, &good, "good"));
    try testing.expectEqual(@as(?bool, null), fx.renderer.environmentWritten(gone));
    view.environment = gone;
    try testing.expectError(error.InvalidEnvironment, fx.renderer.begin(view));
    view.environment = handle;
    for ([_]f32{ -1, std.math.inf(f32), 70000 }) |intensity| {
        view.environment_intensity = intensity;
        try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    }
    view.environment_intensity = 1;
    view.environment_rotation = std.math.nan(f32);
    try testing.expectError(error.InvalidCamera, fx.renderer.begin(view));
    fx.renderer.destroyEnvironment(handle);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "the fourth uniform carries the environment's lanes and bit only when one written is named" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var prefiltered = try testEnvironment(testing.allocator, false, 32);
    defer prefiltered.deinit(testing.allocator);
    const handle = try fx.renderer.createEnvironment(null);
    defer fx.renderer.destroyEnvironment(handle);

    const Case = struct { named: bool, written: bool };
    for ([_]Case{ .{ .named = false, .written = false }, .{ .named = true, .written = false }, .{ .named = true, .written = true }, .{ .named = false, .written = true } }) |case| {
        if (case.written and fx.renderer.environmentWritten(handle) == false) try fx.renderer.writeEnvironment(handle, &prefiltered, "sky");
        var view = testView(32);
        view.ambient = .{ 0.1, 0.2, 0.3 };
        if (case.named) view.environment = handle;
        view.environment_intensity = 3;
        view.environment_rotation = 0.5;
        try fx.renderer.begin(view);
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        const mapped = try fx.device.mapBuffer(fx.renderer.slots[frame.slot].uniform);
        var uniform: lighting.FrameUniform = undefined;
        @memcpy(std.mem.asBytes(&uniform), mapped[0..@sizeOf(lighting.FrameUniform)]);
        fx.device.unmapBuffer(fx.renderer.slots[frame.slot].uniform);
        try fx.renderer.recordFrame(cmd, frame, false);
        try cmd.submit();
        try fx.device.endFrame();
        const slot = fx.renderer.slots[frame.slot];
        if (case.named and case.written) {
            try testing.expectEqual(lighting.frame_environment, uniform.counts[3]);
            try testing.expectEqual([4]f32{ @floatFromInt(prefiltered.levels - 1), 3, @cos(@as(f32, 0.5)), @sin(@as(f32, 0.5)) }, uniform.environment);
            for (prefiltered.harmonics, uniform.environment_sh) |h, lane| try testing.expectEqual([4]f32{ h[0] * 3, h[1] * 3, h[2] * 3, 0 }, lane);
            try testing.expect(slot.bound_cube.eql(fx.renderer.environments.getConst(handle).?.cube));
        } else {
            // M40's frame exactly: the lanes zero, the bit clear, the black cube bound.
            try testing.expectEqual(@as(u32, 0), uniform.counts[3]);
            try testing.expectEqual(std.mem.zeroes([4]f32), uniform.environment);
            try testing.expectEqual(std.mem.zeroes([9][4]f32), uniform.environment_sh);
            try testing.expect(slot.bound_cube.eql(fx.renderer.environment_fallback));
        }
    }
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a destroyed or rewritten environment's cube outlives the frames that bind it, and a destroy in the window is deferred" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var small = try testEnvironment(testing.allocator, false, 16);
    defer small.deinit(testing.allocator);
    var large = try testEnvironment(testing.allocator, true, 32);
    defer large.deinit(testing.allocator);
    const mesh = try litQuad(&fx.renderer, 0);
    const material = try fx.renderer.createMaterial(.{ .shading = lit_id }, "lit");
    const handle = try fx.renderer.createEnvironment(null);
    try fx.renderer.writeEnvironment(handle, &small, "small");
    var view = testView(32);
    view.environment = handle;
    for (0..2) |_| {
        try fx.renderer.begin(view);
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
        try finishTestFrame(&fx);
    }
    const first = fx.renderer.environments.getConst(handle).?.cube;
    // Both slots bind the first cube; a rewrite of another size orphans it until each rebinds.
    try fx.renderer.writeEnvironment(handle, &large, "large");
    try testing.expectEqual(@as(usize, 1), fx.renderer.orphan_cubes.items.len);
    try testing.expect(fx.renderer.orphan_cubes.items[0].eql(first));
    try fx.renderer.begin(view);
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(usize, 1), fx.renderer.orphan_cubes.items.len);
    try fx.renderer.begin(view);
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
    try finishTestFrame(&fx);
    try testing.expectEqual(@as(usize, 0), fx.renderer.orphan_cubes.items.len);

    // Destroyed after `begin`: the frame still records with it, and it is gone afterwards.
    try fx.renderer.begin(view);
    try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
    fx.renderer.destroyEnvironment(handle);
    try testing.expectEqual(@as(?bool, null), fx.renderer.environmentWritten(handle));
    try testing.expect(fx.renderer.environments.getConst(handle) != null);
    try finishTestFrame(&fx);
    try testing.expect(fx.renderer.environments.getConst(handle) == null);
    try testing.expectError(error.InvalidEnvironment, fx.renderer.begin(view));
    // The frames after it unbind its cube, and the cube goes.
    view.environment = null;
    for (0..2) |_| {
        try fx.renderer.begin(view);
        try fx.renderer.drawMesh(.{ .mesh = mesh, .material = material, .world = .identity });
        try finishTestFrame(&fx);
    }
    try testing.expectEqual(@as(usize, 0), fx.renderer.orphan_cubes.items.len);
    for (fx.renderer.slots) |slot| try testing.expect(slot.bound_cube.eql(fx.renderer.environment_fallback));
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

/// One frame of `quad` under `material` at `world`, lit by the environment and `view`, read back.
fn environmentReadback(fx: *TestFixture, view: FrameView, quad: MeshHandle, material: MaterialHandle, world: Mat4, readback: rhi.BufferHandle) ![material_test_bytes]u8 {
    try fx.renderer.begin(view);
    try fx.renderer.drawMesh(.{ .mesh = quad, .material = material, .world = world });
    return cascadeReadback(fx, readback, null);
}

/// Where pixel (x, y)'s view ray, from the origin, meets the plane through `c` facing `n`.
fn planePoint(x: usize, y: usize, c: Vec3, n: Vec3) Vec3 {
    const d = Vec3.init((@as(f32, @floatFromInt(x)) + 0.5) / 16 - 1, 1 - (@as(f32, @floatFromInt(y)) + 0.5) / 16, -1);
    return Vec3.scale(d, Vec3.dot(c, n) / Vec3.dot(d, n));
}

test "a mirror reflects each of the six faces in place, by tilt and by yaw, at 1x and 4x" {
    if (rhi.backend == .null) return;
    var prefiltered = try testEnvironment(testing.allocator, true, 64);
    defer prefiltered.deinit(testing.allocator);
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const format = fx.device.capabilities().surface_format;
        const quad = try envQuad(&fx.renderer);
        const surface: lighting.Surface = .{ .base = .{ 1, 1, 1 }, .metallic = 1, .roughness = 0 };
        const mirror = try fx.renderer.createMaterial(.{ .shading = lit_id, .metallic = 1, .roughness = 0 }, "mirror");
        const handle = try fx.renderer.createEnvironment(null);
        try fx.renderer.writeEnvironment(handle, &prefiltered, "faces");
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        // A plane turned by `tilt` about +X faces (0, -sin t, cos t), and the centre's reflection
        // is (0, -sin 2t, cos 2t): +Z untilted, -Y at +35° and +Y at -35°; a yaw then turns +Z
        // onto -X (a quarter), +X (minus a quarter) and -Z (a half).
        const Case = struct { face: usize, tilt: f32 = 0, yaw: f32 = 0 };
        const quarter = std.math.pi / 2.0;
        for ([_]Case{
            .{ .face = 4 },                     .{ .face = 1, .yaw = quarter }, .{ .face = 0, .yaw = -quarter },
            .{ .face = 5, .yaw = std.math.pi }, .{ .face = 2, .tilt = -0.61 },  .{ .face = 3, .tilt = 0.61 },
        }) |case| {
            var view = testView(material_test_size);
            view.environment = handle;
            view.environment_rotation = case.yaw;
            const turn = Mat4.fromQuat(core.math.Quat.fromAxisAngle(.init(1, 0, 0), case.tilt));
            const world = Mat4.translation(.init(0, 0, -2)).mul(turn).mul(Mat4.scaling(.init(3, 3, 1)));
            const n = turn.mulDirection(.init(0, 0, 1)).normalize();
            const bytes = try environmentReadback(&fx, view, quad, mirror, world, readback);
            const light: lighting.EnvironmentLight = .{ .cube = &prefiltered, .rotation = case.yaw };
            for ([_][2]usize{ .{ 16, 16 }, .{ 13, 18 }, .{ 19, 14 } }) |xy| {
                const p = planePoint(xy[0], xy[1], .init(0, 0, -2), n);
                const expected = lighting.shadeLit(surface, p, n, .zero, &.{}, .{ 0, 0, 0 }, null, light);
                const actual = readTexel(&bytes, xy[0], xy[1]);
                try expectDisplayTexel(displayTexel(format, expected), actual);
                // In place: the face's high channels read brighter than its low ones.
                const colour = env_face_colours[case.face];
                for (0..3) |hi| for (0..3) |lo| if (colour[hi] > colour[lo]) {
                    const channel = if (format == .bgra8_unorm or format == .bgra8_unorm_srgb) [3]usize{ 2, 1, 0 } else [3]usize{ 0, 1, 2 };
                    try testing.expect(actual[channel[hi]] > actual[channel[lo]] + 40);
                };
            }
        }
    }
}

test "rough and diffuse surfaces under an environment match the oracle, with ambient and a light, at 1x and 4x" {
    if (rhi.backend == .null) return;
    var gradient = try testEnvironment(testing.allocator, false, 64);
    defer gradient.deinit(testing.allocator);
    var faces = try testEnvironment(testing.allocator, true, 64);
    defer faces.deinit(testing.allocator);
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const format = fx.device.capabilities().surface_format;
        const quad = try envQuad(&fx.renderer);
        const sky = try fx.renderer.createEnvironment(null);
        try fx.renderer.writeEnvironment(sky, &gradient, "gradient");
        const room = try fx.renderer.createEnvironment(null);
        try fx.renderer.writeEnvironment(room, &faces, "faces");
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        const light: Light = .{ .kind = .directional, .color = .{ 1, 0.9, 0.8 }, .intensity = 0.6, .world = Mat4.fromQuat(core.math.Quat.lookRotation(.init(0.3, -0.4, -1), .up).?) };
        const Case = struct { surface: lighting.Surface, faces: bool, tilt: f32, yaw: f32 = 0, intensity: f32 = 1 };
        for ([_]Case{
            .{ .surface = .{ .base = .{ 0.8, 0.8, 0.8 }, .roughness = 1 }, .faces = false, .tilt = 0.3 },
            .{ .surface = .{ .base = .{ 0.7, 0.5, 0.2 }, .metallic = 1, .roughness = 0.45 }, .faces = false, .tilt = 0.5, .intensity = 1.5 },
            .{ .surface = .{ .base = .{ 0.6, 0.3, 0.1 }, .roughness = 0.6 }, .faces = false, .tilt = -0.4 },
            .{ .surface = .{ .base = .{ 0.9, 0.9, 0.9 }, .metallic = 1, .roughness = 0.3 }, .faces = true, .tilt = 0.1, .yaw = 0.4 },
            .{ .surface = .{ .base = .{ 0.5, 0.6, 0.7 }, .roughness = 1 }, .faces = true, .tilt = 0.2, .yaw = 2.2, .intensity = 0.7 },
        }) |case| {
            const material = try fx.renderer.createMaterial(.{
                .shading = lit_id,
                .base_color = .{ case.surface.base[0], case.surface.base[1], case.surface.base[2], 1 },
                .metallic = case.surface.metallic,
                .roughness = case.surface.roughness,
            }, "under the sky");
            defer fx.renderer.destroyMaterial(material);
            var view = testView(material_test_size);
            view.ambient = .{ 0.02, 0.03, 0.04 };
            view.environment = if (case.faces) room else sky;
            view.environment_rotation = case.yaw;
            view.environment_intensity = case.intensity;
            const turn = Mat4.fromQuat(core.math.Quat.fromAxisAngle(.init(1, 0, 0), case.tilt));
            const world = Mat4.translation(.init(0, 0, -2)).mul(turn).mul(Mat4.scaling(.init(3, 3, 1)));
            const n = turn.mulDirection(.init(0, 0, 1)).normalize();
            try fx.renderer.begin(view);
            try fx.renderer.addLight(light);
            try fx.renderer.drawMesh(.{ .mesh = quad, .material = material, .world = world });
            const bytes = try cascadeReadback(&fx, readback, null);
            const environment: lighting.EnvironmentLight = .{ .cube = if (case.faces) &faces else &gradient, .rotation = case.yaw, .intensity = case.intensity };
            var checked: usize = 0;
            for ([_][2]usize{ .{ 16, 16 }, .{ 8, 12 }, .{ 24, 20 }, .{ 12, 25 }, .{ 21, 7 } }) |xy| {
                const p = planePoint(xy[0], xy[1], .init(0, 0, -2), n);
                // Away from a face's edge, where the GPU's seamless filter and the oracle's clamp
                // would part (`asset.environment.Prefiltered.sample`).
                const v = Vec3.scale(p, -1).normalize();
                const r = Vec3.sub(Vec3.scale(n, 2 * Vec3.dot(n, v)), v);
                const e = lighting.environmentDirection(r, @cos(case.yaw), @sin(case.yaw));
                const a = [3]f32{ @abs(e.x), @abs(e.y), @abs(e.z) };
                const major = @max(a[0], @max(a[1], a[2]));
                if (case.faces and (a[0] + a[1] + a[2] - major) > major) continue;
                const expected = lighting.shadeLit(case.surface, p, n, .zero, &.{light}, view.ambient, null, environment);
                try expectDisplayTexel(displayTexel(format, expected), readTexel(&bytes, xy[0], xy[1]));
                checked += 1;
            }
            try testing.expect(checked >= 2);
        }
    }
}

// -- the sky pass (`environment.md` §9, §10) -------------------------------------------------

test "the sky is recorded exactly when a written environment lights the frame, between opaque and blended draws" {
    var fx = try TestFixture.init(1, 32);
    defer fx.deinit();
    var prefiltered = try testEnvironment(testing.allocator, false, 16);
    defer prefiltered.deinit(testing.allocator);
    const name = core.ContentId.fromString("test:yard");
    const written = try fx.renderer.createEnvironment(name);
    defer fx.renderer.destroyEnvironment(written);
    try fx.renderer.writeEnvironment(written, &prefiltered, "yard");
    const pending = try fx.renderer.createEnvironment(core.ContentId.fromString("test:pending"));
    defer fx.renderer.destroyEnvironment(pending);
    const unnamed = try fx.renderer.createEnvironment(null);
    defer fx.renderer.destroyEnvironment(unnamed);
    try fx.renderer.writeEnvironment(unnamed, &prefiltered, "runtime");
    const quad = try envQuad(&fx.renderer);
    const solid = try fx.renderer.createMaterial(.{}, "solid");
    const glass = try fx.renderer.createMaterial(.{ .base_color = .{ 1, 1, 1, 0.5 }, .alpha_mode = .blend }, "glass");

    const Case = struct { environment: ?EnvironmentHandle, solid: bool, glass: bool, sky: bool, name: ?core.ContentId, binds: u32 };
    for ([_]Case{
        .{ .environment = null, .solid = true, .glass = true, .sky = false, .name = null, .binds = 2 },
        .{ .environment = pending, .solid = true, .glass = true, .sky = false, .name = null, .binds = 2 },
        // Nothing to draw but the sky: it is still recorded.
        .{ .environment = written, .solid = false, .glass = false, .sky = true, .name = name, .binds = 1 },
        .{ .environment = written, .solid = true, .glass = false, .sky = true, .name = name, .binds = 2 },
        // Between them: the blended draw binds its pipeline again after the sky's.
        .{ .environment = written, .solid = true, .glass = true, .sky = true, .name = name, .binds = 3 },
        .{ .environment = written, .solid = false, .glass = true, .sky = true, .name = name, .binds = 2 },
        .{ .environment = unnamed, .solid = true, .glass = true, .sky = true, .name = null, .binds = 3 },
    }) |case| {
        var view = testView(32);
        view.environment = case.environment;
        try fx.renderer.begin(view);
        if (case.solid) try fx.renderer.drawMesh(.{ .mesh = quad, .material = solid, .world = Mat4.translation(.init(0, 0, -3)) });
        if (case.glass) try fx.renderer.drawMesh(.{ .mesh = quad, .material = glass, .world = Mat4.translation(.init(0, 0, -2)) });
        try finishTestFrame(&fx);
        const stats = fx.renderer.frameStats();
        try testing.expectEqual(case.sky, stats.sky_drawn);
        try testing.expectEqual(case.name, stats.environment);
        try testing.expectEqual(case.binds, stats.pipeline_binds);
        // The sky is not a mesh draw.
        try testing.expectEqual(@as(u32, @intFromBool(case.solid)) + @intFromBool(case.glass), stats.draws);
    }
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

/// What the sky pass writes at pixel (x, y) of a 32-pixel `testView` turned by `rotation`: the
/// cube's top level along the view ray, turned back by the yaw, times the intensity and the
/// pre-exposure.
fn skyOracle(cube: *const asset.environment.Prefiltered, view: FrameView, x: usize, y: usize) [3]f32 {
    const d = Mat4.fromQuat(view.camera.rotation).mulDirection(Vec3.init((@as(f32, @floatFromInt(x)) + 0.5) / 16 - 1, 1 - (@as(f32, @floatFromInt(y)) + 0.5) / 16, -1)).normalize();
    const e = lighting.environmentDirection(d, @cos(view.environment_rotation), @sin(view.environment_rotation));
    const radiance = cube.sample(.{ e.x, e.y, e.z }, 0);
    const scale = view.environment_intensity * lighting.exposureScale(view.exposure_ev100);
    return .{ radiance[0] * scale, radiance[1] * scale, radiance[2] * scale };
}

/// Whether pixel (x, y)'s view ray is clear of a face's edge, where the GPU's seamless filter
/// and the oracle's clamp part (as the rough-surface test's rule).
fn skyAwayFromEdge(view: FrameView, x: usize, y: usize) bool {
    const d = Mat4.fromQuat(view.camera.rotation).mulDirection(Vec3.init((@as(f32, @floatFromInt(x)) + 0.5) / 16 - 1, 1 - (@as(f32, @floatFromInt(y)) + 0.5) / 16, -1));
    const e = lighting.environmentDirection(d, @cos(view.environment_rotation), @sin(view.environment_rotation));
    const a = [3]f32{ @abs(e.x), @abs(e.y), @abs(e.z) };
    const major = @max(a[0], @max(a[1], a[2]));
    return a[0] + a[1] + a[2] - major <= major;
}

test "the sky shows each of the six faces in place, by yaw and by the camera's turn, at 1x and 4x" {
    if (rhi.backend == .null) return;
    var prefiltered = try testEnvironment(testing.allocator, true, 64);
    defer prefiltered.deinit(testing.allocator);
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const format = fx.device.capabilities().surface_format;
        const handle = try fx.renderer.createEnvironment(null);
        try fx.renderer.writeEnvironment(handle, &prefiltered, "faces");
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        // The camera looks down -Z: a yaw turns it onto +X (a quarter), -X (minus a quarter) and
        // +Z (a half), and a pitch about +X onto +Y and -Y.
        const Case = struct { face: usize, yaw: f32 = 0, pitch: f32 = 0, ev: ?f32 = null, intensity: f32 = 1 };
        const quarter = std.math.pi / 2.0;
        for ([_]Case{
            .{ .face = 5 },                     .{ .face = 0, .yaw = quarter, .intensity = 1.4 }, .{ .face = 1, .yaw = -quarter },
            .{ .face = 4, .yaw = std.math.pi }, .{ .face = 2, .pitch = 1.2, .ev = -0.5 },         .{ .face = 3, .pitch = -1.2, .yaw = 0.3 },
        }) |case| {
            var view = testView(material_test_size);
            view.environment = handle;
            view.environment_rotation = case.yaw;
            view.environment_intensity = case.intensity;
            view.exposure_ev100 = case.ev;
            view.camera.rotation = core.math.Quat.fromAxisAngle(.init(1, 0, 0), case.pitch);
            try fx.renderer.begin(view);
            const bytes = try cascadeReadback(&fx, readback, null);
            try testing.expect(fx.renderer.frameStats().sky_drawn);
            var checked: usize = 0;
            for ([_][2]usize{ .{ 16, 16 }, .{ 13, 18 }, .{ 19, 14 }, .{ 9, 22 }, .{ 24, 9 } }) |xy| {
                if (!skyAwayFromEdge(view, xy[0], xy[1])) continue;
                const actual = readTexel(&bytes, xy[0], xy[1]);
                try expectDisplayTexel(displayTexel(format, skyOracle(&prefiltered, view, xy[0], xy[1])), actual);
                checked += 1;
            }
            try testing.expect(checked >= 3);
            // In place: the centre's face's high channels read brighter than its low ones.
            const colour = env_face_colours[case.face];
            const actual = readTexel(&bytes, 16, 16);
            const channel = if (format == .bgra8_unorm or format == .bgra8_unorm_srgb) [3]usize{ 2, 1, 0 } else [3]usize{ 0, 1, 2 };
            for (0..3) |hi| for (0..3) |lo| if (colour[hi] > colour[lo]) {
                try testing.expect(actual[channel[hi]] > actual[channel[lo]] + 40);
            };
        }
    }
}

test "the sky is read back behind geometry and through glass, and is absent with no environment, at 1x and 4x" {
    if (rhi.backend == .null) return;
    var prefiltered = try testEnvironment(testing.allocator, true, 64);
    defer prefiltered.deinit(testing.allocator);
    var gradient = try testEnvironment(testing.allocator, false, 64);
    defer gradient.deinit(testing.allocator);
    for ([_]u32{ 1, 4 }) |samples| {
        var fx = try TestFixture.init(samples, material_test_size);
        defer fx.deinit();
        const format = fx.device.capabilities().surface_format;
        const quad = try envQuad(&fx.renderer);
        const faces = try fx.renderer.createEnvironment(null);
        try fx.renderer.writeEnvironment(faces, &prefiltered, "faces");
        const yard = try fx.renderer.createEnvironment(null);
        try fx.renderer.writeEnvironment(yard, &gradient, "gradient");
        const pending = try fx.renderer.createEnvironment(null);
        const readback = try fx.device.createBuffer(.{ .size = material_test_bytes, .usage = .{ .copy_dst = true }, .memory = .readback });
        defer fx.device.destroyBuffer(readback);
        // Unlit, so neither is pre-exposed: an opaque wall on the left, glass on the right.
        const wall_colour = [3]f32{ 0.9, 0.1, 0.05 };
        const glass_colour = [4]f32{ 0.2, 0.6, 0.9, 0.5 };
        const wall = try fx.renderer.createMaterial(.{ .base_color = .{ wall_colour[0], wall_colour[1], wall_colour[2], 1 } }, "wall");
        const glass = try fx.renderer.createMaterial(.{ .base_color = glass_colour, .alpha_mode = .blend }, "glass");
        // At z = -2 a pixel spans an eighth of a metre: the wall covers x below 8, the glass
        // x from 24, and the sky shows between.
        const strip = Mat4.scaling(.init(1, 3, 1));
        const Case = struct { environment: ?EnvironmentHandle, cube: ?*const asset.environment.Prefiltered, yaw: f32 = 0, intensity: f32 = 1 };
        for ([_]Case{
            .{ .environment = faces, .cube = &prefiltered },
            .{ .environment = faces, .cube = &prefiltered, .yaw = 0.35, .intensity = 1.6 },
            .{ .environment = yard, .cube = &gradient, .yaw = 2 },
            .{ .environment = pending, .cube = null },
            .{ .environment = null, .cube = null },
        }) |case| {
            var view = testView(material_test_size);
            view.environment = case.environment;
            view.environment_rotation = case.yaw;
            view.environment_intensity = case.intensity;
            view.exposure_ev100 = 0.5;
            try fx.renderer.begin(view);
            try fx.renderer.drawMesh(.{ .mesh = quad, .material = wall, .world = Mat4.translation(.init(-2, 0, -2)).mul(strip) });
            try fx.renderer.drawMesh(.{ .mesh = quad, .material = glass, .world = Mat4.translation(.init(2, 0, -2)).mul(strip) });
            const bytes = try cascadeReadback(&fx, readback, null);
            try testing.expectEqual(case.cube != null, fx.renderer.frameStats().sky_drawn);
            const clear = [3]f32{ view.clear_color[0], view.clear_color[1], view.clear_color[2] };
            // Behind nothing: the sky, or the clear colour without one.
            for ([_][2]usize{ .{ 16, 16 }, .{ 12, 10 }, .{ 19, 23 } }) |xy| {
                if (case.cube != null and !skyAwayFromEdge(view, xy[0], xy[1])) continue;
                const expected = if (case.cube) |cube| skyOracle(cube, view, xy[0], xy[1]) else clear;
                try expectDisplayTexel(displayTexel(format, expected), readTexel(&bytes, xy[0], xy[1]));
            }
            // Behind the wall: the wall alone, the sky drawn nowhere it covers.
            for ([_][2]usize{ .{ 3, 16 }, .{ 5, 4 } }) |xy| try expectDisplayTexel(displayTexel(format, wall_colour), readTexel(&bytes, xy[0], xy[1]));
            // Through the glass: premultiplied glass over the sky behind it.
            for ([_][2]usize{ .{ 27, 16 }, .{ 28, 25 } }) |xy| {
                if (case.cube != null and !skyAwayFromEdge(view, xy[0], xy[1])) continue;
                const behind = if (case.cube) |cube| skyOracle(cube, view, xy[0], xy[1]) else clear;
                var expected: [3]f32 = undefined;
                for (&expected, 0..) |*v, i| v.* = glass_colour[i] * glass_colour[3] + behind[i] * (1 - glass_colour[3]);
                try expectDisplayTexel(displayTexel(format, expected), readTexel(&bytes, xy[0], xy[1]));
            }
        }
    }
}

// -- pictures (`second3d.md` §8) ---------------------------------------------------------

/// Prepares and records one frame of `view` with a lit plane and box in it, and submits it.
/// Returns its number.
fn pictureFrame(fx: *TestFixture, view: FrameView, scene: PictureScene) !u64 {
    try fx.renderer.begin(view);
    try fx.renderer.addLight(.{ .kind = .directional, .color = .{ 1, 0.9, 0.8 }, .intensity = 3, .world = Mat4.fromQuat(core.math.Quat.fromAxisAngle(.init(1, 0, 0), -0.6)) });
    try fx.renderer.addLight(.{ .kind = .point, .color = .{ 0.3, 0.6, 1 }, .intensity = 3, .range = 5, .world = Mat4.translation(.init(0, 0.5, -0.5)) });
    try fx.renderer.drawMesh(.{ .mesh = scene.plane, .material = scene.warm, .world = Mat4.mul(Mat4.translation(.init(0.65, 0.2, 0)), Mat4.scaling(.init(0.45, 0.8, 1))) });
    try fx.renderer.drawMesh(.{ .mesh = scene.box, .material = scene.cool, .world = Mat4.translation(.init(-0.65, -0.3, 0)) });
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    try cmd.submit();
    try fx.device.endFrame();
    return frame.index;
}

const PictureScene = struct {
    plane: MeshHandle,
    box: MeshHandle,
    warm: MaterialHandle,
    cool: MaterialHandle,

    fn init(renderer: *Renderer) !PictureScene {
        return .{
            .plane = try litQuad(renderer, 0),
            .box = try litBox(renderer),
            .warm = try renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.7, 0.3, 0.1, 1 }, .roughness = 0.6, .emissive = .{ 0.4, 0.1, 0 } }, "picture warm"),
            .cool = try renderer.createMaterial(.{ .shading = lit_id, .base_color = .{ 0.2, 0.5, 0.8, 1 }, .metallic = 0.3, .roughness = 0.5 }, "picture cool"),
        };
    }
};

fn pictureView(width: u32, height: u32) FrameView {
    var view = testView(width);
    view.target_size = .{ .width = width, .height = height };
    view.ambient = .{ 0.2, 0.3, 0.4 };
    // Seen through: a picture is opaque whatever the frame's alpha is.
    view.clear_color[3] = 0.25;
    return view;
}

fn expectNoPicture(want: capture_mod.NoPicture, got: capture_mod.Capture) !void {
    try testing.expectEqual(capture_mod.Capture{ .no_picture = want }, got);
}

fn expectPicture(fx: *TestFixture, frame: u64, size: Extent2D) !void {
    var got = fx.renderer.takeCapture(testing.allocator);
    try testing.expect(got == .picture);
    defer got.picture.image.deinit(testing.allocator);
    try testing.expectEqual(frame, got.picture.frame);
    try testing.expectEqual(size.width, got.picture.image.width);
    try testing.expectEqual(size.height, got.picture.image.height);
    try testing.expectEqual(@as(usize, size.width) * size.height * 4, got.picture.image.pixels.len);
    for (0..got.picture.image.pixels.len / 4) |i| try testing.expectEqual(@as(u8, 255), got.picture.image.pixels[i * 4 + 3]);
    // The null backend draws nothing, so its picture is black, whole and of the right size.
    if (rhi.backend == .null) try testing.expect(std.mem.allEqual(u8, got.picture.image.pixels[0..3], 0));
}

test "a picture comes when its frame's slot does, and only the frame it is of records more" {
    var fx = try TestFixture.init(1, 1280);
    defer fx.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    const view = pictureView(1280, 720);
    const size: Extent2D = .{ .width = 320, .height = 180 };
    const bloom = try fx.renderer.createTone(.{ .bloom = .{ .strength = 0.2, .radius = 1 } });
    defer fx.renderer.destroyTone(bloom);
    var glowing = view;
    glowing.tone = bloom;

    try testing.expect(fx.renderer.takeCapture(testing.allocator) == .idle);
    // One pass, whether the frame blooms or not.
    for ([_]FrameView{ view, glowing }) |v| {
        const before = if (rhi.backend == .null) fx.device.recorded else {};
        _ = try pictureFrame(&fx, v, scene);
        const plain = if (rhi.backend == .null) fx.device.recorded.since(before) else {};
        if (rhi.backend == .null and v.tone == null) try testing.expectEqual(@TypeOf(plain){ .passes = 2, .draws = 3, .copies = 0 }, plain);

        try fx.renderer.requestCapture(size);
        try testing.expectError(error.CaptureInFlight, fx.renderer.requestCapture(size));
        try testing.expect(fx.renderer.takeCapture(testing.allocator) == .pending);
        const start = if (rhi.backend == .null) fx.device.recorded else {};
        const asked = try pictureFrame(&fx, v, scene);
        if (rhi.backend == .null) {
            const drawn = fx.device.recorded.since(start);
            try testing.expectEqual(plain.passes + 1, drawn.passes);
            try testing.expectEqual(plain.draws + 1, drawn.draws);
            // The picture's rows, and its ticket.
            try testing.expectEqual(plain.copies + 2, drawn.copies);
        }
        // Two frames in flight: the next frame has the other slot, and is a frame like any other.
        for ([_]bool{ false, true }) |ready| {
            try testing.expect(fx.renderer.takeCapture(testing.allocator) == .pending);
            const again = if (rhi.backend == .null) fx.device.recorded else {};
            _ = try pictureFrame(&fx, v, scene);
            if (rhi.backend == .null) try testing.expectEqual(plain, fx.device.recorded.since(again));
            if (ready) break;
        }
        try testing.expectError(error.CaptureInFlight, fx.renderer.requestCapture(size));
        try expectPicture(&fx, asked, size);
        try testing.expect(fx.renderer.takeCapture(testing.allocator) == .idle);
    }
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a frame no picture is asked of makes no target for one, the first makes no pipeline, and a second picture reuses the first's" {
    var fx = try TestFixture.init(1, 256);
    defer fx.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    const view = pictureView(256, 144);
    _ = try pictureFrame(&fx, view, scene);
    const c = &fx.renderer.capture;
    try testing.expect(c.target.isNone() and c.readback.isNone() and c.ticket.isNone() and c.lit.isNone());
    const size: Extent2D = .{ .width = 64, .height = 36 };
    // Compiling one in a frame can hold it for tens of milliseconds, so `init` did.
    const pipelines = if (rhi.backend == .null) fx.device.pipelines.count() else {};
    var made: [3]u64 = undefined;
    for (0..2) |n| {
        try fx.renderer.requestCapture(size);
        const asked = try pictureFrame(&fx, view, scene);
        for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
        try expectPicture(&fx, asked, size);
        const now = [3]u64{ c.target.bits(), c.readback.bits(), c.lit.bits() };
        if (n == 0) made = now else try testing.expectEqual(made, now);
    }
    if (rhi.backend == .null) try testing.expectEqual(pipelines, fx.device.pipelines.count());
    // Another size remakes the target.
    try fx.renderer.requestCapture(.{ .width = 32, .height = 32 });
    const asked = try pictureFrame(&fx, view, scene);
    for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
    try expectPicture(&fx, asked, .{ .width = 32, .height = 32 });
    try testing.expect(c.target.bits() != made[0]);
}

test "a picture's size is refused outside its bounds, and asks for nothing" {
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    for ([_]Extent2D{ .{ .width = 0, .height = 0 }, .{ .width = 320, .height = 8 }, .{ .width = 8, .height = 180 }, .{ .width = 4096, .height = 180 }, .{ .width = 320, .height = std.math.maxInt(u32) } }) |size| {
        try testing.expectError(error.InvalidCaptureSize, fx.renderer.requestCapture(size));
        try testing.expect(fx.renderer.takeCapture(testing.allocator) == .idle);
    }
}

test "a request no frame answers ends as no picture, and the next is unharmed" {
    var fx = try TestFixture.init(1, 256);
    defer fx.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    const view = pictureView(256, 144);
    const size: Extent2D = .{ .width = 64, .height = 36 };

    // Minimised before its frame: every acquisition is refused, and nothing prepares.
    try fx.renderer.requestCapture(size);
    for (0..capture_mod.patience - 1) |_| {
        try fx.renderer.begin(view);
        if (rhi.backend == .null) {
            fx.device.faults.begin_frame = error.SurfaceUnavailable;
            try testing.expectError(error.SurfaceUnavailable, fx.device.beginFrame());
        }
        try testing.expect(fx.renderer.takeCapture(testing.allocator) == .pending);
    }
    try expectNoPicture(.no_frame, fx.renderer.takeCapture(testing.allocator));
    try testing.expect(fx.renderer.takeCapture(testing.allocator) == .idle);

    // Minimised after it: drawn, and its slot never comes round. What it was drawn into is let
    // go, so it cannot write into the next picture's buffer.
    try fx.renderer.requestCapture(size);
    _ = try pictureFrame(&fx, view, scene);
    for (0..capture_mod.patience - 1) |_| try testing.expect(fx.renderer.takeCapture(testing.allocator) == .pending);
    try expectNoPicture(.no_frame, fx.renderer.takeCapture(testing.allocator));
    try testing.expect(fx.renderer.capture.readback.isNone());

    // A few frames refused, and then one drawn: the picture is that one's.
    try fx.renderer.requestCapture(size);
    for (0..5) |_| try testing.expect(fx.renderer.takeCapture(testing.allocator) == .pending);
    const asked = try pictureFrame(&fx, view, scene);
    for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
    try expectPicture(&fx, asked, size);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a frame prepared and never recorded leaves its picture to the next, and a resize loses none" {
    var fx = try TestFixture.init(1, 256);
    defer fx.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    const size: Extent2D = .{ .width = 64, .height = 36 };
    try fx.renderer.requestCapture(size);
    try fx.renderer.begin(pictureView(200, 160));
    const abandoned = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, abandoned);
    cmd.discard();
    try fx.device.endFrame();
    // The window changes size before the picture's frame, and again before its slot returns: as
    // many reads as before, of a new target.
    try testing.expectEqual(@as(u32, 2), fx.renderer.capture.plan.taps);
    const asked = try pictureFrame(&fx, pictureView(180, 150), scene);
    try testing.expectEqual(@as(u32, 2), fx.renderer.capture.plan.taps);
    try testing.expect(asked > abandoned.index);
    for (0..2) |_| _ = try pictureFrame(&fx, pictureView(128, 256), scene);
    try expectPicture(&fx, asked, size);
    if (rhi.backend == .null) try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a frame that fails after its picture is recorded gives no picture, never an older one" {
    var fx = try TestFixture.init(1, 256);
    defer fx.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    const view = pictureView(256, 144);
    const size: Extent2D = .{ .width = 64, .height = 36 };
    // An older picture, whose bytes stay in the buffer.
    try fx.renderer.requestCapture(size);
    const older = try pictureFrame(&fx, view, scene);
    for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
    try expectPicture(&fx, older, size);

    // Recording refused: the frame's error is the caller's, and the picture is over.
    try fx.renderer.requestCapture(size);
    try fx.renderer.begin(view);
    {
        const frame = try fx.device.beginFrame();
        const cmd = try fx.device.beginCommandBuffer();
        try fx.renderer.prepare(cmd, frame);
        fx.device.destroyBuffer(fx.renderer.capture.ticket);
        try testing.expectError(error.InvalidHandle, fx.renderer.recordFrame(cmd, frame, false));
        cmd.discard();
        try fx.device.endFrame();
    }
    try expectNoPicture(.frame_failed, fx.renderer.takeCapture(testing.allocator));
    fx.renderer.capture.ticket = .none;
    fx.renderer.capture.dropTargets(fx.device);

    // Recorded and thrown away: only the ticket can tell, which null's copies do not carry.
    if (rhi.backend == .null) return;
    try fx.renderer.requestCapture(size);
    const good = try pictureFrame(&fx, view, scene);
    for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
    try expectPicture(&fx, good, size);
    try fx.renderer.requestCapture(size);
    try fx.renderer.begin(view);
    const frame = try fx.device.beginFrame();
    const cmd = try fx.device.beginCommandBuffer();
    try fx.renderer.prepare(cmd, frame);
    try fx.renderer.recordFrame(cmd, frame, false);
    cmd.discard();
    try fx.device.endFrame();
    for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
    try expectNoPicture(.frame_failed, fx.renderer.takeCapture(testing.allocator));
}

test "a frame too long for its picture, and a host with no memory, are answered by name" {
    if (rhi.backend != .null) return;
    var fx = try TestFixture.init(1, 4096);
    defer fx.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    try fx.renderer.requestCapture(.{ .width = 320, .height = 180 });
    _ = try pictureFrame(&fx, pictureView(4096, 16), scene);
    try expectNoPicture(.frame_shape, fx.renderer.takeCapture(testing.allocator));

    // The bytes: the caller's allocator.
    const view = pictureView(256, 144);
    const size: Extent2D = .{ .width = 64, .height = 36 };
    try fx.renderer.requestCapture(size);
    for (0..3) |_| _ = try pictureFrame(&fx, view, scene);
    try expectNoPicture(.no_memory, fx.renderer.takeCapture(testing.failing_allocator));
    try testing.expect(fx.renderer.takeCapture(testing.allocator) == .idle);
    try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

test "a picture whose targets cannot be made leaves its frame whole, at every allocation" {
    if (rhi.backend != .null) return;
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const device = try rhi.Device.init(failing.allocator(), .{ .surface_size = .{ .width = 256, .height = 256 }, .frames_in_flight = 2 });
    var fx: TestFixture = .{ .device = device, .renderer = undefined, .material = .none };
    defer fx.device.deinit();
    fx.renderer = try .init(testing.allocator, device, .{ .frames_in_flight = 2, .sample_count = 1 });
    defer fx.renderer.deinit();
    const scene = try PictureScene.init(&fx.renderer);
    const tone = try fx.renderer.createTone(.{ .bloom = .{ .strength = 0.2 } });
    defer fx.renderer.destroyTone(tone);
    var view = pictureView(256, 144);
    view.tone = tone;
    _ = try pictureFrame(&fx, view, scene);
    const size: Extent2D = .{ .width = 32, .height = 18 };
    const textures = device.textures.count();
    const groups = device.bind_groups.count();
    var refused: usize = 0;
    while (true) : (refused += 1) {
        try fx.renderer.requestCapture(size);
        failing.fail_index = failing.alloc_index + refused;
        fx.renderer.prepareCapture();
        failing.fail_index = std.math.maxInt(usize);
        const made = fx.renderer.capture.phase == .prepared;
        _ = try pictureFrame(&fx, view, scene);
        if (made) break;
        try expectNoPicture(.no_memory, fx.renderer.takeCapture(testing.allocator));
        fx.renderer.capture.deinit(fx.device);
        try testing.expectEqual(textures, device.textures.count());
        try testing.expectEqual(groups, device.bind_groups.count());
    }
    // Its target, its two buffers and its source, less what a pool already had room for.
    try testing.expect(refused >= 3);
    try testing.expectEqual(@as(usize, 0), fx.device.violationCount());
}

/// The frame just drawn's HDR target, copied texel for texel into one that can be read back.
fn readHdr(fx: *TestFixture, width: u32, height: u32) !tone_mod.Image {
    const device = fx.device;
    const copy = try device.createTexture(.{ .size = .{ .width = width, .height = height }, .format = .rgba16_float, .usage = .{ .render_target = true, .copy_src = true } });
    defer device.destroyTexture(copy);
    // The bloom chain's up pass is its level plus a tent of the next: with black for the next,
    // it is the level.
    const group = try device.createBindGroup(.{ .layout = fx.renderer.bloom_up_layout, .entries = &.{
        .{ .binding = 0, .resource = .{ .sampled_texture = fx.renderer.hdr_target } },
        .{ .binding = 1, .resource = .{ .sampler = fx.renderer.bloom_sampler } },
        .{ .binding = 2, .resource = .{ .sampled_texture = fx.renderer.tone_lut_fallback } },
    } });
    defer device.destroyBindGroup(group);
    const readback = try device.createBuffer(.{ .size = @as(u64, width) * height * 8, .usage = .{ .copy_dst = true }, .memory = .readback });
    defer device.destroyBuffer(readback);
    const cmd = try device.beginCommandBuffer();
    {
        const pass = try cmd.beginRenderPass(.{ .color = &.{.{ .texture = copy, .load = .discard, .store = .store, .initial_state = .undefined, .final_state = .copy_src }} });
        defer pass.end();
        pass.setViewport(.{ .width = @floatFromInt(width), .height = @floatFromInt(height) });
        pass.setScissor(.{ .width = width, .height = height });
        pass.setPipeline(fx.renderer.bloom_up_pipeline);
        pass.setBindGroup(0, group);
        pass.setInlineConstants(std.mem.asBytes(&BloomConstants{ .parameters = .{ 1, 0, 0, 0 } }));
        pass.draw(.{ .vertex_count = 3 });
    }
    try cmd.copyTextureToBuffer(.{ .src = copy, .size = .{ .width = width, .height = height }, .dst = readback });
    try cmd.submit();
    device.waitIdle();
    const out = try tone_mod.Image.init(testing.allocator, width, height);
    const mapped = try device.mapBuffer(readback);
    defer device.unmapBuffer(readback);
    for (out.texels, 0..) |*t, i| {
        const texel = std.mem.bytesAsValue([4]f16, mapped[i * 8 ..][0..8]).*;
        t.* = .{ texel[0], texel[1], texel[2] };
    }
    return out;
}

/// The mean of `taps` by `taps` linear reads of `image`, spread evenly over `span` about (u, v).
fn averaged(image: tone_mod.Image, u: f32, v: f32, span: [2]f32, taps: u32) [3]f32 {
    const n: f32 = @floatFromInt(taps);
    var sum: @Vector(3, f32) = @splat(0);
    for (0..taps) |y| for (0..taps) |x| {
        sum += image.sample(u + ((@as(f32, @floatFromInt(x)) + 0.5) / n - 0.5) * span[0], v + ((@as(f32, @floatFromInt(y)) + 0.5) / n - 0.5) * span[1]);
    };
    return sum / @as(@Vector(3, f32), @splat(n * n));
}

test "a picture's bytes are its texels, every one opaque, at any length" {
    var in: [4 * 37]u8 = undefined;
    for (&in, 0..) |*b, i| b.* = @truncate(i * 7 + 1);
    for (0..38) |texels| {
        var out: [4 * 37 + 1]u8 = @splat(0xaa);
        Renderer.copyOpaque(out[0 .. texels * 4], in[0 .. texels * 4]);
        for (out[0 .. texels * 4], in[0 .. texels * 4], 0..) |got, want, i| try testing.expectEqual(if (i % 4 == 3) 255 else want, got);
        try testing.expectEqual(@as(u8, 0xaa), out[texels * 4]);
    }
}

// The reference is the frame at its full size, read back before any tone, then averaged, cropped
// and toned on the CPU by `tone.zig`, whose every function the tone readbacks already hold.
test "a lit frame's picture is the frame averaged, cropped and toned as its CPU reference, at 1x and 4x" {
    if (rhi.backend == .null) return;
    const gpa = testing.allocator;
    var lut = try makeTestLut(gpa, 17);
    defer lut.deinit(gpa);
    const graded = tone_mod.fold(.{ .temperature = 5200, .tint = 0.1, .contrast = 1.1, .saturation = 0.9, .slope = .{ 1.1, 1, 0.9 }, .offset = .{ 0.01, 0, 0 }, .power = .{ 1, 1.1, 0.9 } });
    const cases = [_]struct { frame: Extent2D, size: Extent2D, taps: u32, ev: ?f32 = null, tone: ?ToneDesc = null }{
        .{ .frame = .{ .width = 256, .height = 144 }, .size = .{ .width = 64, .height = 36 }, .taps = 2 },
        // Cropped at the sides, at no whole number of texels, with everything a tone has.
        .{ .frame = .{ .width = 250, .height = 100 }, .size = .{ .width = 64, .height = 36 }, .taps = 2, .ev = 0.5, .tone = .{ .curve = .agx, .grade = graded, .lut = &lut, .bloom = .{ .strength = 0.3, .radius = 1.5 } } },
        // Cropped above and below, and more reads than two.
        .{ .frame = .{ .width = 200, .height = 256 }, .size = .{ .width = 24, .height = 16 }, .taps = 5, .ev = -0.5, .tone = .{ .bloom = .{ .strength = 0.4 } } },
        // Nothing to average.
        .{ .frame = .{ .width = 96, .height = 96 }, .size = .{ .width = 80, .height = 45 }, .taps = 1, .tone = .{ .curve = .agx, .bloom = .{ .strength = 0.2 } } },
    };
    for ([_]u32{ 1, 4 }) |samples| for (cases) |case| {
        var fx = try TestFixture.init(samples, 256);
        defer fx.deinit();
        const scene = try PictureScene.init(&fx.renderer);
        var view = pictureView(case.frame.width, case.frame.height);
        view.exposure_ev100 = case.ev;
        if (case.tone) |desc| view.tone = try fx.renderer.createTone(desc);
        try fx.renderer.requestCapture(case.size);
        const asked = try pictureFrame(&fx, view, scene);
        try testing.expectEqual(case.taps, fx.renderer.capture.plan.taps);
        const full = try readHdr(&fx, case.frame.width, case.frame.height);
        // The lit scene is in it: a picture of an empty frame would prove nothing.
        var low: f32 = 1e9;
        var high: f32 = 0;
        for (full.texels) |t| {
            low = @min(low, t[1]);
            high = @max(high, t[1]);
        }
        try testing.expect(high > 5 * low);
        defer full.deinit(gpa);
        const glow: ?tone_mod.Image = if (case.tone != null and case.tone.?.bloom != null) (try tone_mod.bloomChain(gpa, full, case.tone.?.bloom.?.radius, true)).? else null;
        defer if (glow) |g| g.deinit(gpa);

        for (0..2) |_| _ = try pictureFrame(&fx, view, scene);
        var got = fx.renderer.takeCapture(gpa);
        try testing.expect(got == .picture);
        defer got.picture.image.deinit(gpa);
        try testing.expectEqual(asked, got.picture.frame);

        const fw: f32 = @floatFromInt(case.frame.width);
        const fh: f32 = @floatFromInt(case.frame.height);
        const pw: f32 = @floatFromInt(case.size.width);
        const ph: f32 = @floatFromInt(case.size.height);
        const scale = @min(fw / pw, fh / ph);
        for (0..case.size.height) |y| for (0..case.size.width) |x| {
            const u = 0.5 + (@as(f32, @floatFromInt(x)) + 0.5 - pw / 2) * scale / fw;
            const v = 0.5 + (@as(f32, @floatFromInt(y)) + 0.5 - ph / 2) * scale / fh;
            const span = [2]f32{ scale / fw, scale / fh };
            var color = averaged(full, u, v, span, case.taps);
            if (glow) |g| color = tone_mod.bloomMix(color, averaged(g, u, v, span, case.taps), case.tone.?.bloom.?.strength);
            const desc = case.tone orelse ToneDesc{};
            const expected = displayToned(.rgba8_unorm_srgb, tone_mod.tonePixel(desc.curve, desc.grade, if (desc.lut) |l| l.* else null, color));
            const read = got.picture.image.pixel(@intCast(x), @intCast(y)).*;
            if (!texelMatches(expected, read)) {
                std.debug.print("picture: {d}x{d} of {d}x{d} at {d}x, pixel {d},{d}: expected {any}, read {any}\n", .{ case.size.width, case.size.height, case.frame.width, case.frame.height, samples, x, y, expected, read });
                return error.TestUnexpectedResult;
            }
        };
    };
}

test "a frame whose picture is taken shows the surface it would have shown" {
    if (rhi.backend == .null) return;
    var fx = try TestFixture.init(1, material_test_size);
    defer fx.deinit();
    const tone = try fx.renderer.createTone(.{ .curve = .agx, .bloom = .{ .strength = 0.5 } });
    defer fx.renderer.destroyTone(tone);
    for ([_]?ToneHandle{ null, tone }) |named| {
        const plain = try toneSceneHash(1, named, &fx);
        try fx.renderer.requestCapture(.{ .width = 16, .height = 16 });
        // Its first frame is the picture's.
        try testing.expectEqual(plain, try toneSceneHash(1, named, &fx));
        var got = fx.renderer.takeCapture(testing.allocator);
        try testing.expect(got == .picture);
        got.picture.image.deinit(testing.allocator);
    }
}
