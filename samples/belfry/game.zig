//! The belfry's rules (`docs/design/second3d.md` §3): phases, weights and hoist, the lift, the tide, the
//! sextons, the crabs and the endings, over a `scene.World` that is all a save holds.
//!
//! **One tick, in this order:**
//! 1. a navigation mesh the input names is adopted;
//! 2. a menu's action, which is then the whole tick. Outside `playing` nothing else happens;
//! 3. the tide, from the tick alone;
//! 4. the lifts, carrying what lies on them;
//! 5. `use`, if there is something of the game's to use, and else the body gets the press;
//! 6. the keeper's body, which the lifts carry here, and which pushes the block;
//! 7. the block's place is written back, and a carried weight follows its keeper;
//! 8. the sextons and then the crabs decide, the crowd steps, and they move;
//! 9. one ending: the bell, then the water, then a sexton;
//! 10. the tick is counted.
//!
//! **What is not in the world is rebuilt from it** by `rebuild`: bodies, characters, the crowd. A new
//! game, a restart, a save and a load all go through it, so a run that saved and a run that loaded are
//! the same run. Bodies are made in one order there and taken down in the reverse, so a rebuild gives
//! each the handle it had: `physics3d` breaks ties by handle.
//!
//! **The world is not only the game's.** A mod may add entities, or change the game's. So a tick looks
//! its entities up afresh, by component, slot and record, and does without what it does not find.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const nav = @import("nav");
const physics = @import("physics3d");
const scene = @import("scene");
const state = @import("state.zig");
const Meter = @import("timing.zig").Meter;
const records = @import("game_records.zig");
const tide = @import("tide.zig");
const lift_mod = @import("lift.zig");
const weights = @import("weights.zig");
const sextons = @import("sextons.zig");
const crabs = @import("crabs.zig");
pub const Intent = @import("intent.zig").Intent;
pub const Events = @import("events.zig").Events;
const body_mod = @import("body.zig");

const Allocator = std.mem.Allocator;
const Vec3 = core.math.Vec3;
const ContentId = core.ContentId;
const log = core.log.scoped(.belfry);
pub const Phase = state.Phase;
pub const Offer = weights.Offer;

/// What is solid and in the way of an eye: the level, the lifts and the blocks.
pub const level_layer: u32 = 1;
pub const sexton_layer: u32 = 1 << 2;

/// The game's entities now, by slot. The pointers are good until the world changes shape. No tick of the
/// game makes it do so, but a load, a restart and `scene.animation.advance` may.
pub const Things = struct {
    /// Whose entity each is, for a host that hangs a figure on it.
    keeper_entity: scene.Entity = .none,
    sexton_entities: [records.max_sextons]scene.Entity = @splat(.none),
    crab_entities: [records.max_crabs]scene.Entity = @splat(.none),
    keeper: ?*state.Keeper = null,
    rules: ?*state.Rules = null,
    weights: [records.max_weights]?*state.Weight = @splat(null),
    blocks: [records.max_blocks]?*state.Block = @splat(null),
    lifts: [records.max_lifts]?*state.Lift = @splat(null),
    sextons: [records.max_sextons]?*state.Sexton = @splat(null),
    crabs: [records.max_crabs]?*state.Crab = @splat(null),

    /// The slot of the weight the keeper has in hand, if they and it agree that they have.
    pub fn carried(self: *const Things, keeper: *const state.Keeper) ?u32 {
        if (keeper.carrying == 0 or keeper.carrying > self.weights.len) return null;
        const weight = self.weights[keeper.carrying - 1] orelse return null;
        return if (weight.place == @intFromEnum(state.Place.carried)) keeper.carrying - 1 else null;
    }
};

const Resident = struct { handle: asset.AssetHandle = .none, mesh: physics.MeshHandle = .none, body: physics.BodyHandle = .none };

