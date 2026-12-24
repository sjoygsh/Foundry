//! Sample-owned native consent, grants and retained submission.
//!
//! **Mods' code runs in two places**: in their systems, inside a tick, and since M48 in their frame
//! callbacks, which `Sample.draw` calls while its 2D and mods' screen are open and before the 3D
//! frame begins. None runs while `render3d` is recording.
const std = @import("std");
const abi = @import("abi");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const render3d = @import("render3d");
const scene = @import("scene");
const physics = @import("physics3d");
const Walk = @import("walk.zig").Walk;
const Policies = @import("grants.zig").Policies;
const log = core.log.scoped(.sandbox3d);
const Vec3 = core.math.Vec3;
const Mat4 = core.math.Mat4;

pub const Consent = struct {
    ids: [64]core.ContentId = undefined,
    len: usize = 0,

    /// Malformed or overflowing input refuses the whole consent set, never grants a prefix.
    pub fn parse(text: ?[]const u8) error{ InvalidConsent, TooManyConsents }!Consent {
        var out: Consent = .{};
        var names = std.mem.splitScalar(u8, text orelse "", ',');
        while (names.next()) |raw| {
            const name = std.mem.trim(u8, raw, " ");
            if (name.len == 0) continue;
            const id = data.contentId(name) catch return error.InvalidConsent;
            if (out.contains(id)) continue;
            if (out.len == out.ids.len) return error.TooManyConsents;
            out.ids[out.len] = id;
            out.len += 1;
        }
        return out;
    }
    pub fn contains(self: *const Consent, id: core.ContentId) bool {
        for (self.ids[0..self.len]) |granted| if (granted.eql(id)) return true;
        return false;
    }
};

