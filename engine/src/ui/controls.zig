//! The game screens' remaining widgets (`game-ui.md` §7): a dropdown, a radio group, a stepper,
//! a progress bar and an image button.
//!
//! Each is one function shared by the debug and game sets (ADR-0041 decision 4): drawn from the
//! skin's part when the theme has one and flat from `Style` when it does not, focusable and
//! moved by `Nav` (§5), and in a region form beside an `In` form that takes its rectangle, which
//! the screen runner calls (§10). The caller owns every value; the kernel remembers only whether
//! a dropdown's list is open, as a popup's open state.

const std = @import("std");
const core = @import("core");

const Allocator = std.mem.Allocator;
const Rect = core.math.Rect;
const Vec2 = core.math.Vec2;
const Axis = @import("layout.zig").Axis;
const Context = @import("context.zig").Context;
const Interaction = @import("context.zig").Interaction;
const Id = @import("id.zig").Id;
const Source = @import("draw.zig").Source;
const layout = @import("layout.zig");
const popup = @import("popup.zig");
const SkinPart = @import("skin.zig").Part;
const Color = @import("style.zig").Color;
const game = @import("game.zig");
const NavIntent = @import("context.zig").NavIntent;
const widget = @import("widget.zig");

// -- dropdown ------------------------------------------------------------------------

/// The chosen option of `options`, opening a list of them below it. Returns the index chosen
/// now: `selected` (clamped) until a row of the list is clicked or accepted.
///
/// A click or `accept` opens the list, and a second click closes it. In the list, the focus
/// starts on the chosen row; `up` and `down` move it, `accept` chooses, and `back` or a press
/// outside closes the list without choosing. Empty `options` draws the box and returns 0.
pub fn dropdown(ctx: *Context, id: Id, options: []const []const u8, selected: usize) Allocator.Error!usize {
    const style = ctx.style;
    var widest: f32 = 0;
    for (options) |o| widest = @max(widest, style.font.measure(o, style.text_scale).x);
    const marker = widget.markerSide(style);
    const bounds = ctx.take(.init(widest + style.padding.x * 3 + marker, style.line_height));
    return dropdownIn(ctx, id, options, selected, bounds);
}

pub fn dropdownIn(ctx: *Context, id: Id, options: []const []const u8, selected: usize, bounds_in: Rect) Allocator.Error!usize {
    const style = ctx.style;
    const bounds = layout.sanitize(bounds_in);
    const current = if (options.len == 0) 0 else @min(selected, options.len - 1);
    const list = listId(id);
    const open = ctx.isPopupOpen(list);

    const interaction = ctx.interact(id, bounds);
    const focus = try ctx.focusable(id, bounds, interaction);
    if ((interaction.clicked or focus.accept) and options.len != 0) {
        if (open) {
            ctx.closePopup(list);
        } else {
            ctx.openPopup(list);
            ctx.focusWhenOpened(rowId(id, current));
        }
    }

    const part: SkinPart = if (open) .dropdown_open else .dropdown;
    const skinned = try widget.drawPart(ctx, bounds, part, widget.fillFor(ctx, id, interaction));
    const marker = widget.markerSide(style);
    if (options.len != 0) {
        try widget.drawText(ctx, options[current], widget.inset(bounds, .init(style.padding.x, 0)), style.text, .left);
    }
    // Flat, a small square at the right says it opens; a theme's patch says it itself.
    if (!skinned) {
        try ctx.list.addRect(ctx.gpa, .init(
            @round(bounds.x + bounds.w - style.padding.x - marker),
            @round(bounds.y + (bounds.h - marker) / 2),
            marker,
            marker,
        ), style.text_dim);
    }

    var chosen = current;
    if (options.len != 0) {
        const n: f32 = @floatFromInt(options.len);
        const height = n * style.line_height + (n - 1) * style.spacing + style.padding.y * 2;
        if (try popup.beginPopup(ctx, list, bounds, .init(bounds.w, height), .below)) {
            for (options, 0..) |o, i| {
                if (try game.selectable(ctx, rowId(id, i), o, i == current)) {
                    chosen = i;
                    ctx.closePopup(list);
                }
            }
            try popup.endPopup(ctx);
        }
    }
    return chosen;
}

/// A dropdown's list, and its rows: ids of their own beside the dropdown's, never a caller's.
fn listId(id: Id) Id {
    return id.child("\x00list");
}

fn rowId(id: Id, i: usize) Id {
    return listId(id).childIndex(i);
}

// -- radio group ---------------------------------------------------------------------

/// One of `options`, laid along `axis`. Returns the index chosen now.
///
/// A click on an option chooses it. Focused, the group is one stop: `left` and `right` choose
/// the option before and after along a row, `up` and `down` along a column, stopping at the
/// ends.
pub fn radioGroup(ctx: *Context, id: Id, options: []const []const u8, selected: usize, axis: Axis) Allocator.Error!usize {
    const size = radioSize(ctx, options, axis);
    return radioGroupIn(ctx, id, options, selected, axis, ctx.take(size));
}

