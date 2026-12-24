//! M49's `gardener` (`docs/design/lua-3d.md` §1), the staged scripts themselves, in the room
//! `tinker_tests.zig` builds: its replay at any frame rate, its save, what it is without grants and
//! under low limits, beside `tinker`, edited as it runs, and what a fault leaves.
const std = @import("std");
const abi = @import("abi");
const core = @import("core");
const mod = @import("mod");
const scripting = @import("scripting");
const tinker = @import("tinker_tests.zig");
const Shop = tinker.Shop;
const Ending = tinker.Ending;
const options = @import("walk_test_options");
const Vec3 = core.math.Vec3;
const testing = std.testing;
const gpa = testing.allocator;

const gardener_id = core.ContentId.fromString("gardener:content");
const all = "gardener:content=all";
/// Below what it needs of nearly everything.
const low = "gardener:content=instances:2+lights:1+casting_lights:0+bodies:1+characters:0+meshes:0+jobs:0+emitters:0+nav_meshes:0+voices:0+screens:1";

fn who(shop: *Shop) abi.Mod {
    return .{ .bits = shop.scripts.packages[0].self };
}
fn used(shop: *Shop, resource: abi.Resource) u64 {
    return shop.native.host.used(who(shop), resource);
}
fn running(shop: *Shop) bool {
    return shop.scripts.running(gardener_id);
}
/// Its state as a save would keep it.
fn stateOf(shop: *Shop) []const u8 {
    shop.scripts.stateIntoStorage();
    return shop.native.storages.state(gardener_id).?.bytes;
}
/// Where the gardener stands, by the body that carries them.
fn feet(shop: *Shop) ?Vec3 {
    for (shop.native.host.characters3d) |owned| {
        if (!owned.owner.eql(who(shop))) continue;
        const character = shop.walk.world.character(.fromBits(owned.handle.bits)) orelse continue;
        const solid = shop.walk.world.body(character.body) orelse continue;
        return solid.pose.position.sub(.init(0, character.config.height / 2, 0));
    }
    return null;
}

/// Everything of the gardener's that a tick decides: its saved state, its bodies and where it stands.
fn hash(shop: *Shop, into: *std.hash.Wyhash) void {
    into.update(stateOf(shop));
    body(shop, into);
}
fn body(shop: *Shop, into: *std.hash.Wyhash) void {
    into.update(std.mem.asBytes(&used(shop, .instances)));
    if (feet(shop)) |f| into.update(std.mem.asBytes(&f));
    for (shop.native.host.bodies3d) |owned| {
        if (!owned.owner.eql(who(shop))) continue;
        const solid = shop.walk.world.body(.fromBits(owned.handle.bits)) orelse continue;
        into.update(std.mem.asBytes(&solid.pose));
    }
}

/// Presses the `n`th button there is, from the top. The panel starts with none in focus, so that it
/// takes no key from another mod's.
fn press(shop: *Shop, n: usize) void {
    shop.press(n + 1);
}

/// Of its water, in the air now.
fn drops(shop: *Shop) u32 {
    var n: u32 = 0;
    var it = shop.particles.emitters.iterator();
    while (it.next()) |entry| n += shop.particles.liveCount(entry.id) orelse 0;
    return n;
}

/// A log that keeps what a script is stopped for: the test runner fails a test for an error logged.
const Quiet = struct {
    const Manager = @typeInfo(@FieldType(scripting.Host, "manager")).optional.child;
    const Api = @typeInfo(@FieldType(Manager, "api")).pointer.child;
    const Write = @typeInfo(@typeInfo(@FieldType(Api, "log_write")).optional.child).pointer.child;
    const Args = @typeInfo(Write).@"fn".params;
    const Answer = @typeInfo(Write).@"fn".return_type.?;
    var api: Api = undefined;
    var errors: u32 = 0;

    fn write(_: Args[0].type.?, level: Args[1].type.?, _: Args[2].type.?) callconv(.c) Answer {
        if (level == @intFromEnum(abi.LogLevel.err)) errors += 1;
        return 0;
    }
    fn over(shop: *Shop) void {
        const slot = shop.scripts.manager.?.at(0).?;
        api = slot.api.*;
        api.log_write = &write;
        errors = 0;
        slot.api = &api;
    }
};

