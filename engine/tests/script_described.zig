//! Binding 3's first calls against the real table (`docs/design/lua-3d.md` §3, M49 Step 1).
//!
//! The package is an ordinary one, run by the manager as a registered system, so the host knows
//! which mod is asking exactly as it does in a game. Its script reads the program it is in, its own
//! grants and limits, and the tick's input, and says what it found in its state's one field.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const rhi = @import("rhi");
const input = @import("input");
const app = @import("app");
const abi = @import("abi");
const script = @import("script");
const saves = @import("script_saves.zig");

const testing = std.testing;
const gpa = testing.allocator;
const Table = abi.TableOf(abi.HostOf(app.EngineOf(platform.null_backend.Platform, rhi.null_backend.Device)));

const actions =
    \\foundry:input_context t:context.walk { priority 10 }
    \\foundry:input_action t:action.jump {
    \\    kind "button"
    \\    contexts [ t:context.walk ]
    \\    bindings [ { source "key.space" } { source "pad.south" } ]
    \\}
;

fn cid(text: []const u8) core.ContentId {
    return core.ContentId.fromString(text);
}

/// A frame in which W is pressed, and a step that sees it held with Space.
const Player = struct {
    store: input.map.Fixture,
    map: input.Map = .empty,
    actions: input.Actions = undefined,
    frame_input: platform.InputSnapshot = .{},
    tick_input: platform.InputSnapshot = .{},
    frame_actions: input.Frame = .empty,
    tick_actions: input.Frame = .empty,
    overrides: input.Overrides = .empty,
    sources: app.InputSources = undefined,

    fn init(self: *Player) !void {
        self.* = .{ .store = .init() };
        try self.store.add("t", actions);
        self.map = try self.store.build();
        self.actions = .init(&self.map);
        try self.actions.enable(cid("t:context.walk"));
        for ([_]platform.Key{ .w, .space }) |key| platform.key.setKey(&self.tick_input.keys_held, key, true);
        self.tick_input.focused = true;
        self.tick_input.mouse.motion = .{ .x = 3, .y = -1 };
        self.tick_input.mouse.motion_unit = .counts;
        self.tick_input.gamepads[1] = .{ .connected = true, .handle = .{ .index = 1, .generation = 2 }, .kind = .playstation, .face = .{ .cross, .circle, .square, .triangle } };
        self.tick_input.gamepads[1].axes[@intFromEnum(platform.GamepadAxis.left_y)] = 0.5;
        self.frame_actions = self.actions.evaluate(&self.frame_input, .{}).*;
        self.tick_actions = self.actions.evaluate(&self.tick_input, .{}).*;
        self.sources = .{
            .frame = .{ .input = &self.frame_input, .actions = &self.frame_actions },
            .tick = .{ .input = &self.tick_input, .actions = &self.tick_actions },
            .map = &self.map,
            .actions = &self.actions,
            .overrides = &self.overrides,
        };
    }

    fn deinit(self: *Player) void {
        self.overrides.deinit(gpa);
        self.map.deinit(gpa);
        self.store.deinit();
    }
};

fn policyFor(_: ?*anyopaque, id: core.ContentId) abi.Policy {
    if (!id.eql(cid("demo:mod"))) return .{};
    return .{ .grants = .initMany(&.{ .camera, .rumble }), .limits = .{ .lights = 7 } };
}

/// Spawns one lamp when everything it read was right; a failed assert stops the script instead.
fn reading(comptime body: []const u8) []const u8 {
    return "return { state_version = 1, init = function() return {} end, update = function(state, step)\n" ++
        body ++ "\nfoundry.world_spawn('demo:lamp') end }";
}

fn expectRuns(source: []const u8, extras: saves.Session.Extras) !void {
    var s: saves.Session = undefined;
    try s.initWith(saves.package_v1, source, 3, extras);
    defer s.deinit();
    s.tick(1, 2);
    if (s.slot.status != .ready) std.debug.print("{s}\n", .{s.slot.message_buf[0..200]});
    try testing.expectEqual(script.Status.ready, s.slot.status);
    try testing.expectEqual(@as(usize, 2), s.world.entityCount());
}

