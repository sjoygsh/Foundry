//! What animation is doing, as a plain value (`animation-logic.md` §8): what the overlay's panel
//! prints.
//!
//! **The introspection lives here, and the overlay only prints it** (ADR-0025). A `Report` is
//! values and no pointers, so M48 can publish it with no redesign. A game fills it from each player
//! it wants shown, with `add`, or from each figure a machine steers, with `addStack`
//! (`animation-states.md` §11). A row of a stack holds its layers, their states and the machine's
//! parameters by the labels content gave them, so the panel prints names, never hashes.
//!
//! **M36 adds three things** (`animation-ik.md` §10). A channel playing a blend lists its place and
//! the clips it mixes there. `addFeet` and `addAim` add a figure's legs and gaze to the row added
//! last, since the game holds its `Feet` and `Aim` and passes them. M50's `addHands` does the same
//! for its `Hands` (`second3d.md` §6).

const std = @import("std");

const blend_mod = @import("blend.zig");
const feet_mod = @import("feet.zig");
const gaze_mod = @import("gaze.zig");
const hands_mod = @import("hands.zig");
const machine_mod = @import("machine.zig");
const motion_mod = @import("motion.zig");
const player_mod = @import("player.zig");
const rig_mod = @import("rig.zig");
const stack_mod = @import("stack.zig");

const Machine = machine_mod.Machine;
const Aim = gaze_mod.Aim;
const Feet = feet_mod.Feet;
const Hands = hands_mod.Hands;
const Mode = stack_mod.Mode;
const Positions = blend_mod.Positions;
const Motion = motion_mod.Motion;
const Player = player_mod.Player;
const Rig = rig_mod.Rig;
const Stack = stack_mod.Stack;
const Step = player_mod.Step;

/// How many players a report lists. The rest are still counted.
pub const max_rows = 8;

pub const max_label = 24;

pub const ChannelRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    /// Seconds into the clip, folded.
    time: f32 = 0,
    duration: f32 = 0,
    weight: f32 = 0,
    speed: f32 = 0,
    /// A blend's: where it sits, and the clips it mixes there with their weights. A clip's row has
    /// no members.
    at: [2]f32 = .{ 0, 0 },
    axes: u8 = 0,
    members: [blend_mod.max_mixed]MemberRow = @splat(.{}),
    member_count: u8 = 0,

    pub fn label(row: *const ChannelRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }

    pub fn blend(row: *const ChannelRow) bool {
        return row.axes != 0;
    }
};

pub const MemberRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    weight: f32 = 0,

    pub fn label(row: *const MemberRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }
};

/// One leg of a figure's `Feet`, this tick.
pub const LegRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    /// The foot's correction, in metres.
    offset: f32 = 0,
    /// How much the pose has it down, and how firmly it is held, 0 to 1.
    contact: f32 = 0,
    lock: f32 = 0,

    pub fn label(row: *const LegRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }
};

/// One aim chain of a figure, this tick.
pub const AimRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    weight: f32 = 0,
    /// Whether what it looks at is past its limit, so it is letting go.
    beyond: bool = false,

    pub fn label(row: *const AimRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }
};

/// One arm of a figure's `Hands`, this tick.
pub const ArmRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    weight: f32 = 0,
    /// Whether what it holds is out of the arm's reach, so it is letting go.
    beyond: bool = false,

    pub fn label(row: *const ArmRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }
};

/// One layer of a figure: what the machine calls it and its state, and its player's channels. A
/// bare player's row has one, with no names.
pub const LayerRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    mode: Mode = .override,
    /// The mask's label, or empty for every joint.
    mask: [max_label]u8 = undefined,
    mask_len: u8 = 0,
    weight: f32 = 1,
    state: [max_label]u8 = undefined,
    state_len: u8 = 0,
    /// Ticks in that state.
    state_ticks: u64 = 0,
    channels: [player_mod.max_channels]ChannelRow = @splat(.{}),
    channel_count: u8 = 0,

    pub fn label(row: *const LayerRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }

    pub fn maskLabel(row: *const LayerRow) []const u8 {
        return row.mask[0..@min(row.mask_len, max_label)];
    }

    pub fn stateLabel(row: *const LayerRow) []const u8 {
        return row.state[0..@min(row.state_len, max_label)];
    }
};

