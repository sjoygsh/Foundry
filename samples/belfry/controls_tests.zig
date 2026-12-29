//! The belfry's actions against its compiled package: a tick's intent from keys, mouse and pad, the
//! guard over a change of context, what a prompt calls a button, and the records' refusals.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const input = @import("input");
const platform = @import("platform");
const options = @import("belfry_test_options");
const controls = @import("controls.zig");
const Driver = @import("menu_driver.zig").Driver;
const Text = @import("text.zig").Text;
const ids = controls.ids;
const t = std.testing;

const feel: controls.Feel = .{ .mouse_radians = 0.01, .stick_yaw = 6, .stick_pitch = 3 };

fn hold(s: *platform.InputSnapshot, k: platform.Key) void {
    platform.key.setKey(&s.keys_held, k, true);
}

fn press(s: *platform.InputSnapshot, k: platform.Key) void {
    hold(s, k);
    platform.key.setKey(&s.keys_pressed, k, true);
}

fn pad(s: *platform.InputSnapshot, button: platform.GamepadButton, pressed: bool) void {
    s.gamepads[0].connected = true;
    s.gamepads[0].handle = .{ .index = 0, .generation = 1 };
    s.gamepads[0].buttons_held.set(@intFromEnum(button));
    if (pressed) s.gamepads[0].buttons_pressed.set(@intFromEnum(button));
}

test "belfry: every action and context loads with no warning, and each listed one can be rebound" {
    if (comptime !options.available) return error.SkipZigTest;
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try t.expectEqual(0, d.map.warnings.len);
    try t.expectEqual(2, d.map.contexts.len);
    // The rows, and Look and Pause, which are not offered.
    try t.expectEqual(controls.rows.len + 2, d.map.actions.len);
    for (controls.rows) |r| try t.expect(d.map.action(r.id).?.rebindable);
    for ([_]core.ContentId{ ids.look, ids.pause }) |id| try t.expect(!d.map.action(id).?.rebindable);
    const read: controls.Feel = .read(&d.store);
    try t.expect(read.mouse_radians > 0 and read.stick_yaw > 0 and read.stick_pitch > 0 and read.rumble.ms > 0);
    try t.expect(d.sizes.len >= 3);
}

test "belfry: a tick's intent is the same from keys, the mouse and a pad" {
    if (comptime !options.available) return error.SkipZigTest;
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    try t.expect(controls.syncContexts(&d.actions, true));
    try t.expect(!controls.syncContexts(&d.actions, true));
    const look: controls.Look = .{ .feel = feel, .sensitivity = 2 };

    var s: platform.InputSnapshot = .{};
    hold(&s, .w);
    hold(&s, .d);
    hold(&s, .left_shift);
    press(&s, .space);
    press(&s, .e);
    press(&s, .q);
    // Right and down by ten counts.
    s.mouse.motion = .init(10, 10);
    var i = controls.intentOf(d.actions.evaluate(&s, .{}), look);
    try t.expect(i.move.x > 0 and i.move.y > 0 and i.run and i.jump and i.use and i.drop);
    try t.expectApproxEqAbs(-0.2, i.look_yaw, 1e-6);
    try t.expectApproxEqAbs(-0.2, i.look_pitch, 1e-6);
    // Inverted turns the pitch alone, and a pointer that is not captured does not look.
    i = controls.intentOf(d.actions.evaluate(&s, .{}), .{ .feel = feel, .invert = true });
    try t.expectApproxEqAbs(-0.1, i.look_yaw, 1e-6);
    try t.expectApproxEqAbs(0.1, i.look_pitch, 1e-6);
    i = controls.intentOf(d.actions.evaluate(&s, .{}), .{ .feel = feel, .captured = false });
    try t.expectEqual(0, i.look_yaw);

    s = .{};
    pad(&s, .south, true);
    pad(&s, .west, true);
    s.gamepads[0].axes[@intFromEnum(platform.GamepadAxis.left_y)] = 1;
    s.gamepads[0].axes[@intFromEnum(platform.GamepadAxis.right_x)] = 1;
    s.gamepads[0].axes[@intFromEnum(platform.GamepadAxis.right_trigger)] = 1;
    i = controls.intentOf(d.actions.evaluate(&s, .{}), .{ .feel = feel });
    try t.expect(i.move.y > 0.9 and i.move.x == 0 and i.run and i.jump and i.use and !i.drop);
    // A held stick turns by the tick: six radians a second, a sixtieth of it.
    try t.expectApproxEqAbs(-0.1, i.look_yaw, 1e-5);
    try t.expectEqual(0, i.look_pitch);

    // In a menu the keeper reads nothing.
    _ = controls.syncContexts(&d.actions, false);
    i = controls.intentOf(d.actions.evaluate(&s, .{}), .{ .feel = feel });
    try t.expect(i.move.length() == 0 and !i.jump and !i.run and i.look_yaw == 0);
}

