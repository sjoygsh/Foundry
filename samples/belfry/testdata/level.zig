//! `level.fdt` as a running game, with no file and no device: the records compiled in memory, the
//! solids as boxes, and the mesh built from those.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const nav = @import("nav");
const physics = @import("physics3d");
const game_mod = @import("../game.zig");
const Vec3 = core.math.Vec3;
const Allocator = std.mem.Allocator;

pub const dt: f32 = core.time.Timestep.fromHz(60).elapsedAt(1).toSecondsF32();
pub const schemas_source = @embedFile("../content/schemas.fdt");
pub const source = @embedFile("level.fdt");

fn box(low: [3]f32, high: [3]f32) physics.Body {
    const a = Vec3.init(low[0], low[1], low[2]);
    const b = Vec3.init(high[0], high[1], high[2]);
    return .{ .shape = .{ .box = .{ .half_extents = b.sub(a).scale(0.5) } }, .pose = .at(a.add(b).scale(0.5)) };
}

pub const solids = [_]physics.Body{
    box(.{ -10, -1, -10 }, .{ 10, 0, 6 }),
    // The hollow, a step down.
    box(.{ -10, -1.3, 6 }, .{ 10, -0.3, 10 }),
    box(.{ 5.4, 3.9, -2 }, .{ 9.5, 4.1, 2 }),
    // The wall that hides the sexton's round.
    box(.{ -4.2, 0, -10 }, .{ -3.8, 3, 0 }),
    box(.{ -10.5, -1, -10 }, .{ -10, 3, 10 }),
    box(.{ 10, -1, -10 }, .{ 10.5, 3, 10 }),
    box(.{ -10, -1, -10.5 }, .{ 10, 3, -10 }),
    box(.{ -10, -1.3, 10 }, .{ 10, 3, 10.5 }),
};

/// What any number of games of one level share. It does not move once made.
pub const Shared = struct {
    gpa: Allocator,
    schemas: data.Registry,
    diags: data.Diagnostics,
    store: data.Store,
    packages: std.ArrayList(std.ArrayList(u8)) = .empty,
    meshes: nav.Meshes,

    pub fn init(self: *Shared, gpa: Allocator, extra: []const u8) !void {
        self.* = .{ .gpa = gpa, .schemas = .init(gpa, .default), .diags = .init(gpa, .default), .store = .init(gpa, .default), .meshes = .init(gpa, .{}) };
        errdefer self.deinit();
        try self.add("belfry:content", &.{ schemas_source, source });
        // Another package's records, as a mod's are, over schemas it only names.
        if (extra.len != 0) try self.add("belfry:more", &.{ schemas_source, extra });
        var boxes: [solids.len]nav.BoxGeometry = undefined;
        var sources: [solids.len]nav.Source = undefined;
        for (solids, &boxes, &sources) |solid, *geometry, *out| {
            out.* = nav.boxSource(solid.shape.box.half_extents, .{ .position = solid.pose.position, .rotation = .identity }, geometry);
        }
        _ = try self.meshes.add(try nav.build(gpa, .{ .agent_radius = 0.35, .agent_height = 1.8, .agent_climb = 0.35, .agent_slope = 0.785398 }, &sources));
    }

    pub fn deinit(self: *Shared) void {
        self.meshes.deinit(core.tasks.immediate);
        self.store.deinit(self.gpa);
        self.schemas.deinit(self.gpa);
        self.diags.deinit(self.gpa);
        for (self.packages.items) |*p| p.deinit(self.gpa);
        self.packages.deinit(self.gpa);
    }

    fn add(self: *Shared, name: []const u8, sources: []const []const u8) !void {
        const gpa = self.gpa;
        var registry: data.Registry = .init(gpa, .default);
        defer registry.deinit(gpa);
        var package = try data.Package.init(gpa, name, 1, .default);
        defer package.deinit(gpa);
        errdefer self.complain();
        for (sources) |text| {
            var doc = try data.parser.parse(gpa, "level.fdt", text, .{ .namespace = "belfry" }, &self.diags);
            defer doc.deinit(gpa);
            try package.addDocument(gpa, &doc, &registry, &self.diags);
        }
        var bytes: std.ArrayList(u8) = .empty;
        errdefer bytes.deinit(gpa);
        try data.fpk.write(gpa, &package, &registry, &bytes);
        _ = try self.store.add(gpa, name, bytes.items, &self.schemas, &self.diags);
        try self.packages.append(gpa, bytes);
    }

    fn complain(self: *Shared) void {
        var buffer: [2048]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        self.diags.render(&writer) catch {};
        std.log.warn("{s}", .{writer.buffered()});
    }

    /// A game on its title, with the mesh adopted as its host's first input would.
    pub fn game(self: *Shared, out: *game_mod.Game) !void {
        // Its components' schemas go in a registry the store also reads, as a host's do.
        out.* = try .init(self.gpa, &self.schemas);
        errdefer out.deinit(null);
        out.solids = &solids;
        out.meshes = &self.meshes;
        try out.refresh(&self.store, null, dt);
        out.adopt(1);
    }

    pub fn end(_: *Shared, game_: *game_mod.Game) void {
        game_.deinit(null);
    }
};