test "a script reads a key, an action, the mouse and a pad as the tick sees them" {
    var player: Player = undefined;
    try player.init();
    defer player.deinit();
    try expectRuns(reading(
        \\local keys = foundry.input_keyboard()
        \\assert(keys.focused and keys.held.w and keys.held.space and not keys.held.a)
        \\assert(not keys.pressed.w and not keys.modifiers.shift)
        \\assert(foundry.input_key_from_name("w") == "w" and foundry.input_key_name("left_shift") == "left_shift")
        \\assert(foundry.input_key_label("w") == "w")
        \\local none, why = foundry.input_key_from_name("hyper")
        \\assert(none == nil and why == "not_found")
        \\local mouse = foundry.input_mouse()
        \\assert(mouse.motion_unit == "counts" and mouse.motion_x == 3 and mouse.motion_y == -1)
        \\assert(not mouse.captured and not mouse.buttons_held.left)
        \\local slots = foundry.input_gamepad_slots()
        \\assert(slots == 4)
        \\local pad = foundry.input_gamepad(1)
        \\assert(pad.connected and pad.kind == "playstation" and pad.axes.left_y == 0.5 and pad.face[2] == "circle")
        \\assert(not foundry.input_gamepad(0).connected)
        \\local jump = foundry.input_action("t:action.jump")
        \\assert(jump.held and jump.kind == "button" and jump.value_x == 1)
        \\assert(foundry.input_action_binding_count("t:action.jump") == 2)
        \\local second = foundry.input_action_binding("t:action.jump", 1)
        \\assert(second.source == "pad.south" and not second.overridden)
        \\assert(foundry.input_context_enabled("t:context.walk") == true)
        \\none, why = foundry.input_action("t:action.fly")
        \\assert(none == nil and why == "not_found")
    ), .{ .input = &player.sources });
}

test "a script reads its own grants and limits, and the program it is in" {
    try expectRuns(reading(
        \\assert(foundry.mod_granted("camera") == true and foundry.mod_granted("music") == false)
        \\assert(foundry.mod_hold_acquire("camera") == true)
        \\assert(foundry.mod_hold_release("camera") == true)
        \\local none, why = foundry.mod_hold_acquire("music")
        \\assert(none == nil and why == "refused")
        \\local limits = foundry.mod_limits()
        \\assert(limits.lights.limit == 7 and limits.lights.used == 0 and limits.size == nil)
        \\local info = foundry.host_info()
        \\assert(info.application == foundry.id_from_string("demo:game") and info.application_version == 4)
        \\assert(info.has_window == true and info.renderer == "vulkan" and info.os ~= "unknown")
    ), .{
        .policy = .{ .of = &policyFor },
        .info = .{ .application = cid("demo:game"), .application_version = 4, .renderer = .vulkan, .has_window = true },
    });
}

test "a host with no input answers unavailable, and a package with no policy has no grant" {
    try expectRuns(reading(
        \\local none, why = foundry.input_keyboard()
        \\assert(none == nil and why == "unavailable")
        \\none, why = foundry.input_action("t:action.jump")
        \\assert(none == nil and why == "unavailable")
        \\assert(foundry.mod_granted("camera") == false)
        \\none, why = foundry.host_info()
        \\assert(none == nil and why == "unavailable")
    ), .{});
}

test "a grant asked for before the package has a tick is a contract error" {
    var s: saves.Session = undefined;
    try s.initWith(saves.package_v1, reading(""), 3, .{ .policy = .{ .of = &policyFor } });
    defer s.deinit();
    var ledger: script.Ledger = std.mem.zeroes(script.Ledger);
    var made: script.Made = std.mem.zeroes(script.Made);
    var runtime: script.Runtime = .{};
    try runtime.init(gpa, .{ .get_api = @ptrCast(&Table.getApi), .self = s.self.bits, .ledger = &ledger, .made = &made, .binding = 3 });
    defer runtime.deinit();
    try testing.expectError(error.RuntimeFailed, runtime.run("foundry.mod_granted('camera') return 1", .prepare));
    try testing.expectEqual(script.Category.contract, runtime.category());
    // The host's own answer, had the binding not asked first: outside the package's system it is
    // not that package asking.
    try testing.expectEqual(@as(i64, 1), try runtime.run(
        "local a, why = foundry.mod_granted('camera') return (a == nil and why == 'refused') and 1 or 0",
        .update,
    ));
}
