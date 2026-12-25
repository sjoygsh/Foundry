//! Bounded reads of the records the body and the camera go by: `belfry:rules`' body fields,
//! `belfry:surface`, `belfry:ladder` and `belfry:camera` (`docs/design/second3d.md` §3.4).
//! Content is untrusted, so a record that is wrong is refused whole with a log line.
const std = @import("std");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const Vec3 = core.math.Vec3;
const Fields = data.fpk.Fields;
const log = core.log.scoped(.belfry);

pub const Invalid = error{InvalidRecord};

pub const rules_id = core.ContentId.fromString("belfry:rules.main");
pub const camera_id = core.ContentId.fromString("belfry:camera.main");
const rules_schema = data.SchemaId.fromStringUnchecked("belfry:rules");
const surface_schema = data.SchemaId.fromStringUnchecked("belfry:surface");
const ladder_schema = data.SchemaId.fromStringUnchecked("belfry:ladder");
const camera_schema = data.SchemaId.fromStringUnchecked("belfry:camera");

/// The body's part of `belfry:rules`.
pub const Rules = struct {
    spawn: Vec3,
    spawn_yaw: f32,
    character: physics.CharacterConfig,
    walk_speed: f32,
    run_speed: f32,
    carry_speed: f32,
    gravity: f32,
    jump_speed: f32,
    accelerate: f32,
    air_accelerate: f32,
    turn_rate: f32,
    up_rate: f32,
    climb_speed: f32,
    shimmy_speed: f32,
    pull_up_seconds: f32,
    ledge_reach: f32,
    push_speed: f32,
    reach: f32,
    ring_seconds: f32,
    stride: f32,

    pub fn read(fields: Fields, dt: f32) Invalid!Rules {
        if (!std.math.isFinite(dt) or dt <= 0 or dt > 1) return error.InvalidRecord;
        const run = try bounded(fields, "run_speed", 0.01, 30);
        const out: Rules = .{
            .spawn = try point(fields, "spawn"),
            .spawn_yaw = try bounded(fields, "spawn_yaw", -2 * std.math.pi, 2 * std.math.pi),
            .character = .{
                .radius = try bounded(fields, "radius", 0.05, 2),
                .height = try bounded(fields, "height", 0.2, 10),
                .max_slope = try bounded(fields, "max_slope", 0.01, 1.5),
                .step_height = try bounded(fields, "step_height", 0, 2),
                .snap_distance = try bounded(fields, "snap_distance", 0, 2),
                .max_move = @max(1, run * dt * 4),
            },
            .walk_speed = try bounded(fields, "walk_speed", 0.01, 30),
            .run_speed = run,
            .carry_speed = try bounded(fields, "carry_speed", 0.01, 30),
            .gravity = try bounded(fields, "gravity", 0.01, 100),
            .jump_speed = try bounded(fields, "jump_speed", 0.01, 30),
            .accelerate = try bounded(fields, "accelerate", 0.01, 1000),
            .air_accelerate = try bounded(fields, "air_accelerate", 0, 1000),
            .turn_rate = try bounded(fields, "turn_rate", 0.01, 100),
            .up_rate = try bounded(fields, "up_rate", 0.01, 20),
            .climb_speed = try bounded(fields, "climb_speed", 0.01, 10),
            .shimmy_speed = try bounded(fields, "shimmy_speed", 0.01, 10),
            .pull_up_seconds = try bounded(fields, "pull_up_seconds", 0.05, 10),
            .ledge_reach = try bounded(fields, "ledge_reach", 0.01, 2),
            .push_speed = try bounded(fields, "push_speed", 0.01, 10),
            .reach = try bounded(fields, "reach", 0.05, 10),
            .ring_seconds = try bounded(fields, "ring_seconds", 0.05, 60),
            .stride = try bounded(fields, "stride", 0.05, 10),
        };
        if (!out.character.valid() or !physics.shape.positionValid(out.spawn)) return error.InvalidRecord;
        return out;
    }
};

/// What ground does to a walk. Ground that names no surface is this one.
pub const Surface = struct {
    id: core.ContentId = .none,
    speed: f32 = 1,
    grip: f32 = 1,
    holds: bool = false,

    pub fn read(id: core.ContentId, fields: Fields) Invalid!Surface {
        return .{
            .id = id,
            .speed = try bounded(fields, "speed", 0.01, 10),
            .grip = try bounded(fields, "grip", 0.001, 100),
            .holds = (fields.boolAt(try index(fields, "holds")) catch return error.InvalidRecord) orelse return error.InvalidRecord,
        };
    }
};

pub const Ladder = struct {
    id: core.ContentId = .none,
    foot: Vec3 = .zero,
    height: f32 = 0,
    facing: f32 = 0,
    rung: f32 = 0.3,
    width: f32 = 0.5,
    standoff: f32 = 0.35,

    pub fn read(id: core.ContentId, fields: Fields) Invalid!Ladder {
        const out: Ladder = .{
            .id = id,
            .foot = try point(fields, "foot"),
            .height = try bounded(fields, "height", 0.1, 200),
            .facing = try bounded(fields, "facing", -2 * std.math.pi, 2 * std.math.pi),
            .rung = try bounded(fields, "rung", 0.05, 2),
            .width = try bounded(fields, "width", 0.05, 5),
            .standoff = try bounded(fields, "standoff", 0.01, 5),
        };
        if (!physics.shape.positionValid(out.foot) or !physics.shape.positionValid(out.foot.add(.init(0, out.height + 10, 0)))) return error.InvalidRecord;
        return out;
    }
};

