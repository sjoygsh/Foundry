//! The slot's second ledger and the reader's arrays, cursors and matrices, against a fake table
//! (`docs/design/lua-3d.md` §§3 and 6). The engine's own answers are `engine/tests/script_things.zig`'s.

const std = @import("std");
const script = @import("root.zig");

const c = script.c;
const testing = std.testing;

const Fake = struct {
    var v2: c.FoundryApi_v2 = undefined;
    var v9: c.FoundryApi_v9 = undefined;
    var v10: c.FoundryApi_v10 = undefined;
    var answer: c.FoundryResult = c.FOUNDRY_OK;
    var calls: u32 = 0;
    var next: u64 = 0;
    var world: c.FoundryMat4 = undefined;
    var light: c.FoundryLight3DDesc = undefined;
    var materials: [8]c.FoundryMaterialRef = undefined;
    var material_count: u32 = 0;
    var types: [8]u64 = undefined;
    var type_count: u32 = 0;
    var lights: u32 = 0;
    var parent: u64 = 0;
    /// What was ended, in order, as a letter for its kind.
    var ended: [64]u8 = undefined;
    var ended_count: usize = 0;

    fn reset() void {
        v2 = std.mem.zeroes(c.FoundryApi_v2);
        v2.version = 2;
        v2.size = @sizeOf(c.FoundryApi_v2);
        v2.id_from_string = &idFromString;
        v2.world_create_entity = &createEntity;
        v2.world_find_component_type = &findType;
        v2.world_next_entity = &nextEntity;
        v2.world_entity_count = &entityCount;
        v9 = std.mem.zeroes(c.FoundryApi_v9);
        v9.version = 9;
        v9.size = @sizeOf(c.FoundryApi_v9);
        v10 = std.mem.zeroes(c.FoundryApi_v10);
        v10.version = 10;
        v10.size = @sizeOf(c.FoundryApi_v10);
        v10.render3d_instance_create_ex = &create;
        v10.render3d_instance_create_mesh = &createMesh;
        v10.render3d_instance_destroy = &destroyInstance;
        v10.render3d_instance_set_world = &setWorld;
        v10.render3d_instance_set_material_ex = &setMaterial;
        v10.render3d_light_create_ex = &createLight;
        v10.render3d_light_destroy = &destroyLight;
        v10.render3d_model_lights_create = &modelLights;
        v10.mod_hold_acquire = &acquire;
        v10.mod_hold_release = &release;
        v10.world_query_begin = &queryBegin;
        v10.world_query_next = &queryNext;
        v10.world_parent_set = &parentSet;
        v10.world_parent_get = &parentGet;
        v10.world_transform_set = &transformSet;
        v10.world_spawn_scene = &spawnScene;
        answer = c.FOUNDRY_OK;
        calls = 0;
        next = 0;
        material_count = 0;
        type_count = 0;
        lights = 2;
        parent = 0;
        ended_count = 0;
    }

    fn getApi(version: u32) callconv(.c) ?*const anyopaque {
        return switch (version) {
            2 => &v2,
            9 => &v9,
            10 => &v10,
            else => null,
        };
    }

    fn called() c.FoundryResult {
        calls += 1;
        return answer;
    }

    fn give(out: anytype) c.FoundryResult {
        const result = called();
        if (result != c.FOUNDRY_OK) return result;
        next += 1;
        out.*.bits = next;
        return result;
    }

    fn end(letter: u8) c.FoundryResult {
        ended[ended_count] = letter;
        ended_count += 1;
        return called();
    }

    fn idFromString(text: c.FoundryStr, out: [*c]c.FoundryContentId) callconv(.c) c.FoundryResult {
        out.*.hash = std.hash.Wyhash.hash(1, text.ptr[0..@intCast(text.len)]);
        return c.FOUNDRY_OK;
    }
    fn createEntity(out: [*c]c.FoundryEntity) callconv(.c) c.FoundryResult {
        return give(out);
    }
    fn findType(id: c.FoundrySchemaId, out: [*c]c.FoundryComponentType) callconv(.c) c.FoundryResult {
        out.*.bits = id.hash;
        return c.FOUNDRY_OK;
    }
    fn nextEntity(cursor: [*c]c.FoundryCursor, out: [*c]c.FoundryEntity) callconv(.c) c.FoundryResult {
        cursor.*.bits += 1;
        out.*.bits = 900;
        return c.FOUNDRY_OK;
    }
    fn entityCount(out: [*c]u32) callconv(.c) c.FoundryResult {
        out.* = 0;
        return c.FOUNDRY_OK;
    }
    fn create(_: c.FoundryMod, _: c.FoundryContentId, at: [*c]const c.FoundryMat4, out: [*c]c.FoundryInstance) callconv(.c) c.FoundryResult {
        world = at.*;
        return give(out);
    }
    fn createMesh(_: c.FoundryMod, _: c.FoundryRuntimeMesh, given: [*c]const c.FoundryMaterialRef, count: u32, _: [*c]const c.FoundryMat4, out: [*c]c.FoundryInstance) callconv(.c) c.FoundryResult {
        material_count = count;
        @memcpy(materials[0..count], given[0..count]);
        return give(out);
    }
    fn destroyInstance(_: c.FoundryInstance) callconv(.c) c.FoundryResult {
        return end('i');
    }
    fn setWorld(_: c.FoundryInstance, at: [*c]const c.FoundryMat4) callconv(.c) c.FoundryResult {
        world = at.*;
        return called();
    }
    fn setMaterial(_: c.FoundryInstance, _: u32, given: [*c]const c.FoundryMaterialRef) callconv(.c) c.FoundryResult {
        materials[0] = given.*;
        return called();
    }
    fn createLight(_: c.FoundryMod, given: [*c]const c.FoundryLight3DDesc, out: [*c]c.FoundryLight) callconv(.c) c.FoundryResult {
        light = given.*;
        return give(out);
    }
    fn destroyLight(_: c.FoundryLight) callconv(.c) c.FoundryResult {
        return end('l');
    }
    fn modelLights(_: c.FoundryMod, _: c.FoundryInstance, out: [*c]c.FoundryLight, capacity: u32, count: [*c]u32) callconv(.c) c.FoundryResult {
        count.* = lights;
        if (capacity < lights) {
            _ = called();
            return c.FOUNDRY_ERR_LIMIT;
        }
        for (0..lights) |i| {
            next += 1;
            out[i].bits = next;
        }
        return called();
    }
    fn acquire(_: c.FoundryMod, _: u32) callconv(.c) c.FoundryResult {
        return called();
    }
    fn release(_: c.FoundryMod, _: u32) callconv(.c) c.FoundryResult {
        return end('h');
    }
    fn queryBegin(given: [*c]const c.FoundryComponentType, count: u32, out: [*c]c.FoundryCursor) callconv(.c) c.FoundryResult {
        type_count = count;
        for (0..count) |i| types[i] = given[i].bits;
        out.*.bits = 70;
        return called();
    }
    fn queryNext(cursor: [*c]c.FoundryCursor, out: [*c]c.FoundryEntity) callconv(.c) c.FoundryResult {
        if (cursor.*.bits == 72) return c.FOUNDRY_END;
        cursor.*.bits += 1;
        out.*.bits = 800 + cursor.*.bits;
        return called();
    }
    fn parentSet(_: c.FoundryEntity, to: c.FoundryEntity, _: i32) callconv(.c) c.FoundryResult {
        parent = to.bits;
        return called();
    }
    fn parentGet(_: c.FoundryEntity, out: [*c]c.FoundryEntity) callconv(.c) c.FoundryResult {
        out.*.bits = parent;
        return called();
    }
    fn transformSet(_: c.FoundryEntity, _: [*c]const c.FoundryTransform) callconv(.c) c.FoundryResult {
        return called();
    }
    fn spawnScene(_: c.FoundryContentId, out: [*c]u32) callconv(.c) c.FoundryResult {
        out.* = 3;
        return called();
    }
};

