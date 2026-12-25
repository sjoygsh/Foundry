//! Rebinding one action, as a controls screen needs it (`docs/design/second3d.md` §12, ADR-0088):
//! hear the next press, refuse one another action has and say which, swap, clear, and put the
//! defaults back.
//!
//! **The logic and none of the screen.** It has no words, no rows and no focus, and draws nothing.
//! A sample names its actions, shows `state` as it likes, and hands a finished `Change` to `save`.
//! It is fed snapshots and a map, so it is tested with no window and no file.
//!
//! The steps under it are `input`'s: `Capture` hears a source, `Map.conflicts` finds who else reads
//! it. What was left for each sample to write is here: which presses cancel and so are never bound,
//! a vector's four presses in a row, keeping the other device's bindings, and what a swap gives back.
//!
//! **A clash is refused until the caller says otherwise**: `state` is `.clash` and no change exists
//! until `swap`. Whether to offer the swap is the game's. `clashes` is the rule, and the public
//! table's `input_binding_set` asks the same one.

const std = @import("std");
const core = @import("core");
const input = @import("input");
const platform = @import("platform");

const engine_mod = @import("engine.zig");

const Allocator = std.mem.Allocator;
const ContentId = core.ContentId;
const Binding = input.Binding;
const max_bindings = input.schemas.max_bindings;

/// The most actions a clash names, and so the most a swap changes besides its own.
pub const max_clashes = 4;

/// Which device a binding is on: the two halves of an action's bindings that a player changes apart.
pub const Device = enum {
    /// Keys, and the mouse's buttons and wheel.
    keyboard,
    pad,

    pub fn of(source: input.Source) Device {
        return switch (source) {
            .pad_button, .pad_axis, .pad_stick => .pad,
            else => .keyboard,
        };
    }
};

/// The four presses a vector takes when it is bound to buttons, in the order they are asked for.
pub const Direction = enum(u2) { up, down, left, right };

const sequence = [_]struct { axis: input.Component, scale: f32 }{
    .{ .axis = .y, .scale = 1 },
    .{ .axis = .y, .scale = -1 },
    .{ .axis = .x, .scale = -1 },
    .{ .axis = .x, .scale = 1 },
};

/// The other actions that would read a source of `wanted` while `action` does, each once: by
/// `wanted`'s order, then as `Map.conflicts` orders them. As many as fit in `out`, never more than
/// `max_clashes`.
pub fn clashes(map: *const input.Map, action: ContentId, wanted: []const Binding, out: []ContentId) []ContentId {
    const room = out[0..@min(out.len, max_clashes)];
    var n: usize = 0;
    for (wanted) |b| {
        // Twice the room, so those already named cannot hide a new one.
        var found: [2 * max_clashes]ContentId = undefined;
        for (map.conflicts(b.source, action, &found)) |other| {
            if (n == room.len) return room;
            const known = for (room[0..n]) |k| {
                if (k.eql(other)) break true;
            } else false;
            if (known) continue;
            room[n] = other;
            n += 1;
        }
    }
    return room[0..n];
}

/// One action's new bindings, whole, as an override is.
pub const Entry = struct {
    action: ContentId,
    buffer: [max_bindings]Binding = undefined,
    len: u8 = 0,

    pub fn bindings(self: *const Entry) []const Binding {
        return self.buffer[0..self.len];
    }

    fn add(self: *Entry, b: Binding) void {
        self.buffer[self.len] = b;
        self.len += 1;
    }
};

/// What the player settled on: new bindings for an action and for any it swapped with, or every
/// default back.
pub const Change = struct {
    /// Every default: the player's whole set is dropped, and `entries` is empty.
    defaults: bool = false,
    entries: [1 + max_clashes]Entry = undefined,
    len: u8 = 0,

    pub fn slice(self: *const Change) []const Entry {
        return self.entries[0..self.len];
    }

    /// The player's whole set after this: `current`, with each entry's action replaced. The caller
    /// owns the answer.
    pub fn over(self: *const Change, gpa: Allocator, current: *const input.Overrides) input.rebind.SetError!input.Overrides {
        var out: input.Overrides = .empty;
        errdefer out.deinit(gpa);
        if (self.defaults) return out;
        for (current.slice()) |o| try out.set(gpa, o.action, o.bindings());
        for (self.slice()) |*e| try out.set(gpa, e.action, e.bindings());
        return out;
    }
};

/// Every default back, for `save`.
pub const restore_defaults: Change = .{ .defaults = true };