pub const Camera = struct {
    pivot_height: f32,
    distance: f32,
    shoulder: f32,
    radius: f32,
    nearest: f32,
    lengthen_half_life: f32,
    follow_half_life: f32,
    pitch_min: f32,
    pitch_max: f32,
    start_pitch: f32,
    fov: f32,

    pub fn read(fields: Fields) Invalid!Camera {
        // Short of straight up and down, where the view would have no heading.
        const steepest = 1.5;
        const out: Camera = .{
            .pivot_height = try bounded(fields, "pivot_height", 0, 10),
            .distance = try bounded(fields, "distance", 0.1, 50),
            .shoulder = try bounded(fields, "shoulder", -5, 5),
            .radius = try bounded(fields, "radius", 0.01, 2),
            .nearest = try bounded(fields, "nearest", 0, 50),
            .lengthen_half_life = try bounded(fields, "lengthen_half_life", 0, 10),
            .follow_half_life = try bounded(fields, "follow_half_life", 0, 10),
            .pitch_min = try bounded(fields, "pitch_min", -steepest, steepest),
            .pitch_max = try bounded(fields, "pitch_max", -steepest, steepest),
            .start_pitch = try bounded(fields, "start_pitch", -steepest, steepest),
            .fov = try bounded(fields, "fov", 0.1, 2.5),
        };
        if (out.pitch_min > out.pitch_max or out.start_pitch < out.pitch_min or out.start_pitch > out.pitch_max or out.nearest > out.distance) return error.InvalidRecord;
        return out;
    }
};

/// Everything the body reads, as values: no borrow of the store outlives a refresh.
pub const Records = struct {
    rules: ?Rules = null,
    camera: ?Camera = null,
    surfaces: [max_surfaces]Surface = @splat(.{}),
    surface_count: usize = 0,
    ladders: [max_ladders]Ladder = @splat(.{}),
    ladder_count: usize = 0,

    pub const max_surfaces = 64;
    pub const max_ladders = 32;

    pub fn read(store: *const data.Store, dt: f32) Records {
        var out: Records = .{};
        if (find(store, rules_id, rules_schema, "belfry:rules.main")) |r| out.rules = Rules.read(r.fields, dt) catch null;
        if (out.rules == null) log.warn("no usable 'belfry:rules.main'; the keeper cannot move", .{});
        if (find(store, camera_id, camera_schema, "belfry:camera.main")) |r| out.camera = Camera.read(r.fields) catch null;
        if (out.camera == null) log.warn("no usable 'belfry:camera.main'", .{});
        collect(Surface, store, surface_schema, &out.surfaces, &out.surface_count);
        collect(Ladder, store, ladder_schema, &out.ladders, &out.ladder_count);
        return out;
    }

    pub fn surface(self: *const Records, id: core.ContentId) Surface {
        for (self.surfaces[0..self.surface_count]) |s| if (s.id.eql(id)) return s;
        return .{};
    }
    pub fn ladder(self: *const Records, id: core.ContentId) ?Ladder {
        for (self.ladders[0..self.ladder_count]) |l| if (l.id.eql(id)) return l;
        return null;
    }
};

fn find(store: *const data.Store, id: core.ContentId, schema: data.SchemaId, name: []const u8) ?data.store.Record {
    const record = store.lookup(id) orelse return null;
    if (record.schema.id.eql(schema)) return record;
    log.warn("'{s}' has another record's schema", .{name});
    return null;
}

/// Every good record of one schema, by ascending content ID, whatever order packages came in.
fn collect(comptime T: type, store: *const data.Store, schema: data.SchemaId, out: []T, count: *usize) void {
    var it = store.iterate(schema);
    while (it.next()) |record| {
        const value = T.read(record.id, record.fields) catch {
            log.warn("'{s}' refused", .{record.name});
            continue;
        };
        // Insertion, so that which of too many are left out does not depend on package order.
        var at = count.*;
        while (at > 0 and out[at - 1].id.hash > value.id.hash) at -= 1;
        if (count.* == out.len) {
            log.warn("too many '{s}' records; one is left out", .{@typeName(T)});
            if (at == out.len) continue;
        } else count.* += 1;
        std.mem.copyBackwards(T, out[at + 1 .. count.*], out[at .. count.* - 1]);
        out[at] = value;
    }
}

fn index(fields: Fields, name: []const u8) Invalid!u32 {
    for (fields.fields, 0..) |field, i| if (std.mem.eql(u8, field.name, name)) return @intCast(i);
    return error.InvalidRecord;
}
fn number(fields: Fields, name: []const u8) Invalid!f32 {
    const value = (fields.floatAt(try index(fields, name)) catch return error.InvalidRecord) orelse return error.InvalidRecord;
    const v: f32 = @floatCast(value);
    if (!std.math.isFinite(v)) return error.InvalidRecord;
    return v;
}
fn bounded(fields: Fields, name: []const u8, min: f32, max: f32) Invalid!f32 {
    const value = try number(fields, name);
    if (value < min or value > max) return error.InvalidRecord;
    return value;
}
fn point(fields: Fields, name: []const u8) Invalid!Vec3 {
    const nested = (fields.nestedAt(try index(fields, name)) catch return error.InvalidRecord) orelse return error.InvalidRecord;
    return .init(try number(nested, "x"), try number(nested, "y"), try number(nested, "z"));
}
