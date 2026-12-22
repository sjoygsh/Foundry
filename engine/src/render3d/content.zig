//! Models and materials by content ID (`docs/design/meshes.md` §8).
//!
//! The renderer never touches the registry, so it stays testable with code-built meshes
//! alone; this file is the one place `render3d` reads `foundry:model` and
//! `foundry:material` records and composes the assets they name.
//!
//! **What it holds.** Asset handles, never payloads: a draw reads the current payload
//! through each handle, so a reloaded mesh is followed without being told, and a material
//! is rebuilt when the texture payload it was built from is no longer the current one.
//! Material handles it gives out stay valid across every rebuild (`Renderer.updateMaterial`).
//!
//! **Content is untrusted.** A model record that cannot be read is refused at
//! `acquireModel`. After that, nothing a package does can crash a draw: a material that
//! fails to resolve draws as the magenta placeholder, and a mesh that fails to load drops
//! its parts. Each is reported once per resolution, by ID and reason, never per frame.
//!
//! **A requested model appears whole or not at all** (`background.md` §8). `requestModel`
//! requests its parts through the registry's background path, and the model is pending until
//! every part has finished or failed. That join is checked where readiness is asked, by a
//! draw or `modelState`, so a model becomes ready on the first frame that asks after its last
//! part finished. Until then a draw of it submits nothing and is counted as pending.

const std = @import("std");
const core = @import("core");
const asset = @import("asset");

