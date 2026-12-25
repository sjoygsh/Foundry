//! The belfry's screens as one value the host runs each frame. It holds which screen is up and what
//! is half typed on it, and nothing of the game: what a player chose comes back as a `Command`, and
//! the host carries it out.
//!
//! Every screen is a layout (`content/layouts.fdt`) and every word a message of `belfry:strings`,
//! so a mod restyles or rewords one with no code. Each works from a pad, from keys and from a mouse.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const data = @import("data");
const input_mod = @import("input");
const locale = @import("locale");
const platform = @import("platform");
const render2d = @import("render2d");
const ui = @import("ui");
const controls = @import("controls.zig");
const hud_mod = @import("hud.zig");
const kit = @import("kit.zig");
const mods_screen = @import("mods_screen.zig");
const questions_mod = @import("questions.zig");
const save_screen = @import("save_screen.zig");
const state = @import("state.zig");
const text_mod = @import("text.zig");
const Env = kit.Env;

const Allocator = std.mem.Allocator;
const Vec2 = core.math.Vec2;
pub const Options = @import("prefs.zig").Options;
pub const Applied = save_screen.Applied;

/// What the host does next. At most one a frame.
pub const Command = union(enum) {
    none,
    /// A new game, from the title.
    play,
    /// Pause was pressed in play.
    pause,
    resume_game,
    /// From the beginning, from a pause or the end.
    restart,
    to_title,
    quit,
    /// Write the world into this slot. The label is good until the next frame.
    save: save_screen.Save,
    /// `Menus.saves.takeSlot` has the save, read and compared.
    load: u32,
    /// A profile was written for the next start: note it, and the save to open, and flush.
    mods_applied: Applied,
    /// Every question is answered: mods' code may be loaded.
    questions_done,
    /// `Menus.options` changed.
    options,
    /// A position in `View.outputs`, `View.languages`.
    output: usize,
    language: usize,
    window_size: platform.Size,
    /// For `app.rebinding.save`.
    rebind: app.rebinding.Change,
};

/// What a frame is given. Plain values and borrows, so a test builds one with no engine.
pub const View = struct {
    phase: state.Phase,
    size: Vec2,
    strings: *locale.Strings,
    store: *const data.Store,
    content_generation: u64,
    string_generation: u64,
    diags: *data.Diagnostics,

    snapshot: *const platform.InputSnapshot,
    map: *const input_mod.Map,
    /// The keyboard layout's own names for keys.
    labels: ?controls.Labels = null,
    device: controls.LastDevice = .{},

    hud: hud_mod.Hud = .{},
    place: text_mod.Place = .unknown,

    slots: ?*app.Slots = null,
    saver: ?*const save_screen.Saver = null,
    textures: ?save_screen.Textures = null,
    packages: []const save_screen.Package = &.{},
    mods: ?*app.ModSet = null,
    mods_dir: []const u8 = "",

    /// Options' lists, each with the position chosen now.
    outputs: []const []const u8 = &.{},
    output: usize = 0,
    languages: []const []const u8 = &.{},
    language: usize = 0,
    window_sizes: []const platform.Size = &.{},
    window_size: platform.Size = .{ .width = 0, .height = 0 },
};