/// `action` with nothing left on `device`; its other device's bindings stay. Null when it has
/// nothing there, is unknown, or may not be rebound.
pub fn clear(map: *const input.Map, action: ContentId, device: Device) ?Change {
    const known = map.action(action) orelse return null;
    if (!known.rebindable) return null;
    var entry: Entry = .{ .action = action };
    for (known.bindings()) |b| if (Device.of(b.source) != device) entry.add(b);
    if (entry.len == known.bindings().len) return null;
    var change: Change = .{ .len = 1 };
    change.entries[0] = entry;
    return change;
}

/// Makes `change` the player's: `engine`'s bindings with it laid over, through
/// `Engine.saveBindings`, which writes `bindings.fset` and applies it from the next frame.
pub fn save(gpa: Allocator, engine: anytype, change: *const Change) !engine_mod.BindingsSaved {
    var next = try change.over(gpa, engine.bindings());
    defer next.deinit(gpa);
    return engine.saveBindings(&next);
}

/// One action being rebound. A plain value: `begin`, then `feed` each later frame's snapshot until
/// it answers a change or a clash, or `cancel`.
pub const Rebinding = struct {
    state: State = .idle,
    /// The action being bound and the device listened to.
    action: ContentId = .none,
    device: Device = .keyboard,
    capture: input.Capture = .{},
    /// What cancels, and so is never bound.
    ignored: [input.rebind.max_ignored]input.Source = undefined,
    ignored_len: u8 = 0,
    /// Whether the presses are a vector's four, and what is taken so far.
    sequenced: bool = false,
    taken: [sequence.len]Binding = undefined,
    taken_len: u8 = 0,
    /// The action's bindings as they would be, and who else reads what was taken.
    proposed: Entry = .{ .action = .none },
    with: [max_clashes]ContentId = undefined,
    with_len: u8 = 0,

    pub const State = enum { idle, listening, clash };

    /// What a frame's snapshot did.
    pub const Heard = union(enum) {
        /// Nothing yet.
        nothing,
        /// One of a vector's four; `asking` is the next.
        another,
        /// Another action reads it: `with` says which. `swap`, or `cancel`.
        clash,
        change: Change,
        /// The action left the map while it was listened for.
        gone,
    };

    /// Listens for `action`'s new binding on `device`. `cancels` are the actions whose press cancels
    /// (a Back, a Pause): their sources are never bound, the first eight in the order given, so the
    /// one that matters most goes first. False, and nothing changes, for an action that is unknown,
    /// may not be rebound, or reads only motion, which is never heard.
    ///
    /// **Fed from the next frame on**, it does not hear the press that opened it: a key still down has
    /// no new press, and an axis must leave rest again.
    pub fn begin(self: *Rebinding, map: *const input.Map, action: ContentId, device: Device, cancels: []const ContentId) bool {
        const known = map.action(action) orelse return false;
        if (!known.rebindable or known.kind == .delta) return false;
        self.* = .{ .state = .listening, .action = action, .device = device, .sequenced = known.kind == .vector };
        for (cancels) |id| {
            const c = map.action(id) orelse continue;
            for (c.bindings()) |b| {
                if (self.ignored_len == self.ignored.len) break;
                self.ignored[self.ignored_len] = b.source;
                self.ignored_len += 1;
            }
        }
        self.listen();
        return true;
    }

    /// Back to idle with nothing changed, from listening or from a clash.
    pub fn cancel(self: *Rebinding) void {
        self.capture.cancel();
        self.state = .idle;
    }

    /// `Capture` disarms once it answers, so each of a sequence starts it again.
    fn listen(self: *Rebinding) void {
        self.capture.start(.{
            .keyboard_mouse = self.device == .keyboard,
            .pads = if (self.device == .pad) 0b1111 else 0,
            .ignore = self.ignored[0..self.ignored_len],
        }) catch unreachable; // `ignored` holds no more than a capture takes.
    }

    /// One frame. The caller's own cancel is asked first: its press is ignored here, not heard as one.
    pub fn feed(self: *Rebinding, snapshot: *const platform.InputSnapshot, map: *const input.Map) Heard {
        if (self.state != .listening) return .nothing;
        const got = self.capture.feed(snapshot) orelse return .nothing;
        const action = map.action(self.action) orelse {
            self.cancel();
            return .gone;
        };
        if (self.sequenced) {
            // On a pad, a stick pushed is the whole stick, not the first of four.
            if (self.taken_len == 0) if (stickOf(got.source)) |stick| {
                self.taken[0] = .{ .source = .{ .pad_stick = stick }, .deadzone = stickDeadzone(action) };
                self.taken_len = 1;
                return self.finish(map, action);
            };
            const s = sequence[self.taken_len];
            self.taken[self.taken_len] = .{ .source = got.source, .axis = s.axis, .scale = s.scale * got.scale };
            self.taken_len += 1;
            if (self.taken_len < sequence.len) {
                self.listen();
                return .another;
            }
        } else {
            self.taken[0] = .{ .source = got.source, .scale = got.scale };
            self.taken_len = 1;
        }
        return self.finish(map, action);
    }

    /// The action's other device as it was, then what was taken; a clash is refused first.
    fn finish(self: *Rebinding, map: *const input.Map, action: *const input.Action) Heard {
        const taken = self.taken[0..self.taken_len];
        self.proposed = .{ .action = action.id };
        for (action.bindings()) |b| {
            // What the player just pressed always has room.
            if (self.proposed.len + taken.len == max_bindings) break;
            if (Device.of(b.source) != self.device) self.proposed.add(b);
        }
        for (taken) |b| self.proposed.add(b);
        self.with_len = @intCast(clashes(map, action.id, taken, &self.with).len);
        if (self.with_len != 0) {
            self.state = .clash;
            return .clash;
        }
        self.state = .idle;
        var change: Change = .{ .len = 1 };
        change.entries[0] = self.proposed;
        return .{ .change = change };
    }

    /// Settles a clash: the new bindings, and each clashing action given this one's old source in
    /// the place of the one it lost: the same position in a sequence, else the device's first. One
    /// with no old source to take, or that may not be rebound, keeps its own and the two share it.
    /// Null when there is no clash.
    pub fn swap(self: *Rebinding, map: *const input.Map) ?Change {
        if (self.state != .clash) return null;
        self.state = .idle;
        var change: Change = .{ .len = 1 };
        change.entries[0] = self.proposed;
        const mine = map.action(self.action) orelse return change;
        var old: [max_bindings]input.Source = undefined;
        var old_len: usize = 0;
        for (mine.bindings()) |b| if (Device.of(b.source) == self.device) {
            old[old_len] = b.source;
            old_len += 1;
        };
        for (self.with[0..self.with_len]) |id| {
            const other = map.action(id) orelse continue;
            if (!other.rebindable) continue;
            var entry: Entry = .{ .action = id };
            for (other.bindings()) |b| {
                var kept = b;
                for (self.taken[0..self.taken_len], 0..) |t, n| {
                    if (!input.source.overlaps(b.source, t.source)) continue;
                    if (old_len == 0) break;
                    kept.source = old[if (n < old_len) n else 0];
                    break;
                }
                // A source the other action cannot read (a stick on a button) is dropped.
                if (other.kind.accepts(kept.source.class())) entry.add(kept);
            }
            change.entries[change.len] = entry;
            change.len += 1;
        }
        return change;
    }

    /// Which of a vector's four presses is listened for now, or null for a single one.
    pub fn asking(self: *const Rebinding) ?Direction {
        if (self.state != .listening or !self.sequenced) return null;
        return @enumFromInt(self.taken_len);
    }

    /// The actions that read what was taken, while `state` is `.clash`.
    pub fn clashing(self: *const Rebinding) []const ContentId {
        return if (self.state == .clash) self.with[0..self.with_len] else &.{};
    }

    /// The first source taken, for the question a clash asks.
    pub fn heardSource(self: *const Rebinding) ?input.Source {
        return if (self.taken_len == 0) null else self.taken[0].source;
    }
};

