//! Every word the court's code draws, from the `court:strings` tables in the chosen language
//! (`localization.md` §6, ADR-0099). The source holds none.
//!
//! The screens name most words by key in their layouts, and `app` resolves those. What is left
//! is drawn by code: the HUD, the question, the Controls rows and the names of bindings. They
//! are formatted here once each time the words may change (`Words.update`), and the words that
//! carry a value are formatted each frame by `format`, with the value as an argument.
//!
//! **A field's default is its key**, so a `Text` nobody read shows its keys, legible and
//! obviously placeholders. A key the tables lack is drawn `⟦court:strings/key⟧` and counted in
//! `locale.Strings.report`, which fails a scripted run.
const std = @import("std");
const locale = @import("locale");

const Allocator = std.mem.Allocator;

pub const domain = locale.Domain.of("court:strings");

/// The words the HUD, the question and the end screens draw.
pub const Text = struct {
    goal_detail: []const u8 = "title.goal_detail",
    objective_gate: []const u8 = "hud.objective_gate",
    no_gate: []const u8 = "hud.no_gate",
    pause_hint: []const u8 = "hud.pause_hint",
    use_prompt: []const u8 = "hud.use_prompt",
    beacon_label: []const u8 = "hud.beacon_label",
    caught: []const u8 = "ended.caught",
    caught_detail: []const u8 = "ended.caught_detail",
    fell: []const u8 = "ended.fell",
    fell_detail: []const u8 = "ended.fell_detail",
    confirm_quit: []const u8 = "confirm.quit",
    confirm_restart: []const u8 = "confirm.restart",
    yes: []const u8 = "confirm.yes",
    no: []const u8 = "confirm.no",
    on: []const u8 = "options.on",
    off: []const u8 = "options.off",
};

/// The Controls and Options rows' words that code draws (M45, `input.md` §11).
pub const ControlsText = struct {
    system_default: []const u8 = "options.system_default",
    language_system: []const u8 = "options.language_system",
    action_move: []const u8 = "action.move",
    action_jump: []const u8 = "action.jump",
    action_use: []const u8 = "action.use",
    action_look_stick: []const u8 = "action.look_stick",
    action_menu_up: []const u8 = "action.menu_up",
    action_menu_down: []const u8 = "action.menu_down",
    action_menu_left: []const u8 = "action.menu_left",
    action_menu_right: []const u8 = "action.menu_right",
    action_menu_accept: []const u8 = "action.menu_accept",
    action_menu_back: []const u8 = "action.menu_back",
    action_panels: []const u8 = "action.panels",
    unbound: []const u8 = "controls.unbound",
    press_key: []const u8 = "controls.press_key",
    press_pad: []const u8 = "controls.press_pad",
    press_cancel: []const u8 = "controls.press_cancel",
    sequence_up: []const u8 = "controls.sequence_up",
    sequence_down: []const u8 = "controls.sequence_down",
    sequence_left: []const u8 = "controls.sequence_left",
    sequence_right: []const u8 = "controls.sequence_right",
    another_action: []const u8 = "controls.another_action",
    conflict_hint: []const u8 = "controls.conflict_hint",
};

/// The sources a binding names that the court gives a word (`source.<name>` in the tables),
/// and the face labels a pad prints (`face.<label>`). A source not listed is shown by its own
/// name and never looked up, so it is not counted missing.
pub const source_names = [_][]const u8{
    "mouse.left",           "mouse.right",           "mouse.middle",      "mouse.back",
    "mouse.forward",        "mouse.wheel_up",        "mouse.wheel_down",  "mouse.wheel_left",
    "mouse.wheel_right",    "pad.south",             "pad.east",          "pad.west",
    "pad.north",            "pad.back",              "pad.guide",         "pad.start",
    "pad.left_stick_press", "pad.right_stick_press", "pad.left_shoulder", "pad.right_shoulder",
    "pad.dpad_up",          "pad.dpad_down",         "pad.dpad_left",     "pad.dpad_right",
    "pad.misc1",            "pad.touchpad_press",    "pad.left_paddle1",  "pad.left_paddle2",
    "pad.right_paddle1",    "pad.right_paddle2",     "pad.left_stick",    "pad.right_stick",
    "pad.left_x",           "pad.left_y",            "pad.right_x",       "pad.right_y",
    "pad.left_trigger",     "pad.right_trigger",
};
pub const face_labels = [_][]const u8{ "a", "b", "x", "y", "cross", "circle", "square", "triangle" };

