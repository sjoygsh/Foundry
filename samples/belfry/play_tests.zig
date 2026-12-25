//! The host's own path on the shipped tower with the shipped figures: a tick, a save and a load as
//! `host.zig` does them.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const nav = @import("nav");
const platform = @import("platform");
const scene = @import("scene");
const records = @import("game_records.zig");
const scripted = @import("scripted.zig");
const state = @import("state.zig");
const tower_play = @import("testdata/tower_play.zig");
const options = @import("belfry_test_options");
const Play = @import("play.zig").Play;
const testing = std.testing;
const gpa = testing.allocator;
const dt: f32 = 1.0 / 60.0;

const packages = [_]scene.save.Package{.{ .id = .fromString("belfry:content"), .name = "belfry:content", .version = 1 }};

const Tower = struct {
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    assets: asset.Registry,
    rigs: asset.Rigs,
    bytes: [2][]u8,
    meshes: nav.Meshes,

    fn init(self: *Tower) !void {
        self.os = try platform.os.Os.init(gpa, .{});
        self.schemas = .init(gpa, .default);
        self.store = .init(gpa, .default);
        self.meshes = .init(gpa, .{});
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.nav_mesh.registerAll(gpa, &self.schemas);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        self.bytes[0] = try self.os.readFile(gpa, options.core_package, 16 << 20);
        _ = try self.store.add(gpa, "foundry:core", self.bytes[0], &self.schemas, &diags);
        self.bytes[1] = try self.os.readFile(gpa, options.package, 16 << 20);
        const package = try self.store.add(gpa, "belfry:content", self.bytes[1], &self.schemas, &diags);
        self.assets = .init(gpa, self.os, &self.store, .{});
        try self.assets.mount(gpa, package, options.generated);
        try self.assets.registerLoader(gpa, asset.collisionMeshLoader());
        try self.assets.registerLoader(gpa, asset.skeletonLoader());
        try self.assets.registerLoader(gpa, asset.animationLoader());
        self.rigs = .init(gpa, &self.assets);
        const rules = records.Records.read(&self.store).rules orelse return error.NoRules;
        var recipe = try app.NavRecipe.read(gpa, &self.store, &self.assets, rules.navigation);
        defer recipe.deinit(gpa, &self.assets);
        _ = try self.meshes.add(try nav.buildWith(gpa, recipe.config, recipe.sources.items, recipe.features()));
    }
    fn deinit(self: *Tower) void {
        self.meshes.deinit(core.tasks.immediate);
        self.rigs.deinit();
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.os.deinit();
    }

    /// On its title, with its mesh given it as the host gives it: by a tick's input.
    fn start(self: *Tower) !*Play {
        const play = try gpa.create(Play);
        errdefer gpa.destroy(play);
        try play.init(gpa, &self.schemas, &self.rigs);
        play.game.meshes = &self.meshes;
        try play.refresh(&self.store, &self.assets, dt);
        try play.tick(.{ .navigation = 1 }, dt);
        try play.pose(dt);
        return play;
    }
    fn end(self: *Tower, play: *Play) void {
        play.deinit(&self.assets);
        gpa.destroy(play);
    }
};

/// The world whole, animators and all, without the rebuild a save makes.
fn worldBytes(play: *Play) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try play.game.world.saveWith(.{ .packages = &packages }, &out);
    return out.toOwnedSlice(gpa);
}

fn expectSame(a: *Play, b: *Play) !void {
    try testing.expectEqual(a.game.hashTick(), b.game.hashTick());
    const one = try worldBytes(a);
    defer gpa.free(one);
    const two = try worldBytes(b);
    defer gpa.free(two);
    try testing.expectEqualSlices(u8, one, two);
}

test "belfry play: whoever saved and whoever loaded are one run through the host's path, figures and all" {
    if (comptime !options.available) return error.SkipZigTest;
    var tower: Tower = undefined;
    try tower.init();
    defer tower.deinit();
    const saver = try tower.start();
    defer tower.end(saver);
    const loader = try tower.start();
    defer tower.end(loader);

    var driver: scripted.Driver = .init(&tower_play.caught);
    var loads: u32 = 0;
    var ticks: u32 = 0;
    while (!driver.done) : (ticks += 1) {
        // From a pause every other time, which is how a player saves.
        if (ticks % 29 == 17 and saver.phase() == .playing) {
            const paused = loads % 2 == 0;
            if (paused) for (0..3) |i| {
                try saver.tick(.{ .action = if (i == 0) .pause else .none }, dt);
                try saver.pose(dt);
            };
            var bytes: std.ArrayList(u8) = .empty;
            defer bytes.deinit(gpa);
            try saver.save(.{ .packages = &packages }, &bytes);
            const cuts = loader.cuts;
            try loader.load(bytes.items, null, .{});
            loads += 1;
            try testing.expectEqual(cuts +% 1, loader.cuts);
            try testing.expect(loader.before.keeper.feet.eql(loader.after.keeper.feet));
            // Whoever is loaded is there to be drawn before a tick has run.
            try testing.expect(loader.keeper.skin().len != 0);
            const there = loader.game.things();
            try testing.expect(scene.animation.animatorOf(&loader.game.world, there.keeper_entity) != null);
            for (0..loader.sexton_count) |slot| try testing.expect(scene.animation.animatorOf(&loader.game.world, there.sexton_entities[slot]) != null);
            try expectSame(saver, loader);
            if (paused) for ([_]*Play{ saver, loader }) |p| {
                try p.tick(.{ .action = .unpause }, dt);
                try p.pose(dt);
            };
        }
        const intent = driver.next(&saver.game);
        if (driver.done) break;
        try saver.tick(intent, dt);
        try saver.pose(dt);
        if (loads == 0) continue;
        try loader.tick(intent, dt);
        try loader.pose(dt);
        try expectSame(saver, loader);
    }
    try testing.expect(driver.succeeded());
    try testing.expect(loads > 5);
}

test "belfry play: a restart and a new game put everybody back, and a paused game's figures stand still" {
    if (comptime !options.available) return error.SkipZigTest;
    var tower: Tower = undefined;
    try tower.init();
    defer tower.deinit();
    const play = try tower.start();
    defer tower.end(play);
    try testing.expectEqual(state.Phase.title, play.phase());
    try play.tick(.{ .action = .play }, dt);
    try play.pose(dt);
    const start = play.after.keeper.feet;
    for (0..60) |_| {
        try play.tick(.{ .move = .init(0, 1) }, dt);
        try play.pose(dt);
    }
    try testing.expect(play.after.keeper.feet.sub(start).length() > 0.5);
    // Half way between two ticks is where a frame draws them.
    const half = play.view(0.5).feet;
    try testing.expect(half.sub(play.before.keeper.feet).length() < play.after.keeper.feet.sub(play.before.keeper.feet).length());

    try play.tick(.{ .action = .pause }, dt);
    const before = try worldBytes(play);
    defer gpa.free(before);
    for (0..5) |_| {
        try play.tick(.{}, dt);
        try play.pose(dt);
    }
    const after = try worldBytes(play);
    defer gpa.free(after);
    try testing.expectEqualSlices(u8, before, after);

    const cuts = play.cuts;
    try play.tick(.{ .action = .restart }, dt);
    try testing.expectEqual(cuts +% 1, play.cuts);
    try testing.expect(play.after.keeper.feet.sub(start).length() < 0.05);
    try testing.expect(play.before.keeper.feet.eql(play.after.keeper.feet));
}