pub fn radioGroupIn(
    ctx: *Context,
    id: Id,
    options: []const []const u8,
    selected: usize,
    axis: Axis,
    bounds_in: Rect,
) Allocator.Error!usize {
    const style = ctx.style;
    const bounds = layout.sanitize(bounds_in);
    if (options.len == 0) return 0;
    const current = @min(selected, options.len - 1);
    var chosen = current;

    const group = try ctx.focusable(id, bounds, groupInteraction(ctx));
    const along: Nav2 = switch (axis) {
        .horizontal => .{ .before = .left, .after = .right },
        .vertical => .{ .before = .up, .after = .down },
    };
    if (group.focused) {
        if (ctx.takeNav(id, along.after) and current + 1 < options.len) chosen = current + 1;
        if (ctx.takeNav(id, along.before) and current > 0) chosen = current - 1;
    }

    const marker = widget.markerSide(style);
    var at: Vec2 = .init(bounds.x, bounds.y);
    for (options, 0..) |o, i| {
        const width = optionWidth(ctx, o);
        const slot: Rect = .init(at.x, at.y, if (axis == .vertical) bounds.w else width, style.line_height);
        const interaction = ctx.interact(id.childIndex(i), slot);
        if (interaction.pressed) ctx.setFocus(id);
        if (interaction.clicked) chosen = i;

        const on = i == current;
        const square = widget.squareIn(slot, style, marker);
        const skinned = try widget.drawPart(ctx, square, if (on) .radio_on else .radio_off, ctx.blendFill(id.childIndex(i), style.control, style.control_hot, style.control_active, interaction));
        if (on and !skinned) {
            const quarter = @floor(marker / 4);
            try ctx.list.addRect(ctx.gpa, .init(square.x + quarter, square.y + quarter, marker - quarter * 2, marker - quarter * 2), style.accent);
        }
        try widget.drawText(ctx, o, .init(square.x + marker + style.padding.x, slot.y, @max(0, slot.x + slot.w - square.x - marker - style.padding.x), slot.h), style.text, .left);

        switch (axis) {
            .horizontal => at.x += width + style.spacing,
            .vertical => at.y += style.line_height + style.spacing,
        }
    }
    return chosen;
}

/// The intents that move a group back and on along its axis.
const Nav2 = struct { before: NavIntent, after: NavIntent };

fn optionWidth(ctx: *const Context, text: []const u8) f32 {
    const style = ctx.style;
    return style.padding.x * 3 + widget.markerSide(style) + style.font.measure(text, style.text_scale).x;
}

/// The size `radioGroup` asks its region for.
pub fn radioSize(ctx: *const Context, options: []const []const u8, axis: Axis) Vec2 {
    const style = ctx.style;
    var w: f32 = 0;
    for (options) |o| {
        const ow = optionWidth(ctx, o);
        w = if (axis == .horizontal) w + ow else @max(w, ow);
    }
    const n: f32 = @floatFromInt(options.len);
    const gaps = @max(0, n - 1) * style.spacing;
    return switch (axis) {
        .horizontal => .init(w + gaps, style.line_height),
        .vertical => .init(w, n * style.line_height + gaps),
    };
}

/// What a group of parts that is one focus stop registers: nothing the pointer did to the whole,
/// only whether it may be focused at all.
fn groupInteraction(ctx: *const Context) Interaction {
    return .{ .disabled = ctx.isDisabled() };
}

// -- stepper -------------------------------------------------------------------------

/// `‹ value ›`: the chosen option between two arrows, cycling through `options`. Returns the
/// index chosen now. A click on an arrow, or `left` and `right` while focused, moves one option,
/// wrapping at the ends.
pub fn stepper(ctx: *Context, id: Id, options: []const []const u8, selected: usize) Allocator.Error!usize {
    const style = ctx.style;
    var widest: f32 = 0;
    for (options) |o| widest = @max(widest, style.font.measure(o, style.text_scale).x);
    return stepperIn(ctx, id, options, selected, ctx.take(.init(widest + style.padding.x * 4 + style.line_height * 2, style.line_height)));
}

