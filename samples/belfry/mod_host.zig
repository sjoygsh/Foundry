//! Mods' code in the belfry: one `abi.Host` over the subsystems the game lends, the native libraries
//! and scripts that run in it, and each one's policy (`second3d.md` §§9, 11).
//!
//! **Starting is two calls, and no mod's code runs in the first.** `init` binds the host and registers
//! what content declares. The game then asks its player what `app.ModSet.unanswered` lists, and `open`
//! gives each mod what was allowed and runs it. `open` refuses to run while a question is left, so a
//! screen that forgot one cannot let code run without an answer.
//!
//! Mods' code runs in two places after that: in their systems, inside the game's `World.update`, and
//! in their frame callbacks, inside `frame`. Never while `render3d` is recording.
const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const audio = @import("audio");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const physics = @import("physics3d");
const render2d = @import("render2d");
const render3d = @import("render3d");
const scene = @import("scene");
const ui = @import("ui");
const scripting = @import("scripting");
const state = @import("state.zig");
const Native = @import("native.zig").Native;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);

/// What the game lends. Each outlives the `ModHost`. One that is null answers `UNAVAILABLE` to the calls
/// that need it.
pub const Lent = struct {
    engine: *app.Engine,
    world: *scene.World,
    collision: *physics.World,
    /// The one the collision world's storage is made with.
    collision_allocator: std.mem.Allocator,
    content: *render3d.Content,
    renderer: ?*render2d.Renderer = null,
    /// Mods' own UI kernel, never a screen's: its widgets are begun and ended round `frame`.
    ui: ?*ui.Context = null,
    mixer: ?*audio.Mixer = null,
    music: ?*audio.Music = null,
    particles: ?*render3d.Particles = null,
    rigs: ?*asset.Rigs = null,
    animator_events: ?*const scene.animation.Events = null,
    /// Null is the engine's own pool.
    tasks: ?core.Tasks = null,
};

/// What one mod may own at once: enough for a figure or a machine with its panel, and small beside the
/// belfry's own needs, which its lamps and their shadows come first in.
pub const limits: abi.Limits = .{
    .instances = 64,
    .lights = 2,
    .casting_lights = 1,
    .bodies = 32,
    .characters = 2,
    .geometry_bytes = 8 << 20,
    .meshes = 16,
    .textures = 8,
    .materials = 16,
    .particles = 2048,
    .emitters = 8,
    .nav_meshes = 1,
    .crowds = 1,
    .agents = 16,
    .animated_instances = 4,
    .voices = 8,
    .screens = 2,
    .jobs = 2,
    .job_bytes = 8 << 20,
};

/// What mods own together in a frame's sixteen lights, of which the tower places five.
const instance_limits: render3d.instances.Limits = .{ .max_instances = 256, .max_lights = 6 };

/// The most a mod may move a weight in one tick, in metres: carried, and never thrown across the tower.
pub const max_weight_step: f32 = 3;
/// Where a weight may be put: the yard and the tower, and some sky above it.
const place_min: Vec3 = .init(-14, -2, -14);
const place_max: Vec3 = .init(14, 32, 14);