/// Stays where it is once made: a host's mod table points at its worlds.
pub const Game = struct {
    gpa: Allocator,
    world: scene.World,
    types: state.Types,
    collision: physics.World = .{},
    /// Measurement only: no tick reads it.
    meter: ?*Meter = null,
    records: records.Records = .{},
    body: body_mod.Body,
    /// Solid things beside what the rules' `collision` names, for a test's level. Set before
    /// `refresh`, and borrowed for as long as the game is.
    solids: []const physics.Body = &.{},

    level: [records.max_collision]Resident = @splat(.{}),
    solid_bodies: std.ArrayList(physics.BodyHandle) = .empty,
    blocks: [records.max_blocks]physics.BodyHandle = @splat(.none),
    lifts: [records.max_lifts]physics.BodyHandle = @splat(.none),
    walkers: [records.max_sextons]sextons.Walker = @splat(.{}),
    scuttlers: [records.max_crabs]crabs.Scuttler = @splat(.{}),
    crowd: ?nav.Crowd = null,
    /// A run's meshes, shared with its replay, and the generation adopted. The host owns them.
    meshes: ?*const nav.Meshes = null,
    generation: u32 = 0,

    /// How often `rebuild` has run, a save and a load among them. **A host that keeps anything of its own
    /// from one tick to the next watches this:** after each `step`, before its figures are driven, a new
    /// count means `Figure.forget()` for every figure. The saver and the loader then both forget on
    /// the one tick, as they rebuild on it.
    rebuilds: u32 = 0,
    /// How often the world's contents were put there anew: a new game, the title, a load, or content read
    /// again. Entities may be others now, so a host looks them up in `things`, attaches its figures
    /// to them again, and calls `Figure.reset()`. Each also counts in `rebuilds`.
    arrivals: u32 = 0,

    /// This tick's, replaced by the next.
    events: Events = .{},
    /// Whether this tick was asked to put a weight down and found nowhere to.
    no_room: bool = false,

    /// Registers the game's components. A host registers its mods' in `world` next, and then calls
    /// `refresh`, which makes the first entity: a world takes no more types after that.
    pub fn init(gpa: Allocator, schemas: *data.Registry) !Game {
        var world: scene.World = .init(gpa, schemas, .default);
        errdefer world.deinit();
        const types = try state.register(&world);
        // The figures' animators are the host's to add, and are saved with whoever they are on.
        _ = try world.enableAnimation();
        return .{ .gpa = gpa, .world = world, .types = types, .body = .init(gpa) };
    }

    pub fn deinit(self: *Game, assets: ?*asset.Registry) void {
        self.teardown();
        self.body.deinit(&self.collision);
        self.clearLevel(assets);
        self.solid_bodies.deinit(self.gpa);
        self.collision.deinit(self.gpa);
        self.world.deinit();
        self.* = undefined;
    }

    /// Reads the records and the level, at the start and wherever content changes, between ticks. The
    /// first call makes the world, on its title. A later one keeps what the world says, for the
    /// records that are still there.
    pub fn refresh(self: *Game, store: *const data.Store, assets: ?*asset.Registry, dt: f32) !void {
        self.teardown();
        self.clearLevel(assets);
        self.records = .read(store);
        const rules = &(self.records.rules orelse return);
        if (assets) |a| for (rules.collision.slice(), 0..) |id, i| {
            self.level[i] = self.loadCollision(store, a, id) catch |err| blk: {
                log.warn("collision {f} omitted ({t})", .{ id, err });
                break :blk .{};
            };
        };
        for (self.solids) |solid| {
            try self.solid_bodies.ensureUnusedCapacity(self.gpa, 1);
            self.solid_bodies.appendAssumeCapacity(try self.collision.addBody(self.gpa, solid));
        }
        self.body.refresh(store, &self.collision, dt);
        const found = self.things();
        try self.populate(if (found.keeper == null or found.rules == null) .fresh else .keep);
        self.arrivals +%= 1;
        try self.rebuild();
    }

    fn clearLevel(self: *Game, assets: ?*asset.Registry) void {
        while (self.solid_bodies.pop()) |handle| _ = self.collision.removeBody(self.gpa, handle);
        var i = self.level.len;
        while (i > 0) {
            i -= 1;
            const r = &self.level[i];
            if (!r.body.isNone()) _ = self.collision.removeBody(self.gpa, r.body);
            // Its only body went above.
            if (!r.mesh.isNone()) _ = self.collision.removeMesh(self.gpa, r.mesh) catch unreachable;
            if (!r.handle.isNone()) if (assets) |a| a.release(r.handle);
            r.* = .{};
        }
    }

    fn loadCollision(self: *Game, store: *const data.Store, assets: *asset.Registry, id: ContentId) !Resident {
        const record = store.lookup(id) orelse return error.MissingRecord;
        if (!record.schema.id.eql(asset.schemas.collision_mesh.id)) return error.WrongKind;
        const handle = try assets.acquire(self.gpa, id);
        errdefer assets.release(handle);
        const product = assets.getIfLoader(handle, asset.collisionMeshLoader()) orelse return error.WrongLoader;
        const mesh = try addCollisionMesh(self.gpa, &self.collision, asset.collision_mesh.fromPayload(product.payload));
        errdefer _ = self.collision.removeMesh(self.gpa, mesh) catch unreachable;
        const body = try self.collision.addBody(self.gpa, .{ .shape = .{ .mesh = mesh }, .layer = level_layer, .user = id.hash });
        return .{ .handle = handle, .mesh = mesh, .body = body };
    }

    // -- the world ---------------------------------------------------------------

    pub fn things(self: *Game) Things {
        var out: Things = .{};
        var keepers = self.world.queryOf(.{state.Keeper});
        if (keepers.next()) |m| {
            out.keeper = m.get(state.Keeper);
            out.keeper_entity = m.entity;
        }
        var rules = self.world.queryOf(.{state.Rules});
        if (rules.next()) |m| out.rules = m.get(state.Rules);
        gather(state.Weight, &self.world, self.records.weights.slice(), &out.weights, null);
        gather(state.Block, &self.world, self.records.blocks.slice(), &out.blocks, null);
        gather(state.Lift, &self.world, self.records.lifts.slice(), &out.lifts, null);
        gather(state.Sexton, &self.world, self.records.sextons.slice(), &out.sextons, &out.sexton_entities);
        gather(state.Crab, &self.world, self.records.crabs.slice(), &out.crabs, &out.crab_entities);
        return out;
    }

    fn gather(comptime T: type, world: *scene.World, items: anytype, out: anytype, entities: ?[]scene.Entity) void {
        var it = world.queryOf(.{T});
        while (it.next()) |m| {
            const c = m.get(T);
            if (c.slot >= items.len or !c.record.eql(items[c.slot].id)) continue;
            // A second for one slot is not the game's.
            if (out[c.slot] != null) continue;
            out[c.slot] = c;
            if (entities) |list| list[c.slot] = m.entity;
        }
    }

    const Populate = enum { fresh, keep };

    /// One entity for each record, and none for a record that is gone. `.fresh` puts everything where
    /// its record starts it. `.keep` changes only what must be: a new record's entity is made, and
    /// slots are given again. Entities are kept over a restart.
    fn populate(self: *Game, how: Populate) !void {
        const rules = &(self.records.rules orelse return);
        // What is in hand is known by its slot, and slots may be about to change.
        const held: ?ContentId = blk: {
            const now = self.things();
            const keeper = now.keeper orelse break :blk null;
            var it = self.world.queryOf(.{state.Weight});
            while (it.next()) |m| {
                const w = m.get(state.Weight);
                if (keeper.carrying != 0 and w.slot == keeper.carrying - 1 and w.place == @intFromEnum(state.Place.carried)) break :blk w.record;
            }
            break :blk null;
        };
        try self.single(state.Keeper, self.types.keeper, how, self.body.spawned() orelse return);
        try self.single(state.Rules, self.types.rules, how, .{ .random = crabs.seed(rules.seed), .water = if (self.records.tide) |*t| t.start else dry });
        try self.each(state.Weight, self.types.weight, self.records.weights.slice(), how, struct {
            fn start(r: *const records.Weight) state.Weight {
                return .{ .feet = r.position, .yaw = r.yaw };
            }
        }.start);
        try self.each(state.Block, self.types.block, self.records.blocks.slice(), how, struct {
            fn start(r: *const records.Block) state.Block {
                return .{ .position = r.position };
            }
        }.start);
        try self.each(state.Lift, self.types.lift, self.records.lifts.slice(), how, struct {
            fn start(_: *const records.Lift) state.Lift {
                return .{};
            }
        }.start);
        try self.each(state.Sexton, self.types.sexton, self.records.sextons.slice(), how, struct {
            fn start(r: *const records.Sexton) state.Sexton {
                const at = r.waypoints.items[0];
                const next = r.waypoints.items[1 % r.waypoints.len].sub(at);
                return .{ .feet = at, .yaw = if (r.waypoints.len > 1) yawOf(next) else 0, .waypoint = @intCast(1 % r.waypoints.len) };
            }
        }.start);
        try self.each(state.Crab, self.types.crab, self.records.crabs.slice(), how, struct {
            fn start(r: *const records.Crab) state.Crab {
                return .{ .feet = r.position, .goal = r.position };
            }
        }.start);
        const now = self.things();
        if (now.keeper) |keeper| {
            keeper.carrying = 0;
            if (how == .keep) if (held) |id| for (self.records.weights.slice(), 0..) |w, slot| {
                if (w.id.eql(id)) keeper.carrying = @intCast(slot + 1);
            };
            if (!self.records.hasLadder(keeper.hold) and !keeper.hold.isNone()) {
                keeper.hold = .none;
                if (keeper.mode == @intFromEnum(state.Mode.ladder)) keeper.mode = @intFromEnum(state.Mode.free);
            }
        }
        // What changed content may have shortened, a save made before it does not know.
        for (self.records.lifts.slice(), 0..) |*record, slot| if (now.lifts[slot]) |lift| {
            if (!(lift.height >= 0 and lift.height <= record.rise)) lift.height = if (lift.height > 0) record.rise else 0;
            if (!(@abs(lift.speed) <= record.speed)) lift.speed = 0;
            lift.target = @min(lift.target, @as(u32, @intCast(record.stops.len - 1)));
        };
        for (self.records.sextons.slice(), 0..) |*record, slot| if (now.sextons[slot]) |sexton| {
            sexton.waypoint %= @intCast(record.waypoints.len);
        };
        self.countFitted(&now);
        if (how == .fresh) self.dropFigures(&now);
    }

    /// A new game's figures start anew: what an animator was playing goes with the last game, and its host
    /// attaches another.
    fn dropFigures(self: *Game, now: *const Things) void {
        const types = self.world.animation orelse return;
        for ([_]scene.ComponentType{ types.animator, types.root_motion }) |t| {
            _ = self.world.removeComponent(now.keeper_entity, t);
            for (now.sexton_entities) |entity| _ = self.world.removeComponent(entity, t);
            for (now.crab_entities) |entity| _ = self.world.removeComponent(entity, t);
        }
    }

    fn single(self: *Game, comptime T: type, t: scene.ComponentType, how: Populate, start: T) !void {
        var it = self.world.queryOf(.{T});
        if (it.next()) |m| {
            if (how == .fresh) m.get(T).* = start;
            return;
        }
        try self.make(T, t, start);
    }

    fn make(self: *Game, comptime T: type, t: scene.ComponentType, value: T) !void {
        const entity = try self.world.create();
        errdefer _ = self.world.destroy(entity);
        // Bytes with no padding left as it was, since `value` may have come from anywhere.
        const bytes = try self.world.addComponent(entity, t, null);
        const out: *T = @ptrCast(@alignCast(bytes.ptr));
        out.* = value;
    }

    fn each(self: *Game, comptime T: type, t: scene.ComponentType, items: anytype, how: Populate, comptime start: anytype) !void {
        var have: [64]bool = @splat(false);
        comptime std.debug.assert(records.max_crabs <= 64);
        var gone: std.ArrayList(scene.Entity) = .empty;
        defer gone.deinit(self.gpa);
        var it = self.world.queryOf(.{T});
        while (it.next()) |m| {
            const c = m.get(T);
            const slot = for (items, 0..) |*item, i| {
                if (item.id.eql(c.record)) break i;
            } else {
                try gone.append(self.gpa, m.entity);
                continue;
            };
            if (have[slot]) {
                c.slot = std.math.maxInt(u32);
                continue;
            }
            have[slot] = true;
            if (how == .fresh) {
                c.* = start(&items[slot]);
                c.record = items[slot].id;
            }
            c.slot = @intCast(slot);
        }
        for (gone.items) |entity| {
            _ = self.world.removeComponent(entity, t);
            // One that was only this. A mod may have hung more on it, and that is the mod's.
            var types = self.world.componentTypes();
            const more = while (types.next()) |info| {
                if (self.world.hasComponent(entity, info.type)) break true;
            } else false;
            if (!more) _ = self.world.destroy(entity);
        }
        for (items, 0..) |*item, slot| if (!have[slot]) {
            var value: T = start(item);
            value.record = item.id;
            value.slot = @intCast(slot);
            try self.make(T, t, value);
        };
    }

    /// Fits a world that was just loaded to the content that is here: what a load of a save made
    /// with other mods needs. `rebuild` comes after.
    pub fn reconcile(self: *Game) !void {
        try self.populate(.keep);
    }

    // -- what is rebuilt ---------------------------------------------------------

    fn teardown(self: *Game) void {
        var i = self.walkers.len;
        while (i > 0) {
            i -= 1;
            if (!self.walkers[i].character.isNone()) _ = self.collision.removeCharacter(self.gpa, self.walkers[i].character);
            self.walkers[i] = .{};
        }
        // In its turn, and it keeps what it has read.
        const read = self.body.records;
        self.body.deinit(&self.collision);
        self.body = .init(self.gpa);
        self.body.records = read;
        i = self.lifts.len;
        while (i > 0) {
            i -= 1;
            if (!self.lifts[i].isNone()) _ = self.collision.removeBody(self.gpa, self.lifts[i]);
            self.lifts[i] = .none;
        }
        i = self.blocks.len;
        while (i > 0) {
            i -= 1;
            if (!self.blocks[i].isNone()) _ = self.collision.removeBody(self.gpa, self.blocks[i]);
            self.blocks[i] = .none;
        }
        self.scuttlers = @splat(.{});
        if (self.crowd) |*c| c.deinit();
        self.crowd = null;
    }

    /// Makes everything the world does not hold from what it does, and changes nothing in the world.
    /// Called between ticks. It leaves the same thing whatever was there before: that is what makes a
    /// saver and its loader one run.
    pub fn rebuild(self: *Game) !void {
        self.teardown();
        self.rebuilds +%= 1;
        const rules = &(self.records.rules orelse return);
        const now = self.things();
        const keeper = now.keeper orelse return;
        for (self.records.blocks.slice(), 0..) |*record, slot| if (now.blocks[slot]) |block| {
            self.blocks[slot] = self.collision.addBody(self.gpa, .{
                .shape = .{ .box = .{ .half_extents = record.half_extents } },
                .pose = .at(block.position),
                .kind = .kinematic,
                .layer = level_layer,
                .user = record.id.hash,
                .push = 1,
            }) catch |err| try self.without("block", slot, err, physics.BodyHandle);
        };
        for (self.records.lifts.slice(), 0..) |*record, slot| if (now.lifts[slot]) |lift| {
            self.lifts[slot] = self.collision.addBody(self.gpa, .{
                .shape = .{ .box = .{ .half_extents = record.half_extents } },
                .pose = .at(lift_mod.position(record, lift)),
                .kind = .kinematic,
                .layer = level_layer,
                .user = record.id.hash,
            }) catch |err| try self.without("lift", slot, err, physics.BodyHandle);
        };
        // After what it may stand on or hold, since it feels for its ground here.
        try self.body.rebuild(&self.collision, keeper);
        self.crowd = try .init(self.gpa, .{ .max_agents = records.max_sextons + records.max_crabs });
        if (self.meshInUse()) |m| self.crowd.?.setMesh(m);
        for (self.records.sextons.slice(), 0..) |*record, slot| if (now.sextons[slot]) |sexton| {
            const config: physics.CharacterConfig = .{
                .radius = record.radius,
                .height = record.height,
                .max_slope = rules.max_slope,
                .step_height = @min(rules.step_height, record.height - 2 * record.radius),
                .snap_distance = @min(rules.snap_distance, record.height),
                .max_move = sextons.max_move,
                // It meets the level and the keeper, and never another sexton.
                .layer = sexton_layer,
                .mask = level_layer,
            };
            self.walkers[slot] = .{
                .character = self.collision.addCharacter(self.gpa, config, sexton.feet, record.id.hash) catch |err| try self.without("sexton", slot, err, physics.CharacterHandle),
                .agent = self.crowd.?.add(sextons.agentParams(record), sexton.feet) catch .none,
            };
        };
        for (self.records.crabs.slice(), 0..) |*record, slot| if (now.crabs[slot]) |crab| {
            self.scuttlers[slot] = .{ .agent = self.crowd.?.add(crabs.agentParams(record), crab.feet) catch .none };
        };
    }

    /// One thing that could not be made is a line in the log, and the game goes on without it. Only
    /// memory stops a rebuild.
    fn without(self: *Game, what: []const u8, slot: usize, err: anyerror, comptime T: type) Allocator.Error!T {
        _ = self;
        if (err == error.OutOfMemory) return error.OutOfMemory;
        log.warn("{s} {d} is not in the way of anything ({t})", .{ what, slot, err });
        return .none;
    }

    fn meshInUse(self: *const Game) ?*const nav.Mesh {
        return (self.meshes orelse return null).get(self.generation);
    }

    /// Reads `generation` from now on: an input, so a tick calls it (`agents.md` §9). A host that
    /// loads a save adopts the mesh first, or waits for it as it waits to start a game.
    pub fn adopt(self: *Game, generation: u32) void {
        const meshes = self.meshes orelse return;
        const m = meshes.get(generation) orelse return;
        self.generation = generation;
        if (self.crowd) |*c| c.setMesh(m);
    }

    // -- answers -----------------------------------------------------------------

    pub fn phase(self: *Game) Phase {
        const rules = self.things().rules orelse return .title;
        return std.enums.fromInt(Phase, rules.phase) orelse .title;
    }

    pub fn ended(self: *Game) bool {
        return switch (self.phase()) {
            .won, .caught, .drowned => true,
            else => false,
        };
    }

    /// What `use` would do now, for the prompt.
    pub fn offer(self: *Game) Offer {
        if (self.phase() != .playing) return .none;
        const now = self.things();
        return weights.offer(self, &now);
    }

    pub fn keeperBody(self: *Game) physics.BodyHandle {
        const c = self.collision.character(self.body.character()) orelse return .none;
        return c.body;
    }

    /// The lift whose platform `body` is.
    pub fn liftOf(self: *const Game, body: physics.BodyHandle) ?usize {
        if (body.isNone()) return null;
        for (self.lifts, 0..) |handle, i| if (handle.eql(body)) return i;
        return null;
    }

    pub fn surfaceUnder(self: *Game, character: physics.CharacterHandle) ContentId {
        const c = self.collision.character(character) orelse return .none;
        return if (c.ground) |g| g.surface else .none;
    }

    /// Whether nothing solid stands between two points. The keeper is not in the way of being seen.
    pub fn clear(self: *Game, from: Vec3, to: Vec3) bool {
        const along = to.sub(from);
        const length = along.length();
        if (length < 1e-4) return true;
        const hit = self.collision.raycast(from, along.scale(1 / length), length, .{ .mask = level_layer, .ignore = self.keeperBody() }) catch return false;
        return hit == null;
    }

    /// Every weight there is, on the hoist.
    pub fn allFitted(self: *const Game, now: *const Things) bool {
        const n = self.records.weights.len;
        if (n == 0) return false;
        for (now.weights[0..n]) |w| if ((w orelse return false).place != @intFromEnum(state.Place.hoisted)) return false;
        return true;
    }

    pub fn countFitted(self: *const Game, now: *const Things) void {
        const rules = now.rules orelse return;
        rules.hoisted = 0;
        for (now.weights[0..self.records.weights.len]) |w| if (w) |weight| {
            rules.hoisted += @intFromBool(weight.place == @intFromEnum(state.Place.hoisted));
        };
    }

    // -- a tick ------------------------------------------------------------------

    fn reset(self: *Game, to: Phase) !void {
        try self.populate(.fresh);
        const rules = self.things().rules orelse return;
        rules.phase = @intFromEnum(to);
        self.arrivals +%= 1;
        try self.rebuild();
    }

    /// One fixed tick. The order is this file's first comment.
    pub fn step(self: *Game, given: Intent, dt: f32) !void {
        self.events.clear();
        self.no_room = false;
        if (given.navigation != 0) self.adopt(given.navigation);
        const now = self.phase();
        const over = now == .paused or self.ended();
        switch (given.action) {
            .none => {},
            .play => return if (now == .title) self.reset(.playing),
            .pause => return if (now == .playing) self.setPhase(.paused),
            .unpause => return if (now == .paused) self.setPhase(.playing),
            .restart => return if (over) self.reset(.playing),
            .title => return if (over) self.reset(.title),
        }
        if (now != .playing or self.records.rules == null) return;
        const what = self.things();
        try self.play(&what, given, dt);
    }

    fn setPhase(self: *Game, to: Phase) void {
        if (self.things().rules) |rules| rules.phase = @intFromEnum(to);
    }

    fn play(self: *Game, now: *const Things, given: Intent, dt: f32) !void {
        const settings = &self.records.rules.?;
        const rules = now.rules orelse return;
        const keeper = now.keeper orelse return;
        var intent = given;

        // What a mod took out of their hands is not in them.
        if (now.carried(keeper) == null) keeper.carrying = 0;
        const dry_before = keeper.feet.y >= rules.water;

        if (self.records.tide) |*t| {
            const level = tide.at(t, rules.tick, dt);
            rules.water = level.water;
            rules.stage = level.stage;
            if (level.began) self.events.add(.{ .kind = .tide_stage, .position = .init(keeper.feet.x, level.water, keeper.feet.z), .slot = level.stage });
        } else rules.water = dry;

        try lift_mod.step(self, now, dt);

        const offered = weights.offer(self, now);
        if (intent.use and weights.use(self, now, offered)) intent.use = false;
        // Letting go is of a weight too, and puts it down even where `use` would do something else.
        if (intent.drop and now.carried(keeper) != null and keeper.mode == @intFromEnum(state.Mode.free)) {
            weights.putDown(self, now);
            intent.drop = false;
        }

        // A block a mod has moved is where it says.
        for (self.records.blocks.slice(), 0..) |_, slot| if (now.blocks[slot]) |block| {
            const body = self.collision.body(self.blocks[slot]) orelse continue;
            if (!body.pose.position.eql(block.position)) _ = self.collision.setPose(self.gpa, self.blocks[slot], .at(block.position)) catch {};
        };
        const started = Meter.start(self.meter);
        try self.body.step(&self.collision, keeper, .{
            .block = self.nearestBlock(now, keeper.feet),
            .rope = if (offered == .ring or keeper.mode == @intFromEnum(state.Mode.ring)) if (self.records.hoist) |h| h.rope else null else null,
            .can_ring = self.records.hoist != null and self.allFitted(now),
        }, intent, &self.events, dt);
        Meter.stopBody(self.meter, started);
        for (self.records.blocks.slice(), 0..) |_, slot| if (now.blocks[slot]) |block| {
            if (self.collision.body(self.blocks[slot])) |body| block.position = body.pose.position;
        };
        weights.follow(now);
        if (dry_before and keeper.feet.y < rules.water) self.events.add(.{ .kind = .wade, .position = keeper.feet });

        sextons.think(self, now, dt);
        crabs.think(self, now, dt);
        if (self.crowd) |*c| c.step(dt);
        try sextons.move(self, now, dt);
        crabs.move(self, now, dt);

        const hauled = keeper.mode == @intFromEnum(state.Mode.ring) and keeper.mode_ticks >= tide.ticksOf(settings.ring_seconds, dt);
        if (hauled and self.allFitted(now)) {
            self.finish(rules, .won, .{ .kind = .won, .position = keeper.feet });
        } else if (rules.water > keeper.feet.y + settings.head_height) {
            self.finish(rules, .drowned, .{ .kind = .drowned, .position = keeper.feet });
        } else if (sextons.caughtBy(self, now)) |slot| {
            self.finish(rules, .caught, .{ .kind = .caught, .position = keeper.feet, .slot = slot });
        }
        rules.tick +|= 1;
    }

    fn finish(self: *Game, rules: *state.Rules, to: Phase, event: @import("events.zig").Event) void {
        rules.phase = @intFromEnum(to);
        self.events.add(event);
    }

    fn nearestBlock(self: *const Game, now: *const Things, feet: Vec3) physics.BodyHandle {
        var best: physics.BodyHandle = .none;
        var distance = std.math.inf(f32);
        for (self.records.blocks.slice(), 0..) |_, slot| if (now.blocks[slot]) |block| {
            const d = block.position.sub(feet).lengthSquared();
            if (d < distance) {
                distance = d;
                best = self.blocks[slot];
            }
        };
        return best;
    }

    /// Everything the game's own components hold, field by field, by slot. Not what is beside them: an
    /// animator, a mod's entities, or the entities' handles. So a run with no figures has the same hash.
    pub fn hashTick(self: *Game) u64 {
        const now = self.things();
        var h: u64 = 0xcbf29ce484222325;
        if (now.keeper) |k| fold(&h, k.*);
        if (now.rules) |r| fold(&h, r.*);
        for (now.weights) |w| if (w) |c| fold(&h, c.*);
        for (now.blocks) |b| if (b) |c| fold(&h, c.*);
        for (now.lifts) |l| if (l) |c| fold(&h, c.*);
        for (now.sextons) |s| if (s) |c| fold(&h, c.*);
        for (now.crabs) |b| if (b) |c| fold(&h, c.*);
        fold(&h, self.generation);
        return h;
    }
};

