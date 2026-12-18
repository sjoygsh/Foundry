//! `foundry:component_type` — a component type declared in content (`docs/design/saves.md` §6,
//! ADR-0104).
//!
//! ```fdt
//! @schema sandbox:lit { lit_at i64  colour id }
//! foundry:component_type sandbox:lit { schema sandbox:lit }
//! ```
//!
//! **The first component type a package adds with no code at all** (I6). A script cannot hand
//! the engine a C struct, and a restricted runtime should not have to. So the package declares
//! the schema, and a record naming it; `registerAll` registers one component type per record,
//! whose storage is the struct a C compiler would make of the schema (`layout.natural`). It is
//! iterated, queried and saved like any other type.
//!
//! **The record's ID is its component type's.** A component type is identified by its schema
//! (ADR-0010), so the record names the schema it makes a type of, and that must be the record's
//! own ID. The field is spelled out anyway, so that a reader of the package sees what is meant,
//! and so that the rule is checked rather than assumed.
//!
//! The record type lives here, in `scene`, because `scene` is what registers components; `author`
//! and `app` see `scene` and register the schema with the other engine records.
//!
//! **Every name here is on authors' disks** (CLAUDE.md §7).

const std = @import("std");
const core = @import("core");
const data = @import("data");

const layout = @import("layout.zig");
const world_mod = @import("world.zig");

const Allocator = std.mem.Allocator;
const World = world_mod.World;
const log = core.log.scoped(.scene);

pub const name = "foundry:component_type";

/// Version 1: the schema the type is made of, by ID.
pub const schema: data.Schema = .{
    .id = data.SchemaId.fromStringUnchecked(name),
    .version = 1,
    .fields = &.{.{ .name = "schema", .type = .id }},
};

/// Registers the record type. Registering twice agrees, as every engine schema does.
pub fn registerAll(gpa: Allocator, registry: *data.Registry) (data.schema.RegisterError || Allocator.Error)!void {
    _ = try registry.register(gpa, schema);
}

/// Why a `foundry:component_type` record cannot become a type.
pub const Refusal = error{
    /// The block cannot be read, or `schema` is absent.
    Unreadable,
    /// `schema` is not the record's own ID.
    SchemaNotOwnId,
    /// No package declares the schema it names.
    UnknownSchema,
} || layout.LayoutError;

/// A phrase for a diagnostic or a log line: "component type '<id>' <...>".
pub fn describe(err: Refusal) []const u8 {
    return switch (err) {
        error.Unreadable => "cannot be read against its schema",
        error.SchemaNotOwnId => "names a schema other than its own ID; a component type is identified by its schema",
        error.UnknownSchema => "names a schema no package declares",
        error.LayoutVariableSize => "names a schema with a string or list field, which a component cannot hold; keep it in storage or name content by ID",
        else => "has a layout that cannot be built",
    };
}

/// The schema a record names, checked: its own ID, declared, and fixed-size throughout.
/// `find` answers a schema by ID; `fpack` passes its registry's lookup and `registerAll` the
/// world's content registry's.
pub fn check(record_id: core.ContentId, fields: data.fpk.Fields, schemas: *data.Registry) Refusal!*const data.Schema {
    const named = (fields.idAt(0) catch return error.Unreadable) orelse return error.Unreadable;
    if (named.hash != record_id.hash) return error.SchemaNotOwnId;
    const found = schemas.lookup(.{ .hash = named.hash }) orelse return error.UnknownSchema;
    for (found.fields) |f| {
        if (layout.fixedSize(f.type) == null) return error.LayoutVariableSize;
    }
    return found;
}

/// Registers a component type for every `foundry:component_type` in `store`, in merge order,
/// against the schemas in `schemas` (the content registry the store was loaded with). A record
/// that cannot become a type is logged and skipped, as a refused record is elsewhere; the count
/// of types registered is returned.
pub fn registerFromStore(world: *World, store: *const data.Store, schemas: *data.Registry) world_mod.RegisterError!u32 {
    var registered: u32 = 0;
    var it = store.iterate(schema.id);
    while (it.next()) |record| {
        const found = check(record.id, record.fields, schemas) catch |err| {
            log.warn("component type '{s}' {s}; it is not registered", .{ record.name, describe(err) });
            continue;
        };
        // The world's registry copies the schema into memory it owns, which the codec can
        // borrow for the world's life; the content registry's copy is not ours to keep.
        const handle = world.schemas.register(world.gpa, found.*) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                log.warn("component type '{s}' disagrees with a schema the world holds ({t}); it is not registered", .{ record.name, err });
                continue;
            },
        };
        const fields = world.schemas.get(handle).?.fields;
        // The codec is owned by the world's arena, as every registration's name is.
        const arena = world.arena.allocator();
        const shape = layout.natural(arena, fields) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => |e| {
                log.warn("component type '{s}' {s}; it is not registered", .{ record.name, describe(e) });
                continue;
            },
        };
        const info = try layout.componentType(arena, .{
            .schema = .{ .id = found.id, .version = found.version, .fields = fields },
            .name = record.name,
            .size = shape.size,
            .alignment = shape.alignment,
        }, shape);
        _ = try world.registerComponent(info);
        registered += 1;
    }
    return registered;
}