/// How many frames follow a tick.
const Pace = enum { none, one, three, uneven };
fn framesAfter(pace: Pace, tick: usize) usize {
    return switch (pace) {
        .none => 0,
        .one => 1,
        .three => 3,
        .uneven => if (tick % 7 == 0) 2 else @intFromBool(tick % 3 == 0),
    };
}

fn replay(ending: Ending, pace: Pace, grants: ?[]const u8) !u64 {
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true, .ending = ending, .grants = grants });
    defer shop.deinit();
    var into: std.hash.Wyhash = .init(0);
    for (0..1800) |tick| {
        try shop.step();
        hash(&shop, &into);
        for (0..framesAfter(pace, tick)) |_| shop.frame(.{});
    }
    try testing.expect(running(&shop));
    // The figures and what a save keeps of them, to the byte.
    var bytes = try shop.save();
    defer bytes.deinit(gpa);
    into.update(bytes.items);
    return into.final();
}

test "gardener: half a minute replays to the bit, at any frame rate and whenever background work ends" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    const first = try replay(.oldest, .one, null);
    try testing.expectEqual(first, try replay(.oldest, .none, null));
    try testing.expectEqual(first, try replay(.newest, .three, null));
    try testing.expectEqual(first, try replay(.waited, .uneven, null));
    try testing.expectEqual(first, try replay(.pool, .one, null));
}

test "gardener: they go round the garden, and the plant grows, flowers and is picked" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true });
    defer shop.deinit();
    const Work = enum { butt, bed, bench };
    const stands = std.EnumArray(Work, Vec3).init(.{ .butt = .init(-21.85, 0, 6.2), .bed = .init(-20, 0, 9.1), .bench = .init(-17.95, 0, 6.6) });
    const says = std.EnumArray(Work, []const u8).init(.{ .butt = "Filling the can.", .bed = "Watering the plant.", .bench = "Potting." });
    var seen: std.EnumSet(Work) = .initEmpty();
    var picked = false;
    var poured: u32 = 0;
    var falling: u32 = 0;
    for (0..4200) |_| {
        try shop.step();
        shop.frame(.{});
        for (std.enums.values(Work)) |work| if (shop.says(says.get(work))) {
            seen.insert(work);
            const off = feet(&shop).?.sub(stands.get(work));
            try testing.expect(@sqrt(off.x * off.x + off.z * off.z) < 0.35);
        };
        if (shop.says("Watering the plant.") and used(&shop, .voices) > 0) poured += 1;
        falling = @max(falling, drops(&shop));
        picked = picked or shop.says("1 plant picked so far.");
    }
    try testing.expectEqual(@as(usize, 3), seen.count());
    try testing.expect(picked);
    if (shop.sounds.mixer != null) try testing.expect(poured > 60);
    try testing.expect(falling > 30);
    // The garden, the lamp post, the barrow, the gardener and the plant; and one mesh, however often it grew.
    try testing.expectEqual(@as(u64, 5), used(&shop, .instances));
    try testing.expectEqual(@as(u64, 1), used(&shop, .meshes));
    // Nothing but the lamp's shadow, which nobody granted.
    try testing.expect(shop.says("1 thing was"));
}

test "gardener: a save loads into a fresh run, re-saves byte for byte, and both carry on alike" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var bytes = blk: {
        var shop: Shop = undefined;
        try shop.init(.{ .tinker = false, .gardener = true });
        defer shop.deinit();
        try shop.run(1000);
        break :blk try shop.save();
    };
    defer bytes.deinit(gpa);

    var ends: [2]u64 = undefined;
    for (&ends, [_]u64{ 200, 700 }) |*end, before| {
        var shop: Shop = undefined;
        try shop.init(.{ .tinker = false, .gardener = true });
        defer shop.deinit();
        try shop.run(before);
        try shop.load(bytes.items);
        var again = try shop.save();
        defer again.deinit(gpa);
        try testing.expectEqualSlices(u8, bytes.items, again.items);
        // Made again, and once: nothing of the run before the load is left beside it.
        var into: std.hash.Wyhash = .init(0);
        for (0..600) |_| {
            try shop.step();
            hash(&shop, &into);
        }
        try testing.expectEqual(@as(u64, 5), used(&shop, .instances));
        try testing.expectEqual(@as(u64, 1), used(&shop, .characters));
        try testing.expect(running(&shop));
        end.* = into.final();
    }
    try testing.expectEqual(ends[0], ends[1]);
}

