//! The sea: one runtime mesh (ADR-0063) at the tide's height, inside the tower and out.
//!
//! The water's height is the state's (`Rules.water`); the waves on it are not. They move by the
//! frame's own time and are small enough that nobody is wet or dry by them (I9).
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const render3d = @import("render3d");
const settings_mod = @import("settings.zig");
const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;
const Allocator = std.mem.Allocator;
const log = core.log.scoped(.belfry);

/// Vertices along each side. The sheet is rewritten every frame, so this is most of its cost.
pub const side = 64;
/// The part of the sheet's squares that lie within `calm_to`.
const near_share = 0.86;

pub const Settings = struct {
    material: core.ContentId,
    extent: f32,
    calm_from: f32,
    calm_to: f32,
    waves: settings_mod.List(Wave, 4),

    pub const Wave = struct { length: f32, heading: f32, height: f32, speed: f32 };
    pub fn valid(s: Settings) bool {
        for (s.waves.slice()) |w| if (w.length < 0.5 or w.length > 1000 or w.height < 0 or w.height > 2 or @abs(w.speed) > 100 or @abs(w.heading) > 100) return false;
        return s.calm_from >= 0 and s.calm_from < s.calm_to and s.calm_to < s.extent and s.extent <= 1000;
    }
};

/// The sheet's arrays, about y 0. They are kept, so that a frame allocates nothing.
pub const Sheet = struct {
    settings: Settings,
    /// Places along a side, the same for x and z: even near the tower, and wider to the horizon.
    along: [side]f32,
    calm: [side]f32,
    phases: [4]f32 = @splat(0),
    positions: []Vec3,
    normals: []Vec3,
    indices: []u32,
    streams: [2]asset.MeshStream = undefined,
    submeshes: [1]asset.Submesh = undefined,

    pub fn init(gpa: Allocator, settings: Settings) Allocator.Error!Sheet {
        const positions = try gpa.alloc(Vec3, side * side);
        errdefer gpa.free(positions);
        const normals = try gpa.alloc(Vec3, side * side);
        errdefer gpa.free(normals);
        const indices = try gpa.alloc(u32, (side - 1) * (side - 1) * 6);
        var self: Sheet = .{ .settings = settings, .along = undefined, .calm = undefined, .positions = positions, .normals = normals, .indices = indices };
        for (&self.along, &self.calm, 0..) |*at, *calm, i| {
            const u = 2 * @as(f32, @floatFromInt(i)) / (side - 1) - 1;
            const far = @max(0, @abs(u) - near_share) / (1 - near_share);
            const d = settings.calm_to * @min(@abs(u) / near_share, 1) + (settings.extent - settings.calm_to) * far * far;
            at.* = std.math.copysign(d, u);
            calm.* = 1 - std.math.clamp((d - settings.calm_from) / (settings.calm_to - settings.calm_from), 0, 1);
        }
        var n: usize = 0;
        for (0..side - 1) |row| for (0..side - 1) |col| {
            const a: u32 = @intCast(row * side + col);
            // Counter-clockwise from above (ADR-0048).
            for ([_]u32{ a, a + side, a + 1, a + 1, a + side, a + side + 1 }) |v| {
                indices[n] = v;
                n += 1;
            }
        };
        self.fill();
        return self;
    }
    pub fn deinit(self: *Sheet, gpa: Allocator) void {
        gpa.free(self.positions);
        gpa.free(self.normals);
        gpa.free(self.indices);
        self.* = undefined;
    }

    /// `dt` seconds on. Phases are kept within a turn, so an hour is as smooth as a minute.
    pub fn step(self: *Sheet, dt: f32) void {
        for (self.settings.waves.slice(), self.phases[0..self.settings.waves.len]) |w, *phase| {
            phase.* = @mod(phase.* + dt * w.speed * 2 * std.math.pi / w.length, 2 * std.math.pi);
        }
        self.fill();
    }

    /// A sum of sines. Each splits into a part of the column and one of the row, so that a sheet
    /// takes a sine a side and not one a vertex.
    fn fill(self: *Sheet) void {
        const waves = self.settings.waves.slice();
        var columns: [4][side][2]f32 = undefined;
        var rows: [4][side][2]f32 = undefined;
        var slopes: [4][2]f32 = undefined;
        for (waves, 0..) |w, k| {
            const turn = 2 * std.math.pi / w.length;
            slopes[k] = .{ turn * @cos(w.heading), -turn * @sin(w.heading) };
            for (self.along, &columns[k], &rows[k]) |at, *column, *row| {
                const a = slopes[k][0] * at;
                const b = slopes[k][1] * at - self.phases[k];
                column.* = .{ @sin(a), @cos(a) };
                row.* = .{ @sin(b), @cos(b) };
            }
        }
        for (self.along, self.calm, 0..) |z, calm_z, row| for (self.along, self.calm, 0..) |x, calm_x, col| {
            const calm = calm_x * calm_z;
            var y: f32 = 0;
            var dx: f32 = 0;
            var dz: f32 = 0;
            if (calm > 0) for (waves, 0..) |w, k| {
                const sa, const ca = columns[k][col];
                const sb, const cb = rows[k][row];
                y += w.height * (sa * cb + ca * sb);
                const steep = w.height * (ca * cb - sa * sb);
                dx += slopes[k][0] * steep;
                dz += slopes[k][1] * steep;
            };
            const at = row * side + col;
            self.positions[at] = .init(x, y * calm, z);
            self.normals[at] = Vec3.init(-dx * calm, 1, -dz * calm).normalize();
        };
    }

    /// Borrows these arrays.
    pub fn mesh(self: *Sheet) !asset.Mesh {
        self.streams = .{
            .{ .semantic = .position, .format = .float32x3, .bytes = std.mem.sliceAsBytes(self.positions) },
            .{ .semantic = .normal, .format = .float32x3, .bytes = std.mem.sliceAsBytes(self.normals) },
        };
        self.submeshes = .{.{ .first_index = 0, .index_count = @intCast(self.indices.len) }};
        return .{
            .vertex_count = @intCast(self.positions.len),
            .streams = &self.streams,
            .index_format = .uint32,
            .indices = std.mem.sliceAsBytes(self.indices),
            .submeshes = &self.submeshes,
            .bounds = try asset.Mesh.computeBounds(self.positions),
        };
    }
};

