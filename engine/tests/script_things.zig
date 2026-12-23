//! M49 Step 3's exit (`docs/design/lua-3d.md` §§6 and 7): a script that faults holding the camera
//! leaves the host's counts at zero, and one that reloads or loads a save is rebuilt by `setup`
//! alone.

const std = @import("std");
const core = @import("core");
const script = @import("script");
const whole = @import("script_whole.zig");

const testing = std.testing;
const Scripted = whole.Scripted;

/// A row of lamps, as many as the state says: each an instance, a light and an entity of its own.
/// Nothing but `setup` and `add` makes one, and `setup` knows only the state.
const lamps =
    \\local function add(own, i)
    \\    own.lamps[i] = foundry.render3d_instance_create_ex("demo:models.lamp", { translation = { x = i, y = 0, z = 0 } })
    \\    own.lights[i] = foundry.render3d_light_create_ex({ kind = "point", color = { x = 1, y = 1, z = 1 },
    \\        intensity = 5, range = 4, position = { x = i, y = 2, z = 0 } })
    \\    assert(own.lamps[i] and own.lights[i])
    \\end
    \\return {
    \\    state_version = 1,
    \\    init = function() return { count = 2, setups = 0, posts = {} } end,
    \\    setup = function(state, own)
    \\        assert(own.lamps == nil)
    \\        state.setups = state.setups + 1
    \\        own.lamps, own.lights = {}, {}
    \\        for i = 1, state.count do add(own, i) end
    \\        assert(foundry.mod_hold_acquire("camera"))
    \\    end,
    \\    update = function(state, step, own)
    \\        for _, m in ipairs(step.messages) do
    \\            state.count = state.count + 1
    \\            state.posts[state.count] = foundry.world_create_entity()
    \\            add(own, state.count)
    \\        end
    \\        assert(#own.lamps == state.count and #own.lights == state.count)
    \\        --UPDATE
    \\    end,
    \\    frame = function(state, frame, own, view)
    \\        assert(own.lamps, "setup has not run")
    \\        view.n = (view.n or 0) + 1
    \\        if view.n == 3 then foundry.send("more") end
    \\        --FRAME
    \\    end,
    \\}
;

inline fn with(comptime mark: []const u8, comptime body: []const u8) []const u8 {
    const at = comptime std.mem.indexOf(u8, lamps, mark).?;
    return comptime lamps[0..at] ++ "\n" ++ body ++ "\n" ++ lamps[at + mark.len ..];
}

fn expectLamps(s: *Scripted, count: u64) !void {
    try testing.expectEqual(count, s.used(.instances));
    try testing.expectEqual(count, s.used(.lights));
    try testing.expectEqual(@as(u32, @intCast(count * 2 + 1)), s.slot.made.count);
    try testing.expect(s.w.host.holder(.camera).?.eql(s.self));
}

test "a script that faults in a tick or a frame leaves nothing held and nothing made" {
    @setEvalBranchQuota(100_000);
    inline for (.{
        with("--UPDATE", "if step.tick == 5 then error('done') end"),
        with("--FRAME", "if view.n == 5 then error('done') end"),
    }) |source| {
        var s: Scripted = undefined;
        try s.init(source, whole.generous);
        defer s.deinit();
        try s.run(4);
        try expectLamps(&s, 3);
        const owned = s.slot.ownedCount();
        for (0..2) |_| try s.w.frame();
        try testing.expectEqual(script.Status.faulted, s.slot.status);
        try s.expectNothing();
        // What it spawned is the world's, and stays.
        try testing.expectEqual(@as(u32, 1), owned);
        try testing.expectEqual(owned, s.slot.ownedCount());
        try testing.expectEqual(@as(usize, 1), s.w.world.entityCount());
        // And the game goes on.
        for (0..3) |_| try s.w.frame();

        // Mended, it is rebuilt from the state it stopped with.
        try s.edit(lamps ++ " ");
        try s.run(1);
        try expectLamps(&s, 3);
    }
}

test "a reload rebuilds from the state, through setup alone, and leaves nothing behind" {
    @setEvalBranchQuota(100_000);
    var s: Scripted = undefined;
    try s.init(lamps, whole.generous);
    defer s.deinit();
    try s.run(6);
    try expectLamps(&s, 3);
    const first = s.slot.made.things[0].bits;

    try s.edit(comptime with("--UPDATE", "assert(state.setups == 2)"));
    // The game is paused: frames, and no tick. The old lamps stay in view until there is one, and
    // the new frame waits for its `setup`.
    s.w.engine.beginFrame();
    try s.w.draw();
    s.w.engine.endFrame();
    try s.ready();

    try s.run(1);
    try expectLamps(&s, 3);
    try testing.expect(s.slot.made.things[0].bits != first);
    try s.run(5);
    // Its `view` was new too, so it sent once more.
    try expectLamps(&s, 4);
}

test "what a new script makes in a frame before its first tick is its own" {
    const source =
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\frame = function(state, frame, own, view)
        \\    view.i = view.i or foundry.render3d_instance_create_ex("demo:models.lamp", {})
        \\    assert(foundry.render3d_instance_set_visible(view.i, true))
        \\end }
    ;
    var s: Scripted = undefined;
    try s.init(source, whole.generous);
    defer s.deinit();
    try s.run(2);
    const old = s.slot.made.things[0].bits;
    try s.edit(source ++ " ");
    s.w.engine.beginFrame();
    try s.w.draw();
    s.w.engine.endFrame();
    try testing.expectEqual(@as(u32, 1), s.slot.made.count);
    try testing.expect(s.slot.made.things[0].bits != old);
    try s.run(2);
    try testing.expectEqual(@as(u32, 1), s.slot.made.count);
    try testing.expectEqual(@as(u64, 1), s.used(.instances));
}

