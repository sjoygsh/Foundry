//! v10's panels (`docs/design/public-api-v10.md` §10, ADR-0096 to ADR-0098): a layout from content
//! run each frame, and the kernel's later widgets, layers, focus and motion for a panel built in code.
//!
//! **A node is named, never numbered,** because the layout is content that another mod may override.
//! What a layout leaves out is therefore not an error: it is counted, and `ui_screen_report` says.
//!
//! **Navigation is the host's.** It turns a pad into intents for the one UI a frame has, and these
//! widgets join that focus order. Nothing here feeds one in.

const std = @import("std");
const asset = @import("asset");
const data = @import("data");
const core = @import("core");
const ui = @import("ui");

const calls_policy = @import("calls_policy.zig");
const calls_ui = @import("calls_ui.zig");
const types = @import("types.zig");
const ui_types = @import("ui_types.zig");
const w = @import("words_types.zig");
const words = @import("words.zig");

const Bool = types.Bool;
const ContentId = types.ContentId;
const Id = ui_types.Id;
const Mod = types.Mod;
const Result = types.Result;
const Str = types.Str;
const log = core.log.scoped(.abi);

/// Items of one repeat, and bindings of one screen in one frame. The kernel looks a binding up by
/// name for each node it draws, so neither can be left to the caller.
pub const max_items: u32 = 1024;
pub const max_bindings: u32 = 4096;
pub const max_rows: u32 = 256;

