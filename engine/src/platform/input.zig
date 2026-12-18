//! The per-frame input snapshot, and the accumulator that builds it.
//!
//! **Input is captured once per frame into an immutable snapshot. Simulation reads
//! the snapshot and never queries the device.** This is not tidiness; it is the
//! mechanism that makes I9 achievable:
//!
//! * Two simulation ticks inside one frame see identical input, rather than whatever
//!   the OS happened to deliver between them.
//! * The simulation's inputs become a *value* that can be recorded, replayed, or
//!   eventually sent over a network — with no redesign.
//!
//! Live device state remains available to non-simulation code (debug tools, editor
//! UI), which is fine, because those do not affect simulation outcomes.
//!
//! The accumulator lives here rather than in a backend so that every backend produces
//! identical semantics from the same event sequence. A backend translates OS events
//! into `Event` values and feeds them in; it does not get to invent its own idea of
//! what "pressed this frame" means.
//!
//! Design: `docs/design/platform-interface.md` §4.

const std = @import("std");
const core = @import("core");
const gamepad = @import("gamepad.zig");
const key = @import("key.zig");
const event = @import("event.zig");
const window = @import("window.zig");

const Vec2 = core.math.Vec2;
const Key = key.Key;
const MouseButton = key.MouseButton;

/// How captured motion is measured, the host's choice (`input.md` §3, ADR-0089).
///
/// One mode for the platform, not per window, while the engine has one game window.
pub const MotionMode = enum {
    /// The device's own counts: unscaled by the OS pointer speed and without its acceleration,
    /// so one mouse moved one distance gives one number on every platform that can deliver
    /// them. The default.
    raw,
    /// The OS's own ballistics, as a desktop pointer moves.
    system,
};

/// What `MouseState.motion` holds in one snapshot.
pub const MotionUnit = enum {
    /// Logical points, as a desktop pointer moves: uncaptured motion, captured motion in
    /// `system`, and captured motion on a platform that cannot deliver raw counts.
    points,
    /// The device's own counts. Counts per inch is the mouse's and no OS reports it, so this
    /// is not converted to a physical unit.
    counts,
};

/// The unit captured motion arrives in, given the mode asked for and whether the backend can
/// deliver raw counts at all. **What is true, never what was asked for**: a backend that cannot
/// honour `raw` reports `points` rather than labelling its points counts.
pub fn capturedUnit(mode: MotionMode, raw_available: bool) MotionUnit {
    return switch (mode) {
        .raw => if (raw_available) .counts else .points,
        .system => .points,
    };
}

/// Mouse state for one frame.
///
/// Position is reported in both units for the same reason window size is: UI layout
/// works in points and anything hit-testing the rendered image works in pixels, and
/// silently picking one is how the "off by the scale factor on a Retina display" bug
/// gets in (see `window.WindowInfo`).
pub const MouseState = struct {
    /// Logical position (points), relative to the focused window's top-left.
    position: Vec2 = .{},
    /// The same position in device pixels.
    position_pixels: Vec2 = .{},
    /// Total movement since the previous snapshot, in `motion_unit`. Summed across every
    /// motion event in the frame, so a fast flick is not lost to sampling.
    motion: Vec2 = .{},
    /// What `motion` holds: `points` uncaptured, and while captured whatever the backend
    /// delivers in the platform's `MotionMode`. A sum never mixes units: motion in one unit
    /// is dropped when motion in another arrives in the same frame, which happens only in the
    /// frame a capture begins or ends or the mode changes.
    motion_unit: MotionUnit = .points,
    /// Total wheel movement since the previous snapshot, in notches.
    wheel: Vec2 = .{},
    /// Whether the pointer was captured at snapshot time: hidden, held inside the window,
    /// with `motion` relative and unbounded and both positions frozen where they were.
    /// **What is true, not what was asked for**: the window system can refuse a capture or
    /// end one, and losing keyboard focus always ends it (`playable3d.md` §4.2).
    captured: bool = false,

    buttons_held: key.ButtonSet = key.empty_buttons,
    buttons_pressed: key.ButtonSet = key.empty_buttons,
    buttons_released: key.ButtonSet = key.empty_buttons,
    /// The click count of this frame's last primary (left) press, from the window system:
    /// 2 or more is a double-click by the user's own setting, which no timer of Foundry's would
    /// match (`game-ui.md` §4). Zero when the primary button was not pressed this frame.
    clicks: u8 = 0,

    pub fn isHeld(self: MouseState, b: MouseButton) bool {
        return key.buttonIsSet(self.buttons_held, b);
    }
    pub fn wasPressed(self: MouseState, b: MouseButton) bool {
        return key.buttonIsSet(self.buttons_pressed, b);
    }
    pub fn wasReleased(self: MouseState, b: MouseButton) bool {
        return key.buttonIsSet(self.buttons_released, b);
    }
};