pub const ParamRow = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    /// What the next tick will see.
    value: f32 = 0,

    pub fn label(row: *const ParamRow) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }
};

pub const Row = struct {
    name: [max_label]u8 = undefined,
    name_len: u8 = 0,
    /// Whether a machine steers it; a bare player's row prints as M34's did.
    machine: bool = false,
    layers: [stack_mod.max_layers]LayerRow = @splat(.{}),
    layer_count: u8 = 0,
    params: [stack_mod.max_params]ParamRow = @splat(.{}),
    param_count: u8 = 0,
    /// This tick's.
    events: u32 = 0,
    motion: Motion = .{},
    /// This tick's, as `Step`'s.
    transitions: u32 = 0,
    /// `addFeet`'s: each leg, and how far the pelvis is lowered. `feet` says whether it was added.
    feet: bool = false,
    legs: [feet_mod.max_legs]LegRow = @splat(.{}),
    leg_count: u8 = 0,
    pelvis: f32 = 0,
    /// `addAim`'s, one a chain added.
    aims: [gaze_mod.max_aims]AimRow = @splat(.{}),
    aim_count: u8 = 0,
    /// `addHands`'s, one an arm of the rig.
    arms: [hands_mod.max_arms]ArmRow = @splat(.{}),
    arm_count: u8 = 0,

    pub fn label(row: *const Row) []const u8 {
        return row.name[0..@min(row.name_len, max_label)];
    }
};