const Bound = struct {
    runtime: script.Runtime = .{},
    ledger: script.Ledger = std.mem.zeroes(script.Ledger),
    made: script.Made = std.mem.zeroes(script.Made),

    fn init(self: *Bound) !void {
        Fake.reset();
        try self.runtime.init(testing.allocator, .{ .get_api = &Fake.getApi, .self = 0x5000_0001, .ledger = &self.ledger, .made = &self.made, .binding = 3 });
    }

    fn deinit(self: *Bound) void {
        self.runtime.deinit();
    }

    fn ok(self: *Bound, source: []const u8) !void {
        const whole = try std.mem.concat(testing.allocator, u8, &.{ source, "\nreturn 1" });
        defer testing.allocator.free(whole);
        _ = self.runtime.run(whole, .update) catch |err| {
            std.debug.print("{s}\n", .{self.runtime.diagnostic()});
            return err;
        };
    }

    fn refused(self: *Bound, source: []const u8, text: []const u8) !void {
        try testing.expectError(error.RuntimeFailed, self.runtime.run(source, .update));
        testing.expect(std.mem.indexOf(u8, self.runtime.diagnostic(), text) != null) catch |err| {
            std.debug.print("wanted '{s}' in '{s}'\n", .{ text, self.runtime.diagnostic() });
            return err;
        };
    }
};

