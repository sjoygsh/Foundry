//! v10's runtime meshes, textures and materials, and what draws them
//! (`docs/design/public-api-v10.md` §5).
//!
//! **Every size is checked against the caller's limit before a byte is read,** and nothing here
//! answers by what the upload pool has done except the three `_state` calls, which a system may
//! not make.

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const render = @import("render3d");

const calls_public3d = @import("calls_public3d.zig");
const d3 = @import("public3d_types.zig");
const g = @import("geometry_types.zig");
const types = @import("types.zig");

const Result = types.Result;
const Mod = types.Mod;
const geometry = render.geometry;
const failure = calls_public3d.failure;

pub fn Of(comptime H: type) type {
    return struct {
        const Owners = calls_public3d.Of(H);

        // -- meshes --------------------------------------------------------------------

        pub fn runtimeMeshCreate(self: Mod, desc: ?*const g.MeshDesc, out: ?*g.Mesh) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (!h.hasRoom(self, .meshes, 1)) return .limit;
            const least = leastBytes(given) orelse return .invalid_argument;
            if (!h.hasRoom(self, .geometry_bytes, least)) return .limit;
            var mesh = build(set.gpa, given) catch |err| return meshFailure(err);
            // Generated tangents can add vertices, so the whole size is known only now.
            if (!h.hasRoom(self, .geometry_bytes, geometry.Geometry.meshBytes(mesh.mesh))) {
                mesh.deinit(set.gpa);
                return .limit;
            }
            const handle = set.createMesh(self.bits, mesh) catch |err| {
                mesh.deinit(set.gpa);
                return failure(err);
            };
            dst.* = .wrap(handle);
            return .ok;
        }

        pub fn runtimeMeshUpdate(mesh: g.Mesh, desc: ?*const g.MeshDesc) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const handle = mesh.unwrap(geometry.MeshHandle);
            const status = Owners.owner(h, set.meshOwner(handle));
            if (status != .ok) return status;
            const who = h.caller().?;
            const least = leastBytes(given) orelse return .invalid_argument;
            if (!h.hasRoom(who, .geometry_bytes, set.meshGrowth(handle, least))) return .limit;
            var built = build(set.gpa, given) catch |err| return meshFailure(err);
            if (!h.hasRoom(who, .geometry_bytes, set.meshGrowth(handle, geometry.Geometry.meshBytes(built.mesh)))) {
                built.deinit(set.gpa);
                return .limit;
            }
            set.updateMesh(handle, built) catch |err| {
                built.deinit(set.gpa);
                return failure(err);
            };
            return .ok;
        }

        pub fn runtimeMeshDestroy(mesh: g.Mesh) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const handle = mesh.unwrap(geometry.MeshHandle);
            const status = Owners.owner(h, set.meshOwner(handle));
            if (status != .ok) return status;
            set.destroyMesh(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn runtimeMeshState(mesh: g.Mesh, out: ?*u32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            if (H.inSystem()) return .refused;
            const handle = mesh.unwrap(geometry.MeshHandle);
            const status = Owners.owner(h, set.meshOwner(handle));
            if (status != .ok) return status;
            dst.* = stateOut(set.meshState(handle).?);
            return .ok;
        }

        // -- textures ------------------------------------------------------------------

        pub fn runtimeTextureCreate(self: Mod, desc: ?*const g.TextureDesc, out: ?*g.Texture) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (given.size != @sizeOf(g.TextureDesc) or given.reserved != 0 or given.mipmaps > 1) return .invalid_argument;
            const options: render.TextureOptions = .{
                .color_space = pick(asset.ColorSpace, &.{ .srgb, .linear }, given.color_space) orelse return .invalid_argument,
                .filter = pick(render.Filter, &.{ .linear, .nearest }, given.filter) orelse return .invalid_argument,
                .wrap = pick(render.Wrap, &.{ .repeat, .clamp, .mirror }, given.wrap) orelse return .invalid_argument,
                .mipmaps = given.mipmaps == 1,
            };
            const bytes = pixels(given.pixels, given.pixel_bytes, given.width, given.height) orelse return .invalid_argument;
            if (!h.hasRoom(self, .textures, 1)) return .limit;
            if (!h.hasRoom(self, .geometry_bytes, geometry.Geometry.textureBytes(given.width, given.height, options.mipmaps))) return .limit;
            dst.* = .wrap(set.createTexture(self.bits, given.width, given.height, bytes, options) catch |err| return failure(err));
            return .ok;
        }

        pub fn runtimeTextureWrite(texture: g.Texture, x: u32, y: u32, width: u32, height: u32, source: ?[*]const u8, size: u64) callconv(.c) Result {
            const given = source orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const handle = texture.unwrap(geometry.TextureHandle);
            const status = Owners.owner(h, set.textureOwner(handle));
            if (status != .ok) return status;
            const bytes = pixels(given, size, width, height) orelse return .invalid_argument;
            set.writeTexture(handle, .{ .x = x, .y = y, .width = width, .height = height }, bytes) catch |err| return failure(err);
            return .ok;
        }

        pub fn runtimeTextureDestroy(texture: g.Texture) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const handle = texture.unwrap(geometry.TextureHandle);
            const status = Owners.owner(h, set.textureOwner(handle));
            if (status != .ok) return status;
            set.destroyTexture(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn runtimeTextureState(texture: g.Texture, out: ?*u32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            if (H.inSystem()) return .refused;
            const handle = texture.unwrap(geometry.TextureHandle);
            const status = Owners.owner(h, set.textureOwner(handle));
            if (status != .ok) return status;
            dst.* = stateOut(set.textureState(handle).?);
            return .ok;
        }

        // -- materials -----------------------------------------------------------------

        pub fn runtimeMaterialCreate(self: Mod, desc: ?*const g.MaterialDesc, out: ?*g.Material) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            const values = materialValues(given) orelse return .invalid_argument;
            var textures: geometry.TextureSources = undefined;
            const named = textureSources(h, set, given, &textures);
            if (named != .ok) return named;
            if (!h.hasRoom(self, .materials, 1)) return .limit;
            dst.* = .wrap(set.createMaterial(self.bits, values, textures) catch |err| return failure(err));
            return .ok;
        }

        pub fn runtimeMaterialSet(material: g.Material, desc: ?*const g.MaterialDesc) callconv(.c) Result {
            const given = desc orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const handle = material.unwrap(geometry.MaterialHandle);
            const status = Owners.owner(h, set.materialOwner(handle));
            if (status != .ok) return status;
            const values = materialValues(given) orelse return .invalid_argument;
            var textures: geometry.TextureSources = undefined;
            const named = textureSources(h, set, given, &textures);
            if (named != .ok) return named;
            set.setMaterial(handle, values, textures) catch |err| return failure(err);
            return .ok;
        }

        pub fn runtimeMaterialDestroy(material: g.Material) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const handle = material.unwrap(geometry.MaterialHandle);
            const status = Owners.owner(h, set.materialOwner(handle));
            if (status != .ok) return status;
            set.destroyMaterial(handle) catch |err| return failure(err);
            return .ok;
        }

        pub fn runtimeMaterialState(material: g.Material, out: ?*u32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            if (H.inSystem()) return .refused;
            const handle = material.unwrap(geometry.MaterialHandle);
            const status = Owners.owner(h, set.materialOwner(handle));
            if (status != .ok) return status;
            dst.* = stateOut(set.materialState(handle).?);
            return .ok;
        }

        /// A material's textures, each compiled content or the caller's own.
        fn textureSources(h: *H, set: *geometry.Geometry, given: *const g.MaterialDesc, out: *geometry.TextureSources) Result {
            const refs = [5]g.TextureRef{ given.base_color_texture, given.metallic_roughness_texture, given.normal_texture, given.occlusion_texture, given.emissive_texture };
            for (refs, out) |ref, *source| {
                if (ref.runtime.isNone()) {
                    source.* = if (ref.content.isNone()) .none else .{ .content = ref.content };
                    continue;
                }
                if (!ref.content.isNone()) return .invalid_argument;
                const handle = ref.runtime.unwrap(geometry.TextureHandle);
                const status = Owners.owner(h, set.textureOwner(handle));
                if (status != .ok) return status;
                source.* = .{ .runtime = handle };
            }
            return .ok;
        }

        // -- instances -----------------------------------------------------------------

        pub fn render3dInstanceCreateMesh(self: Mod, mesh: g.Mesh, materials: ?[*]const g.MaterialRef, material_count: u32, world: ?*const d3.Mat4, out: ?*d3.Instance) callconv(.c) Result {
            const refs = materials orelse return .invalid_argument;
            const m = world orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.geometry() orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            var status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (material_count == 0 or material_count > render.instances.max_overrides) return .invalid_argument;
            const handle = mesh.unwrap(geometry.MeshHandle);
            status = Owners.owner(h, set.meshOwner(handle));
            if (status != .ok) return status;
            var sources: [render.instances.max_overrides]render.MaterialSource = undefined;
            for (refs[0..material_count], sources[0..material_count]) |ref, *source| {
                status = materialSource(h, set, ref, source);
                if (status != .ok) return status;
            }
            if (!h.hasRoom(self, .instances, 1)) return .limit;
            dst.* = .wrap(h.render3d_instances.?.createMesh(content, self.bits, handle, sources[0..material_count], @bitCast(m.*)) catch |err| return failure(err));
            return .ok;
        }

        pub fn render3dInstanceSetMaterialEx(instance: d3.Instance, slot: u32, material: ?*const g.MaterialRef) callconv(.c) Result {
            const ref = material orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const geometry_set = h.geometry() orelse return .unavailable;
            const content = h.render3d_content orelse return .unavailable;
            const set = h.render3d_instances.?;
            const handle = instance.unwrap(render.InstanceHandle);
            var status = Owners.owner(h, set.instanceOwner(handle));
            if (status != .ok) return status;
            var source: ?render.MaterialSource = null;
            if (!ref.content.isNone() or !ref.runtime.isNone()) {
                var named: render.MaterialSource = undefined;
                status = materialSource(h, geometry_set, ref.*, &named);
                if (status != .ok) return status;
                source = named;
            }
            set.setMaterial(content, handle, slot, source) catch |err| return failure(err);
            return .ok;
        }

        pub fn render3dInstancesSetWorlds(self: Mod, instances: ?[*]const d3.Instance, worlds: ?[*]const d3.Mat4, count: u32) callconv(.c) Result {
            const handles = instances orelse return .invalid_argument;
            const matrices = worlds orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const set = h.render3d_instances orelse return .unavailable;
            var status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (count > set.limits.max_instances) return .limit;
            for (handles[0..count], matrices[0..count]) |instance, world| {
                status = Owners.owner(h, set.instanceOwner(instance.unwrap(render.InstanceHandle)));
                if (status != .ok) return status;
                if (!calls_public3d.affine(world)) return .invalid_argument;
            }
            // Everything that can be refused was, above.
            for (handles[0..count], matrices[0..count]) |instance, world| {
                set.setWorld(instance.unwrap(render.InstanceHandle), @bitCast(world)) catch |err| return failure(err);
            }
            return .ok;
        }

        fn materialSource(h: *H, set: *geometry.Geometry, ref: g.MaterialRef, out: *render.MaterialSource) Result {
            if (ref.content.isNone() == ref.runtime.isNone()) return .invalid_argument;
            if (ref.runtime.isNone()) {
                out.* = .{ .content = ref.content };
                return .ok;
            }
            const handle = ref.runtime.unwrap(geometry.MaterialHandle);
            const status = Owners.owner(h, set.materialOwner(handle));
            if (status == .ok) out.* = .{ .runtime = handle };
            return status;
        }
    };
}

