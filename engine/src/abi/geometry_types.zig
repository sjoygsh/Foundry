//! v10's runtime geometry (`docs/design/public-api-v10.md` §5), exactly as `foundry.h` states it.

const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

pub const Mesh = types.Opaque("runtime mesh");
pub const Texture = types.Opaque("runtime texture");
pub const Material = types.Opaque("runtime material");

pub const pending: u32 = 0;
pub const ready: u32 = 1;
pub const failed: u32 = 2;

pub const mesh_generate_tangents: u32 = 1;

pub const Submesh = extern struct { first_index: u32 = 0, index_count: u32 = 0 };

/// `FoundryRuntimeMeshDesc`, 80 bytes.
pub const MeshDesc = extern struct {
    size: u32 = @sizeOf(MeshDesc),
    flags: u32 = 0,
    positions: ?[*]const d3.Vec3 = null,
    normals: ?[*]const d3.Vec3 = null,
    tangents: ?[*]const [4]f32 = null,
    uvs: ?[*]const [2]f32 = null,
    colors: ?[*]const [4]f32 = null,
    indices: ?[*]const u32 = null,
    vertex_count: u32 = 0,
    index_count: u32 = 0,
    submeshes: ?[*]const Submesh = null,
    submesh_count: u32 = 0,
    reserved: u32 = 0,
};

/// `FoundryRuntimeTextureDesc`, 48 bytes.
pub const TextureDesc = extern struct {
    size: u32 = @sizeOf(TextureDesc),
    width: u32 = 0,
    height: u32 = 0,
    /// 0 sRGB, 1 linear.
    color_space: u32 = 0,
    /// 0 linear, 1 nearest.
    filter: u32 = 0,
    /// 0 repeat, 1 clamp, 2 mirror.
    wrap: u32 = 0,
    mipmaps: u32 = 0,
    reserved: u32 = 0,
    pixels: ?[*]const u8 = null,
    pixel_bytes: u64 = 0,
};

pub const TextureRef = extern struct { content: types.ContentId = .none, runtime: Texture = .none };
pub const MaterialRef = extern struct { content: types.ContentId = .none, runtime: Material = .none };

pub const material_double_sided: u32 = 1;
pub const material_no_shadow: u32 = 2;

/// `FoundryRuntimeMaterialDesc`, 152 bytes.
pub const MaterialDesc = extern struct {
    size: u32 = @sizeOf(MaterialDesc),
    flags: u32 = 0,
    shading: types.ContentId = .none,
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    /// 0 opaque, 1 mask, 2 blend.
    alpha_mode: u32 = 0,
    alpha_cutoff: f32 = 0.5,
    metallic: f32 = 0,
    roughness: f32 = 1,
    normal_scale: f32 = 1,
    occlusion_strength: f32 = 1,
    emissive: [3]f32 = .{ 0, 0, 0 },
    emissive_strength: f32 = 1,
    base_color_texture: TextureRef = .{},
    metallic_roughness_texture: TextureRef = .{},
    normal_texture: TextureRef = .{},
    occlusion_texture: TextureRef = .{},
    emissive_texture: TextureRef = .{},
};