test "gardener: with nothing granted the panel says so, has nothing to press, and the garden still runs" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true });
    defer shop.deinit();
    try shop.run(300);
    shop.frame(.{});
    try testing.expect(shop.says("You let me use nothing"));
    // The lamp's shadow, and nothing else.
    try testing.expect(shop.says("1 thing was"));
    for ([_][]const u8{ "Show me the garden", "Po polsku", "Shake the pad" }) |button| try testing.expect(!shop.says(button));
    press(&shop, 0);
    try testing.expect(!shop.says("Done."));
    for (std.enums.values(mod.Grant)) |grant| try testing.expect(shop.native.host.holds.get(grant) == null);
    try testing.expectEqual(@as(u64, 0), used(&shop, .casting_lights));
    try testing.expectEqual(@as(u64, 1), used(&shop, .lights));
    try testing.expectEqual(@as(u64, 5), used(&shop, .instances));
}

test "gardener: with everything granted each button does what it says" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true, .grants = all });
    defer shop.deinit();
    const host = &shop.native.host;
    try shop.run(120);
    shop.frame(.{});
    try testing.expect(shop.says("You let me use: the camera, the pointer"));
    try testing.expectEqual(@as(u64, 1), used(&shop, .casting_lights));

    press(&shop, 0); // the camera
    shop.frame(.{});
    try testing.expect(shop.says("Done.") and shop.says("Give the camera back"));
    try testing.expect(host.heldCamera() != null);
    press(&shop, 0);
    try testing.expect(host.heldCamera() == null);
    for ([_]mod.Grant{ .look, .mix, .pointer }, 1..) |grant, button| {
        if (grant == .mix and shop.sounds.mixer == null) continue;
        press(&shop, button);
        // A window may not be able to give up its pointer, which is an answer and not a refusal.
        try testing.expect(shop.says("Done.") or grant == .pointer);
        try testing.expect(host.holds.get(grant).?.eql(who(&shop)));
        press(&shop, button);
        try testing.expect(host.holds.get(grant) == null);
    }
    press(&shop, 4); // the lamp's shadow, off and on again
    try testing.expectEqual(@as(u64, 0), used(&shop, .casting_lights));
    press(&shop, 4);
    try testing.expectEqual(@as(u64, 1), used(&shop, .casting_lights));
    for (5..10) |button| {
        press(&shop, button);
        try testing.expect(!shop.says("You have not let me do that."));
    }
    press(&shop, 10); // the language
    shop.engine.beginFrame();
    shop.frame(.{});
    try testing.expect(shop.says("Ogrodnik") and shop.says("Pozwalasz mi"));
    try testing.expect(running(&shop));
}

test "gardener: under limits below its needs it leaves things out, says how many, and keeps running" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true, .grants = all, .limits = low });
    defer shop.deinit();
    for (0..400) |_| {
        try shop.step();
        shop.frame(.{});
    }
    try testing.expect(running(&shop));
    try testing.expect(shop.says("things were"));
    try testing.expect(shop.says("Nobody is here"));
    try testing.expect(shop.says("You let me use: the camera"));
    try testing.expectEqual(@as(u64, 2), used(&shop, .instances));
    try testing.expectEqual(@as(u64, 1), used(&shop, .bodies));
    try testing.expectEqual(@as(u64, 0), used(&shop, .characters) + used(&shop, .meshes) + used(&shop, .voices));
}

test "gardener: with no room for a job there is no plant, said once however often it asks" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true, .grants = all, .limits = "gardener:content=jobs:0" });
    defer shop.deinit();
    try shop.run(200);
    shop.frame(.{});
    try testing.expect(running(&shop) and shop.says("1 thing was"));
    try testing.expectEqual(@as(u64, 4), used(&shop, .instances));
    try testing.expectEqual(@as(u64, 0), used(&shop, .jobs) + used(&shop, .meshes));
}