pub const Water = struct {
    renderer: *render3d.Renderer,
    content: *render3d.Content,
    /// Null when its record or its material will not do: the tide still rises, unseen.
    sheet: ?Sheet = null,
    mesh: render3d.MeshHandle = .none,
    material: render3d.MaterialHandle = .none,
    failures: u32 = 0,

    pub fn init(gpa: Allocator, renderer: *render3d.Renderer, content: *render3d.Content, store: *const data.Store) Allocator.Error!Water {
        var self: Water = .{ .renderer = renderer, .content = content };
        const settings = settings_mod.lookup(Settings, store, "belfry:water", .fromString("belfry:water.main")) catch {
            log.warn("belfry:water.main is missing or invalid; the sea is not drawn", .{});
            return self;
        };
        self.material = content.acquireMaterial(settings.material) catch |err| {
            log.warn("the sea's material {f} is not usable ({t}); the sea is not drawn", .{ settings.material, err });
            return self;
        };
        errdefer content.releaseMaterial(self.material);
        self.sheet = try .init(gpa, settings);
        errdefer self.sheet.?.deinit(gpa);
        self.mesh = make(renderer, &self.sheet.?) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            log.warn("the sea has no mesh ({t}) and is not drawn", .{err});
            return self;
        };
        return self;
    }
    fn make(renderer: *render3d.Renderer, sheet: *Sheet) !render3d.MeshHandle {
        return renderer.createMesh(try sheet.mesh(), "belfry sea");
    }

    /// The sea again from its records, its waves going on from where they were. One the records can no longer make
    /// leaves the one there is.
    pub fn contentChanged(self: *Water, gpa: Allocator, store: *const data.Store) Allocator.Error!void {
        var fresh: Water = try .init(gpa, self.renderer, self.content, store);
        if (fresh.mesh.isNone() and !self.mesh.isNone()) return fresh.deinit(gpa);
        if (self.sheet) |*old| if (fresh.sheet) |*new| {
            new.phases = old.phases;
        };
        fresh.failures = self.failures;
        self.deinit(gpa);
        self.* = fresh;
    }

    pub fn deinit(self: *Water, gpa: Allocator) void {
        if (!self.mesh.isNone()) self.renderer.destroyMesh(self.mesh);
        if (!self.material.isNone()) self.content.releaseMaterial(self.material);
        if (self.sheet) |*sheet| sheet.deinit(gpa);
        self.* = undefined;
    }

    /// Outside the frame's window. A refused write leaves last frame's waves.
    pub fn update(self: *Water, dt: f32) void {
        if (self.mesh.isNone() or dt <= 0) return;
        const sheet = &self.sheet.?;
        sheet.step(dt);
        const mesh = sheet.mesh() catch return;
        self.renderer.updateMesh(self.mesh, mesh, "belfry sea") catch |err| {
            if (self.failures == 0) log.warn("the sea did not move ({t})", .{err});
            self.failures += 1;
        };
    }

    /// Inside it, with the water's height.
    pub fn draw(self: *const Water, height: f32) !void {
        if (self.mesh.isNone()) return;
        try self.renderer.drawMesh(.{ .mesh = self.mesh, .material = self.material, .world = Mat4.translation(.init(0, height, 0)) });
    }
};

