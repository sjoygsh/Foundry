//! Records copied out of the store into plain bounded values, and the host's own record.
//!
//! **One reader for every kind.** `read(T, fields)` fills `T` by its field names, so a record's
//! struct is its schema said again and nothing else. A field with a default here may be absent; any
//! other absence, a number that is not finite, a list past its bound or a value `T.valid` refuses
//! is `InvalidRecord`, and the caller leaves the record out and says so. Content is untrusted, so
//! nothing here asserts.
const std = @import("std");
const asset = @import("asset");
const core = @import("core");
const data = @import("data");
const physics = @import("physics3d");
const render3d = @import("render3d");
const ContentId = core.ContentId;
const Fields = data.fpk.Fields;
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const log = core.log.scoped(.belfry);

pub const Error = error{InvalidRecord};

/// A record's list, copied. One entry too many refuses the record.
pub fn List(comptime Item: type, comptime capacity: usize) type {
    return struct {
        items: [capacity]Item = undefined,
        len: usize = 0,
        pub const Element = Item;
        pub const max = capacity;
        pub fn slice(self: *const @This()) []const Item {
            return self.items[0..self.len];
        }
    };
}

/// Strings are borrowed from the store: a caller that outlives a content change copies them.
pub fn read(comptime T: type, fields: Fields) Error!T {
    var out: T = undefined;
    inline for (std.meta.fields(T)) |f| {
        const found: ?f.type = if (indexOf(fields, f.name)) |i| try value(f.type, fields, i) else null;
        @field(out, f.name) = found orelse f.defaultValue() orelse return error.InvalidRecord;
    }
    if (@hasDecl(T, "valid") and !out.valid()) return error.InvalidRecord;
    return out;
}

/// The record `id` names, if it is of `schema`.
pub fn lookup(comptime T: type, store: *const data.Store, schema: []const u8, id: ContentId) Error!T {
    const record = store.lookup(id) orelse return error.InvalidRecord;
    if (!record.schema.id.eql(data.SchemaId.fromStringUnchecked(schema))) return error.InvalidRecord;
    return read(T, record.fields);
}

/// Every valid record of `schema`, by ascending content ID, which is what a `slot` counts. Past
/// `max` the lowest IDs are kept, so which are left out never depends on the store's own order.
pub fn readAll(comptime T: type, comptime max: usize, store: *const data.Store, schema: []const u8) All(T, max) {
    var out: All(T, max) = .{};
    var it = store.iterate(data.SchemaId.fromStringUnchecked(schema));
    while (it.next()) |record| {
        const fresh = read(T, record.fields) catch {
            log.warn("'{s}' is not a valid {s}, and is left out", .{ record.name, schema });
            continue;
        };
        var at = out.len;
        while (at > 0 and out.ids[at - 1].hash > record.id.hash) at -= 1;
        if (out.len == max) log.warn("more than {d} records of {s}; the highest ID is left out", .{ max, schema });
        if (at == max) continue;
        const end: usize = @min(out.len, max - 1);
        std.mem.copyBackwards(ContentId, out.ids[at + 1 .. end + 1], out.ids[at..end]);
        std.mem.copyBackwards(T, out.items[at + 1 .. end + 1], out.items[at..end]);
        out.ids[at] = record.id;
        out.items[at] = fresh;
        out.len = end + 1;
    }
    return out;
}

pub fn All(comptime T: type, comptime max: usize) type {
    return struct {
        ids: [max]ContentId = undefined,
        items: [max]T = undefined,
        len: usize = 0,
        pub fn slice(self: *const @This()) []const T {
            return self.items[0..self.len];
        }
        /// The slot of `id`.
        pub fn find(self: *const @This(), id: ContentId) ?usize {
            for (self.ids[0..self.len], 0..) |have, i| if (have.eql(id)) return i;
            return null;
        }
        pub fn get(self: *const @This(), id: ContentId) ?*const T {
            return &self.items[self.find(id) orelse return null];
        }
    };
}

fn indexOf(f: Fields, name: []const u8) ?u32 {
    for (f.fields, 0..) |field, i| if (std.mem.eql(u8, field.name, name)) return @intCast(i);
    return null;
}

