//! The court's menus as plain state: which screen is up, whether a question is being asked, and
//! what a row picked on it asks for (playable3d.md §6.1, `game-ui.md` §12).
//!
//! **Where the rows are, and which has the focus, is not here.** Each screen is a layout
//! (`content/layouts.fdt`) that `ui.Screen` runs, and the kernel moves the focus by the `Nav`
//! the court's menu actions make. What is left is the court's policy: what a pick means. A row
//! is picked by its node's name, which is its `Item`'s, so a mod's layout that keeps the names
//! keeps every row working.
//!
//! Nothing here draws or reads a device. The game's phase is simulation state and is never
//! written here: a choice leaves as a `Command`, and the host turns the ones that change the
//! phase into the next tick's `Intent.action`.
const std = @import("std");
const game_mod = @import("game.zig");
const walk_mod = @import("walk.zig");

const Phase = game_mod.Phase;

pub const Screen = enum {
    hud,
    title,
    pause,
    ended,
    options,
    controls,

    /// The layout a menu screen runs. The HUD is code.
    pub fn layout(self: Screen) ?[]const u8 {
        return switch (self) {
            .hud => null,
            .title => "court:layouts.title",
            .pause => "court:layouts.pause",
            .ended => "court:layouts.ended",
            .options => "court:layouts.options",
            .controls => "court:layouts.controls",
        };
    }
};

/// A row that is a command, named as its layout's node is.
pub const Item = enum {
    play,
    resume_game,
    restart,
    options,
    to_title,
    quit,
    controls,
    back,
};

/// The rows of each screen that are commands. Options' sliders, check and dropdown are values,
/// and Controls' cells are `rebinding.zig`'s.
pub fn items(screen: Screen) []const Item {
    return switch (screen) {
        .hud, .controls => &.{},
        .title => &.{ .play, .options, .quit },
        .pause => &.{ .resume_game, .restart, .options, .to_title },
        .ended => &.{ .restart, .to_title },
        .options => &.{ .controls, .back },
    };
}

/// What a question in a modal asks: leave the court, or start this game again.
pub const Confirm = enum { quit, restart };

/// One frame's menu input, as edges: the menu actions' presses for a person (`controls.zig`),
/// or a script's. The kernel takes them as `Nav`; Controls reads them itself while it listens.
pub const Keys = struct {
    up: bool = false,
    down: bool = false,
    left: bool = false,
    right: bool = false,
    accept: bool = false,
    back: bool = false,
    /// Tab, a script's: the next focus stop in description order.
    next: bool = false,

    pub fn any(self: Keys) bool {
        return self.up or self.down or self.left or self.right or self.accept or self.back or self.next;
    }
};

/// What the player can change, with the bounds a preference file is held to as well. The
/// options layout's sliders carry the same bounds and steps.
pub const Options = struct {
    /// The master, the music bus and the world bus (mixing.md §11), each 0 to 1 by the
    /// volume's bounds and step.
    volume: f32 = 1,
    music: f32 = 1,
    effects: f32 = 1,
    sensitivity: f32 = 1,
    invert: bool = false,

    pub const volume_min: f32 = 0;
    pub const volume_max: f32 = 1;
    pub const volume_step: f32 = 0.05;
    pub const sensitivity_min: f32 = 0.2;
    pub const sensitivity_max: f32 = 3;
    pub const sensitivity_step: f32 = 0.1;
};

/// What a frame of menu input asked for.
pub const Command = enum {
    none,
    play,
    pause,
    resume_game,
    restart,
    to_title,
    quit,
    /// A screen or a question opened or closed: worth a click, nothing else.
    moved,

    /// The tick action this command is, if it is one.
    pub fn action(self: Command) walk_mod.Action {
        return switch (self) {
            .play => .play,
            .pause => .pause,
            .resume_game => .unpause,
            .restart => .restart,
            .to_title => .title,
            .none, .quit, .moved => .none,
        };
    }
};