pub fn Of(comptime H: type) type {
    const Ui = calls_ui.Of(H);
    return struct {
        // -- screens -------------------------------------------------------------------

        pub fn uiScreenOpen(self: Mod, layout: ContentId, out: ?*w.Screen) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const engine = h.engine orelse return .unavailable;
            if (h.ui_context == null) return .unavailable;
            if (H.inSystem()) return .refused;
            const status = calls_policy.asker(h, self);
            if (status != .ok) return status;
            if (layout.isNone()) return .invalid_argument;
            const record = engine.store.lookup(layout) orelse return .not_found;
            if (!record.schema.id.eql(asset.ui_layout.ui_layout.id)) return .not_found;
            if (!h.hasRoom(self, .screens, 1)) return .limit;
            const index = h.screens.open(engine.gpa, self, layout) orelse return .limit;
            dst.* = .wrap(h.screens.handle(index));
            return .ok;
        }

        pub fn uiScreenClose(screen: w.Screen) callconv(.c) Result {
            const own = switch (owned(screen)) {
                .slot => |own| own,
                .refused => |r| return r,
            };
            own.host.screens.close(own.slot);
            return .ok;
        }

        const Own = struct { host: *H, context: *ui.Context, slot: *words.Slot };

        /// The asker's own screen, in any phase. Never in a system: a layout is laid out by the
        /// player's language, and its answers outlive the frame they were given in.
        fn owned(screen: w.Screen) union(enum) { slot: Own, refused: Result } {
            const h = H.current() orelse return .{ .refused = .unavailable };
            const ctx = h.ui_context orelse return .{ .refused = .unavailable };
            if (H.inSystem()) return .{ .refused = .refused };
            const slot = h.screens.find(screen.bits) orelse return .{ .refused = .invalid_handle };
            if (!slot.owner.eql(h.caller() orelse .none)) return .{ .refused = .refused };
            return .{ .slot = .{ .host = h, .context = ctx, .slot = slot } };
        }

        pub fn uiScreenBegin(screen: w.Screen) callconv(.c) Result {
            const own = switch (owned(screen)) {
                .slot => |own| own,
                .refused => |r| return r,
            };
            const engine = own.host.engine orelse return .unavailable;
            // Once a frame: a second run would be the same widgets twice.
            if (!own.context.in_frame or own.slot.sees(own.context)) return .refused;

            var diags: data.Diagnostics = .init(engine.gpa, .default);
            defer diags.deinit(engine.gpa);
            const layout = own.slot.held.get(
                engine.gpa,
                &engine.store,
                engine.strings(),
                engine.contentGeneration(),
                engine.stringGeneration(),
                &diags,
            ) catch return .out_of_memory;
            for (diags.items.items) |diagnostic| log.warn("{s}", .{diagnostic.message});

            const slot = own.slot;
            slot.phase = .idle;
            slot.layout = (layout orelse return .not_found).*;
            slot.layout.seed = slot.layout.seed.childIndex(@intCast(screen.bits));
            _ = slot.arena.reset(.retain_capacity);
            slot.screen = ui.Screen.begin(own.context, &slot.layout, slot.arena.allocator()) catch return .out_of_memory;
            slot.context = own.context;
            slot.serial = own.context.serial;
            slot.bindings = 0;
            slot.phase = .begun;
            return .ok;
        }

        /// A screen begun this frame and not run, about to be given one more thing.
        fn begun(screen: w.Screen) union(enum) { slot: *words.Slot, refused: Result } {
            const own = switch (owned(screen)) {
                .slot => |own| own,
                .refused => |r| return .{ .refused = r },
            };
            if (!own.context.in_frame or !own.slot.begunIn(own.context)) return .{ .refused = .refused };
            return .{ .slot = own.slot };
        }

        fn bind(screen: w.Screen, name: Str) union(enum) { to: struct { *words.Slot, []const u8 }, refused: Result } {
            const slot = switch (begun(screen)) {
                .slot => |slot| slot,
                .refused => |r| return .{ .refused = r },
            };
            const bytes = nameOf(name) orelse return .{ .refused = .invalid_argument };
            if (slot.bindings == max_bindings) return .{ .refused = .limit };
            slot.bindings += 1;
            return .{ .to = .{ slot, bytes } };
        }

        fn nameOf(name: Str) ?[]const u8 {
            const bytes = Ui.text(name) orelse return null;
            return if (bytes.len == 0) null else bytes;
        }

        fn itemOf(item: u32) ?usize {
            return if (item == w.every_item) null else item;
        }

        fn stored(slot: *words.Slot, value: anytype) std.mem.Allocator.Error!*@TypeOf(value) {
            const cell = try slot.arena.allocator().create(@TypeOf(value));
            cell.* = value;
            return cell;
        }

        fn give(slot: *words.Slot, node: []const u8, item: u32, value: ui.ScreenValue) Result {
            slot.screen.valueAt(node, itemOf(item), value) catch return .out_of_memory;
            return .ok;
        }

        pub fn uiScreenText(screen: w.Screen, name: Str, item: u32, value: Str) callconv(.c) Result {
            const slot, const binding = switch (bind(screen, name)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            const bytes = Ui.text(value) orelse return .invalid_argument;
            const arena = slot.arena.allocator();
            const key = arena.dupe(u8, binding) catch return .out_of_memory;
            const shown = arena.dupe(u8, bytes) catch return .out_of_memory;
            (if (itemOf(item)) |i| slot.screen.textAt(key, i, shown) else slot.screen.text(key, shown)) catch return .out_of_memory;
            return .ok;
        }

        pub fn uiScreenValue(screen: w.Screen, node: Str, item: u32, value: f32) callconv(.c) Result {
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            if (!std.math.isFinite(value)) return .invalid_argument;
            // One call for both kinds that show a number: a bar's is never written back.
            const at = slot.layout.find(name);
            if (at != null and slot.layout.nodes[at.?].kind == .progress) return give(slot, name, item, .{ .progress = value });
            return give(slot, name, item, .{ .slider = stored(slot, value) catch return .out_of_memory });
        }

        pub fn uiScreenChecked(screen: w.Screen, node: Str, item: u32, checked: Bool) callconv(.c) Result {
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            return give(slot, name, item, .{ .checkbox = stored(slot, types.boolIn(checked)) catch return .out_of_memory });
        }

        pub fn uiScreenChoice(screen: w.Screen, node: Str, item: u32, options: ?[*]const Str, count: u32, selected: u32) callconv(.c) Result {
            const given = options orelse return .invalid_argument;
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            if (count == 0 or selected >= count) return .invalid_argument;
            if (count > calls_ui.max_tabs) return .limit;
            const arena = slot.arena.allocator();
            const names = arena.alloc([]const u8, count) catch return .out_of_memory;
            for (names, given[0..count]) |*to, from| {
                to.* = arena.dupe(u8, Ui.text(from) orelse return .invalid_argument) catch return .out_of_memory;
            }
            return give(slot, name, item, .{ .choices = .{
                .options = names,
                .selected = stored(slot, @as(usize, selected)) catch return .out_of_memory,
            } });
        }

        pub fn uiScreenField(screen: w.Screen, node: Str, item: u32, value: Str, capacity: u32) callconv(.c) Result {
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            const bytes = Ui.text(value) orelse return .invalid_argument;
            if (capacity > calls_ui.max_text_bytes) return .limit;
            if (bytes.len > capacity) return .invalid_argument;
            const buffer = slot.arena.allocator().alloc(u8, capacity) catch return .out_of_memory;
            @memcpy(buffer[0..bytes.len], bytes);
            return give(slot, name, item, .{ .field = .{
                .buffer = buffer,
                .len = stored(slot, bytes.len) catch return .out_of_memory,
            } });
        }

        pub fn uiScreenVisible(screen: w.Screen, node: Str, shown: Bool) callconv(.c) Result {
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            slot.screen.visible(name, types.boolIn(shown));
            return .ok;
        }

        pub fn uiScreenEnabled(screen: w.Screen, node: Str, on: Bool) callconv(.c) Result {
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            slot.screen.enable(name, types.boolIn(on));
            return .ok;
        }

        pub fn uiScreenCount(screen: w.Screen, node: Str, items: u32) callconv(.c) Result {
            const slot, const name = switch (bind(screen, node)) {
                .to => |to| to,
                .refused => |r| return r,
            };
            if (items > max_items) return .limit;
            slot.screen.count(name, items);
            return .ok;
        }

        pub fn uiScreenFocus(screen: w.Screen, node: Str) callconv(.c) Result {
            const slot = switch (begun(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            const name = nameOf(node) orelse return .invalid_argument;
            return if (slot.screen.focus(name)) .ok else .not_found;
        }

        pub fn uiScreenRun(screen: w.Screen) callconv(.c) Result {
            const slot = switch (begun(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            slot.phase = .idle;
            slot.screen.run() catch return .out_of_memory;
            slot.phase = .ran;
            return .ok;
        }

        /// A screen that has run in this frame, or in the last while none is open.
        fn ran(screen: w.Screen) union(enum) { slot: *words.Slot, refused: Result } {
            const own = switch (owned(screen)) {
                .slot => |own| own,
                .refused => |r| return .{ .refused = r },
            };
            if (!own.slot.answers(own.context)) return .{ .refused = .refused };
            return .{ .slot = own.slot };
        }

        pub fn uiScreenClicked(screen: w.Screen, node: Str, out: ?*Bool) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const slot = switch (ran(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            dst.* = types.boolOut(slot.screen.clicked(nameOf(node) orelse return .invalid_argument));
            return .ok;
        }

        pub fn uiScreenChanged(screen: w.Screen, node: Str, out: ?*w.Change) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const slot = switch (ran(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            if (dst.size != @sizeOf(w.Change)) return .invalid_argument;
            const name = nameOf(node) orelse return .invalid_argument;
            var answer: w.Change = .{};
            if (slot.screen.changed(name)) {
                answer.changed = 1;
                switch (slot.screen.valueFor(name, slot.screen.item(name)).?) {
                    .slider => |v| answer.value = v.*,
                    .checkbox => |v| answer.checked = types.boolOut(v.*),
                    .choices => |v| answer.choice = @intCast(v.selected.*),
                    .field, .progress => {}, // a field's words are asked for with `ui_screen_field_text`
                }
            }
            dst.* = answer;
            return .ok;
        }

        pub fn uiScreenItem(screen: w.Screen, node: Str, out: ?*u32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const slot = switch (ran(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            const item = slot.screen.item(nameOf(node) orelse return .invalid_argument) orelse return .not_found;
            dst.* = @intCast(item);
            return .ok;
        }

        pub fn uiScreenFieldText(screen: w.Screen, node: Str, item: u32, buffer: ?[*]u8, capacity: u64, length: ?*u64) callconv(.c) Result {
            const needed = length orelse return .invalid_argument;
            if (capacity != 0 and buffer == null) return .invalid_argument;
            const slot = switch (ran(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            const name = nameOf(node) orelse return .invalid_argument;
            const value = slot.screen.valueFor(name, itemOf(item)) orelse return .not_found;
            const bytes = switch (value) {
                .field => |f| f.buffer[0..f.len.*],
                else => return .not_found,
            };
            needed.* = bytes.len;
            if (bytes.len > capacity) return .limit;
            if (bytes.len != 0) @memcpy(buffer.?[0..bytes.len], bytes);
            return .ok;
        }

        pub fn uiScreenReport(screen: w.Screen, out: ?*w.ScreenReport) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const slot = switch (ran(screen)) {
                .slot => |slot| slot,
                .refused => |r| return r,
            };
            if (dst.size != @sizeOf(w.ScreenReport)) return .invalid_argument;
            const report = slot.screen.report();
            dst.* = .{
                .missing = report.missing,
                .unused = report.unused,
                .overflowing = report.overflowing,
                .widest = .from(report.widest orelse ""),
                .widest_by = report.widest_by,
            };
            return .ok;
        }

        // -- a panel built in code -----------------------------------------------------

        pub fn uiTextEx(value: Str, options: ?*const w.UiText) callconv(.c) Result {
            const o = options orelse return .invalid_argument;
            const active = Ui.frame() orelse return Ui.frameFailure();
            const bytes = Ui.text(value) orelse return .invalid_argument;
            if (o.size != @sizeOf(w.UiText) or !std.mem.allEqual(u8, &o.reserved, 0) or
                !Ui.finite(o.width) or o.width < 0 or !Ui.finite(o.scale) or o.scale <= 0 or
                !Ui.validColor(o.color)) return .invalid_argument;
            const alignment: ui.TextAlignment = switch (o.alignment) {
                w.align_left => .left,
                w.align_center => .center,
                w.align_right => .right,
                else => return .invalid_argument,
            };

            const ctx = active.context;
            const style = ctx.style;
            const distance = ctx.list.distance;
            defer {
                ctx.style = style;
                ctx.list.distance = distance;
            }
            ctx.style.text_scale *= o.scale;
            if (types.boolIn(o.has_color)) ctx.style.text = Ui.toColor(o.color);
            ctx.list.distance = distance or types.boolIn(o.distance);
            if (o.width == 0) {
                ui.paragraph(ctx, bytes, alignment) catch |err| return Ui.resultOf(err);
                return .ok;
            }
            const pad = style.padding;
            const size = style.font.measureIn(bytes, ctx.style.text_scale, .{ .width = o.width, .alignment = alignment });
            const taken = ctx.take(.init(o.width + pad.x * 2, @max(style.line_height, size.y + pad.y * 2)));
            ui.paragraphIn(ctx, bytes, .init(taken.x + pad.x, taken.y + pad.y, o.width, size.y), alignment) catch |err| return Ui.resultOf(err);
            return .ok;
        }

        pub fn uiTextArea(id: Id, buffer: ?[*]u8, capacity: u64, length: ?*u64, rows: u32, changed: ?*Bool) callconv(.c) Result {
            if (length == null or changed == null) return .invalid_argument;
            if (Ui.frame() == null) return Ui.frameFailure();
            if (rows == 0) return .invalid_argument;
            if (rows > max_rows) return .limit;
            return Ui.edit(id, buffer, capacity, length, changed, rows);
        }

        const Pick = enum { dropdown, radio_vertical, radio_horizontal, stepper };

        fn pick(kind: Pick, id: Id, options: ?[*]const Str, count: u32, selected: ?*u32, changed: ?*Bool) Result {
            const chosen = selected orelse return .invalid_argument;
            const did = changed orelse return .invalid_argument;
            const given = options orelse return .invalid_argument;
            const active = Ui.frame() orelse return Ui.frameFailure();
            const effective = Ui.resultId(active.context, active.host, id) orelse return .invalid_argument;
            if (count == 0 or chosen.* >= count) return .invalid_argument;
            if (count > calls_ui.max_tabs) return .limit;
            var names: [calls_ui.max_tabs][]const u8 = undefined;
            for (names[0..count], given[0..count]) |*to, from| to.* = Ui.text(from) orelse return .invalid_argument;
            const list = names[0..count];
            const now = (switch (kind) {
                .dropdown => ui.dropdown(active.context, effective, list, chosen.*),
                .radio_vertical => ui.radioGroup(active.context, effective, list, chosen.*, .vertical),
                .radio_horizontal => ui.radioGroup(active.context, effective, list, chosen.*, .horizontal),
                .stepper => ui.stepper(active.context, effective, list, chosen.*),
            }) catch |err| return Ui.resultOf(err);
            did.* = types.boolOut(now != chosen.*);
            chosen.* = @intCast(now);
            return .ok;
        }

        pub fn uiDropdown(id: Id, options: ?[*]const Str, count: u32, selected: ?*u32, changed: ?*Bool) callconv(.c) Result {
            return pick(.dropdown, id, options, count, selected, changed);
        }

        pub fn uiRadioGroup(id: Id, options: ?[*]const Str, count: u32, axis: i32, selected: ?*u32, changed: ?*Bool) callconv(.c) Result {
            return pick(switch (axis) {
                w.axis_vertical => .radio_vertical,
                w.axis_horizontal => .radio_horizontal,
                else => return .invalid_argument,
            }, id, options, count, selected, changed);
        }

        pub fn uiStepper(id: Id, options: ?[*]const Str, count: u32, selected: ?*u32, changed: ?*Bool) callconv(.c) Result {
            return pick(.stepper, id, options, count, selected, changed);
        }

        pub fn uiProgress(fraction: f32) callconv(.c) Result {
            const active = Ui.frame() orelse return Ui.frameFailure();
            if (!Ui.finite(fraction)) return .invalid_argument;
            ui.progress(active.context, fraction) catch |err| return Ui.resultOf(err);
            return .ok;
        }

        pub fn uiIconButton(id: Id, icon: Str, value: Str, out: ?*Bool) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const active = Ui.frame() orelse return Ui.frameFailure();
            const effective = Ui.resultId(active.context, active.host, id) orelse return .invalid_argument;
            const name = nameOf(icon) orelse return .invalid_argument;
            const bytes = Ui.text(value) orelse return .invalid_argument;
            // The skin this frame is drawn in, whoever set it: a game's own is not a theme of the table's.
            const skin = active.context.skin orelse return .not_found;
            const source = skin.icon(name) orelse return .not_found;
            const clicked = ui.imageButton(active.context, effective, source, bytes) catch |err| return Ui.resultOf(err);
            dst.* = types.boolOut(clicked);
            return .ok;
        }

        // -- layers --------------------------------------------------------------------

        /// A popup is opened in one place and described in another, so its identity leaves out the
        /// region it is named in, which a widget's has. Pushed ids still count, and the first of a
        /// mod's is its package's.
        fn popupId(h: *const H, id: Id) ?ui.Id {
            if (id.isNone()) return null;
            var seed = ui.Id.root.child("foundry:abi.popup");
            for (h.ui_state.ids[0..h.ui_state.depth]) |pushed| seed = seed.childIndex(@intCast(pushed.bits));
            return seed.childIndex(@intCast(id.bits));
        }

        pub fn uiPopupOpen(id: Id) callconv(.c) Result {
            const active = Ui.frame() orelse return Ui.frameFailure();
            active.context.openPopup(popupId(active.host, id) orelse return .invalid_argument);
            return .ok;
        }

        pub fn uiPopupClose(id: Id) callconv(.c) Result {
            const active = Ui.frame() orelse return Ui.frameFailure();
            active.context.closePopup(popupId(active.host, id) orelse return .invalid_argument);
            return .ok;
        }

        pub fn uiPopupBegin(id: Id, anchor: ?*const ui_types.Rect, size: ui_types.Vec2, placement: i32, open: ?*Bool) callconv(.c) Result {
            const from = anchor orelse return .invalid_argument;
            const placed: ui.PopupPlacement = switch (placement) {
                w.popup_below => .below,
                w.popup_right => .right,
                else => return .invalid_argument,
            };
            return layer(id, size, open, .{ .popup = .{ from.*, placed } });
        }

        pub fn uiModalBegin(id: Id, size: ui_types.Vec2, open: ?*Bool) callconv(.c) Result {
            return layer(id, size, open, .modal);
        }

        fn layer(id: Id, size: ui_types.Vec2, open: ?*Bool, kind: union(enum) {
            popup: struct { ui_types.Rect, ui.PopupPlacement },
            modal,
        }) Result {
            const dst = open orelse return .invalid_argument;
            const active = Ui.frame() orelse return Ui.frameFailure();
            const effective = popupId(active.host, id) orelse return .invalid_argument;
            if (!Ui.finite(size.x) or !Ui.finite(size.y) or size.x < 0 or size.y < 0) return .invalid_argument;
            const state = &active.host.ui_state;
            if (state.container_depth == ui_types.State.max_container_depth) return .limit;
            const ctx = active.context;
            const shown = (switch (kind) {
                .popup => |p| blk: {
                    if (!Ui.validRect(p[0])) return .invalid_argument;
                    break :blk ui.beginPopup(ctx, effective, Ui.toRect(p[0]), Ui.toVec(size), p[1]);
                },
                .modal => ui.beginModal(ctx, effective, Ui.toVec(size)),
            }) catch |err| return Ui.resultOf(err);
            if (shown) _ = state.pushContainer(.popup, ctx.regions.depth(), ctx.list.clipDepth());
            dst.* = types.boolOut(shown);
            return .ok;
        }

        pub fn uiPopupEnd() callconv(.c) Result {
            const active = Ui.frame() orelse return Ui.frameFailure();
            const ctx = active.context;
            if (!active.host.ui_state.topMatches(.popup, ctx.regions.depth(), ctx.list.clipDepth())) return .refused;
            ui.endPopup(ctx) catch |err| return Ui.resultOf(err);
            _ = active.host.ui_state.popContainer(.popup);
            return .ok;
        }

        pub fn uiTooltip(value: Str) callconv(.c) Result {
            const active = Ui.frame() orelse return Ui.frameFailure();
            const bytes = Ui.text(value) orelse return .invalid_argument;
            ui.tooltip(active.context, bytes) catch |err| return Ui.resultOf(err);
            return .ok;
        }

        // -- focus and motion ----------------------------------------------------------

        pub fn uiFocusSet(id: Id) callconv(.c) Result {
            const active = Ui.frame() orelse return Ui.frameFailure();
            active.context.setFocus(Ui.resultId(active.context, active.host, id) orelse return .invalid_argument);
            return .ok;
        }

        pub fn uiFocusGet(id: Id, out: ?*Bool) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const active = Ui.frame() orelse return Ui.frameFailure();
            const effective = Ui.resultId(active.context, active.host, id) orelse return .invalid_argument;
            dst.* = types.boolOut(active.context.isFocused(effective));
            return .ok;
        }

        pub fn uiAnimate(id: Id, start: f32, target: f32, seconds: f32, ease: i32, out: ?*f32) callconv(.c) Result {
            const dst = out orelse return .invalid_argument;
            const active = Ui.frame() orelse return Ui.frameFailure();
            const effective = Ui.resultId(active.context, active.host, id) orelse return .invalid_argument;
            if (!Ui.finite(start) or !Ui.finite(target) or !Ui.finite(seconds) or seconds < 0) return .invalid_argument;
            dst.* = active.context.animateFrom(effective, start, target, seconds, switch (ease) {
                w.ease_linear => .linear,
                w.ease_out_cubic => .out_cubic,
                w.ease_in_out_cubic => .in_out_cubic,
                else => return .invalid_argument,
            });
            return .ok;
        }
    };
}