fn value(comptime T: type, f: Fields, i: u32) Error!?T {
    if (@typeInfo(T) == .optional) return try value(@typeInfo(T).optional.child, f, i);
    if (T == f32) return try finite((f.floatAt(i) catch return error.InvalidRecord) orelse return null);
    if (T == u32 or T == u64) {
        const v = (f.intAt(i) catch return error.InvalidRecord) orelse return null;
        return std.math.cast(T, v) orelse return error.InvalidRecord;
    }
    if (T == bool) return f.boolAt(i) catch return error.InvalidRecord;
    if (T == []const u8) return f.stringAt(i) catch return error.InvalidRecord;
    if (T == ContentId) return f.idAt(i) catch return error.InvalidRecord;
    if (@typeInfo(T) != .@"struct") @compileError("a record has no " ++ @typeName(T));
    if (@hasDecl(T, "Element")) {
        const list = (f.listAt(i) catch return error.InvalidRecord) orelse return null;
        if (list.len > T.max) return error.InvalidRecord;
        var out: T = .{ .len = list.len };
        for (out.items[0..list.len], 0..) |*item, n| {
            const at: u32 = @intCast(n);
            item.* = switch (T.Element) {
                f32 => try finite((list.floatAt(at) catch return error.InvalidRecord) orelse return error.InvalidRecord),
                ContentId => (list.idAt(at) catch return error.InvalidRecord) orelse return error.InvalidRecord,
                else => try nested(T.Element, (list.nestedAt(at) catch return error.InvalidRecord) orelse return error.InvalidRecord),
            };
        }
        return out;
    }
    return try nested(T, (f.nestedAt(i) catch return error.InvalidRecord) orelse return null);
}

fn nested(comptime T: type, f: Fields) Error!T {
    if (T != Vec3) return read(T, f);
    // `Vec3`'s own fields default to 0, and a place that leaves one out is a mistake.
    const at = try read(struct { x: f32, y: f32, z: f32 }, f);
    const out: Vec3 = .init(at.x, at.y, at.z);
    return if (physics.shape.positionValid(out)) out else error.InvalidRecord;
}

fn finite(v: f64) Error!f32 {
    const narrowed: f32 = @floatCast(v);
    return if (std.math.isFinite(narrowed)) narrowed else error.InvalidRecord;
}

/// `belfry:config.main`: what the host starts from.
pub const Config = struct {
    title: []const u8,
    window_width: u32,
    window_height: u32,
    master_volume: f32,
    music_volume: f32 = 1,
    effects_volume: f32 = 1,
    clear_linear: List(f32, 4),
    level: ContentId,
    exposure_ev100: f32,
    ambient: Colour,
    environment: ?ContentId = @as(?ContentId, null),
    tone: ?ContentId = @as(?ContentId, null),
    shadow_distance: f32 = 45,
    lights: List(Placed, render3d.max_lights),
    bell: Bell,
    rope_model: ContentId,
    lever_model: ContentId,

    pub const Colour = struct { r: f32, g: f32, b: f32 };
    pub const Placed = struct { light: ContentId, position: Vec3, direction: Direction };
    pub const Direction = struct { x: f32 = 0, y: f32 = -1, z: f32 = 0 };
    pub const Bell = struct { model: ContentId, x: f32, y: f32, z: f32 };

    pub const record_id = "belfry:config.main";

    pub fn valid(c: Config) bool {
        for ([_]f32{ c.master_volume, c.music_volume, c.effects_volume }) |v| if (v < 0 or v > 1) return false;
        for (c.clear_linear.slice()) |v| if (v < 0 or v > 1) return false;
        for ([_]f32{ c.ambient.r, c.ambient.g, c.ambient.b }) |v| if (v < 0) return false;
        for ([_]u32{ c.window_width, c.window_height }) |v| if (v < 320 or v > 8192) return false;
        const scale = render3d.lighting.exposureScale(c.exposure_ev100);
        return c.title.len > 0 and c.title.len <= 256 and c.clear_linear.len == 4 and !c.level.isNone() and
            std.math.isFinite(scale) and scale > 0 and c.shadow_distance > 0 and c.shadow_distance <= 200;
    }
};

pub const Settings = struct {
    config: Config,
    lights: [render3d.max_lights]render3d.Light = undefined,
    light_count: usize = 0,

    pub fn read(store: *const data.Store) Error!Settings {
        var out: Settings = .{ .config = try lookup(Config, store, "belfry:config", ContentId.fromString(Config.record_id)) };
        // A light that is wrong is left out, and the tower is darker for it.
        var caster = false;
        for (out.config.lights.slice()) |placed| {
            const light = place(store, placed) catch {
                log.warn("light {f} is not a usable foundry:light where it is placed, and is left out", .{placed.light});
                continue;
            };
            if (light.kind == .directional and light.casts_shadow) {
                if (caster) {
                    log.warn("a second sun casts no shadow; {f} is left out", .{placed.light});
                    continue;
                }
                caster = true;
            }
            out.lights[out.light_count] = light;
            out.light_count += 1;
        }
        return out;
    }

    pub fn placedLights(self: *const Settings) []const render3d.Light {
        return self.lights[0..self.light_count];
    }
};