/// One frame of input, by value.
///
/// Both kinds of information are here deliberately. *State* (`keys_held`) answers
/// "what is currently true"; deriving it from events alone makes every consumer keep
/// its own tracking and get focus loss wrong. *Edges* (`keys_pressed`,
/// `keys_released`) answer "what changed this frame"; deriving them from state alone
/// loses a press that begins and ends inside one frame.
///
/// Contains no pointers and no allocation, so it can be copied, stored for a replay
/// log, or compared against a recorded one.
pub const InputSnapshot = struct {
    keys_held: key.KeySet = key.empty_keys,
    keys_pressed: key.KeySet = key.empty_keys,
    keys_released: key.KeySet = key.empty_keys,
    modifiers: key.Modifiers = .{},
    mouse: MouseState = .{},
    /// True when a window had keyboard focus at capture time. Games pause on focus
    /// loss; without this they would need to track focus events themselves.
    focused: bool = false,
    /// The four pad slots, by slot (`gamepad.Slots`). A slot's state belongs to the pad its
    /// `handle` names.
    gamepads: [gamepad.max_gamepads]gamepad.GamepadState = @splat(.{}),

    pub fn isHeld(self: *const InputSnapshot, k: Key) bool {
        return key.keyIsSet(self.keys_held, k);
    }
    pub fn wasPressed(self: *const InputSnapshot, k: Key) bool {
        return key.keyIsSet(self.keys_pressed, k);
    }
    pub fn wasReleased(self: *const InputSnapshot, k: Key) bool {
        return key.keyIsSet(self.keys_released, k);
    }

    /// The slot `pad` sits in, while it is still the pad there and connected; null for a stale
    /// handle, which is how a game learns its pad has gone or been replaced.
    pub fn gamepadState(self: *const InputSnapshot, pad: gamepad.GamepadHandle) ?*const gamepad.GamepadState {
        if (pad.isNone() or pad.index >= gamepad.max_gamepads) return null;
        const state = &self.gamepads[pad.index];
        if (!state.connected or !state.handle.eql(pad)) return null;
        return state;
    }

    /// True when nothing at all is held or changed. Useful for tests and for asserting
    /// that a replay's first frame is clean. Pad axes are positions, like the mouse's, and do
    /// not count; pad buttons do.
    pub fn isIdle(self: *const InputSnapshot) bool {
        for (self.gamepads) |pad| {
            if (pad.buttons_held.count() != 0 or pad.buttons_pressed.count() != 0 or pad.buttons_released.count() != 0) return false;
        }
        return self.keys_held.count() == 0 and
            self.keys_pressed.count() == 0 and
            self.keys_released.count() == 0 and
            self.mouse.buttons_held.count() == 0 and
            self.mouse.buttons_pressed.count() == 0 and
            self.mouse.buttons_released.count() == 0;
    }
};

