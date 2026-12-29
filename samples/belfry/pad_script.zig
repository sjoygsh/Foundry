//! `FOUNDRY_BELFRY_PLAY=menus|saves|mods_*`: a virtual gamepad that goes through the belfry as a person's
//! hand on a pad does, and nothing else (`second3d.md` §16, Step 11). It presses buttons and tilts sticks,
//! and reads only what is on the screen and where the keeper is.
//!
//! On SDL3 the pad is SDL's virtual joystick, found and mapped by the path a real one takes. SDL drops
//! a pad's events while no window of the process has the focus, so such a run asks it not to
//! (`allow_background`). Headless it is the null backend's.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const mod = @import("mod");
const platform = @import("platform");
const ui = @import("ui");
const kit = @import("kit.zig");
const scripting = @import("scripting");
const ModHost = @import("mod_host.zig").ModHost;
const ModsScreen = @import("mods_screen.zig").ModsScreen;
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
    /// A mod's switch on the Mods screen, whose row moves as it is turned.
    turn: []const u8,
    /// Neap, wisp and gull run, with what `answers` allowed and nothing else; or none of them is here.
    three,
    none,
    /// How many questions this start has asked by now.
    asked: u32,
    /// Ticks of the game.
    wait: u32,
    /// What the wisp's panel must say, by the string's key in the wisp's own words.
    wisp: []const u8,
    /// No mod has anything on the screen.
    off_screen,
    /// Within half a metre of a point on the flat.
    near: [2]f32,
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

/// A save made elsewhere, loaded. The host compares the bytes.
pub const carried_script = [_]Step{
    .{ .at = .title },
    .{ .pick = "saves" },
    .{ .slot = 1 },
    .{ .pick = "load" },
    .maybe,
    .{ .phase = .playing },
    .{ .near = .{ 0, 9 } },
    .{ .wait = 60 },
    .{ .press = .start },
    .{ .phase = .paused },
    .{ .pick = "to_title" },
    .yes,
    .{ .phase = .title },
    .{ .pick = "quit" },
    .yes,
};

// The three mods of `testdata/mods` as one player has them over five evenings: Step 12's exit.

const three_mods = [_]Step{ .{ .turn = "neap:content" }, .{ .turn = "wisp:content" }, .{ .turn = "gull:content" } };
const quit_title = [_]Step{ .{ .pick = "quit" }, .yes };

/// Chosen, and not running yet: they count from the next start.
pub const mods_choose = [_]Step{ .{ .at = .title }, .none, .{ .pick = "mods" }, .{ .at = .mods } } ++ three_mods ++
    [_]Step{ .{ .pick = "apply" }, .none, .{ .pick = "back" }, .{ .at = .title } } ++ quit_title;

/// Asked about first. The wisp is told to rest, which is something a save has to bring back.
pub const mods_play = [_]Step{
    .{ .at = .title },
    // The wisp's shadow, and the gull's library and camera.
    .{ .asked = 3 },
    .three,
    .{ .pick = "play" },
    .{ .phase = .playing },
    .{ .walk = .{ .{ 0, 9 }, 0.3 } },
    .{ .wait = 30 },
    .{ .wisp = "rest" },
    .{ .press = .dpad_down },
    .{ .press = .dpad_right },
    .{ .wisp = "wake" },
    .three,
    .{ .press = .start },
    .{ .phase = .paused },
    .off_screen,
    .{ .pick = "saves" },
    .{ .slot = 1 },
    .{ .pick = "save_here" },
    .maybe,
    .saved,
    .{ .press = .east },
    .{ .pick = "to_title" },
    .yes,
    .{ .phase = .title },
} ++ quit_title;

/// Asked nothing: the answers were kept.
pub const mods_leave = [_]Step{ .{ .at = .title }, .{ .asked = 0 }, .three, .{ .pick = "mods" }, .{ .at = .mods } } ++ three_mods ++
    [_]Step{ .{ .pick = "apply" }, .{ .pick = "back" }, .{ .at = .title } } ++ quit_title;

/// The save opened without them says so, and offers them for the next start.
pub const mods_return = [_]Step{
    .{ .at = .title },
    .none,
    .{ .pick = "saves" },
    .{ .slot = 1 },
    .{ .pick = "load" },
    .{ .at = .other_mods },
    .{ .pick = "with_mods" },
    .{ .at = .next_start },
    .{ .pick = "quit_now" },
};

/// The save opens by itself, and nothing is asked: the new profile has the player's own answers, and
/// takes none from the save (ADR-0114).
pub const mods_back = [_]Step{
    .{ .phase = .playing },
    .{ .asked = 0 },
    .three,
    .{ .near = .{ 0, 9 } },
    .{ .wisp = "wake" },
    .{ .wait = 60 },
    .three,
    .{ .press = .start },
    .{ .phase = .paused },
    .{ .pick = "to_title" },
    .yes,
    .{ .phase = .title },
} ++ quit_title;

