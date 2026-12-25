//! `FOUNDRY_BELFRY_PLAY=menus|saves`: a virtual gamepad that goes through the belfry as a person's
//! hand on a pad does, and nothing else (`second3d.md` §16, Step 11). It presses buttons and tilts sticks,
//! and reads only what is on the screen and where the keeper is.
//!
//! On SDL3 the pad is SDL's virtual joystick, found and mapped by the path a real one takes. SDL drops
//! a pad's events while no window of the process has the focus, so such a run asks it not to
//! (`allow_background`). Headless it is the null backend's.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const platform = @import("platform");
const ui = @import("ui");
const kit = @import("kit.zig");
const state = @import("state.zig");
const questions = @import("questions.zig");
const Menus = @import("menus.zig").Menus;
const Play = @import("play.zig").Play;

const Vec3 = core.math.Vec3;
const Button = platform.GamepadButton;
const log = core.log.scoped(.belfry);

const sdl = platform.backend == .sdl3;
const Virtual = if (sdl) platform.selected_backend.VirtualGamepad else struct {};
const null_device: platform.gamepad.DeviceId = 46;

/// "1" in the environment, for a pad run in a window nobody clicks.
pub const allow_background = "SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS";

pub const Pad = struct {
    virtual: Virtual = .{},
    attached: bool = false,

    /// Where it will stay: SDL calls back into it.
    pub fn attach(self: *Pad, engine: *app.Engine) !void {
        if (sdl) try engine.platform.attachVirtualGamepad(&self.virtual, .xbox) else {
            _ = (try engine.platform.connectGamepad(null_device, .{})) orelse return error.Unsupported;
        }
        self.attached = true;
    }
    pub fn detach(self: *Pad, engine: *app.Engine) void {
        if (!self.attached) return;
        if (sdl) engine.platform.detachVirtualGamepad(&self.virtual) else engine.platform.disconnectGamepad(null_device) catch {};
        self.attached = false;
    }
    fn button(self: *Pad, engine: *app.Engine, b: Button, down: bool) !void {
        if (sdl) {
            if (!engine.platform.setVirtualGamepadButton(&self.virtual, b, down)) return error.PadFailed;
        } else try engine.platform.setGamepadButton(null_device, b, down);
    }
    fn stick(self: *Pad, engine: *app.Engine, x: f32, y: f32) !void {
        // A raw stick's down is positive.
        const raw = [2]i16{ @intFromFloat(std.math.clamp(x, -1, 1) * 32767), @intFromFloat(std.math.clamp(-y, -1, 1) * 32767) };
        for ([_]platform.GamepadAxis{ .left_x, .left_y }, raw) |axis, value| {
            if (sdl) {
                if (!engine.platform.setVirtualGamepadAxis(&self.virtual, axis, value)) return error.PadFailed;
            } else try engine.platform.setGamepadAxis(null_device, axis, value);
        }
    }
};

pub const Step = union(enum) {
    press: Button,
    /// The focus walked to a node by the arrows, and the south button.
    pick: []const u8,
    row: struct { []const u8, usize, []const u8 },
    /// A save's row by its key: the autosave's comes first once there is one, and is nobody's to write.
    slot: u32,
    /// The question that is open. `maybe` is for one that may not be, as over a slot that may be empty.
    yes,
    no,
    maybe,
    /// Waits for a layout to be up.
    at: kit.Name,
    phase: state.Phase,
    /// The left stick held toward a point, until within so many metres on the flat.
    walk: struct { [2]f32, f32 },
    /// Waits for the save under way, and fails if it did.
    saved,
    /// Remembers the game as it is, and later holds the game to that.
    note,
    same,
};

/// Through every screen, a game, a pause, a save, a load and out by the menu.
pub const menus_script = [_]Step{
    .{ .at = .title },
    .{ .pick = "options" },
    .{ .pick = "invert" },
    .{ .pick = "invert" },
    .{ .pick = "output" },
    .{ .press = .east },
    .{ .pick = "controls" },
    // Jump, put on the north button, and everything put back.
    .{ .row = .{ "rows", 3, "pad" } },
    .{ .press = .north },
    .{ .pick = "reset" },
    .{ .pick = "back" },
    .{ .at = .options },
    .{ .pick = "back" },
    .{ .pick = "mods" },
    .{ .at = .mods },
    .{ .press = .east },
    .{ .pick = "saves" },
    .{ .at = .saves },
    .{ .press = .east },
    .{ .pick = "play" },
    .{ .phase = .playing },
    .{ .walk = .{ .{ 0, 9 }, 0.4 } },
    .{ .press = .start },
    .{ .phase = .paused },
    .{ .pick = "saves" },
    .{ .slot = 1 },
    .{ .pick = "save_here" },
    .maybe,
    .saved,
    .note,
    .{ .press = .east },
    .{ .pick = "resume_game" },
    .{ .phase = .playing },
    .{ .walk = .{ .{ 3, 12 }, 0.4 } },
    .{ .press = .start },
    .{ .pick = "saves" },
    .{ .slot = 1 },
    .{ .pick = "load" },
    .maybe,
    .{ .phase = .playing },
    .same,
    .{ .press = .start },
    .{ .phase = .paused },
    .{ .pick = "restart" },
    .no,
    .{ .pick = "to_title" },
    .yes,
    .{ .phase = .title },
    .{ .pick = "quit" },
    .yes,
};