test "belfry: the button that chose New game does not jump" {
    if (comptime !options.available) return error.SkipZigTest;
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    var guard: controls.Guard = .{};
    var s: platform.InputSnapshot = .{};
    pad(&s, .south, true);
    _ = controls.syncContexts(&d.actions, false);
    _ = d.actions.evaluate(&s, .{});
    // Held on into play.
    s.gamepads[0].buttons_pressed = @TypeOf(s.gamepads[0].buttons_pressed).initEmpty();
    try t.expect(controls.syncContexts(&d.actions, true));
    guard.arm(&d.map, &s);
    var frame = d.actions.evaluate(&s, .{});
    guard.update(frame);
    var i = controls.intentOf(frame, .{ .feel = feel });
    guard.apply(frame, &i);
    try t.expect(!i.jump);
    // Let go, and pressed again: a jump.
    s = .{};
    guard.update(d.actions.evaluate(&s, .{}));
    pad(&s, .south, true);
    frame = d.actions.evaluate(&s, .{});
    guard.update(frame);
    i = controls.intentOf(frame, .{ .feel = feel });
    guard.apply(frame, &i);
    try t.expect(i.jump);
    // Let go again before any tick has run: the tick that comes still finds the press, and is not to jump.
    _ = controls.syncContexts(&d.actions, false);
    _ = d.actions.evaluate(&s, .{});
    _ = controls.syncContexts(&d.actions, true);
    guard.arm(&d.map, &s);
    frame = d.actions.evaluate(&s, .{});
    guard.update(frame);
    var ticks: input.TickView = .{};
    ticks.feed(frame, &s);
    s = .{};
    frame = d.actions.evaluate(&s, .{});
    guard.update(frame);
    ticks.feed(frame, &s);
    const seen = ticks.take().actions;
    try t.expect(seen.state(ids.jump).pressed);
    i = controls.intentOf(seen, .{ .feel = feel });
    guard.apply(seen, &i);
    try t.expect(!i.jump);
    // And the next press is one.
    pad(&s, .south, true);
    frame = d.actions.evaluate(&s, .{});
    guard.update(frame);
    i = controls.intentOf(frame, .{ .feel = feel });
    guard.apply(frame, &i);
    try t.expect(i.jump);
}

test "belfry: a prompt names the button on the device in use, as that pad prints it" {
    if (comptime !options.available) return error.SkipZigTest;
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    const words: Text = .{ .arena = d.arena.allocator(), .strings = &d.strings };
    var device: controls.LastDevice = .{};
    var s: platform.InputSnapshot = .{};
    press(&s, .e);
    device.note(&s);
    try t.expectEqualStrings("e", try controls.actionLabel(words, &d.map, ids.use, device, &s, null));
    s = .{};
    pad(&s, .west, true);
    s.gamepads[0].kind = .playstation;
    s.gamepads[0].face = .{ .cross, .circle, .square, .triangle };
    device.note(&s);
    const square = try words.word("face.square");
    try t.expectEqualStrings(square, try controls.actionLabel(words, &d.map, ids.use, device, &s, null));
    try t.expectEqual(0, d.strings.report().missing);
}

test "belfry: a look record that is missing or out of range turns nothing" {
    const gpa = t.allocator;
    const bad = [_][]const u8{
        "controls belfry:controls.main { mouse_radians 5 stick_yaw 1 stick_pitch 1 caught_rumble_low 0 caught_rumble_high 0 caught_rumble_ms 1 }",
        "controls belfry:controls.main { mouse_radians 0.01 stick_yaw -1 stick_pitch 1 caught_rumble_low 0 caught_rumble_high 0 caught_rumble_ms 1 }",
        "controls belfry:controls.main { mouse_radians 0.01 stick_yaw 1 stick_pitch 1 caught_rumble_low 7 caught_rumble_high 0 caught_rumble_ms 1 }",
        "controls belfry:controls.other { mouse_radians 0.01 stick_yaw 1 stick_pitch 1 caught_rumble_low 0 caught_rumble_high 0 caught_rumble_ms 1 }",
    };
    for (bad) |record| {
        const source = try std.mem.concat(gpa, u8, &.{ "@schema controls { mouse_radians f32 stick_yaw f32 stick_pitch f32 caught_rumble_low f32 caught_rumble_high f32 caught_rumble_ms u32 }\n", record });
        defer gpa.free(source);
        var schemas: data.Registry = .init(gpa, .default);
        defer schemas.deinit(gpa);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        var doc = try data.parser.parse(gpa, "bad.fdt", source, .{ .namespace = "belfry" }, &diags);
        defer doc.deinit(gpa);
        var compiled = try data.check.Package.init(gpa, "belfry:content", 1, .default);
        defer compiled.deinit(gpa);
        try compiled.addDocument(gpa, &doc, &schemas, &diags);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try data.fpk.write(gpa, &compiled, &schemas, &bytes);
        var store: data.Store = .init(gpa, .default);
        defer store.deinit(gpa);
        _ = try store.add(gpa, "belfry:content", bytes.items, &schemas, &diags);
        try t.expect(!diags.failed);
        try t.expectEqual(controls.Feel{}, controls.Feel.read(&store));
    }
}

test "belfry: Escape still pauses while somebody types in a mod's text field, and nothing else they type is heard" {
    if (comptime !options.available) return error.SkipZigTest;
    const d = try Driver.init(t.allocator);
    defer d.deinit();
    _ = controls.syncContexts(&d.actions, true);
    var s: platform.InputSnapshot = .{};
    press(&s, .e);
    press(&s, .space);
    try t.expect(controls.keyboardTaken(false, true, &s));
    var f = d.actions.evaluate(&s, .{ .blocked = .{ .keyboard = controls.keyboardTaken(false, true, &s) } });
    try t.expect(!f.state(ids.use).held and !f.state(ids.jump).held);
    s = .{};
    press(&s, .escape);
    f = d.actions.evaluate(&s, .{ .blocked = .{ .keyboard = controls.keyboardTaken(false, true, &s) } });
    try t.expect(f.state(ids.pause).pressed);
    // A script's window hears no key at all, and nobody typing takes none.
    try t.expect(controls.keyboardTaken(true, false, &s));
    try t.expect(!controls.keyboardTaken(false, false, &.{}));
}