/// Where the sea is when no tide says: under everything.
const dry: f32 = -10_000;

/// A compiled collision mesh in `world` with its surfaces, one-sided faces and baked tree: the
/// consumer's half of `collision-scale.md` §7, since `asset` cannot see `physics3d`.
pub fn addCollisionMesh(gpa: Allocator, world: *physics.World, geometry: *const asset.CollisionMesh) !physics.MeshHandle {
    const triangles = geometry.indices.len / 3;
    const surfaces = try gpa.alloc(u16, if (geometry.triangle_attributes.len == 0) 0 else triangles);
    defer gpa.free(surfaces);
    const one_sided = try gpa.alloc(bool, surfaces.len);
    defer gpa.free(one_sided);
    for (geometry.triangle_attributes, surfaces, one_sided) |attribute, *surface, *side| {
        surface.* = asset.collision_mesh.surfaceIndex(attribute) orelse physics.mesh.no_surface;
        side.* = asset.collision_mesh.oneSided(attribute);
    }
    var attributes: physics.mesh.Attributes = .{ .surfaces = geometry.surfaces, .triangle_surfaces = surfaces, .one_sided = one_sided };
    const baked = geometry.tree() orelse return world.addMeshWith(gpa, geometry.positions, geometry.indices, attributes);
    const nodes = try gpa.alloc(physics.mesh.Node, baked.nodes.len);
    defer gpa.free(nodes);
    for (baked.nodes, nodes, 0..) |node, *out, i| {
        out.* = .{ .bounds = .{ .min = node.min, .max = node.max } };
        if (node.leaf()) {
            out.first = node.link;
            out.count = node.count;
        } else {
            out.left = @intCast(i + 1);
            out.right = node.link;
        }
    }
    attributes.tree = .{ .nodes = nodes, .order = baked.order };
    return world.addMeshWith(gpa, geometry.positions, geometry.indices, attributes);
}