/// Step 11's exit: saves, dies and loads.
pub const saves_script = [_]Step{
    .{ .at = .title },
    .{ .pick = "play" },
    .{ .phase = .playing },
    .{ .walk = .{ .{ 0, 9 }, 0.3 } },
    .{ .press = .start },
    .{ .phase = .paused },
    .{ .pick = "saves" },
    .{ .slot = 1 },
    .{ .pick = "save_here" },
    .maybe,
    .saved,
    .note,
    .{ .press = .east },
    .{ .pick = "resume_game" },
    .{ .phase = .playing },
    // In at the door, to where the sexton walks, and there they stay.
    .{ .walk = .{ .{ 0, 5.2 }, 0.3 } },
    .{ .walk = .{ .{ 0, 1 }, 0.3 } },
    .{ .phase = .caught },
    .{ .at = .ended },
    .{ .pick = "latest" },
    .{ .phase = .playing },
    .same,
    .{ .press = .start },
    .{ .phase = .paused },
    .{ .pick = "to_title" },
    .yes,
    .{ .phase = .title },
    .{ .pick = "quit" },
    .yes,
};

pub const View = struct {
    ctx: *const ui.Context,
    menus: *const Menus,
    play: *Play,
    /// A save is waiting or being written, and how the last ended.
    saving: bool,
    save_failure: ?[]const u8,
};