pub const Menus = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    layouts: kit.Layouts,
    page: Page = .root,
    /// The phase the screens were last described over.
    phase: ?state.Phase = null,
    options: Options = .{},
    saves: save_screen.SaveScreen,
    mods: mods_screen.ModsScreen = .{},
    questions: questions_mod.Questions,
    rebinder: controls.Rebinder = .{},
    question: ?Question = null,
    confirm: kit.Confirm = .{},
    /// A node to give the focus to once: the one a screen over this one was opened from.
    focus: ?[]const u8 = null,
    /// What the last frame left unbound or cut.
    report: kit.Report = .{},
    /// The last frame's arrows moved the focus, for the host's sound.
    moved: bool = false,

    pub const Page = enum { root, options, controls, saves, mods };
    const Question = enum { quit, restart, to_title };

    pub fn init(gpa: Allocator) Menus {
        return .{
            .gpa = gpa,
            .arena = .init(gpa),
            .layouts = .init(),
            .saves = .init(gpa),
            .questions = .init(gpa),
        };
    }

    /// `textures` is what the saves' pictures were made with, so call this before the renderer's.
    pub fn deinit(self: *Menus, textures: ?save_screen.Textures) void {
        self.questions.deinit();
        self.saves.deinit(textures);
        self.layouts.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    /// Before any mod's code is loaded. True when there is something to ask: run frames until
    /// `questions_done`. The questions stand over whatever phase the game is in.
    pub fn startQuestions(self: *Menus, set: *const app.ModSet) Allocator.Error!bool {
        return self.questions.begin(set);
    }

    /// Whether the kernel should be drawn over the game rather than beside it, and the pointer
    /// shown: every screen but the HUD.
    pub fn showing(self: *const Menus, phase: state.Phase) bool {
        return phase != .playing or self.questions.pending();
    }

    /// The layout that is up.
    pub fn current(self: *const Menus, phase: state.Phase) kit.Name {
        if (self.questions.pending()) return .question;
        if (phase == .playing) return .hud;
        return switch (self.page) {
            .root => switch (phase) {
                .title => .title,
                .paused => .pause,
                else => .ended,
            },
            .options => .options,
            .controls => .controls,
            .saves => switch (self.saves.page) {
                .list => .saves,
                .rename => .rename,
                .other => .other_mods,
                .next => .next_start,
            },
            .mods => switch (self.mods.page) {
                .list => .mods,
                .mod => .mod,
                .conflicts, .problems => .report,
                .rename => .rename,
            },
        };
    }

    /// The images a frame's draw list indexes: the theme's atlas, then the saves' pictures.
    pub fn images(self: *const Menus, atlas: render2d.TextureHandle) [save_screen.Pictures.capacity + 1]render2d.TextureHandle {
        return self.saves.pictures.table(atlas);
    }

    /// The save a player chose to open at this start (`Preferences.takeSlot`), once the questions are
    /// done. The same path as the save screen's: with other mods running, it asks.
    pub fn openSave(self: *Menus, view: View, key: u32) Allocator.Error!Command {
        // First, so that entering the title does not put this screen away again.
        try self.enterPhase(view);
        const command = commandOf(try self.saves.open(self.savesView(view), key));
        if (command == .none) {
            self.page = .saves;
            self.saves.selected = key;
        }
        return command;
    }

    /// The host could not load the save, or make one: said on the save screen.
    pub fn saveFailed(self: *Menus, view: View, err: anyerror) Allocator.Error!void {
        try self.enterPhase(view);
        self.page = .saves;
        try self.saves.enter(self.savesView(view));
        self.saves.failed(err);
    }

    /// Describes one frame into `ctx`, which has its style and skin, and begins and ends it.
    /// `input` is the host's, with `controls.menuNav`'s intents.
    pub fn frame(self: *Menus, ctx: *ui.Context, input: ui.Input, view: View) Allocator.Error!Command {
        _ = self.arena.reset(.retain_capacity);
        self.report = .{};
        const env: Env = .{
            .gpa = self.gpa,
            .ctx = ctx,
            .t = .{ .arena = self.arena.allocator(), .strings = view.strings },
            .size = view.size,
            .layouts = &self.layouts,
            .store = view.store,
            .content_generation = view.content_generation,
            .string_generation = view.string_generation,
            .diags = view.diags,
            .report = &self.report,
        };
        try self.enterPhase(view);
        if (view.slots) |slots| self.saves.pictures.update(self.gpa, slots, view.textures);

        // While a binding is listened for, every press is the capture's.
        const listening = self.page == .controls and self.rebinder.busy();
        var given = input;
        if (listening) given.nav = .{};
        const before = ctx.focus;
        ctx.begin(given, .init(0, 0, view.size.x, view.size.y));
        var command = self.describe(&env, view, input.nav) catch |err| {
            ctx.end();
            return err;
        };
        ctx.end();
        self.moved = ctx.focus != before and (given.nav.up or given.nav.down or given.nav.left or given.nav.right);
        if (command == .none and !listening and ctx.backRequested()) command = try self.back(view);
        return command;
    }

    /// The first frame over a new phase: its own screen, with the saves listed for what offers one.
    fn enterPhase(self: *Menus, view: View) Allocator.Error!void {
        if (self.phase == view.phase) return;
        self.phase = view.phase;
        self.page = .root;
        self.question = null;
        self.confirm = .{};
        self.rebinder = .{};
        self.focus = null;
        if (view.phase == .playing) return;
        try self.saves.refresh(self.savesView(view));
        const offers = view.phase != .paused and self.saves.latest() != null;
        if (offers) self.focus = "latest";
    }

    fn savesView(_: *const Menus, view: View) save_screen.View {
        return .{
            .slots = view.slots,
            .saver = view.saver,
            .in_game = view.phase == .paused,
            .place = view.place,
            .packages = view.packages,
            .mods = view.mods,
            .mods_dir = view.mods_dir,
        };
    }

    fn describe(self: *Menus, env: *const Env, view: View, nav: ui.Nav) Allocator.Error!Command {
        if (self.questions.pending()) {
            try veil(env);
            const set = view.mods orelse return .questions_done;
            return if (try self.questions.frame(env, set)) .questions_done else .none;
        }
        if (view.phase == .playing) {
            const keys: hud_mod.Keys = .{
                .use = try self.keyOf(env, view, controls.ids.use),
                .drop = try self.keyOf(env, view, controls.ids.drop),
                .pause = try self.keyOf(env, view, controls.ids.pause),
            };
            try hud_mod.describe(env, view.hud, keys, if (view.saver) |s| s.busy() else false);
            return .none;
        }
        try veil(env);
        return switch (self.page) {
            .root => self.root(env, view),
            .options => self.optionsFrame(env, view),
            .controls => self.controlsFrame(env, view, nav),
            .saves => self.after(try self.saves.frame(env, self.savesView(view)), "saves"),
            .mods => switch (try self.mods.frame(env, .{ .mods = view.mods, .mods_dir = view.mods_dir })) {
                .none => .none,
                .back => self.toRoot("mods"),
                .applied => |a| .{ .mods_applied = a },
            },
        };
    }

    fn keyOf(_: *const Menus, env: *const Env, view: View, id: core.ContentId) Allocator.Error![]const u8 {
        return controls.actionLabel(env.t, view.map, id, view.device, view.snapshot, view.labels);
    }

    fn after(self: *Menus, event: save_screen.Event, from: []const u8) Command {
        return if (event == .back) self.toRoot(from) else commandOf(event);
    }

    fn commandOf(event: save_screen.Event) Command {
        return switch (event) {
            .none, .back => .none,
            .save => |s| .{ .save = s },
            .load => |key| .{ .load = key },
            .mods_applied => |a| .{ .mods_applied = a },
            .quit => .quit,
        };
    }

    fn toRoot(self: *Menus, focus: []const u8) Command {
        self.page = .root;
        self.focus = focus;
        return .none;
    }

    /// Back, with nothing of the kernel's to close.
    fn back(self: *Menus, view: View) Allocator.Error!Command {
        if (self.questions.pending()) {
            self.questions.back();
            return .none;
        }
        if (view.phase == .playing) return .pause;
        switch (self.page) {
            .root => switch (view.phase) {
                .title => self.question = .quit,
                .paused => return .resume_game,
                else => return .to_title,
            },
            .options => return self.toRoot("options"),
            .controls => {
                self.page = .options;
                self.focus = "controls";
            },
            .saves => return self.after(self.saves.back(), "saves"),
            .mods => if (try self.mods.back(.{ .mods = view.mods }) == .back) return self.toRoot("mods"),
        }
        return .none;
    }

    // -- title, pause and the end --

    fn root(self: *Menus, env: *const Env, view: View) Allocator.Error!Command {
        const t = env.t;
        const name: kit.Name = switch (view.phase) {
            .title => .title,
            .paused => .pause,
            else => .ended,
        };
        try self.saves.follow(self.savesView(view));
        // The focus is given at a run, so a question's popup must not be open over a stale one.
        var s = try env.open(name) orelse return .none;
        const latest = self.saves.latest();
        switch (name) {
            .title => s.visible("mods", view.mods != null),
            .pause => try s.text("count_words", try hud_mod.countWords(env, view.hud)),
            else => {
                const won = view.phase == .won;
                s.visible("won", won);
                s.visible("lost", !won);
                if (!won) try s.text("lost", try t.word(if (view.phase == .caught) "ended.caught" else "ended.drowned"));
                try s.text("detail", try t.word(switch (view.phase) {
                    .won => "ended.won_detail",
                    .caught => "ended.caught_detail",
                    else => "ended.drowned_detail",
                }));
            },
        }
        if (name != .pause) s.visible("latest", latest != null);
        if (name != .ended) s.enable("saves", view.slots != null);
        // An autosave that failed is said where the player next looks.
        const failure = if (view.saver) |saver| saver.failure else null;
        s.visible("note", failure != null);
        if (failure) |key| try s.text("note", try t.word(key));
        const focus = self.focus;
        self.focus = null;
        try env.run(name, &s, focus);

        if (self.question) |q| {
            const yes = try self.confirm.ask(env, try t.word(switch (q) {
                .quit => "confirm.quit",
                .restart => "confirm.restart",
                .to_title => "confirm.to_title",
            })) orelse return .none;
            self.question = null;
            if (!yes) return .none;
            return switch (q) {
                .quit => .quit,
                .restart => .restart,
                .to_title => .to_title,
            };
        }
        if (s.clicked("latest")) if (latest) |key| return self.openSave(view, key);
        if (s.clicked("saves")) {
            self.page = .saves;
            try self.saves.enter(self.savesView(view));
        }
        if (s.clicked("options")) self.page = .options;
        if (s.clicked("mods")) {
            self.page = .mods;
            self.mods.enter();
        }
        if (s.clicked("play")) return .play;
        if (s.clicked("quit")) self.question = .quit;
        if (s.clicked("resume_game")) return .resume_game;
        // At the end there is nothing left to lose, and nothing is asked.
        if (s.clicked("restart")) if (name == .ended) return .restart else {
            self.question = .restart;
        };
        if (s.clicked("to_title")) if (name == .ended) return .to_title else {
            self.question = .to_title;
        };
        return .none;
    }

    // -- options and controls --

    fn optionsFrame(self: *Menus, env: *const Env, view: View) Allocator.Error!Command {
        const t = env.t;
        var s = try env.open(.options) orelse return .none;
        const o = &self.options;
        inline for (.{ "volume", "music", "effects" }) |name| {
            try s.slider(name, &@field(o, name));
            try s.text(name ++ "_value", try t.with("options.volume_value", &.{.float("value", @field(o, name))}));
        }
        try s.slider("sensitivity", &o.sensitivity);
        try s.text("sensitivity_value", try t.with("options.sensitivity_value", &.{.float("value", o.sensitivity)}));
        try s.checkbox("invert", &o.invert);
        try s.text("invert_state", try t.word(if (o.invert) "options.on" else "options.off"));

        const chosen = try t.arena.alloc(usize, 3);
        chosen[0] = view.output;
        chosen[1] = view.language;
        try s.choices("output", view.outputs, &chosen[0]);
        try s.choices("language", view.languages, &chosen[1]);
        // A size the player dragged is shown first, as the one there is.
        var sizes: std.ArrayList(platform.Size) = .empty;
        const at = for (view.window_sizes, 0..) |size, i| {
            if (std.meta.eql(size, view.window_size)) break i;
        } else null;
        if (at == null) try sizes.append(t.arena, view.window_size);
        try sizes.appendSlice(t.arena, view.window_sizes);
        chosen[2] = at orelse 0;
        const names = try t.arena.alloc([]const u8, sizes.items.len);
        for (sizes.items, names) |size, *name| name.* = try t.with("options.size", &.{ .int("width", size.width), .int("height", size.height) });
        try s.choices("window_size", names, &chosen[2]);

        const focus = self.focus;
        self.focus = null;
        try env.run(.options, &s, focus);

        if (s.clicked("controls")) {
            self.page = .controls;
            self.rebinder = .{};
        }
        if (s.clicked("back")) return self.toRoot("options");
        if (s.changed("output")) return .{ .output = chosen[0] };
        if (s.changed("language")) return .{ .language = chosen[1] };
        if (s.changed("window_size")) return .{ .window_size = sizes.items[chosen[2]] };
        inline for (.{ "volume", "music", "effects", "sensitivity", "invert" }) |name| if (s.changed(name)) return .options;
        return .none;
    }

    fn controlsFrame(self: *Menus, env: *const Env, view: View, nav: ui.Nav) Allocator.Error!Command {
        // The capture first, on this frame's presses, so the line shows what it now waits for.
        const was = self.rebinder.busy();
        const heard = if (was) self.rebinder.update(nav, view.snapshot, view.map) else null;
        var s = try env.open(.controls) orelse return if (heard) |change| .{ .rebind = change } else .none;
        const table: controls.Table = try .of(env.t, &self.rebinder, view.map, view.labels, view.device.state(view.snapshot));
        s.count("rows", controls.rows.len);
        for (table.names, table.cells, 0..) |name, cells, i| {
            try s.textAt("action_name", i, name);
            // A list of bindings is as long as the player made it.
            const pad = env.ctx.style.padding.x * 2;
            try s.textAt("key_cell", i, try env.fit(cells[0], 280 - pad));
            try s.textAt("pad_cell", i, try env.fit(cells[1], 330 - pad));
        }
        try s.text("line", table.line);
        try s.text("detail_line", table.detail);
        try env.run(.controls, &s, null);
        if (heard) |change| return .{ .rebind = change };
        // A mouse press while it listens is the capture's.
        if (was) return .none;
        if (s.clicked("key")) if (s.item("key")) |i| self.rebinder.begin(view.map, i, .keyboard);
        if (s.clicked("pad")) if (s.item("pad")) |i| self.rebinder.begin(view.map, i, .pad);
        if (s.clicked("reset")) return .{ .rebind = app.rebinding.restore_defaults };
        if (s.clicked("back")) {
            self.page = .options;
            self.focus = "controls";
        }
        return .none;
    }
};

/// The scene behind a menu, dimmed by the theme's surface. A menu owns the pointer wherever it is.
fn veil(env: *const Env) Allocator.Error!void {
    const all: core.math.Rect = .init(0, 0, env.size.x, env.size.y);
    try env.ctx.list.addRect(env.ctx.gpa, all, env.ctx.style.surface);
    env.ctx.blockPointer(all);
}
