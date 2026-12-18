//! The court's HUD and menus, described into a `ui.Context` (playable3d.md §6.1, `game-ui.md`
//! §12).
//!
//! **The HUD is code;** every menu screen is a layout (`content/layouts.fdt`) that a `ui.Screen`
//! runs, with the court's words and values bound into it by name. The look is
//! `court:ui.theme`'s (ADR-0041): this file names colours and patches by role and holds no
//! colour of its own. Every word is a message of `court:strings` (`text.zig`, M46): the
//! layouts name theirs by key, and this file draws the rest, formatting those that carry a
//! value in the chosen language.
//!
//! It decides nothing: it reports what was picked, answered or changed, and `Menus.update`
//! turns that into a command.
const std = @import("std");
const core = @import("core");
const ui = @import("ui");
const locale = @import("locale");
const menus_mod = @import("menus.zig");
const game_mod = @import("game.zig");
const text_mod = @import("text.zig");
const Text = text_mod.Text;
const ControlsText = text_mod.ControlsText;
const rebinding = @import("rebinding.zig");

const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Item = menus_mod.Item;
const Options = menus_mod.Options;
const Allocator = std.mem.Allocator;

/// An unlit beacon's place on screen, projected by the host with its own camera, and how far
/// away it is (`game-ui.md` §11.3).
pub const Label = struct { point: Vec2, distance: f32 };

/// What one frame shows. Plain values, so a test builds one with no engine.
pub const View = struct {
    phase: game_mod.Phase,
    menus: *const menus_mod.Menus,
    text: *const Text,
    /// The layout of the screen that is up, resolved by the host; null draws only its veil.
    layout: ?*const ui.Layout = null,
    lit: usize = 0,
    beacons: usize = 0,
    /// A beacon is in the look and within reach.
    aimed: bool = false,
    gate_open: bool = false,
    has_gate: bool = true,
    /// Whether the goal line is still up: the first seconds of each game.
    show_goal: bool = false,
    size: Vec2,
    /// M45 (`input.md` §11): the Controls and Output rows' words, the prompt's key cap (Use's
    /// binding on the device in use), the outputs to choose from with the one playing, and the
    /// Controls table.
    controls_text: *const ControlsText = &default_controls_text,
    use_label: []const u8 = "",
    outputs: []const []const u8 = &.{},
    output: usize = 0,
    table: ?*const rebinding.Table = null,
    /// The unlit beacons the HUD labels.
    labels: []const Label = &.{},
    /// M46 (`localization.md` §6.2): the tables, for the words a screen formats with a value;
    /// null in a test that reads none, which draws each such word as its missing key.
    strings: ?*locale.Strings = null,
    /// The HUD's counted lines, formatted by the host each frame so it can time them: the
    /// count, the beacons lit, the objective and the goal.
    count_line: []const u8 = "",
    beacons_line: []const u8 = "",
    objective_line: []const u8 = "",
    goal_line: []const u8 = "",
    /// The Language row: "System", then each installed language's name, and the one chosen.
    languages: []const []const u8 = &.{},
    language: usize = 0,
};

const default_controls_text: ControlsText = .{};

pub const Result = struct {
    /// A command row picked by the pointer or by accept.
    picked: ?Item = null,
    /// The kernel was asked to go back, with nothing open to close: read after `Context.end`,
    /// which decides it, by whoever ends the frame.
    back: bool = false,
    /// A slider or the check changed; `options` already holds the new value.
    options_changed: bool = false,
    /// The output chosen in the dropdown, as a position in `View.outputs`.
    output: ?usize = null,
    /// The language chosen in its dropdown, as a position in `View.languages`.
    language: ?usize = null,
    /// On the Controls screen: a cell pressed or accepted.
    controls_clicked: ?rebinding.Cell = null,
    /// The modal's answer, or that `back` closed it.
    answer: ?bool = null,
    /// What the screen's layout left unbound (`ui.Screen.report`).
    report: ui.ScreenReport = .{},
    /// The modal opened this frame; the host notes it (`Menus.confirm_opened`).
    opened: bool = false,
};

/// The modal's id, the same every frame so the kernel keeps it open.
pub const confirm_id: ui.Id = ui.Id.root.child("court").child("confirm");

/// Describes the frame's HUD or menu. `options` is edited in place by a slider or the check.
/// `arena` holds the frame's bindings, and must last as long as the frame's queries.
/// `refocus` is a row to give the focus to once, the one a screen over this one was opened
/// from.
pub fn describe(ctx: *ui.Context, view: View, options: *Options, arena: Allocator, refocus: ?Item) Allocator.Error!Result {
    const screen = view.menus.screen(view.phase);
    if (screen == .hud) {
        try hud(ctx, view);
        return .{};
    }
    try veil(ctx, view);
    var result: Result = .{};
    if (view.layout) |layout| try runScreen(ctx, view, screen, layout, options, arena, refocus, &result);
    try confirm(ctx, view, &result);
    return result;
}