// -- tests ---------------------------------------------------------------------------

const testing = std.testing;
const derive = @import("derive.zig");
const scene_schemas = @import("schemas.zig");
const component = @import("component.zig");

/// A content registry and store with one package, and a world beside them.
const Fixture = struct {
    gpa: Allocator,
    content: data.Registry,
    diags: data.Diagnostics,
    store: data.Store,
    bytes: std.ArrayList(u8) = .empty,

    fn init(gpa: Allocator, source: []const u8) !*Fixture {
        const f = try gpa.create(Fixture);
        f.* = .{ .gpa = gpa, .content = .init(gpa, .default), .diags = .init(gpa, .default), .store = .init(gpa, .default) };
        try scene_schemas.registerAll(gpa, &f.content);
        var doc = try data.parser.parse(gpa, "test.fdt", source, .{ .namespace = "test" }, &f.diags);
        defer doc.deinit(gpa);
        var pkg = try data.check.Package.init(gpa, "test:content", 1, .default);
        defer pkg.deinit(gpa);
        try pkg.addDocument(gpa, &doc, &f.content, &f.diags);
        try data.fpk.write(gpa, &pkg, &f.content, &f.bytes);
        _ = try f.store.add(gpa, "test:content", f.bytes.items, &f.content, &f.diags);
        return f;
    }

    fn deinit(self: *Fixture) void {
        self.store.deinit(self.gpa);
        self.diags.deinit(self.gpa);
        self.content.deinit(self.gpa);
        self.bytes.deinit(self.gpa);
        self.gpa.destroy(self);
    }
};

const lit_source =
    \\@schema test:lit { on bool  lit_at i64  colour id  hp u32 (default 3) }
    \\foundry:component_type test:lit { schema test:lit }
    \\
;

/// `test:lit` as C lays it out, which is what the natural layout promises.
const Lit = extern struct { on: bool, lit_at: i64, colour: u64, hp: u32 };

test "a record component registers from content, and saves and loads" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa, lit_source);
    defer f.deinit();

    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    try testing.expectEqual(@as(u32, 1), try registerFromStore(&world, &f.store, &f.content));
    const lit = world.findComponent(try data.SchemaId.parse("test:lit")).?;
    try testing.expect(world.componentInfo(lit).?.savable());

    const colour = try data.id.contentId("test:colour.amber");
    const e = try world.create();
    const value: Lit = .{ .on = true, .lit_at = -12345678901, .colour = colour.hash, .hp = 9 };
    _ = try world.addComponent(e, lit, std.mem.asBytes(&value));
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try world.save(&bytes);

    var other_registry: data.Registry = .init(gpa, .default);
    defer other_registry.deinit(gpa);
    var other: World = .init(gpa, &other_registry, .default);
    defer other.deinit();
    _ = try registerFromStore(&other, &f.store, &f.content);
    const summary = try other.load(bytes.items, .default);
    try testing.expectEqual(@as(u32, 1), summary.components);
    const back = std.mem.bytesToValue(Lit, other.getComponent(e, other.findComponent(try data.SchemaId.parse("test:lit")).?).?);
    try testing.expectEqual(value.on, back.on);
    try testing.expectEqual(value.lit_at, back.lit_at);
    try testing.expectEqual(value.colour, back.colour);
    try testing.expectEqual(value.hp, back.hp);

    // And the save is the one a derived Zig type of the same schema writes.
    const Derived = struct {
        pub const component = "test:lit";
        on: bool = false,
        lit_at: i64 = 0,
        colour: core.ContentId = .none,
        hp: u32 = 3,
    };
    var d_registry: data.Registry = .init(gpa, .default);
    defer d_registry.deinit(gpa);
    var derived: World = .init(gpa, &d_registry, .default);
    defer derived.deinit();
    var info = derive.componentType(Derived);
    // The content schema carries a default the Zig struct cannot spell; the blocks agree.
    info.schema = world.schemas.lookup(info.schema.id).?.*;
    const t = try derived.registerComponent(info);
    _ = try derived.create();
    _ = try derived.addComponent(e, t, std.mem.asBytes(&Derived{ .on = true, .lit_at = -12345678901, .colour = colour, .hp = 9 }));
    var d_bytes: std.ArrayList(u8) = .empty;
    defer d_bytes.deinit(gpa);
    try derived.save(&d_bytes);
    try testing.expectEqualSlices(u8, d_bytes.items, bytes.items);
}