/// Turns a stream of events into snapshots.
///
/// Held state persists across frames; edges and deltas accumulate within a frame and
/// are cleared by `capture`. A backend calls `apply` for every event it produces
/// during its event pump, then `capture` once.
pub const Accumulator = struct {
    /// Continuous state, carried between frames.
    held: key.KeySet = key.empty_keys,
    buttons_held: key.ButtonSet = key.empty_buttons,
    modifiers: key.Modifiers = .{},
    position: Vec2 = .{},
    position_pixels: Vec2 = .{},
    focused: bool = false,
    /// Set by the backend, which knows which window holds the pointer and when the window
    /// system took it back. While it is set, positions do not move.
    captured: bool = false,
    /// The unit captured motion arrives in, set by the backend from its `MotionMode` and what
    /// its window system can deliver (`capturedUnit`).
    captured_unit: MotionUnit = .points,

    /// Edges and deltas, cleared every `capture`.
    pressed: key.KeySet = key.empty_keys,
    released: key.KeySet = key.empty_keys,
    buttons_pressed: key.ButtonSet = key.empty_buttons,
    buttons_released: key.ButtonSet = key.empty_buttons,
    motion: Vec2 = .{},
    /// The unit `motion` is summed in.
    motion_unit: MotionUnit = .points,
    wheel: Vec2 = .{},
    /// The last primary press's click count this frame (`MouseState.clicks`).
    clicks: u8 = 0,

    /// Each slot's state, held and edges alike; the edges are cleared every `capture`.
    pads: [gamepad.max_gamepads]gamepad.GamepadState = @splat(.{}),

    pub const init: Accumulator = .{};

    /// The live slot a pad event names, or null when the handle is not the pad seated there. An
    /// event for a pad that has since left is dropped rather than applied to its successor.
    fn livePad(self: *Accumulator, pad: gamepad.GamepadHandle) ?*gamepad.GamepadState {
        if (pad.isNone() or pad.index >= gamepad.max_gamepads) return null;
        const state = &self.pads[pad.index];
        if (!state.connected or !state.handle.eql(pad)) return null;
        return state;
    }

    /// The unit motion arriving now is in.
    fn currentUnit(self: *const Accumulator) MotionUnit {
        return if (self.captured) self.captured_unit else .points;
    }

    pub fn apply(self: *Accumulator, ev: event.Event) void {
        switch (ev) {
            .key_down => |e| {
                self.modifiers = e.modifiers;
                if (e.key == .unknown) return;
                // An auto-repeat is not a new press. Text fields want repeats and read
                // the event stream for them; gameplay asking "was it pressed this
                // frame" must not see a held key fire sixty times.
                if (e.repeat) return;
                key.setKey(&self.pressed, e.key, true);
                key.setKey(&self.held, e.key, true);
            },
            .key_up => |e| {
                self.modifiers = e.modifiers;
                if (e.key == .unknown) return;
                key.setKey(&self.released, e.key, true);
                key.setKey(&self.held, e.key, false);
            },
            .mouse_button_down => |e| {
                self.modifiers = e.modifiers;
                if (!self.captured) self.position = e.position;
                key.setButton(&self.buttons_pressed, e.button, true);
                key.setButton(&self.buttons_held, e.button, true);
                // A backend that cannot count still clicks once.
                if (e.button == .left) self.clicks = @max(1, e.clicks);
            },
            .mouse_button_up => |e| {
                self.modifiers = e.modifiers;
                if (!self.captured) self.position = e.position;
                key.setButton(&self.buttons_released, e.button, true);
                key.setButton(&self.buttons_held, e.button, false);
            },
            .mouse_moved => |e| {
                // A captured pointer has no position worth reporting: the window system
                // parks or warps it, and a UI hit-testing that would click on nothing.
                if (!self.captured) {
                    self.position = e.position;
                    self.position_pixels = e.position_pixels;
                }
                // Points and counts do not add. The sum restarts in the new unit, losing at
                // most the motion of the frame a capture or the mode changed in.
                const unit = self.currentUnit();
                if (unit != self.motion_unit) {
                    self.motion = .{};
                    self.motion_unit = unit;
                }
                self.motion = self.motion.add(e.delta);
            },
            .mouse_wheel => |e| self.wheel = self.wheel.add(e.delta),
            // A new pad starts from nothing, edges included: what the slot showed this frame
            // belonged to the pad its old handle named, which a game sees has gone.
            .gamepad_added => |e| if (!e.pad.isNone() and e.pad.index < gamepad.max_gamepads) {
                self.pads[e.pad.index] = .{ .connected = true, .handle = e.pad, .kind = e.kind, .face = e.face };
            },
            .gamepad_removed => |e| if (self.livePad(e.pad)) |pad| {
                releasePad(pad);
                pad.connected = false;
            },
            .gamepad_button_down => |e| if (self.livePad(e.pad)) |pad| {
                pad.buttons_pressed.set(@intFromEnum(e.button));
                pad.buttons_held.set(@intFromEnum(e.button));
            },
            .gamepad_button_up => |e| if (self.livePad(e.pad)) |pad| {
                pad.buttons_released.set(@intFromEnum(e.button));
                pad.buttons_held.unset(@intFromEnum(e.button));
            },
            // The latest value, unfiltered: a deadzone is a binding's (ADR-0087).
            .gamepad_axis => |e| if (self.livePad(e.pad)) |pad| {
                pad.axes[@intFromEnum(e.axis)] = e.value;
            },
            .window_focus_gained => self.focused = true,
            .window_focus_lost => {
                self.focused = false;
                self.dropHeldInput();
            },
            // Nothing here changes input state. Listed rather than caught by `else` so
            // that adding an event variant is a compile error until it is considered.
            .quit_requested, .window_closed, .window_resized, .text_input => {},
            .audio_outputs_changed, .audio_output_lost, .locales_changed => {},
        }
    }

    /// Releases everything currently held, reporting each as a release edge.
    ///
    /// Called on focus loss, and this is the specific bug that state-from-events gets
    /// wrong: the OS stops delivering key-up for a key that was down when the window
    /// lost focus, so without this the player alt-tabs away and comes back still
    /// walking left forever.
    pub fn dropHeldInput(self: *Accumulator) void {
        var it = self.held.iterator(.{});
        while (it.next()) |index| self.released.set(index);
        self.held = key.empty_keys;

        var bit = self.buttons_held.iterator(.{});
        while (bit.next()) |index| self.buttons_released.set(index);
        self.buttons_held = key.empty_buttons;

        // Pads too, and their axes return to rest: SDL stops delivering pad events to a
        // window without focus, so a stick held at the moment focus went would otherwise stay
        // held until the player came back and moved it (`input.md` §4.2).
        for (&self.pads) |*pad| releasePad(pad);

        self.modifiers = .{};
    }

    /// Every held button of one pad reported released, and its axes at rest.
    fn releasePad(pad: *gamepad.GamepadState) void {
        pad.buttons_released.setUnion(pad.buttons_held);
        pad.buttons_held = gamepad.empty_buttons;
        pad.axes = @splat(0);
    }

    /// Produces this frame's snapshot and starts the next frame.
    pub fn capture(self: *Accumulator) InputSnapshot {
        // A sum names the unit it was made in. With nothing summed, the unit is the one motion
        // would arrive in now, so an idle captured frame still says what capture delivers.
        const still = self.motion.x == 0 and self.motion.y == 0;
        const snapshot: InputSnapshot = .{
            .keys_held = self.held,
            .keys_pressed = self.pressed,
            .keys_released = self.released,
            .modifiers = self.modifiers,
            .focused = self.focused,
            .gamepads = self.pads,
            .mouse = .{
                .position = self.position,
                .position_pixels = self.position_pixels,
                .motion = self.motion,
                .motion_unit = if (still) self.currentUnit() else self.motion_unit,
                .wheel = self.wheel,
                .captured = self.captured,
                .buttons_held = self.buttons_held,
                .buttons_pressed = self.buttons_pressed,
                .buttons_released = self.buttons_released,
                .clicks = self.clicks,
            },
        };

        self.pressed = key.empty_keys;
        self.released = key.empty_keys;
        self.buttons_pressed = key.empty_buttons;
        self.buttons_released = key.empty_buttons;
        self.motion = .{};
        self.motion_unit = self.currentUnit();
        self.wheel = .{};
        self.clicks = 0;
        for (&self.pads) |*pad| {
            pad.buttons_pressed = gamepad.empty_buttons;
            pad.buttons_released = gamepad.empty_buttons;
        }

        return snapshot;
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

fn keyDown(k: Key) event.Event {
    return .{ .key_down = .{ .key = k } };
}
fn keyUp(k: Key) event.Event {
    return .{ .key_up = .{ .key = k } };
}

test "a press is an edge once, and held state persists" {
    var acc: Accumulator = .init;
    acc.apply(keyDown(.w));

    const first = acc.capture();
    try testing.expect(first.wasPressed(.w));
    try testing.expect(first.isHeld(.w));
    try testing.expect(!first.wasReleased(.w));

    // Next frame with no events: still held, no longer a new press.
    const second = acc.capture();
    try testing.expect(!second.wasPressed(.w));
    try testing.expect(second.isHeld(.w));
}

test "a press and release inside one frame is not lost" {
    // The named reason edges exist as well as state. A snapshot built only from held
    // state would show nothing happened at all.
    var acc: Accumulator = .init;
    acc.apply(keyDown(.space));
    acc.apply(keyUp(.space));

    const snap = acc.capture();
    try testing.expect(snap.wasPressed(.space));
    try testing.expect(snap.wasReleased(.space));
    try testing.expect(!snap.isHeld(.space));
}

test "auto-repeat is not a new press" {
    var acc: Accumulator = .init;
    acc.apply(keyDown(.a));
    _ = acc.capture();

    acc.apply(.{ .key_down = .{ .key = .a, .repeat = true } });
    const snap = acc.capture();
    try testing.expect(!snap.wasPressed(.a));
    try testing.expect(snap.isHeld(.a)); // still down, though
}

test "losing focus releases everything that was held" {
    // Without this the player alt-tabs away mid-stride and returns still walking.
    var acc: Accumulator = .init;
    acc.apply(.{ .window_focus_gained = .{ .window = .none } });
    acc.apply(keyDown(.a));
    acc.apply(.{ .mouse_button_down = .{ .button = .left } });
    _ = acc.capture();

    acc.apply(.{ .window_focus_lost = .{ .window = .none } });
    const snap = acc.capture();

    try testing.expect(!snap.focused);
    try testing.expect(!snap.isHeld(.a));
    try testing.expect(snap.wasReleased(.a));
    try testing.expect(!snap.mouse.isHeld(.left));
    try testing.expect(snap.mouse.wasReleased(.left));
    try testing.expect(snap.modifiers.eql(.none));
}

test "unknown keys never enter the snapshot" {
    var acc: Accumulator = .init;
    acc.apply(keyDown(.unknown));
    const snap = acc.capture();
    try testing.expect(snap.isIdle());
}

test "motion and wheel accumulate across a frame, then reset" {
    var acc: Accumulator = .init;
    acc.apply(.{ .mouse_moved = .{
        .position = .init(10, 10),
        .position_pixels = .init(20, 20),
        .delta = .init(3, 0),
    } });
    acc.apply(.{ .mouse_moved = .{
        .position = .init(14, 10),
        .position_pixels = .init(28, 20),
        .delta = .init(4, 1),
    } });
    acc.apply(.{ .mouse_wheel = .{ .delta = .init(0, 1) } });
    acc.apply(.{ .mouse_wheel = .{ .delta = .init(0, 2) } });

    const snap = acc.capture();
    // A fast flick delivered as several events must not be sampled down to the last one.
    try testing.expectEqual(@as(f32, 7), snap.mouse.motion.x);
    try testing.expectEqual(@as(f32, 1), snap.mouse.motion.y);
    try testing.expectEqual(@as(f32, 3), snap.mouse.wheel.y);
    // Position is the latest value, in both units.
    try testing.expectEqual(@as(f32, 14), snap.mouse.position.x);
    try testing.expectEqual(@as(f32, 28), snap.mouse.position_pixels.x);

    const next = acc.capture();
    try testing.expectEqual(@as(f32, 0), next.mouse.motion.x);
    try testing.expectEqual(@as(f32, 0), next.mouse.wheel.y);
    // ...but position is state, so it persists.
    try testing.expectEqual(@as(f32, 14), next.mouse.position.x);
}

test "a snapshot is a value that outlives the frame that made it" {
    // This is the property replay depends on: hold a snapshot, keep feeding the
    // accumulator, and the held snapshot must not change underneath.
    var acc: Accumulator = .init;
    acc.apply(keyDown(.q));
    const held_snapshot = acc.capture();

    acc.apply(keyUp(.q));
    acc.apply(keyDown(.z));
    _ = acc.capture();

    try testing.expect(held_snapshot.isHeld(.q));
    try testing.expect(!held_snapshot.isHeld(.z));
}

test "the same event sequence always produces the same snapshot" {
    // I9 in miniature: identical inputs, identical result. If this ever fails, replay
    // and lockstep are both off the table.
    const script = [_]event.Event{
        .{ .window_focus_gained = .{ .window = .none } },
        keyDown(.w),
        .{ .mouse_moved = .{ .position = .init(5, 6), .delta = .init(5, 6) } },
        keyDown(.left_shift),
        keyUp(.w),
        .{ .mouse_button_down = .{ .button = .right } },
    };

    var a: Accumulator = .init;
    var b: Accumulator = .init;
    for (script) |ev| a.apply(ev);
    for (script) |ev| b.apply(ev);

    const sa = a.capture();
    const sb = b.capture();
    try testing.expectEqualDeep(sa, sb);
}

test "an idle accumulator produces an idle snapshot" {
    var acc: Accumulator = .init;
    const snap = acc.capture();
    try testing.expect(snap.isIdle());
    try testing.expect(!snap.focused);
}

test "a captured pointer keeps accumulating motion while its position stays put" {
    var acc: Accumulator = .init;
    acc.apply(.{ .mouse_moved = .{ .position = .init(40, 30), .position_pixels = .init(80, 60), .delta = .init(4, 3) } });
    _ = acc.capture();

    acc.captured = true;
    acc.apply(.{ .mouse_moved = .{ .position = .init(900, 700), .position_pixels = .init(1800, 1400), .delta = .init(500, -20) } });
    acc.apply(.{ .mouse_moved = .{ .position = .init(0, 0), .delta = .init(700, 5) } });
    acc.apply(.{ .mouse_button_down = .{ .button = .left, .position = .init(1, 2) } });
    const held = acc.capture();
    try testing.expect(held.mouse.captured);
    try testing.expectEqual(@as(f32, 1200), held.mouse.motion.x);
    try testing.expectEqual(@as(f32, -15), held.mouse.motion.y);
    try testing.expectEqual(@as(f32, 40), held.mouse.position.x);
    try testing.expectEqual(@as(f32, 30), held.mouse.position.y);
    try testing.expectEqual(@as(f32, 80), held.mouse.position_pixels.x);
    try testing.expect(held.mouse.isHeld(.left));

    acc.captured = false;
    acc.apply(.{ .mouse_moved = .{ .position = .init(12, 9), .position_pixels = .init(24, 18), .delta = .init(1, 1) } });
    const freed = acc.capture();
    try testing.expect(!freed.mouse.captured);
    try testing.expectEqual(@as(f32, 12), freed.mouse.position.x);
    try testing.expectEqual(@as(f32, 18), freed.mouse.position_pixels.y);
}

test "motion is points uncaptured, and counts or points captured as the mode and backend allow" {
    try testing.expectEqual(MotionUnit.counts, capturedUnit(.raw, true));
    try testing.expectEqual(MotionUnit.points, capturedUnit(.raw, false));
    try testing.expectEqual(MotionUnit.points, capturedUnit(.system, true));
    try testing.expectEqual(MotionUnit.points, capturedUnit(.system, false));

    var acc: Accumulator = .init;
    acc.captured_unit = .counts;
    acc.apply(.{ .mouse_moved = .{ .delta = .init(3, 4) } });
    try testing.expectEqual(MotionUnit.points, acc.capture().mouse.motion_unit);

    acc.captured = true;
    // Idle and captured: the unit capture delivers, with nothing in it.
    try testing.expectEqual(MotionUnit.counts, acc.capture().mouse.motion_unit);
    acc.apply(.{ .mouse_moved = .{ .delta = .init(40, -2) } });
    const held = acc.capture();
    try testing.expectEqual(MotionUnit.counts, held.mouse.motion_unit);
    try testing.expectEqual(@as(f32, 40), held.mouse.motion.x);
}

test "a frame's motion sum never mixes points and counts" {
    var acc: Accumulator = .init;
    acc.captured_unit = .counts;
    acc.apply(.{ .mouse_moved = .{ .delta = .init(5, 5) } });
    // The capture begins mid-frame: the points summed before it are not counts.
    acc.captured = true;
    acc.apply(.{ .mouse_moved = .{ .delta = .init(100, 0) } });
    acc.apply(.{ .mouse_moved = .{ .delta = .init(20, 1) } });
    const began = acc.capture();
    try testing.expectEqual(MotionUnit.counts, began.mouse.motion_unit);
    try testing.expectEqual(@as(f32, 120), began.mouse.motion.x);
    try testing.expectEqual(@as(f32, 1), began.mouse.motion.y);

    // The capture ends after counts arrived and nothing moved since: the counts keep their
    // name rather than being called points.
    acc.apply(.{ .mouse_moved = .{ .delta = .init(7, 0) } });
    acc.captured = false;
    const ended = acc.capture();
    try testing.expectEqual(MotionUnit.counts, ended.mouse.motion_unit);
    try testing.expectEqual(@as(f32, 7), ended.mouse.motion.x);
    try testing.expectEqual(MotionUnit.points, acc.capture().mouse.motion_unit);
}

// -- gamepads ----------------------------------------------------------------------

fn padAt(index: u32, generation: u32) gamepad.GamepadHandle {
    return .{ .index = index, .generation = generation };
}
fn padDown(pad: gamepad.GamepadHandle, b: gamepad.GamepadButton) event.Event {
    return .{ .gamepad_button_down = .{ .pad = pad, .button = b } };
}
fn padUp(pad: gamepad.GamepadHandle, b: gamepad.GamepadButton) event.Event {
    return .{ .gamepad_button_up = .{ .pad = pad, .button = b } };
}
fn padAxis(pad: gamepad.GamepadHandle, a: gamepad.GamepadAxis, value: f32) event.Event {
    return .{ .gamepad_axis = .{ .pad = pad, .axis = a, .value = value } };
}

test "a pad's buttons give state and edges, and a press and release in one frame are both seen" {
    var acc: Accumulator = .init;
    const pad = padAt(1, 1);
    acc.apply(.{ .gamepad_added = .{ .pad = pad, .kind = .xbox, .face = .{ .a, .b, .x, .y } } });
    acc.apply(padDown(pad, .south));
    acc.apply(padDown(pad, .west));
    acc.apply(padUp(pad, .west));

    const first = acc.capture();
    const state = first.gamepadState(pad).?;
    try testing.expectEqual(gamepad.GamepadKind.xbox, state.kind);
    try testing.expectEqual(gamepad.ButtonLabel.x, state.labelOf(.west));
    try testing.expect(state.wasPressed(.south) and state.isHeld(.south));
    try testing.expect(state.wasPressed(.west) and state.wasReleased(.west) and !state.isHeld(.west));
    try testing.expect(!first.isIdle());
    // The other slots are empty, and a handle for one of them names nothing.
    try testing.expect(!first.gamepads[0].connected);
    try testing.expectEqual(@as(?*const gamepad.GamepadState, null), first.gamepadState(padAt(0, 1)));

    const second = acc.capture();
    try testing.expect(second.gamepadState(pad).?.isHeld(.south));
    try testing.expect(!second.gamepadState(pad).?.wasPressed(.south));
}

test "an axis is its latest value, unfiltered" {
    var acc: Accumulator = .init;
    const pad = padAt(0, 3);
    acc.apply(.{ .gamepad_added = .{ .pad = pad } });
    acc.apply(padAxis(pad, .left_x, 0.25));
    acc.apply(padAxis(pad, .left_x, 0.01));
    acc.apply(padAxis(pad, .right_trigger, 0.9));
    const snap = acc.capture();
    // Near zero stays near zero: a deadzone is a binding's, not the platform's.
    try testing.expectEqual(@as(f32, 0.01), snap.gamepads[0].axis(.left_x));
    try testing.expectEqual(@as(f32, 0.9), snap.gamepads[0].axis(.right_trigger));
    // Axes are state, so they persist.
    try testing.expectEqual(@as(f32, 0.9), acc.capture().gamepads[0].axis(.right_trigger));
}

test "losing focus releases held pad buttons and returns every axis to rest" {
    var acc: Accumulator = .init;
    const pad = padAt(2, 1);
    acc.apply(.{ .window_focus_gained = .{ .window = .none } });
    acc.apply(.{ .gamepad_added = .{ .pad = pad } });
    acc.apply(padDown(pad, .right_shoulder));
    acc.apply(padAxis(pad, .left_y, 1));
    acc.apply(padAxis(pad, .left_trigger, 0.5));
    _ = acc.capture();

    acc.apply(.{ .window_focus_lost = .{ .window = .none } });
    const lost = acc.capture();
    const state = lost.gamepadState(pad).?;
    try testing.expect(!state.isHeld(.right_shoulder));
    try testing.expect(state.wasReleased(.right_shoulder));
    for (state.axes) |v| try testing.expectEqual(@as(f32, 0), v);
    // The pad is still there: focus is the window's, not the pad's.
    try testing.expect(state.connected);
}

test "a removed pad reports its held buttons released, and its stale events are dropped" {
    var acc: Accumulator = .init;
    const pad = padAt(0, 1);
    acc.apply(.{ .gamepad_added = .{ .pad = pad } });
    acc.apply(padDown(pad, .north));
    acc.apply(padAxis(pad, .right_x, -0.7));
    _ = acc.capture();

    acc.apply(.{ .gamepad_removed = .{ .pad = pad } });
    // Arriving after the removal, for a pad that is no longer there.
    acc.apply(padDown(pad, .south));
    const left = acc.capture();
    const slot = left.gamepads[0];
    try testing.expect(!slot.connected);
    try testing.expect(slot.handle.eql(pad));
    try testing.expect(slot.wasReleased(.north) and !slot.isHeld(.north));
    try testing.expect(!slot.wasPressed(.south));
    try testing.expectEqual(@as(f32, 0), slot.axis(.right_x));
    try testing.expectEqual(@as(?*const gamepad.GamepadState, null), left.gamepadState(pad));

    // A new pad in the slot under a new generation; the old handle's events still go nowhere.
    const next = padAt(0, 2);
    acc.apply(.{ .gamepad_added = .{ .pad = next, .kind = .playstation } });
    acc.apply(padDown(pad, .east));
    acc.apply(padDown(next, .start));
    const after = acc.capture();
    try testing.expect(after.gamepadState(next).?.isHeld(.start));
    try testing.expect(!after.gamepadState(next).?.isHeld(.east));
    try testing.expectEqual(gamepad.GamepadKind.playstation, after.gamepads[0].kind);
}

test "the same pad events always produce the same snapshot" {
    const a_pad = padAt(0, 1);
    const b_pad = padAt(1, 1);
    const script = [_]event.Event{
        .{ .gamepad_added = .{ .pad = a_pad, .kind = .xbox } },
        .{ .gamepad_added = .{ .pad = b_pad, .kind = .nintendo, .face = .{ .b, .a, .y, .x } } },
        padDown(a_pad, .south),
        padAxis(b_pad, .left_y, -0.5),
        padUp(a_pad, .south),
        padDown(b_pad, .dpad_left),
        .{ .gamepad_removed = .{ .pad = a_pad } },
    };
    var a: Accumulator = .init;
    var b: Accumulator = .init;
    for (script) |ev| a.apply(ev);
    for (script) |ev| b.apply(ev);
    try testing.expectEqualDeep(a.capture(), b.capture());
}

test "a primary press carries the window system's click count, for one frame" {
    var acc: Accumulator = .init;
    acc.apply(.{ .mouse_button_down = .{ .button = .left, .clicks = 1 } });
    acc.apply(.{ .mouse_button_up = .{ .button = .left } });
    acc.apply(.{ .mouse_button_down = .{ .button = .left, .clicks = 2 } });
    // The frame's last primary press is the double-click.
    try testing.expectEqual(@as(u8, 2), acc.capture().mouse.clicks);
    // An edge: the next frame has no press, so no count.
    try testing.expectEqual(@as(u8, 0), acc.capture().mouse.clicks);
    // A backend that cannot count still clicks once, and another button never counts.
    acc.apply(.{ .mouse_button_down = .{ .button = .right, .clicks = 2 } });
    try testing.expectEqual(@as(u8, 0), acc.capture().mouse.clicks);
    acc.apply(.{ .mouse_button_down = .{ .button = .left } });
    try testing.expectEqual(@as(u8, 1), acc.capture().mouse.clicks);
}