/// What the player allows, whoever asks: a library's code, and everything but the camera.
fn allows(step: questions.Questions.Step) bool {
    return switch (step) {
        .native => true,
        .want => |grant| grant != .camera,
    };
}

pub const View = struct {
    ctx: *const ui.Context,
    menus: *const Menus,
    play: *Play,
    /// A save is waiting or being written, and how the last ended.
    saving: bool,
    save_failure: ?[]const u8,
    set: *app.ModSet,
    mod_host: *ModHost,
    mods_ui: *const ui.Context,
    store: *const data.Store,
    /// The frame's.
    arena: std.mem.Allocator,
};

pub const Script = struct {
    steps: []const Step,
    at: usize = 0,
    /// Frames spent on the present step.
    spent: u32 = 0,
    frames: u32 = 0,
    done: bool = false,
    /// Questions answered.
    asked: u32 = 0,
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
    /// Ticks still to wait for, by the game's own count.
    until: ?u64 = null,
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
        // Mods ask before anything else is there.
        if (view.menus.questions.pending()) {
            const host = view.mod_host;
            if (host.mods != null or host.native.loader.loaded.items.len != 0) return self.fail("a mod's code was opened before its player answered");
            const answer = if (allows(view.menus.questions.asking())) "allow" else "refuse";
            if (view.menus.questions.stood > questions.settle_frames) if (try self.reach(engine, pad, view, nodeId(view, answer, null))) {
                self.seen_count = 0;
                self.asked += 1;
                try self.press(engine, pad, .south);
            };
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
            .turn => |name| {
                const at = try ModsScreen.placeOf(view.arena, view.set, .fromString(name)) orelse {
                    self.fail("a mod is not in the list");
                    return true;
                };
                return self.pick(engine, pad, view, nodeId(view, "enabled", .{ "rows", at -| view.menus.mods.list.first }));
            },
            .three, .none => {
                if (threeWrong(view, step == .three)) |why| self.fail(why);
                return true;
            },
            .asked => |count| {
                if (self.asked != count) self.fail("it asked other questions than it should");
                return true;
            },
            .wait => |ticks| {
                const now = play.after.rules.tick;
                const until = self.until orelse now + ticks;
                self.until = until;
                if (now < until) return false;
                self.until = null;
                return true;
            },
            .wisp => |key| {
                if (!scripting.available) return true;
                var words: std.Io.Writer.Allocating = .init(view.arena);
                engine.strings().format(&words.writer, .of("wisp:words"), key, &.{}) catch return error.OutOfMemory;
                for (view.mods_ui.list.commands.items) |command| switch (command) {
                    .text => |t| if (std.mem.eql(u8, view.mods_ui.list.textOf(t.text), words.written())) return true,
                    else => {},
                };
                return false;
            },
            .off_screen => {
                if (view.mods_ui.list.commands.items.len != 0) self.fail("a mod draws over a menu");
                return true;
            },
            .near => |at| {
                const feet = play.after.keeper.feet;
                if (@max(@abs(feet.x - at[0]), @abs(feet.z - at[1])) > 0.5) self.fail("the save is of another place");
                return true;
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
                log.info("same: {d} tick(s) on, {d:.3} m away, {d:.3} m/s", .{ now.rules.tick -% noted.tick, now.keeper.feet.sub(noted.feet).length(), now.keeper.velocity.length() });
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

/// What is wrong with neap, wisp and gull, or null. Neap is content alone, and shows as the tide's owner.
fn threeWrong(view: View, here: bool) ?[]const u8 {
    const id = core.ContentId.fromString;
    const host = view.mod_host;
    const tide = view.store.find(id("belfry:tide.main")) orelse return "there is no tide";
    const owner = view.store.package(view.store.get(tide).?.package).?.id;
    if (owner.eql(id("neap:content")) != here) return if (here) "neap's tide is not the tide" else "neap's tide is still here";
    if (host.running(id("gull:content")) != here) return if (here) "the gull does not run" else "the gull still runs";
    if (host.running(id("wisp:content")) != (here and scripting.available)) return if (here) "the wisp does not run" else "the wisp still runs";
    if (!here) return null;
    if (!view.set.grantsFor(id("wisp:content")).eql(.initOne(mod.Grant.shadows))) return "the wisp has other grants than it was given";
    if (view.set.grantsFor(id("gull:content")).count() != 0) return "the gull has a grant it was refused";
    return null;
}

fn nodeId(view: View, node: []const u8, row: ?struct { []const u8, usize }) ui.Id {
    const seed: ui.Id = .ofContent(view.menus.current(view.play.phase()).id());
    return if (row) |r| seed.child(r[0]).childIndex(r[1]).child(node) else seed.child(node);
}

fn boundsOf(ctx: *const ui.Context, id: ui.Id) ?core.math.Rect {
    for (ctx.focusables.items) |f| if (f.id == id) return f.bounds;
    return null;
}
