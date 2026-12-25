//! What the game's records say, read once and bounded (`docs/design/second3d.md` §3.4).
//!
//! Every record of a kind is used, in ascending order of its content ID, so a mod may add one and a
//! slot means the same thing in every run with the same content. A record that is wrong is left
//! out with a log line, and the game says what it cannot do without it.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");

const Vec3 = core.math.Vec3;
const ContentId = core.ContentId;
const Fields = data.fpk.Fields;
const log = core.log.scoped(.belfry);

pub const Invalid = error{InvalidRecord};

pub const max_collision = 8;
pub const max_weights = 16;
pub const max_blocks = 8;
pub const max_lifts = 4;
pub const max_sextons = 16;
pub const max_crabs = 32;
pub const max_ladders = 32;
/// Points in one record's list: waypoints, levers, a hoist's places, a tide's stages.
pub const max_points = 32;
pub const max_stops = 16;

pub fn List(comptime T: type, comptime max: usize) type {
    return struct {
        items: [max]T = undefined,
        len: usize = 0,
        pub fn slice(self: *const @This()) []const T {
            return self.items[0..self.len];
        }
        pub fn push(self: *@This(), item: T) Invalid!void {
            if (self.len == max) return error.InvalidRecord;
            self.items[self.len] = item;
            self.len += 1;
        }
    };
}
pub const Points = List(Vec3, max_points);

/// The fields of `belfry:rules` a tick reads outside the body, which reads its own.
pub const Rules = struct {
    pub const schema = "belfry:rules";
    spawn: Vec3,
    spawn_yaw: f32,
    radius: f32,
    height: f32,
    max_slope: f32,
    step_height: f32,
    snap_distance: f32,
    gravity: f32,
    turn_rate: f32,
    reach: f32,
    ring_seconds: f32,
    head_height: f32,
    collision: List(ContentId, max_collision),
    navigation: ContentId,
    seed: u64,

    fn read(r: Reader) !Rules {
        var out: Rules = .{
            .spawn = try r.point("spawn"),
            .spawn_yaw = try r.angle("spawn_yaw"),
            .radius = try r.float("radius", 0.05, 2),
            .height = try r.float("height", 0.2, 5),
            .max_slope = try r.float("max_slope", 0.01, 1.5),
            .step_height = try r.float("step_height", 0, 2),
            .snap_distance = try r.float("snap_distance", 0, 2),
            .gravity = try r.float("gravity", 0.01, 100),
            .turn_rate = try r.float("turn_rate", 0.01, 100),
            .reach = try r.float("reach", 0.1, 10),
            .ring_seconds = try r.float("ring_seconds", 0, 120),
            .head_height = try r.float("head_height", 0, 5),
            .collision = .{},
            .navigation = try r.optionalId("navigation"),
            .seed = std.math.cast(u64, (try r.fields.intAt(try r.index("seed"))) orelse return error.InvalidRecord) orelse return error.InvalidRecord,
        };
        const list = (try r.fields.listAt(try r.index("collision"))) orelse return error.InvalidRecord;
        if (list.len == 0) return error.InvalidRecord;
        for (0..list.len) |i| {
            const id = (try list.idAt(@intCast(i))) orelse return error.InvalidRecord;
            if (id.isNone()) return error.InvalidRecord;
            for (out.collision.slice()) |other| if (other.eql(id)) return error.InvalidRecord;
            try out.collision.push(id);
        }
        const body: physics.CharacterConfig = .{ .radius = out.radius, .height = out.height, .max_slope = out.max_slope, .step_height = out.step_height, .snap_distance = out.snap_distance, .max_move = 1 };
        if (!body.valid()) return error.InvalidRecord;
        return out;
    }
};

pub const Weight = struct {
    pub const schema = "belfry:weight";
    id: ContentId = .none,
    model: ContentId,
    position: Vec3,
    yaw: f32,
    radius: f32,
    height: f32,

    fn read(r: Reader) !Weight {
        return .{
            .model = try r.requiredId("model"),
            .position = try r.point("position"),
            .yaw = try r.angle("yaw"),
            .radius = try r.float("radius", 0.01, 2),
            .height = try r.float("height", 0.01, 4),
        };
    }
};