test "belfry: the sea is small waves about its height, calm at its edge, facing up, the same after an hour" {
    const t = std.testing;
    var settings: Settings = .{ .material = .none, .extent = 110, .calm_from = 18, .calm_to = 34, .waves = .{ .len = 2 } };
    settings.waves.items[0] = .{ .length = 6, .heading = 0.5, .height = 0.04, .speed = 1.5 };
    settings.waves.items[1] = .{ .length = 3, .heading = 2, .height = 0.02, .speed = 1 };
    try t.expect(settings.valid());
    var sheet = try Sheet.init(t.allocator, settings);
    defer sheet.deinit(t.allocator);
    for (0..100) |_| sheet.step(1.0 / 60.0);
    var tallest: f32 = 0;
    for (sheet.positions, sheet.normals) |p, n| {
        tallest = @max(tallest, @abs(p.y));
        try t.expect(@abs(p.y) <= 0.0601 and n.y > 0.99);
        if (@max(@abs(p.x), @abs(p.z)) >= 34) try t.expectEqual(@as(f32, 0), p.y);
    }
    try t.expect(tallest > 0.03);
    try t.expectApproxEqAbs(@as(f32, 110), sheet.positions[side * side - 1].x, 0.001);
    // Fine enough about the tower for its shortest wave.
    for (sheet.along[0 .. side - 1], sheet.along[1..]) |a, b| {
        try t.expect(b > a);
        if (@abs(a) < 18 and @abs(b) < 18) try t.expect(b - a < 3.0 / 2.0);
    }
    var i: usize = 0;
    while (i < sheet.indices.len) : (i += 3) {
        const a = sheet.positions[sheet.indices[i]];
        const n = sheet.positions[sheet.indices[i + 1]].sub(a).cross(sheet.positions[sheet.indices[i + 2]].sub(a));
        try t.expect(n.y > 0);
    }
    for (0..60) |_| sheet.step(60);
    for (sheet.phases) |phase| try t.expect(phase >= 0 and phase <= 2 * std.math.pi);
    // Every normal is its wave's, by the slope between neighbours.
    const mid = side / 2 * side + side / 2;
    const slope = (sheet.positions[mid + 1].y - sheet.positions[mid - 1].y) / (sheet.positions[mid + 1].x - sheet.positions[mid - 1].x);
    try t.expectApproxEqAbs(-slope, sheet.normals[mid].x / sheet.normals[mid].y, 0.02);
    settings.waves.items[0].length = 0;
    try t.expect(!settings.valid());
}
