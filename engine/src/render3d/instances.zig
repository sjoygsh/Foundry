//! Retained instances and lights (`docs/design/public3d.md` §4, ADR-0059).
//!
//! `render3d` draws immediately: whoever records a frame submits it. Code that never runs
//! inside a frame — a mod's systems and loader callbacks — needs somewhere to leave what it
//! wants drawn. This is that place: a bounded set of models by content ID, or of meshes a
//! `Geometry` retains (`public-api-v10.md` §5), each with a world matrix, slot overrides and a
//! visibility flag, and of lights, which the host submits once in its own frame.
//!
//! **Every value is checked once, at the call that sets it.** `submit` only replays what was
//! accepted. What content can still change underneath — a model reloaded into one this path
//! cannot draw — is counted in `Stats.instances_refused` and the frame goes on, as a light
//! the frame has no room for is counted in `Stats.instance_lights_dropped`, and one whose shadow
//! it has no room for in `instance_shadows_dropped`.
//!
//! **Each entry carries an `owner` this file never reads.** The public boundary tags what a
//! mod creates and refuses another caller's changes (ADR-0059); here it is only stored, as
//! `physics3d` stores a body's `user`.
//!
//! **A skinned model is drawn in the pose it was last given** (`public-api-v10.md` §8), and not at
//! all before the first. Whose pose that is, this file never learns.
//!
//! **Order is ascending slot index** (`core.HandlePool`'s documented iteration), lights then
//! instances. A slot freed and reused returns to its old place, deterministically.

const std = @import("std");
const core = @import("core");

