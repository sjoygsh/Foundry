//! What a game of the belfry is (`docs/design/second3d.md` §3.3): the components a save holds.
//!
//! Everything here is saved. Everything else, bodies, paths, voices, poses in flight, is rebuilt
//! from it by one function, on the tick a save is taken and on the tick one is loaded, so the two
//! runs are the same from there on. A value a later tick reads and nothing can rebuild belongs here.
//!
//! Angles are radians, lengths metres, and times ticks. `Entity` order is never relied on: a
//! system that visits several of a kind sorts by `slot`.
const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const Vec3 = core.math.Vec3;

pub const Phase = enum(u32) { title = 0, playing = 1, paused = 2, won = 3, caught = 4, drowned = 5 };

/// What the keeper is doing, which decides how the next tick moves them.
pub const Mode = enum(u32) {
    /// On the ground or in the air, under gravity.
    free = 0,
    /// On a ladder: `hold` names it and `along` is the height of the feet above its foot.
    ladder = 1,
    /// Hanging from a ledge: `hold_at` is on its edge, `hold_normal` points away from its wall.
    hang = 2,
    /// Pulling up from a hang: `mode_ticks` counts.
    pull_up = 3,
    /// Pushing the block.
    push = 4,
    /// Hauling on the bell rope: `mode_ticks` counts.
    ring = 5,
};

/// One entity. `slot`s are places in content order, by ascending content ID.
pub const Keeper = struct {
    pub const component = "belfry:keeper_state";
    feet: Vec3 = .zero,
    /// Metres a second, in the world.
    velocity: Vec3 = .zero,
    /// The character's own up (ADR-0116).
    up: Vec3 = .init(0, 1, 0),
    /// The way the body faces, about `up`.
    yaw: f32 = 0,
    /// The way the stick steers from. The camera reads it, and never writes it.
    look_yaw: f32 = 0,
    look_pitch: f32 = 0,
    mode: u32 = 0,
    mode_ticks: u32 = 0,
    grounded: bool = false,
    air_ticks: u32 = 0,
    /// The surface underfoot as of the last move, or none.
    surface: core.ContentId = .none,
    /// The ladder held, or none.
    hold: core.ContentId = .none,
    hold_at: Vec3 = .zero,
    hold_normal: Vec3 = .zero,
    along: f32 = 0,
    /// The weight carried, as its slot plus one, or 0.
    carrying: u32 = 0,
    /// Ground covered since the last footstep.
    stride: f32 = 0,
    /// Whether the keeper let go of a ladder or a ledge and has not landed since. Until then
    /// only `use` takes hold again, or a stick still held toward the wall would undo the drop.
    let_go: bool = false,
};

pub const Place = enum(u32) { lying = 0, carried = 1, hoisted = 2 };

/// One entity a weight record. A lying weight stands on what is under it, the lift included.
pub const Weight = struct {
    pub const component = "belfry:weight_state";
    slot: u32 = 0,
    record: core.ContentId = .none,
    place: u32 = 0,
    feet: Vec3 = .zero,
    yaw: f32 = 0,
    /// Whether it rides the lift, so it moves with it.
    on_lift: bool = false,
};

pub const Block = struct {
    pub const component = "belfry:block_state";
    slot: u32 = 0,
    record: core.ContentId = .none,
    position: Vec3 = .zero,
};

pub const Lift = struct {
    pub const component = "belfry:lift_state";
    slot: u32 = 0,
    record: core.ContentId = .none,
    /// Metres above its lowest place.
    height: f32 = 0,
    /// Metres a second, signed.
    speed: f32 = 0,
    /// The way it last went, or goes.
    up: bool = false,
    /// The stop it goes to, an index into its record's.
    target: u32 = 0,
};

pub const SextonMode = enum(u32) { waiting = 0, walking = 1, chasing = 2, searching = 3 };

pub const Sexton = struct {
    pub const component = "belfry:sexton_state";
    slot: u32 = 0,
    record: core.ContentId = .none,
    feet: Vec3 = .zero,
    velocity: Vec3 = .zero,
    yaw: f32 = 0,
    mode: u32 = 0,
    mode_ticks: u32 = 0,
    waypoint: u32 = 0,
    /// Where the keeper was last seen, and the ticks since.
    seen_at: Vec3 = .zero,
    unseen_ticks: u32 = 0,
    /// How long it has had the keeper in sight and not yet taken them for one.
    noticed_ticks: u32 = 0,
    /// Ground covered since the last footstep.
    stride: f32 = 0,
};

pub const Crab = struct {
    pub const component = "belfry:crab_state";
    slot: u32 = 0,
    record: core.ContentId = .none,
    feet: Vec3 = .zero,
    velocity: Vec3 = .zero,
    yaw: f32 = 0,
    goal: Vec3 = .zero,
    mode: u32 = 0,
    mode_ticks: u32 = 0,
};

/// One entity: the tide and the rules.
pub const Rules = struct {
    pub const component = "belfry:rules_state";
    /// Ticks played. Only `playing` ticks count.
    tick: u64 = 0,
    phase: u32 = 0,
    /// The water's height in the world.
    water: f32 = 0,
    /// The tide's stage under way, an index into its record's list.
    stage: u32 = 0,
    hoisted: u32 = 0,
    /// The generator behind every choice a crab makes: `core`'s, seeded by the record.
    random: u64 = 0,
};

pub const Types = struct {
    keeper: scene.ComponentType,
    weight: scene.ComponentType,
    block: scene.ComponentType,
    lift: scene.ComponentType,
    sexton: scene.ComponentType,
    crab: scene.ComponentType,
    rules: scene.ComponentType,
};

/// Before the world has an entity, and before any save is loaded into it.
pub fn register(world: *scene.World) !Types {
    return .{
        .keeper = try world.registerComponent(scene.componentType(Keeper)),
        .weight = try world.registerComponent(scene.componentType(Weight)),
        .block = try world.registerComponent(scene.componentType(Block)),
        .lift = try world.registerComponent(scene.componentType(Lift)),
        .sexton = try world.registerComponent(scene.componentType(Sexton)),
        .crab = try world.registerComponent(scene.componentType(Crab)),
        .rules = try world.registerComponent(scene.componentType(Rules)),
    };
}

test "belfry: every component registers, and its enums' stored values are fixed" {
    const t = std.testing;
    var schemas: @import("data").Registry = .init(t.allocator, .default);
    defer schemas.deinit(t.allocator);
    var world: scene.World = .init(t.allocator, &schemas, .default);
    defer world.deinit();
    _ = try register(&world);
    try t.expectEqual(@as(u32, 7), world.componentTypeCount());
    // A save holds these numbers.
    try t.expectEqual(@as(u32, 5), @intFromEnum(Phase.drowned));
    try t.expectEqual(@as(u32, 5), @intFromEnum(Mode.ring));
    try t.expectEqual(@as(u32, 2), @intFromEnum(Place.hoisted));
    try t.expectEqual(@as(u32, 3), @intFromEnum(SextonMode.searching));
}
