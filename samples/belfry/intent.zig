//! One tick's input to the game: the only way a person, a script or a menu reaches it. A replay is
//! a list of these.
const core = @import("core");
const Vec2 = core.math.Vec2;

/// What a menu asks of the game.
pub const Action = enum { none, play, pause, unpause, restart, title };

pub const Intent = struct {
    /// The stick, length 0 to 1: +x right and +y ahead, from where `look_yaw` points.
    move: Vec2 = .zero,
    /// Radians this tick, already scaled by the player's options.
    look_yaw: f32 = 0,
    look_pitch: f32 = 0,
    run: bool = false,
    /// Edges, true for one tick.
    jump: bool = false,
    /// Pick up, put down, fit a weight, take a ladder, send the lift, haul the rope.
    use: bool = false,
    /// Let go of a ladder, a ledge or the block.
    drop: bool = false,
    action: Action = .none,
    /// A navigation mesh to adopt before this tick, or 0 (`agents.md` §9).
    navigation: u32 = 0,
};