/// What a binding's source is called on screen. Empty until read: then every source is shown
/// by its name.
pub const SourceNames = struct {
    sources: ?*const [source_names.len][]const u8 = null,
    faces: ?*const [face_labels.len][]const u8 = null,

    /// The word for a source (`pad.start`), or null when the court gives it none.
    pub fn source(self: SourceNames, name: []const u8) ?[]const u8 {
        const words = self.sources orelse return null;
        for (source_names, words) |n, w| if (std.mem.eql(u8, n, name)) return w;
        return null;
    }

    /// The word for a face label (`a`, `cross`, ...), or null.
    pub fn face(self: SourceNames, label: []const u8) ?[]const u8 {
        const words = self.faces orelse return null;
        for (face_labels, words) |n, w| if (std.mem.eql(u8, n, label)) return w;
        return null;
    }
};

/// The words above, formatted in the chosen language and owned. Formatted again when the
/// string generation moves: a language chosen, the OS's list changed, or content reloaded.
pub const Words = struct {
    arena: std.heap.ArenaAllocator,
    text: Text = .{},
    controls: ControlsText = .{},
    sources: [source_names.len][]const u8 = @splat(""),
    faces: [face_labels.len][]const u8 = @splat(""),
    read: bool = false,
    generation: u64 = 0,

    pub fn init(gpa: Allocator) Words {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(self: *Words) void {
        self.arena.deinit();
    }

    /// Formats every word again when `generation` is not the one last read.
    pub fn update(self: *Words, strings: *locale.Strings, generation: u64) Allocator.Error!void {
        if (self.read and generation == self.generation) return;
        _ = self.arena.reset(.retain_capacity);
        const arena = self.arena.allocator();
        self.text = try readAll(Text, arena, strings);
        self.controls = try readAll(ControlsText, arena, strings);
        for (source_names, &self.sources) |name, *word| word.* = try formatPrefixed(arena, strings, "source.", name);
        for (face_labels, &self.faces) |label, *word| word.* = try formatPrefixed(arena, strings, "face.", label);
        self.read = true;
        self.generation = generation;
    }

    pub fn sourceNames(self: *const Words) SourceNames {
        if (!self.read) return .{};
        return .{ .sources = &self.sources, .faces = &self.faces };
    }
};

/// Every field of `T`, each the message its default names.
fn readAll(comptime T: type, arena: Allocator, strings: *locale.Strings) Allocator.Error!T {
    var out: T = .{};
    inline for (@typeInfo(T).@"struct".fields) |field| {
        @field(out, field.name) = try format(arena, strings, field.defaultValue().?, &.{});
    }
    return out;
}

fn formatPrefixed(arena: Allocator, strings: *locale.Strings, comptime prefix: []const u8, name: []const u8) Allocator.Error![]const u8 {
    var key: [prefix.len + 32]u8 = undefined;
    const spelled = std.fmt.bufPrint(&key, prefix ++ "{s}", .{name}) catch return name;
    return format(arena, strings, spelled, &.{});
}

/// The message for `key` with `args`, formatted in the chosen language into `arena`. With no
/// strings (a test that reads none), its key spelled as a missing one.
pub fn format(arena: Allocator, strings: ?*locale.Strings, key: []const u8, args: []const locale.Arg) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    if (strings) |s| {
        s.format(&out.writer, domain, key, args) catch return error.OutOfMemory;
    } else {
        out.writer.print("\u{27e6}{s}/{s}\u{27e7}", .{ domain.name, key }) catch return error.OutOfMemory;
    }
    return out.toOwnedSlice();
}

/// The HUD's counted lines (`localization.md` §6.2), formatted with each language's plural
/// rules into the frame's arena.
pub const HudLines = struct { count: []const u8, beacons: []const u8, objective: []const u8, goal: []const u8 };

pub fn hudLines(arena: Allocator, strings: ?*locale.Strings, lit: usize, total: usize) Allocator.Error!HudLines {
    const counts = [_]locale.Arg{ .int("lit", @intCast(lit)), .int("total", @intCast(total)) };
    return .{
        .count = try format(arena, strings, "hud.count", &counts),
        .beacons = try format(arena, strings, "hud.beacons", &counts),
        .objective = try format(arena, strings, "hud.objective", counts[1..]),
        .goal = try format(arena, strings, "title.goal", counts[1..]),
    };
}

const testing = std.testing;

test "a text nobody read shows its keys" {
    const t: Text = .{};
    try testing.expectEqualStrings("hud.use_prompt", t.use_prompt);
    const names: SourceNames = .{};
    try testing.expect(names.source("mouse.left") == null);
}

test "with no strings, a message is its key spelled as missing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("\u{27e6}court:strings/hud.count\u{27e7}", try format(arena.allocator(), null, "hud.count", &.{}));
}