pub const Hoist = struct {
    pub const schema = "belfry:hoist";
    id: ContentId = .none,
    model: ContentId,
    position: Vec3,
    places: Points,
    rope: Vec3,

    fn read(r: Reader) !Hoist {
        const out: Hoist = .{ .model = try r.requiredId("model"), .position = try r.point("position"), .places = try r.points("places"), .rope = try r.point("rope") };
        if (out.places.len == 0) return error.InvalidRecord;
        return out;
    }

    /// Where the weight in `slot` hangs. A mod's extra weights share the places again.
    pub fn place(self: *const Hoist, slot: usize) Vec3 {
        return self.position.add(self.places.items[slot % self.places.len]);
    }
};

pub const Block = struct {
    pub const schema = "belfry:block";
    id: ContentId = .none,
    model: ContentId,
    position: Vec3,
    half_extents: Vec3,

    fn read(r: Reader) !Block {
        return .{ .model = try r.requiredId("model"), .position = try r.point("position"), .half_extents = try r.extents("half_extents") };
    }
};

pub const Lift = struct {
    pub const schema = "belfry:lift";
    id: ContentId = .none,
    model: ContentId,
    position: Vec3,
    half_extents: Vec3,
    rise: f32,
    speed: f32,
    accelerate: f32,
    levers: Points,
    counterweight_model: ContentId,
    counterweight: ?Vec3,
    /// Heights above its lowest place, ascending, and never none.
    stops: List(f32, max_stops),

    fn read(r: Reader) !Lift {
        var out: Lift = .{
            .model = try r.requiredId("model"),
            .position = try r.point("position"),
            .half_extents = try r.extents("half_extents"),
            .rise = try r.float("rise", 0.01, 1000),
            .speed = try r.float("speed", 0.01, 20),
            .accelerate = try r.float("accelerate", 0.01, 100),
            .levers = try r.points("levers"),
            .counterweight_model = try r.optionalId("counterweight_model"),
            .counterweight = if (r.fields.present(try r.index("counterweight"))) try r.point("counterweight") else null,
            .stops = .{},
        };
        if (try r.fields.listAt(try r.index("stops"))) |list| for (0..list.len) |i| {
            const at: f32 = @floatCast((try list.floatAt(@intCast(i))) orelse return error.InvalidRecord);
            const least: f32 = if (i == 0) 0 else out.stops.items[i - 1] + 0.01;
            if (!(at >= least and at <= out.rise)) return error.InvalidRecord;
            try out.stops.push(at);
        };
        if (out.stops.len == 0) {
            try out.stops.push(0);
            try out.stops.push(out.rise);
        }
        return out;
    }
};

pub const Sexton = struct {
    pub const schema = "belfry:sexton";
    id: ContentId = .none,
    model: ContentId,
    set: ContentId,
    machine: ContentId,
    waypoints: Points,
    pause: f32,
    radius: f32,
    height: f32,
    speed: f32,
    chase_speed: f32,
    sight_range: f32,
    sight_angle: f32,
    /// The cosine of `sight_angle`, worked out once.
    sight_cosine: f32,
    /// In sight this long before a sexton that was not looking for anybody gives chase.
    notice_seconds: f32,
    lose_seconds: f32,
    catch_distance: f32,
    lamp: ContentId,
    lamp_height: f32,

    fn read(r: Reader) !Sexton {
        const angle = try r.float("sight_angle", 0, std.math.pi);
        const out: Sexton = .{
            .model = try r.requiredId("model"),
            .set = try r.requiredId("set"),
            .machine = try r.requiredId("machine"),
            .waypoints = try r.points("waypoints"),
            .pause = try r.float("pause", 0, 600),
            .radius = try r.float("radius", 0.05, 2),
            .height = try r.float("height", 0.2, 5),
            .speed = try r.float("speed", 0.01, 20),
            .chase_speed = try r.float("chase_speed", 0.01, 20),
            .sight_range = try r.float("sight_range", 0, 200),
            .sight_angle = angle,
            .sight_cosine = @floatCast(core.math.trig.sinCos(angle)[1]),
            .notice_seconds = try r.float("notice_seconds", 0, 60),
            .lose_seconds = try r.float("lose_seconds", 0, 600),
            .catch_distance = try r.float("catch_distance", 0, 10),
            .lamp = try r.optionalId("lamp"),
            .lamp_height = try r.float("lamp_height", 0, 10),
        };
        if (out.waypoints.len == 0 or out.height < 2 * out.radius) return error.InvalidRecord;
        return out;
    }
};