test "a matrix is sixteen numbers, or a translation, a rotation and a scale" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    try bound.ok("foundry.render3d_instance_create_ex('t:m', { 1,2,3,0, 5,6,7,0, 9,10,11,0, 13,14,15,1 })");
    for ([_]f32{ 1, 2, 3, 0, 5, 6, 7, 0, 9, 10, 11, 0, 13, 14, 15, 1 }, Fake.world.elements) |want, got| try testing.expectEqual(want, got);
    try bound.ok("foundry.render3d_instance_create_ex('t:m', {})");
    for ([_]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 }, Fake.world.elements) |want, got| try testing.expectEqual(want, got);
    // A quarter turn about +Y, of any length: +X goes to -Z. Scale is before it, and the move after.
    try bound.ok("foundry.render3d_instance_create_ex('t:m', { translation = { x = 7, y = 8, z = 9 }, rotation = { x = 0, y = 5, z = 0, w = 5 }, scale = { x = 2, y = 3, z = 4 } })");
    for ([_]f32{ 0, 0, -2, 0, 0, 3, 0, 0, 4, 0, 0, 0, 7, 8, 9, 1 }, Fake.world.elements) |want, got| try testing.expectApproxEqAbs(want, got, 1e-6);

    // And one about +X: +Y goes to +Z.
    try bound.ok("foundry.render3d_instance_create_ex('t:m', { rotation = { x = 5, y = 0, z = 0, w = 5 } })");
    for ([_]f32{ 1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1 }, Fake.world.elements) |want, got| try testing.expectApproxEqAbs(want, got, 1e-6);

    try bound.refused("foundry.render3d_instance_create_ex('t:m', { 1, 2, 3 })", "argument 2 must be sixteen numbers, or a table with");
    try bound.refused("foundry.render3d_instance_create_ex('t:m', { 1,2,3,0, 5,6,7,0, 9,10,11,0, 13,14,'x',1 })", "argument 2[15] must be a number");
    try bound.refused("foundry.render3d_instance_create_ex('t:m', { move = 1 })", "has no field 'move'");
    try bound.refused("foundry.render3d_instance_create_ex('t:m', { translation = { x = 1, y = 2 } })", "argument 2.translation.z is missing");
    try bound.refused("foundry.render3d_instance_create_ex('t:m', { rotation = { x = 0, y = 0, z = 0, w = 0 } })", "a rotation of no length");
    try testing.expectEqual(@as(u32, 4), Fake.calls);
}

