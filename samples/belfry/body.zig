//! The keeper's body (`docs/design/second3d.md` §§4-6): walking, running, jumping, surfaces, a
//! curved wall, ladders, ledges, the block and the rope. One call a fixed tick, no clock.
//!
//! Every value a later tick reads is in `state.Keeper`. What `physics3d` keeps for the character,
//! its ground and how far its carrier has carried it, `rebuild` finds again from the component, so
//! the game that saved and the game that loaded are the same from there on (§3.3).
//!
//! Ladders and ledges are the upright world's: the keeper takes hold only while standing along +Y.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const state = @import("state.zig");
const climb = @import("climb.zig");
const Intent = @import("intent.zig").Intent;
const Events = @import("events.zig").Events;
const Event = @import("events.zig").Event;
pub const records = @import("body_records.zig");
const Vec3 = core.math.Vec3;
const Allocator = std.mem.Allocator;
const Keeper = state.Keeper;
const Mode = state.Mode;

/// What the game knows is near the keeper this tick.
pub const Around = struct {
    /// The block that can be pushed.
    block: physics.BodyHandle = .none,
    /// The bell rope, when it is in reach, and whether hauling on it would ring.
    rope: ?Vec3 = null,
    can_ring: bool = false,
};

/// What the keeper's clips were made with, and so not a record's to change (`figure.zig` keeps the
/// same numbers): how far along an edge `shimmy.l` and `shimmy.r` put the leading hand and how far
/// `haul` stands from the rope, both in keeper's radii, and the seconds one `haul` lasts.
const hand_ahead = 4.0 / 3.0;
const rope_reach = 1.2;
const haul_seconds = 1.2;

pub const Error = error{ OutOfMemory, InvalidKeeper };

pub const Body = struct {
    gpa: Allocator,
    records: records.Records = .{},
    handle: physics.CharacterHandle = .none,

    pub fn init(gpa: Allocator) Body {
        return .{ .gpa = gpa };
    }
    pub fn deinit(self: *Body, world: *physics.World) void {
        self.remove(world);
        self.* = undefined;
    }
    fn remove(self: *Body, world: *physics.World) void {
        _ = world.removeCharacter(self.gpa, self.handle);
        self.handle = .none;
    }

    /// Called at the content seam. Changed rules drop the character, whose size they are, and the
    /// next `step` or `rebuild` makes it again where the keeper is.
    pub fn refresh(self: *Body, store: *const data.Store, world: *physics.World, dt: f32) void {
        self.use(world, .read(store, dt));
    }
    /// `refresh` with the records already read.
    pub fn use(self: *Body, world: *physics.World, fresh: records.Records) void {
        if (!std.meta.eql(self.records.rules, fresh.rules)) self.remove(world);
        self.records = fresh;
    }

    /// The keeper at the start of a game, or null without rules.
    pub fn spawned(self: *const Body) ?Keeper {
        const rules = self.records.rules orelse return null;
        const yaw = climb.wrap(rules.spawn_yaw);
        return .{ .feet = rules.spawn, .yaw = yaw, .look_yaw = yaw, .look_pitch = if (self.records.camera) |c| c.start_pitch else 0 };
    }

    pub fn character(self: *const Body) physics.CharacterHandle {
        return self.handle;
    }
    /// The capsule, for a query to leave out.
    pub fn solid(self: *const Body, world: *physics.World) physics.BodyHandle {
        return if (world.character(self.handle)) |c| c.body else .none;
    }

    /// Makes the character anew from the component alone. A game does this on the tick it saves
    /// and on the tick it loads, after every other body is where the save says.
    pub fn rebuild(self: *Body, world: *physics.World, keeper: *const Keeper) Error!void {
        self.remove(world);
        const rules = self.records.rules orelse return;
        if (!sound(keeper)) return error.InvalidKeeper;
        // It is stood along its up far above everything and then put down, since a turn on the spot
        // could be refused where the keeper had been standing perfectly well.
        const aloft: Vec3 = .init(0, physics.max_coordinate * 0.9, 0);
        self.handle = world.addCharacter(self.gpa, rules.character, aloft, 0) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidKeeper,
        };
        errdefer self.remove(world);
        _ = world.setCharacterUp(self.handle, keeper.up) catch return error.InvalidKeeper;
        _ = world.setCharacterFeet(self.gpa, self.handle, keeper.feet) catch return error.InvalidKeeper;
        // A move by nothing asks what it stands on, and owes that ground no carry.
        _ = world.moveCharacter(self.gpa, self.handle, .zero, &.{}) catch return error.InvalidKeeper;
    }

    /// One fixed tick. `use` is taken by a ladder in reach first and then by the rope; a game that
    /// has spent the press on something else clears it from the intent.
    pub fn step(self: *Body, world: *physics.World, keeper: *Keeper, around: Around, intent: Intent, events: *Events, dt: f32) !void {
        const rules = self.records.rules orelse return;
        if (world.character(self.handle) == null) try self.rebuild(world, keeper);
        var t: Tick = .{
            .body = self,
            .world = world,
            .keeper = keeper,
            .rules = rules,
            .around = around,
            .intent = intent,
            .events = events,
            .dt = dt,
            .solid = self.solid(world),
        };
        t.look();
        const mode = std.enums.fromInt(Mode, keeper.mode) orelse .free;
        switch (mode) {
            .free, .push => t.walk(),
            .ladder => t.ladder(),
            .hang => t.hang(),
            .pull_up => t.pullUp(),
            .ring => t.ring(),
        }
    }
};