/// Built in place: callbacks borrow its host.
pub const ModHost = struct {
    gpa: std.mem.Allocator,
    engine: *app.Engine,
    host: abi.Host,
    /// What mods show, submitted by `submit`.
    instances: render3d.Instances,
    /// What mods compute, sent to the device by `pump`.
    geometry: render3d.Geometry,
    input: app.InputSources,
    /// Each package's own storage. It is saved whether or not any mod runs, so that one absent for an
    /// evening keeps its own.
    storages: scene.Storages,
    report: scene.PackageReport = .{ .known = false },
    /// The report's lists, until the next load.
    report_arena: std.heap.ArenaAllocator,
    native: Native,
    scripts: scripting.Host = .{},
    /// Null until `open`: a policy asked for before then grants nothing.
    mods: ?*const app.ModSet = null,

    pub fn init(self: *ModHost, gpa: std.mem.Allocator, lent: Lent) !void {
        const engine = lent.engine;
        self.* = .{
            .gpa = gpa,
            .engine = engine,
            .host = undefined,
            .instances = try .init(gpa, instance_limits),
            .geometry = .init(gpa, lent.content, engine.tasks(), .{}),
            .input = engine.inputSources(),
            .storages = .init(gpa),
            .report_arena = .init(gpa),
            .native = undefined,
        };
        self.instances.geometry = &self.geometry;
        self.host = .{
            .engine = engine,
            .world = lent.world,
            .renderer = lent.renderer,
            .render3d_content = lent.content,
            .render3d_instances = &self.instances,
            .render3d_particles = lent.particles,
            .collision3d = lent.collision,
            .collision3d_allocator = lent.collision_allocator,
            .ui_context = lent.ui,
            .calls_frames = lent.ui != null,
            .mixer = lent.mixer,
            .music = lent.music,
            .rigs = lent.rigs,
            .animator_events = lent.animator_events,
            .input = &self.input,
            .storages = &self.storages,
            .tasks = lent.tasks orelse engine.tasks(),
            .tasks_allocator = gpa,
            .info = engine.hostInfo(.fromString("belfry:content")),
            .policy = .{ .ctx = self, .of = policyOf },
        };
        self.host.bind();
        self.native = .init(gpa, &self.host);
        errdefer self.deinit();
        // The belfry's own `weight_move` and every type a package declares. Data, so before any answer.
        _ = scene.record_component.registerFromStore(lent.world, &engine.store, &engine.schemas) catch |err| {
            if (err == error.OutOfMemory) return err;
            log.warn("a package declares a component type the belfry cannot take ({t}); that one and later ones are left out", .{err});
        };
    }

    pub const OpenError = error{
        /// The player has not been asked everything yet. Nothing ran.
        Unanswered,
    } || std.mem.Allocator.Error;

    /// Opens the libraries the player allowed and starts the scripts. **Once, after the answers and
    /// before the world has an entity,** since a mod registers its components here. A mod that cannot
    /// start is said, and stops nobody else.
    pub fn open(self: *ModHost, mods: *const app.ModSet) OpenError!void {
        std.debug.assert(self.mods == null);
        const left = try mods.unanswered(self.gpa);
        defer self.gpa.free(left);
        if (left.len != 0) return error.Unanswered;
        self.mods = mods;
        var diags: data.Diagnostics = .init(self.gpa, .default);
        defer diags.deinit(self.gpa); // the loader logs each as it is found
        for (mods.loaded().?.order) |entry| {
            // With both kinds of code neither runs, and nobody was asked.
            if (entry.native != null and entry.script != null) {
                log.warn("mod {s}: names a library and a script, so neither runs", .{entry.name});
                continue;
            }
            if (entry.native != null or entry.script != null) self.sayPolicy(entry);
            try self.native.load(mods, entry, &diags);
            self.scripts.note(entry);
        }
        self.scripts.start(self.gpa, self.engine, &self.host);
    }

    fn policyOf(ctx: ?*anyopaque, id: core.ContentId) abi.Policy {
        const self: *const ModHost = @ptrCast(@alignCast(ctx.?));
        const mods = self.mods orelse return .{ .limits = limits };
        return .{ .grants = mods.grantsFor(id), .limits = limits };
    }

    /// What a mod asked for and what it got, once, so that a player can see why something is missing.
    fn sayPolicy(self: *const ModHost, entry: mod.Entry) void {
        if (entry.wants.count() == 0) return;
        const given = policyOf(@constCast(self), entry.id).grants;
        var buffer: [256]u8 = undefined;
        var line: std.Io.Writer = .fixed(&buffer);
        for (std.enums.values(mod.Grant)) |grant| if (entry.wants.contains(grant))
            line.print(" {t} {s},", .{ grant, if (given.contains(grant)) "allowed" else "refused" }) catch break;
        log.info("mod {s}:{s}", .{ entry.name, std.mem.trimEnd(u8, line.buffered(), ",") });
    }

    /// Whether a mod's code runs now. A script that failed does not.
    pub fn running(self: *ModHost, id: core.ContentId) bool {
        return self.native.running(id) or self.scripts.running(id);
    }

    // -- a tick ----------------------------------------------------------------------------------

    /// **Before every fixed step,** and never otherwise: what a mod's job promised this tick is ready,
    /// a script whose file changed is replaced, and the weights mods asked to move are moved. The
    /// game then steps, and then updates its world, in which mods' systems run.
    pub fn beginTick(self: *ModHost) void {
        self.host.pump();
        self.scripts.poll(self.engine);
        _ = moveWeights(self.host.world.?);
    }

    // -- a frame ---------------------------------------------------------------------------------

    pub const Frame = struct {
        /// The game's own.
        camera: render3d.Camera,
        pixels: render3d.Extent2D,
        /// The screen's size in points, which `ui` was begun with.
        size: core.math.Vec2,
        /// Seconds since the last frame, for what moves on a screen.
        dt: f32,
        /// How far between the last two ticks the frame is.
        alpha: f32 = 0,
        /// Whether mods draw and are pressed in it: not in a menu.
        turn: bool = true,
    };

    /// Mods' turn in the frame, **once a frame, before the 3D frame begins,** with the game's 2D
    /// frame and mods' `ui` both open. Returns the camera to draw with: a mod's while one holds it.
    pub fn frame(self: *ModHost, view: Frame) render3d.Camera {
        // At most 4 MiB of what mods made goes to the device.
        var budget: core.tasks.Budget = .{ .bytes = 4 << 20 };
        self.geometry.pump(&budget);
        self.lendCamera(self.host.heldCamera() orelse view.camera, view.pixels);
        // Not by `calls_frames`, which says whether a mod may ask for frames at all: one that starts between
        // a menu and the first frame of play is to have them.
        if (self.host.calls_frames and view.turn)
            self.host.frame(.{ .extent = .{ .x = view.size.x, .y = view.size.y }, .delta = view.dt, .alpha = view.alpha, .index = self.engine.frame_index });
        self.host.prepareFrame(view.alpha);
        const camera = self.host.heldCamera() orelse view.camera;
        self.lendCamera(camera, view.pixels);
        return camera;
    }

    /// Puts a held look into the frame's view, just before `Renderer.begin`.
    pub fn applyLook(self: *ModHost, view: *render3d.FrameView, dt: f32) void {
        self.host.applyLook(view, dt);
    }

    /// Mods' instances and lights, inside the 3D frame. After the game's own lights, so that a full
    /// frame leaves out a mod's.
    pub fn submit(self: *ModHost, renderer: *render3d.Renderer) !void {
        try self.instances.submit(self.host.render3d_content.?, renderer);
    }

    /// Takes the camera, the pointer, the look, the music and the mix back from whoever holds them:
    /// for a menu, during which no tick runs and so no mod would let go.
    pub fn takeBack(self: *ModHost) void {
        for (std.enums.values(mod.Grant)) |grant| if (grant.isHeld()) self.host.endHold(grant);
    }

    fn lendCamera(self: *ModHost, camera: render3d.Camera, pixels: render3d.Extent2D) void {
        const p = camera.position;
        const q = camera.rotation;
        self.host.render3d_camera = .{
            .position = .{ .x = p.x, .y = p.y, .z = p.z },
            .rotation = .{ .x = q.x, .y = q.y, .z = q.z, .w = q.w },
            .fov_y = camera.vertical_fov,
            .near = camera.near,
            .far = camera.far,
            .width = pixels.width,
            .height = pixels.height,
        };
    }

    // -- a save ----------------------------------------------------------------------------------

    /// What a save holds besides the world: this run's packages in load order, and each one's storage,
    /// an absent one's as it was loaded. For `World.saveWith`. Allocated in `arena`.
    pub fn extras(self: *ModHost, arena: std.mem.Allocator) !scene.save.Extras {
        self.scripts.stateIntoStorage();
        return self.storages.extras(arena, try self.engine.packageSet(arena));
    }

    pub const Loaded = struct { report: *const scene.PackageReport, restored: scene.storage.Restored };

    /// Right after `World.loadOver`, whose `saved` it takes over: every package's storage and every
    /// script's state from the save. Mods' components came with the world. The report says how
    /// the save's packages differ from this run's.
    pub fn loaded(self: *ModHost, saved: *scene.save.Saved) !Loaded {
        self.host.package_report = null;
        self.takeBack();
        _ = self.report_arena.reset(.retain_capacity);
        const arena = self.report_arena.allocator();
        const current = try self.engine.packageSet(arena);
        const restored = self.storages.restore(saved);
        // The lists borrow from the save, which `restore` kept.
        self.report = try scene.save.compare(arena, self.storages.lastRestored(), current);
        self.host.package_report = &self.report;
        self.scripts.stateFromStorage();
        return .{ .report = &self.report, .restored = restored };
    }

    /// **Before the world and everything else lent.** Scripts first, whose sources are given back
    /// through the host, then each library's shutdown.
    pub fn deinit(self: *ModHost) void {
        self.scripts.deinit();
        self.native.deinit();
        self.host.unbind();
        self.instances.deinit(self.host.render3d_content.?);
        self.geometry.deinit(); // after the instances that draw it, before the content under it
        self.storages.deinit();
        self.report_arena.deinit();
    }
};

