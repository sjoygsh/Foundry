//! The game on the tower an install ships: its compiled records, collision and navigation, and each
//! ending by a script.
const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const nav = @import("nav");
const platform = @import("platform");
const game_mod = @import("game.zig");
const game_tests = @import("game_tests.zig");
const records = @import("game_records.zig");
const level = @import("testdata/level.zig");
const play = @import("testdata/tower_play.zig");
const options = @import("belfry_test_options");
const Game = game_mod.Game;
const testing = std.testing;
const gpa = testing.allocator;

const Tower = struct {
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    assets: asset.Registry,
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
        const rules = records.Records.read(&self.store).rules orelse return error.NoRules;
        var recipe = try app.NavRecipe.read(gpa, &self.store, &self.assets, rules.navigation);
        defer recipe.deinit(gpa, &self.assets);
        _ = try self.meshes.add(try nav.buildWith(gpa, recipe.config, recipe.sources.items, recipe.features()));
    }

    fn deinit(self: *Tower) void {
        self.meshes.deinit(core.tasks.immediate);
        self.assets.deinit(gpa);
        self.store.deinit(gpa);
        self.schemas.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.os.deinit();
    }

    pub fn game(self: *Tower, out: *Game) !void {
        out.* = try .init(gpa, &self.schemas);
        errdefer out.deinit(&self.assets);
        out.meshes = &self.meshes;
        try out.refresh(&self.store, &self.assets, level.dt);
        try testing.expect(!out.level[0].body.isNone());
        out.adopt(1);
    }
    pub fn end(self: *Tower, game_: *Game) void {
        game_.deinit(&self.assets);
    }
};

fn endsIn(script: *const @import("scripted.zig").Script, wanted: game_mod.Phase, save_every: usize) !game_tests.Seen {
    if (comptime !options.available) return error.SkipZigTest;
    var tower: Tower = undefined;
    try tower.init();
    defer tower.deinit();
    var game: Game = undefined;
    try tower.game(&game);
    defer tower.end(&game);
    try testing.expectEqual(@as(usize, 4), game.records.lifts.items[0].stops.len);
    var run = try game_tests.record(&game, script);
    defer run.deinit();
    try testing.expectEqual(wanted, game.phase());
    var twin: Game = undefined;
    try tower.game(&twin);
    defer tower.end(&twin);
    for (run.intents.items, run.hashes.items) |intent, hash| {
        try twin.step(intent, level.dt);
        try testing.expectEqual(hash, twin.hashTick());
    }
    var seen: game_tests.Seen = .{};
    if (save_every != 0) try game_tests.savesAlong(&tower, script, save_every, &seen);
    return seen;
}

test "belfry tower: the bell is rung, by the mussels, a ladder and the lift, and saves along the way agree" {
    const seen = try endsIn(&play.won, .won, 97);
    try testing.expect(seen.wall > 0 and seen.ladder > 0 and seen.lift > 0 and seen.carry > 0 and seen.ring > 0);
}
test "belfry tower: whoever waits inside the door is caught, and saves in the chase agree" {
    const seen = try endsIn(&play.caught, .caught, 5);
    try testing.expect(seen.chase > 0);
}
test "belfry tower: whoever waits in the yard is drowned" {
    _ = try endsIn(&play.drowned, .drowned, 0);
}