fn hud(ctx: *ui.Context, view: View) Allocator.Error!void {
    const style = ctx.style;
    const t = view.text;
    const line = style.line_height;

    // Top left: the count, a segment per beacon, and what is being counted.
    try text(ctx, view.count_line, .init(24, 20), style.text, 1.5);
    const segment: Vec2 = .init(30, 6);
    for (0..view.beacons) |n| {
        const at: Rect = .init(24 + @as(f32, @floatFromInt(n)) * (segment.x + 4), 20 + line + 4, segment.x, segment.y);
        try ctx.list.addRect(ctx.gpa, at, if (n < view.lit) style.accent else style.control_hot);
    }
    try text(ctx, view.beacons_line, .init(24, 20 + line + 18), style.text_dim, 1);

    // Top centre: the objective, and under it the goal for the first seconds of a game.
    const objective = if (view.gate_open) t.objective_gate else view.objective_line;
    try centred(ctx, objective, view.size.x / 2, 20, if (view.gate_open) style.accent else style.text, 1);
    if (!view.has_gate) {
        try centred(ctx, t.no_gate, view.size.x / 2, 20 + line, negative(ctx), 1);
    } else if (view.show_goal) {
        try centred(ctx, view.goal_line, view.size.x / 2, 20 + line, style.text_dim, 1);
        try centred(ctx, t.goal_detail, view.size.x / 2, 20 + line * 2 - 8, style.text_dim, 1);
    }

    // Top right: how to get out.
    const hint = measure(ctx, t.pause_hint, 1);
    try text(ctx, t.pause_hint, .init(view.size.x - 24 - hint.x, 20), style.text_dim, 1);

    // The centre mark.
    const centre = view.size.scale(0.5);
    const dot: Rect = .init(centre.x - 3, centre.y - 3, 6, 6);
    const drawn = if (ctx.skin) |skin| skin.icon("reticle") else null;
    if (drawn) |source| {
        try ui.imageIn(ctx, source, dot, style.text);
    } else {
        try ctx.list.addRect(ctx.gpa, dot, style.text);
    }

    // The prompt, when a beacon is in the look and in reach: a key cap and what it does.
    if (view.aimed) {
        const key = measure(ctx, view.use_label, 1);
        const words = measure(ctx, t.use_prompt, 1);
        const cap: Rect = .init(0, 0, key.x + style.padding.x * 2, line);
        const total = cap.w + 12 + words.x;
        const left = centre.x - total / 2;
        const top = view.size.y * 0.62;
        try part(ctx, .init(left, top, cap.w, cap.h), .button, style.control);
        try text(ctx, view.use_label, .init(left + style.padding.x, top + (line - key.y) / 2), style.text, 1);
        try text(ctx, t.use_prompt, .init(left + cap.w + 12, top + (line - words.y) / 2), style.text, 1);
    }

    // Over each unlit beacon, its word (`game-ui.md` §12): larger as it nears, faded out past
    // 12 m. Anchored labels draw from distance glyphs, since their size changes every frame.
    for (view.labels, 0..) |l, i| {
        if (!(l.distance > 0) or !std.math.isFinite(l.distance)) continue;
        const fade = 1 - std.math.clamp((l.distance - label_fade_from) / label_fade_over, 0, 1);
        if (fade <= 0) continue;
        const saved = ctx.pushFade(fade);
        defer ctx.popFade(saved);
        const a = try ui.beginAnchored(ctx, ui.Id.root.child("court").child("beacon").childIndex(i), l.point, std.math.clamp(label_size_at / l.distance, 0.6, 2.5));
        try ui.label(ctx, t.beacon_label);
        ui.endAnchored(ctx, a);
    }
}

/// A beacon's label is at full strength to 12 m and gone 3 m further.
const label_fade_from: f32 = 12;
const label_fade_over: f32 = 3;
/// The distance at which a label is drawn at its theme size, and nearer, larger.
const label_size_at: f32 = 6;

