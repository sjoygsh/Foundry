//! Options → Controls (`input.md` §11, §8): every rebindable action with its keyboard and pad
//! binding. Accept captures a new one, Back cancels, a conflict asks and swaps, and "Reset"
//! returns every default.
//!
//! As `menus.zig` is, plain state: nothing here draws or writes a file. Hearing a press, refusing a
//! clash and the swap are `app.Rebinding`'s (`second3d.md` §12); the rows, the focus, the keys and the
//! words are the court's. A finished choice leaves as a `Change`, for `app.rebinding.save`.
const std = @import("std");
const app = @import("app");
const core = @import("core");
const input = @import("input");
const platform = @import("platform");
const walk_mod = @import("walk.zig");
const menus_mod = @import("menus.zig");
const controls = @import("controls.zig");
const locale = @import("locale");
const text_mod = @import("text.zig");
const ControlsText = text_mod.ControlsText;
const SourceNames = @import("text.zig").SourceNames;
const Labels = app.InputSources.Labels;

const ContentId = core.ContentId;
const Column = controls.Column;
const ids = walk_mod.actions;
const Change = app.rebinding.Change;

/// A row: an action and the field of `text.ControlsText` that names it.
pub const Row = struct { id: ContentId, name: []const u8 };

/// Every rebindable action the court declares, in the order the screen lists them. Look and
/// Pause are not rebindable and not listed.
pub const rows = [_]Row{
    .{ .id = ids.move, .name = "action_move" },
    .{ .id = ids.look_stick, .name = "action_look_stick" },
    .{ .id = ids.jump, .name = "action_jump" },
    .{ .id = ids.use, .name = "action_use" },
    .{ .id = ids.menu_up, .name = "action_menu_up" },
    .{ .id = ids.menu_down, .name = "action_menu_down" },
    .{ .id = ids.menu_left, .name = "action_menu_left" },
    .{ .id = ids.menu_right, .name = "action_menu_right" },
    .{ .id = ids.menu_accept, .name = "action_menu_accept" },
    .{ .id = ids.menu_back, .name = "action_menu_back" },
    .{ .id = ids.panels, .name = "action_panels" },
};

/// The rows after the actions.
pub const reset_row: u8 = rows.len;
pub const back_row: u8 = rows.len + 1;
pub const row_count: u8 = rows.len + 2;

pub fn nameOf(t: *const ControlsText, id: ContentId) []const u8 {
    inline for (rows) |r| if (r.id.eql(id)) return @field(t, r.name);
    return t.another_action;
}

/// What a frame did on the screen.
pub const Result = struct {
    /// The focus moved, a capture began or ended: worth a click.
    moved: bool = false,
    closed: bool = false,
    change: ?Change = null,
};

/// What cancels a capture and so never becomes a binding: Pause's and Back's sources.
const cancels = [_]ContentId{ ids.pause, ids.menu_back };

pub const Controls = struct {
    focus: u8 = 0,
    column: Column = .keyboard,
    /// The capture and its question: idle while the player browses.
    hearing: app.Rebinding = .{},

    /// Opened from Options: the first row, browsing.
    pub fn open(self: *Controls) void {
        self.* = .{};
    }

    /// One frame. `keys` are the menus' (an accept starts a capture, a back cancels one);
    /// `snapshot` is what a capture listens to; `map` is the effective map. `clicked` is a cell
    /// the pointer pressed and `hovered` a row it is over.
    pub fn update(
        self: *Controls,
        keys: menus_mod.Keys,
        snapshot: *const platform.InputSnapshot,
        map: *const input.Map,
        hovered: ?u8,
        clicked: ?Cell,
    ) Result {
        switch (self.hearing.state) {
            .listening => {
                if (keys.back) {
                    self.hearing.cancel();
                    return .{ .moved = true };
                }
                return switch (self.hearing.feed(snapshot, map)) {
                    .nothing => .{},
                    .another, .clash, .gone => .{ .moved = true },
                    .change => |change| .{ .moved = true, .change = change },
                };
            },
            .clash => {
                if (keys.back) {
                    self.hearing.cancel();
                    return .{ .moved = true };
                }
                if (keys.accept) return .{ .moved = true, .change = self.hearing.swap(map) };
                return .{};
            },
            .idle => {},
        }
        var result: Result = .{};
        if (hovered) |row| self.focus = @min(row, row_count - 1);
        if (keys.up) {
            self.focus = if (self.focus == 0) row_count - 1 else self.focus - 1;
            result.moved = true;
        }
        if (keys.down) {
            self.focus = if (self.focus + 1 == row_count) 0 else self.focus + 1;
            result.moved = true;
        }
        if (keys.left or keys.right) {
            const next: Column = if (keys.right) .pad else .keyboard;
            if (next != self.column) result.moved = true;
            self.column = next;
        }
        if (clicked) |cell| {
            self.focus = @min(cell.row, row_count - 1);
            self.column = cell.column;
            return self.activate(map);
        }
        if (keys.accept) return self.activate(map);
        if (keys.back) return .{ .moved = true, .closed = true };
        return result;
    }

    fn activate(self: *Controls, map: *const input.Map) Result {
        if (self.focus == back_row) return .{ .moved = true, .closed = true };
        if (self.focus == reset_row) return .{ .moved = true, .change = app.rebinding.restore_defaults };
        return .{ .moved = self.hearing.begin(map, rows[self.focus].id, self.column, &cancels) };
    }
};