test "a material is an id or one of the script's own, in a list or alone, and nil puts one back" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    try bound.ok("local i = foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_set_material_ex(i, 0, 't:red')");
    try testing.expect(Fake.materials[0].content.hash != 0 and Fake.materials[0].runtime.bits == 0);
    try bound.ok("local i = foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_set_material_ex(i, 0, foundry.id_from_string('t:red'))");
    try testing.expect(Fake.materials[0].content.hash != 0);
    try bound.ok("local i = foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_set_material_ex(i, 0)");
    try testing.expect(Fake.materials[0].content.hash == 0 and Fake.materials[0].runtime.bits == 0);
    try bound.refused("local i = foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_set_material_ex(i, 0, i)", "argument 3 must be a material's id or a runtime material");
    try bound.refused("local i = foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_create_mesh(i, { 't:red' }, {})", "argument 1 must be a runtime mesh");
}

test "a list of types begins a walk, and its cursor goes on with it and no other" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    const types = "local a, b = foundry.world_find_component_type('t:a'), foundry.world_find_component_type('t:b')\n";
    try bound.ok(types ++
        \\local cursor, seen = foundry.world_query_begin({ a, b }), 0
        \\while true do
        \\    local e, at = foundry.world_query_next(cursor)
        \\    if not e then assert(at == "end") break end
        \\    seen, cursor = seen + 1, at
        \\end
        \\assert(seen == 2)
    );
    try testing.expectEqual(@as(u32, 2), Fake.type_count);
    try testing.expect(Fake.types[0] != Fake.types[1]);

    try bound.refused("foundry.world_query_next()", "argument 1 must be a cursor from the same walk");
    try bound.refused("local _, other = foundry.world_next_entity() foundry.world_query_next(other)", "a cursor from a different walk");
    try bound.refused("foundry.world_query_begin('t:a')", "argument 1 must be a table");
    try bound.refused("foundry.world_query_begin({ 1 })", "argument 1[1] must be a component type");
    try bound.refused(types ++ "foundry.world_query_begin({ a, a, a, a, a, a, a, a, a })", "argument 1 has more than 8 values");
    try bound.refused(types ++ "foundry.world_query_begin({ a }, 1)", "takes 1 argument, not 2");
    // One kept past the invocation it was made in.
    try bound.ok(types ++ "kept = foundry.world_query_begin({ a })");
    try bound.refused("foundry.world_query_next(kept)", "belongs to an earlier invocation");
    Fake.answer = c.FOUNDRY_ERR_INVALID_ARGUMENT;
    Fake.v10.world_query_begin = &struct {
        fn f(_: [*c]const c.FoundryComponentType, _: u32, _: [*c]c.FoundryCursor) callconv(.c) c.FoundryResult {
            return c.FOUNDRY_OK;
        }
    }.f;
    try bound.refused(types ++ "foundry.world_query_next(foundry.world_query_begin({ a }))", "what this cursor walks changed");
    try testing.expectEqual(script.Category.stale_handle, bound.runtime.category());
}

test "none is nil, both ways" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    try bound.ok(
        \\local a, b = foundry.world_create_entity(), foundry.world_create_entity()
        \\assert(foundry.world_parent_set(a, b, "local"))
        \\assert(foundry.world_parent_get(a) == b)
        \\assert(foundry.world_parent_set(a, nil, "keep_world"))
        \\assert(foundry.world_parent_get(a) == nil)
    );
    try bound.refused("foundry.world_parent_set(nil, foundry.world_create_entity(), 'local')", "argument 1 must be an entity");
    try bound.refused("local a = foundry.world_create_entity() foundry.world_parent_set(a, a, 'global')", "it takes local, keep_world");
}

