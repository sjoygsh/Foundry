//! The endings on the tower itself, the first by the mussels, a ladder and the lift.
//! Places are the tower's own (`content/tower.fdt`), and the waits are for a sexton's back.
const scripted = @import("../scripted.zig");
const Script = scripted.Script;
const Step = scripted.Step;

const lift = "belfry:lift.main";
const ground = "belfry:sexton.ground";
const loft = "belfry:sexton.loft";

fn send(comptime stop: u32) [2]Step {
    return .{ .{ .send_lift = .{ .id = lift, .stop = stop } }, .{ .until = .{ .lift_at = .{ .id = lift, .stop = stop } } } };
}
fn to(comptime x: f32, comptime y: f32, comptime z: f32) Step {
    return .{ .walk = .{ .to = .{ x, y, z }, .within = 0.25 } };
}
fn run(comptime x: f32, comptime y: f32, comptime z: f32) Step {
    return .{ .walk = .{ .to = .{ x, y, z }, .within = 0.3, .run = true } };
}
/// From the platform at the top to the hoist, and in the second back onto it.
const fit_and_stay = [_]Step{ to(3.1, 18, -1.5), to(0.6, 18, 1.4), .fit };
const fit = fit_and_stay ++ [_]Step{ to(3.1, 18, -1.5), to(3.1, 18, -3.1) };

const lamp_room = [_]Step{ to(2.4, 12, -1.3), .{ .send_lift = .{ .id = lift, .stop = 2 } }, .{ .until = .{ .lift_at = .{ .id = lift, .stop = 2 } } }, to(3.1, 12, -1.5), to(3.1, 12, -3.1) };

const won_steps = [_]Step{
    .{ .action = .play },
    // Round the yard to the mussels, and up them to the balcony.
    run(12, -0.5, 8),
    run(13.4, 0, 0),
    run(4.9, 12, 0),
    to(5.1, 12, -1.6),
    .{ .take = "belfry:weight.balcony" },
    to(5, 12, 0),
    to(2.6, 12, 0),
} ++ lamp_room ++ send(3) ++ fit_and_stay ++ [_]Step{
    // Down the ladder, and the lift called after.
    to(-1, 18, -1),
    to(-3.3, 18, -0.9),
    .{ .climb = .{ .to = 11.9 } },
    to(-1, 12, 1),
} ++ lamp_room ++ [_]Step{
    // Down behind the loft's, which looks up the shaft on its second leg: so the ride starts as it
    // turns west.
    .{ .until = .{ .sexton_to = .{ .id = loft, .waypoint = 2 } } },
    .{ .until = .{ .sexton_to = .{ .id = loft, .waypoint = 3 } } },
} ++ send(1) ++ [_]Step{
    run(3.1, 6, -1.5),
    run(2.4, 6, 2.2),
    .{ .take = "belfry:weight.loft" },
    to(3.1, 6, -1.5),
    to(3.1, 6, -3.1),
} ++ send(3) ++ fit ++ [_]Step{
    // The same for the ground floor's, from the top. It then walks south, and out at the door is
    // behind its shoulder.
    .{ .until = .{ .sexton_to = .{ .id = ground, .waypoint = 0 } } },
    .{ .until = .{ .sexton_to = .{ .id = ground, .waypoint = 1 } } },
    .{ .ticks = 25 },
} ++ send(0) ++ [_]Step{
    .{ .until = .{ .sexton_to = .{ .id = ground, .waypoint = 0 } } },
    .{ .ticks = 170 },
    run(3.1, 0, -1.5),
    run(0.4, 0, 3),
    run(0, 0, 5.2),
    run(0, -0.5, 9),
    run(-5, -1, 12.7),
    .{ .take = "belfry:weight.yard" },
    to(0, -0.5, 9),
    to(0, 0, 5.2),
    // It has turned west along the north side: across behind it, to the lift.
    .{ .until = .{ .sexton_to = .{ .id = ground, .waypoint = 2 } } },
    .{ .until = .{ .sexton_to = .{ .id = ground, .waypoint = 3 } } },
    to(0.6, 0, 3),
    to(3.1, 0, -1.6),
    to(3.1, 0, -3.1),
} ++ send(3) ++ fit_and_stay ++ [_]Step{ to(1.6, 18, 0.9), .ring, .{ .expect = .won } };

pub const won: Script = .{ .steps = &won_steps };

/// In at the door, and there they stay.
pub const caught: Script = .{ .steps = &.{
    .{ .action = .play },
    to(0, -0.5, 9),
    to(0, 0, 5.2),
    to(0, 0, 1),
    .{ .expect = .caught },
} };

/// The low yard, and the whole of the tide's time.
pub const drowned: Script = .{ .steps = &.{ .{ .action = .play }, .{ .expect = .drowned } } };