fn stickOf(source: input.Source) ?input.source.Stick {
    return switch (source) {
        .pad_axis => |a| switch (a) {
            .left_x, .left_y => .left,
            .right_x, .right_y => .right,
            else => null,
        },
        .pad_stick => |s| s,
        else => null,
    };
}

/// A stick taken keeps the deadzone the action's stick had.
fn stickDeadzone(action: *const input.Action) f32 {
    for (action.bindings()) |b| if (b.source == .pad_stick) return b.deadzone;
    return (Binding{ .source = .{ .pad_stick = .left } }).deadzone;
}

// -- tests -------------------------------------------------------------------------

const testing = std.testing;

const jump = ContentId.fromString("t:action.jump");
const use = ContentId.fromString("t:action.use");
const duck = ContentId.fromString("t:action.duck");
const move = ContentId.fromString("t:action.move");
const turn = ContentId.fromString("t:action.turn");
const look = ContentId.fromString("t:action.look");
const back = ContentId.fromString("t:action.back");
const stranger = ContentId.fromString("t:action.stranger");

/// A map built by hand, in content-ID order: one context, which everything is in.
const Fixture = struct {
    actions: [7]input.Action,
    contexts: [1]input.Context = .{.{ .id = ContentId.fromString("t:context.play"), .priority = 0, .blocks = false }},

    fn init() Fixture {
        var self: Fixture = .{ .actions = .{
            make(jump, .button, true, &.{ "key.space", "pad.south" }),
            make(use, .button, true, &.{ "key.e", "pad.west" }),
            make(duck, .button, true, &.{"key.c"}),
            make(move, .vector, true, &.{ "key.w", "key.s", "key.a", "key.d", "pad.left_stick" }),
            make(turn, .vector, true, &.{"pad.right_stick"}),
            make(look, .delta, true, &.{"mouse.motion"}),
            make(back, .button, false, &.{ "key.escape", "pad.east" }),
        } };
        std.mem.sort(input.Action, &self.actions, {}, struct {
            fn less(_: void, a: input.Action, b: input.Action) bool {
                return a.id.hash < b.id.hash;
            }
        }.less);
        self.of(move).binding_buffer[4].deadzone = 0.2;
        return self;
    }

    fn make(id: ContentId, kind: input.Kind, rebindable: bool, names: []const []const u8) input.Action {
        var a: input.Action = .{ .id = id, .kind = kind, .rebindable = rebindable, .context_count = 1, .binding_count = @intCast(names.len) };
        a.context_buffer[0] = 0;
        for (names, a.binding_buffer[0..names.len]) |name, *b| b.* = .{ .source = src(name) };
        return a;
    }

    fn of(self: *Fixture, id: ContentId) *input.Action {
        for (&self.actions) |*a| if (a.id.eql(id)) return a;
        unreachable;
    }

    fn map(self: *Fixture) input.Map {
        return .{ .actions = &self.actions, .contexts = &self.contexts };
    }
};