pub const Report = struct {
    players: u32 = 0,
    rows: [max_rows]Row = undefined,
    row_count: u32 = 0,
    /// Across every player added, this tick.
    events: u32 = 0,
    dropped: u32 = 0,
    lost: u32 = 0,
    /// Across every figure a machine steers, this tick (`Step`'s).
    transitions: u32 = 0,
    reentered: u32 = 0,
    params_dropped: u32 = 0,
    /// Whether the last `add` or `addStack` was given a row, so `addFeet`, `addAim` and `addHands`
    /// never write into another figure's.
    open: bool = false,

    /// Adds one player's tick. `label` is a game's name for it, cut short if it is long.
    pub fn add(self: *Report, player: *const Player, rig: Rig, name: []const u8, step: *const Step) void {
        const row = self.begin(name, step) orelse return;
        row.layer_count = 1;
        channels(&row.layers[0], player, rig, .none);
    }

    /// Adds one figure's tick, as `machine.advance` left `stack`: each of the machine's layers with
    /// its mode, mask, weight and state, and every parameter with the value the next tick will see.
    /// A state the machine lacks prints with no name, as a hash would tell no one anything.
    pub fn addStack(self: *Report, stack: *const Stack, rig: Rig, machine: Machine, name: []const u8, step: *const Step) void {
        self.transitions +|= step.transitions;
        self.reentered +|= step.reentered;
        self.params_dropped +|= step.params_dropped;
        const row = self.begin(name, step) orelse return;
        row.machine = true;
        row.transitions = step.transitions;
        const count = @min(machine.layers.len, stack_mod.max_layers);
        row.layer_count = @intCast(count);
        for (machine.layers[0..count], 0..) |layer, i| {
            const out = &row.layers[i];
            out.name_len = copy(&out.name, layer.label);
            out.mode = layer.spec.mode;
            if (layer.spec.mask != 0) {
                if (rig.mask(layer.spec.mask)) |m| out.mask_len = copy(&out.mask, m.label);
            }
            out.weight = if (i == 0) 1 else stack.layers[i].weight;
            if (layer.state(stack.layers[i].state)) |state| out.state_len = copy(&out.state, state.label);
            out.state_ticks = stack.layers[i].state_ticks;
            channels(out, &stack.players[i], rig, machine_mod.positions(stack, machine));
        }
        const params = @min(machine.params.len, stack_mod.max_params);
        row.param_count = @intCast(params);
        for (machine.params[0..params], 0..) |param, i| {
            const out = &row.params[i];
            out.name_len = copy(&out.name, param.label);
            out.value = machine_mod.get(stack, machine, param.name) orelse param.default;
        }
    }

    /// Adds a figure's legs to the row added last: each leg's offset, contact and lock, and the
    /// pelvis's drop. `rig` is the one `feet` was placed with. Nothing, if that figure got no row.
    pub fn addFeet(self: *Report, rig: Rig, feet: *const Feet) void {
        const row = self.last() orelse return;
        row.feet = true;
        const count = @min(rig.legs.len, feet_mod.max_legs);
        row.leg_count = @intCast(count);
        row.pelvis = feet.pelvis;
        for (rig.legs[0..count], feet.legs[0..count], row.legs[0..count]) |leg, state, *out| {
            out.* = .{ .offset = state.offset, .contact = state.contact, .lock = state.locked };
            out.name_len = copy(&out.name, leg.label);
        }
    }

    /// Adds one aim chain, `rig.aims[chain]`, to the row added last: its weight, and whether it is
    /// past its limit. Nothing, for a chain the rig lacks or a row that is full.
    pub fn addAim(self: *Report, rig: Rig, chain: usize, aim: *const Aim) void {
        const row = self.last() orelse return;
        if (chain >= rig.aims.len or row.aim_count == gaze_mod.max_aims) return;
        const out = &row.aims[row.aim_count];
        row.aim_count += 1;
        out.* = .{ .weight = aim.weight, .beyond = aim.beyond };
        out.name_len = copy(&out.name, rig.aims[chain].label);
    }

    /// Adds what every arm of `rig` holds to the row added last: its weight, and whether its point is
    /// out of reach.
    pub fn addHands(self: *Report, rig: Rig, hands: *const Hands) void {
        const row = self.last() orelse return;
        const count = @min(rig.arms.len, hands_mod.max_arms);
        for (rig.arms[0..count], hands.arms[0..count], row.arms[0..count]) |arm, state, *out| {
            out.* = .{ .weight = state.weight, .beyond = state.beyond };
            out.name_len = copy(&out.name, arm.label);
        }
        row.arm_count = @intCast(count);
    }

    fn last(self: *Report) ?*Row {
        if (!self.open or self.row_count == 0) return null;
        return &self.rows[self.row_count - 1];
    }

    fn begin(self: *Report, name: []const u8, step: *const Step) ?*Row {
        self.players += 1;
        self.events +|= step.event_count;
        self.dropped +|= step.dropped;
        self.lost +|= step.lost;
        self.open = false;
        if (self.row_count == max_rows) return null;
        self.open = true;
        const row = &self.rows[self.row_count];
        self.row_count += 1;
        row.* = .{ .events = step.event_count, .motion = step.motion };
        row.name_len = copy(&row.name, name);
        return row;
    }
};

fn channels(row: *LayerRow, player: *const Player, rig: Rig, positions: Positions) void {
    for (player.channels, 0..) |channel, i| {
        const entry = rig.find(channel.clip) orelse continue;
        const out = &row.channels[row.channel_count];
        row.channel_count += 1;
        out.* = .{
            .time = player.seconds(rig, i),
            .duration = entry.clip.duration,
            .weight = channel.weight,
            .speed = channel.speed,
        };
        out.name_len = copy(&out.name, entry.label);
        const blend = entry.blend orelse continue;
        // A blend's time is a fraction of its lap, so it prints as seconds of the lap it has there.
        const at = positions.of(entry);
        const lap: f32 = @floatCast(blend_mod.lapLength(rig, entry, at));
        out.time *= lap;
        out.duration = lap;
        out.at = at;
        out.axes = blend.axes();
        const mix = blend.weights(at);
        for (mix.slice()) |member| {
            const clip = rig.find(member.clip) orelse continue;
            const m = &out.members[out.member_count];
            out.member_count += 1;
            m.* = .{ .weight = member.weight };
            m.name_len = copy(&m.name, clip.label);
        }
    }
}

fn copy(to: *[max_label]u8, from: []const u8) u8 {
    const count = @min(from.len, max_label);
    @memcpy(to[0..count], from[0..count]);
    return @intCast(count);
}