const loader = @import("loader.zig");
const renderer_mod = @import("renderer.zig");
const tone_mod = @import("tone.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;
const Light = renderer_mod.Light;
const MaterialDesc = renderer_mod.MaterialDesc;
const MaterialHandle = renderer_mod.MaterialHandle;
const EnvironmentHandle = renderer_mod.EnvironmentHandle;
const environment = asset.environment;
const Renderer = renderer_mod.Renderer;
const TextureHandle = renderer_mod.TextureHandle;
const log = core.log.scoped(.render3d);

pub const Model = opaque {};
pub const ModelHandle = core.Handle(Model);

/// Where a model is. `acquireModel`'s are always `ready`.
pub const ModelState = enum {
    /// A part is still loading. A draw submits nothing.
    pending,
    ready,
    /// A requested model whose skeleton or clips did not load, or do not fit its meshes:
    /// what `acquireModel` would have refused. Said once; a draw submits nothing.
    failed,
};

pub const SlotOverride = struct { slot: u32, material: MaterialHandle };

pub const ModelDraw = struct {
    model: ModelHandle,
    world: Mat4,
    /// At most one per slot. Each replaces that slot's material for this draw only.
    overrides: []const SlotOverride = &.{},
    skin: ?[]const Mat4 = null,
};

/// Bounds on one model record, because its lists are a package's to choose.
pub const Limits = struct {
    max_slots: u32 = 256,
    max_parts: u32 = 4096,
    max_clips: u32 = 1024,
    max_clip_name_bytes: u32 = 65_536,
    /// Placed lights in one record (`environment.md` §6.2). A frame still submits at most
    /// `max_lights`; this only bounds what a package can make `modelLights` read.
    max_lights: u32 = 256,

    pub const default: Limits = .{};
};

/// A runtime material's texture (`runtime-geometry.md` §7): none, one a caller made, or a
/// compiled one by content ID, followed across its reloads as a record's is.
pub const TextureRef = union(enum) {
    none,
    runtime: TextureHandle,
    content: ContentId,
};

/// A material no record describes: `MaterialDesc`'s values, with each of the five textures a
/// `TextureRef`. `Content` owns it and rebuilds it as it rebuilds a record's (ADR-0063: it may
/// refer to compiled content, and nothing compiled can refer to it).
pub const RuntimeMaterial = struct {
    shading: ContentId = renderer_mod.unlit_id,
    base_color: [4]f32 = .{ 1, 1, 1, 1 },
    base_color_texture: TextureRef = .none,
    alpha_mode: renderer_mod.AlphaMode = .@"opaque",
    alpha_cutoff: f32 = 0.5,
    double_sided: bool = false,
    metallic: f32 = 0,
    roughness: f32 = 1,
    metallic_roughness_texture: TextureRef = .none,
    normal_texture: TextureRef = .none,
    normal_scale: f32 = 1,
    occlusion_texture: TextureRef = .none,
    occlusion_strength: f32 = 1,
    emissive: [3]f32 = .{ 0, 0, 0 },
    emissive_texture: TextureRef = .none,
    emissive_strength: f32 = 1,
    casts_shadow: bool = true,

    fn refs(self: RuntimeMaterial) [5]TextureRef {
        return .{ self.base_color_texture, self.metallic_roughness_texture, self.normal_texture, self.occlusion_texture, self.emissive_texture };
    }

    /// The renderer's description, with `textures` in the five slots' order.
    fn desc(self: RuntimeMaterial, textures: [5]TextureHandle) MaterialDesc {
        return .{
            .shading = self.shading,
            .base_color = self.base_color,
            .base_color_texture = textures[0],
            .alpha_mode = self.alpha_mode,
            .alpha_cutoff = self.alpha_cutoff,
            .double_sided = self.double_sided,
            .metallic = self.metallic,
            .roughness = self.roughness,
            .metallic_roughness_texture = textures[1],
            .normal_texture = textures[2],
            .normal_scale = self.normal_scale,
            .occlusion_texture = textures[3],
            .occlusion_strength = self.occlusion_strength,
            .emissive = self.emissive,
            .emissive_texture = textures[4],
            .emissive_strength = self.emissive_strength,
            .casts_shadow = self.casts_shadow,
        };
    }
};

pub const Error = error{
    /// A runtime material names a content ID that is no loadable `foundry:texture`.
    TextureNotFound,
    ModelNotFound,
    NotAModel,
    InvalidModelRecord,
    MaterialNotFound,
    NotAMaterial,
    /// A stale or never-issued `ModelHandle`.
    InvalidModel,
    InvalidOverride,
    SkeletonMismatch,
    EnvironmentNotFound,
    NotAnEnvironment,
    /// An acquired environment whose record, faces or prefilter refused it: said once, by
    /// field or face, and nothing is held.
    InvalidEnvironmentRecord,
    ToneNotFound,
    NotATone,
    /// A tone whose record, grade or table refused it: said once, by name, and nothing is held
    /// (`tone.md` §8).
    InvalidToneRecord,
} || renderer_mod.Error;

/// Magenta, opaque and untextured: visible, and not a colour a real material is taken for.
pub const placeholder: MaterialDesc = .{ .base_color = .{ 1, 0, 1, 1 } };

/// The RHI borrows labels, and a record's name is borrowed from package bytes a reload frees.
const material_label = "render3d content material";
const environment_label = "render3d content environment";

const MaterialTag = opaque {};
const ToneTag = opaque {};

/// A tone by content ID: its renderer handle, kept across reloads (`tone.md` §8).
const ToneEntry = struct {
    id: ContentId,
    refs: u32,
    handle: render3d_ToneHandle,
};
const render3d_ToneHandle = renderer_mod.ToneHandle;
const EnvironmentTag = opaque {};
const EntryHandle = core.Handle(MaterialTag);

const MaterialEntry = struct {
    /// `ContentId.none` for a runtime material, which no ID can find: the compiler refuses any
    /// name that hashes to it, so no record lookup ever matches one.
    id: ContentId,
    /// A runtime material's own description, which a rebuild reads in place of a record.
    runtime: ?RuntimeMaterial = null,
    refs: u32,
    /// The renderer's, and stable for the entry's life.
    handle: MaterialHandle,
    /// `.none` when the record names no texture, or the entry is the placeholder.
    textures: [5]asset.AssetHandle,
    /// The payload the bind group was built from; a different current one means rebuild.
    built_from: [5]TextureHandle,
    reported_ignored: bool = false,
    /// A requested texture is still loading. The material is the placeholder until it is
    /// resolved again, and no model waiting on it is drawn, so nobody sees that.
    pending: bool = false,
};

const Part = struct {
    /// `.none` when its mesh failed to load: the part is dropped, not the model.
    mesh: asset.AssetHandle,
    submesh: u32,
    slot: u32,
    local: Mat4,
    /// Set once a draw of this part has been refused, so the refusal is logged once.
    reported: bool = false,
};

/// A light a model places (ADR-0085): its record's values, read when the model is built, and
/// where it sits relative to the model. A model is rebuilt when content changes, so a mod's
/// override of the record is followed.
const PlacedLight = struct {
    light: Light,
    local: Mat4,
};

const ModelEntry = struct {
    id: ContentId,
    refs: u32,
    parts: []Part,
    lights: []PlacedLight = &.{},
    slots: []EntryHandle,
    /// Each distinct mesh acquired once, in first-use order.
    meshes: []asset.AssetHandle,
    skeleton: asset.AssetHandle = .none,
    clips: []NamedClip = &.{},
    state: ModelState = .ready,
};

/// How a model's parts are obtained: now, on the calling thread, or requested.
const Mode = enum { acquire, request };

const NamedClip = struct { name: []u8, handle: asset.AssetHandle };

/// Where an environment is (`environment.md` §7.4). An acquired one is `ready` or refused.
pub const EnvironmentState = enum {
    /// Its faces are decoding, or its prefilter is running, on the background pool. It lights
    /// nothing yet: a frame naming it draws as if it named none.
    pending,
    ready,
    /// Its record, a face or the prefilter refused it. Said once; it lights nothing.
    failed,
};

/// One prefilter, on the pool or the calling thread. **What the task touches:** `environment`,
/// `faces` and `result`, all its own; the main thread reads `result` only once `done` is set.
const PrefilterJob = struct {
    gpa: Allocator,
    environment: environment.Environment,
    faces: [6]environment.Face = undefined,
    face_count: usize = 0,
    result: (Allocator.Error || environment.Error)!environment.Prefiltered = error.OutOfMemory,
    done: core.tasks.Done = .{},
    started: bool = false,

    fn run(context: *anyopaque) void {
        const job: *PrefilterJob = @ptrCast(@alignCast(context));
        job.result = environment.prefilter(job.gpa, job.environment, job.faces[0..job.face_count]);
    }

    fn destroy(job: *PrefilterJob) void {
        for (job.faces[0..job.face_count]) |*face| face.image.deinit(job.gpa);
        if (job.result) |*prefiltered| prefiltered.deinit(job.gpa) else |_| {}
        job.gpa.destroy(job);
    }
};

const EnvironmentEntry = struct {
    id: ContentId,
    refs: u32,
    /// The renderer's, and stable for the entry's life: what a frame names.
    handle: EnvironmentHandle,
    mode: Mode,
    /// The record as last read.
    environment: environment.Environment,
    /// A `faces` environment's six, through `loader.faceLoader`; `.none` for a gradient.
    faces: [6]asset.AssetHandle = @splat(.none),
    /// The face payloads the cube was last prefiltered from: a different current one means a
    /// file reload, and a prefilter again.
    built_from: [6]?*const loader.FaceImage = @splat(null),
    /// A prefilter is wanted: the record was read, and nothing has been made from it yet.
    wanted: bool = true,
    job: ?*PrefilterJob = null,
    state: EnvironmentState = .pending,
};

pub const Content = struct {
    gpa: Allocator,
    renderer: *Renderer,
    assets: *asset.Registry,
    limits: Limits,
    materials: core.HandlePool(MaterialTag, MaterialEntry) = .empty,
    models: core.HandlePool(Model, ModelEntry) = .empty,
    environments: core.HandlePool(EnvironmentTag, EnvironmentEntry) = .empty,
    tones: core.HandlePool(ToneTag, ToneEntry) = .empty,
    /// Prefilters still running for environments released since; freed once each finishes.
    abandoned: std.ArrayList(*PrefilterJob) = .empty,

    const Self = @This();

    /// Records are read from `assets`' own store, so the two can never disagree about which
    /// packages are loaded.
    pub fn init(gpa: Allocator, renderer: *Renderer, assets: *asset.Registry, limits: Limits) Self {
        return .{ .gpa = gpa, .renderer = renderer, .assets = assets, .limits = limits };
    }

    /// Releases everything, whatever its count. Materials go first, so each texture is freed
    /// at its own release rather than with its last material (`runtime-geometry.md` §4.1;
    /// either order is now safe). Each reference this holds is released,
    /// so a clean teardown leaves nothing held; then every mesh and texture made through
    /// `render3d`'s loaders is handed back with `unloadWith`, which also covers a caller's own
    /// acquisitions through them.
    pub fn deinit(self: *Self) void {
        var materials = self.materials.iterator();
        while (materials.next()) |entry| {
            self.renderer.destroyMaterial(entry.value.handle);
            for (entry.value.textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        }
        self.materials.deinit(self.gpa);
        var models = self.models.iterator();
        while (models.next()) |entry| {
            for (entry.value.meshes) |handle| self.assets.release(handle);
            self.releaseAnimation(entry.value);
            self.freeModel(entry.value);
        }
        self.models.deinit(self.gpa);
        // A running prefilter reads only its own copies, but its job is freed here.
        self.assets.tasks.wait();
        var environments = self.environments.iterator();
        while (environments.next()) |entry| {
            if (entry.value.job) |job| job.destroy();
            for (entry.value.faces) |face| if (!face.isNone()) self.assets.release(face);
            self.renderer.destroyEnvironment(entry.value.handle);
        }
        self.environments.deinit(self.gpa);
        var tones = self.tones.iterator();
        while (tones.next()) |entry| self.renderer.destroyTone(entry.value.handle);
        self.tones.deinit(self.gpa);
        for (self.abandoned.items) |job| job.destroy();
        self.abandoned.deinit(self.gpa);
        _ = self.assets.unloadWith(self.gpa, loader.faceLoader());
        _ = self.assets.unloadWith(self.gpa, asset.color_lut.colorLutLoader());
        _ = self.assets.unloadWith(self.gpa, loader.meshLoader(self.renderer));
        _ = self.assets.unloadWith(self.gpa, loader.textureLoader(self.renderer));
        self.* = undefined;
    }

    // -- models ------------------------------------------------------------------------

    /// Resolves a `foundry:model` record: every part and slot validated, each distinct mesh
    /// and texture acquired once, each distinct material created once. The same ID acquired
    /// again is the same handle with one more reference.
    pub fn acquireModel(self: *Self, id: ContentId) Error!ModelHandle {
        var existing = self.models.iterator();
        while (existing.next()) |entry| if (entry.value.id.eql(id)) {
            if (entry.value.state == .pending) try self.completeModel(entry.id);
            entry.value.refs += 1;
            return entry.id;
        };
        const record = try self.modelRecord(id);
        var built = try self.buildModel(record, .acquire);
        errdefer self.dropModel(&built);
        return self.models.add(self.gpa, built);
    }

    /// `acquireModel`, without waiting (`background.md` §8). The record is read and refused
    /// now, as `acquireModel` refuses it; every mesh, texture, skeleton and clip it names is
    /// requested, and the model is pending until all of them have finished.
    ///
    /// The same ID is one model either way. Acquiring a model that is still pending completes
    /// it on the calling thread, as `asset.Registry.acquire` completes a pending asset.
    pub fn requestModel(self: *Self, id: ContentId) Error!ModelHandle {
        var existing = self.models.iterator();
        while (existing.next()) |entry| if (entry.value.id.eql(id)) {
            entry.value.refs += 1;
            return entry.id;
        };
        const record = try self.modelRecord(id);
        var built = try self.buildModel(record, .request);
        errdefer self.dropModel(&built);
        const handle = try self.models.add(self.gpa, built);
        // Parts that were already here make a model that is ready at once.
        _ = try self.settle(handle);
        return handle;
    }

    /// Where the model is, the join checked first. Null for a stale handle.
    pub fn modelState(self: *Self, handle: ModelHandle) Error!?ModelState {
        if (self.models.getConst(handle) == null) return null;
        return try self.settle(handle);
    }

    /// Whether a draw of the model submits its parts.
    pub fn modelReady(self: *Self, handle: ModelHandle) Error!bool {
        return (try self.modelState(handle)) == .ready;
    }

    pub fn releaseModel(self: *Self, handle: ModelHandle) void {
        const entry = self.models.get(handle) orelse {
            log.warn("release of a model handle that is stale or was never issued", .{});
            return;
        };
        entry.refs -= 1;
        if (entry.refs != 0) return;
        self.dropModel(entry);
        _ = self.models.remove(handle);
    }

    /// One `drawMesh` per part, in record order, at `world · part`, with the slot's material
    /// or its override. **A refused draw records nothing**: the handle, the world matrix and
    /// every override are checked before the first part is submitted. A part whose mesh is
    /// missing, or which its current mesh cannot draw, is skipped and reported once.
    ///
    /// **A model that is not ready submits nothing and is not an error**: a pending one is
    /// counted in `Stats.pending_models`, and a failed one was said when it failed.
    pub fn drawModel(self: *Self, draw: ModelDraw) Error!void {
        const slot_count = (self.models.getConst(draw.model) orelse return error.InvalidModel).slots.len;
        for (draw.world.cols) |column| for (column) |value| {
            if (!std.math.isFinite(value)) return error.InvalidTransform;
        };
        for (draw.overrides, 0..) |override, i| {
            if (override.slot >= slot_count) return error.InvalidOverride;
            for (draw.overrides[0..i]) |earlier| if (earlier.slot == override.slot) return error.InvalidOverride;
            if (!self.renderer.isMaterial(override.material)) return error.InvalidMaterial;
        }
        switch (try self.settle(draw.model)) {
            .ready => {},
            .pending => {
                self.renderer.stats.pending_models += 1;
                return;
            },
            .failed => return,
        }
        const model = self.models.getConst(draw.model).?;
        // Preflight every current mesh and animation asset before any part is submitted.
        try self.checkAnimation(model.*);
        if (model.skeleton.isNone()) {
            if (draw.skin != null) return error.UnexpectedSkin;
        } else {
            const skeleton = self.skeletonOf(draw.model) orelse return error.SkeletonMismatch;
            const matrices = draw.skin orelse return error.MissingSkin;
            try @import("skinning.zig").validate(matrices, skeleton.parents.len);
        }
        for (model.parts) |part| {
            if (part.mesh.isNone()) continue;
            const mesh = loader.meshOf(self.assets, part.mesh, self.renderer) orelse continue;
            const joint_count = self.renderer.meshJointCount(mesh) orelse return error.InvalidMesh;
            try self.renderer.validateSkin(mesh, if (joint_count != 0) draw.skin else null);
        }

        for (model.slots) |slot| try self.refresh(slot);
        for (draw.overrides) |override| if (self.entryOf(override.material)) |slot| try self.refresh(slot);

        const parts = self.models.get(draw.model).?.parts;
        for (parts) |*part| {
            if (part.mesh.isNone()) continue;
            const mesh = loader.meshOf(self.assets, part.mesh, self.renderer) orelse continue;
            const joint_count = self.renderer.meshJointCount(mesh) orelse return error.InvalidMesh;
            const material = for (draw.overrides) |override| {
                if (override.slot == part.slot) break override.material;
            } else self.materials.getConst(model.slots[part.slot]).?.handle;
            self.renderer.drawMesh(.{
                .mesh = mesh,
                .submesh = part.submesh,
                .material = material,
                .world = Mat4.mul(draw.world, part.local),
                .skin = if (joint_count != 0) draw.skin else null,
            }) catch |err| switch (err) {
                error.InvalidSubmesh, error.MissingStream, error.InvalidTransform => {
                    if (!part.reported) log.warn("model {f}: a part cannot be drawn ({t}); it is skipped", .{ model.id, err });
                    part.reported = true;
                },
                else => return err,
            };
        }
    }

    /// The model's placed lights at `world`, written into `out` in record order, as the slice
    /// of `out` they fill (`environment.md` §6.2, ADR-0085). The game submits them through
    /// `addLight` like any other light, so the frame's limit and placement stay the game's; no
    /// light is drawn because a model is.
    ///
    /// Each light's world matrix is `world · placement`. A light has no scale, and none is
    /// taken from `world`'s: its direction is normalized where it is packed. A model that is not
    /// ready places nothing, as it draws nothing. **A refusal writes nothing**: a stale handle,
    /// a non-finite `world`, or an `out` shorter than the model's lights (`TooManyLights`;
    /// `lightCount` says how many it needs).
    pub fn modelLights(self: *Self, handle: ModelHandle, world: Mat4, out: []Light) Error![]Light {
        const model = self.models.getConst(handle) orelse return error.InvalidModel;
        for (world.cols) |column| for (column) |value| {
            if (!std.math.isFinite(value)) return error.InvalidTransform;
        };
        if (out.len < model.lights.len) return error.TooManyLights;
        if (try self.settle(handle) != .ready) return out[0..0];
        const lights = self.models.getConst(handle).?.lights;
        for (lights, out[0..lights.len]) |placed, *light| {
            light.* = placed.light;
            light.world = Mat4.mul(world, placed.local);
        }
        return out[0..lights.len];
    }

    /// How many lights `modelLights` writes for the model, or null for a stale handle.
    pub fn lightCount(self: *const Self, handle: ModelHandle) ?u32 {
        return @intCast((self.models.getConst(handle) orelse return null).lights.len);
    }

    /// Current payloads, borrowed until the next asset/content reload, never retained by us.
    pub fn skeletonOf(self: *Self, handle: ModelHandle) ?*const asset.skeleton.Skeleton {
        const model = self.models.getConst(handle) orelse return null;
        if (model.skeleton.isNone()) return null;
        const loaded = self.assets.getIfLoader(model.skeleton, asset.skeletonLoader()) orelse return null;
        return asset.skeleton.fromPayload(loaded.payload);
    }

    pub fn clipOf(self: *Self, handle: ModelHandle, name: []const u8) ?*const asset.animation.Animation {
        const model = self.models.getConst(handle) orelse return null;
        for (model.clips) |clip| if (std.mem.eql(u8, clip.name, name)) {
            const loaded = self.assets.getIfLoader(clip.handle, asset.animationLoader()) orelse return null;
            return asset.animation.fromPayload(loaded.payload);
        };
        return null;
    }

    /// The model's material slots, which overrides index, or null for a stale handle.
    pub fn slotCount(self: *const Self, handle: ModelHandle) ?u32 {
        return @intCast((self.models.getConst(handle) orelse return null).slots.len);
    }

    /// Whether drawing the model needs a palette: it names a skeleton.
    pub fn isSkinned(self: *const Self, handle: ModelHandle) bool {
        const model = self.models.getConst(handle) orelse return false;
        return !model.skeleton.isNone();
    }

    // -- materials ---------------------------------------------------------------------

    /// A `foundry:material` record as a renderer material, for code that draws meshes itself
    /// or overrides a slot. Its handle survives every rebuild; `releaseMaterial` gives it back.
    pub fn acquireMaterial(self: *Self, id: ContentId) Error!MaterialHandle {
        const record = self.assets.store.lookup(id) orelse return error.MaterialNotFound;
        if (!record.schema_id.eql(asset.schemas.material.id)) return error.NotAMaterial;
        const entry = try self.retainMaterial(id, .acquire);
        return self.materials.getConst(entry).?.handle;
    }

    /// A runtime material (`runtime-geometry.md` §7), followed across texture and package
    /// reloads as a record's material is, behind a handle that survives every rebuild. It
    /// overrides a compiled model's slot through `SlotOverride`, and `releaseMaterial` gives it
    /// back. A `runtime` texture stays bound after it is destroyed, until this is released or
    /// rebuilt (§4.1). **A refusal holds nothing**: its values and textures are the caller's
    /// code, so they are refused here rather than drawn as the placeholder.
    pub fn createMaterial(self: *Self, material: RuntimeMaterial) Error!MaterialHandle {
        var textures: [5]asset.AssetHandle = @splat(.none);
        errdefer for (textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        const handles = try self.bindRuntime(material, &textures);
        const handle = try self.renderer.createMaterial(material.desc(handles), material_label);
        errdefer self.renderer.destroyMaterial(handle);
        _ = try self.materials.add(self.gpa, .{
            .id = .none,
            .runtime = material,
            .refs = 1,
            .handle = handle,
            .textures = textures,
            .built_from = handles,
        });
        return handle;
    }

    /// A runtime material's five textures as the renderer binds them, acquiring each content
    /// one into `textures`. Whatever was acquired is the caller's to release on failure.
    fn bindRuntime(self: *Self, material: RuntimeMaterial, textures: *[5]asset.AssetHandle) Error![5]TextureHandle {
        var handles: [5]TextureHandle = @splat(.none);
        for (material.refs(), &handles, textures) |ref, *handle, *texture| switch (ref) {
            .none => {},
            .runtime => |runtime| handle.* = runtime,
            .content => |texture_id| {
                // The registry refuses an ID with no record, or one that is not a texture.
                texture.* = self.assets.acquireWith(self.gpa, texture_id, loader.textureLoader(self.renderer)) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return error.TextureNotFound,
                };
                handle.* = loader.textureOf(self.assets, texture.*, self.renderer) orelse return error.TextureNotFound;
            },
        };
        return handles;
    }

    /// Rebuilds a material this made if a texture moved under it, as `drawModel` does for its
    /// slots: before a caller draws a mesh of its own with it.
    pub fn refreshMaterial(self: *Self, handle: MaterialHandle) Error!void {
        if (self.entryOf(handle)) |entry| try self.refresh(entry);
    }

    pub fn releaseMaterial(self: *Self, handle: MaterialHandle) void {
        const entry = self.entryOf(handle) orelse {
            log.warn("release of a material handle Content did not issue", .{});
            return;
        };
        self.releaseEntry(entry);
    }

    // -- tones (`tone.md` §8) -----------------------------------------------------------

    /// A `foundry:tone` by content ID, its grade and table resolved and uploaded now: the handle
    /// a frame names in `FrameView.tone`. The same ID again is the same handle with one more
    /// reference. A tone naming a grade that is not a `foundry:color_grade`, or a grade naming a
    /// table that is not a loadable `foundry:color_lut`, is said by name and returns
    /// `InvalidToneRecord`, holding nothing. A reload re-reads it behind the same handle.
    pub fn acquireTone(self: *Self, id: ContentId) Error!render3d_ToneHandle {
        var existing = self.tones.iterator();
        while (existing.next()) |entry| if (entry.value.id.eql(id)) {
            entry.value.refs += 1;
            return entry.value.handle;
        };
        const record = self.assets.store.lookup(id) orelse return error.ToneNotFound;
        if (!record.schema_id.eql(asset.tone.tone_schema.id)) return error.NotATone;
        const handle = try self.makeTone(id, null);
        errdefer self.renderer.destroyTone(handle);
        _ = try self.tones.add(self.gpa, .{ .id = id, .refs = 1, .handle = handle });
        return handle;
    }

    /// Whether `id` is a tone `acquireTone` would try, without touching the device: its record is
    /// there and reads. Its grade and table are only read when it is acquired.
    pub fn checkTone(self: *const Self, id: ContentId) Error!void {
        const record = self.assets.store.lookup(id) orelse return error.ToneNotFound;
        if (!record.schema_id.eql(asset.tone.tone_schema.id)) return error.NotATone;
        _ = asset.tone.decodeTone(record.fields) catch return error.InvalidToneRecord;
    }

    /// The exposure a tone's record asks for now: null when it names none, or no longer reads.
    pub fn toneExposure(self: *const Self, id: ContentId) ?asset.tone.Exposure {
        const record = self.assets.store.lookup(id) orelse return null;
        if (!record.schema_id.eql(asset.tone.tone_schema.id)) return null;
        return (asset.tone.decodeTone(record.fields) catch return null).exposure;
    }

    pub fn releaseTone(self: *Self, handle: render3d_ToneHandle) void {
        var it = self.tones.iterator();
        while (it.next()) |entry| if (entry.value.handle.eql(handle)) {
            entry.value.refs -= 1;
            if (entry.value.refs == 0) {
                self.renderer.destroyTone(handle);
                _ = self.tones.remove(entry.id);
            }
            return;
        };
        log.warn("release of a tone handle Content did not issue", .{});
    }

    /// Reads the record, its grade and its table, and makes the renderer's tone, or writes it
    /// over `into`. The table's asset is released once the renderer has copied it.
    fn makeTone(self: *Self, id: ContentId, into: ?render3d_ToneHandle) Error!render3d_ToneHandle {
        var lut_asset: asset.AssetHandle = .none;
        defer if (!lut_asset.isNone()) self.assets.release(lut_asset);
        const why: []const u8 = blk: {
            const record = self.assets.store.lookup(id) orelse break :blk "its record is not in any loaded package";
            if (!record.schema_id.eql(asset.tone.tone_schema.id)) break :blk "its record is not a foundry:tone";
            const decoded = asset.tone.decodeTone(record.fields) catch |err| break :blk asset.tone.describe(err);
            var desc: renderer_mod.ToneDesc = .{ .name = id, .curve = decoded.curve, .bloom = decoded.bloom };
            if (decoded.exposure) |e| {
                if (e.mode == .auto) desc.metering = tone_mod.Metering.of(e);
            }
            if (decoded.grade) |grade_id| {
                const grade_record = self.assets.store.lookup(grade_id) orelse break :blk "names a grade that is not in any loaded package";
                if (!grade_record.schema_id.eql(asset.tone.grade_schema.id)) break :blk "names a grade that is not a foundry:color_grade";
                const grade = asset.tone.decodeGrade(grade_record.fields) catch |err| break :blk asset.tone.describe(err);
                desc.grade = tone_mod.fold(grade);
                if (grade.lut) |lut_id| {
                    lut_asset = self.obtain(.acquire, lut_id, asset.color_lut.colorLutLoader()) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => break :blk "names a grade whose table is not a loadable foundry:color_lut",
                    };
                    const payload = self.assets.payloadOf(lut_asset) orelse break :blk "names a grade whose table did not load";
                    desc.lut = asset.color_lut.fromPayload(payload);
                }
            }
            if (into) |handle| {
                try self.renderer.writeTone(handle, desc);
                return handle;
            }
            return self.renderer.createTone(desc);
        };
        log.warn("tone {f}: {s}", .{ id, why });
        return error.InvalidToneRecord;
    }

    // -- environments (`environment.md` §7.4) ------------------------------------------

    /// A `foundry:environment` by content ID, faces decoded and prefiltered on this thread: the
    /// handle a frame names in `FrameView.environment`, ready when this returns. The same ID
    /// again is the same handle with one more reference. A record, face or prefilter that
    /// refuses it is said by name and returns `InvalidEnvironmentRecord`, holding nothing.
    pub fn acquireEnvironment(self: *Self, id: ContentId) Error!EnvironmentHandle {
        const handle = try self.retainEnvironment(id, .acquire);
        const entry = self.environments.get(handle).?;
        if (entry.state == .pending) try self.completeEnvironment(handle);
        if (self.environments.getConst(handle).?.state == .failed) {
            self.releaseEntryEnvironment(handle);
            return error.InvalidEnvironmentRecord;
        }
        return self.environments.getConst(handle).?.handle;
    }

    /// Whether `id` is an environment `requestEnvironment` would try: its record is there and
    /// reads. Its faces are only read when it is requested.
    pub fn checkEnvironment(self: *const Self, id: ContentId) Error!void {
        const record = self.assets.store.lookup(id) orelse return error.EnvironmentNotFound;
        if (!record.schema_id.eql(environment.schema.id)) return error.NotAnEnvironment;
        _ = environment.decode(record.fields) catch return error.InvalidEnvironmentRecord;
    }

    /// `acquireEnvironment` without waiting (ADR-0083): faces decode and the prefilter runs on
    /// the registry's background pool, and `environmentState` settles it. Only what needs no
    /// work is refused now: no record, or not an environment. Until it is ready a frame may
    /// name it, and it lights nothing.
    pub fn requestEnvironment(self: *Self, id: ContentId) Error!EnvironmentHandle {
        const handle = try self.retainEnvironment(id, .request);
        return self.environments.getConst(handle).?.handle;
    }

    /// Where the environment is, settling it first: a finished prefilter is written to the
    /// renderer here, outside a frame's submission window, and a face whose file reloaded is
    /// prefiltered again, the old cube lighting until the new one lands. A game asks before
    /// each frame that names a requested environment. Null for a handle this did not issue.
    pub fn environmentState(self: *Self, handle: EnvironmentHandle) Error!?EnvironmentState {
        const entry = self.environmentEntryOf(handle) orelse return null;
        try self.settleEnvironment(entry);
        self.sweepAbandoned();
        return self.environments.getConst(entry).?.state;
    }

    pub fn releaseEnvironment(self: *Self, handle: EnvironmentHandle) void {
        const entry = self.environmentEntryOf(handle) orelse {
            log.warn("release of an environment handle Content did not issue", .{});
            return;
        };
        self.releaseEntryEnvironment(entry);
    }

    fn retainEnvironment(self: *Self, id: ContentId, mode: Mode) Error!core.Handle(EnvironmentTag) {
        var existing = self.environments.iterator();
        while (existing.next()) |entry| if (entry.value.id.eql(id)) {
            entry.value.refs += 1;
            return entry.id;
        };
        const record = self.assets.store.lookup(id) orelse return error.EnvironmentNotFound;
        if (!record.schema_id.eql(environment.schema.id)) return error.NotAnEnvironment;
        const handle = try self.renderer.createEnvironment(id);
        errdefer self.renderer.destroyEnvironment(handle);
        const entry = try self.environments.add(self.gpa, .{
            .id = id,
            .refs = 1,
            .handle = handle,
            .mode = mode,
            .environment = undefined,
        });
        errdefer _ = self.environments.remove(entry);
        try self.readEnvironment(entry, mode);
        return entry;
    }

    /// Reads the record and obtains its faces, new ones held before old ones are released. A
    /// record that no longer reads keeps what the entry had, said once, as a model's does.
    fn readEnvironment(self: *Self, handle: core.Handle(EnvironmentTag), mode: Mode) Error!void {
        const id = self.environments.getConst(handle).?.id;
        const why: []const u8 = blk: {
            const record = self.assets.store.lookup(id) orelse break :blk "its record is not in any loaded package";
            if (!record.schema_id.eql(environment.schema.id)) break :blk "its record is not a foundry:environment";
            const decoded = environment.decode(record.fields) catch |err| break :blk environment.describe(err);
            var faces: [6]asset.AssetHandle = @splat(.none);
            errdefer for (faces) |face| if (!face.isNone()) self.assets.release(face);
            if (decoded.source == .faces) for (decoded.source.faces, &faces) |face_id, *face| {
                face.* = self.obtain(mode, face_id, loader.faceLoader()) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => {
                        for (faces) |held| if (!held.isNone()) self.assets.release(held);
                        break :blk "a face is not a loadable foundry:texture";
                    },
                };
            };
            const entry = self.environments.get(handle).?;
            for (entry.faces) |face| if (!face.isNone()) self.assets.release(face);
            entry.faces = faces;
            entry.environment = decoded;
            entry.mode = mode;
            entry.wanted = true;
            return;
        };
        const entry = self.environments.get(handle).?;
        log.warn("environment {f}: {s}", .{ id, why });
        // A ready environment keeps lighting with what it had; one never made has failed.
        if (entry.state != .ready) {
            entry.state = .failed;
            entry.wanted = false;
        }
    }

    /// Advances one entry as far as it can go without waiting: a finished job is written, a
    /// wanted prefilter whose faces are all here is started, a reloaded face is wanted again.
    fn settleEnvironment(self: *Self, handle: core.Handle(EnvironmentTag)) Error!void {
        const entry = self.environments.get(handle).?;
        if (entry.job) |job| {
            if (!job.done.isSet()) return;
            try self.landEnvironment(handle);
            return;
        }
        if (!entry.wanted and entry.state == .ready) {
            for (entry.faces, entry.built_from) |face, built| {
                if (face.isNone()) continue;
                if (loader.faceOf(self.assets, face) != built) entry.wanted = true;
            }
        }
        if (!entry.wanted) return;
        for (entry.faces) |face| if (!face.isNone() and self.assets.state(face).? == .pending) return;
        const job = try self.startPrefilter(handle) orelse return;
        if (entry.mode == .acquire) {
            PrefilterJob.run(job);
            job.done.set();
            try self.landEnvironment(handle);
            return;
        }
        self.assets.tasks.start(.{ .context = job, .call = PrefilterJob.run }, &job.done) catch {
            // The pool's queue is full: nothing started, and the next settle tries again.
            job.destroy();
            self.environments.get(handle).?.job = null;
            return;
        };
        job.started = true;
    }

    /// The job for a wanted prefilter, its faces copied so the task reads nothing the registry
    /// may reload under it; null, and the entry failed, when a face did not load.
    fn startPrefilter(self: *Self, handle: core.Handle(EnvironmentTag)) Error!?*PrefilterJob {
        const entry = self.environments.get(handle).?;
        const job = try self.gpa.create(PrefilterJob);
        job.* = .{ .gpa = self.gpa, .environment = entry.environment };
        errdefer job.destroy();
        var built: [6]?*const loader.FaceImage = @splat(null);
        for (entry.faces, &built) |face, *from| {
            if (face.isNone()) continue;
            const image = loader.faceOf(self.assets, face) orelse {
                const id = self.assets.idOf(face).?;
                log.warn("environment {f}: face {f} did not load", .{ entry.id, id });
                job.destroy();
                entry.wanted = false;
                if (entry.state != .ready) entry.state = .failed;
                return null;
            };
            from.* = image;
            const pixels = try self.gpa.dupe(u8, image.image.pixels);
            job.faces[job.face_count] = .{ .image = .{ .width = image.image.width, .height = image.image.height, .pixels = pixels }, .color_space = image.color_space };
            job.face_count += 1;
        }
        entry.built_from = built;
        entry.wanted = false;
        entry.job = job;
        return job;
    }

    /// A finished job's cube written to the renderer, or its refusal said. Inside a frame's
    /// submission window the write waits for the next settle.
    fn landEnvironment(self: *Self, handle: core.Handle(EnvironmentTag)) Error!void {
        const entry = self.environments.get(handle).?;
        const job = entry.job.?;
        if (job.result) |*prefiltered| {
            self.renderer.writeEnvironment(entry.handle, prefiltered, environment_label) catch |err| switch (err) {
                error.InFrame => return,
                else => return err,
            };
            entry.state = .ready;
        } else |err| switch (err) {
            error.OutOfMemory => {
                entry.job = null;
                job.destroy();
                return error.OutOfMemory;
            },
            else => |refusal| {
                log.warn("environment {f}: {s}", .{ entry.id, environment.describe(refusal) });
                if (entry.state != .ready) entry.state = .failed;
            },
        }
        entry.job = null;
        job.destroy();
    }

    /// `acquireEnvironment` of a requested one: every face completed here, any running job
    /// waited for, and the prefilter run on this thread.
    fn completeEnvironment(self: *Self, handle: core.Handle(EnvironmentTag)) Error!void {
        const entry = self.environments.get(handle).?;
        entry.mode = .acquire;
        for (entry.faces) |face| if (!face.isNone()) try self.completeAsset(face);
        if (entry.job != null) self.assets.tasks.wait();
        try self.settleEnvironment(handle);
        // A job that landed inside the window is written by the next settle; there is none
        // here to wait for, so an acquire inside the window is refused as a write is.
        if (self.environments.getConst(handle).?.state == .pending) return error.InFrame;
    }

    fn releaseEntryEnvironment(self: *Self, handle: core.Handle(EnvironmentTag)) void {
        const entry = self.environments.get(handle) orelse return;
        entry.refs -= 1;
        if (entry.refs != 0) return;
        if (entry.job) |job| {
            if (job.done.isSet() or !job.started) job.destroy() else self.abandoned.append(self.gpa, job) catch {
                // No room to remember it: wait for it here, which only a teardown would.
                self.assets.tasks.wait();
                job.destroy();
            };
        }
        for (entry.faces) |face| if (!face.isNone()) self.assets.release(face);
        self.renderer.destroyEnvironment(entry.handle);
        _ = self.environments.remove(handle);
    }

    fn sweepAbandoned(self: *Self) void {
        var i: usize = 0;
        while (i < self.abandoned.items.len) {
            const job = self.abandoned.items[i];
            if (!job.done.isSet()) {
                i += 1;
                continue;
            }
            job.destroy();
            _ = self.abandoned.swapRemove(i);
        }
    }

    fn environmentEntryOf(self: *Self, handle: EnvironmentHandle) ?core.Handle(EnvironmentTag) {
        var it = self.environments.iterator();
        while (it.next()) |entry| if (entry.value.handle.eql(handle)) return entry.id;
        return null;
    }

    // -- reload ------------------------------------------------------------------------

    /// Re-reads every model and material record, after a package reload has moved `app`'s
    /// content generation. A changed part, slot or colour is not a changed file, so
    /// nothing else notices it (`assets.md`'s hot-reload Resolution).
    ///
    /// Materials first, in handle order, then models: a model that now names a new
    /// material resolves it fresh. A model whose record has gone, or no longer reads, keeps
    /// drawing what it had and says so, as a failed asset reload changes nothing.
    pub fn contentChanged(self: *Self) Error!void {
        var materials = self.materials.iterator();
        while (materials.next()) |entry| try self.resolveMaterial(entry.id, if (entry.value.pending) .request else .acquire);

        // Environments re-read and prefiltered again as they were obtained: an acquired one on
        // this thread, a requested one on the pool, lighting with its old cube meanwhile.
        var environments = self.environments.iterator();
        while (environments.next()) |entry| {
            if (entry.value.job != null) {
                // A prefilter of the old record is running; it lands, and this one follows it.
                if (entry.value.mode == .acquire) self.assets.tasks.wait();
                try self.settleEnvironment(entry.id);
            }
            try self.readEnvironment(entry.id, entry.value.mode);
            try self.settleEnvironment(entry.id);
        }

        // A tone that no longer reads keeps drawing as it did, said once.
        var tones = self.tones.iterator();
        while (tones.next()) |entry| _ = self.makeTone(entry.value.id, entry.value.handle) catch |err| switch (err) {
            error.InvalidToneRecord => {},
            else => return err,
        };

        var models = self.models.iterator();
        while (models.next()) |entry| {
            const id = entry.value.id;
            const record = self.modelRecord(id) catch |err| {
                log.warn("model {f} could not be re-read ({t}); keeping what it had", .{ id, err });
                continue;
            };
            // A model still pending stays requested: the reload is no reason to wait for it.
            const mode: Mode = if (entry.value.state == .pending) .request else .acquire;
            var built = self.buildModel(record, mode) catch |err| switch (err) {
                error.InvalidModelRecord => continue,
                else => return err,
            };
            const slot = self.models.get(entry.id).?;
            built.refs = slot.refs;
            var old = slot.*;
            slot.* = built;
            self.dropModel(&old);
            if (mode == .request) _ = try self.settle(entry.id);
        }
    }

    // -- internals ---------------------------------------------------------------------

    fn modelRecord(self: *Self, id: ContentId) Error!asset.Record {
        const record = self.assets.store.lookup(id) orelse return error.ModelNotFound;
        if (!record.schema_id.eql(asset.schemas.model.id)) return error.NotAModel;
        return record;
    }

    /// Reads and validates the whole record before acquiring anything, so a refusal leaves
    /// nothing held. Requested, it refuses only what needs no bytes, and the rest waits for
    /// `settle`.
    fn buildModel(self: *Self, record: asset.Record, mode: Mode) Error!ModelEntry {
        const gpa = self.gpa;
        const slot_list = listField(record.fields, "slots") orelse return refuse(record, "has no readable slots");
        const part_list = listField(record.fields, "parts") orelse return refuse(record, "has no readable parts");
        if (slot_list.len > self.limits.max_slots) return refuse(record, "has more slots than render3d's limit");
        if (part_list.len > self.limits.max_parts) return refuse(record, "has more parts than render3d's limit");

        const slot_ids = try gpa.alloc(ContentId, slot_list.len);
        defer gpa.free(slot_ids);
        for (slot_ids, 0..) |*slot_id, i| {
            const fields = (slot_list.nestedAt(@intCast(i)) catch null) orelse return refuse(record, "has a slot that cannot be read");
            slot_id.* = idField(fields, "material") orelse return refuse(record, "has a slot with no material");
        }

        const parts = try gpa.alloc(Part, part_list.len);
        var parts_owned = true;
        defer if (parts_owned) gpa.free(parts);
        const mesh_ids = try gpa.alloc(ContentId, part_list.len);
        defer gpa.free(mesh_ids);
        for (parts, mesh_ids, 0..) |*part, *mesh_id, i| {
            const fields = (part_list.nestedAt(@intCast(i)) catch null) orelse return refuse(record, "has a part that cannot be read");
            mesh_id.* = idField(fields, "mesh") orelse return refuse(record, "has a part with no mesh");
            const submesh = uintField(fields, "submesh") orelse return refuse(record, "has a part with no submesh");
            const slot = uintField(fields, "slot") orelse return refuse(record, "has a part with no slot");
            if (slot >= slot_ids.len) return refuse(record, "has a part naming a slot it does not have");
            const translation = vec3Field(fields, "translation") orelse return refuse(record, "has a part with no translation");
            const scale = vec3Field(fields, "scale") orelse return refuse(record, "has a part with no scale");
            const r = nestedField(fields, "rotation") orelse return refuse(record, "has a part with no rotation");
            const rotation = core.math.Quat.validated(
                floatField(r, "x") orelse std.math.nan(f32),
                floatField(r, "y") orelse std.math.nan(f32),
                floatField(r, "z") orelse std.math.nan(f32),
                floatField(r, "w") orelse std.math.nan(f32),
            ) catch return refuse(record, "has a part whose rotation is not a unit quaternion");
            const transform: core.math.Transform = .{ .translation = translation, .rotation = rotation, .scale = scale };
            if (!transform.isValid()) return refuse(record, "has a part whose transform is not finite");
            part.* = .{ .mesh = .none, .submesh = submesh, .slot = slot, .local = transform.toMat4() };
        }

        const lights = try self.readLights(record);
        var lights_owned = true;
        defer if (lights_owned) gpa.free(lights);

        // Everything read; now acquire, releasing what was taken if anything fails.
        const slots = try gpa.alloc(EntryHandle, slot_ids.len);
        var retained: usize = 0;
        errdefer {
            for (slots[0..retained]) |entry| self.releaseEntry(entry);
            gpa.free(slots);
        }
        for (slot_ids) |slot_id| {
            slots[retained] = try self.retainMaterial(slot_id, mode);
            retained += 1;
        }

        var meshes: std.ArrayList(asset.AssetHandle) = .empty;
        errdefer {
            for (meshes.items) |handle| self.assets.release(handle);
            meshes.deinit(gpa);
        }
        for (parts, mesh_ids, 0..) |*part, mesh_id, i| {
            // A mesh named twice is acquired once, and a failure is reported once.
            for (mesh_ids[0..i], parts[0..i]) |earlier_id, earlier| {
                if (earlier_id.eql(mesh_id)) {
                    part.mesh = earlier.mesh;
                    break;
                }
            } else {
                const mesh_loader = loader.meshLoader(self.renderer);
                const got = switch (mode) {
                    .acquire => self.assets.acquireWith(gpa, mesh_id, mesh_loader),
                    .request => self.assets.requestWith(gpa, mesh_id, mesh_loader),
                };
                part.mesh = got catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => blk: {
                        log.warn("model {f}: mesh {f} did not load ({t}); its parts are dropped", .{ record.id, mesh_id, err });
                        break :blk .none;
                    },
                };
                if (!part.mesh.isNone()) meshes.append(gpa, part.mesh) catch |err| {
                    self.assets.release(part.mesh);
                    return err;
                };
            }
        }

        var skeleton = asset.AssetHandle.none;
        if (idField(record.fields, "skeleton")) |skeleton_id| {
            skeleton = self.obtain(mode, skeleton_id, asset.skeletonLoader()) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => refuse(record, "has a skeleton that cannot be loaded"),
            };
        }
        errdefer if (!skeleton.isNone()) self.assets.release(skeleton);
        var clips: std.ArrayList(NamedClip) = .empty;
        errdefer {
            for (clips.items) |clip| {
                self.assets.release(clip.handle);
                gpa.free(clip.name);
            }
            clips.deinit(gpa);
        }
        if (listField(record.fields, "clips")) |list| {
            if (list.len > @min(self.limits.max_clips, 1024)) return refuse(record, "has too many clips");
            var name_bytes: usize = 0;
            for (0..list.len) |i| {
                const fields = (list.nestedAt(@intCast(i)) catch null) orelse return refuse(record, "has an unreadable clip");
                const name = (fields.stringAt(indexOf(fields, "name") orelse return refuse(record, "has an unnamed clip")) catch null) orelse return refuse(record, "has an unnamed clip");
                if (name.len == 0 or name.len > @min(self.limits.max_clip_name_bytes, 65_536) -| name_bytes) return refuse(record, "has an empty or over-limit clip name");
                name_bytes += name.len;
                for (clips.items) |earlier| if (std.mem.eql(u8, name, earlier.name)) return refuse(record, "has duplicate clip names");
                const clip_id = idField(fields, "clip") orelse return refuse(record, "has a clip with no asset");
                const owned_name = try gpa.dupe(u8, name);
                errdefer gpa.free(owned_name);
                const clip = self.obtain(mode, clip_id, asset.animationLoader()) catch |err| return switch (err) {
                    error.OutOfMemory => error.OutOfMemory,
                    else => refuse(record, "has a clip that cannot be loaded"),
                };
                errdefer self.assets.release(clip);
                try clips.append(gpa, .{ .name = owned_name, .handle = clip });
            }
        }
        var built: ModelEntry = .{ .id = record.id, .refs = 1, .parts = parts, .lights = lights, .slots = slots, .meshes = meshes.items, .skeleton = skeleton, .clips = clips.items, .state = if (mode == .request) .pending else .ready };
        // A requested model's joint counts are checked once its parts are here.
        if (mode == .acquire) self.checkAnimation(built) catch return refuse(record, "has incompatible mesh, skeleton or clip joint counts");
        const owned_clips = try clips.toOwnedSlice(gpa);
        errdefer {
            for (owned_clips) |clip| {
                self.assets.release(clip.handle);
                gpa.free(clip.name);
            }
            gpa.free(owned_clips);
        }
        const owned_meshes = try meshes.toOwnedSlice(gpa);
        parts_owned = false;
        lights_owned = false;
        built.meshes = owned_meshes;
        built.clips = owned_clips;
        return built;
    }

    /// Version 4's `lights` (ADR-0085). A placement that cannot be read refuses the model, as a
    /// part's does. A light whose record is missing, is not a `foundry:light`, or is refused by
    /// its decoder is dropped and said, as a mesh that fails drops its parts: a model whose lamp
    /// a mod broke still draws.
    fn readLights(self: *Self, record: asset.Record) Error![]PlacedLight {
        const list = listField(record.fields, "lights") orelse return &.{};
        if (list.len > self.limits.max_lights) return refuse(record, "has more lights than render3d's limit");
        var out: std.ArrayList(PlacedLight) = .empty;
        errdefer out.deinit(self.gpa);
        try out.ensureTotalCapacityPrecise(self.gpa, list.len);
        for (0..list.len) |i| {
            const fields = (list.nestedAt(@intCast(i)) catch null) orelse return refuse(record, "has a light that cannot be read");
            const light_id = idField(fields, "light") orelse return refuse(record, "has a light with no record");
            const translation = vec3Field(fields, "translation") orelse return refuse(record, "has a light with no translation");
            const r = nestedField(fields, "rotation") orelse return refuse(record, "has a light with no rotation");
            const rotation = core.math.Quat.validated(
                floatField(r, "x") orelse std.math.nan(f32),
                floatField(r, "y") orelse std.math.nan(f32),
                floatField(r, "z") orelse std.math.nan(f32),
                floatField(r, "w") orelse std.math.nan(f32),
            ) catch return refuse(record, "has a light whose rotation is not a unit quaternion");
            const transform: core.math.Transform = .{ .translation = translation, .rotation = rotation, .scale = .init(1, 1, 1) };
            if (!transform.isValid()) return refuse(record, "has a light whose transform is not finite");
            const light_record = self.assets.store.lookup(light_id) orelse {
                log.warn("model {f}: light {f} is not in the loaded content; it is dropped", .{ record.id, light_id });
                continue;
            };
            if (!light_record.schema_id.eql(asset.light.schema.id)) {
                log.warn("model {f}: {f} is not a foundry:light; it is dropped", .{ record.id, light_id });
                continue;
            }
            const value = asset.light.decode(light_record.fields) catch |err| {
                log.warn("model {f}: light '{s}' {s}; it is dropped", .{ record.id, light_record.name, asset.light.describe(err) });
                continue;
            };
            out.appendAssumeCapacity(.{ .light = lightOf(value), .local = transform.toMat4() });
        }
        return out.toOwnedSlice(self.gpa);
    }

    fn obtain(self: *Self, mode: Mode, id: ContentId, with: asset.Loader) asset.AcquireError!asset.AssetHandle {
        return switch (mode) {
            .acquire => self.assets.acquireWith(self.gpa, id, with),
            .request => self.assets.requestWith(self.gpa, id, with),
        };
    }

    /// The join: a pending model becomes ready once no part it holds is still loading. What
    /// failed is then handled as `acquireModel` handles it — a mesh's parts dropped and said,
    /// a skeleton or clip that did not load, or does not fit, fails the model.
    fn settle(self: *Self, handle: ModelHandle) Error!ModelState {
        const model = self.models.get(handle).?;
        if (model.state != .pending) return model.state;
        var waiting = false;
        for (model.slots) |slot| {
            if (try self.settleMaterial(slot)) waiting = true;
        }
        for (model.meshes) |mesh| if (self.isPending(mesh)) {
            waiting = true;
        };
        if (!model.skeleton.isNone() and self.isPending(model.skeleton)) waiting = true;
        for (model.clips) |clip| if (self.isPending(clip.handle)) {
            waiting = true;
        };
        if (waiting) return .pending;

        // Every part is here or has failed. A failed mesh is released, as one that failed to
        // acquire was never held, and its parts dropped. The list that remains is made
        // before anything is released, so running out of memory here changes nothing.
        var kept: usize = 0;
        for (model.meshes) |mesh| {
            if (self.assets.state(mesh).? == .ready) kept += 1;
        }
        if (kept != model.meshes.len) {
            const remaining = try self.gpa.alloc(asset.AssetHandle, kept);
            var i: usize = 0;
            for (model.meshes) |mesh| {
                if (self.assets.state(mesh).? == .ready) {
                    remaining[i] = mesh;
                    i += 1;
                    continue;
                }
                log.warn("model {f}: mesh {f} did not load ({t}); its parts are dropped", .{ model.id, self.assets.idOf(mesh).?, self.assets.state(mesh).?.failed });
                for (model.parts) |*part| if (part.mesh.eql(mesh)) {
                    part.mesh = .none;
                };
                self.assets.release(mesh);
            }
            self.gpa.free(model.meshes);
            model.meshes = remaining;
        }

        const failed: ?[]const u8 = blk: {
            if (!model.skeleton.isNone() and self.assets.state(model.skeleton).? != .ready) break :blk "has a skeleton that cannot be loaded";
            for (model.clips) |clip| if (self.assets.state(clip.handle).? != .ready) break :blk "has a clip that cannot be loaded";
            self.checkAnimation(model.*) catch break :blk "has incompatible mesh, skeleton or clip joint counts";
            break :blk null;
        };
        if (failed) |why| {
            log.warn("model {f} {s}; it is not drawn", .{ model.id, why });
            model.state = .failed;
        } else model.state = .ready;
        return model.state;
    }

    /// `acquireModel` of a model still pending: every part completed on the calling thread.
    fn completeModel(self: *Self, handle: ModelHandle) Error!void {
        const model = self.models.get(handle).?;
        for (model.slots) |slot| {
            if (self.materials.getConst(slot).?.pending) try self.resolveMaterial(slot, .acquire);
        }
        for (model.meshes) |mesh| try self.completeAsset(mesh);
        if (!model.skeleton.isNone()) try self.completeAsset(model.skeleton);
        for (model.clips) |clip| try self.completeAsset(clip.handle);
        _ = try self.settle(handle);
    }

    /// A failure is the entry's state, which `settle` reads; only memory is an error here.
    fn completeAsset(self: *Self, handle: asset.AssetHandle) Error!void {
        self.assets.complete(self.gpa, handle) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    }

    fn isPending(self: *Self, handle: asset.AssetHandle) bool {
        return self.assets.state(handle).? == .pending;
    }

    /// Whether a material is still waiting for a texture. One whose textures have all
    /// finished is resolved now, from the entries it already holds.
    fn settleMaterial(self: *Self, handle: EntryHandle) Error!bool {
        const entry = self.materials.getConst(handle).?;
        if (!entry.pending) return false;
        for (entry.textures) |texture| if (!texture.isNone() and self.isPending(texture)) return true;
        try self.resolveMaterial(handle, .request);
        return self.materials.getConst(handle).?.pending;
    }

    fn checkAnimation(self: *Self, model: ModelEntry) error{SkeletonMismatch}!void {
        const count: usize = if (model.skeleton.isNone()) 0 else blk: {
            const loaded = self.assets.getIfLoader(model.skeleton, asset.skeletonLoader()) orelse return error.SkeletonMismatch;
            break :blk asset.skeleton.fromPayload(loaded.payload).parents.len;
        };
        if (count == 0 and model.clips.len != 0) return error.SkeletonMismatch;
        for (model.clips) |clip| {
            const loaded = self.assets.getIfLoader(clip.handle, asset.animationLoader()) orelse return error.SkeletonMismatch;
            try asset.animation.fromPayload(loaded.payload).checkJointCount(count);
        }
        for (model.meshes) |handle| {
            const mesh = loader.meshOf(self.assets, handle, self.renderer) orelse continue;
            const joints = self.renderer.meshJointCount(mesh) orelse continue;
            if (joints != 0 and joints != count) return error.SkeletonMismatch;
        }
    }

    fn releaseAnimation(self: *Self, model: *const ModelEntry) void {
        if (!model.skeleton.isNone()) self.assets.release(model.skeleton);
        for (model.clips) |clip| self.assets.release(clip.handle);
    }

    fn dropModel(self: *Self, model: *ModelEntry) void {
        for (model.slots) |entry| self.releaseEntry(entry);
        for (model.meshes) |handle| self.assets.release(handle);
        self.releaseAnimation(model);
        self.freeModel(model);
    }

    fn freeModel(self: *Self, model: *ModelEntry) void {
        self.gpa.free(model.parts);
        self.gpa.free(model.lights);
        self.gpa.free(model.slots);
        self.gpa.free(model.meshes);
        for (model.clips) |clip| self.gpa.free(clip.name);
        self.gpa.free(model.clips);
    }

    fn retainMaterial(self: *Self, id: ContentId, mode: Mode) Error!EntryHandle {
        var existing = self.materials.iterator();
        while (existing.next()) |entry| if (entry.value.id.eql(id)) {
            // Acquired, a material still waiting on a requested texture is completed now.
            if (mode == .acquire and entry.value.pending) try self.resolveMaterial(entry.id, .acquire);
            entry.value.refs += 1;
            return entry.id;
        };
        const handle = try self.renderer.createMaterial(placeholder, material_label);
        errdefer self.renderer.destroyMaterial(handle);
        const entry = try self.materials.add(self.gpa, .{
            .id = id,
            .refs = 1,
            .handle = handle,
            .textures = @splat(.none),
            .built_from = @splat(.none),
        });
        errdefer _ = self.materials.remove(entry);
        try self.resolveMaterial(entry, mode);
        return entry;
    }

    fn releaseEntry(self: *Self, handle: EntryHandle) void {
        const entry = self.materials.get(handle) orelse return;
        entry.refs -= 1;
        if (entry.refs != 0) return;
        // The material first: it binds the texture, and does not keep it alive.
        self.renderer.destroyMaterial(entry.handle);
        for (entry.textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        _ = self.materials.remove(handle);
    }

    fn entryOf(self: *Self, material: MaterialHandle) ?EntryHandle {
        var it = self.materials.iterator();
        while (it.next()) |entry| if (entry.value.handle.eql(material)) return entry.id;
        return null;
    }

    /// Rebuilds a material whose texture payload has moved under it — a reload swapped it,
    /// or the asset was unloaded — before any draw binds the old one.
    fn refresh(self: *Self, handle: EntryHandle) Error!void {
        const entry = self.materials.getConst(handle).?;
        for (entry.textures, entry.built_from) |texture, built_from| {
            if (texture.isNone()) continue;
            const current = loader.textureOf(self.assets, texture, self.renderer) orelse TextureHandle.none;
            if (!current.eql(built_from)) {
                try self.resolveMaterial(handle, .acquire);
                return;
            }
        }
    }

    /// Reads the record and rebuilds the material behind the entry's stable handle. Only
    /// allocation and device failures are errors; anything content got wrong becomes the
    /// placeholder, reported once.
    ///
    /// Requested, a texture still loading leaves the entry `pending`, holding what it asked
    /// for, and this runs again once nothing is: a request of an entry already held only
    /// counts it, so resolving again loads nothing twice.
    fn resolveMaterial(self: *Self, handle: EntryHandle, mode: Mode) Error!void {
        if (self.materials.getConst(handle).?.runtime != null) return self.resolveRuntime(handle);
        const id = self.materials.getConst(handle).?.id;
        var desc: MaterialDesc = .{};
        var textures: [5]asset.AssetHandle = @splat(.none);
        errdefer for (textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        var waiting = false;
        const reason: ?[]const u8 = blk: {
            const record = self.assets.store.lookup(id) orelse break :blk "its record is not in any loaded package";
            if (!record.schema_id.eql(asset.schemas.material.id)) break :blk "its record is not a foundry:material";
            const texture_ids = readMaterial(record.fields, &desc) catch |err| break :blk switch (err) {
                error.UnknownAlphaMode => "its alpha_mode is not opaque, mask or blend",
                error.Unreadable => "its fields cannot be read",
            };
            const reads = self.renderer.materialFields(desc.shading) orelse break :blk "its shading model is not registered";
            const enabled = [5]bool{ reads.base_color_texture, reads.metallic_roughness, reads.normal, reads.occlusion, reads.emissive };
            var handles: [5]TextureHandle = @splat(.none);
            for (texture_ids, enabled, 0..) |texture_id, enabled_slot, i| {
                if (!enabled_slot) continue;
                if (texture_id) |tid| {
                    textures[i] = self.obtain(mode, tid, loader.textureLoader(self.renderer)) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        else => break :blk "one of its textures did not load",
                    };
                    if (self.isPending(textures[i])) {
                        waiting = true;
                        continue;
                    }
                    handles[i] = loader.textureOf(self.assets, textures[i], self.renderer) orelse break :blk "one of its textures did not load";
                }
            }
            // Asked for and not here yet: nothing is built, and nothing is said.
            if (waiting) break :blk null;
            desc.base_color_texture = handles[0];
            desc.metallic_roughness_texture = handles[1];
            desc.normal_texture = handles[2];
            desc.occlusion_texture = handles[3];
            desc.emissive_texture = handles[4];
            const entry = self.materials.get(handle).?;
            self.renderer.updateMaterial(entry.handle, desc, material_label) catch |err| break :blk switch (err) {
                error.UnknownShadingModel => "its shading model is not registered",
                error.InvalidMaterialValue => "a value is not finite or outside its material range",
                error.WrongColorSpace => "a texture has the wrong colour space for its slot",
                error.InvalidTexture => "one of its textures did not load",
                else => |e| return e,
            };
            // Non-default unread values and references are the author's intent, not
            // schema-expanded defaults. Report once for this entry, never per frame/reload.
            const ignored = (!reads.metallic_roughness and (desc.metallic != 0 or desc.roughness != 1 or texture_ids[1] != null)) or
                (!reads.normal and (desc.normal_scale != 1 or texture_ids[2] != null)) or
                (!reads.occlusion and (desc.occlusion_strength != 1 or texture_ids[3] != null)) or
                (!reads.emissive and (!std.mem.eql(f32, &desc.emissive, &.{ 0, 0, 0 }) or desc.emissive_strength != 1 or texture_ids[4] != null)) or
                (!reads.base_color_texture and texture_ids[0] != null) or
                (!reads.casts_shadow and !desc.casts_shadow) or
                (desc.alpha_mode == .blend and desc.casts_shadow and reads.casts_shadow);
            if (ignored and !entry.reported_ignored) {
                log.warn("material {f}: fields unread by its shading model are ignored", .{id});
                entry.reported_ignored = true;
            }
            break :blk null;
        };

        const entry = self.materials.get(handle).?;
        entry.pending = waiting and reason == null;
        if (reason) |why| {
            log.warn("material {f} is drawn as the placeholder: {s}", .{ id, why });
            for (textures) |texture| if (!texture.isNone()) self.assets.release(texture);
            textures = @splat(.none);
            desc = placeholder;
            try self.renderer.updateMaterial(entry.handle, placeholder, material_label);
        }
        // Hold all five new slots before releasing any old slot, including aliases.
        for (entry.textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        entry.textures = textures;
        entry.built_from = .{ desc.base_color_texture, desc.metallic_roughness_texture, desc.normal_texture, desc.occlusion_texture, desc.emissive_texture };
    }

    /// Rebuilds a runtime material behind its stable handle, its content textures acquired
    /// afresh. It was valid when made, so what fails now is content's doing: a texture whose
    /// record went, or a `runtime` texture destroyed since. It is then the placeholder, said
    /// once per rebuild, as a record's material is.
    fn resolveRuntime(self: *Self, handle: EntryHandle) Error!void {
        const material = self.materials.getConst(handle).?.runtime.?;
        // Nothing a reload changes is named: rebuilding would only drop a `runtime` texture
        // destroyed since, which the material keeps drawing until it is released (§4.1).
        for (material.refs()) |ref| {
            if (ref == .content) break;
        } else return;
        var textures: [5]asset.AssetHandle = @splat(.none);
        errdefer for (textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        var handles: [5]TextureHandle = @splat(.none);
        const failed: ?Error = blk: {
            handles = self.bindRuntime(material, &textures) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => break :blk err,
            };
            self.renderer.updateMaterial(self.materials.getConst(handle).?.handle, material.desc(handles), material_label) catch |err| switch (err) {
                error.InvalidTexture, error.WrongColorSpace, error.UnknownShadingModel, error.InvalidMaterialValue => break :blk err,
                else => |e| return e,
            };
            break :blk null;
        };
        const entry = self.materials.get(handle).?;
        if (failed) |err| {
            log.warn("a runtime material is drawn as the placeholder: {t}", .{err});
            for (textures) |texture| if (!texture.isNone()) self.assets.release(texture);
            textures = @splat(.none);
            handles = @splat(.none);
            try self.renderer.updateMaterial(entry.handle, placeholder, material_label);
        }
        // Hold the new textures before releasing the old, as `resolveMaterial` does.
        for (entry.textures) |texture| if (!texture.isNone()) self.assets.release(texture);
        entry.textures = textures;
        entry.built_from = handles;
    }
};

/// A record's values as the renderer's light, field for field; the world is the caller's.
pub fn lightOf(value: asset.light.Light) Light {
    return .{
        .kind = switch (value.kind) {
            .directional => .directional,
            .point => .point,
            .spot => .spot,
        },
        .color = value.color,
        .intensity = value.intensity,
        .range = value.range,
        .inner_cone = value.inner_cone,
        .outer_cone = value.outer_cone,
        .casts_shadow = value.casts_shadow,
        .source_radius = value.source_radius,
        .world = .identity,
    };
}

fn refuse(record: asset.Record, why: []const u8) error{InvalidModelRecord} {
    log.warn("model '{s}' {s}", .{ record.name, why });
    return error.InvalidModelRecord;
}

/// Fills `desc` from a material record and returns the texture it names, if any. A field
/// the record lacks keeps `MaterialDesc`'s default, which is the schema's.
fn readMaterial(fields: asset.RecordFields, desc: *MaterialDesc) error{ Unreadable, UnknownAlphaMode }![5]?ContentId {
    if (indexOf(fields, "shading")) |i| desc.shading = (fields.idAt(i) catch return error.Unreadable) orelse desc.shading;
    if (indexOf(fields, "base_color")) |i| if (fields.nestedAt(i) catch return error.Unreadable) |color| {
        for ([_][]const u8{ "r", "g", "b", "a" }, &desc.base_color) |name, *channel| {
            channel.* = floatField(color, name) orelse return error.Unreadable;
        }
    };
    if (indexOf(fields, "alpha_mode")) |i| if (fields.stringAt(i) catch return error.Unreadable) |text| {
        desc.alpha_mode = std.meta.stringToEnum(renderer_mod.AlphaMode, text) orelse return error.UnknownAlphaMode;
    };
    if (indexOf(fields, "alpha_cutoff")) |i| if (fields.floatAt(i) catch return error.Unreadable) |value| {
        desc.alpha_cutoff = @floatCast(value);
    };
    if (indexOf(fields, "double_sided")) |i| desc.double_sided = (fields.boolAt(i) catch return error.Unreadable) orelse desc.double_sided;
    inline for (.{ "metallic", "roughness", "normal_scale", "occlusion_strength", "emissive_strength" }) |name| {
        if (indexOf(fields, name)) |i| if (fields.floatAt(i) catch return error.Unreadable) |value| {
            @field(desc, name) = @floatCast(value);
        };
    }
    if (indexOf(fields, "emissive")) |i| if (fields.nestedAt(i) catch return error.Unreadable) |color| {
        for ([_][]const u8{ "r", "g", "b" }, &desc.emissive) |name, *channel| channel.* = floatField(color, name) orelse return error.Unreadable;
    };
    if (indexOf(fields, "casts_shadow")) |i| desc.casts_shadow = (fields.boolAt(i) catch return error.Unreadable) orelse desc.casts_shadow;
    var ids: [5]?ContentId = @splat(null);
    for ([_][]const u8{ "base_color_texture", "metallic_roughness_texture", "normal_texture", "occlusion_texture", "emissive_texture" }, &ids) |name, *id| {
        if (indexOf(fields, name)) |i| id.* = fields.idAt(i) catch return error.Unreadable;
    }
    return ids;
}

fn indexOf(fields: asset.RecordFields, name: []const u8) ?u32 {
    for (fields.fields, 0..) |field, i| if (std.mem.eql(u8, field.name, name)) return @intCast(i);
    return null;
}

fn listField(fields: asset.RecordFields, name: []const u8) ?asset.RecordList {
    return (fields.listAt(indexOf(fields, name) orelse return null) catch null) orelse null;
}

fn nestedField(fields: asset.RecordFields, name: []const u8) ?asset.RecordFields {
    return (fields.nestedAt(indexOf(fields, name) orelse return null) catch null) orelse null;
}

fn idField(fields: asset.RecordFields, name: []const u8) ?ContentId {
    return (fields.idAt(indexOf(fields, name) orelse return null) catch null) orelse null;
}

fn uintField(fields: asset.RecordFields, name: []const u8) ?u32 {
    const value = (fields.intAt(indexOf(fields, name) orelse return null) catch null) orelse return null;
    return std.math.cast(u32, value);
}

/// Narrowed to `f32`. A value too large becomes infinite here and is refused by whoever
/// checks finiteness — the transform, or the renderer's material validation.
fn floatField(fields: asset.RecordFields, name: []const u8) ?f32 {
    const value = (fields.floatAt(indexOf(fields, name) orelse return null) catch null) orelse return null;
    return @floatCast(value);
}

fn vec3Field(fields: asset.RecordFields, name: []const u8) ?Vec3 {
    const v = nestedField(fields, name) orelse return null;
    return .init(floatField(v, "x") orelse return null, floatField(v, "y") orelse return null, floatField(v, "z") orelse return null);
}