pub const Crab = struct {
    pub const schema = "belfry:crab";
    id: ContentId = .none,
    model: ContentId,
    position: Vec3,
    roam: f32,
    speed: f32,
    scatter_speed: f32,
    scare_distance: f32,

    fn read(r: Reader) !Crab {
        return .{
            .model = try r.requiredId("model"),
            .position = try r.point("position"),
            .roam = try r.float("roam", 0.01, 100),
            .speed = try r.float("speed", 0.01, 20),
            .scatter_speed = try r.float("scatter_speed", 0.01, 20),
            .scare_distance = try r.float("scare_distance", 0, 100),
        };
    }
};

/// Only what a save and a script need: the body reads the rest.
pub const Ladder = struct {
    pub const schema = "belfry:ladder";
    id: ContentId = .none,
    foot: Vec3,
    height: f32,

    fn read(r: Reader) !Ladder {
        return .{ .foot = try r.point("foot"), .height = try r.float("height", 0.01, 1000) };
    }
};

pub const Stage = struct { at: f32, level: f32, seconds: f32 };

pub const Tide = struct {
    pub const schema = "belfry:tide";
    id: ContentId = .none,
    start: f32,
    stages: List(Stage, max_points),

    fn read(r: Reader) !Tide {
        var out: Tide = .{ .start = try r.float("start", -1000, 1000), .stages = .{} };
        const list = (try r.fields.listAt(try r.index("stages"))) orelse return error.InvalidRecord;
        var last: f32 = 0;
        for (0..list.len) |i| {
            const stage: Reader = .{ .fields = (try list.nestedAt(@intCast(i))) orelse return error.InvalidRecord };
            const at = try stage.float("at", 0, 1e6);
            if (at < last) return error.InvalidRecord;
            last = at;
            try out.stages.push(.{ .at = at, .level = try stage.float("level", -1000, 1000), .seconds = try stage.float("seconds", 0, 1e6) });
        }
        return out;
    }
};

pub const rules_id = ContentId.fromString("belfry:rules.main");
pub const hoist_id = ContentId.fromString("belfry:hoist.main");
pub const tide_id = ContentId.fromString("belfry:tide.main");

/// A copy of everything the game needs, borrowing nothing from the store.
pub const Records = struct {
    rules: ?Rules = null,
    hoist: ?Hoist = null,
    tide: ?Tide = null,
    weights: List(Weight, max_weights) = .{},
    blocks: List(Block, max_blocks) = .{},
    lifts: List(Lift, max_lifts) = .{},
    sextons: List(Sexton, max_sextons) = .{},
    crabs: List(Crab, max_crabs) = .{},
    ladders: List(Ladder, max_ladders) = .{},

    pub fn read(store: *const data.Store) Records {
        var out: Records = .{};
        out.rules = readOne(Rules, store, rules_id);
        if (out.rules == null) log.warn("no usable 'belfry:rules.main'; there is no game", .{});
        // By its own name, so that a mod's second one cannot take its place by where it sorts.
        out.hoist = readOne(Hoist, store, hoist_id);
        if (out.hoist) |*h| h.id = hoist_id else log.warn("no usable 'belfry:hoist.main'; the bell cannot be rung", .{});
        out.tide = readOne(Tide, store, tide_id);
        if (out.tide) |*t| t.id = tide_id else log.warn("no usable 'belfry:tide.main'; the sea stays away", .{});
        readAll(Weight, store, &out.weights);
        readAll(Block, store, &out.blocks);
        readAll(Lift, store, &out.lifts);
        readAll(Sexton, store, &out.sextons);
        readAll(Crab, store, &out.crabs);
        readAll(Ladder, store, &out.ladders);
        if (out.hoist) |*h| if (out.weights.len > h.places.len) log.warn("{d} weights share the hoist's {d} places", .{ out.weights.len, h.places.len });
        return out;
    }

    pub fn hasLadder(self: *const Records, id: ContentId) bool {
        for (self.ladders.slice()) |l| if (l.id.eql(id)) return true;
        return false;
    }
};