fn src(name: []const u8) input.Source {
    return input.Source.parse(name).?;
}

fn pressing(keys: []const platform.Key) platform.InputSnapshot {
    var s: platform.InputSnapshot = .{};
    for (keys) |k| {
        platform.key.setKey(&s.keys_pressed, k, true);
        platform.key.setKey(&s.keys_held, k, true);
    }
    return s;
}

fn padWith(button: ?platform.GamepadButton) platform.InputSnapshot {
    var s: platform.InputSnapshot = .{};
    s.gamepads[0].connected = true;
    s.gamepads[0].handle = .{ .index = 0, .generation = 1 };
    if (button) |b| {
        s.gamepads[0].buttons_held.set(@intFromEnum(b));
        s.gamepads[0].buttons_pressed.set(@intFromEnum(b));
    }
    return s;
}

test "rebinding: the next press is the binding, and not the one that opened it" {
    var fx = Fixture.init();
    const map = fx.map();
    var r: Rebinding = .{};
    try testing.expect(r.begin(&map, jump, .keyboard, &.{back}));
    // Enter opened it, and is still down. That is no new press.
    var s: platform.InputSnapshot = .{};
    platform.key.setKey(&s.keys_held, .enter, true);
    try testing.expect(r.feed(&s, &map) == .nothing);
    // A pad is not listened to for a key.
    s = padWith(.north);
    try testing.expect(r.feed(&s, &map) == .nothing);
    s = pressing(&.{.f});
    const change = r.feed(&s, &map).change;
    try testing.expectEqual(Rebinding.State.idle, r.state);
    try testing.expectEqual(@as(usize, 1), change.slice().len);
    // Jump's pad half stays.
    const got = change.slice()[0].bindings();
    try testing.expect(change.slice()[0].action.eql(jump));
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expect(got[0].source.eql(src("pad.south")) and got[1].source.eql(src("key.f")));
    // Settled: nothing more is heard.
    try testing.expect(r.feed(&s, &map) == .nothing);
}

