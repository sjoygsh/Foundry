//! v10's 3D bodies, characters and queries (`docs/design/public-api-v10.md` §7).

const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const physics = @import("physics3d");

const b = @import("body_types.zig");
const calls_asset = @import("calls_asset.zig");
const calls_public3d = @import("calls_public3d.zig");
const d3 = @import("public3d_types.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Mod = types.Mod;
const Result = types.Result;
const failure = calls_public3d.failure;
const vec = calls_public3d.vec;
const max_hits = calls_public3d.max_hits;

comptime {
    // Positions cross as they are.
    std.debug.assert(@sizeOf(d3.Vec3) == @sizeOf(core.math.Vec3) and @alignOf(d3.Vec3) == @alignOf(core.math.Vec3));
}

/// Geometry the boundary put into the world for one body, and takes out again with it. Bodies of
/// one content shape share it: the world counts who names it, and refuses its removal until the last.
pub const Geometry = struct {
    hull: physics.HullHandle = .none,
    mesh: physics.MeshHandle = .none,
    /// What it counts for against `geometry_bytes`: a mesh from an array, and nothing else.
    bytes: u64 = 0,
    content: core.ContentId = .none,
    revision: u32 = 0,

    pub fn live(g: Geometry, w: *physics.World) bool {
        return w.hulls.get(g.hull) != null or w.meshes.get(g.mesh) != null;
    }

    /// Leaves it where another body still names it.
    pub fn release(g: Geometry, w: *physics.World, gpa: Allocator) void {
        if (!g.hull.isNone()) _ = w.removeHull(gpa, g.hull) catch {};
        if (!g.mesh.isNone()) _ = w.removeMesh(gpa, g.mesh) catch {};
    }

    fn shape(g: Geometry) physics.Shape {
        return if (g.hull.isNone()) .{ .mesh = g.mesh } else .{ .hull = g.hull };
    }
};

/// A compiled mesh in `w`, with its surfaces, its one-sided faces and its tree if it has one.
fn addCompiledMesh(gpa: Allocator, w: *physics.World, geometry: *const asset.CollisionMesh) physics.AddMeshError!physics.MeshHandle {
    const triangles = geometry.triangle_attributes.len;
    const surfaces = try gpa.alloc(u16, triangles);
    defer gpa.free(surfaces);
    const one_sided = try gpa.alloc(bool, triangles);
    defer gpa.free(one_sided);
    for (geometry.triangle_attributes, surfaces, one_sided) |attribute, *surface, *side| {
        surface.* = asset.collision_mesh.surfaceIndex(attribute) orelse physics.mesh.no_surface;
        side.* = asset.collision_mesh.oneSided(attribute);
    }
    var attributes: physics.MeshAttributes = .{ .surfaces = geometry.surfaces, .triangle_surfaces = surfaces, .one_sided = one_sided };
    const baked = geometry.tree() orelse return w.addMeshWith(gpa, geometry.positions, geometry.indices, attributes);
    // The file keeps one link a node, and an inner node's left child is the node after it.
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
    return w.addMeshWith(gpa, geometry.positions, geometry.indices, attributes);
}

fn oneSided(w: *physics.World, body: physics.BodyHandle, triangle: u32) types.Bool {
    if (triangle == physics.none_triangle) return 0;
    const mesh = switch ((w.body(body) orelse return 0).shape) {
        .mesh => |handle| w.meshes.get(handle) orelse return 0,
        else => return 0,
    };
    return types.boolOut(mesh.oneSided(triangle));
}

fn hitOut(w: *physics.World, hit: anytype, distance: f32, fraction: f32) b.Hit {
    return .{
        .triangle = hit.triangle,
        .distance = distance,
        .fraction = fraction,
        .point = @bitCast(hit.point),
        .normal = @bitCast(hit.normal),
        .surface_normal = @bitCast(hit.surface_normal),
        .started_inside = types.boolOut(hit.started_inside),
        .one_sided = oneSided(w, hit.body, hit.triangle),
        .body = .wrap(hit.body),
        .user = hit.user,
        .surface = hit.surface,
    };
}

pub fn Of(comptime H: type) type {
    return struct {
        const Owners = calls_public3d.Of(H);

        // -- bodies --------------------------------------------------------------------

        pub fn physics3dBodyCreateEx(self: Mod, desc: ?*const b.BodyDesc, out: ?*d3.Body3D) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const d = desc orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            const gpa = h.collision3d_allocator orelse return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (d.size != @sizeOf(b.BodyDesc) or d.reserved != 0) return .invalid_argument;
            const kind: physics.BodyKind = switch (d.kind) {
                0 => .static,
                1 => .kinematic,
                else => return .invalid_argument,
            };
            const pose = calls_public3d.pose(d.pose) orelse return .invalid_argument;
            if (!h.hasRoom(self, .bodies, 1)) return .limit;
            const slot = for (&h.bodies3d) |*entry| {
                if (entry.handle.isNone() or w.body(entry.handle.unwrap(physics.BodyHandle)) == null) break entry;
            } else return .limit;
            // The host may have taken the last body here away itself, and left its geometry.
            h.dropBody3d(slot);

            var geometry: Geometry = .{};
            const shape: physics.Shape = switch (d.shape.kind) {
                b.hull, b.mesh, b.content => blk: {
                    geometry = switch (shapeOf(h, w, gpa, self, d)) {
                        .refused => |result| return result,
                        .ok => |made| made,
                    };
                    break :blk geometry.shape();
                },
                else => blk: {
                    if (!plain(d) or !d.content.isNone()) return .invalid_argument;
                    break :blk calls_public3d.shape(d.shape) orelse return .invalid_argument;
                },
            };
            const handle = w.addBody(gpa, .{
                .shape = shape,
                .pose = pose,
                .kind = kind,
                .layer = d.layer,
                .mask = d.mask,
                .user = d.user,
                .scale = vec(d.scale),
                .surface = d.surface,
                .push = d.push,
            }) catch |err| {
                geometry.release(w, gpa);
                return failure(err);
            };
            slot.* = .{ .handle = .wrap(handle), .owner = self, .geometry = geometry };
            dst.* = slot.handle;
            return .ok;
        }

        /// No arrays given.
        fn plain(d: *const b.BodyDesc) bool {
            return d.positions == null and d.indices == null and d.position_count == 0 and d.index_count == 0;
        }

        const Made = union(enum) { refused: Result, ok: Geometry };

        /// The shapes that need geometry in the world.
        fn shapeOf(h: *H, w: *physics.World, gpa: Allocator, self: Mod, d: *const b.BodyDesc) Made {
            const s = d.shape;
            // A NaN is not zero either.
            if (!(s.radius == 0 and s.half_height == 0 and s.half_extents.x == 0 and s.half_extents.y == 0 and s.half_extents.z == 0))
                return .{ .refused = .invalid_argument };
            if (s.kind == b.content) {
                if (!plain(d) or d.content.isNone()) return .{ .refused = .invalid_argument };
                return compiled(h, w, gpa, d.content);
            }
            if (!d.content.isNone()) return .{ .refused = .invalid_argument };
            const given = d.positions orelse return .{ .refused = .invalid_argument };
            const positions: []const core.math.Vec3 = @ptrCast(given[0..d.position_count]);
            if (s.kind == b.hull) {
                if (d.indices != null or d.index_count != 0) return .{ .refused = .invalid_argument };
                if (d.position_count > b.max_hull_points) return .{ .refused = .limit };
                return .{ .ok = .{ .hull = w.addHull(gpa, positions) catch |err| return .{ .refused = failure(err) } } };
            }
            const indices = (d.indices orelse return .{ .refused = .invalid_argument })[0..d.index_count];
            const bytes = @as(u64, d.position_count) * @sizeOf(d3.Vec3) + @as(u64, d.index_count) * @sizeOf(u32);
            // Before any of it is read.
            if (!h.hasRoom(self, .geometry_bytes, bytes)) return .{ .refused = .limit };
            return .{ .ok = .{ .bytes = bytes, .mesh = w.addMesh(gpa, positions, indices) catch |err| return .{ .refused = failure(err) } } };
        }

        /// A `foundry:collision_hull` or `foundry:collision_mesh`, copied into the world once
        /// however many bodies have it. The asset is held only while it is copied.
        fn compiled(h: *H, w: *physics.World, gpa: Allocator, id: core.ContentId) Made {
            const engine = h.engine orelse return .{ .refused = .unavailable };
            const record = engine.store.lookup(id) orelse return .{ .refused = .not_found };
            const is_hull = record.schema.id.eql(asset.schemas.collision_hull.id);
            if (!is_hull and !record.schema.id.eql(asset.schemas.collision_mesh.id)) return .{ .refused = .invalid_argument };
            const loader = if (is_hull) asset.collisionHullLoader() else asset.collisionMeshLoader();
            const handle = engine.assets.acquire(engine.gpa, id) catch |err| return .{ .refused = calls_asset.acquireFailure(err) };
            defer engine.assets.release(handle);
            const loaded = engine.assets.getIfLoader(handle, loader) orelse return .{ .refused = .unavailable };
            const revision = engine.assets.revisionOf(handle) orelse 0;
            for (&h.bodies3d) |*entry| {
                const g = entry.geometry;
                if (g.content.eql(id) and g.revision == revision and g.live(w)) return .{ .ok = g };
            }
            var made: Geometry = .{ .content = id, .revision = revision };
            if (is_hull) {
                made.hull = w.addHull(gpa, asset.collision_hull.fromPayload(loaded.payload).points) catch |err| return .{ .refused = failure(err) };
            } else {
                made.mesh = addCompiledMesh(gpa, w, asset.collision_mesh.fromPayload(loaded.payload)) catch |err| return .{ .refused = failure(err) };
            }
            return .{ .ok = made };
        }

        pub fn physics3dBodyGetEx(body: d3.Body3D, out: ?*b.BodyDesc) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            const value = w.body(body.unwrap(physics.BodyHandle)) orelse return .invalid_handle;
            if (dst.size != @sizeOf(b.BodyDesc)) return .invalid_argument;
            var result: b.BodyDesc = .{
                .kind = switch (value.kind) {
                    .static => 0,
                    .kinematic => 1,
                },
                .pose = .{ .position = @bitCast(value.pose.position), .rotation = @bitCast(value.pose.rotation) },
                .scale = @bitCast(value.scale),
                .layer = value.layer,
                .mask = value.mask,
                .push = value.push,
                .user = value.user,
                .surface = value.surface,
            };
            switch (value.shape) {
                .hull => |handle| {
                    result.shape.kind = b.hull;
                    result.position_count = @intCast((w.hulls.get(handle) orelse return .internal).points.len);
                },
                .mesh => |handle| {
                    const mesh = w.meshes.get(handle) orelse return .internal;
                    result.shape.kind = b.mesh;
                    result.position_count = @intCast(mesh.positions.len);
                    result.index_count = @intCast(mesh.indices.len);
                },
                else => result.shape = calls_public3d.shapeOut(value.shape) orelse return .internal,
            }
            for (h.bodies3d) |entry| if (entry.handle.eql(body) and !entry.geometry.content.isNone()) {
                result.shape.kind = b.content;
                result.content = entry.geometry.content;
            };
            dst.* = result;
            return .ok;
        }

        pub fn physics3dBodySetScale(body: d3.Body3D, scale: d3.Vec3) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            const gpa = h.collision3d_allocator orelse return .unavailable;
            const status = Owners.bodyOwner(h, body);
            if (status != .ok) return status;
            _ = w.setScale(gpa, body.unwrap(physics.BodyHandle), vec(scale)) catch |err| return failure(err);
            return .ok;
        }

        pub fn physics3dBodySetPush(body: d3.Body3D, push: f32) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            const status = Owners.bodyOwner(h, body);
            if (status != .ok) return status;
            _ = w.setPush(body.unwrap(physics.BodyHandle), push) catch |err| return failure(err);
            return .ok;
        }

        pub fn physics3dBodyMove(body: d3.Body3D, to: ?*const d3.Pose3D, crushed: ?[*]d3.Character, capacity: u32, out: ?*b.BodyMove) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const target = to orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            if (capacity != 0 and crushed == null) return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            const gpa = h.collision3d_allocator orelse return .unavailable;
            const status = Owners.bodyOwner(h, body);
            if (status != .ok) return status;
            if (dst.size != @sizeOf(b.BodyMove)) return .invalid_argument;
            if (capacity > max_hits) return .limit;
            const pose = calls_public3d.pose(target.*) orelse return .invalid_argument;
            const scratch = gpa.alloc(physics.CharacterHandle, capacity) catch return .out_of_memory;
            defer gpa.free(scratch);
            const moved = (w.moveBody(gpa, body.unwrap(physics.BodyHandle), pose, scratch) catch |err| return failure(err)) orelse return .invalid_handle;
            for (scratch[0..moved.crushed.count], 0..) |character, i| crushed.?[i] = .wrap(character);
            dst.* = .{ .pushed = moved.pushed, .crushed = moved.crushed.count, .crushed_total = moved.crushed.total };
            return .ok;
        }

        // -- characters ----------------------------------------------------------------

        pub fn physics3dCharacterCreateEx(self: Mod, config: ?*const b.CharacterConfig, feet: d3.Vec3, user: u64, out: ?*d3.Character) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const given = config orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.collision3d == null) return .unavailable;
            const status = Owners.creator(h, self);
            if (status != .ok) return status;
            if (given.size != @sizeOf(b.CharacterConfig)) return .invalid_argument;
            if (!h.hasRoom(self, .characters, 1)) return .limit;
            return Owners.makeCharacter(self, &given.config, given.push, feet, user, out);
        }

        pub fn physics3dCharacterMoveEx(character: d3.Character, displacement: d3.Vec3, out: ?*b.CharacterMove) callconv(.c) Result {
            if (H.inFrame()) return .refused;
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            if (h.collision3d == null) return .unavailable;
            if (dst.size != @sizeOf(b.CharacterMove)) return .invalid_argument;
            var result: b.CharacterMove = .{};
            var moved: physics.CharacterMove = undefined;
            const status = Owners.moveCharacter(character, displacement, &result.move, &moved);
            if (status != .ok) return status;
            result.carried = @bitCast(moved.carried);
            result.carried_yaw = moved.carried_yaw;
            if (moved.ground) |ground| result.ground_surface = ground.surface;
            if (moved.pushed) |pushed| {
                result.pushed_body = .wrap(pushed.body);
                result.pushed_distance = pushed.distance;
            }
            dst.* = result;
            return .ok;
        }

        // -- queries -------------------------------------------------------------------

        const Asked = union(enum) {
            refused: Result,
            ok: struct { *physics.World, physics.Filter },
        };

        fn asked(f: *const d3.Filter3D) Asked {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const w = h.collision3d orelse return .{ .refused = .unavailable };
            const filter = calls_public3d.filter(f.*) orelse return .{ .refused = .invalid_argument };
            if (filter.ignore) |body| if (w.body(body) == null) return .{ .refused = .invalid_handle };
            return .{ .ok = .{ w, filter } };
        }

        pub fn physics3dRaycastEx(origin: d3.Vec3, direction: d3.Vec3, max_distance: f32, f: ?*const d3.Filter3D, out: ?*b.Hit, hit: ?*types.Bool) callconv(.c) Result {
            const given = f orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const found = hit orelse return .invalid_argument;
            const w, const filter = switch (asked(given)) {
                .refused => |result| return result,
                .ok => |ok| ok,
            };
            if (dst.size != @sizeOf(b.Hit)) return .invalid_argument;
            const result = w.raycast(vec(origin), vec(direction), max_distance, filter) catch |err| return failure(err);
            dst.* = if (result) |v| hitOut(w, v, v.distance, if (max_distance > 0) v.distance / max_distance else 0) else .{};
            found.* = types.boolOut(result != null);
            return .ok;
        }

        pub fn physics3dShapeCastEx(s: ?*const d3.Shape3D, from: ?*const d3.Pose3D, displacement: d3.Vec3, f: ?*const d3.Filter3D, out: ?*b.Hit, hit: ?*types.Bool) callconv(.c) Result {
            const start = from orelse return .invalid_argument;
            return cast(s, start, .{ .by = vec(displacement) }, f, out, hit);
        }

        pub fn physics3dShapeSweep(s: ?*const d3.Shape3D, from: ?*const d3.Pose3D, to: ?*const d3.Pose3D, f: ?*const d3.Filter3D, out: ?*b.Hit, hit: ?*types.Bool) callconv(.c) Result {
            const start = from orelse return .invalid_argument;
            const end = to orelse return .invalid_argument;
            return cast(s, start, .{ .to = end }, f, out, hit);
        }

        const Path = union(enum) { by: core.math.Vec3, to: *const d3.Pose3D };

        fn cast(s: ?*const d3.Shape3D, from: *const d3.Pose3D, path: Path, f: ?*const d3.Filter3D, out: ?*b.Hit, hit: ?*types.Bool) Result {
            const given_shape = s orelse return .invalid_argument;
            const given = f orelse return .invalid_argument;
            const dst = out orelse return .invalid_argument;
            const found = hit orelse return .invalid_argument;
            const w, const filter = switch (asked(given)) {
                .refused => |result| return result,
                .ok => |ok| ok,
            };
            if (dst.size != @sizeOf(b.Hit)) return .invalid_argument;
            const shape = calls_public3d.shape(given_shape.*) orelse return .invalid_argument;
            const start = calls_public3d.pose(from.*) orelse return .invalid_argument;
            var length: f32 = undefined;
            const result = switch (path) {
                .by => |by| blk: {
                    length = by.length();
                    break :blk w.shapeCast(shape, start, by, filter) catch |err| return failure(err);
                },
                .to => |to| blk: {
                    const end = calls_public3d.pose(to.*) orelse return .invalid_argument;
                    length = end.position.sub(start.position).length();
                    break :blk w.shapeSweep(shape, start, end, filter) catch |err| return failure(err);
                },
            };
            dst.* = if (result) |v| hitOut(w, v, v.fraction * length, v.fraction) else .{};
            found.* = types.boolOut(result != null);
            return .ok;
        }

        pub fn physics3dContacts(s: ?*const d3.Shape3D, at: ?*const d3.Pose3D, f: ?*const d3.Filter3D, out: ?[*]b.Contact, capacity: u32, count: ?*u32, total: ?*u32) callconv(.c) Result {
            const given_shape = s orelse return .invalid_argument;
            const given_pose = at orelse return .invalid_argument;
            const given = f orelse return .invalid_argument;
            const written = count orelse return .invalid_argument;
            const all = total orelse return .invalid_argument;
            if (capacity != 0 and out == null) return .invalid_argument;
            const w, const filter = switch (asked(given)) {
                .refused => |result| return result,
                .ok => |ok| ok,
            };
            const gpa = H.current().?.collision3d_allocator orelse return .unavailable;
            if (capacity > max_hits) return .limit;
            const shape = calls_public3d.shape(given_shape.*) orelse return .invalid_argument;
            const pose = calls_public3d.pose(given_pose.*) orelse return .invalid_argument;
            const scratch = gpa.alloc(physics.Contact, capacity) catch return .out_of_memory;
            defer gpa.free(scratch);
            const result = w.contacts(shape, pose, filter, scratch) catch |err| return failure(err);
            for (scratch[0..result.count], 0..) |v, i| out.?[i] = .{
                .body = .wrap(v.body),
                .user = v.user,
                .surface = v.surface,
                .point = @bitCast(v.point),
                .normal = @bitCast(v.normal),
                .depth = v.depth,
                .triangle = v.triangle,
                .one_sided = oneSided(w, v.body, v.triangle),
            };
            written.* = result.count;
            all.* = result.total;
            return .ok;
        }

        pub fn physics3dWorldUp(out: ?*d3.Vec3) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            dst.* = @bitCast(w.up);
            return .ok;
        }

        pub fn physics3dReport(out: ?*b.Report) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const w = h.collision3d orelse return .unavailable;
            // The game takes the counters when it likes, a frame at a time for one.
            if (H.inSystem()) return .refused;
            if (dst.size != @sizeOf(b.Report)) return .invalid_argument;
            const r = w.report();
            var result: b.Report = .{};
            inline for (@typeInfo(b.Report).@"struct".fields) |field| {
                if (comptime !std.mem.eql(u8, field.name, "size")) @field(result, field.name) = @field(r, field.name);
            }
            dst.* = result;
            return .ok;
        }
    };
}
