//! What a tick did that a person should see or hear. Presentation reads these, and no tick does (I9).
const std = @import("std");
const core = @import("core");
const Vec3 = core.math.Vec3;

pub const Event = struct {
    kind: Kind,
    position: Vec3 = .zero,
    /// The surface, for a footstep or a landing.
    surface: core.ContentId = .none,
    /// The slot of the thing it is about.
    slot: u32 = 0,

    pub const Kind = enum {
        step,
        jump,
        land,
        rung,
        grab,
        pull_up,
        let_go,
        scrape,
        lift_weight,
        put_down,
        fit_weight,
        lift_start,
        lift_stop,
        sexton_step,
        sexton_sees,
        sexton_loses,
        crab_scatter,
        tide_stage,
        wade,
        haul,
        won,
        caught,
        drowned,
    };
};

/// One tick's events, in the order they happened. Emptied at the start of each tick.
pub const Events = struct {
    items: [max]Event = undefined,
    len: usize = 0,
    /// What did not fit. A scripted run asserts this stays zero.
    dropped: u32 = 0,
    pub const max = 32;

    pub fn add(self: *Events, event: Event) void {
        if (self.len == max) {
            self.dropped += 1;
            return;
        }
        self.items[self.len] = event;
        self.len += 1;
    }
    pub fn slice(self: *const Events) []const Event {
        return self.items[0..self.len];
    }
    pub fn clear(self: *Events) void {
        self.len = 0;
    }
};

test "belfry: events past the last place are counted" {
    var events: Events = .{};
    for (0..Events.max + 2) |_| events.add(.{ .kind = .step });
    try std.testing.expectEqual(@as(u32, 2), events.dropped);
    events.clear();
    try std.testing.expectEqual(@as(usize, 0), events.slice().len);
}