test "rebinding: a stick held from the menu waits for rest, and a trigger is a binding" {
    var fx = Fixture.init();
    const map = fx.map();
    var r: Rebinding = .{};
    try testing.expect(r.begin(&map, jump, .pad, &.{back}));
    const trigger = @intFromEnum(platform.GamepadAxis.right_trigger);
    const stick = @intFromEnum(platform.GamepadAxis.left_y);
    var s = padWith(null);
    s.gamepads[0].axes[stick] = -1;
    try testing.expect(r.feed(&s, &map) == .nothing);
    try testing.expect(r.feed(&s, &map) == .nothing);
    s.gamepads[0].axes[trigger] = 0.8;
    const got = r.feed(&s, &map).change.slice()[0].bindings();
    try testing.expect(got[0].source.eql(src("key.space")) and got[1].source.eql(src("pad.right_trigger")));
    // A key is the other device's, and is not heard while a pad is listened for.
    try testing.expect(r.begin(&map, jump, .pad, &.{back}));
    const f = pressing(&.{.f});
    try testing.expect(r.feed(&f, &map) == .nothing);
    try testing.expectEqual(Rebinding.State.listening, r.state);
}

test "rebinding: what cancels is never bound, and a cancel changes nothing" {
    var fx = Fixture.init();
    const map = fx.map();
    var r: Rebinding = .{};
    try testing.expect(r.begin(&map, jump, .keyboard, &.{back}));
    const escape = pressing(&.{.escape});
    try testing.expect(r.feed(&escape, &map) == .nothing);
    r.cancel();
    try testing.expectEqual(Rebinding.State.idle, r.state);
    const f = pressing(&.{.f});
    try testing.expect(r.feed(&f, &map) == .nothing);
    // Nor is it one of a vector's four, the second as the first.
    try testing.expect(r.begin(&map, move, .keyboard, &.{back}));
    const i = pressing(&.{.i});
    try testing.expect(r.feed(&i, &map) == .another);
    try testing.expect(r.feed(&escape, &map) == .nothing);
    try testing.expectEqual(@as(?Direction, .down), r.asking());
}

test "rebinding: what may not be rebound, is unknown or reads only motion is not listened for" {
    var fx = Fixture.init();
    const map = fx.map();
    var r: Rebinding = .{};
    for ([_]ContentId{ back, stranger, look }) |id| {
        try testing.expect(!r.begin(&map, id, .keyboard, &.{}));
        try testing.expectEqual(Rebinding.State.idle, r.state);
    }
    // One that leaves while it is listened for, as a reload may take it.
    try testing.expect(r.begin(&map, jump, .keyboard, &.{}));
    const f = pressing(&.{.f});
    try testing.expect(r.feed(&f, &input.Map.empty) == .gone);
    try testing.expectEqual(Rebinding.State.idle, r.state);
}

test "rebinding: a clash is refused with its action's name, and swaps only when told" {
    var fx = Fixture.init();
    const map = fx.map();
    var r: Rebinding = .{};
    const e = pressing(&.{.e});
    try testing.expect(r.begin(&map, jump, .keyboard, &.{back}));
    try testing.expect(r.feed(&e, &map) == .clash);
    try testing.expectEqual(@as(usize, 1), r.clashing().len);
    try testing.expect(r.clashing()[0].eql(use));
    try testing.expect(r.heardSource().?.eql(src("key.e")));
    r.cancel();
    try testing.expectEqual(@as(usize, 0), r.clashing().len);
    try testing.expect(r.swap(&map) == null);

    try testing.expect(r.begin(&map, jump, .keyboard, &.{back}));
    try testing.expect(r.feed(&e, &map) == .clash);
    const swapped = r.swap(&map).?;
    try testing.expectEqual(@as(usize, 2), swapped.slice().len);
    try testing.expect(swapped.slice()[0].bindings()[1].source.eql(src("key.e")));
    try testing.expect(swapped.slice()[1].action.eql(use));
    try testing.expect(swapped.slice()[1].bindings()[0].source.eql(src("key.space")));
    try testing.expect(swapped.slice()[1].bindings()[1].source.eql(src("pad.west")));
}

