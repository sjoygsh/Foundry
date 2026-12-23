//! Mods' turn in the host's frame (`docs/design/public-api-v10.md` §4.3, ADR-0107).
//!
//! The host has begun its 2D frame and its UI, and `run` calls each registered mod in load order.
//! **A mod gets boundary state of its own and nothing of anyone else's:** a fresh id stack seeded
//! with its package's ID, a fresh container stack and a fresh scope count. So it cannot close
//! what the host or another mod opened, and what it leaves open can be closed for it exactly.
//!
//! What it may not call is each call's own to refuse, through `Host.inFrame`.

const std = @import("std");
const core = @import("core");

const calls_panels = @import("calls_panels.zig");
const calls_ui = @import("calls_ui.zig");
const frame_types = @import("frame_types.zig");
const types = @import("types.zig");
const ui_types = @import("ui_types.zig");

const log = core.log.scoped(.abi);

/// Frames in a row a callback may leave something open before it is not called again.
pub const max_unbalanced: u32 = 3;

pub const scope_prefix = "mod.frame:";

threadlocal var in_frame: bool = false;

pub fn inFrame() bool {
    return in_frame;
}

/// One mod's registration, in its `ModSlot`.
pub const Callback = struct {
    ctx: ?*anyopaque = null,
    run: ?frame_types.FrameFn = null,
    unbalanced: u32 = 0,
    /// Too many frames left open. For the mod's life: registering again does not clear it.
    disabled: bool = false,
};

pub fn Of(comptime H: type) type {
    return struct {
        const Panels = calls_panels.Of(H);
        const Ui = calls_ui.Of(H);

        pub fn run(h: *H, frame: frame_types.Frame) void {
            // Identities are issued in load order and their generations only rise, so this is
            // that order whatever slots they landed in.
            var after: u32 = 0;
            while (next(h, after)) |slot| {
                after = slot.generation;
                one(h, slot, frame);
            }
        }

        fn next(h: *H, after: u32) ?*H.ModSlot {
            var found: ?*H.ModSlot = null;
            for (&h.mods) |*slot| {
                if (!slot.active or slot.frame.run == null or slot.frame.disabled) continue;
                if (slot.generation <= after) continue;
                if (found == null or slot.generation < found.?.generation) found = slot;
            }
            return found;
        }

        fn one(h: *H, slot: *H.ModSlot, frame: frame_types.Frame) void {
            const scope = if (h.engine) |engine| engine.beginScope(slot.scope_buffer[0 .. scope_prefix.len + slot.name_len]) else null;
            defer if (scope) |s| s.end();

            const outer_ui = h.ui_state;
            const outer_depth = h.scope_depth;
            const view = if (h.renderer) |r| r.currentView() else null;
            h.ui_state = .{};
            h.ui_state.ids[0] = .{ .bits = slot.id.hash };
            h.ui_state.depth = 1;
            h.ui_state.id_floor = 1;
            h.scope_depth = 0;
            // A tooltip is the widget's before it, and there is none of this mod's yet.
            if (h.ui_context) |ctx| ctx.last_widget = .none;

            const given = frame;
            {
                const caller = h.enterCaller(h.modHandle(slot));
                defer caller.restore();
                in_frame = true;
                defer in_frame = false;
                slot.frame.run.?(slot.frame.ctx, &given);
            }

            const left_open = unwind(h, h.modHandle(slot));
            h.ui_state = outer_ui;
            h.scope_depth = outer_depth;
            // A view a mod selected is not the next one's. Selecting is not leaving open: there
            // is nothing in the table that would put it back.
            if (h.renderer) |r| if (view) |v| r.setView(v) catch {}; // not recording: nothing was drawn

            if (!left_open) {
                slot.frame.unbalanced = 0;
                return;
            }
            slot.frame.unbalanced += 1;
            if (slot.frame.unbalanced < max_unbalanced) return;
            slot.frame.disabled = true;
            log.warn("{s} left its UI or a profiler scope open {d} frames in a row; its frame callback is off", .{
                slot.name_buffer[0..slot.name_len], max_unbalanced,
            });
        }

        /// Closes what the callback left open, innermost first. Whether there was anything.
        fn unwind(h: *H, who: types.Mod) bool {
            const state = &h.ui_state;
            // A screen begun and never run described nothing, so there is nothing to close.
            const unrun = if (h.ui_context) |ctx| h.screens.abandon(who, ctx) else false;
            const open = unrun or state.container_depth != 0 or state.depth != state.id_floor or
                state.disabled_depth != 0 or h.scope_depth != 0;
            while (h.scope_depth != 0) : (h.scope_depth -= 1) h.engine.?.endScope();
            if (h.ui_context) |ctx| {
                while (state.disabled_depth != 0) : (state.disabled_depth -= 1) ctx.endDisabled();
                while (state.container_depth != 0) {
                    const closed = switch (state.containers[state.container_depth - 1].kind) {
                        .panel => Ui.uiEndPanel(),
                        .row => Ui.uiEndRow(),
                        .scroll => Ui.uiEndScroll(),
                        .popup => Panels.uiPopupEnd(),
                    };
                    if (closed == .ok) continue;
                    // Only out of memory, and then the host's frame has already lost commands.
                    log.warn("a mod's UI could not be closed ({s})", .{closed.name()});
                    break;
                }
            }
            return open;
        }
    };
}