const content_mod = @import("content.zig");
const geometry_mod = @import("geometry.zig");
const lighting = @import("lighting.zig");
const renderer_mod = @import("renderer.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Mat4 = core.math.Mat4;
const Content = content_mod.Content;
const Light = lighting.Light;
const MaterialHandle = renderer_mod.MaterialHandle;
const ModelHandle = content_mod.ModelHandle;
const Renderer = renderer_mod.Renderer;
const SlotOverride = content_mod.SlotOverride;
const log = core.log.scoped(.render3d);

pub const Instance = opaque {};
pub const InstanceHandle = core.Handle(Instance);
pub const InstanceLight = opaque {};
pub const LightHandle = core.Handle(InstanceLight);

/// Overrides one instance may hold, one per slot.
pub const max_overrides = 8;

pub const Limits = struct {
    max_instances: u32 = 1024,
    /// At most `lighting.max_lights`, the frame's whole capacity; the default leaves the
    /// host half of it.
    max_lights: u32 = 8,

    pub const default: Limits = .{};
};

pub const Error = error{
    InvalidConfig,
    /// A stale or never-issued handle.
    InvalidHandle,
    InvalidLight,
    InvalidTransform,
    InvalidOverride,
    TooManyInstances,
    TooManyLights,
    TooManyOverrides,
    /// A mesh instance with no material, or more than `max_overrides`.
    InvalidMaterialCount,
    /// A model with a skeleton given to `create`, whose caller has no pose to give it.
    Unsupported,
} || content_mod.Error;

/// A material as a caller names it: a compiled one, or one a `Geometry` retains.
pub const MaterialSource = union(enum) {
    content: ContentId,
    runtime: geometry_mod.MaterialHandle,
};

/// The same, held for as long as it is here.
const Held = union(enum) {
    content: MaterialHandle,
    runtime: geometry_mod.MaterialHandle,
};

const Override = struct { slot: u32, material: Held };

const MeshSource = struct {
    mesh: geometry_mod.MeshHandle,
    materials: [max_overrides]Held = undefined,
    count: u8 = 0,
    /// Its material needs a stream the mesh has not got, said once.
    reported: bool = false,
};
const Source = union(enum) { model: ModelHandle, mesh: MeshSource };

const InstanceEntry = struct {
    owner: u64,
    source: Source,
    world: Mat4,
    visible: bool = true,
    overrides: [max_overrides]Override = undefined,
    override_count: u8 = 0,
    /// Made to take poses, so one with none yet is waiting and not refused.
    posed: bool = false,
    /// The last pose given, and where: `world` is then unused. Ours; empty is none.
    palette: []Mat4 = &.{},
    pose_world: Mat4 = .identity,

    fn overrideSlice(self: *const InstanceEntry) []const Override {
        return self.overrides[0..self.override_count];
    }
};

const LightEntry = struct { owner: u64, light: Light };

pub const Instances = struct {
    gpa: Allocator,
    limits: Limits,
    /// Where mesh instances and runtime materials come from. Set before any is made; without it
    /// they are refused as `Unsupported`.
    geometry: ?*geometry_mod.Geometry = null,
    instances: core.HandlePool(Instance, InstanceEntry) = .empty,
    lights: core.HandlePool(InstanceLight, LightEntry) = .empty,

    const Self = @This();

    pub fn init(gpa: Allocator, limits: Limits) error{InvalidConfig}!Self {
        if (limits.max_lights > lighting.max_lights) return error.InvalidConfig;
        return .{ .gpa = gpa, .limits = limits };
    }

    /// Releases every acquisition through the `Content` that made them.
    pub fn deinit(self: *Self, content: *Content) void {
        var it = self.instances.iterator();
        while (it.next()) |entry| self.releaseEntry(content, entry.value);
        self.instances.deinit(self.gpa);
        self.lights.deinit(self.gpa);
        self.* = undefined;
    }

    // -- instances ---------------------------------------------------------------------

    /// Removes one owner's retained objects after a refused native initialization.
    /// The tag remains opaque to render3d.
    pub fn releaseOwner(self: *Self, content: ?*Content, owner: u64) void {
        if (content) |lent| {
            var entries = self.instances.iterator();
            while (entries.next()) |entry| {
                if (entry.value.owner == owner) self.destroy(lent, entry.id) catch unreachable;
            }
        }
        var lights = self.lights.iterator();
        while (lights.next()) |entry| {
            if (entry.value.owner == owner) self.destroyLight(entry.id) catch unreachable;
        }
    }

    /// Acquires `model` and draws it at `world` until destroyed. The bound is checked
    /// before anything is acquired, and a refusal holds nothing.
    pub fn create(self: *Self, content: *Content, owner: u64, model: ContentId, world: Mat4) Error!InstanceHandle {
        if (self.instances.count() >= self.limits.max_instances) return error.TooManyInstances;
        if (!affine(world)) return error.InvalidTransform;
        const handle = try content.acquireModel(model);
        errdefer content.releaseModel(handle);
        if (content.isSkinned(handle)) return error.Unsupported;
        return self.instances.add(self.gpa, .{ .owner = owner, .source = .{ .model = handle }, .world = world });
    }

    /// `create`, for a model that may be skinned: `setPose` says what it is drawn in.
    pub fn createPosed(self: *Self, content: *Content, owner: u64, model: ContentId, world: Mat4) Error!InstanceHandle {
        if (self.instances.count() >= self.limits.max_instances) return error.TooManyInstances;
        if (!affine(world)) return error.InvalidTransform;
        const handle = try content.acquireModel(model);
        errdefer content.releaseModel(handle);
        return self.instances.add(self.gpa, .{ .owner = owner, .source = .{ .model = handle }, .world = world, .posed = true });
    }

    /// Whether an instance takes poses: `createPosed`'s, of a model skinned now.
    pub fn takesPose(self: *const Self, content: *const Content, instance: InstanceHandle) bool {
        const entry = self.instances.getConst(instance) orelse return false;
        return entry.posed and content.isSkinned(entry.source.model);
    }

    /// Draws the instance at `world` in `palette`, copied, from now until the next or `clearPose`.
    /// One of another length than the model's skeleton is refused at `submit`, which is where a
    /// reload can make it so.
    pub fn setPose(self: *Self, instance: InstanceHandle, world: Mat4, palette: []const Mat4) Error!void {
        const entry = self.instances.get(instance) orelse return error.InvalidHandle;
        if (!entry.posed) return error.Unsupported;
        if (!affine(world)) return error.InvalidTransform;
        if (entry.palette.len != palette.len) {
            const fresh = try self.gpa.alloc(Mat4, palette.len);
            self.gpa.free(entry.palette);
            entry.palette = fresh;
        }
        @memcpy(entry.palette, palette);
        entry.pose_world = world;
    }

    pub fn clearPose(self: *Self, instance: InstanceHandle) void {
        const entry = self.instances.get(instance) orelse return;
        self.gpa.free(entry.palette);
        entry.palette = &.{};
    }

    /// Where an instance was put, whatever pose it is drawn in. Null for a stale handle.
    pub fn worldOf(self: *const Self, instance: InstanceHandle) ?Mat4 {
        return (self.instances.getConst(instance) orelse return null).world;
    }

    /// The joints an instance's model has now. Null for one that is not skinned, or not loaded.
    pub fn jointCount(self: *const Self, content: *Content, instance: InstanceHandle) ?usize {
        const entry = self.instances.getConst(instance) orelse return null;
        return switch (entry.source) {
            .model => |model| (content.skeletonOf(model) orelse return null).parents.len,
            .mesh => null,
        };
    }

    /// Draws every submesh of a retained mesh at `world` until destroyed, submesh `i` with
    /// material `i`, and any past the last with the last. It draws once the mesh and all its
    /// materials have arrived. A refusal holds nothing.
    pub fn createMesh(self: *Self, content: *Content, owner: u64, mesh: geometry_mod.MeshHandle, materials: []const MaterialSource, world: Mat4) Error!InstanceHandle {
        const geometry = self.geometry orelse return error.Unsupported;
        if (self.instances.count() >= self.limits.max_instances) return error.TooManyInstances;
        if (!affine(world)) return error.InvalidTransform;
        if (materials.len == 0 or materials.len > max_overrides) return error.InvalidMaterialCount;
        try geometry.useMesh(mesh);
        var source: MeshSource = .{ .mesh = mesh };
        errdefer self.releaseMesh(content, &source);
        for (materials) |material| {
            source.materials[source.count] = try self.hold(content, material);
            source.count += 1;
        }
        return self.instances.add(self.gpa, .{ .owner = owner, .source = .{ .mesh = source }, .world = world });
    }

    fn hold(self: *Self, content: *Content, source: MaterialSource) Error!Held {
        switch (source) {
            .content => |id| return .{ .content = try content.acquireMaterial(id) },
            .runtime => |handle| {
                try (self.geometry orelse return error.Unsupported).useMaterial(handle);
                return .{ .runtime = handle };
            },
        }
    }

    fn letGo(self: *Self, content: *Content, held: Held) void {
        switch (held) {
            .content => |handle| content.releaseMaterial(handle),
            .runtime => |handle| self.geometry.?.dropMaterialUse(handle),
        }
    }

    fn releaseMesh(self: *Self, content: *Content, source: *const MeshSource) void {
        for (source.materials[0..source.count]) |held| self.letGo(content, held);
        self.geometry.?.dropMeshUse(source.mesh);
    }

    fn releaseEntry(self: *Self, content: *Content, entry: *const InstanceEntry) void {
        self.gpa.free(entry.palette);
        for (entry.overrideSlice()) |override| self.letGo(content, override.material);
        switch (entry.source) {
            .model => |model| content.releaseModel(model),
            .mesh => |*source| self.releaseMesh(content, source),
        }
    }

    pub fn destroy(self: *Self, content: *Content, instance: InstanceHandle) error{InvalidHandle}!void {
        const entry = self.instances.getConst(instance) orelse return error.InvalidHandle;
        self.releaseEntry(content, entry);
        _ = self.instances.remove(instance);
    }

    pub fn setWorld(self: *Self, instance: InstanceHandle, world: Mat4) error{ InvalidHandle, InvalidTransform }!void {
        const entry = self.instances.get(instance) orelse return error.InvalidHandle;
        if (!affine(world)) return error.InvalidTransform;
        entry.world = world;
    }

    /// Replaces one slot's material on this instance, or clears the override with `null`. A mesh
    /// instance's slots are the materials it was made with.
    /// The new material is acquired before the old is released, so a refusal changes nothing.
    pub fn setMaterial(self: *Self, content: *Content, instance: InstanceHandle, slot: u32, material: ?MaterialSource) Error!void {
        const slots = switch ((self.instances.getConst(instance) orelse return error.InvalidHandle).source) {
            .model => |model| content.slotCount(model) orelse return error.InvalidModel,
            .mesh => |source| source.count,
        };
        if (slot >= slots) return error.InvalidOverride;
        const existing = for (self.instances.getConst(instance).?.overrideSlice(), 0..) |override, i| {
            if (override.slot == slot) break i;
        } else null;
        const wanted = material orelse {
            const i = existing orelse return;
            const entry = self.instances.get(instance).?;
            self.letGo(content, entry.overrides[i].material);
            // Order among overrides does not matter: each names its own slot.
            entry.overrides[i] = entry.overrides[entry.override_count - 1];
            entry.override_count -= 1;
            return;
        };
        if (existing == null and self.instances.getConst(instance).?.override_count == max_overrides) return error.TooManyOverrides;
        const held = try self.hold(content, wanted);
        const entry = self.instances.get(instance).?;
        if (existing) |i| {
            self.letGo(content, entry.overrides[i].material);
            entry.overrides[i] = .{ .slot = slot, .material = held };
        } else {
            entry.overrides[entry.override_count] = .{ .slot = slot, .material = held };
            entry.override_count += 1;
        }
    }

    pub fn setVisible(self: *Self, instance: InstanceHandle, visible: bool) error{InvalidHandle}!void {
        const entry = self.instances.get(instance) orelse return error.InvalidHandle;
        entry.visible = visible;
    }

    /// The tag `create` was given, or null for a stale handle.
    pub fn instanceOwner(self: *const Self, instance: InstanceHandle) ?u64 {
        return (self.instances.getConst(instance) orelse return null).owner;
    }

    pub const Owned = struct { instances: u32 = 0, lights: u32 = 0, casting_lights: u32 = 0 };

    /// What one owner tag holds now, counted rather than kept, so nothing can leave it wrong.
    pub fn countOwned(self: *const Self, owner: u64) Owned {
        var out: Owned = .{};
        var instances = @constCast(&self.instances).iterator();
        while (instances.next()) |entry| out.instances += @intFromBool(entry.value.owner == owner);
        var lights = @constCast(&self.lights).iterator();
        while (lights.next()) |entry| {
            if (entry.value.owner != owner) continue;
            out.lights += 1;
            out.casting_lights += @intFromBool(entry.value.light.casts_shadow);
        }
        return out;
    }

    // -- lights ------------------------------------------------------------------------

    pub fn createLight(self: *Self, owner_tag: u64, light: Light) Error!LightHandle {
        if (self.lights.count() >= self.limits.max_lights) return error.TooManyLights;
        try checkLight(light);
        return self.lights.add(self.gpa, .{ .owner = owner_tag, .light = light });
    }

    pub fn setLight(self: *Self, handle: LightHandle, light: Light) error{ InvalidHandle, InvalidLight }!void {
        const entry = self.lights.get(handle) orelse return error.InvalidHandle;
        try checkLight(light);
        entry.light = light;
    }

    pub fn destroyLight(self: *Self, handle: LightHandle) error{InvalidHandle}!void {
        if (!self.lights.remove(handle)) return error.InvalidHandle;
    }

    /// A retained light's value, or null for a stale handle.
    pub fn lightValue(self: *const Self, handle: LightHandle) ?Light {
        return (self.lights.getConst(handle) orelse return null).light;
    }

    /// How many lights an instance's model places: none for a mesh instance. Null for a stale
    /// handle.
    pub fn placedLightCount(self: *const Self, content: *const Content, instance: InstanceHandle) ?u32 {
        return switch ((self.instances.getConst(instance) orelse return null).source) {
            .model => |model| content.lightCount(model) orelse 0,
            .mesh => 0,
        };
    }

    /// The lights an instance's model places, where the instance is now (`Content.modelLights`).
    pub fn placedLights(self: *const Self, content: *Content, instance: InstanceHandle, out: []Light) Error![]Light {
        const entry = self.instances.getConst(instance) orelse return error.InvalidHandle;
        return switch (entry.source) {
            .model => |model| content.modelLights(model, entry.world, out),
            .mesh => out[0..0],
        };
    }

    pub fn lightOwner(self: *const Self, handle: LightHandle) ?u64 {
        return (self.lights.getConst(handle) orelse return null).owner;
    }

    // -- the frame ---------------------------------------------------------------------

    /// Adds every light, then draws every visible instance, each in ascending slot order.
    /// Call it once while `renderer` is recording, after the host's own lights, so a full
    /// frame drops these and never the host's. Only what a frame itself fails at — not
    /// recording, allocation, the device — is an error.
    pub fn submit(self: *Self, content: *Content, renderer: *Renderer) Error!void {
        var lights = self.lights.iterator();
        while (lights.next()) |entry| {
            var light = entry.value.light;
            // A frame has one casting directional light, and the host's came first: another
            // still lights, without its shadow.
            if (light.casts_shadow and light.kind == .directional and renderer.has_shadow_caster) {
                light.casts_shadow = false;
                renderer.stats.instance_shadows_dropped += 1;
            }
            renderer.addLight(light) catch |err| switch (err) {
                error.TooManyLights => renderer.stats.instance_lights_dropped += 1,
                else => return err,
            };
        }
        var instances = self.instances.iterator();
        while (instances.next()) |entry| {
            const instance = entry.value;
            if (!instance.visible) continue;
            var overrides: [max_overrides]SlotOverride = undefined;
            // Whole or not at all: an instance waiting for a material does not flash another.
            const arrived = for (instance.overrideSlice(), overrides[0..instance.override_count]) |override, *out| {
                out.* = .{ .slot = override.slot, .material = self.drawn(override.material) orelse break false };
            } else true;
            if (!arrived) {
                renderer.stats.pending_models += 1;
                continue;
            }
            const model = switch (instance.source) {
                .model => |model| model,
                .mesh => |*source| {
                    try self.drawMesh(content, renderer, source, instance.world, overrides[0..instance.override_count]);
                    continue;
                },
            };
            // A reload may have taken the skeleton away, or given one.
            const skinned = instance.posed and content.isSkinned(model);
            if (skinned and instance.palette.len == 0) continue;
            content.drawModel(.{
                .model = model,
                .world = if (skinned) instance.pose_world else instance.world,
                .overrides = overrides[0..instance.override_count],
                .skin = if (skinned) instance.palette else null,
            }) catch |err| switch (err) {
                // What a reload can make of an accepted instance. `drawModel` records
                // nothing when it refuses, and `Content` reports the content once.
                error.InvalidModel,
                error.InvalidOverride,
                error.InvalidMaterial,
                error.InvalidMesh,
                error.MissingSkin,
                error.SkeletonMismatch,
                error.InvalidSkinCount,
                error.InvalidSkinMatrix,
                => renderer.stats.instances_refused += 1,
                else => return err,
            };
        }
    }

    fn drawn(self: *const Self, held: Held) ?MaterialHandle {
        return switch (held) {
            .content => |handle| handle,
            .runtime => |handle| self.geometry.?.drawnMaterial(handle),
        };
    }

    fn drawMesh(self: *Self, content: *Content, renderer: *Renderer, source: *MeshSource, world: Mat4, overrides: []const SlotOverride) Error!void {
        var materials: [max_overrides]MaterialHandle = undefined;
        const mesh = self.geometry.?.drawnMesh(source.mesh);
        const arrived = for (source.materials[0..source.count], materials[0..source.count]) |held, *out| {
            out.* = self.drawn(held) orelse break false;
        } else mesh != null;
        if (!arrived) {
            renderer.stats.pending_models += 1;
            return;
        }
        for (overrides) |override| materials[override.slot] = override.material;
        for (materials[0..source.count]) |material| try content.refreshMaterial(material);
        var refused = false;
        for (0..renderer.submeshCount(mesh.?).?) |i| renderer.drawMesh(.{
            .mesh = mesh.?,
            .submesh = @intCast(i),
            .material = materials[@min(i, source.count - 1)],
            .world = world,
        }) catch |err| switch (err) {
            error.MissingStream => refused = true,
            else => return err,
        };
        if (!refused) return;
        renderer.stats.instances_refused += 1;
        if (!source.reported) log.warn("a mesh instance's material needs a stream its mesh has not got; it is skipped", .{});
        source.reported = true;
    }
};

fn checkLight(light: Light) error{InvalidLight}!void {
    if (!lighting.valid(light) or !affine(light.world)) return error.InvalidLight;
}

/// Finite, with the last row `(0, 0, 0, 1)`: a pose, never a projection.
fn affine(m: Mat4) bool {
    for (m.cols) |column| for (column) |value| {
        if (!std.math.isFinite(value)) return false;
    };
    return m.cols[0][3] == 0 and m.cols[1][3] == 0 and m.cols[2][3] == 0 and m.cols[3][3] == 1;
}

// Lights need no content, so their rules are tested here; instances are tested against
// compiled packages in `engine/tests/instances.zig`.

const testing = std.testing;

fn testLight() Light {
    return .{ .kind = .point, .intensity = 100, .range = 5, .world = Mat4.translation(.init(0, 2, 0)) };
}

test "retained lights refuse what the frame would, and their bound, and keep their owner" {
    var set = try Instances.init(testing.allocator, .{ .max_lights = 2 });
    defer set.lights.deinit(testing.allocator);
    try testing.expectError(error.InvalidConfig, Instances.init(testing.allocator, .{ .max_lights = lighting.max_lights + 1 }));

    var light = testLight();
    light.intensity = std.math.nan(f32);
    try testing.expectError(error.InvalidLight, set.createLight(1, light));
    light = testLight();
    light.world.cols[0][3] = 0.5;
    try testing.expectError(error.InvalidLight, set.createLight(1, light));
    light = testLight();
    light.color[1] = 2;
    try testing.expectError(error.InvalidLight, set.createLight(1, light));
    light = .{ .kind = .directional, .intensity = 1, .casts_shadow = true, .world = .identity };
    // One that casts is a light like any other; who may make one is the public boundary's rule.
    try set.destroyLight(try set.createLight(1, light));
    try testing.expectEqual(@as(u32, 0), set.lights.count());

    const a = try set.createLight(7, testLight());
    const b = try set.createLight(9, testLight());
    try testing.expectError(error.TooManyLights, set.createLight(7, testLight()));
    try testing.expectEqual(@as(?u64, 7), set.lightOwner(a));
    try testing.expectEqual(@as(?u64, 9), set.lightOwner(b));
    try testing.expectEqual(Instances.Owned{ .lights = 1 }, set.countOwned(7));
    try testing.expectEqual(Instances.Owned{}, set.countOwned(8));

    var moved = testLight();
    moved.world = Mat4.translation(.init(1, 2, 3));
    var bad = moved;
    bad.range = -1;
    try testing.expectError(error.InvalidLight, set.setLight(a, bad));
    try testing.expectEqual(@as(f32, 0), set.lights.getConst(a).?.light.world.cols[3][0]);
    try set.setLight(a, moved);
    try testing.expectEqual(@as(f32, 1), set.lights.getConst(a).?.light.world.cols[3][0]);

    try set.destroyLight(a);
    try testing.expectError(error.InvalidHandle, set.destroyLight(a));
    try testing.expectError(error.InvalidHandle, set.setLight(a, moved));
    try testing.expect(set.lightOwner(a) == null);
    // The slot is reused under a new generation: the old handle stays refused.
    const c = try set.createLight(3, testLight());
    try testing.expectEqual(a.index, c.index);
    try testing.expect(set.lightOwner(a) == null);
    try testing.expectEqual(@as(?u64, 3), set.lightOwner(c));
}

test "an affine pose has a finite body and a (0, 0, 0, 1) last row" {
    try testing.expect(affine(.identity));
    try testing.expect(affine(Mat4.translation(.init(1e30, -4, 2))));
    var m = Mat4.identity;
    m.cols[3][3] = 2;
    try testing.expect(!affine(m));
    m = .identity;
    m.cols[2][3] = -1;
    try testing.expect(!affine(m));
    m = .identity;
    m.cols[1][1] = std.math.inf(f32);
    try testing.expect(!affine(m));
}
