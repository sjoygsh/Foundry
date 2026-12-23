//! What mods changed of the player's controls and outputs, kept so it can be put back
//! (`docs/design/public-api-v10.md` §11).
//!
//! **Each is one thing everybody shares, so the last to ask has it.** What is remembered is who asked
//! last and what the host had, and it is put back only while it is still as that mod left it: a host
//! that has changed it since has decided for itself.
//!
//! A player's bindings are not here. They are the player's file, and outlast the mod.

const std = @import("std");
const core = @import("core");
const input = @import("input");
const platform = @import("platform");

const types = @import("types.zig");

const ContentId = types.ContentId;
const Mod = types.Mod;
const OutputId = platform.OutputId;

/// A context switched away from what the host had, which was the opposite of `on`.
const Context = struct {
    id: ContentId = .none,
    owner: Mod = .none,
    on: bool = false,
};

const Rumble = struct {
    owner: Mod = .none,
    pad: platform.GamepadHandle = .none,
    /// In the engine's elapsed time.
    until: core.time.Duration = .zero,
};

const Output = struct {
    owner: Mod,
    /// Null follows the system's default.
    before: ?OutputId,
    now: ?OutputId,
};

pub const Controls = struct {
    contexts: [input.map.max_contexts]Context = @splat(.{}),
    pads: [platform.gamepad.max_gamepads]?Rumble = @splat(null),
    output: ?Output = null,

    /// The outputs as `lister` last counted them, whose names it borrows.
    outputs: [platform.audio.max_outputs]platform.audio.OutputInfo = undefined,
    output_count: u32 = 0,
    lister: ?Mod = null,

    pub fn setContext(self: *Controls, actions: *input.Actions, who: Mod, id: ContentId, on: bool) error{TooManyEnabled}!void {
        const found = for (&self.contexts) |*entry| {
            if (entry.id.eql(id)) break entry;
        } else null;
        if (actions.isEnabled(id) == on) {
            if (found) |entry| if (entry.on == on) {
                entry.owner = who;
            };
            return;
        }
        const mine = if (found) |entry| entry.on != on else false;
        // The map holds no more contexts than there are entries, so only a reload that renamed them
        // can leave none.
        const entry = found orelse self.free(actions) orelse return error.TooManyEnabled;
        if (on) try actions.enable(id) else actions.disable(id);
        entry.* = if (mine) .{} else .{ .id = id, .owner = who, .on = on };
    }

    fn free(self: *Controls, actions: *const input.Actions) ?*Context {
        for (&self.contexts) |*entry| if (entry.id.isNone() or actions.isEnabled(entry.id) != entry.on) return entry;
        return null;
    }

    pub fn rumbled(self: *Controls, who: Mod, pad: platform.GamepadHandle, until: core.time.Duration) void {
        self.pads[pad.index] = .{ .owner = who, .pad = pad, .until = until };
    }

    pub fn list(self: *Controls, mixer: anytype, who: Mod) []const platform.audio.OutputInfo {
        self.output_count = @intCast(mixer.outputs(&self.outputs));
        self.lister = who;
        return self.outputs[0..self.output_count];
    }

    /// The output `who` was last told of at `index`.
    pub fn listed(self: *const Controls, who: Mod, index: u32) ?*const platform.audio.OutputInfo {
        if (index >= self.output_count or !(self.lister orelse return null).eql(who)) return null;
        return &self.outputs[index];
    }

    pub fn choose(self: *Controls, mixer: anytype, who: Mod, wanted: ?OutputId) platform.AudioError!void {
        const was = mixer.output();
        try mixer.selectOutput(wanted);
        const before = if (self.output) |held| (if (same(held.now, was)) held.before else was) else was;
        self.output = .{ .owner = who, .before = before, .now = wanted };
    }

    fn same(a: ?OutputId, b: ?OutputId) bool {
        return std.meta.eql(a, b);
    }

    /// Puts back what `who` changed, or for null what anybody did.
    pub fn release(self: *Controls, h: anytype, who: ?Mod) void {
        if (h.engine) |engine| {
            // What was switched on goes off first, so there is room for what goes back on.
            for ([_]bool{ true, false }) |on| for (&self.contexts) |*entry| {
                if (entry.id.isNone() or entry.on != on or !theirs(who, entry.owner)) continue;
                // On or off, one the host has changed since is already as it was. Refused only when the
                // host has filled the place, and then it is the host's.
                if (on) engine.actions.disable(entry.id) else engine.actions.enable(entry.id) catch {};
                entry.* = .{};
            };
            for (&self.pads) |*slot| {
                const held = slot.* orelse continue;
                if (!theirs(who, held.owner)) continue;
                // A pad that has gone has stopped.
                if (engine.elapsed().ns < held.until.ns) engine.setGamepadRumble(held.pad, 0, 0, 0) catch {};
                slot.* = null;
            }
        }
        if (self.output) |held| if (theirs(who, held.owner)) {
            if (h.mixer) |mixer| if (same(mixer.output(), held.now)) {
                // The host's own may be unplugged by now, or the device closed.
                mixer.selectOutput(held.before) catch mixer.selectOutput(null) catch {};
            };
            self.output = null;
        };
        // Names are often a person's, so none is kept for somebody who has gone.
        if (self.lister) |lister| if (theirs(who, lister)) {
            self.output_count = 0;
            self.lister = null;
        };
    }

    fn theirs(who: ?Mod, owner: Mod) bool {
        return if (who) |one| owner.eql(one) else true;
    }
};