test "rebinding: a vector takes four keys, or one whole stick, and swaps each for its own" {
    var fx = Fixture.init();
    const map = fx.map();
    var r: Rebinding = .{};
    try testing.expect(r.begin(&map, move, .keyboard, &.{back}));
    // E is Use's and C is Duck's, taken second and fourth.
    for ([_]platform.Key{ .i, .e, .j, .c }, 0..) |k, n| {
        try testing.expectEqual(@as(?Direction, @enumFromInt(n)), r.asking());
        const s = pressing(&.{k});
        const heard = r.feed(&s, &map);
        if (n < 3) try testing.expect(heard == .another) else try testing.expect(heard == .clash);
    }
    try testing.expectEqual(@as(?Direction, null), r.asking());
    const four = r.swap(&map).?;
    try testing.expectEqual(@as(usize, 3), four.slice().len);
    const mine = four.slice()[0].bindings();
    try testing.expect(mine[0].source.eql(src("pad.left_stick")));
    try testing.expect(mine[2].source.eql(src("key.e")) and mine[2].axis == .y and mine[2].scale == -1);
    try testing.expect(four.slice()[1].action.eql(use) and four.slice()[1].bindings()[0].source.eql(src("key.s")));
    try testing.expect(four.slice()[2].action.eql(duck) and four.slice()[2].bindings()[0].source.eql(src("key.d")));

    try testing.expect(r.begin(&map, move, .pad, &.{back}));
    var s = padWith(null);
    try testing.expect(r.feed(&s, &map) == .nothing);
    s.gamepads[0].axes[@intFromEnum(platform.GamepadAxis.right_x)] = 0.9;
    try testing.expect(r.feed(&s, &map) == .clash);
    const sticks = r.swap(&map).?;
    const whole = sticks.slice()[0].bindings()[4];
    try testing.expect(whole.source.eql(src("pad.right_stick")) and whole.deadzone == 0.2);
    try testing.expect(sticks.slice()[1].action.eql(turn) and sticks.slice()[1].bindings()[0].source.eql(src("pad.left_stick")));
}

test "rebinding: a new press has room in an action that is full" {
    var fx = Fixture.init();
    fx.of(use).* = Fixture.make(use, .button, true, &.{ "pad.west", "pad.north", "pad.dpad_up", "pad.dpad_down", "pad.dpad_left", "pad.dpad_right", "pad.left_shoulder", "pad.right_shoulder" });
    const map = fx.map();
    var r: Rebinding = .{};
    try testing.expect(r.begin(&map, use, .keyboard, &.{}));
    const f = pressing(&.{.f});
    const got = r.feed(&f, &map).change.slice()[0].bindings();
    try testing.expectEqual(max_bindings, got.len);
    try testing.expect(got[max_bindings - 1].source.eql(src("key.f")));
}

test "rebinding: clashes names each action once, in the bindings' order, and no more than fit" {
    var fx = Fixture.init();
    const map = fx.map();
    const wanted = [_]Binding{ .{ .source = src("key.c") }, .{ .source = src("key.e") }, .{ .source = src("pad.west") }, .{ .source = src("key.space") } };
    var out: [8]ContentId = undefined;
    const all = clashes(&map, move, &wanted, &out);
    try testing.expectEqual(@as(usize, 3), all.len);
    try testing.expect(all[0].eql(duck) and all[1].eql(use) and all[2].eql(jump));
    const first = clashes(&map, move, &wanted, out[0..1]);
    try testing.expect(first.len == 1 and first[0].eql(duck));
    // Its own binding is no clash.
    try testing.expectEqual(@as(usize, 0), clashes(&map, duck, wanted[0..1], &out).len);
}

test "rebinding: clearing one device leaves the other, and the defaults drop everything" {
    const gpa = testing.allocator;
    var fx = Fixture.init();
    const map = fx.map();
    const cleared = clear(&map, jump, .keyboard).?;
    try testing.expectEqual(@as(usize, 1), cleared.slice()[0].bindings().len);
    try testing.expect(cleared.slice()[0].bindings()[0].source.eql(src("pad.south")));
    // Duck has nothing on a pad, and Back may not be changed.
    try testing.expect(clear(&map, duck, .pad) == null);
    try testing.expect(clear(&map, back, .keyboard) == null);
    try testing.expect(clear(&map, stranger, .keyboard) == null);
    // An action with nothing left is an override with no bindings, not one put back.
    const none = clear(&map, duck, .keyboard).?;

    var mine: input.Overrides = .empty;
    defer mine.deinit(gpa);
    try mine.set(gpa, use, &.{.{ .source = src("key.q") }});
    var next = try none.over(gpa, &mine);
    defer next.deinit(gpa);
    try testing.expectEqual(@as(usize, 2), next.slice().len);
    try testing.expectEqual(@as(usize, 0), next.get(duck).?.bindings().len);
    try testing.expect(next.get(use).?.bindings()[0].source.eql(src("key.q")));
    var defaults = try restore_defaults.over(gpa, &next);
    defer defaults.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), defaults.slice().len);
}