/// Allocated by the sample at its final address before binding; callbacks borrow its host.
pub const Native = struct {
    host: abi.Host = .{},
    loader: abi.NativeLoaderOf(abi.Host) = undefined,
    instances: render3d.Instances = undefined,
    /// What mods compute, sent to the device by `pump` (`public-api-v10.md` §5).
    geometry: render3d.Geometry = undefined,
    /// The engine's input, lent to the table (`input.md` §10): what `orbiter` reads its action
    /// and the keyboard from. Here, at the native host's final address, so the host can point at it.
    input: app.InputSources = undefined,
    /// Each package's own storage (`saves.md` §7), lent to the table and carried by F5 and F9
    /// whether or not any native code was consented: a package absent now keeps what it saved.
    storages: scene.Storages = undefined,
    /// How the last loaded save's package set differs from this run's, lent to the table, and
    /// the arena its lists live in until the next load.
    report: scene.PackageReport = .{ .known = false },
    report_arena: std.heap.ArenaAllocator = undefined,
    /// What the player lets each mod do (`grants.zig`). Set before `load`, since the host asks
    /// once, when a mod gets its identity.
    policies: Policies = .{},
    orbiter_owner: ?u64 = null,
    ticks: usize = 0,
    hash: u64 = 0xcbf29ce484222325,
    first: ?Mat4 = null,
    trace: [proof_ticks][3]Mat4 = undefined,
    submitted: bool = false,
    blocked: bool = false,
    pub const proof_ticks = 360;
    pub const orbiter_id = core.ContentId.fromString("orbiter:content");

    pub fn init(self: *Native, engine: *app.Engine, world: *scene.World, content: *render3d.Content, collision: *physics.World) !void {
        self.* = .{};
        self.instances = try .init(engine.gpa, .default);
        self.geometry = .init(engine.gpa, content, engine.tasks(), .{});
        self.instances.geometry = &self.geometry;
        self.input = engine.inputSources();
        self.storages = .init(engine.gpa);
        self.report_arena = .init(engine.gpa);
        self.host = .{ .engine = engine, .world = world, .render3d_content = content, .render3d_instances = &self.instances, .collision3d = collision, .collision3d_allocator = engine.gpa, .input = &self.input, .storages = &self.storages, .tasks = engine.tasks(), .tasks_allocator = engine.gpa, .info = engine.hostInfo(.fromString("sandbox3d:content")), .policy = self.policies.source() };
        self.host.bind();
        self.loader = .init(engine.gpa, &self.host);
    }

    pub fn load(self: *Native, entries: []const mod.Entry, consent: Consent, diags: *data.Diagnostics) !void {
        // Iteration is resolved order. A consented but unselected package never reaches here.
        for (entries) |entry| {
            if (entry.native == null) continue;
            if (!consent.contains(entry.id)) {
                log.info("native {s}: content loaded; code not consented", .{entry.name});
                continue;
            }
            try self.loader.load(&.{entry}, diags);
            self.sayPolicy("native", entry);
        }
        for (self.loader.loaded.items) |item| {
            if (item.id.eql(orbiter_id) and self.host.modId(item.self) != null) self.orbiter_owner = item.self.bits;
        }
    }

    /// What a mod asked for and what it got, once, so a player can see why a button does nothing.
    pub fn sayPolicy(self: *const Native, kind: []const u8, entry: mod.Entry) void {
        const given = self.policies.of(entry.id).grants;
        if (given.count() == 0 and entry.wants.count() == 0) return;
        var buffer: [256]u8 = undefined;
        var line: std.Io.Writer = .fixed(&buffer);
        for (std.enums.values(mod.Grant)) |grant| {
            const wanted = entry.wants.contains(grant);
            if (!given.contains(grant) and !wanted) continue;
            line.print(" {t}{s}", .{ grant, if (!given.contains(grant)) " (wanted, not granted)" else if (!wanted) " (not asked for)" else "" }) catch break;
        }
        log.info("{s} {s}: grants:{s}", .{ kind, entry.name, line.buffered() });
    }

    pub fn deinit(self: *Native) void {
        self.loader.deinit(); // shutdown with content, world and host still live
        self.host.unbind(); // also sweeps acquisitions left by a failed or dishonest shutdown
        self.instances.deinit(self.host.render3d_content.?);
        self.geometry.deinit(); // after the instances that draw it, before the content under it
        self.storages.deinit();
        self.report_arena.deinit();
    }

    /// What F5 writes besides the world: this run's packages in load order, and each one's
    /// storage, a package absent now carried as it was loaded. Allocated in `arena`.
    pub fn extras(self: *const Native, arena: std.mem.Allocator, engine: *const app.Engine) !scene.save.Extras {
        return self.storages.extras(arena, try engine.packageSet(arena));
    }

    /// After F9's world: compares the save's package set with this run's, publishes the report
    /// to the table, and fills each package's storage from the save, which `saved` hands over.
    pub fn loaded(self: *Native, engine: *const app.Engine, saved: *scene.save.Saved) !struct { report: *const scene.PackageReport, restored: scene.storage.Restored } {
        self.host.package_report = null;
        _ = self.report_arena.reset(.retain_capacity);
        const arena = self.report_arena.allocator();
        // The report borrows from the save it compares, which `restore` keeps as `last`.
        const current = try engine.packageSet(arena);
        const restored = self.storages.restore(saved);
        self.report = try scene.save.compare(arena, self.storages.lastRestored(), current);
        self.host.package_report = &self.report;
        return .{ .report = &self.report, .restored = restored };
    }

    /// Once a frame, before it is recorded: at most 4 MiB of mods' uploads.
    pub fn pump(self: *Native) void {
        var budget: core.tasks.Budget = .{ .bytes = 4 << 20 };
        self.geometry.pump(&budget);
    }

    /// The camera mods are told of (`render3d_camera_get`): the one the next frame is drawn from.
    pub fn lendCamera(self: *Native, camera: render3d.Camera, pixels: render3d.Extent2D) void {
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

    pub fn fillStress(self: *Native) !void {
        while (self.instances.instances.count() < 1024) {
            const i = self.instances.instances.count();
            const position: Vec3 = .init(5 + @as(f32, @floatFromInt(i % 32)), 0, @as(f32, @floatFromInt(i / 32)));
            _ = try self.instances.create(self.host.render3d_content.?, 0, .fromString("plinth:models.plinth"), Mat4.translation(position));
        }
    }

    pub fn submit(self: *Native, content: *render3d.Content, renderer: *render3d.Renderer) !void {
        const before = renderer.draws.items.len;
        const lights_before = renderer.light_count;
        try self.instances.submit(content, renderer);
        const owner = self.orbiter_owner orelse return;
        var drew = false;
        var lit = false;
        var instances = self.instances.instances.iterator();
        while (instances.next()) |entry| {
            if (entry.value.owner != owner) continue;
            for (renderer.draws.items[before..]) |draw| if (std.meta.eql(draw.world, entry.value.world)) {
                drew = true;
                break;
            };
        }
        var lights = self.instances.lights.iterator();
        while (lights.next()) |entry| {
            if (entry.value.owner != owner) continue;
            for (renderer.lights[lights_before..renderer.light_count]) |light| if (std.meta.eql(light, entry.value.light)) {
                lit = true;
                break;
            };
        }
        self.submitted = self.submitted or (drew and lit);
    }

    pub fn body(self: *Native) ?physics.BodyHandle {
        const owner = self.orbiter_owner orelse return null;
        for (self.host.bodies3d) |owned| {
            if (owned.owner.bits != owner) continue;
            const handle = physics.BodyHandle.fromBits(owned.handle.bits);
            const value = self.host.collision3d.?.body(handle) orelse continue;
            if (value.user == core.ContentId.fromString("orbiter:solid").hash) return handle;
        }
        return null;
    }

    /// Fixed number of actual callback results, never frame time or a native-only backdoor.
    pub fn record(self: *Native) !void {
        const owner = self.orbiter_owner orelse return;
        if (self.ticks >= proof_ticks) return;
        var it = self.instances.instances.iterator();
        const entry = while (it.next()) |entry| {
            if (entry.value.owner == owner) break entry.value;
        } else return error.OrbiterInstanceMissing;
        var lights = self.instances.lights.iterator();
        const lamp = while (lights.next()) |entry_light| {
            if (entry_light.value.owner == owner) break entry_light.value.light;
        } else return error.OrbiterLightMissing;
        const solid = self.host.collision3d.?.body(self.body() orelse return error.OrbiterBodyMissing).?;
        if (solid.kind != .kinematic or entry.override_count != 1) return error.OrbiterStateMismatch;
        const position: Vec3 = .init(entry.world.cols[3][0], entry.world.cols[3][1], entry.world.cols[3][2]);
        if (solid.pose.position.sub(position).length() > 1e-5 or
            lamp.world.cols[3][0] != position.x or lamp.world.cols[3][2] != position.z) return error.OrbiterStateMismatch;
        const body_matrix = Mat4.trs(solid.pose.position, solid.pose.rotation, .one);
        for (entry.world.cols, body_matrix.cols) |visual_col, solid_col| for (visual_col, solid_col) |visual, collision| {
            if (@abs(visual - collision) > 1e-5) return error.OrbiterStateMismatch;
        };
        self.trace[self.ticks] = .{ entry.world, body_matrix, lamp.world };
        for (std.mem.asBytes(&entry.world), std.mem.asBytes(&body_matrix)) |a, b| {
            // Hash visual and collision bits separately; matrices may round differently.
            self.hash = (self.hash ^ a) *% 0x100000001b3;
            self.hash = (self.hash ^ b) *% 0x100000001b3;
        }
        for (std.mem.asBytes(&lamp.world)) |b| self.hash = (self.hash ^ b) *% 0x100000001b3;
        if (self.first == null) self.first = entry.world;
        self.ticks += 1;
        if (self.ticks == proof_ticks) {
            if (std.meta.eql(self.first.?, entry.world)) return error.OrbiterDidNotMove;
            log.info("tour: orbiter poses ({d} ticks, {x:0>16})", .{ self.ticks, self.hash });
        }
    }

    pub fn proveBlocking(self: *Native, walk: *Walk, dt: f32) !void {
        if (self.orbiter_owner == null) return;
        if (!self.submitted or self.ticks != proof_ticks) return error.OrbiterNotDrawn;
        const handle = self.body() orelse return error.OrbiterBodyMissing;
        const solid = walk.world.body(handle).?;
        // Find a clear approach to the *actual* moving body, not through the table or wall.
        const approach = for ([_]Vec3{ .forward, .right, .init(0, 0, 1), .init(-1, 0, 0) }) |local| {
            const direction = solid.pose.rotation.rotate(local);
            const feet = solid.pose.position.sub(direction.scale(1.1)).sub(.init(0, 0.5 - physics.narrow.contact_skin, 0));
            const cast = try walk.world.shapeCast(.{ .capsule = .{ .radius = 0.3, .half_height = 0.6 } }, .{ .position = feet.add(.init(0, 0.95, 0)), .rotation = solid.pose.rotation }, direction.scale(1.4), .{ .mask = 1, .ignore = walk.world.character(walk.character).?.body });
            if (cast != null and cast.?.body.eql(handle)) break .{ .forward = direction, .start = feet };
        } else return error.OrbiterCastFailed;
        const forward = approach.forward;
        const start = approach.start;
        try walk.teleport(start);
        walk.yaw = std.math.atan2(-forward.x, -forward.z);
        walk.pitch = -0.4;
        for (0..120) |_| try walk.step(.{ .direction = .forward }, dt);
        const advance = walk.result.feet.sub(start).dot(forward);
        if (walk.result.stuck or advance < 0.1 or advance > 0.85) return error.OrbiterBlockingFailed;
        self.blocked = true;
        log.info("tour: orbiter pass (submitted instance/light, cast, player blocked after {d:.4}m)", .{advance});
    }
};
