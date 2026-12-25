//! A scripted keeper for the tests: a tour is played once by looking where the keeper is, and is
//! then a list of commands to replay (`docs/design/second3d.md` §16, Step 8).
//!
//! `P` is a place to play in. It has `keeper` and `events`, `drive`, which is all else a tick is
//! told, and `init(source)`, `deinit`, `tick`, `mode`, `hash`, `hidden`, `rebuild` and `copy`.
const std = @import("std");
const core = @import("core");
const climb = @import("climb.zig");
const state = @import("state.zig");
const Intent = @import("intent.zig").Intent;
const Kind = @import("events.zig").Event.Kind;
const Vec3 = core.math.Vec3;
const Mode = state.Mode;
const gpa = std.testing.allocator;

/// What `physics3d` keeps for a character, but its handles' generations.
pub fn hiddenOf(world: anytype, handle: anytype) u64 {
    const c = world.character(handle).?;
    var h: std.hash.Fnv1a_64 = .init();
    h.update(std.mem.asBytes(&world.body(c.body).?.pose));
    h.update(std.mem.asBytes(&c.up));
    if (c.ground) |g| {
        h.update(std.mem.asBytes(&g.surface_normal));
        h.update(std.mem.asBytes(&g.body.index));
        h.update(std.mem.asBytes(&g.triangle));
        h.update(std.mem.asBytes(&(world.body(g.body).?.serial == c.ground_serial)));
    }
    return h.final();
}

/// Every field of the component, one at a time, so that no padding is read.
pub fn hashKeeper(h: *std.hash.Fnv1a_64, keeper: *const state.Keeper) void {
    inline for (@typeInfo(state.Keeper).@"struct".fields) |f| {
        const v = @field(keeper, f.name);
        h.update(if (f.type == bool) &[_]u8{@intFromBool(v)} else std.mem.asBytes(&v));
    }
}

pub fn Tour(comptime P: type) type {
    return struct {
        p: *P,
        list: std.ArrayList(Command) = .empty,
        hashes: std.ArrayList(u64) = .empty,
        seen: [6]bool = @splat(false),
        kinds: std.EnumSet(Kind) = .initEmpty(),

        const Self = @This();
        const Command = struct { intent: Intent, drive: f32, carrying: u32 };

        pub fn deinit(self: *Self) void {
            self.list.deinit(gpa);
            self.hashes.deinit(gpa);
        }
        pub fn tick(self: *Self, intent: Intent) !void {
            try self.list.append(gpa, .{ .intent = intent, .drive = self.p.drive, .carrying = self.p.keeper.carrying });
            try self.p.tick(intent);
            try self.hashes.append(gpa, self.p.hash());
            self.seen[self.p.keeper.mode] = true;
            for (self.p.events.slice()) |e| self.kinds.insert(e.kind);
        }
        fn play(p: *P, command: Command) !void {
            p.drive = command.drive;
            p.keeper.carrying = command.carrying;
            try p.tick(command.intent);
        }
        pub fn run(self: *Self, ticks: usize, intent: Intent) !void {
            for (0..ticks) |_| try self.tick(intent);
        }
        pub fn until(self: *Self, intent: Intent, want: Mode) !void {
            for (0..600) |_| {
                try self.tick(intent);
                if (self.p.mode() == want) return;
            }
            return error.NeverHappened;
        }
        /// Across the floor to a place, by turning the look and holding the stick ahead.
        pub fn go(self: *Self, x: f32, z: f32, how: Intent) !void {
            errdefer std.debug.print("never reached ({d}, {d}): at {any}, mode {t}\n", .{ x, z, self.p.keeper.feet, self.p.mode() });
            for (0..900) |_| {
                const k = &self.p.keeper;
                const by: Vec3 = .init(x - k.feet.x, 0, z - k.feet.z);
                if (by.length() < 0.15) return self.run(10, .{});
                const turn = short(climb.yawOf(.up, by) - k.look_yaw);
                var intent = how;
                intent.move = if (@abs(turn) > 0.5) .zero else .init(0, 1);
                intent.look_yaw = std.math.clamp(turn, -0.2, 0.2);
                try self.tick(intent);
            }
            return error.NeverArrived;
        }
        pub fn look(self: *Self, yaw: f32) !void {
            const turn = short(yaw - self.p.keeper.look_yaw);
            for (0..10) |_| try self.tick(.{ .look_yaw = turn / 10 });
        }
        fn short(turn: f32) f32 {
            return @mod(turn + std.math.pi, 2 * std.math.pi) - std.math.pi;
        }

        /// The same commands in a new place give the same state on every tick.
        pub fn proveReplay(self: *const Self, source: anytype) !void {
            var p: P = undefined;
            try p.init(source);
            defer p.deinit();
            for (self.list.items, self.hashes.items, 0..) |command, want, i| {
                try play(&p, command);
                if (p.hash() == want) continue;
                std.debug.print("the replay parts at tick {d}\n", .{i});
                return error.TestUnexpectedResult;
            }
        }

        /// The running game rebuilds on every tick, and beside it a game loaded on that tick. After
        /// one more tick each is the other, in the component and in what is hidden, so whatever
        /// follows is the same too. The loader is a new world every `fresh` ticks. Between those the
        /// last is loaded into again, as by a player who loads without leaving the game.
        pub fn proveRebuild(self: *const Self, source: anytype, fresh: usize) !void {
            var saver: P = undefined;
            try saver.init(source);
            defer saver.deinit();
            var loader: P = undefined;
            try loader.init(source);
            defer loader.deinit();
            for (self.list.items, 0..) |command, i| {
                try saver.rebuild();
                if (i % fresh == 0 and i > 0) {
                    loader.deinit();
                    try loader.init(source);
                }
                try loader.copy(&saver);
                try loader.rebuild();
                try play(&saver, command);
                try play(&loader, command);
                if (saver.hash() == loader.hash() and saver.hidden() == loader.hidden()) continue;
                std.debug.print("the twin parts at tick {d}\n", .{i});
                return error.TestUnexpectedResult;
            }
            // And a player does not feel the saves: rounding apart, it is the tour nobody saved in.
            const apart = saver.keeper.feet.sub(self.p.keeper.feet).length();
            errdefer std.debug.print("saving moved the end by {d}\n", .{apart});
            try std.testing.expect(apart < 0.05);
        }
    };
}