/// Runs `layout` for `screen`: its words and values bound, then each command row's pick read
/// back by its node's name.
fn runScreen(ctx: *ui.Context, view: View, screen: menus_mod.Screen, layout: *const ui.Layout, options: *Options, arena: Allocator, refocus: ?Item, result: *Result) Allocator.Error!void {
    var s = try ui.Screen.begin(ctx, layout, arena);
    var dynamic: Dynamic = try .of(view, options, arena);
    // The end screen shows one of its two headings; the other's word is not bound, so it is
    // not counted unused.
    const hidden: []const u8 = if (screen != .ended) "" else if (view.phase == .won) "lost" else "won";
    try bindWords(&s, layout, view, &dynamic, hidden);

    switch (screen) {
        .ended => {
            s.visible("won", view.phase == .won);
            s.visible("lost", view.phase != .won);
        },
        .options => {
            try s.slider("volume", &options.volume);
            try s.slider("music", &options.music);
            try s.slider("effects", &options.effects);
            try s.slider("sensitivity", &options.sensitivity);
            try s.checkbox("invert", &options.invert);
            try s.choices("output", view.outputs, &dynamic.output);
            try s.choices("language", view.languages, &dynamic.language);
        },
        .controls => if (view.table) |table| {
            s.count("rows", rebinding.rows.len);
            for (0..rebinding.rows.len) |i| {
                try s.textAt("action_name", i, table.names[i]);
                try s.textAt("key_cell", i, table.cells[i][0]);
                try s.textAt("pad_cell", i, table.cells[i][1]);
            }
        },
        else => {},
    }
    try s.run();
    // After `run`, so it wins over the layout's own focus on the frame the screen reopens.
    if (refocus) |item| if (layout.find(@tagName(item)) != null) ctx.setFocus(s.idOf(@tagName(item)));

    for (menus_mod.items(screen)) |item| {
        if (s.clicked(@tagName(item))) result.picked = item;
    }
    switch (screen) {
        .options => {
            inline for (.{ "volume", "music", "effects", "sensitivity", "invert" }) |name| {
                if (s.changed(name)) result.options_changed = true;
            }
            if (s.changed("output")) result.output = dynamic.output;
            if (s.changed("language")) result.language = dynamic.language;
        },
        .controls => {
            if (s.clicked("key")) result.controls_clicked = .{ .row = @intCast(s.item("key") orelse 0), .column = .keyboard };
            if (s.clicked("pad")) result.controls_clicked = .{ .row = @intCast(s.item("pad") orelse 0), .column = .pad };
            if (s.clicked("reset")) result.controls_clicked = .{ .row = rebinding.reset_row, .column = .keyboard };
            if (s.clicked("back")) result.controls_clicked = .{ .row = rebinding.back_row, .column = .keyboard };
        },
        else => {},
    }
    result.report = s.report();
}

/// The words a screen shows that are values: formatted this frame, into `arena`, in the chosen
/// language.
const Dynamic = struct {
    goal: []const u8 = "",
    progress: []const u8 = "",
    lost: []const u8 = "",
    detail: []const u8 = "",
    volume_value: []const u8 = "",
    music_value: []const u8 = "",
    effects_value: []const u8 = "",
    sensitivity_value: []const u8 = "",
    invert_state: []const u8 = "",
    line: []const u8 = "",
    output: usize = 0,
    language: usize = 0,

    fn of(view: View, options: *const Options, arena: Allocator) Allocator.Error!Dynamic {
        const t = view.text;
        const strings = view.strings;
        return .{
            .goal = view.goal_line,
            .progress = view.beacons_line,
            .lost = if (view.phase == .caught) t.caught else t.fell,
            .detail = switch (view.phase) {
                .won => try text_mod.format(arena, strings, "ended.won_detail", &.{.int("total", @intCast(view.beacons))}),
                .caught => t.caught_detail,
                else => t.fell_detail,
            },
            .volume_value = try text_mod.format(arena, strings, "options.volume_value", &.{.float("value", options.volume)}),
            .music_value = try text_mod.format(arena, strings, "options.volume_value", &.{.float("value", options.music)}),
            .effects_value = try text_mod.format(arena, strings, "options.volume_value", &.{.float("value", options.effects)}),
            .sensitivity_value = try text_mod.format(arena, strings, "options.sensitivity_value", &.{.float("value", options.sensitivity)}),
            .invert_state = if (options.invert) t.on else t.off,
            .line = if (view.table) |table| table.line else "",
            .output = view.output,
            .language = view.language,
        };
    }

    fn word(self: *const Dynamic, view: View, name: []const u8) ?[]const u8 {
        inline for (.{ "goal", "progress", "lost", "detail", "volume_value", "music_value", "effects_value", "sensitivity_value", "invert_state", "line" }) |field| {
            if (std.mem.eql(u8, name, field)) return @field(self, field);
        }
        if (std.mem.eql(u8, name, "detail_line")) return if (view.table) |table| table.detail else "";
        return null;
    }
};

