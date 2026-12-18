//! A test's menus, driven as the court's host drives them (`game-ui.md` §12): each frame the
//! screen's real layout run by `hud.describe` through a kernel, the presses as `Nav`, and the
//! command read from what the screen reported. With no window or device, against the compiled
//! packages, so a scripted play-through in a test takes exactly the path a run takes.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const asset = @import("asset");
const platform = @import("platform");
const ui = @import("ui");
const app = @import("app");
const locale = @import("locale");
const options = @import("court_test_options");
const menus_mod = @import("menus.zig");
const hud = @import("hud.zig");
const controls = @import("controls.zig");
const rebinding = @import("rebinding.zig");
const text_mod = @import("text.zig");
const game_mod = @import("game.zig");

pub const size: core.math.Vec2 = .init(1280, 720);

/// A store's string tables and the words the court's code draws from them, in one language a
/// test chooses, as the engine holds them (`localization.md` §3.3). Stays where it is made: the
/// screens borrow `strings`.
pub const Worded = struct {
    strings: locale.Strings,
    words: text_mod.Words,
    /// Moves on each choice, as the engine's string generation does.
    generation: u64 = 1,
    /// Words a test formats for itself, to look for on screen.
    scratch: std.heap.ArenaAllocator,

    pub fn init(self: *Worded, gpa: std.mem.Allocator, store: *const data.Store, tag: []const u8) !void {
        self.* = .{ .strings = try locale.Strings.build(gpa, store), .words = .init(gpa), .scratch = .init(gpa) };
        try self.choose(tag);
    }

    pub fn deinit(self: *Worded, gpa: std.mem.Allocator) void {
        self.scratch.deinit();
        self.words.deinit();
        self.strings.deinit(gpa);
    }

    /// Chooses a language by tag, empty for every domain's base, and words everything again.
    pub fn choose(self: *Worded, tag: []const u8) !void {
        const wanted: []const []const u8 = if (tag.len == 0) &.{} else &.{tag};
        self.strings.choose(locale.Chain.negotiate(&self.strings, wanted));
        self.generation += 1;
        try self.words.update(&self.strings, self.generation);
    }

    /// The message for `key`, as a screen draws it.
    pub fn word(self: *Worded, key: []const u8) []const u8 {
        return self.with(key, &.{});
    }

    pub fn with(self: *Worded, key: []const u8, args: []const locale.Arg) []const u8 {
        return text_mod.format(self.scratch.allocator(), &self.strings, key, args) catch "";
    }
};

/// The fallback look, enough to lay a screen out and hit-test it.
pub fn testStyle() ui.Style {
    return .{
        .font = .{ .cell = .init(8, 8) },
        .text_scale = 2,
        .line_height = 34,
        .padding = .init(14, 8),
        .spacing = 6,
        .text = .white,
        .text_dim = .linear(0.6, 0.6, 0.6, 1),
        .surface = .linear(0, 0, 0, 0.85),
        .control = .linear(0.1, 0.1, 0.1, 1),
        .control_hot = .linear(0.2, 0.2, 0.2, 1),
        .control_active = .linear(0.8, 0.8, 0.8, 1),
        .accent = .linear(0.5, 0.9, 0.7, 1),
    };
}