/// Carries out every `belfry:weight_move` in `world` and takes it off, in the order its entities have, so
/// that of two for one weight the later wins on every machine.
///
/// A mod is not trusted: a move that is not finite, too long, out of the place, or of a weight that is
/// carried, hoisted or unknown changes nothing. While the game is not being played none does.
/// Returns how many it moved.
pub fn moveWeights(world: *scene.World) u32 {
    var moved: u32 = 0;
    const move_type = world.findComponent(.fromStringUnchecked(weight_move)) orelse return moved;
    if (world.componentCount(move_type) == 0) return moved;
    const layout = scene.layout.layoutOf(world.componentInfo(move_type).?) orelse return moved;
    // Another package may have declared the schema otherwise, and its bytes are then not these.
    const fields = world.componentSchema(move_type).?.fields;
    if (fields.len < 4 or fields[0].type != .id) return moved;
    for (fields[1..4]) |f| if (f.type != .f32) return moved;

    var rules = world.queryOf(.{state.Rules});
    const playing = if (rules.next()) |m| m.get(state.Rules).phase == @intFromEnum(state.Phase.playing) else false;

    var entities: [max_moves]scene.Entity = undefined;
    while (true) {
        // Collected first: taking a component off ends a walk.
        var found: usize = 0;
        var it = world.liveEntities();
        while (it.next()) |e| if (world.hasComponent(e, move_type)) {
            entities[found] = e;
            found += 1;
            if (found == entities.len) break;
        };
        if (found == 0) return moved;
        for (entities[0..found]) |e| {
            const bytes = world.readComponent(e, move_type).?;
            const weight: core.ContentId = .{ .hash = std.mem.readInt(u64, bytes[layout.offsets[0]..][0..8], .little) };
            var to: [3]f32 = undefined;
            for (&to, layout.offsets[1..4]) |*v, at| v.* = @bitCast(std.mem.readInt(u32, bytes[at..][0..4], .little));
            _ = world.removeComponent(e, move_type);
            if (playing and moveWeight(world, weight, .init(to[0], to[1], to[2]))) moved += 1;
        }
    }
}
const weight_move = "belfry:weight_move";
const max_moves = 64;

fn moveWeight(world: *scene.World, id: core.ContentId, to: Vec3) bool {
    inline for (.{ "x", "y", "z" }) |axis| {
        // Written so that a NaN is refused.
        if (!(@field(to, axis) >= @field(place_min, axis) and @field(to, axis) <= @field(place_max, axis))) return false;
    }
    var it = world.queryOf(.{state.Weight});
    while (it.next()) |m| {
        const weight = m.get(state.Weight);
        if (!weight.record.eql(id)) continue;
        if (weight.place != @intFromEnum(state.Place.lying)) return false;
        if (!(to.sub(weight.feet).length() <= max_weight_step)) return false;
        weight.feet = to;
        weight.on_lift = false;
        return true;
    }
    return false;
}