fn stateOut(state: geometry.State) u32 {
    return switch (state) {
        .pending => g.pending,
        .ready => g.ready,
        .failed => g.failed,
    };
}

fn pick(comptime T: type, comptime order: []const T, number: u32) ?T {
    return if (number < order.len) order[number] else null;
}

/// The caller's texels, once their count agrees with the size they claim.
fn pixels(source: ?[*]const u8, size: u64, width: u32, height: u32) ?[]const u8 {
    const bytes = source orelse return null;
    if (width == 0 or height == 0) return null;
    // Two `u32`s and a factor of four pass 64 bits only past any texture there is.
    if (size != @as(u64, width) * height *| asset.Image.channels) return null;
    return bytes[0 .. std.math.cast(usize, size) orelse return null];
}

/// What the described streams and indices take, before anything is read. Null for a description
/// that is wrong whatever its arrays hold.
fn leastBytes(d: *const g.MeshDesc) ?u64 {
    if (d.size != @sizeOf(g.MeshDesc) or d.reserved != 0 or d.flags & ~g.mesh_generate_tangents != 0) return null;
    if (d.positions == null or d.indices == null or d.vertex_count == 0 or d.index_count == 0) return null;
    if ((d.submesh_count != 0) != (d.submeshes != null)) return null;
    if (d.flags & g.mesh_generate_tangents != 0 and d.tangents != null) return null;
    var vertex: u64 = @sizeOf(d3.Vec3);
    if (d.normals != null) vertex += @sizeOf(d3.Vec3);
    if (d.tangents != null or d.flags & g.mesh_generate_tangents != 0) vertex += 16;
    if (d.uvs != null) vertex += 8;
    if (d.colors != null) vertex += 16;
    return vertex * d.vertex_count + @as(u64, d.index_count) * 4;
}