/// A cell of the table: an action's row and one of its two columns.
pub const Cell = struct { row: u8, column: Column };

/// What the Controls screen shows this frame, its labels in buffers of its own so the screen can
/// borrow them while it is described. Filled by `fill` from the effective map.
pub const Table = struct {
    names: [rows.len][]const u8 = @splat(""),
    cells: [rows.len][2][]const u8 = @splat(.{ "", "" }),
    buffers: [rows.len][2][controls.label_capacity]u8 = undefined,
    focus: u8 = 0,
    column: Column = .keyboard,
    mode: app.Rebinding.State = .idle,
    /// While capturing, what to press; in a conflict, the question. Borrowed from text or from
    /// `line_buffer`.
    line: []const u8 = "",
    detail: []const u8 = "",
    line_buffer: [256]u8 = undefined,

    pub fn fill(
        self: *Table,
        state: *const Controls,
        map: *const input.Map,
        t: *const ControlsText,
        labels: ?Labels,
        names: SourceNames,
        pad: ?platform.GamepadState,
        strings: ?*locale.Strings,
    ) void {
        self.focus = state.focus;
        self.column = state.column;
        self.mode = state.hearing.state;
        inline for (rows, 0..) |r, i| self.names[i] = @field(t, r.name);
        for (rows, 0..) |r, i| {
            const action = map.action(r.id);
            for ([_]Column{ .keyboard, .pad }, 0..) |c, n| {
                const shown = if (action) |a| controls.columnLabel(&self.buffers[i][n], a, c, labels, names, pad) else "";
                self.cells[i][n] = if (shown.len == 0) t.unbound else shown;
            }
        }
        self.line = "";
        self.detail = "";
        switch (state.hearing.state) {
            .idle => {},
            .listening => {
                self.line = if (state.column == .pad) t.press_pad else t.press_key;
                if (state.hearing.asking()) |n| self.line = formatInto(&self.line_buffer, strings, "controls.asking", &.{
                    .string("prompt", self.line),
                    .string("direction", switch (n) {
                        .up => t.sequence_up,
                        .down => t.sequence_down,
                        .left => t.sequence_left,
                        .right => t.sequence_right,
                    }),
                });
                self.detail = t.press_cancel;
            },
            .clash => {
                var one: [controls.label_capacity]u8 = undefined;
                const source = if (state.hearing.heardSource()) |s| controls.sourceLabel(&one, s, labels, names, pad) else "";
                const other = if (state.hearing.clashing().len != 0) nameOf(t, state.hearing.clashing()[0]) else t.another_action;
                self.line = formatInto(&self.line_buffer, strings, "controls.conflict", &.{ .string("source", source), .string("action", other) });
                self.detail = t.conflict_hint;
            },
        }
    }
};

/// The message for `key` with `args` in `buffer`, cut short at the buffer's end on a whole
/// character. With no strings, its key spelled as a missing one.
fn formatInto(buffer: []u8, strings: ?*locale.Strings, key: []const u8, args: []const locale.Arg) []const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    if (strings) |s| {
        s.format(&w, text_mod.domain, key, args) catch {};
    } else {
        w.print("\u{27e6}{s}/{s}\u{27e7}", .{ text_mod.domain.name, key }) catch {};
    }
    var n = w.buffered().len;
    // A full buffer may end inside a character: back off to its start.
    if (n == buffer.len) while (n > 0 and (buffer[n - 1] & 0xC0) == 0x80) {
        n -= 1;
    };
    if (n == buffer.len and n > 0 and buffer[n - 1] >= 0xC0) n -= 1;
    return buffer[0..n];
}
