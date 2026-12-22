//! Meshes, textures and materials an owner computes and keeps, named by handle
//! (`docs/design/public-api-v10.md` §5, ADR-0063).
//!
//! `Uploads` makes one thing at a time for a game that watches its requests. Code that only
//! leaves things behind for the host to draw needs more: a handle that is good at once, contents
//! that may be replaced before they arrive, and somebody counting what each owner holds.
//!
//! **A call checks and copies, and never waits, uploads or answers by what the pool has done.**
//! So a simulation may call these and stay deterministic; only `state` depends on time, and it is
//! presentation. The work happens at `pump`, which the host calls once a frame, outside its
//! recording. **The newest contents win:** contents replaced before they were sent are never sent,
//! and one upload per thing is in flight, so a mesh changed every tick still arrives.
//!
//! **What is used outlives its destroy.** An instance keeps its mesh and materials, a material its
//! textures. The handle answers nothing from the destroy on, and the thing goes with its last
//! user. Until then it still counts as its owner's, because its memory is still taken.

const std = @import("std");
const core = @import("core");
const asset = @import("asset");
const content_mod = @import("content.zig");
const renderer_mod = @import("renderer.zig");
const uploads_mod = @import("uploads.zig");

const Allocator = std.mem.Allocator;
const Content = content_mod.Content;
const Renderer = renderer_mod.Renderer;
const Region = renderer_mod.TextureRegion;
const UploadHandle = uploads_mod.UploadHandle;
const log = core.log.scoped(.render3d);

pub const Mesh = opaque {};
pub const MeshHandle = core.Handle(Mesh);
pub const Texture = opaque {};
pub const TextureHandle = core.Handle(Texture);
pub const Material = opaque {};
pub const MaterialHandle = core.Handle(Material);

pub const State = enum {
    /// The newest contents are not drawn yet.
    pending,
    ready,
    /// The newest contents were refused by the device. What was there before still draws.
    failed,
};

pub const Error = content_mod.Error || error{
    InvalidHandle,
    /// More bytes than one upload may ever carry (`uploads.Limits.max_pending_bytes`).
    TooLarge,
};

/// A texture as `RuntimeMaterial` names one, but a retained one by this set's handle.
pub const TextureSource = union(enum) {
    none,
    runtime: TextureHandle,
    content: core.ContentId,
};

/// The five textures, in `RuntimeMaterial`'s order: base colour, metallic-roughness, normal,
/// occlusion, emissive.
pub const TextureSources = [5]TextureSource;

const MeshEntry = struct {
    owner: u64,
    /// The largest contents it was given: the device's buffers never shrink.
    bytes: u64,
    refs: u32 = 0,
    released: bool = false,
    mesh: renderer_mod.MeshHandle = .none,
    waiting: ?asset.OwnedMesh,
    upload: UploadHandle = .none,
    failed: bool = false,
};

const TextureEntry = struct {
    owner: u64,
    bytes: u64,
    refs: u32 = 0,
    released: bool = false,
    width: u32,
    height: u32,
    options: renderer_mod.TextureOptions,
    /// Level 0 as last written. Kept, so a region can be written whatever is in flight, and into
    /// a mipmapped texture, whose other levels are made again from it.
    pixels: []u8,
    /// Written since the last upload began. The whole texture before the first.
    dirty: ?Region,
    queued: bool = true,
    texture: renderer_mod.TextureHandle = .none,
    upload: UploadHandle = .none,
    failed: bool = false,
};

const Description = struct { values: content_mod.RuntimeMaterial, textures: TextureSources };

const MaterialEntry = struct {
    owner: u64,
    refs: u32 = 0,
    released: bool = false,
    /// What draws now, and the retained textures it binds.
    material: renderer_mod.MaterialHandle = .none,
    bound: TextureSources = @splat(.none),
    /// Waiting for a texture that has not arrived; `bound` draws until then.
    wanted: ?Description = null,
    failed: bool = false,
};

const Queued = union(enum) { mesh: MeshHandle, texture: TextureHandle };

