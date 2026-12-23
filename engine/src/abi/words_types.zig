//! v10's text, strings and panels, as they cross (`docs/design/public-api-v10.md` §10).
//!
//! `foundry.h` states these layouts beside this file, and `agreement` holds the two together.

const types = @import("types.zig");
const ui_types = @import("ui_types.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Str = types.Str;

pub const Screen = types.Opaque("UI screen");

pub const align_left: i32 = 0;
pub const align_center: i32 = 1;
pub const align_right: i32 = 2;

/// For a value every item of a repeat shares, and for a node in none.
pub const every_item: u32 = 0xFFFF_FFFF;

pub const TextStyle = extern struct {
    size: u32 = @sizeOf(TextStyle),
    pixel_size: u32 = 0,
    font: ContentId = .none,
    wrap_width: f32 = 0,
    alignment: i32 = align_left,
    distance: Bool = 0,
    reserved: [7]u8 = @splat(0),
};

pub const arg_int: u32 = 0;
pub const arg_float: u32 = 1;
pub const arg_string: u32 = 2;

/// An element of an array, so it carries no size.
pub const StringArg = extern struct {
    name: Str = .empty,
    kind: u32 = arg_int,
    reserved: u32 = 0,
    integer: i64 = 0,
    number: f64 = 0,
    text: Str = .empty,
};

pub const Locale = extern struct {
    size: u32 = @sizeOf(Locale),
    chosen: Bool = 0,
    reserved: [3]u8 = @splat(0),
    tag: Str = .empty,
    name: Str = .empty,
};

/// What a node's value became. Which field says so is the node's kind's.
pub const Change = extern struct {
    size: u32 = @sizeOf(Change),
    changed: Bool = 0,
    checked: Bool = 0,
    reserved: [2]u8 = @splat(0),
    value: f32 = 0,
    choice: u32 = 0,
};

pub const ScreenReport = extern struct {
    size: u32 = @sizeOf(ScreenReport),
    missing: u32 = 0,
    unused: u32 = 0,
    overflowing: u32 = 0,
    widest: Str = .empty,
    widest_by: f32 = 0,
    reserved: u32 = 0,
};

pub const UiText = extern struct {
    size: u32 = @sizeOf(UiText),
    alignment: i32 = align_left,
    width: f32 = 0,
    scale: f32 = 1,
    color: ui_types.Color = .{},
    has_color: Bool = 0,
    distance: Bool = 0,
    reserved: [2]u8 = @splat(0),
};

pub const axis_vertical: i32 = 0;
pub const axis_horizontal: i32 = 1;

pub const popup_below: i32 = 0;
pub const popup_right: i32 = 1;

pub const ease_linear: i32 = 0;
pub const ease_out_cubic: i32 = 1;
pub const ease_in_out_cubic: i32 = 2;