/// The tinker's own simulation, to compare with and without the gardener.
fn tinkers(gardener: bool) !u64 {
    var shop: Shop = undefined;
    try shop.init(.{ .gardener = gardener, .grants = "tinker:content=all," ++ all });
    defer shop.deinit();
    var into: std.hash.Wyhash = .init(0);
    for (0..1200) |_| {
        try shop.step();
        shop.frame(.{});
        into.update(shop.place());
        into.update(std.mem.asBytes(&shop.work()));
        into.update(std.mem.asBytes(&shop.memory()));
    }
    if (gardener) {
        try testing.expect(shop.says("The tinker") and shop.says("The gardener"));
        try testing.expectEqual(@as(u32, 9), shop.native.instances.instances.count());
    }
    return into.final();
}

test "gardener: beside the tinker, in one host with a policy each, neither changes the other" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    try testing.expectEqual(try tinkers(false), try tinkers(true));
    const alone = try steps(false);
    try testing.expectEqual(alone, try steps(true));
}
/// The gardener's, with and without the tinker.
fn steps(beside: bool) !u64 {
    var shop: Shop = undefined;
    // One is granted everything and the other nothing, so a policy read for the wrong mod shows.
    try shop.init(.{ .tinker = beside, .gardener = true, .grants = "tinker:content=all" });
    defer shop.deinit();
    var into: std.hash.Wyhash = .init(0);
    for (0..1200) |_| {
        try shop.step();
        shop.frame(.{});
        // Not its state, which names its figure by a handle, and another mod's figure is there first.
        body(&shop, &into);
    }
    try testing.expect(shop.says("You let me use nothing"));
    return into.final();
}

test "gardener: an edit to any file is taken whole, and one that does not compile changes nothing" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true });
    defer shop.deinit();
    try shop.run(400);
    const files = [_][]const u8{
        "gardener/scripts/main.lua",   "gardener/scripts/places.lua", "gardener/scripts/garden.lua", "gardener/scripts/plant.lua",
        "gardener/scripts/person.lua", "gardener/scripts/panel.lua",  "plants/scripts/shape.lua",
    };
    var reloads: u32 = 0;
    for (files) |file| {
        const text = try shop.source(file);
        defer gpa.free(text);

        // Half a file, as an editor may leave it. What runs is untouched, and goes on.
        const state = try gpa.dupe(u8, stateOf(&shop));
        defer gpa.free(state);
        const poses = used(&shop, .instances);
        try shop.edit(file, text[0 .. text.len / 2]);
        shop.scripts.poll(shop.engine);
        try testing.expectEqual(reloads, shop.scripts.reloads);
        try testing.expect(running(&shop));
        try testing.expectEqualSlices(u8, state, stateOf(&shop));
        try testing.expectEqual(poses, used(&shop, .instances));
        try shop.run(5);

        // Finished: the state comes across, and everything is made again, once.
        const finished = try std.mem.concat(gpa, u8, &.{ "-- edited\n", text });
        defer gpa.free(finished);
        const before = try gpa.dupe(u8, stateOf(&shop));
        defer gpa.free(before);
        try shop.edit(file, finished);
        shop.scripts.poll(shop.engine);
        reloads += 1;
        try testing.expectEqual(reloads, shop.scripts.reloads);
        try testing.expectEqualSlices(u8, before, stateOf(&shop));
        for (0..120) |_| {
            try shop.step();
            shop.frame(.{});
        }
        try testing.expect(running(&shop) and shop.says("The gardener"));
        try testing.expectEqual(@as(u64, 5), used(&shop, .instances));
        try testing.expectEqual(@as(u64, 1), used(&shop, .characters));
        try testing.expectEqual(@as(u64, 1), used(&shop, .screens));
    }
    // And an edit does what it says: the barrow goes the other way round.
    const places = try shop.source("gardener/scripts/places.lua");
    defer gpa.free(places);
    const moved = try std.mem.replaceOwned(u8, gpa, places, "barrow_z = 11", "barrow_z = 10.5");
    defer gpa.free(moved);
    try shop.edit("gardener/scripts/places.lua", moved);
    try shop.run(2);
    var there = false;
    for (shop.native.host.bodies3d) |owned| {
        if (!owned.owner.eql(who(&shop))) continue;
        const solid = shop.walk.world.body(.fromBits(owned.handle.bits)) orelse continue;
        there = there or solid.pose.position.z == 10.5;
    }
    try testing.expect(there);
}