pub const Geometry = struct {
    gpa: Allocator,
    content: *Content,
    uploads: uploads_mod.Uploads,
    meshes: core.HandlePool(Mesh, MeshEntry) = .empty,
    textures: core.HandlePool(Texture, TextureEntry) = .empty,
    materials: core.HandlePool(Material, MaterialEntry) = .empty,
    /// What has contents to send, oldest first: a thing replaced while it waits keeps its place.
    queue: std.ArrayList(Queued) = .empty,

    const Self = @This();

    /// `gpa` must be thread-safe whenever `tasks` has threads. Outlives every `Instances` that
    /// names it, and is torn down before `content`.
    pub fn init(gpa: Allocator, content: *Content, tasks: core.Tasks, limits: uploads_mod.Limits) Self {
        return .{ .gpa = gpa, .content = content, .uploads = .init(gpa, content.renderer, tasks, limits) };
    }

    pub fn deinit(self: *Self) void {
        self.uploads.quiesce();
        var materials = self.materials.iterator();
        while (materials.next()) |entry| if (!entry.value.material.isNone()) self.content.releaseMaterial(entry.value.material);
        var textures = self.textures.iterator();
        while (textures.next()) |entry| self.dropTexture(entry.value);
        var meshes = self.meshes.iterator();
        while (meshes.next()) |entry| self.dropMesh(entry.value);
        self.materials.deinit(self.gpa);
        self.textures.deinit(self.gpa);
        self.meshes.deinit(self.gpa);
        self.queue.deinit(self.gpa);
        self.uploads.deinit();
        self.* = undefined;
    }

    fn renderer(self: *const Self) *Renderer {
        return self.content.renderer;
    }

    // -- meshes ------------------------------------------------------------------------

    pub fn meshBytes(mesh: asset.Mesh) u64 {
        return renderer_mod.meshStagingSize(mesh);
    }

    /// Takes `mesh`, made with this set's allocator. A refusal leaves it the caller's.
    pub fn createMesh(self: *Self, owner: u64, mesh: asset.OwnedMesh) Error!MeshHandle {
        const bytes = meshBytes(mesh.mesh);
        if (bytes > self.uploads.limits.max_pending_bytes) return error.TooLarge;
        try self.queue.ensureUnusedCapacity(self.gpa, 1);
        const handle = try self.meshes.add(self.gpa, .{ .owner = owner, .bytes = bytes, .waiting = mesh });
        self.queue.appendAssumeCapacity(.{ .mesh = handle });
        return handle;
    }

    /// Replaces a mesh's contents, whatever their shape. What draws now draws until they arrive.
    pub fn updateMesh(self: *Self, handle: MeshHandle, mesh: asset.OwnedMesh) Error!void {
        const entry = self.liveMesh(handle) orelse return error.InvalidHandle;
        const bytes = meshBytes(mesh.mesh);
        if (bytes > self.uploads.limits.max_pending_bytes) return error.TooLarge;
        if (entry.waiting) |*older| {
            older.deinit(self.gpa);
        } else {
            try self.queue.append(self.gpa, .{ .mesh = handle });
        }
        entry.waiting = mesh;
        entry.bytes = @max(entry.bytes, bytes);
    }

    /// How much more `handle`'s owner would hold with `bytes` of contents in it.
    pub fn meshGrowth(self: *Self, handle: MeshHandle, bytes: u64) u64 {
        return bytes -| (self.liveMesh(handle) orelse return bytes).bytes;
    }

    pub fn destroyMesh(self: *Self, handle: MeshHandle) error{InvalidHandle}!void {
        const entry = self.liveMesh(handle) orelse return error.InvalidHandle;
        entry.released = true;
        self.settleMesh(handle);
    }

    fn liveMesh(self: *Self, handle: MeshHandle) ?*MeshEntry {
        const entry = self.meshes.get(handle) orelse return null;
        return if (entry.released) null else entry;
    }

    /// Frees a destroyed mesh nothing uses.
    fn settleMesh(self: *Self, handle: MeshHandle) void {
        const entry = self.meshes.get(handle).?;
        if (!entry.released or entry.refs != 0) return;
        self.dropMesh(entry);
        _ = self.meshes.remove(handle);
    }

    fn dropMesh(self: *Self, entry: *MeshEntry) void {
        if (entry.waiting) |*mesh| mesh.deinit(self.gpa);
        if (self.claim(&entry.upload)) |made| entry.mesh = made.mesh;
        if (!entry.mesh.isNone()) self.renderer().destroyMesh(entry.mesh);
    }

    // -- textures ----------------------------------------------------------------------

    /// What a texture of this size takes on the device.
    pub fn textureBytes(width: u32, height: u32, mipmaps: bool) u64 {
        if (width == 0 or height == 0) return 0;
        var total: u64 = 0;
        for (0..if (mipmaps) asset.mips.levelCount(width, height) else 1) |i| {
            const size = asset.mips.levelSize(width, height, @intCast(i));
            total +|= @as(u64, size.width) * size.height *| asset.Image.channels;
        }
        return total;
    }

    /// `pixels` is exactly `width * height * 4` bytes, rows top first, and is copied.
    pub fn createTexture(self: *Self, owner: u64, width: u32, height: u32, pixels: []const u8, options: renderer_mod.TextureOptions) Error!TextureHandle {
        const most = self.renderer().device.capabilities().max_texture_dimension;
        if (width == 0 or height == 0 or width > most or height > most) return error.TextureTooLarge;
        const bytes = textureBytes(width, height, options.mipmaps);
        if (bytes > self.uploads.limits.max_pending_bytes) return error.TooLarge;
        if (pixels.len != @as(u64, width) * height * asset.Image.channels) return error.InvalidPixelLength;
        try self.queue.ensureUnusedCapacity(self.gpa, 1);
        const kept = try self.gpa.dupe(u8, pixels);
        errdefer self.gpa.free(kept);
        var held = options;
        held.label = "retained texture";
        const handle = try self.textures.add(self.gpa, .{
            .owner = owner,
            .bytes = bytes,
            .width = width,
            .height = height,
            .options = held,
            .pixels = kept,
            .dirty = .{ .width = width, .height = height },
        });
        self.queue.appendAssumeCapacity(.{ .texture = handle });
        return handle;
    }

    /// Writes a rectangle of level 0. A mipmapped texture's other levels follow it.
    pub fn writeTexture(self: *Self, handle: TextureHandle, region: Region, pixels: []const u8) Error!void {
        const entry = self.liveTexture(handle) orelse return error.InvalidHandle;
        const right = @as(u64, region.x) + region.width;
        const bottom = @as(u64, region.y) + region.height;
        if (region.width == 0 or region.height == 0 or right > entry.width or bottom > entry.height) return error.InvalidRegion;
        if (pixels.len != @as(u64, region.width) * region.height * asset.Image.channels) return error.InvalidPixelLength;
        if (!entry.queued) {
            try self.queue.append(self.gpa, .{ .texture = handle });
            entry.queued = true;
        }
        copyRows(entry.pixels, entry.width, region, pixels, .into);
        entry.dirty = if (entry.dirty) |d| cover(d, region) else region;
    }

    pub fn destroyTexture(self: *Self, handle: TextureHandle) error{InvalidHandle}!void {
        const entry = self.liveTexture(handle) orelse return error.InvalidHandle;
        entry.released = true;
        self.settleTexture(handle);
    }

    fn liveTexture(self: *Self, handle: TextureHandle) ?*TextureEntry {
        const entry = self.textures.get(handle) orelse return null;
        return if (entry.released) null else entry;
    }

    fn settleTexture(self: *Self, handle: TextureHandle) void {
        const entry = self.textures.get(handle).?;
        if (!entry.released or entry.refs != 0) return;
        self.dropTexture(entry);
        _ = self.textures.remove(handle);
    }

    fn dropTexture(self: *Self, entry: *TextureEntry) void {
        self.gpa.free(entry.pixels);
        if (self.claim(&entry.upload)) |made| entry.texture = made.texture;
        if (!entry.texture.isNone()) self.renderer().destroyTexture(entry.texture);
    }

    // -- materials ---------------------------------------------------------------------

    /// `values` with its five texture fields ignored, and `textures` in their place. Its numbers,
    /// shading model and textures are refused here. It draws once its textures have arrived.
    pub fn createMaterial(self: *Self, owner: u64, values: content_mod.RuntimeMaterial, textures: TextureSources) Error!MaterialHandle {
        const handle = try self.materials.add(self.gpa, .{ .owner = owner });
        errdefer _ = self.materials.remove(handle);
        try self.describe(handle, .{ .values = values, .textures = textures });
        return handle;
    }

    /// A refusal changes nothing.
    pub fn setMaterial(self: *Self, handle: MaterialHandle, values: content_mod.RuntimeMaterial, textures: TextureSources) Error!void {
        if (self.liveMaterial(handle) == null) return error.InvalidHandle;
        try self.describe(handle, .{ .values = values, .textures = textures });
    }

    fn describe(self: *Self, handle: MaterialHandle, wanted: Description) Error!void {
        for (wanted.textures, 0..) |source, i| if (source == .runtime) {
            const texture = self.liveTexture(source.runtime) orelse return error.InvalidTexture;
            // Asked here as well as by the renderer, which cannot see a texture still on its way.
            if (texture.options.color_space != @as(asset.ColorSpace, if (i == 0 or i == 4) .srgb else .linear)) return error.WrongColorSpace;
        };
        // Without the textures still to come, so that every other refusal is said now.
        const built = try self.content.createMaterial(self.resolved(wanted, true).?);
        const entry = self.materials.get(handle).?;
        self.retain(wanted.textures);
        if (entry.wanted) |older| self.release(older.textures);
        entry.wanted = null;
        entry.failed = false;
        if (self.arrived(wanted.textures)) {
            self.adopt(entry, built, wanted.textures);
        } else {
            self.content.releaseMaterial(built);
            entry.wanted = wanted;
        }
    }

    fn adopt(self: *Self, entry: *MaterialEntry, built: renderer_mod.MaterialHandle, textures: TextureSources) void {
        if (!entry.material.isNone()) self.content.releaseMaterial(entry.material);
        self.release(entry.bound);
        entry.material = built;
        entry.bound = textures;
    }

    fn arrived(self: *Self, textures: TextureSources) bool {
        for (textures) |source| if (source == .runtime and self.textures.get(source.runtime).?.texture.isNone()) return false;
        return true;
    }

    /// As `Content` takes it. Null while a texture has not arrived, unless `partial` leaves it out.
    fn resolved(self: *Self, wanted: Description, partial: bool) ?content_mod.RuntimeMaterial {
        var refs: [5]content_mod.TextureRef = undefined;
        for (wanted.textures, &refs) |source, *ref| ref.* = switch (source) {
            .none => .none,
            .content => |id| .{ .content = id },
            .runtime => |texture| if (self.textures.get(texture).?.texture.isNone())
                (if (partial) .none else return null)
            else
                .{ .runtime = self.textures.get(texture).?.texture },
        };
        var out = wanted.values;
        out.base_color_texture = refs[0];
        out.metallic_roughness_texture = refs[1];
        out.normal_texture = refs[2];
        out.occlusion_texture = refs[3];
        out.emissive_texture = refs[4];
        return out;
    }

    fn retain(self: *Self, textures: TextureSources) void {
        for (textures) |source| if (source == .runtime) {
            self.textures.get(source.runtime).?.refs += 1;
        };
    }

    fn release(self: *Self, textures: TextureSources) void {
        for (textures) |source| if (source == .runtime) {
            self.textures.get(source.runtime).?.refs -= 1;
            self.settleTexture(source.runtime);
        };
    }

    pub fn destroyMaterial(self: *Self, handle: MaterialHandle) error{InvalidHandle}!void {
        const entry = self.liveMaterial(handle) orelse return error.InvalidHandle;
        entry.released = true;
        self.settleMaterial(handle);
    }

    fn liveMaterial(self: *Self, handle: MaterialHandle) ?*MaterialEntry {
        const entry = self.materials.get(handle) orelse return null;
        return if (entry.released) null else entry;
    }

    fn settleMaterial(self: *Self, handle: MaterialHandle) void {
        const entry = self.materials.get(handle).?;
        if (!entry.released or entry.refs != 0) return;
        if (!entry.material.isNone()) self.content.releaseMaterial(entry.material);
        self.release(entry.bound);
        if (entry.wanted) |wanted| self.release(wanted.textures);
        _ = self.materials.remove(handle);
    }

    // -- users and owners --------------------------------------------------------------

    /// Keeps a live mesh for a user, past its destroy. `dropMeshUse` gives it back.
    pub fn useMesh(self: *Self, handle: MeshHandle) error{InvalidHandle}!void {
        (self.liveMesh(handle) orelse return error.InvalidHandle).refs += 1;
    }
    pub fn dropMeshUse(self: *Self, handle: MeshHandle) void {
        self.meshes.get(handle).?.refs -= 1;
        self.settleMesh(handle);
    }
    pub fn useMaterial(self: *Self, handle: MaterialHandle) error{InvalidHandle}!void {
        (self.liveMaterial(handle) orelse return error.InvalidHandle).refs += 1;
    }
    pub fn dropMaterialUse(self: *Self, handle: MaterialHandle) void {
        self.materials.get(handle).?.refs -= 1;
        self.settleMaterial(handle);
    }

    /// What a user draws with, or null before the first contents have arrived.
    pub fn drawnMesh(self: *const Self, handle: MeshHandle) ?renderer_mod.MeshHandle {
        const mesh = (self.meshes.getConst(handle) orelse return null).mesh;
        return if (mesh.isNone()) null else mesh;
    }
    pub fn drawnMaterial(self: *const Self, handle: MaterialHandle) ?renderer_mod.MaterialHandle {
        const material = (self.materials.getConst(handle) orelse return null).material;
        return if (material.isNone()) null else material;
    }

    pub fn meshOwner(self: *const Self, handle: MeshHandle) ?u64 {
        const entry = self.meshes.getConst(handle) orelse return null;
        return if (entry.released) null else entry.owner;
    }
    pub fn textureOwner(self: *const Self, handle: TextureHandle) ?u64 {
        const entry = self.textures.getConst(handle) orelse return null;
        return if (entry.released) null else entry.owner;
    }
    pub fn materialOwner(self: *const Self, handle: MaterialHandle) ?u64 {
        const entry = self.materials.getConst(handle) orelse return null;
        return if (entry.released) null else entry.owner;
    }

    pub fn meshState(self: *Self, handle: MeshHandle) ?State {
        const entry = self.liveMesh(handle) orelse return null;
        if (entry.waiting != null or !entry.upload.isNone()) return .pending;
        return if (entry.failed) .failed else .ready;
    }
    pub fn textureState(self: *Self, handle: TextureHandle) ?State {
        const entry = self.liveTexture(handle) orelse return null;
        if (entry.dirty != null or !entry.upload.isNone()) return .pending;
        return if (entry.failed) .failed else .ready;
    }
    /// A material is ready when it is built, which its textures' own later writes do not undo.
    pub fn materialState(self: *Self, handle: MaterialHandle) ?State {
        const entry = self.liveMaterial(handle) orelse return null;
        if (entry.wanted) |wanted| {
            for (wanted.textures) |source| if (source == .runtime) {
                const texture = self.textures.get(source.runtime).?;
                if (texture.texture.isNone() and texture.failed) return .failed;
            };
            return .pending;
        }
        return if (entry.failed) .failed else .ready;
    }

    pub const Owned = struct { meshes: u32 = 0, textures: u32 = 0, materials: u32 = 0, bytes: u64 = 0 };

    /// What one owner holds now, destroyed and still used included. Counted, never kept.
    pub fn countOwned(self: *const Self, owner: u64) Owned {
        var out: Owned = .{};
        var meshes = @constCast(&self.meshes).iterator();
        while (meshes.next()) |entry| if (entry.value.owner == owner) {
            out.meshes += 1;
            out.bytes += entry.value.bytes;
        };
        var textures = @constCast(&self.textures).iterator();
        while (textures.next()) |entry| if (entry.value.owner == owner) {
            out.textures += 1;
            out.bytes += entry.value.bytes;
        };
        var materials = @constCast(&self.materials).iterator();
        while (materials.next()) |entry| out.materials += @intFromBool(entry.value.owner == owner);
        return out;
    }

    /// Destroys all one owner has. After its instances, or what they use waits for them.
    pub fn releaseOwner(self: *Self, owner: u64) void {
        var materials = self.materials.iterator();
        while (materials.next()) |entry| if (entry.value.owner == owner) self.destroyMaterial(entry.id) catch {};
        var textures = self.textures.iterator();
        while (textures.next()) |entry| if (entry.value.owner == owner) self.destroyTexture(entry.id) catch {};
        var meshes = self.meshes.iterator();
        while (meshes.next()) |entry| if (entry.value.owner == owner) self.destroyMesh(entry.id) catch {};
    }

    // -- the pump ----------------------------------------------------------------------

    /// Once a frame, where the host renders: finishes what the pool filled, sends what waits
    /// and builds materials whose textures have come. Does nothing while the frame is recording.
    pub fn pump(self: *Self, budget: *core.tasks.Budget) void {
        if (self.renderer().recording) return;
        _ = self.uploads.pump(budget);
        self.collect();
        self.send(budget);
        // What the pool had room for and has already run, as `core.tasks.immediate` has.
        _ = self.uploads.pump(budget);
        self.collect();
        self.build();
    }

    /// What a finished upload made. A pending one is cancelled: its owner is going.
    fn claim(self: *Self, upload: *UploadHandle) ?uploads_mod.Result {
        if (upload.isNone()) return null;
        const made = self.uploads.result(upload.*);
        self.uploads.release(upload.*);
        upload.* = .none;
        return made;
    }

    fn finished(self: *Self, upload: UploadHandle) bool {
        return !upload.isNone() and self.uploads.state(upload) != .pending;
    }

    fn collect(self: *Self) void {
        var meshes = self.meshes.iterator();
        while (meshes.next()) |entry| if (self.finished(entry.value.upload)) {
            const made = self.claim(&entry.value.upload);
            entry.value.failed = made == null;
            if (made) |result| entry.value.mesh = result.mesh;
        };
        var textures = self.textures.iterator();
        while (textures.next()) |entry| if (self.finished(entry.value.upload)) {
            const made = self.claim(&entry.value.upload);
            entry.value.failed = made == null;
            if (made) |result| entry.value.texture = result.texture;
        };
    }

    const Sent = enum { sent, waits, full };

    fn send(self: *Self, budget: *core.tasks.Budget) void {
        var i: usize = 0;
        while (i < self.queue.items.len) {
            const sent = switch (self.queue.items[i]) {
                .mesh => |handle| if (self.meshes.get(handle)) |entry| self.sendMesh(entry) else .sent,
                .texture => |handle| if (self.textures.get(handle)) |entry| self.sendTexture(entry, budget) else .sent,
            };
            switch (sent) {
                .sent => _ = self.queue.orderedRemove(i),
                .waits => i += 1,
                // The oldest waits for room rather than letting smaller ones pass it for ever.
                .full => return,
            }
        }
    }

    fn sendMesh(self: *Self, entry: *MeshEntry) Sent {
        const mesh = entry.waiting orelse return .sent;
        if (!entry.upload.isNone()) return .waits;
        const label = "retained mesh";
        entry.upload = (if (entry.mesh.isNone())
            self.uploads.createMesh(mesh, label)
        else
            self.uploads.updateMesh(entry.mesh, mesh, label)) catch |err| {
            if (temporary(err)) return .full;
            log.warn("a retained mesh cannot be uploaded: {t}", .{err});
            entry.waiting.?.deinit(self.gpa);
            entry.waiting = null;
            entry.failed = true;
            return .sent;
        };
        entry.waiting = null;
        return .sent;
    }

    fn sendTexture(self: *Self, entry: *TextureEntry, budget: *core.tasks.Budget) Sent {
        if (!entry.upload.isNone()) return .waits;
        const region = entry.dirty orelse {
            entry.queued = false;
            return .sent;
        };
        self.beginTexture(entry, region, budget) catch |err| {
            if (temporary(err)) return .full;
            log.warn("a retained texture cannot be uploaded: {t}", .{err});
            entry.failed = true;
        };
        entry.dirty = null;
        entry.queued = false;
        return .sent;
    }

    fn beginTexture(self: *Self, entry: *TextureEntry, region: Region, budget: *core.tasks.Budget) uploads_mod.Error!void {
        if (!entry.texture.isNone() and !entry.options.mipmaps) {
            // One level, so only the rectangle goes, from this thread as a game's own would.
            if (budget.ran != 0 and budget.exhausted()) return error.TooManyUploadBytes;
            const bytes = @as(usize, region.width) * region.height * asset.Image.channels;
            const packed_rows = try self.gpa.alloc(u8, bytes);
            defer self.gpa.free(packed_rows);
            copyRows(entry.pixels, entry.width, region, packed_rows, .from);
            try self.renderer().writeTexture(entry.texture, region, packed_rows);
            budget.charge(bytes);
            budget.ran += 1;
            entry.failed = false;
            return;
        }
        var chain = try asset.mips.allocate(self.gpa, entry.width, entry.height, entry.options.mipmaps);
        errdefer chain.deinit(self.gpa);
        @memcpy(chain.level(0).pixels, entry.pixels);
        entry.upload = if (entry.texture.isNone())
            try self.uploads.createTextureFromLevel0(chain, entry.options)
        else
            try self.uploads.writeTextureFromLevel0(entry.texture, chain, entry.options.color_space);
    }

    /// The materials that were waiting for a texture.
    fn build(self: *Self) void {
        var it = self.materials.iterator();
        while (it.next()) |entry| {
            const wanted = entry.value.wanted orelse continue;
            const ready = self.resolved(wanted, false) orelse continue;
            entry.value.wanted = null;
            if (self.content.createMaterial(ready)) |built| {
                self.adopt(entry.value, built, wanted.textures);
                entry.value.failed = false;
            } else |err| {
                // It was accepted without its textures, so this is the device or memory.
                log.warn("a retained material cannot be built: {t}", .{err});
                self.release(wanted.textures);
                entry.value.failed = true;
            }
        }
    }
};