pub const Driver = struct {
    gpa: std.mem.Allocator,
    os: *platform.os.Os,
    schemas: data.Registry,
    store: data.Store,
    diags: data.Diagnostics,
    bytes: [2][]u8,
    ctx: ui.Context,
    arena: std.heap.ArenaAllocator,
    layouts: std.EnumArray(menus_mod.Screen, ?app.UiLayoutHeld),
    worded: Worded,
    /// The Language row's names: "System", then each installed language's.
    languages: [locale.strings.max_locales + 1][]const u8 = undefined,
    language: usize = 0,
    menus: menus_mod.Menus = .{},
    chosen: menus_mod.Options = .{},
    frame: u64 = 0,
    /// The most any frame left unbound, over the run.
    missing: u32 = 0,

    pub fn init(gpa: std.mem.Allocator) !*Driver {
        const self = try gpa.create(Driver);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .os = try platform.os.Os.init(gpa, .{}),
            .schemas = .init(gpa, .default),
            .store = .init(gpa, .default),
            .diags = .init(gpa, .default),
            .bytes = undefined,
            .ctx = .init(gpa, testStyle()),
            .arena = .init(gpa),
            .layouts = .initFill(null),
            .worded = undefined,
        };
        try asset.schemas.registerAll(gpa, &self.schemas);
        try asset.ui_layout.registerAll(gpa, &self.schemas);
        for ([_][]const u8{ options.core_package, options.package }, [_][]const u8{ "foundry:core", "court:content" }, 0..) |path, name, i| {
            self.bytes[i] = try self.os.readFile(gpa, path, 16 * 1024 * 1024);
            _ = try self.store.add(gpa, name, self.bytes[i], &self.schemas, &self.diags);
        }
        try self.worded.init(gpa, &self.store, "");
        for (std.enums.values(menus_mod.Screen)) |s| if (s.layout()) |name| self.layouts.set(s, .init(.fromString(name)));
        return self;
    }

    pub fn deinit(self: *Driver) void {
        const gpa = self.gpa;
        for (&self.layouts.values) |*h| if (h.*) |*held| held.deinit();
        self.worded.deinit(gpa);
        self.arena.deinit();
        self.ctx.deinit();
        self.store.deinit(gpa);
        for (self.bytes) |b| gpa.free(b);
        self.diags.deinit(gpa);
        self.schemas.deinit(gpa);
        self.os.deinit();
        gpa.destroy(self);
    }

    pub const Step = struct { command: menus_mod.Command, result: hud.Result };

    /// One frame of the menus over `phase`: `keys` pressed, and `input`'s pointer if a test
    /// gives one (none, a script's, otherwise).
    pub fn step(self: *Driver, phase: game_mod.Phase, keys: menus_mod.Keys, input: ?ui.Input) !Step {
        self.frame += 1;
        const screen = self.menus.screen(phase);
        const layout: ?*const ui.Layout = if (self.layouts.getPtr(screen).*) |*held| try held.get(self.gpa, &self.store, &self.worded.strings, 1, self.worded.generation, &self.diags) else null;
        var in: ui.Input = input orelse .{ .pointer = .init(-1, -1) };
        if (input == null) in.nav = controls.keysNav(keys);
        in.frame = self.frame;
        _ = self.arena.reset(.retain_capacity);
        self.ctx.begin(in, .init(0, 0, size.x, size.y));
        const words = &self.worded.words;
        const lines = try text_mod.hudLines(self.arena.allocator(), &self.worded.strings, 1, 3);
        self.languages[0] = words.controls.language_system;
        for (self.worded.strings.locales, 1..) |l, i| self.languages[i] = l.name;
        var result = try hud.describe(&self.ctx, .{
            .phase = phase,
            .menus = &self.menus,
            .text = &words.text,
            .controls_text = &words.controls,
            .layout = layout,
            .size = size,
            .outputs = &.{words.controls.system_default},
            .strings = &self.worded.strings,
            .count_line = lines.count,
            .beacons_line = lines.beacons,
            .objective_line = lines.objective,
            .goal_line = lines.goal,
            .languages = self.languages[0 .. self.worded.strings.locales.len + 1],
            .language = self.language,
        }, &self.chosen, self.arena.allocator(), self.menus.takeRefocus());
        self.ctx.end();
        if (result.answer == null) result.back = self.ctx.backRequested();
        if (result.opened) self.menus.confirm_opened = true;
        // The Language row applies at once, as the court's host does: words again next frame.
        if (result.language) |at| {
            self.language = at;
            try self.worded.choose(if (at == 0) "" else self.worded.strings.locales[at - 1].tag);
        }
        self.missing = @max(self.missing, result.report.missing);

        var command: menus_mod.Command = .none;
        if (screen == .controls) {
            // Browsing only: a test does not capture a binding through here.
            const closed = result.back or if (result.controls_clicked) |c| c.row == rebinding.back_row else false;
            if (closed) self.menus.closeControls();
        } else if (result.answer) |yes| {
            command = self.menus.answer(yes);
        } else command = self.menus.update(phase, result.picked, result.back);
        return .{ .command = command, .result = result };
    }
};
