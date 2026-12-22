//! v10's navigation meshes, paths and crowds (`docs/design/public-api-v10.md` §7). What they keep is
//! `navigation.zig`'s; this validates and answers.

const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const nav = @import("nav");

const calls_policy = @import("calls_policy.zig");
const calls_public3d = @import("calls_public3d.zig");
const d3 = @import("public3d_types.zig");
const n = @import("nav_types.zig");
const navigation = @import("navigation.zig");
const types = @import("types.zig");
const work_types = @import("work_types.zig");

const ContentId = types.ContentId;
const Mod = types.Mod;
const Navigation = navigation.Navigation;
const Result = types.Result;
const vec = calls_public3d.vec;

fn inWorld(p: core.math.Vec3) bool {
    const m = nav.max_coordinate;
    return p.isFinite() and @abs(p.x) <= m and @abs(p.y) <= m and @abs(p.z) <= m;
}

fn extentValid(e: core.math.Vec3) bool {
    return e.isFinite() and e.x >= 0 and e.y >= 0 and e.z >= 0;
}

pub fn Of(comptime H: type) type {
    return struct {
        // -- meshes --------------------------------------------------------------------

        pub fn navMeshBuild(self: Mod, recipe: ContentId, boxes: ?[*]const n.Box, count: u32, after_ticks: u32, out: ?*n.Mesh) callconv(.c) Result {
            // How many frames there are to a tick is the machine's, so a frame may not decide which
            // tick a mesh arrives on.
            if (after_ticks != 0 and H.inFrame()) return .refused;
            const dst = out orelse return .invalid_argument;
            if (boxes == null and count != 0) return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            const tasks = h.tasks orelse return .unavailable;
            const gpa = h.tasks_allocator orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (recipe.isNone()) return .invalid_argument;
            if (count > n.max_boxes) return .limit;
            if (!h.hasRoom(self, .nav_meshes, 1)) return .limit;

            const geometry = gpa.alloc(nav.BoxGeometry, count) catch return .out_of_memory;
            defer gpa.free(geometry);
            var read = app.NavRecipe.read(engine.gpa, &engine.store, &engine.assets, recipe) catch |err| return switch (err) {
                error.MissingRecipe => .not_found,
                error.WrongKind, error.InvalidRecipe => .invalid_argument,
                error.OutOfMemory => .out_of_memory,
            };
            defer read.deinit(engine.gpa, &engine.assets);
            for (geometry, 0..) |*into, i| {
                const box = boxes.?[i];
                const half = vec(box.half_extents);
                const pose = calls_public3d.pose(box.pose) orelse return .invalid_argument;
                if (!inWorld(half) or half.x <= 0 or half.y <= 0 or half.z <= 0 or !inWorld(pose.position)) return .invalid_argument;
                read.append(engine.gpa, nav.boxSource(half, .{ .position = pose.position, .rotation = pose.rotation }, into)) catch return .out_of_memory;
            }
            const due = if (after_ticks == 0) 0 else h.work.ticks + after_ticks;
            dst.* = .{ .bits = h.navigation.startMesh(gpa, tasks, self, due, &read) catch |err| return switch (err) {
                error.Limit => .limit,
                error.OutOfMemory => .out_of_memory,
            } };
            return .ok;
        }

        pub fn navMeshState(mesh: n.Mesh, out: ?*n.MeshState) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            const slot = switch (myMesh(h, mesh)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (dst.size != @sizeOf(n.MeshState)) return .invalid_argument;
            var answer: n.MeshState = .{
                .state = switch (slot.state) {
                    .pending => work_types.pending,
                    .succeeded => work_types.succeeded,
                    .failed => work_types.failed,
                },
                .result = @intFromEnum(slot.result),
                .sources = slot.sources,
                .sources_omitted = slot.omitted,
            };
            if (slot.state == .succeeded) {
                answer.polygons = @intCast(slot.mesh.polygons.len);
                answer.islands = slot.mesh.islands;
                answer.links = @intCast(slot.mesh.links.len);
                answer.links_unattached = slot.mesh.links_unattached;
                answer.regions_skipped = slot.mesh.skipped;
            }
            dst.* = answer;
            return .ok;
        }

        pub fn navMeshDestroy(mesh: n.Mesh) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const gpa = h.tasks_allocator orelse return .unavailable;
            const slot = switch (myMesh(h, mesh)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (slot.due != 0 and H.inFrame()) return .refused;
            if (h.navigation.walkedOn(slot)) return .refused;
            Navigation.destroyMesh(gpa, slot);
            return .ok;
        }

        // -- asking --------------------------------------------------------------------

        pub fn navLocate(mesh: n.Mesh, point: d3.Vec3, extent: d3.Vec3, out: ?*n.Location) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            const slot = switch (builtMesh(h, mesh)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (dst.size != @sizeOf(n.Location)) return .invalid_argument;
            if (!vec(point).isFinite() or !extentValid(vec(extent))) return .invalid_argument;
            const found = slot.mesh.locate(vec(point), vec(extent)) orelse return .not_found;
            dst.* = .{ .polygon = found.polygon, .point = @bitCast(found.point), .area = slot.areaOf(found.polygon) };
            return .ok;
        }

        pub fn navPath(mesh: n.Mesh, desc: ?*const n.PathDesc, corners: ?[*]n.Corner, capacity: u32, out: ?*n.Path) callconv(.c) Result {
            const d = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            if (corners == null and capacity != 0) return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const gpa = h.tasks_allocator orelse return .unavailable;
            const slot = switch (builtMesh(h, mesh)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (d.size != @sizeOf(n.PathDesc) or dst.size != @sizeOf(n.Path)) return .invalid_argument;
            if (!vec(d.from).isFinite() or !vec(d.to).isFinite() or !extentValid(vec(d.extent))) return .invalid_argument;
            var costs: navigation.Costs = .{};
            const read = readFilter(h, &d.filter, &costs);
            if (read != .ok) return read;
            const from = slot.mesh.locate(vec(d.from), vec(d.extent)) orelse return .not_found;
            const to = slot.mesh.locate(vec(d.to), vec(d.extent)) orelse return .not_found;
            const scratch = h.navigation.scratchFor(gpa) catch return .out_of_memory;
            const filter = costs.filter(slot);
            const path = scratch.query.find(&slot.mesh, &filter, from, to, scratch.steps);
            const pulled = nav.corners(&slot.mesh, scratch.steps[0..path.count], from.point, path.end, scratch.corners);
            const written = @min(pulled.len, capacity);
            for (pulled[0..written], 0..) |corner, i| {
                var given: n.Corner = .{ .point = @bitCast(corner.point) };
                if (corner.link != nav.none_link) {
                    const link = &slot.mesh.links[corner.link];
                    given.by = @as(u32, @intFromEnum(link.kind)) + 1;
                    given.land = @bitCast(if (corner.reversed) link.from else link.to);
                    given.arc = link.arc;
                }
                corners.?[i] = given;
            }
            dst.* = .{ .count = @intCast(written), .total = @intCast(pulled.len), .complete = types.boolOut(path.complete), .end = @bitCast(path.end) };
            return .ok;
        }

        // -- crowds --------------------------------------------------------------------

        pub fn navCrowdCreate(self: Mod, mesh: n.Mesh, desc: ?*const n.CrowdDesc, out: ?*n.Crowd) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const d = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const gpa = h.tasks_allocator orelse return .unavailable;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (d.size != @sizeOf(n.CrowdDesc)) return .invalid_argument;
            const slot = switch (tickMesh(h, mesh)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (!h.hasRoom(self, .crowds, 1) or !h.hasRoom(self, .agents, d.max_agents)) return .limit;
            dst.* = .{ .bits = h.navigation.createCrowd(gpa, self, slot, .{
                .max_agents = d.max_agents,
                .max_searches_per_step = d.max_searches_per_step,
                .max_nodes = d.max_nodes,
                .blocked_ticks = d.blocked_ticks,
                .horizon = d.horizon,
            }) catch |err| return switch (err) {
                error.Limit => .limit,
                error.Invalid => .invalid_argument,
                error.OutOfMemory => .out_of_memory,
            } };
            return .ok;
        }

        pub fn navCrowdDestroy(crowd: n.Crowd) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const h = H.current() orelse return .unavailable;
            const gpa = h.tasks_allocator orelse return .unavailable;
            switch (myCrowd(h, crowd)) {
                .slot => |slot| Navigation.destroyCrowd(gpa, slot),
                .refused => |result| return result,
            }
            return .ok;
        }

        pub fn navCrowdSetMesh(crowd: n.Crowd, mesh: n.Mesh) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            const slot = switch (myCrowd(h, crowd)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            switch (tickMesh(h, mesh)) {
                .slot => |onto| h.navigation.setMesh(slot, onto),
                .refused => |result| return result,
            }
            return .ok;
        }

        pub fn navCrowdAdd(crowd: n.Crowd, desc: ?*const n.AgentDesc, feet: d3.Vec3, out: ?*n.Agent) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const d = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            const slot = switch (myCrowd(h, crowd)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (d.size != @sizeOf(n.AgentDesc)) return .invalid_argument;
            var costs: navigation.Costs = .{};
            const read = readFilter(h, &d.filter, &costs);
            if (read != .ok) return read;
            const agent = slot.crowd.add(.{
                .radius = d.radius,
                .height = d.height,
                .speed = d.speed,
                .acceleration = d.acceleration,
                .arrival_radius = d.arrival_radius,
                .replan_ticks = d.replan_ticks,
                .target_extent = vec(d.target_extent),
                .filter = costs.filter(&h.navigation.meshes[slot.mesh]),
            }, vec(feet)) catch |err| return switch (err) {
                error.Full => .limit,
                error.InvalidAgent, error.InvalidPose => .invalid_argument,
            };
            slot.costs[agent.index] = costs;
            dst.* = .wrap(agent);
            return .ok;
        }

        pub fn navCrowdRemove(crowd: n.Crowd, agent: n.Agent) callconv(.c) Result {
            const found = changing(crowd, agent);
            if (found.result == .ok) _ = found.crowd.remove(found.agent);
            return found.result;
        }

        pub fn navCrowdSetTarget(crowd: n.Crowd, agent: n.Agent, point: d3.Vec3) callconv(.c) Result {
            const found = changing(crowd, agent);
            if (found.result != .ok) return found.result;
            return if (found.crowd.setTarget(found.agent, vec(point))) .ok else .invalid_argument;
        }

        pub fn navCrowdClearTarget(crowd: n.Crowd, agent: n.Agent) callconv(.c) Result {
            const found = changing(crowd, agent);
            if (found.result == .ok) _ = found.crowd.clearTarget(found.agent);
            return found.result;
        }

        pub fn navCrowdSetSpeed(crowd: n.Crowd, agent: n.Agent, speed: f32) callconv(.c) Result {
            const found = changing(crowd, agent);
            if (found.result != .ok) return found.result;
            return if (found.crowd.setSpeed(found.agent, speed)) .ok else .invalid_argument;
        }

        pub fn navCrowdSetAreaCost(crowd: n.Crowd, agent: n.Agent, area: ContentId, scale: f32) callconv(.c) Result {
            const found = changing(crowd, agent);
            if (found.result != .ok) return found.result;
            const h = H.current().?;
            const known = areaKnown(h, area, scale);
            if (known != .ok) return known;
            const costs = &found.slot.costs[found.agent.index];
            if (!costs.set(area, scale)) return .limit;
            _ = found.crowd.setFilter(found.agent, costs.filter(&h.navigation.meshes[found.slot.mesh]));
            return .ok;
        }

        pub fn navCrowdPlace(crowd: n.Crowd, agent: n.Agent, feet: d3.Vec3) callconv(.c) Result {
            const found = changing(crowd, agent);
            if (found.result != .ok) return found.result;
            if (!vec(feet).isFinite()) return .invalid_argument;
            found.crowd.place(found.agent, vec(feet));
            return .ok;
        }

        pub fn navCrowdStep(crowd: n.Crowd, dt: f32) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            const slot = switch (myCrowd(h, crowd)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (!(dt > 0 and dt <= 1)) return .invalid_argument;
            slot.crowd.step(dt);
            return .ok;
        }

        pub fn navCrowdWish(crowd: n.Crowd, agent: n.Agent, out: ?*n.Wish) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const found = agentOf(crowd, agent);
            if (found.result != .ok) return found.result;
            if (dst.size != @sizeOf(n.Wish)) return .invalid_argument;
            const wish = found.crowd.wish(found.agent).?;
            const view = found.crowd.agent(found.agent).?;
            dst.* = .{
                .state = @intFromEnum(view.state),
                .displacement = @bitCast(wish.displacement),
                .on_link = types.boolOut(wish.on_link),
                .complete = types.boolOut(view.complete),
                .position = @bitCast(view.position),
                .velocity = @bitCast(view.velocity),
                .link_t = view.link_t,
            };
            return .ok;
        }

        pub fn navCrowdReport(crowd: n.Crowd, out: ?*n.CrowdReport) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.tasks == null) return .unavailable;
            const slot = switch (myCrowd(h, crowd)) {
                .slot => |s| s,
                .refused => |result| return result,
            };
            if (dst.size != @sizeOf(n.CrowdReport)) return .invalid_argument;
            var report: nav.Report = .{};
            report.readCrowd(&slot.crowd);
            dst.* = .{
                .agents = report.agents,
                .agents_in = report.agents_in,
                .searches_last_step = report.searches_this_tick,
                .searches_most = report.searches_most,
                .searches_total = report.searches_total,
            };
            return .ok;
        }

        // -- who and what --------------------------------------------------------------

        const MeshOr = union(enum) { slot: *navigation.MeshSlot, refused: Result };
        const CrowdOr = union(enum) { slot: *navigation.CrowdSlot, refused: Result };

        fn mine(h: *H, owner: Mod) bool {
            return (h.caller() orelse Mod.none).eql(owner);
        }

        /// The mesh a handle names, brought up to date, if whoever is running built it and may look
        /// at it from here.
        fn myMesh(h: *H, mesh: n.Mesh) MeshOr {
            const slot = h.navigation.meshSlot(mesh.bits) orelse return .{ .refused = .invalid_handle };
            if (!mine(h, slot.owner)) return .{ .refused = .refused };
            if (slot.due == 0 and H.inSystem()) return .{ .refused = .refused };
            Navigation.refresh(h, slot);
            return .{ .slot = slot };
        }

        fn builtMesh(h: *H, mesh: n.Mesh) MeshOr {
            const found = myMesh(h, mesh);
            return if (found == .slot and found.slot.state != .succeeded) .{ .refused = .refused } else found;
        }

        /// One a crowd may walk on: built, and for a tick.
        fn tickMesh(h: *H, mesh: n.Mesh) MeshOr {
            const found = builtMesh(h, mesh);
            return if (found == .slot and found.slot.due == 0) .{ .refused = .refused } else found;
        }

        fn myCrowd(h: *H, crowd: n.Crowd) CrowdOr {
            const slot = h.navigation.crowdSlot(crowd.bits) orelse return .{ .refused = .invalid_handle };
            return if (mine(h, slot.owner)) .{ .slot = slot } else .{ .refused = .refused };
        }

        const Found = struct {
            result: Result,
            slot: *navigation.CrowdSlot = undefined,
            crowd: *nav.Crowd = undefined,
            agent: nav.AgentHandle = .none,
        };

        fn agentOf(crowd: n.Crowd, agent: n.Agent) Found {
            const h = H.current() orelse return .{ .result = .unavailable };
            if (h.tasks == null) return .{ .result = .unavailable };
            const slot = switch (myCrowd(h, crowd)) {
                .slot => |s| s,
                .refused => |result| return .{ .result = result },
            };
            const handle = agent.unwrap(nav.AgentHandle);
            if (slot.crowd.agent(handle) == null) return .{ .result = .invalid_handle };
            return .{ .result = .ok, .slot = slot, .crowd = &slot.crowd, .agent = handle };
        }

        fn changing(crowd: n.Crowd, agent: n.Agent) Found {
            return if (H.inFrame()) .{ .result = .refused } else agentOf(crowd, agent);
        }

        /// A `foundry:nav_area`, or zero for floor no volume marks, at a scale a search can use.
        fn areaKnown(h: *H, area: ContentId, scale: f32) Result {
            if (!std.math.isFinite(scale) or (scale != 0 and scale < 1)) return .invalid_argument;
            if (area.isNone()) return .ok;
            const engine = h.engine orelse return .unavailable;
            const record = engine.store.lookup(area) orelse return .not_found;
            return if (record.schema.id.eql(asset.nav_mesh.nav_area.id)) .ok else .invalid_argument;
        }

        fn readFilter(h: *H, given: *const n.Filter, costs: *navigation.Costs) Result {
            if (given.areas == null and given.area_count != 0) return .invalid_argument;
            if (given.area_count > n.max_areas) return .limit;
            const kinds: u32 = 1 << n.jump | 1 << n.drop | 1 << n.ladder;
            if (given.excluded_links & ~kinds != 0) return .invalid_argument;
            // `nav` counts kinds from zero, where this counts from one.
            costs.excluded_links = @intCast(given.excluded_links >> 1);
            for (0..given.area_count) |i| {
                const entry = given.areas.?[i];
                if (entry.reserved != 0) return .invalid_argument;
                const known = areaKnown(h, entry.area, entry.scale);
                if (known != .ok) return known;
                _ = costs.set(entry.area, entry.scale);
            }
            return .ok;
        }
    };
}
