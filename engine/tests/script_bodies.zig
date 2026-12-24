//! M49 Step 7's exit (`docs/design/lua-3d.md` §7): an agent of a script's crosses a mesh built from
//! its own package's recipe, and a platform of a script's carries the game's own character.

const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const physics2d = @import("physics2d");
const physics = @import("physics3d");
const script = @import("script");
const whole = @import("script_whole.zig");

const testing = std.testing;
const gpa = testing.allocator;
const Scripted = whole.Scripted;
const Vec3 = core.math.Vec3;

/// Two people change ends of a yard, each with a body of its own, and a third stands in between.
const people =
    \\local ends = { { x = 0.6, y = 0, z = 3 }, { x = 11.4, y = 0, z = 3.1 } }
    \\local function far(a, b) return math.max(math.abs(a.x - b.x), math.abs(a.z - b.z)) end
    \\local function join(own)
    \\    own.crowd = assert(foundry.nav_crowd_create(own.mesh, { max_agents = 4 }))
    \\    own.agents, own.bodies = {}, {}
    \\    for i, feet in ipairs(own.feet) do
    \\        own.agents[i] = assert(foundry.nav_crowd_add(own.crowd, { speed = 3 }, feet))
    \\        own.bodies[i] = assert(foundry.physics3d_character_create_ex({ push = 0, config = { radius = 0.3, height = 1.8, max_slope = 0.8,
    \\            step_height = 0.3, snap_distance = 0.1, max_move = 1, layer = 4, mask = 1 } }, feet, i))
    \\        foundry.nav_crowd_set_target(own.crowd, own.agents[i], ends[3 - i])
    \\    end
    \\    own.still = foundry.nav_crowd_add(own.crowd, nil, { x = 6, y = 0, z = 3 })
    \\end
    \\return {
    \\    state_version = 1,
    \\    init = function() return { feet = ends, arrived = {}, near = 100, built = -1 } end,
    \\    setup = function(state, own)
    \\        own.feet = state.feet
    \\        own.mesh = assert(foundry.nav_mesh_build("demo:nav.yard", {}, 3))
    \\    end,
    \\    update = function(state, step, own)
    \\        if not own.crowd then
    \\            local built = foundry.nav_mesh_state(own.mesh)
    \\            if built.state ~= "succeeded" then return end
    \\            assert(built.result == "ok" and built.links == 1 and built.islands == 1)
    \\            state.built = step.tick
    \\            join(own)
    \\            local corners, path = foundry.nav_path(own.mesh, { from = ends[1], to = ends[2], extent = { x = 1, y = 1, z = 1 }, filter = { excluded_links = { drop = true } } })
    \\            assert(path.complete and #corners == path.count and corners[#corners].by == "walk")
    \\            assert(foundry.nav_locate(own.mesh, { x = 1.5, y = 0, z = 1.5 }, { x = 0.1, y = 1, z = 0.1 }).area == foundry.id_from_string("demo:a.mud"))
    \\            local none, why = foundry.nav_locate(own.mesh, { x = 50, y = 0, z = 0 }, { x = 1, y = 1, z = 1 })
    \\            assert(none == nil and why == "not_found")
    \\        end
    \\        assert(foundry.nav_crowd_step(own.crowd, step.delta_ns / 1000000000))
    \\        for i, agent in ipairs(own.agents) do
    \\            local wish = foundry.nav_crowd_wish(own.crowd, agent)
    \\            local moved = foundry.physics3d_character_move_ex(own.bodies[i], wish.displacement)
    \\            foundry.nav_crowd_place(own.crowd, agent, moved.move.feet)
    \\            state.feet[i] = moved.move.feet
    \\            if wish.state == "arrived" and not state.arrived[i] then state.arrived[i] = step.tick end
    \\        end
    \\        state.near = math.min(state.near, far(state.feet[1], state.feet[2]))
    \\        assert(foundry.nav_crowd_report(own.crowd).agents_in.idle >= 1)
    \\    end,
    \\    frame = function(state, frame, own, view)
    \\        view.mesh = view.mesh or assert(foundry.nav_mesh_build("demo:nav.yard", { { half_extents = { x = 1, y = 1, z = 1 }, pose = { position = { x = 6, y = 1, z = 3 } } } }, 0))
    \\        view.state = foundry.nav_mesh_state(view.mesh)
    \\        if own.crowd and #own.agents == 2 then foundry.nav_crowd_wish(own.crowd, own.agents[1]) end
    \\        assert(foundry.physics3d_report().characters >= 0)
    \\    end,
    \\}
;

fn cross() !u64 {
    var s: Scripted = undefined;
    try s.init(people ++ "--", whole.generous);
    defer s.deinit();
    try s.run(420);
    const hash = try s.stateHash();
    try testing.expectEqual([4]u64{ 2, 1, 4, 2 }, .{ s.used(.nav_meshes), s.used(.crowds), s.used(.agents), s.used(.characters) });
    // Both arrived, or this is refused: the assertion runs in the next version's `setup`.
    try s.edit(comptime replaced(people, "own.feet = state.feet",
        \\assert(state.arrived[1] and state.arrived[2], "someone has not arrived")
        \\assert(state.built == 3 and state.near < 3)
        \\assert(state.feet[1].x > 11 and state.feet[2].x < 1)
        \\own.feet = state.feet
    ));
    // The old crowd and bodies go in a tick, before `setup`; the mesh that was looked at, in a frame.
    try s.run(1);
    try testing.expectEqual([4]u64{ 2, 0, 0, 0 }, .{ s.used(.nav_meshes), s.used(.crowds), s.used(.agents), s.used(.characters) });
    try s.run(10);
    try testing.expectEqual([4]u64{ 2, 1, 4, 2 }, .{ s.used(.nav_meshes), s.used(.crowds), s.used(.agents), s.used(.characters) });
    try s.edit("return { state_version = 1, init = function() return {} end, update = function() error('done') end, frame = function() end }");
    for (0..3) |_| try s.w.frame();
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    // The mesh it only looked at has no tick, and counts until a thread, which a busy computer may
    // keep waiting, is done with it.
    for (0..5000) |_| {
        if (s.used(.nav_meshes) == 0) break;
        std.Io.sleep(testing.io, .fromNanoseconds(std.time.ns_per_ms), .awake) catch {};
        try s.w.frame();
    }
    try s.expectNothing();
    return hash;
}

fn replaced(comptime source: []const u8, comptime what: []const u8, comptime with: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    const at = std.mem.indexOf(u8, source, what).?;
    return source[0..at] ++ with ++ source[at + what.len ..];
}

test "a script's people cross a mesh from its own recipe, each on its feet, the same every time" {
    try testing.expectEqual(try cross(), try cross());
}

test "a script's platform carries the player, turn and all, and crushes one against a wall" {
    var s: Scripted = undefined;
    try s.init(
        \\local half = 0.02
        \\return {
        \\    state_version = 1,
        \\    init = function() return { pose = { position = { x = 0, y = 1, z = 0 }, rotation = { x = 0, y = 0, z = 0, w = 1 } }, crushed = 0 } end,
        \\    setup = function(state, own)
        \\        own.steel = assert(foundry.physics3d_body_create_ex({ kind = "kinematic", shape = { kind = "box", half_extents = { x = 2, y = 0.25, z = 2 } },
        \\            pose = state.pose, surface = "demo:surface.steel" }))
        \\        own.stone = assert(foundry.physics3d_body_create_ex({ shape = { kind = "hull" }, positions = { -1,0,-1, 1,0,-1, 1,0,1, -1,0,1, 0,1,0 },
        \\            scale = { x = 1, y = 2, z = 1 }, pose = { position = { x = -10, y = 0, z = 0 } }, surface = "demo:surface.stone" }))
        \\        own.grass = assert(foundry.physics3d_body_create_ex({ shape = { kind = "mesh" }, positions = string.pack("fffffffff", -1, 0, 1, 1, 0, 1, 0, 0, -1),
        \\            indices = { 0, 1, 2 }, pose = { position = { x = -15, y = 1, z = 0 } }, surface = "demo:surface.grass" }))
        \\    end,
        \\    update = function(state, step, own)
        \\        local p, q = state.pose.position, state.pose.rotation
        \\        p.x = p.x + 0.1
        \\        local s, c = math.sin(half), math.cos(half)
        \\        q.y, q.w = q.w * s + q.y * c, q.w * c - q.y * s
        \\        local crushed, moved = foundry.physics3d_body_move(own.steel, state.pose)
        \\        assert(#crushed == moved.crushed)
        \\        state.crushed = moved.crushed
        \\        if step.tick ~= 19 then return end
        \\        local function under(x, filter) return foundry.physics3d_raycast_ex({ x = x, y = 8, z = 0 }, { x = 0, y = -1, z = 0 }, 20, filter) end
        \\        local hit = under(p.x, { mask = 1 })
        \\        assert(hit.surface == foundry.id_from_string("demo:surface.steel") and hit.body == own.steel and hit.triangle == nil)
        \\        assert(under(-10).surface == foundry.id_from_string("demo:surface.stone") and math.abs(under(-10).point.y - 2) < 0.001)
        \\        assert(under(-15).triangle == 0 and under(10, { ignore = own.steel }).surface == nil)
        \\        assert(under(40) == nil)
        \\        local all, total = foundry.physics3d_overlap({ kind = "sphere", radius = 1 }, { position = p })
        \\        assert(total == #all and total >= 1)
        \\        local touching = foundry.physics3d_contacts({ kind = "sphere", radius = 1 }, { position = p }, nil)
        \\        assert(#touching >= 1 and touching[1].depth > 0)
        \\        local at = foundry.physics3d_body_get_ex(own.stone)
        \\        assert(at.kind == "static" and at.shape.kind == "hull" and at.position_count == 5 and at.scale.y == 2 and at.positions == nil and at.content == nil)
        \\        assert(foundry.physics3d_shape_cast_ex({ kind = "sphere", radius = 0.25 }, { position = { x = -10, y = 8, z = 0 } }, { x = 0, y = -9, z = 0 }).body == own.stone)
        \\        assert(foundry.physics3d_shape_sweep({ kind = "box", half_extents = { x = 1, y = 0.1, z = 0.1 } }, { position = { x = -10, y = 8, z = 0 } },
        \\            { position = { x = -10, y = 1, z = 0 }, rotation = { x = 0, y = 1, z = 0, w = 0 } }).body == own.stone)
        \\        assert(foundry.physics3d_world_up().y == 1)
        \\        assert(foundry.physics3d_body_set_scale(own.stone, { x = 1, y = 1, z = 1 }) and foundry.physics3d_body_set_push(own.steel, 1))
        \\        assert(foundry.physics3d_body_set_filter(own.grass, 8, 8) and under(-15, { mask = 1 }).surface == nil)
        \\        assert(foundry.physics3d_body_destroy(own.grass))
        \\    end,
        \\}
    , whole.generous);
    defer s.deinit();
    // The game's character, not the script's, a metre from the platform's middle.
    const config: physics.CharacterConfig = .{ .radius = 0.3, .height = 1.8, .max_slope = 0.8, .step_height = 0.2, .snap_distance = 0.1, .max_move = 1, .layer = 2, .mask = 1 };
    const player = try physics.character.add(&s.w.collision, gpa, config, .init(0, 1.3, 1), 7);
    const down = Vec3.init(0, -0.1, 0);
    var feet: Vec3 = undefined;
    var turned: f32 = 0;
    for (0..20) |tick| {
        try s.run(1);
        const moved = (try physics.character.move(&s.w.collision, gpa, player, down, &.{})).?;
        try testing.expect(moved.grounded);
        feet = moved.feet;
        // It is first grounded after the platform's first move, and so rides from the second.
        if (tick != 0) turned += moved.carried_yaw;
    }
    try testing.expectApproxEqAbs(@as(f32, 19 * 0.04), turned, 1e-3);
    try testing.expectEqual(@as(u64, 2), s.used(.bodies));

    // One in its way, against a wall of the game's.
    _ = try s.w.collision.addBody(gpa, .{ .shape = .{ .box = .{ .half_extents = .init(0.5, 5, 5) } }, .pose = .at(.init(6.5, 0, 0)) });
    _ = try physics.character.add(&s.w.collision, gpa, config, .init(5.6, 0, 0), 8);
    for (0..15) |_| try s.run(1);
    const state = (try s.manager.saveState(s.slot)).?;
    defer gpa.free(state.bytes);
    try s.edit("return { state_version = 1, init = function() end, update = function(state) assert(state.crushed == 1) end }");
    try s.run(2);
    try s.expectNothing();
}

test "a 2D body is its maker's, and gone with it" {
    var flat: physics2d.World = .init(.{});
    defer flat.deinit(gpa);
    const theirs = try flat.addBody(gpa, .{ .shape = .{ .box = .init(1, 1) }, .position = .init(4, 0), .kind = .static, .user = 9 });
    var s: Scripted = undefined;
    try s.init(
        \\return { state_version = 1, init = function() return {} end,
        \\setup = function(state, own) own.body = assert(foundry.physics_create_body({ shape = { kind = "box", x = 0.5, y = 0.5 }, position = { x = 0, y = 0 }, kind = "movable", user = 3 })) end,
        \\update = function(state, step, own)
        \\    if step.tick == 0 then
        \\        local hits, moved = foundry.physics_move_body(own.body, { x = 5, y = 0 })
        \\        assert(#hits == 1 and moved.hit_count == 1 and hits[1].user == 9 and hits[1].grid == nil and moved.position.x < 3)
        \\        local found, total = foundry.physics_query_point({ x = 4, y = 0 }, 4294967295)
        \\        assert(#found == 1 and total == 1 and found[1].body == hits[1].body)
        \\        assert(#foundry.physics_query_aabb({ x = -9, y = -9 }, { x = 9, y = 9 }, 1) == 2)
        \\        assert(#foundry.physics_query_ray({ x = 9, y = 0 }, { x = 0, y = 0 }, 1) >= 1)
        \\        assert(#foundry.physics_body_contacts(own.body) >= 0)
        \\        own.other = found[1].body
        \\    elseif step.tick == 2 then foundry.physics_destroy_body(own.other) end
        \\end }
    , whole.generous);
    defer s.deinit();
    s.w.host.collision = &flat;
    s.w.host.collision_allocator = gpa;
    try s.run(2);
    try testing.expectEqual(@as(u32, 1), s.slot.made.count);
    try s.w.frame();
    // Another's is refused by the ledger, since the ABI would have taken it.
    try testing.expectEqual(script.Status.faulted, s.slot.status);
    try testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, "a 2D body this script did not make") != null);
    try s.w.frame();
    try testing.expectEqual(@as(u32, 0), s.slot.made.count);
    try testing.expect(flat.body(theirs) != null);
    try testing.expectEqual(@as(u32, 1), flat.bodyCount());
}

test "a mesh to look at is the frame's to build, and one to walk on the tick's" {
    inline for (.{
        .{ "update = function() foundry.nav_mesh_build('demo:nav.yard', {}, 0) end", "after_ticks 0 is for a mesh to look at, which only frame may build" },
        .{ "update = function() end, frame = function() local got, why = foundry.nav_mesh_build('demo:nav.yard', {}, 2) assert(got == nil) error('answered ' .. why) end", "answered refused" },
        .{ "update = function(state, step, own) own.mesh = own.mesh or foundry.nav_mesh_build('demo:nav.yard', {}, 1) if step.tick == 3 then foundry.nav_crowd_create(own.mesh) local got, why = foundry.nav_mesh_destroy(own.mesh) error('answered ' .. why) end end", "answered refused" },
    }) |case| {
        var s: Scripted = undefined;
        try s.init("return { state_version = 1, init = function() return {} end, " ++ case[0] ++ " }", whole.generous);
        defer s.deinit();
        for (0..6) |_| try s.w.frame();
        try testing.expectEqual(script.Status.faulted, s.slot.status);
        testing.expect(std.mem.indexOf(u8, &s.slot.message_buf, case[1]) != null) catch |err| {
            std.debug.print("{s}\n", .{std.mem.sliceTo(&s.slot.message_buf, 0)});
            return err;
        };
        try s.expectNothing();
    }
}
