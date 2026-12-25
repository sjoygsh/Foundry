//! The sextons' and crabs' navigation mesh, built from the tower's collision on the background pool.
//!
//! **A mesh reaches a tick only as an input** (ADR-0061's decision 4, ADR-0070): `takeOwed` gives an
//! arrival's number to one tick's `Intent`, and the game adopts it there. A game is started, and a save
//! loaded, only once `settled`: so no tick of play runs without its first mesh, however late it came.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const nav = @import("nav");
const log = core.log.scoped(.belfry);

pub const Navigation = struct {
    gpa: std.mem.Allocator,
    /// Every mesh of a run, since a twin replaying it may read any of them.
    meshes: nav.Meshes,
    owed: u32 = 0,
    /// The first has arrived, or never will.
    ready: bool = false,

    pub fn init(gpa: std.mem.Allocator) Navigation {
        return .{ .gpa = gpa, .meshes = .init(gpa, .{}) };
    }
    /// Waits for a build under way. After the game that reads its meshes.
    pub fn deinit(self: *Navigation, tasks: core.Tasks) void {
        self.meshes.deinit(tasks);
        self.* = undefined;
    }

    /// At the start, and again when content changes. Without a mesh the sextons stand where they are.
    pub fn request(self: *Navigation, tasks: core.Tasks, store: *const data.Store, assets: *asset.Registry, id: core.ContentId) void {
        self.start(tasks, store, assets, id) catch |err| {
            log.warn("navigation: no build of {f} ({t})", .{ id, err });
            self.ready = true;
        };
    }
    fn start(self: *Navigation, tasks: core.Tasks, store: *const data.Store, assets: *asset.Registry, id: core.ContentId) !void {
        var recipe = try app.NavRecipe.read(self.gpa, store, assets, id);
        defer recipe.deinit(self.gpa, assets);
        self.meshes.markDirty();
        try self.meshes.start(tasks, recipe.config, recipe.sources.items, recipe.features());
    }

    /// Once a frame, between ticks.
    pub fn pump(self: *Navigation) void {
        switch (self.meshes.pump() orelse return) {
            .failed => |err| log.warn("navigation: the build failed ({t})", .{err}),
            .generation => |generation| {
                const mesh = self.meshes.get(generation).?;
                log.info("navigation: mesh {d} has {d} polygons", .{ generation, mesh.polygons.len });
                self.owed = generation;
            },
        }
        self.ready = true;
    }

    pub fn takeOwed(self: *Navigation) u32 {
        defer self.owed = 0;
        return self.owed;
    }

    /// The first mesh is in the game, or there is none to wait for.
    pub fn settled(self: *const Navigation) bool {
        return self.ready and self.owed == 0;
    }
};