test "gardener: a reload of every asset is one replacement, which keeps the state and the garden whole" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true });
    defer shop.deinit();
    for (1..4) |times| {
        try shop.run(150);
        const before = try gpa.dupe(u8, stateOf(&shop));
        defer gpa.free(before);
        const stood = feet(&shop).?;
        try shop.reload();
        shop.scripts.poll(shop.engine);
        shop.scripts.poll(shop.engine);
        try testing.expectEqual(@as(u32, @intCast(times)), shop.scripts.reloads);
        try testing.expectEqualSlices(u8, before, stateOf(&shop));
        try shop.run(1);
        const moved = feet(&shop).?.sub(stood);
        try testing.expect(moved.length() < 0.1);
        try shop.run(60);
        try testing.expect(running(&shop));
        try testing.expectEqual(@as(u64, 5), used(&shop, .instances));
        try testing.expectEqual(@as(u64, 1), used(&shop, .characters));
    }
}

test "gardener: a script that faults leaves its entities and nothing else, and the tinker works on" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .gardener = true, .grants = "tinker:content=all," ++ all });
    defer shop.deinit();
    try shop.run(200);
    shop.press(9); // the camera: the tinker's nine buttons come first
    try testing.expect(shop.native.host.holds.get(.camera).?.eql(who(&shop)));
    Quiet.over(&shop);
    const entities = shop.orrery.world.entityCount();
    const main = try shop.source("gardener/scripts/main.lua");
    defer gpa.free(main);
    const broken = try std.mem.replaceOwned(u8, gpa, main, "garden.roll(state, own)", "if step.tick > 230 then error('pulled up') end garden.roll(state, own)");
    defer gpa.free(broken);
    try shop.edit("gardener/scripts/main.lua", broken);
    try shop.run(20);
    try testing.expect(running(&shop));
    const strokes = shop.work().visits;
    for (0..900) |_| {
        try shop.step();
        shop.frame(.{});
    }
    try testing.expect(!running(&shop));
    try testing.expectEqual(@as(u32, 1), Quiet.errors);
    inline for (@typeInfo(abi.Limits).@"struct".fields) |field|
        try testing.expectEqual(@as(u64, 0), used(&shop, @field(abi.Resource, field.name)));
    for (std.enums.values(mod.Grant)) |grant| if (shop.native.host.holds.get(grant)) |holder| try testing.expect(!holder.eql(who(&shop)));
    try testing.expectEqual(entities, shop.orrery.world.entityCount());
    try testing.expect(shop.work().visits > strokes);
    try testing.expectEqual(@as(u32, 4), shop.native.instances.instances.count());

    // Put right, it carries on from where it stopped.
    try shop.edit("gardener/scripts/main.lua", main);
    try shop.run(90);
    try testing.expect(running(&shop));
    try testing.expectEqual(@as(u64, 5), used(&shop, .instances));
    try testing.expectEqual(entities, shop.orrery.world.entityCount());
}

test "gardener: the barrow carries whoever stands on it" {
    if (comptime !options.available or !scripting.available) return error.SkipZigTest;
    var shop: Shop = undefined;
    try shop.init(.{ .tinker = false, .gardener = true });
    defer shop.deinit();
    try shop.step();
    try shop.walk.teleport(.init(-22.6, 0.25, 11));
    try shop.run(400);
    const now = shop.walk.result.feet;
    try testing.expectApproxEqAbs(@as(f32, -17.4), now.x, 0.05);
    try testing.expectApproxEqAbs(@as(f32, 0.24), now.y, 0.02);
}