/// The `foundry:light` record `id` names, at the origin.
pub fn lightRecord(store: *const data.Store, id: ContentId) Error!render3d.Light {
    const record = store.lookup(id) orelse return error.InvalidRecord;
    if (!record.schema_id.eql(asset.light.schema.id)) return error.InvalidRecord;
    return render3d.content.lightOf(asset.light.decode(record.fields) catch return error.InvalidRecord);
}

fn place(store: *const data.Store, placed: Config.Placed) Error!render3d.Light {
    var light = try lightRecord(store, placed.light);
    const direction: Vec3 = .init(placed.direction.x, placed.direction.y, placed.direction.z);
    const rotation = Quat.lookRotation(direction, .up) orelse Quat.lookRotation(direction, .right) orelse return error.InvalidRecord;
    light.world = Mat4.trs(placed.position, rotation, .one);
    return if (render3d.lighting.valid(light)) light else error.InvalidRecord;
}

fn compiled(source: []const u8, comptime T: type, schema: []const u8) !All(T, 2) {
    const gpa = std.testing.allocator;
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    var schemas: data.Registry = .init(gpa, .default);
    defer schemas.deinit(gpa);
    var doc = try data.parser.parse(gpa, "test.fdt", source, .{ .namespace = "belfry" }, &diags);
    defer doc.deinit(gpa);
    var pkg = try data.check.Package.init(gpa, "belfry:content", 1, .default);
    defer pkg.deinit(gpa);
    try pkg.addDocument(gpa, &doc, &schemas, &diags);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try data.fpk.write(gpa, &pkg, &schemas, &bytes);
    var store: data.Store = .init(gpa, .default);
    defer store.deinit(gpa);
    _ = try store.add(gpa, "belfry:content", bytes.items, &schemas, &diags);
    return readAll(T, 2, &store, schema);
}

test "belfry: a record is read by its fields' names, and one that is wrong is left out" {
    const t = std.testing;
    const Thing = struct {
        at: Vec3,
        size: f32 = 3,
        near: ?Vec3 = @as(?Vec3, null),
        places: List(Vec3, 2),
        pub fn valid(self: @This()) bool {
            return self.size > 0;
        }
    };
    const schema = "@schema thing { at { x f32 y f32 z f32 } size f32 (optional) near { x f32 y f32 z f32 } (optional) places [{ x f32 y f32 z f32 }] }\n";
    const good = try compiled(schema ++ "thing belfry:a { at { x 1 y 2 z 3 } places [ { x 4 y 5 z 6 } ] }", Thing, "belfry:thing");
    try t.expectEqual(@as(usize, 1), good.len);
    try t.expectEqual(Vec3.init(1, 2, 3), good.items[0].at);
    try t.expectEqual(@as(f32, 3), good.items[0].size);
    try t.expect(good.items[0].near == null);
    try t.expectEqual(Vec3.init(4, 5, 6), good.items[0].places.slice()[0]);
    try t.expect(good.get(ContentId.fromString("belfry:a")) != null and good.find(ContentId.fromString("belfry:b")) == null);

    const place3 = "{ x 0 y 0 z 0 } ";
    for ([_][]const u8{
        "at { x 1 y 2 z 3 } size -1 places []", // `valid` says no.
        "at { x 1 y 2e9 z 3 } places []", // Past the world's coordinates.
        "at { x 1 y 2 z 3 } places [ " ++ place3 ** 3 ++ "]", // One too many.
    }) |body| {
        const source = try std.fmt.allocPrint(t.allocator, "{s}thing belfry:a {{ {s} }}", .{ schema, body });
        defer t.allocator.free(source);
        try t.expectEqual(@as(usize, 0), (try compiled(source, Thing, "belfry:thing")).len);
    }
    // A field the struct needs and the schema has not.
    try t.expectEqual(@as(usize, 0), (try compiled("@schema thing { size f32 }\nthing belfry:a { size 1 }", Thing, "belfry:thing")).len);
}

test "belfry: records come by ascending ID, and past the bound the lowest are kept" {
    const Thing = struct { n: u32 };
    const names = [_][]const u8{ "belfry:a", "belfry:b", "belfry:c", "belfry:d" };
    const all = try compiled("@schema thing { n u32 }\nthing belfry:a { n 0 }\nthing belfry:b { n 1 }\nthing belfry:c { n 2 }\nthing belfry:d { n 3 }", Thing, "belfry:thing");
    var hashes: [names.len]u64 = undefined;
    for (names, &hashes) |name, *h| h.* = ContentId.fromString(name).hash;
    std.mem.sort(u64, &hashes, {}, std.sort.asc(u64));
    try std.testing.expectEqual(@as(usize, 2), all.len);
    for (all.ids, all.items, hashes[0..2]) |id, item, want| {
        try std.testing.expectEqual(want, id.hash);
        try std.testing.expect(ContentId.fromString(names[item.n]).eql(id));
    }
}