/// The way a yaw faces: 0 along -Z.
pub fn direction(yaw: f32) Vec3 {
    const sc = core.math.trig.sinCos(yaw);
    return .init(@floatCast(-sc[0]), 0, @floatCast(-sc[1]));
}

pub fn yawOf(way: Vec3) f32 {
    return @floatCast(core.math.trig.atan2(-way.x, -way.z));
}

/// `angle` in [-pi, pi).
pub fn wrap(angle: f32) f32 {
    if (!std.math.isFinite(angle)) return 0;
    const pi = std.math.pi;
    return @mod(angle + pi, 2 * pi) - pi;
}

/// `from` turned toward `to`, the short way, by at most `by`.
pub fn turnToward(from: f32, to: f32, by: f32) f32 {
    return wrap(from + std.math.clamp(wrap(to - from), -by, by));
}

/// Tells an agent where to go, once for each place: told again each tick, it would never find that
/// it is stuck. `told` is not saved, and an agent made by `rebuild` has been told nothing.
pub fn sendTo(crowd: *nav.Crowd, agent: nav.AgentHandle, told: *?Vec3, to: ?Vec3) void {
    const point = to orelse {
        if (told.* != null) _ = crowd.clearTarget(agent);
        told.* = null;
        return;
    };
    if (told.*) |old| if (old.eql(point)) return;
    if (crowd.setTarget(agent, point)) told.* = point;
}

fn fold(h: *u64, value: anytype) void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .@"struct" => |s| inline for (s.fields) |field| fold(h, @field(value, field.name)),
        .bool => fold(h, @as(u8, @intFromBool(value))),
        .float => fold(h, @as(std.meta.Int(.unsigned, @bitSizeOf(T)), @bitCast(value))),
        .int => for (std.mem.asBytes(&std.mem.nativeToLittle(T, value))) |b| {
            h.* = (h.* ^ b) *% 0x100000001b3;
        },
        else => comptime unreachable,
    }
}
