//! Navigation meshes and crowds mods own (`docs/design/public-api-v10.md` §7, ADR-0070, ADR-0106).
//!
//! **A mesh is seen when its build was told to be,** by `work.zig`'s rule: one built for a tick is
//! pending until that tick and is ready on it, whatever thread finished when; one built for
//! presentation is ready when it is done, and a system may not look. A crowd is simulation, so it
//! takes only the first kind.
//!
//! **A crowd borrows its mesh,** so a mesh a crowd walks on is not destroyed under it.
//!
//! A build runs Foundry's code on copied bytes and none of the mod's, so a mod that goes away needs
//! no waiting for. It is waited for all the same when its memory is freed.

const std = @import("std");
const app = @import("app");
const core = @import("core");
const nav = @import("nav");

const types = @import("types.zig");
const work_mod = @import("work.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Mod = types.Mod;
const Result = types.Result;

/// Alive at once, every consumer's together. Each one's own limits are far below them.
pub const max_meshes: u32 = 64;
pub const max_crowds: u32 = 64;

/// What `path` works in: a search visits at most this many polygons.
pub const max_path_nodes = nav.search.default_query_nodes;

pub const MeshSlot = struct {
    generation: u32 = 0,
    active: bool = false,
    /// Destroyed before its build was over. Its handle is dead; the slot still counts, for a
    /// build with a tick until that tick.
    abandoned: bool = false,
    owner: Mod = .none,
    /// The tick that first sees it, or zero for presentation.
    due: u64 = 0,
    state: work_mod.State = .pending,
    result: Result = .ok,
    build: ?nav.Build = null,
    /// Set once `state` is `succeeded`.
    mesh: nav.Mesh = undefined,
    /// Which area each of the mesh's indices is, from index 1.
    area_ids: [nav.max_areas - 1]ContentId = @splat(.none),
    area_count: u8 = 0,
    sources: u32 = 0,
    omitted: u32 = 0,

    pub fn areaOf(slot: *const MeshSlot, polygon: u32) ContentId {
        const index = slot.mesh.polygons[polygon].area;
        return if (index == 0) .none else slot.area_ids[index - 1];
    }

    /// Takes the finished build's answer.
    fn settle(slot: *MeshSlot) void {
        const answer = slot.build.?.take().?;
        slot.build.?.deinit();
        slot.build = null;
        if (answer) |mesh| {
            slot.mesh = mesh;
            slot.state = .succeeded;
        } else |err| {
            slot.result = buildFailure(err);
            slot.state = .failed;
        }
    }

    fn close(slot: *MeshSlot, gpa: Allocator) void {
        if (slot.build) |*build| build.deinit();
        if (slot.state == .succeeded) slot.mesh.deinit(gpa);
        slot.* = .{ .generation = slot.generation };
    }
};

fn buildFailure(err: nav.BuildError) Result {
    return switch (err) {
        error.OutOfMemory => .out_of_memory,
        error.TooLarge => .limit,
        else => .invalid_argument,
    };
}

/// What one agent was told areas cost it. Kept by content ID, because a mesh numbers its areas
/// itself and a crowd may be given another.
pub const Costs = struct {
    ids: [nav.max_areas]ContentId = undefined,
    scales: [nav.max_areas]f32 = undefined,
    count: u8 = 0,
    excluded_links: u8 = 0,

    /// False for one area too many.
    pub fn set(self: *Costs, area: ContentId, scale: f32) bool {
        for (self.ids[0..self.count], self.scales[0..self.count]) |id, *known| {
            if (!id.eql(area)) continue;
            known.* = scale;
            return true;
        }
        if (self.count == nav.max_areas) return false;
        self.ids[self.count] = area;
        self.scales[self.count] = scale;
        self.count += 1;
        return true;
    }

    /// Against one mesh's numbering. An area that mesh does not have costs nothing there.
    pub fn filter(self: *const Costs, slot: *const MeshSlot) nav.Filter {
        var out: nav.Filter = .{ .excluded_links = self.excluded_links };
        for (self.ids[0..self.count], self.scales[0..self.count]) |id, scale| {
            if (id.isNone()) out.area_scale[0] = scale;
            for (slot.area_ids[0..slot.area_count], out.area_scale[1..][0..slot.area_count]) |area, *at| {
                if (area.eql(id)) at.* = scale;
            }
        }
        return out;
    }
};

pub const CrowdSlot = struct {
    generation: u32 = 0,
    active: bool = false,
    owner: Mod = .none,
    /// An index into `Navigation.meshes`, whose slot this keeps alive.
    mesh: u32 = 0,
    crowd: nav.Crowd = undefined,
    /// One for each agent slot of the crowd.
    costs: []Costs = &.{},

    fn close(slot: *CrowdSlot, gpa: Allocator) void {
        slot.crowd.deinit();
        gpa.free(slot.costs);
        slot.* = .{ .generation = slot.generation };
    }
};

/// What a path is found in, made at the first one asked for.
pub const Scratch = struct {
    query: nav.Query,
    steps: []nav.Step,
    corners: []nav.Corner,

    fn init(gpa: Allocator) error{OutOfMemory}!Scratch {
        var query = nav.Query.init(gpa, max_path_nodes) catch return error.OutOfMemory;
        errdefer query.deinit();
        const steps = try gpa.alloc(nav.Step, max_path_nodes);
        errdefer gpa.free(steps);
        return .{ .query = query, .steps = steps, .corners = try gpa.alloc(nav.Corner, 2 * max_path_nodes) };
    }

    fn deinit(self: *Scratch, gpa: Allocator) void {
        self.query.deinit();
        gpa.free(self.steps);
        gpa.free(self.corners);
    }
};

pub const Navigation = struct {
    meshes: [max_meshes]MeshSlot = @splat(.{}),
    crowds: [max_crowds]CrowdSlot = @splat(.{}),
    scratch: ?Scratch = null,

    pub const Use = struct { meshes: u64 = 0, crowds: u64 = 0, agents: u64 = 0 };

    /// `now` is the host's tick: a build abandoned before its tick stops counting on it, whether
    /// or not a thread has finished with it.
    pub fn used(self: *const Navigation, who: Mod, now: u64) Use {
        var use: Use = .{};
        for (&self.meshes) |*slot| {
            if (!slot.active or !slot.owner.eql(who)) continue;
            if (slot.abandoned and slot.due != 0 and slot.due <= now) continue;
            use.meshes += 1;
        }
        for (&self.crowds) |*slot| {
            if (!slot.active or !slot.owner.eql(who)) continue;
            use.crowds += 1;
            use.agents += slot.crowd.agents.len;
        }
        return use;
    }

    pub fn meshSlot(self: *Navigation, bits: u64) ?*MeshSlot {
        const handle: core.Handle(MeshSlot) = .fromBits(bits);
        if (handle.index >= max_meshes) return null;
        const slot = &self.meshes[handle.index];
        return if (slot.active and !slot.abandoned and slot.generation == handle.generation) slot else null;
    }

    pub fn crowdSlot(self: *Navigation, bits: u64) ?*CrowdSlot {
        const handle: core.Handle(CrowdSlot) = .fromBits(bits);
        if (handle.index >= max_crowds) return null;
        const slot = &self.crowds[handle.index];
        return if (slot.active and slot.generation == handle.generation) slot else null;
    }

    pub const StartError = error{ Limit, OutOfMemory };

    /// Copies what the recipe borrows, and offers the build to `tasks`. A full queue is not an
    /// error, as it is not for a job.
    pub fn startMesh(self: *Navigation, gpa: Allocator, tasks: core.Tasks, owner: Mod, due: u64, recipe: *const app.NavRecipe) StartError!u64 {
        for (&self.meshes, 0..) |*slot, i| {
            if (slot.active) continue;
            const areas = recipe.areas();
            var build: nav.Build = try .prepare(gpa, recipe.config, recipe.sources.items, recipe.features());
            build.begin(tasks) catch {};
            slot.* = .{
                .generation = nextGeneration(slot.generation),
                .active = true,
                .owner = owner,
                .due = due,
                .build = build,
                .area_count = @intCast(areas.len),
                .sources = @intCast(recipe.sources.items.len),
                .omitted = recipe.omitted,
            };
            @memcpy(slot.area_ids[0..areas.len], areas);
            return (core.Handle(MeshSlot){ .index = @intCast(i), .generation = slot.generation }).bits();
        }
        return error.Limit;
    }

    /// Brings a presentation build up to date. A tick's own is `advance`'s alone to change.
    pub fn refresh(h: anytype, slot: *MeshSlot) void {
        const build = &(slot.build orelse return);
        if (h.tasks) |tasks| build.begin(tasks) catch {};
        if (slot.due == 0 and build.ready()) slot.settle();
    }

    /// Begins the tick `h.work` has just counted: what is due is finished and becomes visible, in
    /// slot order.
    pub fn advance(self: *Navigation, h: anytype) void {
        const now = h.work.ticks;
        for (&self.meshes) |*slot| {
            if (!slot.active) continue;
            const build = &(slot.build orelse continue);
            const due_now = slot.due != 0 and slot.due <= now;
            if (slot.abandoned) {
                if (slot.due != 0 and !due_now) continue;
                if (build.state.begun and !build.ready()) continue;
                slot.close(h.tasks_allocator.?);
            } else if (due_now) {
                if (!build.ready()) {
                    h.countWait(slot.owner, "navigation mesh");
                    build.finish(h.tasks.?);
                }
                slot.settle();
            } else refresh(h, slot);
        }
    }

    pub fn walkedOn(self: *const Navigation, slot: *const MeshSlot) bool {
        const index = slot - &self.meshes[0];
        for (&self.crowds) |*crowd| if (crowd.active and crowd.mesh == index) return true;
        return false;
    }

    /// The caller has checked that no crowd walks on it.
    pub fn destroyMesh(gpa: Allocator, slot: *MeshSlot) void {
        if (slot.build) |*build| {
            slot.abandoned = true;
            if (slot.due != 0 or (build.state.begun and !build.ready())) return;
        }
        slot.close(gpa);
    }

    pub fn createCrowd(self: *Navigation, gpa: Allocator, owner: Mod, mesh: *MeshSlot, options: nav.crowd.Options) (StartError || error{Invalid})!u64 {
        for (&self.crowds, 0..) |*slot, i| {
            if (slot.active) continue;
            var crowd = nav.Crowd.init(gpa, options) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InvalidOptions, error.InvalidNodes => error.Invalid,
            };
            errdefer crowd.deinit();
            const costs = try gpa.alloc(Costs, options.max_agents);
            crowd.setMesh(&mesh.mesh);
            slot.* = .{
                .generation = nextGeneration(slot.generation),
                .active = true,
                .owner = owner,
                .mesh = @intCast(mesh - &self.meshes[0]),
                .crowd = crowd,
                .costs = costs,
            };
            return (core.Handle(CrowdSlot){ .index = @intCast(i), .generation = slot.generation }).bits();
        }
        return error.Limit;
    }

    /// Puts a crowd on another mesh, its agents' costs read against that one's areas.
    pub fn setMesh(self: *Navigation, slot: *CrowdSlot, mesh: *MeshSlot) void {
        slot.mesh = @intCast(mesh - &self.meshes[0]);
        for (slot.crowd.agents, slot.costs) |*agent, *costs| {
            if (agent.used) agent.params.filter = costs.filter(mesh);
        }
        slot.crowd.setMesh(&mesh.mesh);
    }

    pub fn destroyCrowd(gpa: Allocator, slot: *CrowdSlot) void {
        slot.close(gpa);
    }

    pub fn scratchFor(self: *Navigation, gpa: Allocator) error{OutOfMemory}!*Scratch {
        if (self.scratch == null) self.scratch = try .init(gpa);
        return &self.scratch.?;
    }

    /// Frees everything an owner has, or with null everything there is.
    pub fn releaseOwner(self: *Navigation, h: anytype, owner: ?Mod) void {
        const gpa = h.tasks_allocator orelse return;
        for (&self.crowds) |*slot| {
            if (!slot.active) continue;
            if (owner) |who| if (!slot.owner.eql(who)) continue;
            slot.close(gpa);
        }
        for (&self.meshes) |*slot| {
            if (!slot.active) continue;
            if (owner) |who| if (!slot.owner.eql(who)) continue;
            if (slot.build) |*build| if (build.state.begun) build.finish(h.tasks.?);
            slot.close(gpa);
        }
        if (owner != null) return;
        if (self.scratch) |*scratch| scratch.deinit(gpa);
        self.scratch = null;
    }
};

fn nextGeneration(generation: u32) u32 {
    return if (generation +% 1 == 0) 1 else generation + 1;
}
