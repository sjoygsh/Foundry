//! The scripts for the small level in `level.zig`. The tower's own follow the same shape.
const Script = @import("../scripted.zig").Script;

const lift = "belfry:lift.main";

/// Two weights up the lift, one carried and one lying, and the bell.
pub const won: Script = .{
    .steps = &.{
        .{ .action = .play },
        .{ .expect = .playing },
        .{ .walk = .{ .to = .{ 2, 0, 3 } } },
        .{ .take = "belfry:weight.near" },
        // Left on the platform while the other is fetched.
        .{ .walk = .{ .to = .{ 4.6, 0, 0 } } },
        .put_down,
        .{ .walk = .{ .to = .{ -2, 0, 3.4 }, .within = 0.4 } },
        .{ .take = "belfry:weight.far" },
        .{ .walk = .{ .to = .{ 3.6, 0, 0.4 }, .within = 0.3 } },
        .{ .walk = .{ .to = .{ 4.6, 0, 0.4 } } },
        .{ .send_lift = .{ .id = lift, .stop = 1 } },
        .{ .until = .{ .lift_at = .{ .id = lift, .stop = 1 } } },
        .{ .walk = .{ .to = .{ 7.5, 4, 0.4 } } },
        .fit,
        .{ .walk = .{ .to = .{ 5, 4, 0.4 }, .within = 0.3 } },
        .{ .take = "belfry:weight.near" },
        .{ .walk = .{ .to = .{ 7.5, 4, 0.4 } } },
        .fit,
        .{ .walk = .{ .to = .{ 8.4, 4, 0.4 } } },
        .ring,
        .{ .expect = .won },
    },
};

/// Into the sexton's sight, and there they stay.
pub const caught: Script = .{ .steps = &.{
    .{ .action = .play },
    .{ .walk = .{ .to = .{ -5.5, 0, 1.5 }, .run = true, .within = 0.4 } },
    .{ .walk = .{ .to = .{ -7, 0, -1 }, .run = true, .within = 0.4 } },
    .{ .expect = .caught },
} };

/// Down to the low ground, to wait for the sea.
pub const drowned: Script = .{ .steps = &.{
    .{ .action = .play },
    .{ .walk = .{ .to = .{ 0, 0, 8 }, .run = true } },
    .{ .until = .{ .water_above = 0.5 } },
    .{ .expect = .drowned },
} };
