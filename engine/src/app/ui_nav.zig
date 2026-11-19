//! `ui.Nav` from a game's actions (`game-ui.md` §5, ADR-0097).
//!
//! The kernel never reads keys or actions for navigation, because `ui` sits at L1 and the
//! actions live in `input` at L2. This is the one place both are seen: a game names which of
//! its actions mean up, down, left, right, accept and back, and each frame their presses
//! become the kernel's intents. Tab and Shift+Tab are read from the snapshot, because a
//! modified key is a chord, and a chord is not an action until M146 (`input.md` §15).

const core = @import("core");
const input = @import("input");
const platform = @import("platform");
const ui = @import("ui");

const ContentId = core.ContentId;

/// The actions a game's menus answer to, by content ID. One left null is never pressed.
pub const UiNavActions = struct {
    up: ?ContentId = null,
    down: ?ContentId = null,
    left: ?ContentId = null,
    right: ?ContentId = null,
    accept: ?ContentId = null,
    back: ?ContentId = null,
};

/// This frame's intents: each named action's press, and Tab (next) or Shift+Tab (previous)
/// from `snapshot`. An action the frame does not hold reads as not pressed.
pub fn uiNav(frame: *const input.Frame, snapshot: *const platform.InputSnapshot, names: UiNavActions) ui.Nav {
    const tab = snapshot.wasPressed(.tab);
    return .{
        .up = pressed(frame, names.up),
        .down = pressed(frame, names.down),
        .left = pressed(frame, names.left),
        .right = pressed(frame, names.right),
        .accept = pressed(frame, names.accept),
        .back = pressed(frame, names.back),
        .next = tab and !snapshot.modifiers.shift,
        .previous = tab and snapshot.modifiers.shift,
    };
}

fn pressed(frame: *const input.Frame, id: ?ContentId) bool {
    return if (id) |action| frame.state(action).pressed else false;
}

const std = @import("std");
const testing = std.testing;

test "a game's named actions become the kernel's intents, and Tab is next or previous" {
    // A frame as `input.Actions` evaluates one: two actions in content-ID order, "down" pressed.
    const down = ContentId.fromString("t:action.down");
    const ok = ContentId.fromString("t:action.ok");
    var frame: input.Frame = .{ .count = 2 };
    const first, const second = if (down.hash < ok.hash) .{ down, ok } else .{ ok, down };
    frame.ids[0] = first;
    frame.ids[1] = second;
    frame.kinds[0] = .button;
    frame.kinds[1] = .button;
    frame.states[0] = .{ .pressed = first.eql(down), .held = first.eql(down) };
    frame.states[1] = .{ .pressed = second.eql(down), .held = second.eql(down) };

    var snapshot: platform.InputSnapshot = .{};
    platform.key.setKey(&snapshot.keys_pressed, .tab, true);
    const names: UiNavActions = .{ .down = down, .accept = ok, .up = ContentId.fromString("t:action.missing") };
    const nav = uiNav(&frame, &snapshot, names);
    try testing.expect(nav.down and nav.next);
    try testing.expect(!nav.up and !nav.accept and !nav.previous and !nav.back and !nav.left);

    snapshot.modifiers.shift = true;
    const shifted = uiNav(&frame, &snapshot, names);
    try testing.expect(shifted.previous and !shifted.next);
}