pub const Menus = struct {
    options_open: bool = false,
    /// Options -> Controls, over Options. Its rows are `rebinding.zig`'s.
    controls_open: bool = false,
    /// The question a modal is asking, if one is, and whether its modal has opened: a modal
    /// that opened and is closed again was closed by `back` (`hud.confirm`).
    confirm: ?Confirm = null,
    confirm_opened: bool = false,
    /// The row to give the focus back to when a screen over it closes.
    refocus: ?Item = null,
    /// The phase the screens belong to. A new phase closes what was open over the last.
    seen: ?Phase = null,

    pub fn screen(self: *const Menus, phase: Phase) Screen {
        if (phase == .playing) return .hud;
        if (self.options_open and self.controls_open) return .controls;
        if (self.options_open) return .options;
        return switch (phase) {
            .title => .title,
            .paused => .pause,
            .won, .caught, .fell => .ended,
            .playing => unreachable,
        };
    }

    /// One frame: the row the screen reported picked, and whether the kernel was asked to go
    /// back with nothing open over the screen to close (`Context.backRequested`).
    pub fn update(self: *Menus, phase: Phase, picked: ?Item, back: bool) Command {
        if (self.seen != phase) {
            self.seen = phase;
            // Options and a question belong to the screen they were opened from.
            self.options_open = false;
            self.controls_open = false;
            self.confirm = null;
            self.confirm_opened = false;
            self.refocus = null;
        }
        // A question holds everything under it, and Controls reads its own input.
        if (self.confirm != null) return .none;
        const now = self.screen(phase);
        if (now == .controls) return .none;
        if (now == .hud) return if (back) .pause else .none;

        if (picked) |item| {
            for (items(now)) |offered| if (offered == item) return self.activate(phase, item);
        }
        if (back) return self.goBack(phase);
        return .none;
    }

    fn activate(self: *Menus, phase: Phase, item: Item) Command {
        return switch (item) {
            .play => .play,
            .resume_game => .resume_game,
            .to_title => .to_title,
            // A paused game is asked before it is thrown away; an ended one has nothing to lose.
            .restart => if (phase == .paused) self.ask(.restart) else .restart,
            .quit => self.ask(.quit),
            .options => blk: {
                self.options_open = true;
                break :blk .moved;
            },
            .controls => blk: {
                self.controls_open = true;
                break :blk .moved;
            },
            .back => blk: {
                self.closeOptions();
                break :blk .moved;
            },
        };
    }

    fn ask(self: *Menus, question: Confirm) Command {
        self.confirm = question;
        self.confirm_opened = false;
        return .moved;
    }

    /// The modal's answer: Yes does what it asked, No leaves everything as it was. The kernel
    /// gives the focus back to the row that asked, as it does for every popup's opener.
    pub fn answer(self: *Menus, yes: bool) Command {
        const question = self.confirm orelse return .none;
        self.confirm = null;
        self.confirm_opened = false;
        if (!yes) return .moved;
        return switch (question) {
            .quit => .quit,
            .restart => .restart,
        };
    }

    /// The modal was closed without an answer, by `back`: as No.
    pub fn dismissed(self: *Menus) Command {
        return self.answer(false);
    }

    fn goBack(self: *Menus, phase: Phase) Command {
        if (self.options_open) {
            self.closeOptions();
            return .moved;
        }
        return switch (phase) {
            .paused => .resume_game,
            .won, .caught, .fell => .to_title,
            // Leaving the title is Quit's, said out loud rather than under Escape.
            .title, .playing => .none,
        };
    }

    /// Controls closed itself: back to its row in Options.
    pub fn closeControls(self: *Menus) void {
        self.controls_open = false;
        self.refocus = .controls;
    }

    fn closeOptions(self: *Menus) void {
        self.options_open = false;
        self.refocus = .options;
    }

    /// The row to focus this frame, once.
    pub fn takeRefocus(self: *Menus) ?Item {
        const r = self.refocus;
        self.refocus = null;
        return r;
    }
};

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

test "menus: each phase shows its screen, and a picked row gives its command" {
    var m: Menus = .{};
    try testing.expectEqual(Screen.title, m.screen(.title));
    try testing.expectEqual(Command.none, m.update(.title, null, false));
    try testing.expectEqual(Command.play, m.update(.title, .play, false));
    try testing.expectEqual(Screen.hud, m.screen(.playing));
    try testing.expectEqual(Screen.pause, m.screen(.paused));
    for ([_]Phase{ .won, .caught, .fell }) |phase| try testing.expectEqual(Screen.ended, m.screen(phase));

    try testing.expectEqual(Command.resume_game, m.update(.paused, .resume_game, false));
    try testing.expectEqual(Command.to_title, m.update(.paused, .to_title, false));
    // An ended game restarts at once; there is nothing to lose.
    try testing.expectEqual(Command.restart, m.update(.caught, .restart, false));
    try testing.expectEqual(Command.to_title, m.update(.caught, .to_title, false));
    // A row another screen offers does nothing here: a stale pick.
    try testing.expectEqual(Command.none, m.update(.title, .resume_game, false));
    try testing.expectEqual(Command.none, m.update(.playing, .play, false));
}