pub fn stepperIn(ctx: *Context, id: Id, options: []const []const u8, selected: usize, bounds_in: Rect) Allocator.Error!usize {
    const style = ctx.style;
    const bounds = layout.sanitize(bounds_in);
    if (options.len == 0) return 0;
    const current = @min(selected, options.len - 1);
    const n = options.len;

    const whole = try ctx.focusable(id, bounds, groupInteraction(ctx));
    var by: i2 = 0;
    if (whole.focused) {
        if (ctx.takeNav(id, .right)) by = 1;
        if (ctx.takeNav(id, .left)) by = -1;
    }

    const arrow = @min(style.line_height, bounds.w / 3);
    const left: Rect = .init(bounds.x, bounds.y, arrow, bounds.h);
    const right: Rect = .init(bounds.x + bounds.w - arrow, bounds.y, arrow, bounds.h);
    const centre: Rect = .init(bounds.x + arrow, bounds.y, @max(0, bounds.w - arrow * 2), bounds.h);

    _ = try widget.drawPart(ctx, centre, .field, style.control);
    try widget.drawText(ctx, options[current], centre, style.text, .center);
    for ([_]struct { Rect, SkinPart, i2, []const u8 }{ .{ left, .stepper_left, -1, "\x00left" }, .{ right, .stepper_right, 1, "\x00right" } }) |a| {
        const arrow_id = id.child(a[3]);
        const interaction = ctx.interact(arrow_id, a[0]);
        if (interaction.pressed) ctx.setFocus(id);
        if (interaction.clicked) by = a[2];
        if (!try widget.drawPart(ctx, a[0], a[1], widget.fillFor(ctx, arrow_id, interaction))) {
            // Flat, a mark at the arrow's outer edge says which way it goes.
            const side = @floor(widget.markerSide(style) / 2);
            const x = if (a[2] < 0) a[0].x + style.padding.x else a[0].x + a[0].w - style.padding.x - side;
            try ctx.list.addRect(ctx.gpa, .init(@round(x), @round(a[0].y + (a[0].h - side) / 2), side, side), style.text);
        }
    }

    return switch (by) {
        1 => (current + 1) % n,
        -1 => (current + n - 1) % n,
        else => current,
    };
}

// -- progress ------------------------------------------------------------------------

/// A bar filled from the left by `fraction` of its width, 0 to 1; anything else is clamped and
/// a value that is not a number is empty. Never focusable and never hot: it shows, it is not
/// acted on.
pub fn progress(ctx: *Context, fraction: f32) Allocator.Error!void {
    const style = ctx.style;
    return progressIn(ctx, fraction, ctx.take(.init(ctx.region().remaining().w, style.line_height)));
}

pub fn progressIn(ctx: *Context, fraction: f32, bounds_in: Rect) Allocator.Error!void {
    const style = ctx.style;
    const bounds = layout.sanitize(bounds_in);
    const t = if (std.math.isFinite(fraction)) std.math.clamp(fraction, 0, 1) else 0;
    _ = try widget.drawPart(ctx, bounds, .progress_track, style.control);
    const w = @round(bounds.w * t);
    if (w > 0) _ = try widget.drawPart(ctx, .init(bounds.x, bounds.y, w, bounds.h), .progress_fill, style.accent);
}

// -- image button --------------------------------------------------------------------

/// A button showing `source`, and `text` after it when not empty. True when clicked or accepted.
/// The image is drawn at its size times the skin's `patch_scale` (one without a skin), shrunk
/// to fit inside the padding and never stretched.
pub fn imageButton(ctx: *Context, id: Id, source: Source, text: []const u8) Allocator.Error!bool {
    const style = ctx.style;
    const image = imageSize(ctx, source);
    const label = if (text.len == 0) 0 else style.font.measure(text, style.text_scale).x + style.padding.x;
    const h = @max(style.line_height, image.y + style.padding.y * 2);
    return imageButtonIn(ctx, id, source, text, ctx.take(.init(image.x + label + style.padding.x * 2, h)));
}

pub fn imageButtonIn(ctx: *Context, id: Id, source: Source, text: []const u8, bounds_in: Rect) Allocator.Error!bool {
    const style = ctx.style;
    const bounds = layout.sanitize(bounds_in);
    const interaction = ctx.interact(id, bounds);
    const focus = try ctx.focusable(id, bounds, interaction);
    _ = try widget.drawPart(ctx, bounds, buttonPart(interaction), widget.fillFor(ctx, id, interaction));

    const room = widget.inset(bounds, style.padding);
    const natural = imageSize(ctx, source);
    const fit = if (natural.x > 0 and natural.y > 0) @min(1, @min(room.w / natural.x, room.h / natural.y)) else 0;
    const size: Vec2 = .init(@floor(natural.x * fit), @floor(natural.y * fit));
    const x = if (text.len == 0) room.x + (room.w - size.x) / 2 else room.x;
    try ctx.list.addImage(ctx.gpa, .init(@round(x), @round(room.y + (room.h - size.y) / 2), size.x, size.y), source, .white);
    if (text.len != 0) {
        const after = x + size.x + style.padding.x;
        try widget.drawText(ctx, text, .init(after, bounds.y, @max(0, bounds.x + bounds.w - after), bounds.h), style.text, .left);
    }
    return interaction.clicked or focus.accept;
}

fn imageSize(ctx: *const Context, source: Source) Vec2 {
    const scale = if (ctx.skin) |skin| skin.patch_scale else 1;
    return .init(@as(f32, @floatFromInt(source.w)) * scale, @as(f32, @floatFromInt(source.h)) * scale);
}

fn buttonPart(state: Interaction) SkinPart {
    if (state.disabled) return .button_disabled;
    if (state.active) return .button_active;
    if (state.hot) return .button_hot;
    return .button;
}