fn readOne(comptime T: type, store: *const data.Store, id: ContentId) ?T {
    const record = store.lookup(id) orelse return null;
    if (!record.schema.id.eql(data.SchemaId.fromStringUnchecked(T.schema))) {
        log.warn("{f} is not a '{s}'", .{ id, T.schema });
        return null;
    }
    return T.read(.{ .fields = record.fields }) catch |err| {
        log.warn("'{s}' {f} refused ({t})", .{ T.schema, id, err });
        return null;
    };
}

/// Every record of `T`'s schema that reads, by ascending ID. Above the bound the lowest are kept, so
/// which survive never depends on the order the store walks them in.
fn readAll(comptime T: type, store: *const data.Store, out: anytype) void {
    var it = store.iterate(data.SchemaId.fromStringUnchecked(T.schema));
    var dropped: usize = 0;
    while (it.next()) |record| {
        var item = T.read(.{ .fields = record.fields }) catch |err| {
            log.warn("'{s}' {f} omitted ({t})", .{ T.schema, record.id, err });
            continue;
        };
        item.id = record.id;
        var at = out.len;
        while (at > 0 and item.id.hash < out.items[at - 1].id.hash) at -= 1;
        if (out.len == out.items.len) dropped += 1 else out.len += 1;
        if (at == out.items.len) continue;
        var i = out.len - 1;
        while (i > at) : (i -= 1) out.items[i] = out.items[i - 1];
        out.items[at] = item;
    }
    if (dropped != 0) log.warn("{d} '{s}' record(s) above the bound of {d} are ignored", .{ dropped, T.schema, out.items.len });
}

/// Named fields of one record, each checked as it is read.
const Reader = struct {
    fields: Fields,

    fn index(self: Reader, name: []const u8) Invalid!u32 {
        for (self.fields.fields, 0..) |field, i| if (std.mem.eql(u8, field.name, name)) return @intCast(i);
        return error.InvalidRecord;
    }
    fn float(self: Reader, name: []const u8, min: f32, max: f32) !f32 {
        const value = (try self.fields.floatAt(try self.index(name))) orelse return error.InvalidRecord;
        const v: f32 = @floatCast(value);
        // NaN fails both comparisons' complements, so it is asked for by name.
        if (!std.math.isFinite(v) or v < min or v > max) return error.InvalidRecord;
        return v;
    }
    fn angle(self: Reader, name: []const u8) !f32 {
        return self.float(name, -2 * std.math.pi, 2 * std.math.pi);
    }
    fn requiredId(self: Reader, name: []const u8) !ContentId {
        const id = try self.optionalId(name);
        return if (id.isNone()) error.InvalidRecord else id;
    }
    fn optionalId(self: Reader, name: []const u8) !ContentId {
        return (try self.fields.idAt(try self.index(name))) orelse .none;
    }
    fn xyz(fields: Fields) !Vec3 {
        const r: Reader = .{ .fields = fields };
        const far = 100_000;
        const p: Vec3 = .init(try r.float("x", -far, far), try r.float("y", -far, far), try r.float("z", -far, far));
        if (!physics.shape.positionValid(p)) return error.InvalidRecord;
        return p;
    }
    fn point(self: Reader, name: []const u8) !Vec3 {
        return xyz((try self.fields.nestedAt(try self.index(name))) orelse return error.InvalidRecord);
    }
    fn extents(self: Reader, name: []const u8) !Vec3 {
        const p = try self.point(name);
        if (@min(p.x, @min(p.y, p.z)) < 0.01 or @max(p.x, @max(p.y, p.z)) > 100) return error.InvalidRecord;
        return p;
    }
    fn points(self: Reader, name: []const u8) !Points {
        const list = (try self.fields.listAt(try self.index(name))) orelse return error.InvalidRecord;
        var out: Points = .{};
        for (0..list.len) |i| try out.push(try xyz((try list.nestedAt(@intCast(i))) orelse return error.InvalidRecord));
        return out;
    }
};