test "only what the package spawned may be changed, and a scene counts as a spawn" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    const other = "local other = foundry.world_next_entity()\n";
    const type_of = "local t = foundry.world_find_component_type('t:a')\n";
    inline for (.{
        "foundry.world_transform_set(other, {})",           "foundry.world_parent_set(other, nil, 'local')",
        type_of ++ "foundry.world_add_component(other, t)", type_of ++ "foundry.world_remove_component(other, t)",
    }) |call| try bound.refused(other ++ call, "was not spawned by this script");
    try testing.expectEqual(@as(u32, 0), Fake.calls);
    try testing.expectError(error.NativeWorkLimit, bound.runtime.run("for i = 1, 100 do foundry.world_spawn_scene('t:s') end", .update));
}

test "what is made is in the ledger once, and what is ended or found gone is not" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    try bound.ok(
        \\local lamp = foundry.render3d_instance_create_ex("t:m", {})
        \\foundry.render3d_light_create_ex({ kind = "point" })
        \\assert(#foundry.render3d_model_lights_create(lamp) == 2)
        \\foundry.mod_hold_acquire("camera")
        \\foundry.mod_hold_acquire("camera")
    );
    try testing.expectEqual(@as(u32, 5), bound.made.count);
    try testing.expectEqual(@as(f32, 1), Fake.light.rotation.w);
    const grant: u32 = c.FOUNDRY_GRANT_CAMERA;
    try testing.expectEqual(@as(u64, grant), bound.made.things[4].bits);

    // Refused is not made, and a hold released is not held.
    Fake.answer = c.FOUNDRY_ERR_REFUSED;
    try bound.ok("local got, why = foundry.mod_hold_acquire('look') assert(got == nil and why == 'refused') assert(foundry.render3d_instance_create_ex('t:m', {}) == nil)");
    try testing.expectEqual(@as(u32, 5), bound.made.count);
    Fake.answer = c.FOUNDRY_OK;
    try bound.ok("foundry.mod_hold_release('camera')");
    try testing.expectEqual(@as(u32, 4), bound.made.count);

    // Gone by itself: the one call that names it alone forgets it.
    try bound.ok("local i = foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_destroy(i)");
    try testing.expectEqual(@as(u32, 4), bound.made.count);
    try testing.expectError(error.RuntimeFailed, bound.runtime.run(
        \\local i = foundry.render3d_instance_create_ex('t:m', {})
        \\foundry.render3d_instance_set_world(i, {}, 1)
    , .update));
    try testing.expectEqual(@as(u32, 5), bound.made.count);
    Fake.v10.render3d_instance_set_world = &struct {
        fn f(_: c.FoundryInstance, _: [*c]const c.FoundryMat4) callconv(.c) c.FoundryResult {
            return c.FOUNDRY_ERR_INVALID_HANDLE;
        }
    }.f;
    try bound.refused("foundry.render3d_instance_set_world(foundry.render3d_instance_create_ex('t:m', {}), {})", "stale_handle");
    try testing.expectEqual(@as(u32, 5), bound.made.count);
}

test "a full ledger answers limit before anything is made" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    bound.made.count = c.FOUNDRY_SCRIPT_MAX_MADE - 2;
    for (bound.made.things[0..bound.made.count], 0..) |*thing, i| thing.* = .{ .kind = c.SCRIPT_MADE_LIGHT, .extra = 0, .bits = 10_000 + i };
    Fake.lights = 2;
    // Room for the instance and for one of the two lights it places: none is made.
    try bound.ok("local i = foundry.render3d_instance_create_ex('t:m', {}) local got, why = foundry.render3d_model_lights_create(i) assert(got == nil and why == 'limit')");
    try testing.expectEqual(@as(u32, c.FOUNDRY_SCRIPT_MAX_MADE - 1), bound.made.count);
    try bound.ok("assert(foundry.mod_hold_acquire('camera'))");
    const before = Fake.calls;
    try bound.ok("local got, why = foundry.render3d_light_create_ex({ kind = 'point' }) assert(got == nil and why == 'limit')");
    try testing.expectEqual(before, Fake.calls);
    try testing.expectEqual(@as(u32, c.FOUNDRY_SCRIPT_MAX_MADE), bound.made.count);
}