test "a component type record that cannot become a type is refused by name" {
    const gpa = testing.allocator;
    const f = try Fixture.init(gpa,
        \\@schema test:lit { on bool }
        \\@schema test:label { text string }
        \\foundry:component_type test:lit { schema test:lit }
        \\foundry:component_type test:other { schema test:lit }
        \\foundry:component_type test:label { schema test:label }
        \\foundry:component_type test:ghost { schema test:ghost }
        \\
    );
    defer f.deinit();

    var it = f.store.iterate(schema.id);
    var refusals: [4]?Refusal = @splat(null);
    var n: usize = 0;
    while (it.next()) |record| : (n += 1) {
        _ = check(record.id, record.fields, &f.content) catch |err| {
            refusals[n] = err;
        };
    }
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expectEqual(@as(?Refusal, null), refusals[0]);
    try testing.expectEqual(@as(?Refusal, error.SchemaNotOwnId), refusals[1]);
    try testing.expectEqual(@as(?Refusal, error.LayoutVariableSize), refusals[2]);
    try testing.expectEqual(@as(?Refusal, error.UnknownSchema), refusals[3]);

    // Only the good one becomes a type.
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var world: World = .init(gpa, &registry, .default);
    defer world.deinit();
    try testing.expectEqual(@as(u32, 1), try registerFromStore(&world, &f.store, &f.content));
}

// -- native layouts in a world (`saves.md` §5) -----------------------------------------

/// A native mod's struct, and the same shape derived from Zig.
const CSpin = extern struct { turns: u32, on: bool, speed: f32 };
const ZigSpin = struct {
    pub const component = "test:spin";
    speed: f32 = 0,
    turns: u32 = 0,
    on: bool = false,
};
const spin_layout = [_]layout.FieldLayout{
    .{ .name = "speed", .offset = @offsetOf(CSpin, "speed") },
    .{ .name = "turns", .offset = @offsetOf(CSpin, "turns") },
    .{ .name = "on", .offset = @offsetOf(CSpin, "on") },
};

fn spinWorld(gpa: Allocator, registry: *data.Registry) !struct { world: World, t: component.ComponentType } {
    var world: World = .init(gpa, registry, .default);
    errdefer world.deinit();
    const derived = derive.componentType(ZigSpin);
    const shape = try layout.build(world.arena.allocator(), derived.schema.fields, &spin_layout, @sizeOf(CSpin));
    const info = try layout.componentType(world.arena.allocator(), .{
        .schema = derived.schema,
        .name = derived.name,
        .size = @sizeOf(CSpin),
        .alignment = @alignOf(CSpin),
    }, shape);
    const t = try world.registerComponent(info);
    return .{ .world = world, .t = t };
}

test "a layout type saves as a derived type of the same shape does, byte for byte" {
    const gpa = testing.allocator;
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var native = try spinWorld(gpa, &registry);
    defer native.world.deinit();
    const e = try native.world.create();
    _ = try native.world.addComponent(e, native.t, std.mem.asBytes(&CSpin{ .turns = 12, .on = true, .speed = 2.5 }));
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    try native.world.save(&bytes);

    var d_registry: data.Registry = .init(gpa, .default);
    defer d_registry.deinit(gpa);
    var derived: World = .init(gpa, &d_registry, .default);
    defer derived.deinit();
    const t = try derived.registerComponent(derive.componentType(ZigSpin));
    _ = try derived.addComponent(try derived.create(), t, std.mem.asBytes(&ZigSpin{ .speed = 2.5, .turns = 12, .on = true }));
    var d_bytes: std.ArrayList(u8) = .empty;
    defer d_bytes.deinit(gpa);
    try derived.save(&d_bytes);
    try testing.expectEqualSlices(u8, d_bytes.items, bytes.items);

    // And it loads back into the native struct.
    var other_registry: data.Registry = .init(gpa, .default);
    defer other_registry.deinit(gpa);
    var other = try spinWorld(gpa, &other_registry);
    defer other.world.deinit();
    _ = try other.world.load(bytes.items, .default);
    const back = std.mem.bytesToValue(CSpin, other.world.getComponent(e, other.t).?);
    try testing.expectEqual(@as(u32, 12), back.turns);
    try testing.expect(back.on);
    try testing.expectEqual(@as(f32, 2.5), back.speed);
}

test "a bool that is not 0 or 1, or a float that is not finite, refuses the save" {
    const gpa = testing.allocator;
    var registry: data.Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    var native = try spinWorld(gpa, &registry);
    defer native.world.deinit();
    const e = try native.world.create();
    const bytes_out = try native.world.addComponent(e, native.t, std.mem.asBytes(&CSpin{ .turns = 1, .on = false, .speed = 1 }));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try native.world.save(&out);

    bytes_out[@offsetOf(CSpin, "on")] = 2;
    try testing.expectError(error.ComponentNotSerializable, native.world.save(&out));
    bytes_out[@offsetOf(CSpin, "on")] = 1;
    std.mem.writeInt(u32, bytes_out[@offsetOf(CSpin, "speed")..][0..4], @bitCast(std.math.nan(f32)), .little);
    try testing.expectError(error.ComponentNotSerializable, native.world.save(&out));
    std.mem.writeInt(u32, bytes_out[@offsetOf(CSpin, "speed")..][0..4], @bitCast(std.math.inf(f32)), .little);
    try testing.expectError(error.ComponentNotSerializable, native.world.save(&out));
}