fn build(gpa: std.mem.Allocator, d: *const g.MeshDesc) asset.mesh.BuilderError!asset.OwnedMesh {
    var builder: asset.MeshBuilder = .init(gpa, .{});
    defer builder.deinit();
    const n = d.vertex_count;
    try builder.positions(@ptrCast(d.positions.?[0..n]));
    if (d.normals) |values| try builder.normals(@ptrCast(values[0..n]));
    if (d.tangents) |values| try builder.givenTangents(values[0..n]);
    if (d.uvs) |values| try builder.uv0(values[0..n]);
    if (d.colors) |values| try builder.colors(values[0..n]);
    try builder.indices32(d.indices.?[0..d.index_count]);
    if (d.submeshes) |values| for (values[0..d.submesh_count]) |s| try builder.submesh(s.first_index, s.index_count);
    if (d.flags & g.mesh_generate_tangents != 0) try builder.generateTangents();
    return builder.finish();
}

fn meshFailure(err: asset.mesh.BuilderError) Result {
    return switch (err) {
        error.OutOfMemory => .out_of_memory,
        error.TooManyVertices, error.TooManyIndices, error.TooManySubmeshes => .limit,
        // Everything else is the arrays': a stray index, a value that is not finite, a submesh
        // past the end, a zero normal.
        else => .invalid_argument,
    };
}

fn materialValues(d: *const g.MaterialDesc) ?render.RuntimeMaterial {
    if (d.size != @sizeOf(g.MaterialDesc) or d.flags & ~(g.material_double_sided | g.material_no_shadow) != 0) return null;
    return .{
        .shading = if (d.shading.isNone()) render.unlit_id else d.shading,
        .base_color = d.base_color,
        .alpha_mode = pick(render.AlphaMode, &.{ .@"opaque", .mask, .blend }, d.alpha_mode) orelse return null,
        .alpha_cutoff = d.alpha_cutoff,
        .double_sided = d.flags & g.material_double_sided != 0,
        .metallic = d.metallic,
        .roughness = d.roughness,
        .normal_scale = d.normal_scale,
        .occlusion_strength = d.occlusion_strength,
        .emissive = d.emissive,
        .emissive_strength = d.emissive_strength,
        .casts_shadow = d.flags & g.material_no_shadow == 0,
    };
}