/// Binds every value `layout` names as a word, once each, formatted this frame. The layout's
/// other words are keys its builder resolved (M46). A name the court does not format is left
/// unbound, and the screen shows it as `@name` and counts it missing.
fn bindWords(s: *ui.Screen, layout: *const ui.Layout, view: View, dynamic: *const Dynamic, hidden: []const u8) Allocator.Error!void {
    var bound: [64][]const u8 = undefined;
    var count: usize = 0;
    for (layout.nodes) |node| for ([_]ui.LayoutText{ node.text, node.tooltip }) |t| {
        if (std.mem.eql(u8, node.name, hidden)) continue;
        const name = switch (t) {
            .binding => |b| b,
            else => continue,
        };
        const seen = for (bound[0..count]) |b| {
            if (std.mem.eql(u8, b, name)) break true;
        } else false;
        if (seen) continue;
        // Bound per item by the screen's own code.
        if (std.mem.eql(u8, name, "action_name") or std.mem.eql(u8, name, "key_cell") or std.mem.eql(u8, name, "pad_cell")) continue;
        const words = dynamic.word(view, name) orelse continue;
        try s.text(name, words);
        if (count < bound.len) {
            bound[count] = name;
            count += 1;
        }
    };
}

/// Quit, and restart from a pause, ask in a modal with Yes and No (`game-ui.md` §12). The
/// question opens on the frame it is first asked, with the focus on No; `back` closes it as No.
fn confirm(ctx: *ui.Context, view: View, result: *Result) Allocator.Error!void {
    const question = view.menus.confirm orelse {
        if (ctx.isPopupOpen(confirm_id)) ctx.closePopup(confirm_id);
        return;
    };
    const t = view.text;
    const no_id = confirm_id.child("no");
    const yes_id = confirm_id.child("yes");
    if (!ctx.isPopupOpen(confirm_id)) {
        if (view.menus.confirm_opened) {
            // Opened before and closed since: the kernel's `back`.
            result.answer = false;
            return;
        }
        ctx.openPopup(confirm_id);
        ctx.focusWhenOpened(no_id);
        result.opened = true;
    }
    const style = ctx.style;
    const words = switch (question) {
        .quit => t.confirm_quit,
        .restart => t.confirm_restart,
    };
    const width = @max(360, measure(ctx, words, 1).x + style.padding.x * 4);
    const size: Vec2 = .init(width, style.line_height * 3 + style.spacing * 2 + style.padding.y * 2);
    if (try ui.beginModal(ctx, confirm_id, size)) {
        defer ui.endModal(ctx) catch {};
        try ui.label(ctx, words);
        ui.spacer(ctx, style.spacing);
        const row = ctx.region().remaining();
        const half = (row.w - style.spacing) / 2;
        const buttons: Rect = .init(row.x, row.y, row.w, style.line_height);
        if (try ui.buttonIn(ctx, yes_id, t.yes, .init(buttons.x, buttons.y, half, buttons.h))) result.answer = true;
        if (try ui.buttonIn(ctx, no_id, t.no, .init(buttons.x + half + style.spacing, buttons.y, half, buttons.h))) result.answer = false;
    }
}
/// The scene behind a menu, dimmed by the theme's surface.
fn veil(ctx: *ui.Context, view: View) Allocator.Error!void {
    try ctx.list.addRect(ctx.gpa, .init(0, 0, view.size.x, view.size.y), ctx.style.surface);
    // A menu owns the pointer wherever it is, so a click beside a row is not the game's.
    ctx.blockPointer(.init(0, 0, view.size.x, view.size.y));
}

fn part(ctx: *ui.Context, bounds: Rect, which: ui.SkinPart, fallback: ui.Color) Allocator.Error!void {
    if (ctx.skin) |skin| if (skin.patch(which)) |patch| {
        try ctx.list.addNineSlice(ctx.gpa, bounds, patch.source, patch.insets, skin.patch_scale, .white);
        return;
    };
    try ctx.list.addRect(ctx.gpa, bounds, fallback);
}

fn negative(ctx: *const ui.Context) ui.Color {
    return if (ctx.skin) |skin| skin.negative else ctx.style.text;
}

fn measure(ctx: *const ui.Context, string: []const u8, scale: f32) Vec2 {
    return ctx.style.font.measure(string, ctx.style.text_scale * scale);
}

/// Text at a point, on whole units so the glyph grid stays on the pixel grid.
fn text(ctx: *ui.Context, string: []const u8, at: Vec2, color: ui.Color, scale: f32) Allocator.Error!void {
    try ctx.list.addText(ctx.gpa, .init(@round(at.x), @round(at.y)), string, color, ctx.style.text_scale * scale);
}

fn centred(ctx: *ui.Context, string: []const u8, centre_x: f32, y: f32, color: ui.Color, scale: f32) Allocator.Error!void {
    const size = measure(ctx, string, scale);
    try text(ctx, string, .init(centre_x - size.x / 2, y), color, scale);
}