test "a load rebuilds the saved state's things, and not one of the later ones" {
    var s: Scripted = undefined;
    try s.init(lamps, whole.generous);
    defer s.deinit();
    try s.run(2);
    try expectLamps(&s, 2);
    var saved = try s.save();
    defer saved.deinit();
    try s.run(4);
    try expectLamps(&s, 3);
    try testing.expectEqual(@as(usize, 1), s.w.world.entityCount());

    try s.load(&saved);
    try testing.expectEqual(@as(usize, 0), s.w.world.entityCount());
    try s.run(1);
    try expectLamps(&s, 2);
    // From there it is the same run again, with a `view` that counts from nothing.
    try s.run(3);
    try expectLamps(&s, 3);
}

test "a setup that fails leaves nothing it had made" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\setup = function(state, own)
        \\    for i = 1, 5 do foundry.render3d_instance_create_ex("demo:models.lamp", {}) end
        \\    foundry.mod_hold_acquire("look")
        \\    foundry.render3d_instance_create_ex("demo:models.lamp", { rotation = { x = 0, y = 0, z = 0, w = 0 } })
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.w.frame();
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    try testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, "setup, tick 0") != null);
    try testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, "a rotation of no length") != null);
    try s.expectNothing();
}

test "instances, lights and the hierarchy, against the engine's own answers" {
    var s: Scripted = undefined;
    try s.init(
        \\local function near(a, b) return a - b < 0.0001 and b - a < 0.0001 end
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    if step.tick ~= 0 then return end
        \\    local transform = foundry.world_find_component_type("foundry:transform")
        \\    local base, arm = foundry.world_create_entity(), foundry.world_create_entity()
        \\    foundry.world_transform_set(base, { translation = { x = 1, y = 2, z = 3 }, rotation = { x = 0, y = 1, z = 0, w = 0 } })
        \\    foundry.world_transform_set(arm, { translation = { x = 0, y = 0, z = 5 } })
        \\    assert(foundry.world_transform_get(arm).scale.x == 1)
        \\    assert(foundry.world_parent_set(arm, base, "local"))
        \\    assert(foundry.world_parent_get(arm) == base and foundry.world_parent_get(base) == nil)
        \\    own.arm, own.base = arm, base
        \\    local n, cursor = 0, foundry.world_query_begin({ transform })
        \\    while true do
        \\        local e, next = foundry.world_query_next(cursor)
        \\        if not e then assert(next == "end") break end
        \\        assert(e == base or e == arm)
        \\        n, cursor = n + 1, next
        \\    end
        \\    assert(n == 2)
        \\    foundry.world_parent_set(arm, nil, "keep_world")
        \\    assert(foundry.world_parent_get(arm) == nil)
        \\    local at = foundry.world_transform_get(arm).translation
        \\    assert(near(at.x, 1) and near(at.y, 2) and near(at.z, -2))
        \\    assert(foundry.world_remove_component(arm, transform))
        \\    assert(not foundry.world_has_component(arm, transform))
        \\    assert(foundry.world_add_component(arm, transform))
        \\
        \\    local lamp = foundry.render3d_instance_create_ex("demo:models.lamp", foundry.world_world_transform(base) or {})
        \\    local lights = foundry.render3d_model_lights_create(lamp)
        \\    assert(#lights == 1)
        \\    assert(foundry.render3d_light_set_ex(lights[1], { kind = "spot", color = { x = 1, y = 0, z = 0 }, intensity = 9,
        \\        inner_cone = 0.2, outer_cone = 0.4 }))
        \\    local pair = foundry.render3d_instance_create_ex("demo:models.pair", {})
        \\    assert(foundry.render3d_instance_set_material_ex(pair, 0, "demo:materials.crate"))
        \\    assert(foundry.render3d_instance_set_material_ex(pair, 0, nil))
        \\    assert(foundry.render3d_instance_set_visible(pair, false))
        \\    assert(foundry.render3d_instance_set_world(pair, { 1,0,0,0, 0,1,0,0, 0,0,1,0, 4,5,6,1 }))
        \\    local none, why = foundry.render3d_instance_create_ex("demo:models.nothing", {})
        \\    assert(none == nil and why == "not_found")
        \\    assert(foundry.render3d_light_destroy(lights[1]) and foundry.render3d_instance_destroy(lamp))
        \\end }
    , whole.generous);
    defer s.deinit();
    try s.run(3);
    try testing.expectEqual(@as(u64, 1), s.used(.instances));
    try testing.expectEqual(@as(u64, 0), s.used(.lights));
    try testing.expectEqual(@as(u32, 1), s.slot.made.count);
    try testing.expectEqual(@as(u32, 2), s.slot.ownedCount());
}

test "with no grant, what a script asks for is refused and it runs on" {
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end, update = function(state, step, own)
        \\    local got, why = foundry.mod_hold_acquire("camera")
        \\    assert(got == nil and why == "refused")
        \\    if not own.sun then
        \\        local light = { kind = "directional", color = { x = 1, y = 1, z = 1 }, intensity = 3, casts_shadow = true }
        \\        got, why = foundry.render3d_light_create_ex(light)
        \\        assert(got == nil and why == "refused")
        \\        light.casts_shadow = false
        \\        own.sun = assert(foundry.render3d_light_create_ex(light))
        \\    end
        \\end }
    , null);
    defer s.deinit();
    try s.run(3);
    try testing.expectEqual(@as(u32, 1), s.slot.made.count);
}