fn sound(k: *const Keeper) bool {
    inline for (.{ k.feet, k.velocity, k.up, k.hold_at, k.hold_normal }) |v| if (!v.isFinite()) return false;
    inline for (.{ k.yaw, k.look_yaw, k.look_pitch, k.along, k.stride }) |v| if (!std.math.isFinite(v)) return false;
    return true;
}

const Tick = struct {
    body: *Body,
    world: *physics.World,
    keeper: *Keeper,
    rules: records.Rules,
    around: Around,
    intent: Intent,
    events: *Events,
    dt: f32,
    solid: physics.BodyHandle,

    // -- shared -------------------------------------------------------------------------

    fn look(t: *Tick) void {
        const k = t.keeper;
        if (std.math.isFinite(t.intent.look_yaw)) k.look_yaw = climb.wrap(k.look_yaw + t.intent.look_yaw);
        const limits: [2]f32 = if (t.body.records.camera) |c| .{ c.pitch_min, c.pitch_max } else .{ -1.4, 1.4 };
        if (std.math.isFinite(t.intent.look_pitch)) k.look_pitch = std.math.clamp(k.look_pitch + t.intent.look_pitch, limits[0], limits[1]);
    }

    /// The stick in the world, level to the keeper's up, no longer than 1.
    fn stick(t: *Tick) Vec3 {
        const m = t.intent.move;
        const length = m.length();
        if (!(length > 0) or !std.math.isFinite(length)) return .zero;
        const by = if (length > 1) m.scale(1 / length) else m;
        return climb.frame(t.keeper.up, t.keeper.look_yaw).rotate(.init(by.x, 0, -by.y));
    }

    fn enter(t: *Tick, mode: Mode) void {
        t.keeper.mode = @intFromEnum(mode);
        t.keeper.mode_ticks = 0;
    }
    fn is(t: *Tick, mode: Mode) bool {
        return t.keeper.mode == @intFromEnum(mode);
    }
    fn say(t: *Tick, kind: Event.Kind, position: Vec3) void {
        t.events.add(.{ .kind = kind, .position = position, .surface = t.keeper.surface });
    }

    /// What every hold is: still, off the ground, and out of gravity's reach.
    fn held(t: *Tick) void {
        const k = t.keeper;
        k.velocity = .zero;
        k.grounded = false;
        k.air_ticks = 0;
        k.surface = .none;
    }
    fn free(t: *Tick) void {
        const k = t.keeper;
        t.enter(.free);
        k.hold = .none;
        k.hold_at = .zero;
        k.hold_normal = .zero;
        k.along = 0;
        k.stride = 0;
    }
    /// Lets go, to fall. Nothing is caught again until the feet are down, but by `use`.
    fn letGo(t: *Tick) void {
        t.say(.let_go, t.keeper.hold_at);
        t.free();
        t.keeper.velocity = .zero;
        t.keeper.let_go = true;
    }
    /// Jumps from a hold, away from the wall it is on.
    fn jumpOff(t: *Tick, away: Vec3) void {
        const k = t.keeper;
        t.free();
        k.velocity = away.scale(t.rules.walk_speed).add(.init(0, t.rules.jump_speed, 0));
        t.say(.jump, k.feet);
    }

    /// The controller's move, no longer than it takes. At the end of the world nothing moves.
    fn move(t: *Tick, by_in: Vec3, hits: []physics.Hit, options: physics.CharacterOptions) physics.CharacterMove {
        const most = t.rules.character.max_move * 0.999;
        const length = by_in.length();
        const by = if (length > most) by_in.scale(most / length) else by_in;
        const nothing: physics.CharacterMove = .{ .feet = t.keeper.feet };
        const m = (physics.character.moveWith(t.world, t.body.handle, by, hits, options) catch return nothing) orelse return nothing;
        t.keeper.feet = m.feet;
        t.keeper.yaw = climb.wrap(t.keeper.yaw + m.carried_yaw);
        return m;
    }
    /// Toward `target` by at most `most`. Answers how much of it was made, 1 when already there.
    fn approach(t: *Tick, target: Vec3, most: f32) f32 {
        const from = t.keeper.feet;
        const whole = target.sub(from);
        const length = whole.length();
        if (length < 1e-6) return 1;
        const asked = @min(length, most);
        _ = t.move(whole.scale(asked / length), &.{}, .{ .push = false });
        return t.keeper.feet.sub(from).dot(whole) / (length * asked);
    }

    fn face(t: *Tick, direction: Vec3) void {
        const k = t.keeper;
        k.yaw = climb.turned(k.yaw, climb.yawOf(k.up, direction), t.rules.turn_rate * t.dt);
    }

    // -- on the ground and in the air ---------------------------------------------------

    fn walk(t: *Tick) void {
        const k = t.keeper;
        const wish = t.stick();
        if (k.carrying == 0 and k.up.eql(.up) and t.takeHold(wish)) return;
        if (t.intent.use and t.around.rope != null and k.grounded and k.carrying == 0) {
            const rope = t.around.rope.?;
            t.enter(.ring);
            k.hold_at = rope;
            const away = climb.flat(k.feet.sub(rope), .up);
            k.hold_normal = if (away.lengthSquared() > 1e-8) away.normalize() else climb.heading(k.yaw).neg();
            return t.ring();
        }
        t.stride(wish);
    }

    fn stride(t: *Tick, wish_in: Vec3) void {
        const k = t.keeper;
        const rules = t.rules;
        // Off the ground for an instant over a bend in a holding wall is still on the wall.
        const attached = k.grounded or t.wallBelow() != null;
        const along: Vec3 = if (attached) k.up else .up;
        const wish = climb.flat(wish_in, along);
        const wishing = wish.lengthSquared() > 1e-6;
        const underfoot = t.body.records.surface(k.surface);

        var speed = if (k.carrying != 0) rules.carry_speed else if (t.intent.run) rules.run_speed else rules.walk_speed;
        if (t.is(.push)) speed = @min(speed, rules.push_speed);
        if (attached) speed *= underfoot.speed;
        var level = climb.flat(k.velocity, along);
        var rise = k.velocity.dot(along);
        // In the air an idle stick changes nothing: a jump keeps its run.
        if (attached or wishing) {
            const most = t.dt * if (attached) rules.accelerate * underfoot.grip else rules.air_accelerate;
            const short = wish.scale(speed).sub(level);
            const length = short.length();
            level = if (length <= most) wish.scale(speed) else level.add(short.scale(most / length));
        }
        if (t.intent.jump and k.grounded and k.carrying == 0) {
            rise = rules.jump_speed;
            t.say(.jump, k.feet);
        }
        rise -= rules.gravity * t.dt;
        // The fall is cut to what a move may be, and the level part kept.
        const limit = rules.character.max_move * 0.99 / t.dt;
        rise = std.math.clamp(rise, -@sqrt(@max(0, limit * limit - level.lengthSquared())), limit);

        const from = k.feet;
        var hits: [8]physics.Hit = undefined;
        const pushes = k.carrying == 0 and !t.intent.drop;
        const m = t.move(level.add(along.scale(rise)).scale(t.dt), &hits, .{ .push = pushes });

        const pushing = pushes and wishing and m.grounded and if (m.pushed) |p| !t.around.block.isNone() and p.body.eql(t.around.block) else false;
        if (m.walls > 0 and m.pushed == null and m.stepped == 0) {
            // A wall takes the speed that went into it.
            const made = climb.flat(m.feet.sub(from).sub(m.carried).scale(1 / t.dt), along);
            if (made.lengthSquared() < level.lengthSquared()) level = made;
        }
        if (m.ceiling and rise > 0) rise = 0;
        if (m.stuck) {
            level = .zero;
            rise = 0;
        }
        // A rising capsule can probe a lip for an instant. That is not a landing.
        const down = m.grounded and rise <= 0;
        const landed = down and !k.grounded and rise < -rules.jump_speed * 0.25;
        k.surface = if (down) m.ground.?.surface else .none;
        if (landed) t.say(.land, k.feet);
        if (down) {
            rise = 0;
            k.let_go = false;
        }
        k.air_ticks = if (down) 0 else k.air_ticks +| 1;
        k.grounded = down;
        k.velocity = level.add(along.scale(rise));

        if (pushing) {
            if (t.is(.push)) k.mode_ticks +|= 1 else {
                t.enter(.push);
                k.stride = 0;
            }
            for (hits[0..m.hit_count]) |h| if (h.body.eql(t.around.block)) {
                const out = climb.flat(h.normal, .up);
                if (out.lengthSquared() < 1e-8) continue;
                k.hold_normal = out.normalize();
                break;
            };
            k.hold_at = k.feet.sub(k.hold_normal.scale(rules.character.radius)).add(.init(0, rules.character.height * 0.6, 0));
            k.stride += m.pushed.?.distance;
            if (k.stride >= rules.stride) {
                k.stride = 0;
                t.say(.scrape, k.hold_at);
            }
        } else {
            if (t.is(.push)) t.free();
            if (k.grounded) k.stride += climb.flat(m.feet.sub(from).sub(m.carried), k.up).length();
            if (k.stride >= rules.stride) {
                k.stride = 0;
                t.say(.step, k.feet);
            }
        }
        if (wishing and !t.is(.ring)) t.face(wish);
        t.lean(m);
    }

    /// Turns the keeper's up toward a holding wall's normal, or back to +Y, a bounded angle (§4).
    fn lean(t: *Tick, m: physics.CharacterMove) void {
        const k = t.keeper;
        const target: Vec3 = if (k.grounded)
            (if (t.body.records.surface(k.surface).holds) m.ground.?.surface_normal else .up)
        else
            t.wallBelow() orelse .up;
        if (k.up.eql(target)) return;
        const across = k.up.cross(target);
        const sine = across.length();
        const angle: f32 = @floatCast(core.math.trig.atan2(sine, k.up.dot(target)));
        const most = t.rules.up_rate * t.dt;
        // Straight over has no one way round: go by the way the stick steers from.
        const axis = if (sine > 1e-6) across.scale(1 / sine) else climb.frame(k.up, k.look_yaw).rotate(.right);
        const by = @min(angle, most);
        const sc = core.math.trig.sinCos(@as(f64, by) * 0.5);
        const half: f32 = @floatCast(sc[0]);
        const turn: core.math.Quat = .{ .x = axis.x * half, .y = axis.y * half, .z = axis.z * half, .w = @floatCast(sc[1]) };
        const next = if (angle <= most) target else turn.rotate(k.up).normalize();
        // Blocked for now: the keeper stays as they are, and the next tick asks from where it is then.
        const done = t.world.setCharacterUp(t.body.handle, next) catch return;
        if (!done) return;
        const c = t.world.character(t.body.handle).?;
        k.up = c.up;
        k.feet = t.world.body(c.body).?.pose.position.sub(c.up.scale(c.config.height * 0.5));
        k.velocity = turn.rotate(k.velocity);
    }

    /// The normal of a holding wall just under a leaning keeper that is not leaving it.
    fn wallBelow(t: *Tick) ?Vec3 {
        const k = t.keeper;
        if (k.up.eql(.up) or k.velocity.dot(k.up) > 0) return null;
        const c = t.rules.character;
        const hit = climb.feel(t.world, k.feet.add(k.up.scale(c.radius)), k.up.neg(), c.radius + c.step_height, t.solid) orelse return null;
        if (hit.started_inside or hit.surface_normal.dot(k.up) < @cos(c.max_slope)) return null;
        return if (t.body.records.surface(hit.surface).holds) hit.surface_normal else null;
    }

    // -- taking hold --------------------------------------------------------------------

    /// A ladder used or walked into, or an edge caught in the air. True once this tick is spent.
    fn takeHold(t: *Tick, wish: Vec3) bool {
        const k = t.keeper;
        const all = t.body.records.ladders[0..t.body.records.ladder_count];
        const strong = wish.length() > 0.3;
        const free_to = !k.let_go or t.intent.use;
        const found: ?records.Ladder = if (t.intent.use)
            climb.ladderInReach(all, t.rules, k.feet)
        else if (strong and !k.let_go and !t.intent.jump and !t.intent.drop)
            climb.ladderWalkedInto(all, t.rules, k.feet, wish.normalize())
        else
            null;
        if (found) |l| {
            t.free();
            t.enter(.ladder);
            t.held();
            k.let_go = false;
            k.hold = l.id;
            k.hold_at = l.foot;
            k.hold_normal = climb.heading(l.facing).neg();
            k.along = std.math.clamp(k.feet.y - l.foot.y, 0, l.height);
            t.say(.grab, k.feet);
            t.ladder();
            return true;
        }
        if (k.grounded or !strong or !free_to or t.intent.drop) return false;
        const ledge = climb.findLedge(t.world, t.solid, t.around.block, t.rules, k.feet, wish.normalize()) orelse return false;
        if (ledge.stand == null) return false;
        t.free();
        t.held();
        k.let_go = false;
        k.hold_at = ledge.edge;
        k.hold_normal = ledge.normal;
        t.say(.grab, ledge.edge);
        // Too low to hang from, as from the top of the block: straight up and over.
        if (climb.fits(t.world, t.solid, t.rules.character, climb.hangFeet(t.rules, ledge.edge, ledge.normal))) {
            t.enter(.hang);
            t.hang();
        } else t.startPullUp();
        return true;
    }

    // -- ladders ------------------------------------------------------------------------

    fn ladder(t: *Tick) void {
        const k = t.keeper;
        const l = t.body.records.ladder(k.hold) orelse return t.letGo();
        if (t.intent.drop or k.carrying != 0) return t.letGo();
        if (t.intent.jump) return t.jumpOff(k.hold_normal);
        t.held();
        k.mode_ticks +|= 1;
        t.face(climb.heading(l.facing));
        const line = climb.ladderLine(l);
        const off = climb.flat(line.sub(k.feet), .up);
        if (off.length() > climb.clearance) {
            // First onto the line, and only then along it. What stands in the way ends it. A hair
            // upward, since the controller snaps a level move down over the edge of a floor.
            if (t.approach(k.feet.add(off).add(.init(0, physics.contact_skin * 0.1, 0)), t.rules.walk_speed * t.dt) < 0.1) t.letGo();
            return;
        }
        const before = k.feet.y - l.foot.y;
        const pull = if (std.math.isFinite(t.intent.move.y)) std.math.clamp(t.intent.move.y, -1, 1) else 0;
        const along = std.math.clamp(before + pull * t.rules.climb_speed * t.dt, 0, l.height);
        const m = t.move(off.add(.init(0, along - before, 0)), &.{}, .{ .push = false });
        k.along = k.feet.y - l.foot.y;
        if (@floor(before / l.rung) != @floor(k.along / l.rung)) t.say(.rung, k.feet);
        if (pull > 0 and k.along >= l.height - climb.clearance) {
            const top = climb.ladderTop(t.world, t.solid, t.rules, l) orelse return;
            t.free();
            k.hold_at = top.edge;
            k.hold_normal = top.normal;
            t.startPullUp();
        } else if (pull < 0 and m.grounded and k.along < l.height * 0.5) {
            t.free();
            k.grounded = true;
            k.surface = m.ground.?.surface;
        }
    }

    // -- ledges -------------------------------------------------------------------------

    fn hang(t: *Tick) void {
        const k = t.keeper;
        const rules = t.rules;
        if (t.intent.drop or k.carrying != 0) return t.letGo();
        const wish = t.stick();
        const into = k.hold_normal.neg();
        const inward = wish.dot(into);
        if (t.intent.jump and inward < -0.5) return t.jumpOff(k.hold_normal);
        // Asked for again each tick, since the block may have been taken from under the hands.
        const here = climb.findLedge(t.world, t.solid, t.around.block, rules, climb.hangFeet(rules, k.hold_at, k.hold_normal), into) orelse return t.letGo();
        k.hold_at = here.edge;
        k.hold_normal = here.normal;
        t.held();
        k.mode_ticks +|= 1;
        const from = k.hold_at;
        // A stick still held from the jump that caught the edge pulls up too, but not at once.
        const held_long = @as(f32, @floatFromInt(k.mode_ticks)) * t.dt >= rules.pull_up_seconds;
        if (here.stand != null and (t.intent.jump or (inward > 0.5 and held_long))) return t.startPullUp();
        const right = climb.rightOf(into);
        const side = wish.dot(right);
        if (@abs(side) > 0.3) {
            // Along while the edge lasts under the leading hand, at the same height.
            const by = right.scale(side * rules.shimmy_speed * t.dt);
            const hand = right.scale(std.math.sign(side) * rules.character.radius * hand_ahead);
            const base = climb.hangFeet(rules, k.hold_at, k.hold_normal);
            if (climb.findLedge(t.world, t.solid, t.around.block, rules, base.add(by).add(hand), into)) |leading| {
                if (climb.findLedge(t.world, t.solid, t.around.block, rules, base.add(by), into)) |next| {
                    const level = @abs(next.edge.y - k.hold_at.y) < climb.clearance and @abs(leading.edge.y - k.hold_at.y) < climb.clearance;
                    if (level and climb.fits(t.world, t.solid, rules.character, climb.hangFeet(rules, next.edge, next.normal))) {
                        k.stride += next.edge.sub(from).length();
                        k.hold_at = next.edge;
                        k.hold_normal = next.normal;
                        // Said, not used: which way the hands go, for whoever draws them.
                        k.velocity = next.edge.sub(from).scale(1 / t.dt);
                        if (k.stride >= rules.stride * 0.5) {
                            k.stride = 0;
                            t.say(.grab, k.hold_at);
                        }
                    }
                }
            }
        }
        t.face(k.hold_normal.neg());
        const target = climb.hangFeet(rules, k.hold_at, k.hold_normal);
        const made = t.approach(target, rules.run_speed * t.dt);
        if (made < 0.1 and target.sub(k.feet).length() > rules.character.radius) t.letGo();
    }

    fn startPullUp(t: *Tick) void {
        t.enter(.pull_up);
        t.held();
        t.say(.pull_up, t.keeper.hold_at);
        t.pullUp();
    }

    /// Up, and then forward, each through the controller, so it cannot end inside a wall.
    fn pullUp(t: *Tick) void {
        const k = t.keeper;
        const c = t.rules.character;
        if (t.intent.drop or k.carrying != 0) return t.letGo();
        t.held();
        k.mode_ticks +|= 1;
        if (@as(f32, @floatFromInt(k.mode_ticks)) * t.dt > 3 * t.rules.pull_up_seconds) return t.letGo();
        const into = k.hold_normal.neg();
        t.face(into);
        const most = (c.height + 2 * c.radius) / t.rules.pull_up_seconds * t.dt;
        const low = k.hold_at.y + climb.clearance - k.feet.y;
        if (low > 1e-4) {
            if (t.approach(k.feet.add(.init(0, low, 0)), most) < 0.1) t.letGo();
            return;
        }
        const short = c.radius - k.feet.sub(k.hold_at).dot(into);
        const made = if (short > 1e-4) t.approach(k.feet.add(into.scale(short)), most) else 1;
        const over = k.feet.sub(k.hold_at).dot(into);
        if (over >= c.radius - 1e-3) return t.free();
        // A shallow shelf's own wall ends it early, with the feet over the edge.
        if (made < 0.1) return if (over > 0) t.free() else t.letGo();
    }

    // -- the rope -----------------------------------------------------------------------

    fn ring(t: *Tick) void {
        const k = t.keeper;
        const rope = t.around.rope;
        if (!t.around.can_ring or rope == null or !k.grounded or k.carrying != 0 or t.intent.drop or t.intent.jump or t.stick().length() > 0.3) {
            t.free();
            return t.stride(t.stick());
        }
        k.hold_at = rope.?;
        t.face(k.hold_normal.neg());
        // Up to the rope first, or as near as anything in the way lets them. The hauling, which
        // `mode_ticks` counts, begins there.
        const short = climb.flat(k.hold_at.sub(k.feet), .up).add(k.hold_normal.scale(t.rules.character.radius * rope_reach));
        if (k.mode_ticks == 0 and short.length() > 0.03) {
            const wish = short.scale(6 / t.rules.walk_speed);
            t.stride(if (wish.length() > 1) wish.normalize() else wish);
            if (!k.grounded) return t.free();
            if (k.velocity.length() > 0.05) return;
        } else t.stride(.zero);
        const haul: u32 = @intFromFloat(@max(1, @round(haul_seconds / t.dt)));
        if (k.mode_ticks % haul == 0) t.say(.haul, k.hold_at);
        k.mode_ticks +|= 1;
        if (!k.grounded) t.free();
    }
};