test "menus: quit, and restart from a pause, ask first; yes does it, no and back leave it" {
    var m: Menus = .{};
    try testing.expectEqual(Command.moved, m.update(.title, .quit, false));
    try testing.expectEqual(Confirm.quit, m.confirm.?);
    // While it asks, nothing under it is picked.
    try testing.expectEqual(Command.none, m.update(.title, .play, false));
    try testing.expectEqual(Command.moved, m.answer(false));
    try testing.expectEqual(@as(?Confirm, null), m.confirm);
    _ = m.update(.title, .quit, false);
    try testing.expectEqual(Command.quit, m.answer(true));

    _ = m.update(.paused, null, false);
    try testing.expectEqual(Command.moved, m.update(.paused, .restart, false));
    try testing.expectEqual(Confirm.restart, m.confirm.?);
    try testing.expectEqual(Command.moved, m.dismissed());
    _ = m.update(.paused, .restart, false);
    try testing.expectEqual(Command.restart, m.answer(true));
    // A phase change forgets a question.
    _ = m.update(.paused, .restart, false);
    _ = m.update(.title, null, false);
    try testing.expectEqual(@as(?Confirm, null), m.confirm);
}

test "menus: back pauses play, resumes a pause, leaves an end screen and does nothing on the title" {
    var m: Menus = .{};
    try testing.expectEqual(Command.pause, m.update(.playing, null, true));
    try testing.expectEqual(Command.resume_game, m.update(.paused, null, true));
    try testing.expectEqual(Command.to_title, m.update(.fell, null, true));
    try testing.expectEqual(Command.none, m.update(.title, null, true));
}

test "menus: only the commands that change the phase become tick actions" {
    try testing.expectEqual(walk_mod.Action.play, Command.play.action());
    try testing.expectEqual(walk_mod.Action.pause, Command.pause.action());
    try testing.expectEqual(walk_mod.Action.unpause, Command.resume_game.action());
    try testing.expectEqual(walk_mod.Action.restart, Command.restart.action());
    try testing.expectEqual(walk_mod.Action.title, Command.to_title.action());
    for ([_]Command{ .none, .quit, .moved }) |c| try testing.expectEqual(walk_mod.Action.none, c.action());
}

test "menus: options opens over its menu, controls over options, and each closes back to its row" {
    var m: Menus = .{};
    _ = m.update(.paused, null, false);
    try testing.expectEqual(Command.moved, m.update(.paused, .options, false));
    try testing.expectEqual(Screen.options, m.screen(.paused));
    try testing.expectEqual(Command.moved, m.update(.paused, .controls, false));
    try testing.expectEqual(Screen.controls, m.screen(.paused));
    // Controls reads its own input.
    try testing.expectEqual(Command.none, m.update(.paused, .back, true));
    m.closeControls();
    try testing.expectEqual(Screen.options, m.screen(.paused));
    try testing.expectEqual(Item.controls, m.takeRefocus().?);
    try testing.expectEqual(@as(?Item, null), m.takeRefocus());
    // Back closes Options and does not resume the game; the focus goes back to its row.
    try testing.expectEqual(Command.moved, m.update(.paused, null, true));
    try testing.expectEqual(Screen.pause, m.screen(.paused));
    try testing.expectEqual(Item.options, m.takeRefocus().?);
    // Its own Back row closes it too, and a phase change does.
    _ = m.update(.paused, .options, false);
    try testing.expectEqual(Command.moved, m.update(.paused, .back, false));
    try testing.expectEqual(Screen.pause, m.screen(.paused));
    _ = m.update(.paused, .options, false);
    _ = m.update(.title, null, false);
    try testing.expectEqual(Screen.title, m.screen(.title));
}

test "menus: every screen's commands are rows its layout names" {
    for (std.enums.values(Screen)) |s| {
        if (s == .hud) try testing.expectEqual(@as(?[]const u8, null), s.layout()) else try testing.expect(s.layout() != null);
    }
}