/// Refusals that pass: the pool, staging or memory has no room at this moment.
fn temporary(err: anyerror) bool {
    return switch (err) {
        error.TooManyUploads, error.TooManyUploadBytes, error.QueueFull, error.OutOfMemory, error.InFrame => true,
        else => false,
    };
}

fn cover(a: Region, b: Region) Region {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .width = @max(a.x + a.width, b.x + b.width) - x, .height = @max(a.y + a.height, b.y + b.height) - y };
}

/// Copies a region between a whole image and its own tightly packed rows.
fn copyRows(image: []u8, width: u32, region: Region, rows: anytype, comptime way: enum { into, from }) void {
    const stride = @as(usize, region.width) * asset.Image.channels;
    for (0..region.height) |row| {
        const start = ((@as(usize, region.y) + row) * width + region.x) * asset.Image.channels;
        const line = rows[row * stride ..][0..stride];
        if (way == .into) @memcpy(image[start..][0..stride], line) else @memcpy(line, image[start..][0..stride]);
    }
}

test "a cover holds both regions, and rows survive the round trip" {
    const both = cover(.{ .x = 2, .y = 1, .width = 1, .height = 1 }, .{ .x = 0, .y = 3, .width = 2, .height = 1 });
    try std.testing.expectEqual(Region{ .x = 0, .y = 1, .width = 3, .height = 3 }, both);
    var image: [4 * 4 * 4]u8 = @splat(0);
    const patch = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    const region: Region = .{ .x = 1, .y = 2, .width = 1, .height = 2 };
    copyRows(&image, 4, region, &patch, .into);
    try std.testing.expectEqual(@as(u8, 5), image[(3 * 4 + 1) * 4]);
    var back: [8]u8 = undefined;
    copyRows(&image, 4, region, @as([]u8, &back), .from);
    try std.testing.expectEqualSlices(u8, &patch, &back);
    try std.testing.expectEqual(@as(u64, 4 * (16 + 4 + 1)), Geometry.textureBytes(4, 4, true));
}