pub const Script = struct {
    steps: []const Step,
    at: usize = 0,
    /// Frames spent on the present step.
    spent: u32 = 0,
    frames: u32 = 0,
    done: bool = false,
    failed: ?[]const u8 = null,

    held: ?Button = null,
    /// Frames until it looks at the screen again: a press lasts two, and a screen it opened is laid out
    /// in the next and counts its rows in the one after.
    busy: u32 = 0,
    pressed: bool = false,
    seen: [64]ui.Id = undefined,
    seen_count: usize = 0,
    /// The focus before the last arrow, and which arrow to try when one did not move it.
    tried: struct { focus: ?ui.Id = null, sideways: bool = false } = .{},
    noted: ?struct { feet: Vec3, tick: u64 } = null,

    const patience = 60 * 90;

    /// Once a frame, before the engine reads its input.
    pub fn frame(self: *Script, engine: *app.Engine, pad: *Pad, view: View) !void {
        if (self.done) return;
        self.frames += 1;
        self.spent += 1;
        if (self.spent > patience) return self.fail("it took too long");
        if (self.busy != 0) {
            self.busy -= 1;
            if (self.busy == 3) if (self.held) |b| {
                try pad.button(engine, b, false);
                self.held = null;
            };
            return;
        }
        // Whatever mods ask, the answer is no, wherever it comes.
        if (view.menus.questions.pending()) {
            if (view.menus.questions.stood > questions.settle_frames) if (try self.reach(engine, pad, view, nodeId(view, "refuse", null))) try self.press(engine, pad, .south);
            return;
        }
        while (self.at < self.steps.len) {
            if (!try self.act(engine, pad, view, self.steps[self.at])) return;
            if (self.failed != null) return;
            self.at += 1;
            self.spent = 0;
            self.pressed = false;
            self.seen_count = 0;
            self.tried = .{};
            if (self.busy != 0) return;
        }
        self.done = true;
    }

    fn fail(self: *Script, why: []const u8) void {
        self.failed = why;
        self.done = true;
    }

    fn press(self: *Script, engine: *app.Engine, pad: *Pad, b: Button) !void {
        try pad.button(engine, b, true);
        self.held = b;
        self.busy = 5;
    }

    /// Whether the step is over.
    fn act(self: *Script, engine: *app.Engine, pad: *Pad, view: View, step: Step) !bool {
        const play = view.play;
        switch (step) {
            .press => |b| {
                try self.press(engine, pad, b);
                return true;
            },
            .pick => |node| return self.pick(engine, pad, view, nodeId(view, node, null)),
            .row => |r| return self.pick(engine, pad, view, nodeId(view, r[2], .{ r[0], r[1] })),
            .slot => |key| {
                const at = view.menus.saves.rowOf(key) orelse return false;
                return self.pick(engine, pad, view, nodeId(view, "slot", .{ "rows", at }));
            },
            .yes, .no, .maybe => {
                const id: ui.Id = ui.Id.root.child("belfry").child("confirm");
                if (!view.ctx.isPopupOpen(id)) return step == .maybe;
                return self.pick(engine, pad, view, id.child(if (step == .no) "no" else "yes"));
            },
            .at => |name| return view.menus.current(play.phase()) == name,
            .phase => |wanted| {
                if (play.phase() == wanted) return true;
                // An end that was not asked for has no way on.
                if (play.game.ended() and wanted == .playing and view.menus.page == .saves) self.fail("the save did not load");
                return false;
            },
            .walk => |w| {
                const k = &play.after.keeper;
                const way = core.math.Vec2.init(w[0][0] - k.feet.x, w[0][1] - k.feet.z);
                if (play.phase() != .playing) {
                    try pad.stick(engine, 0, 0);
                    // Caught on the way is where some are going.
                    if (play.game.ended()) return true;
                    self.fail("the game stopped on the way");
                    return true;
                }
                if (way.length() <= w[1]) {
                    try pad.stick(engine, 0, 0);
                    return true;
                }
                // The way as the look sees it: +y ahead, which is -Z at a yaw of 0.
                const turn = core.math.trig.sinCos(k.look_yaw);
                const s: f32 = @floatCast(turn[0]);
                const c: f32 = @floatCast(turn[1]);
                const n = way.scale(1 / way.length());
                try pad.stick(engine, n.x * c - n.y * s, -(n.x * s + n.y * c));
                return false;
            },
            .saved => {
                if (view.saving) return false;
                if (view.save_failure) |why| self.fail(why);
                return true;
            },
            .note => {
                self.noted = .{ .feet = play.after.keeper.feet, .tick = play.after.rules.tick };
                return true;
            },
            .same => {
                const noted = self.noted orelse return true;
                const now = &play.after;
                // A few ticks may have run since the load.
                if (now.rules.tick < noted.tick or now.rules.tick > noted.tick + 30) self.fail("the save is of another time");
                if (now.keeper.feet.sub(noted.feet).length() > 0.3) self.fail("the save is of another place");
                return true;
            },
        }
    }

    fn pick(self: *Script, engine: *app.Engine, pad: *Pad, view: View, id: ui.Id) !bool {
        if (self.pressed) return true;
        if (!try self.reach(engine, pad, view, id)) return false;
        self.pressed = true;
        try self.press(engine, pad, .south);
        return true;
    }

    /// One arrow toward `id`, or true with the focus on it. A person who gets nowhere one way goes another.
    fn reach(self: *Script, engine: *app.Engine, pad: *Pad, view: View, id: ui.Id) !bool {
        const focus = view.ctx.focus;
        if (focus == id) return true;
        const to = boundsOf(view.ctx, id) orelse return false; // Not on the screen yet.
        const from = boundsOf(view.ctx, focus) orelse {
            try self.press(engine, pad, .dpad_down);
            return false;
        };
        if (self.seen_count == self.seen.len) {
            self.fail("the arrows do not lead there");
            return false;
        }
        const again = std.mem.indexOfScalar(ui.Id, self.seen[0..self.seen_count], focus) != null;
        self.seen[self.seen_count] = focus;
        self.seen_count += 1;
        const dx = (to.x + to.w / 2) - (from.x + from.w / 2);
        const dy = (to.y + to.h / 2) - (from.y + from.h / 2);
        const stuck = if (self.tried.focus) |last| last == focus else false;
        const across = (again and !(stuck and self.tried.sideways)) or @abs(dy) < (from.h + to.h) / 2;
        self.tried = .{ .focus = focus, .sideways = across };
        try self.press(engine, pad, if (across) (if (dx > 0) .dpad_right else .dpad_left) else if (dy > 0) .dpad_down else .dpad_up);
        return false;
    }
};

fn nodeId(view: View, node: []const u8, row: ?struct { []const u8, usize }) ui.Id {
    const seed: ui.Id = .ofContent(view.menus.current(view.play.phase()).id());
    return if (row) |r| seed.child(r[0]).childIndex(r[1]).child(node) else seed.child(node);
}

fn boundsOf(ctx: *const ui.Context, id: ui.Id) ?core.math.Rect {
    for (ctx.focusables.items) |f| if (f.id == id) return f.bounds;
    return null;
}
