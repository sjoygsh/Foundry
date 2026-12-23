//! M49 Step 4's exit (`docs/design/lua-3d.md` §8): a package of three files and a library, compiled,
//! resolved and loaded as a game loads them, runs; and editing any one of them replaces it whole or
//! not at all.

const std = @import("std");
const core = @import("core");
const script = @import("script");
const bindings = @import("script_bindings.zig");

const testing = std.testing;
const gpa = testing.allocator;

const package =
    \\foundry:mod demo:mod {
    \\    name "Of several files"
    \\    version 1
    \\    license "Apache-2.0"
    \\    requires [ { id foundry:core } { id lib:content } ]
    \\}
    \\@schema demo:position { x f32  y f32 }
    \\foundry:script demo:scripts.main { source "scripts/main.lua"  language "lua-5.5" }
    \\foundry:script demo:scripts.plan { source "scripts/plan.lua"  language "lua-5.5" }
    \\foundry:script demo:scripts.rest { source "scripts/rest.lua"  language "lua-5.5" }
;
const library =
    \\foundry:mod lib:content {
    \\    name "A library"
    \\    version 1
    \\    license "Apache-2.0"
    \\}
    \\foundry:script lib:scripts.count { source "count.lua"  language "lua-5.5" }
;

/// Each tick spawns as many as the plan says and removes as many as the rest says, so the world
/// shows which version of which file ran.
const main =
    \\local plan = foundry.import("demo:scripts.plan")
    \\local rest = foundry.import("demo:scripts.rest")
    \\return { state_version = 1, init = function() return { mine = {}, n = 0 } end,
    \\    update = function(state)
    \\        for i = 1, plan.many() do state.n = state.n + 1 state.mine[state.n] = foundry.world_create_entity() end
    \\        for i = 1, rest.many() do foundry.world_destroy_entity(state.mine[state.n]) state.mine[state.n] = nil state.n = state.n - 1 end
    \\    end }
;

const Game = struct {
    fixture: bindings.Fixture,
    manager: script.Manager,
    slot: *script.Slot,
    tick: u64,

    fn init(self: *Game) !void {
        self.tick = 0;
        try self.fixture.initWith(gpa, .{
            .package = package,
            .files = &.{
                .{ "scripts/main.lua", main },
                .{ "scripts/plan.lua", "local count = foundry.import('lib:scripts.count') return { many = function() return 1 + count end }" },
                .{ "scripts/rest.lua", "local count = foundry.import('lib:scripts.count') return { many = function() return count end }" },
            },
            .library = library,
            .library_files = &.{.{ "count.lua", "return 0" }},
        });
        errdefer self.fixture.deinit();
        self.manager = try script.Manager.init(gpa, bindings.getApi, .{});
        errdefer self.manager.deinit();
        var descriptor = self.fixture.descriptor();
        descriptor.binding = 3;
        self.slot = try self.manager.add(descriptor);
        self.manager.activateAll();
    }

    fn deinit(self: *Game) void {
        self.manager.deinit();
        self.fixture.deinit();
    }

    /// One tick, which leaves the world with this many entities.
    fn expect(self: *Game, count: usize) !void {
        self.fixture.world.update(.{ .tick = self.tick, .delta = .{ .ns = 16_666_667 } });
        self.tick += 1;
        if (self.slot.status != .ready) std.debug.print("{s}\n", .{std.mem.sliceTo(&self.slot.message_buf, 0)});
        try testing.expectEqual(script.Status.ready, self.slot.status);
        try testing.expectEqual(count, self.fixture.world.entityCount());
    }
};

test "three files and a library run from disk, and an edit to any one takes all or nothing" {
    var game: Game = undefined;
    try game.init();
    defer game.deinit();
    try game.expect(1);

    try game.fixture.rewrite("lib", "count.lua", "lib:scripts.count", "return 2");
    try testing.expectEqual(script.Reload.reloaded, game.manager.pollReload().outcome);
    // Three more, and two away.
    try game.expect(2);

    // A broken one, with a good one beside it: neither runs.
    try game.fixture.rewrite("demo", "scripts/rest.lua", "demo:scripts.rest", "return { many = function() return 0 end }");
    try game.fixture.rewrite("demo", "scripts/plan.lua", "demo:scripts.plan", "return { many = ");
    try testing.expectEqual(script.Reload.refused, game.manager.pollReload().outcome);
    try testing.expect(std.mem.indexOf(u8, &game.slot.message_buf, "demo:scripts.plan:1") != null);
    try testing.expectEqual(script.Reload.idle, game.manager.pollReload().outcome);
    try game.expect(3);

    try game.fixture.rewrite("demo", "scripts/plan.lua", "demo:scripts.plan", "return { many = function() return 4 end }");
    try testing.expectEqual(script.Reload.reloaded, game.manager.pollReload().outcome);
    try game.expect(7);
    try game.fixture.rewrite("demo", "scripts/main.lua", "demo:scripts.main", "local plan = foundry.import('demo:scripts.plan')\nreturn { state_version = 1, init = function() end, update = function(state) assert(state.n == 7) end }");
    try testing.expectEqual(script.Reload.reloaded, game.manager.pollReload().outcome);
    try game.expect(7);
}