test "clearing ends each thing once, newest first, what shows before what is held" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    try bound.ok("foundry.mod_hold_acquire('camera') foundry.render3d_light_create_ex({ kind = 'point' }) foundry.render3d_instance_create_ex('t:m', {}) foundry.render3d_instance_create_ex('t:m', {})");
    // What may end anywhere is not touched when only the rest is asked for.
    script.clearMade(&bound.made, &Fake.v10, .{ .bits = 1 }, .initMany(&.{ .frame, .tick }));
    try testing.expectEqual(@as(u32, 4), bound.made.count);
    script.clearMade(&bound.made, &Fake.v10, .{ .bits = 1 }, .initFull());
    try testing.expectEqualStrings("iilh", Fake.ended[0..Fake.ended_count]);
    try testing.expectEqual(@as(u32, 0), bound.made.count);
    // An answer that is not OK is no reason to keep one.
    try bound.ok("foundry.render3d_instance_create_ex('t:m', {})");
    Fake.answer = c.FOUNDRY_ERR_INVALID_HANDLE;
    script.clearMade(&bound.made, &Fake.v10, .{ .bits = 1 }, .initOne(.either));
    try testing.expectEqual(@as(u32, 0), bound.made.count);
}

test "setup changes the world, on the preparation budget, and a handle is no state" {
    var bound: Bound = .{};
    try bound.init();
    defer bound.deinit();
    try bound.runtime.loadModule(
        \\return { state_version = 1, init = function() return {} end, update = function() end,
        \\setup = function(state, own) for i = 1, 60000 do local x = i end own.a = foundry.world_create_entity() state.b = foundry.render3d_instance_create_ex("t:m", {}) end }
    , "t:main");
    try bound.runtime.initState();
    try testing.expect(bound.runtime.hasSetup());
    bound.runtime.setup() catch |err| {
        std.debug.print("{s}\n", .{bound.runtime.diagnostic()});
        return err;
    };
    try testing.expect(bound.runtime.metrics().prepare_instructions_peak > 100_000);
    try testing.expectError(error.ResultFailed, bound.runtime.stateSize());
    try testing.expectEqual(script.Category.contract, bound.runtime.category());

    for ([_]script.Phase{.prepare}) |phase| {
        try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.render3d_instance_create_ex('t:m', {})", phase));
        try testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), "may be called only in setup, update or frame") != null);
        try testing.expectError(error.RuntimeFailed, bound.runtime.run("foundry.world_spawn_scene('t:s')", phase));
        try testing.expect(std.mem.indexOf(u8, bound.runtime.diagnostic(), "may be called only in setup or update") != null);
    }
}

test "memory refused anywhere in making something leaves the ledger telling the truth" {
    var after: usize = 0;
    var refusals: usize = 0;
    while (after < 4096) : (after += 1) {
        var bound: Bound = .{};
        try bound.init();
        defer bound.deinit();
        bound.runtime.failAfterAllocations(after);
        const done = bound.runtime.run(
            \\local i = foundry.render3d_instance_create_ex("t:m", { translation = { x = 1, y = 2, z = 3 } })
            \\foundry.render3d_model_lights_create(i)
            \\foundry.render3d_light_create_ex({ kind = "spot", color = { x = 1, y = 1, z = 1 } })
            \\return 1
        , .update);
        // Whatever the engine made is in it, though Lua never saw the handle.
        try testing.expectEqual(Fake.next, bound.made.count);
        if (done) |_| break else |err| {
            try testing.expectEqual(error.MemoryLimit, err);
            refusals += 1;
        }
    }
    try testing.expect(refusals > 5 and after < 4096);
}
