//! Saves, as the v9 table publishes them (`docs/design/saves.md` §10, ADR-0102 to ADR-0104):
//! a native component saved by its layout, a field-by-field reach into any savable
//! component, each package's own storage, and the last load's package report.
//!
//! Reading or writing a save file is not here. That is the host's act, under its own
//! user-data root and policy; a mod learns a load happened through its storage and its
//! components (§10).

const std = @import("std");
const core = @import("core");
const data = @import("data");
const scene = @import("scene");

const save_types = @import("save_types.zig");
const types = @import("types.zig");

const Bool = types.Bool;
const ComponentDesc = types.ComponentDesc;
const ComponentType = types.ComponentType;
const ContentId = types.ContentId;
const Converter = save_types.Converter;
const Entity = types.Entity;
const FieldLayout = save_types.FieldLayout;
const Mod = types.Mod;
const Result = types.Result;
const SchemaId = types.SchemaId;
const Str = types.Str;

const log = core.log.scoped(.abi);

/// The most layout entries one registration may name, and the most converters. A schema
/// with more fields than this is not a struct a mod writes by hand.
pub const max_layout_entries: u32 = 256;
pub const max_converters_per_type: u32 = 16;

pub fn Of(comptime H: type) type {
    return struct {
        // -- Saved components ------------------------------------------------------------

        pub fn worldRegisterSavedComponent(
            self: Mod,
            desc: ?*const ComponentDesc,
            layout: ?[*]const FieldLayout,
            layout_count: u32,
            converters: ?[*]const Converter,
            converter_count: u32,
            out: ?*ComponentType,
        ) callconv(.c) Result {
            const supplied = desc orelse return .invalid_argument;
            const destination = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const world = h.world orelse return .unavailable;

            if (self.isNone() or supplied.schema.isNone()) return .invalid_argument;
            if (h.modId(self) == null) return .invalid_handle;
            if (h.caller()) |caller| if (!caller.eql(self)) return .refused;
            const name = supplied.name.utf8() orelse return .invalid_argument;
            if (name.len == 0) return .invalid_argument;
            if (supplied.alignment == 0 or !std.math.isPowerOfTwo(supplied.alignment)) return .invalid_argument;

            const schema = world.schemas.lookup(supplied.schema) orelse return .not_found;
            // The world's arena, as every registration's name is: the codec and the layout
            // live as long as the type does.
            const arena = world.arena.allocator();
            const entries = fieldLayouts(arena, layout, layout_count) catch |err| return argumentFailure(err);
            const shape = scene.layout.build(arena, schema.fields, entries, supplied.size) catch |err| return layoutFailure(err, name);
            const given = converterSlice(converters, converter_count, schema.version) orelse return .invalid_argument;

            const ups = arena.alloc(scene.component.Upgrade, given.len) catch return .out_of_memory;
            if (!h.openConverters(self, given, ups)) return .limit;
            const slot = h.openComponent(self, supplied.*) orelse {
                h.closeConverters(ups);
                return .limit;
            };
            slot.layout = shape;

            const info = scene.layout.componentType(arena, .{
                .schema = schema.*,
                .name = name,
                .size = supplied.size,
                .alignment = supplied.alignment,
                .ctx = slot,
                .construct = if (supplied.construct != null) &H.componentConstruct else null,
                .destruct = if (supplied.destruct != null) &H.componentDestruct else null,
                .upgrades = ups,
            }, shape) catch {
                h.closeComponent(slot);
                h.closeConverters(ups);
                return .out_of_memory;
            };
            const t = world.registerComponent(info) catch |err| {
                h.closeComponent(slot);
                h.closeConverters(ups);
                return registerFailure(err);
            };
            slot.type = t;
            destination.* = .wrap(t);
            return .ok;
        }

        // -- Fields of any savable component ---------------------------------------------

        pub fn worldComponentGetBool(entity: Entity, t: ComponentType, field: u32, out: ?*Bool) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const v = readField(entity, t, field, .bool) catch |err| return refusal(err);
            destination.* = @intFromBool((v.boolAt(field) catch return .internal) orelse return .not_found);
            return .ok;
        }

        pub fn worldComponentGetI64(entity: Entity, t: ComponentType, field: u32, out: ?*i64) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const v = readField(entity, t, field, .signed) catch |err| return refusal(err);
            const n = (v.intAt(field) catch return .internal) orelse return .not_found;
            destination.* = std.math.cast(i64, n) orelse return .internal;
            return .ok;
        }

        pub fn worldComponentGetU64(entity: Entity, t: ComponentType, field: u32, out: ?*u64) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const v = readField(entity, t, field, .unsigned) catch |err| return refusal(err);
            const n = (v.intAt(field) catch return .internal) orelse return .not_found;
            destination.* = std.math.cast(u64, n) orelse return .internal;
            return .ok;
        }

        pub fn worldComponentGetF64(entity: Entity, t: ComponentType, field: u32, out: ?*f64) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const v = readField(entity, t, field, .float) catch |err| return refusal(err);
            destination.* = (v.floatAt(field) catch return .internal) orelse return .not_found;
            return .ok;
        }

        pub fn worldComponentGetId(entity: Entity, t: ComponentType, field: u32, out: ?*ContentId) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const v = readField(entity, t, field, .id) catch |err| return refusal(err);
            destination.* = (v.idAt(field) catch return .internal) orelse return .not_found;
            return .ok;
        }

        pub fn worldComponentSetBool(self: Mod, entity: Entity, t: ComponentType, field: u32, value: Bool) callconv(.c) Result {
            const at = writeField(self, entity, t, field, .bool) catch |err| return refusal(err);
            at[0] = @intFromBool(value != 0);
            return .ok;
        }

        pub fn worldComponentSetI64(self: Mod, entity: Entity, t: ComponentType, field: u32, value: i64) callconv(.c) Result {
            const kind = fieldTypeOf(t, field);
            const at = writeField(self, entity, t, field, .signed) catch |err| return refusal(err);
            switch (kind orelse return .internal) {
                .i32 => std.mem.writeInt(i32, at[0..4], std.math.cast(i32, value) orelse return .invalid_argument, .little),
                .i64 => std.mem.writeInt(i64, at[0..8], value, .little),
                else => return .internal,
            }
            return .ok;
        }

        pub fn worldComponentSetU64(self: Mod, entity: Entity, t: ComponentType, field: u32, value: u64) callconv(.c) Result {
            const kind = fieldTypeOf(t, field);
            const at = writeField(self, entity, t, field, .unsigned) catch |err| return refusal(err);
            switch (kind orelse return .internal) {
                .u32 => std.mem.writeInt(u32, at[0..4], std.math.cast(u32, value) orelse return .invalid_argument, .little),
                .u64 => std.mem.writeInt(u64, at[0..8], value, .little),
                else => return .internal,
            }
            return .ok;
        }

        pub fn worldComponentSetF64(self: Mod, entity: Entity, t: ComponentType, field: u32, value: f64) callconv(.c) Result {
            if (!std.math.isFinite(value)) return .invalid_argument;
            const kind = fieldTypeOf(t, field);
            const at = writeField(self, entity, t, field, .float) catch |err| return refusal(err);
            switch (kind orelse return .internal) {
                .f32 => {
                    const narrow: f32 = @floatCast(value);
                    if (!std.math.isFinite(narrow)) return .invalid_argument;
                    std.mem.writeInt(u32, at[0..4], @bitCast(narrow), .little);
                },
                .f64 => std.mem.writeInt(u64, at[0..8], @bitCast(value), .little),
                else => return .internal,
            }
            return .ok;
        }

        pub fn worldComponentSetId(self: Mod, entity: Entity, t: ComponentType, field: u32, value: ContentId) callconv(.c) Result {
            const at = writeField(self, entity, t, field, .id) catch |err| return refusal(err);
            std.mem.writeInt(u64, at[0..8], value.hash, .little);
            return .ok;
        }

        // -- A package's own storage -----------------------------------------------------

        pub fn modStorageRegister(
            self: Mod,
            schema_id: SchemaId,
            layout: ?[*]const FieldLayout,
            layout_count: u32,
            size: u32,
            converters: ?[*]const Converter,
            converter_count: u32,
        ) callconv(.c) Result {
            const h = H.current() orelse return .unavailable;
            const storages = h.storages orelse return .unavailable;
            const world = h.world orelse return .unavailable;
            if (self.isNone() or schema_id.isNone()) return .invalid_argument;
            const package = h.modId(self) orelse return .invalid_handle;
            if (h.caller()) |caller| if (!caller.eql(self)) return .refused;

            const schema = world.schemas.lookup(schema_id) orelse return .not_found;
            const arena = storages.arena.allocator();
            const entries = fieldLayouts(arena, layout, layout_count) catch |err| return argumentFailure(err);
            const given = converterSlice(converters, converter_count, schema.version) orelse return .invalid_argument;
            const ups = arena.alloc(scene.component.Upgrade, given.len) catch return .out_of_memory;
            if (!h.openConverters(self, given, ups)) return .limit;
            storages.register(.{
                .package = package,
                .schema = schema.*,
                .layout = entries,
                .size = size,
                .upgrades = ups,
            }) catch |err| {
                h.closeConverters(ups);
                return switch (err) {
                    error.StorageRegisteredTwice => .already_exists,
                    error.StorageTooLarge => .limit,
                    error.OutOfMemory => .out_of_memory,
                    else => layoutFailure(err, "storage"),
                };
            };
            return .ok;
        }

        pub fn modStorageBytes(self: Mod, out: ?*?*anyopaque, size: ?*u32) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const extent = size orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const storages = h.storages orelse return .unavailable;
            if (self.isNone()) return .invalid_argument;
            const package = h.modId(self) orelse return .invalid_handle;
            const bytes = storages.bytes(package) orelse return .not_found;
            destination.* = if (bytes.len == 0) null else @ptrCast(bytes.ptr);
            extent.* = @intCast(bytes.len);
            return .ok;
        }

        // -- The package report ----------------------------------------------------------

        pub fn savePackageReport(out: ?*save_types.PackageReport) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const report = h.package_report orelse return .unavailable;
            destination.* = .{
                .known = @intFromBool(report.known),
                .reordered = @intFromBool(report.reordered),
                .missing = @intCast(report.missing.len),
                .added = @intCast(report.added.len),
                .changed = @intCast(report.changed.len),
                .carried = @intCast(report.carried.len),
            };
            return .ok;
        }

        pub fn savePackageReportEntry(list: u32, index: u32, out: ?*save_types.PackageEntry) callconv(.c) Result {
            const destination = out orelse return .invalid_argument;
            const h = H.current() orelse return .unavailable;
            const report = h.package_report orelse return .unavailable;
            const which = std.enums.fromInt(save_types.PackageList, list) orelse return .invalid_argument;
            destination.* = switch (which) {
                .missing => blk: {
                    if (index >= report.missing.len) return .invalid_argument;
                    const m = report.missing[index];
                    var e = entryOf(m.package);
                    e.types = m.types;
                    e.components = m.components;
                    break :blk e;
                },
                .added => entryOf(if (index < report.added.len) report.added[index] else return .invalid_argument),
                .changed => blk: {
                    if (index >= report.changed.len) return .invalid_argument;
                    const c = report.changed[index];
                    var e = entryOf(c.package);
                    e.saved_version = c.saved_version;
                    break :blk e;
                },
                .carried => entryOf(if (index < report.carried.len) report.carried[index] else return .invalid_argument),
            };
            return .ok;
        }

        // -- Helpers -------------------------------------------------------------------

        const Kind = enum { bool, signed, unsigned, float, id };

        const Refusal = error{ Unavailable, InvalidHandle, InvalidArgument, NotFound, Unsupported, Refused, OutOfMemory, Internal };

        fn refusal(err: Refusal) Result {
            return switch (err) {
                error.Unavailable => .unavailable,
                error.InvalidHandle => .invalid_handle,
                error.InvalidArgument => .invalid_argument,
                error.NotFound => .not_found,
                error.Unsupported => .unsupported,
                error.Refused => .refused,
                error.OutOfMemory => .out_of_memory,
                error.Internal => .internal,
            };
        }

        fn matches(kind: Kind, t: data.FieldType) bool {
            return switch (t) {
                .bool => kind == .bool,
                .i32, .i64 => kind == .signed,
                .u32, .u64 => kind == .unsigned,
                .f32, .f64 => kind == .float,
                .id => kind == .id,
                else => false,
            };
        }

        /// The field's type, checked against what the call reads or writes.
        fn checkedField(world: *scene.World, t: ComponentType, field: u32, kind: Kind) Refusal!data.FieldType {
            const schema = world.componentSchema(t.unwrap(scene.ComponentType)) orelse return error.InvalidHandle;
            if (field >= schema.fields.len) return error.InvalidArgument;
            const ft = schema.fields[field].type;
            switch (ft) {
                .nested, .list, .string => return error.Unsupported,
                else => {},
            }
            if (!matches(kind, ft)) return error.InvalidArgument;
            return ft;
        }

        fn fieldTypeOf(t: ComponentType, field: u32) ?data.FieldType {
            const h = H.current() orelse return null;
            const world = h.world orelse return null;
            const schema = world.componentSchema(t.unwrap(scene.ComponentType)) orelse return null;
            if (field >= schema.fields.len) return null;
            return schema.fields[field].type;
        }

        /// The component as a record, serialized into the frame by its own codec: any
        /// savable type, the engine's, a game's or another mod's.
        fn readField(entity: Entity, t: ComponentType, field: u32, kind: Kind) Refusal!data.fpk.Fields {
            const h = H.current() orelse return error.Unavailable;
            const world = h.world orelse return error.Unavailable;
            const engine = h.engine orelse return error.Unavailable;
            _ = try checkedField(world, t, field, kind);
            const e = entity.unwrap(scene.Entity);
            if (!world.contains(e)) return error.InvalidHandle;
            const fields = world.describeComponent(engine.frameAllocator(), e, t.unwrap(scene.ComponentType)) catch |err| return switch (err) {
                error.NotSavable => error.Unsupported,
                error.OutOfMemory => error.OutOfMemory,
                // The struct holds a value it cannot publish: a `bool` byte past 1, a NaN.
                else => error.Refused,
            };
            return fields orelse error.NotFound;
        }

        /// Where `field` sits in the caller's own layout component on `entity`.
        fn writeField(self: Mod, entity: Entity, t: ComponentType, field: u32, kind: Kind) Refusal![*]u8 {
            const h = H.current() orelse return error.Unavailable;
            const world = h.world orelse return error.Unavailable;
            if (self.isNone()) return error.InvalidArgument;
            if (h.modId(self) == null) return error.InvalidHandle;
            _ = try checkedField(world, t, field, kind);
            const component = t.unwrap(scene.ComponentType);
            const layout = layoutOf(h, self, component) orelse return error.Refused;
            const e = entity.unwrap(scene.Entity);
            if (!world.contains(e)) return error.InvalidHandle;
            const bytes = world.getComponent(e, component) orelse return error.NotFound;
            return bytes.ptr + layout.offsets[field];
        }

        /// The layout of a type `owner` registered with one, or null.
        fn layoutOf(h: anytype, owner: Mod, component: scene.ComponentType) ?scene.layout.Layout {
            for (h.components) |c| {
                if (c.active and c.owner.eql(owner) and c.type.eql(component)) return c.layout;
            }
            return null;
        }

        const ArgumentError = error{ InvalidArgument, OutOfMemory };

        fn argumentFailure(err: ArgumentError) Result {
            return switch (err) {
                error.InvalidArgument => .invalid_argument,
                error.OutOfMemory => .out_of_memory,
            };
        }

        /// The C layout as `scene`'s, its names borrowed from the mod for the length of the
        /// call (a layout keeps offsets, never names).
        fn fieldLayouts(arena: std.mem.Allocator, given: ?[*]const FieldLayout, count: u32) ArgumentError![]const scene.layout.FieldLayout {
            if (count > max_layout_entries) return error.InvalidArgument;
            if (count == 0) return &.{};
            const items = given orelse return error.InvalidArgument;
            const out = try arena.alloc(scene.layout.FieldLayout, count);
            for (out, items[0..count]) |*o, g| {
                const name = g.name.utf8() orelse return error.InvalidArgument;
                o.* = .{ .name = name, .offset = g.offset };
            }
            return out;
        }

        /// The converters, checked: each from a version before `current`, once, with a
        /// function. Null on any refusal.
        fn converterSlice(given: ?[*]const Converter, count: u32, current: u32) ?[]const Converter {
            if (count > max_converters_per_type) return null;
            if (count == 0) return &.{};
            const items = (given orelse return null)[0..count];
            for (items, 0..) |c, i| {
                if (c.convert == null) return null;
                if (c.from_version == 0 or c.from_version >= current) return null;
                for (items[0..i]) |d| if (d.from_version == c.from_version) return null;
            }
            return items;
        }

        fn layoutFailure(err: anyerror, name: []const u8) Result {
            log.warn("a native mod's layout for '{s}' was refused: {t}", .{ name, err });
            return switch (err) {
                error.OutOfMemory => .out_of_memory,
                else => .invalid_argument,
            };
        }

        fn registerFailure(err: anyerror) Result {
            return switch (err) {
                error.ComponentTypeExists => .already_exists,
                error.InvalidComponentAlignment, error.InvalidComponentName => .invalid_argument,
                error.WorldNotEmpty => .refused,
                error.ComponentTypeLimit => .limit,
                error.OutOfMemory => .out_of_memory,
                else => .internal,
            };
        }

        fn entryOf(p: data.package_set.Package) save_types.PackageEntry {
            return .{
                .id = p.id,
                .name = .from(p.name),
                .version = p.version,
                .saved_version = p.version,
                .native = @intFromBool(p.native),
            };
        }
    };
}
