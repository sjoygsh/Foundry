//! The schemas for the asset kinds the engine can load, and the extensions that derive one.
//!
//! An asset is content and its identity is its `ContentId` (ADR-0021), so a texture is a
//! record like any other and needs a record type. These are those types.
//!
//! **They are mechanisms, not content** (I5). An engine that can load a texture has not
//! thereby hardcoded a game: nothing here names an item, a level or a rule, and every one of
//! these schemas goes into the registry through the same `register` call a mod's `@schema`
//! directive uses (I6). A mod adding an asset kind the engine has never heard of registers
//! its own schema and its own loader and is not a special case.
//!
//! **Why the schema lives here and the loader does not.** `render2d` is L3 and owns what a
//! GPU texture *is*, so it registers the loader for `foundry:texture` at startup
//! (`assets.md` §5). But the *record* — a source path and, later, its sampling parameters —
//! is not a GPU concept, and `fpack` has to know it at compile time without linking a
//! renderer. So the schema is here, in the lowest module that can hold a `data.Schema`, and
//! the capability that consumes it points down at it from above.
//!
//! Design: `docs/design/assets.md` §2, §3 and §5.

const std = @import("std");
const core = @import("core");
const data = @import("data");

const Allocator = std.mem.Allocator;
const Record = data.store.Record;
const Registry = data.Registry;
const Schema = data.Schema;
const SchemaId = data.SchemaId;
const Value = data.Value;

/// The field every asset kind has: where `fpack` reads the bytes from.
///
/// **Meaningful only at compile time.** It does not reach the runtime as identity, and no
/// runtime code resolves anything by it (ADR-0021). The name is frozen the moment content
/// outside this repository writes one.
pub const source_field = "source";
pub const language_field = "language";

/// One asset kind: a record type, and the file extensions that produce one by derivation.
pub const Kind = struct {
    /// The schema's `namespace:name`, spelled out.
    ///
    /// A `SchemaId` is a hash and cannot be turned back into the name it came from, and
    /// this name is what `fpack` writes into a derived record and what a diagnostic uses to
    /// tell an author which record type to write by hand. The hash is derived from this
    /// string, so the two cannot drift apart.
    name: []const u8,
    schema: Schema,
    /// Lowercase, without the dot. A file with one of these extensions becomes a record of
    /// this kind unless an authored record already names it (`assets.md` §3).
    extensions: []const []const u8,
    /// Additional string fields `fpack` writes for a path-derived record. Most kinds need
    /// none; scripts must state their language even when the record itself is implicit.
    derived_strings: []const DerivedString = &.{},
};

pub const DerivedString = struct {
    field: []const u8,
    value: []const u8,
};

/// How the sampler filters and how it addresses outside `[0,1]`.
///
/// **Strings, because the type list is closed** (`content-schemas.md` §3): there is no enum
/// type and adding one would cost a text form, a binary form and a validator for a case an
/// inline struct does not compose. So the domain is checked by the loader that reads them
/// rather than by the checker, and an unrecognised spelling is a warning naming the legal
/// set, not a texture that fails to appear (§4: a failed load must stay diagnosable, and a
/// missing sprite is less diagnosable than a wrong-looking one).
pub const filter_field = "filter";
pub const wrap_field = "wrap";
pub const color_space_field = "color_space";
pub const mipmaps_field = "mipmaps";

pub const texture_name = "foundry:texture";

/// An image loaded into a GPU texture.
///
/// **Version 3, and version 1 and 2 content still load.** `source` was version 1;
/// `filter` and `wrap` arrived with the loader that reads them, appended with defaults —
/// `color_space` and `mipmaps` are the same additive change in M20. A
/// package compiled before they existed is read against the version it carries and fills
/// the rest from these defaults (`store.Record.missingDefault`), so nothing has to be
/// recompiled to keep working.
pub const texture: Schema = .{
    .id = SchemaId.fromStringUnchecked(texture_name),
    .version = 3,
    .fields = &.{
        .{ .name = source_field, .type = .string },
        .{ .name = filter_field, .type = .string, .since = 2, .presence = .{ .default = .{ .string = "nearest" } } },
        .{ .name = wrap_field, .type = .string, .since = 2, .presence = .{ .default = .{ .string = "clamp" } } },
        .{ .name = color_space_field, .type = .string, .since = 3, .presence = .{ .default = .{ .string = "srgb" } } },
        .{ .name = mipmaps_field, .type = .bool, .since = 3, .presence = .{ .default = .{ .bool = false } } },
    },
};

pub const mesh_name = "foundry:mesh";
pub const mesh_extension = "fmesh";

pub const skeleton_name = "foundry:skeleton";
pub const animation_name = "foundry:animation";
pub const skeleton: Schema = .{
    .id = SchemaId.fromStringUnchecked(skeleton_name),
    .fields = &.{.{ .name = source_field, .type = .string }},
};
pub const animation: Schema = .{
    .id = SchemaId.fromStringUnchecked(animation_name),
    .fields = &.{.{ .name = source_field, .type = .string }},
};

pub const collision_mesh_name = "foundry:collision_mesh";
pub const collision_mesh_extension = "fcol";
pub const collision_mesh: Schema = .{
    .id = SchemaId.fromStringUnchecked(collision_mesh_name),
    .version = 1,
    .fields = &.{.{ .name = source_field, .type = .string }},
};

/// A convex hull's points (ADR-0078, `collision-scale.md` §7), in its `.fhul` source. A game adds
/// it to `physics3d` by this record's ID; nothing names one from a model.
pub const collision_hull_name = "foundry:collision_hull";
pub const collision_hull_extension = "fhul";
pub const collision_hull: Schema = .{
    .id = SchemaId.fromStringUnchecked(collision_hull_name),
    .version = 1,
    .fields = &.{.{ .name = source_field, .type = .string }},
};

/// A canonical runtime mesh. The geometry and bounds are all in its `.fmesh` source.
pub const mesh: Schema = .{
    .id = SchemaId.fromStringUnchecked(mesh_name),
    .fields = &.{.{ .name = source_field, .type = .string }},
};

pub const material_name = "foundry:material";

const color_type: data.FieldType = .{ .nested = &.{
    .{ .name = "r", .type = .f32 },
    .{ .name = "g", .type = .f32 },
    .{ .name = "b", .type = .f32 },
    .{ .name = "a", .type = .f32 },
} };
const emissive_type: data.FieldType = .{ .nested = &.{
    .{ .name = "r", .type = .f32 },
    .{ .name = "g", .type = .f32 },
    .{ .name = "b", .type = .f32 },
} };

/// M22's additive material record. Version 1 content keeps its unlit default; the lit
/// fields are appended so old compiled packages can read through the current schema.
pub const material: Schema = .{
    .id = SchemaId.fromStringUnchecked(material_name),
    .version = 2,
    .fields = &.{
        .{ .name = "shading", .type = .id, .presence = .{ .default = .{ .id = core.ContentId.fromString("foundry:shading.unlit") } } },
        .{ .name = "base_color", .type = color_type, .presence = .{ .default = .{ .nested = &.{
            .{ .name = "r", .value = .{ .float = 1 } },
            .{ .name = "g", .value = .{ .float = 1 } },
            .{ .name = "b", .value = .{ .float = 1 } },
            .{ .name = "a", .value = .{ .float = 1 } },
        } } } },
        .{ .name = "base_color_texture", .type = .id, .presence = .optional },
        .{ .name = "alpha_mode", .type = .string, .presence = .{ .default = .{ .string = "opaque" } } },
        .{ .name = "alpha_cutoff", .type = .f32, .presence = .{ .default = .{ .float = 0.5 } } },
        .{ .name = "double_sided", .type = .bool, .presence = .{ .default = .{ .bool = false } } },
        .{ .name = "metallic", .type = .f32, .since = 2, .presence = .{ .default = .{ .float = 0 } } },
        .{ .name = "roughness", .type = .f32, .since = 2, .presence = .{ .default = .{ .float = 1 } } },
        .{ .name = "metallic_roughness_texture", .type = .id, .since = 2, .presence = .optional },
        .{ .name = "normal_texture", .type = .id, .since = 2, .presence = .optional },
        .{ .name = "normal_scale", .type = .f32, .since = 2, .presence = .{ .default = .{ .float = 1 } } },
        .{ .name = "occlusion_texture", .type = .id, .since = 2, .presence = .optional },
        .{ .name = "occlusion_strength", .type = .f32, .since = 2, .presence = .{ .default = .{ .float = 1 } } },
        .{ .name = "emissive", .type = emissive_type, .since = 2, .presence = .{ .default = .{ .nested = &.{
            .{ .name = "r", .value = .{ .float = 0 } },
            .{ .name = "g", .value = .{ .float = 0 } },
            .{ .name = "b", .value = .{ .float = 0 } },
        } } } },
        .{ .name = "emissive_texture", .type = .id, .since = 2, .presence = .optional },
        .{ .name = "emissive_strength", .type = .f32, .since = 2, .presence = .{ .default = .{ .float = 1 } } },
        .{ .name = "casts_shadow", .type = .bool, .since = 2, .presence = .{ .default = .{ .bool = true } } },
    },
};

pub const model_name = "foundry:model";

const vec3_type: data.FieldType = .{ .nested = &.{
    .{ .name = "x", .type = .f32 }, .{ .name = "y", .type = .f32 }, .{ .name = "z", .type = .f32 },
} };
const quat_type: data.FieldType = .{ .nested = &.{
    .{ .name = "x", .type = .f32 }, .{ .name = "y", .type = .f32 },
    .{ .name = "z", .type = .f32 }, .{ .name = "w", .type = .f32 },
} };
const model_slot_type: data.FieldType = .{ .nested = &.{
    .{ .name = "name", .type = .string },
    .{ .name = "material", .type = .id },
} };
const model_part_type: data.FieldType = .{ .nested = &.{
    .{ .name = "mesh", .type = .id },
    .{ .name = "submesh", .type = .u32 },
    .{ .name = "slot", .type = .u32 },
    .{ .name = "translation", .type = vec3_type },
    .{ .name = "rotation", .type = quat_type },
    .{ .name = "scale", .type = vec3_type },
} };
const model_slots_type: data.FieldType = .{ .list = &model_slot_type };
const model_parts_type: data.FieldType = .{ .list = &model_part_type };
const model_clip_type: data.FieldType = .{ .nested = &.{
    .{ .name = "name", .type = .string },
    .{ .name = "clip", .type = .id },
} };

/// A light a model places (`environment.md` §6.2): a `foundry:light` record and where it sits,
/// relative to the model's origin as a part is. No scale, because a light has none.
const model_light_type: data.FieldType = .{ .nested = &.{
    .{ .name = "light", .type = .id },
    .{ .name = "translation", .type = vec3_type },
    .{ .name = "rotation", .type = quat_type },
} };

/// Version 3 (M37, `collision-extras.md` §9) names the model's collision: a
/// `foundry:collision_mesh`, so a game finds what a model collides as from the model alone.
/// Version 4 (M41, ADR-0085) places lights, which a game submits through
/// `render3d.Content.modelLights`; none is drawn because a model is.
pub const model: Schema = .{
    .id = SchemaId.fromStringUnchecked(model_name),
    .version = 4,
    .fields = &.{
        .{ .name = "slots", .type = model_slots_type },
        .{ .name = "parts", .type = model_parts_type },
        .{ .name = "skeleton", .type = .id, .since = 2, .presence = .optional },
        .{ .name = "clips", .type = .{ .list = &model_clip_type }, .since = 2, .presence = .optional },
        .{ .name = "collision", .type = .id, .since = 3, .presence = .optional },
        .{ .name = "lights", .type = .{ .list = &model_light_type }, .since = 4, .presence = .optional },
    },
};

pub const model_import_name = "foundry:model_import";
const material_mapping_type: data.FieldType = .{ .nested = &.{
    .{ .name = "name", .type = .string },
    .{ .name = "material", .type = .id },
} };
const material_mappings_type: data.FieldType = .{ .list = &material_mapping_type };
const exclusion_name_type: data.FieldType = .string;

/// The build-only model authoring form (M20 Step 4); v2 adds opt-in collision (M23 Step 3);
/// v3 (M37, `collision-extras.md` §10) maps materials to surfaces in the derived collision, or
/// names a proxy instead; v4 (M41, `environment.md` §6.3) sets what glTF's
/// `KHR_lights_punctual` cannot say about a light, matched by the light's name. No runtime path
/// understands glTF or this record.
pub const model_import: Schema = .{
    .id = SchemaId.fromStringUnchecked(model_import_name),
    .version = 4,
    .fields = &.{
        .{ .name = source_field, .type = .string },
        .{ .name = "front", .type = .string, .presence = .{ .default = .{ .string = "-z" } } },
        .{ .name = "materials", .type = material_mappings_type, .presence = .optional },
        .{ .name = "collision", .type = .bool, .since = 2, .presence = .{ .default = .{ .bool = false } } },
        .{ .name = "collision_exclude", .type = .{ .list = &exclusion_name_type }, .since = 2, .presence = .optional },
        .{ .name = "surfaces", .type = surface_mappings_type, .since = 3, .presence = .optional },
        .{ .name = "collision_mesh", .type = .id, .since = 3, .presence = .optional },
        .{ .name = "lights", .type = .{ .list = &light_override_type }, .since = 4, .presence = .optional },
    },
};

/// What an imported light gains that glTF has no field for (`environment.md` §6.3).
const light_override_type: data.FieldType = .{ .nested = &.{
    .{ .name = "name", .type = .string },
    .{ .name = "casts_shadow", .type = .bool, .presence = .{ .default = .{ .bool = false } } },
    .{ .name = "source_radius", .type = .f32, .presence = .{ .default = .{ .float = 0 } } },
} };

/// What a glTF material's triangles collide as (`collision-extras.md` §10): a surface ID and
/// whether they are one-sided. `foundry:collision_import` and `foundry:model_import` version 3
/// share it.
const surface_mapping_type: data.FieldType = .{ .nested = &.{
    .{ .name = "material", .type = .string },
    .{ .name = "surface", .type = .id },
    .{ .name = "one_sided", .type = .bool, .presence = .{ .default = .{ .bool = false } } },
} };
pub const surface_mappings_type: data.FieldType = .{ .list = &surface_mapping_type };

pub const collision_import_name = "foundry:collision_import";
pub const collision_import_shape_field = "shape";
pub const collision_import_shape_mesh = "mesh";
pub const collision_import_shape_hull = "hull";

/// A proxy (`collision-extras.md` §9): collision authored apart from what is drawn, from a glTF
/// file, compiled into the `foundry:collision_mesh` of its own ID. Build-only, as
/// `foundry:model_import` is (ADR-0055), so no runtime path reads it. `front` and `exclude` are
/// `model_import`'s `front` and `collision_exclude`; `surfaces` maps materials to surfaces.
///
/// Version 2 (M38, `collision-scale.md` §7) adds `shape`: `mesh`, the default and all version 1
/// meant, or `hull`, which compiles into the `foundry:collision_hull` of its own ID instead.
///
/// No extension derives one: a `.gltf` derives a `model_import`, and a proxy is a choice an
/// author writes down.
pub const collision_import: Schema = .{
    .id = SchemaId.fromStringUnchecked(collision_import_name),
    .version = 2,
    .fields = &.{
        .{ .name = source_field, .type = .string },
        .{ .name = "front", .type = .string, .presence = .{ .default = .{ .string = "-z" } } },
        .{ .name = "exclude", .type = .{ .list = &exclusion_name_type }, .presence = .optional },
        .{ .name = "surfaces", .type = surface_mappings_type, .presence = .optional },
        .{ .name = collision_import_shape_field, .type = .string, .since = 2, .presence = .{ .default = .{ .string = collision_import_shape_mesh } } },
    },
};

pub const tilegrid_name = "foundry:tilegrid";

/// The runtime form's extension. Named, because the content compiler has to spell it when
/// it emits one and reading it out of the `kinds` table by index would make the table's
/// order load-bearing.
pub const tilegrid_extension = "fgrid";

/// A grid of tile ids: the bulk of a tilemap, kept out of content text.
///
/// The record is nothing but a `source`, because everything else about a grid — its width,
/// its height, its numbers — is in the file the source names, where a hundred thousand
/// integers belong (`tilemaps-and-collision.md` §9). What the grid *means* is a
/// `foundry:tilemap.layer`'s business, not this record's: the same grid drawn with two
/// tilesets is two layers over one asset.
pub const tilegrid: Schema = .{
    .id = SchemaId.fromStringUnchecked(tilegrid_name),
    .version = 1,
    .fields = &.{
        .{ .name = source_field, .type = .string },
    },
};

pub const sound_name = "foundry:sound";
pub const stream_field = "stream";

/// A decoded sound, loaded into the mixer's pool.
///
/// **Version 3, and version 1 and 2 content still loads** (I8). Version 1 was `source` alone, the
/// shape `foundry:texture` started with. M30 appended `stream` with a default when compressed
/// sounds arrived (`music.md` §4): whether a sound stays compressed and is decoded as it
/// plays is a choice of memory against latency, and the author is the one who knows which a
/// sound needs. A `.wav` or an `.ogg` derives this record; the loader picks the decoder by
/// the file's first bytes, never by its extension (ADR-0021). M31 appended how a sound is
/// mixed (`mixing.md` §4.1): the bus it plays on, its priority when voices run out, the
/// attenuation a spatial play uses, and a loop region in source frames. `mix.zig` decodes
/// and validates them.
///
/// The schema is here and the loader is in `audio`, by the split this file's header states:
/// `fpack` must know the record type without linking a mixer, and what a sound *is* to the
/// mixer is not a content concept.
pub const sound: Schema = .{
    .id = SchemaId.fromStringUnchecked(sound_name),
    .version = 3,
    .fields = &.{
        .{ .name = source_field, .type = .string },
        .{ .name = stream_field, .type = .bool, .since = 2, .presence = .{ .default = .{ .bool = false } } },
        .{ .name = "bus", .type = .id, .since = 3, .presence = .optional },
        .{ .name = "priority", .type = .u32, .since = 3, .presence = .{ .default = .{ .int = 128 } } },
        .{ .name = "attenuation", .type = .id, .since = 3, .presence = .optional },
        .{ .name = "loop_start", .type = .u64, .since = 3, .presence = .{ .default = .{ .int = 0 } } },
        .{ .name = "loop_end", .type = .u64, .since = 3, .presence = .{ .default = .{ .int = 0 } } },
    },
};

pub const script_name = "foundry:script";
pub const script_language = "lua-5.5";

/// One source file for a Tier 2 package.
///
/// The language is explicit because both the asset schema and the eventual script binding
/// are versioned boundaries (I8). It is required rather than defaulted: a package must not
/// silently change languages when a future runtime learns another one.
pub const script: Schema = .{
    .id = SchemaId.fromStringUnchecked(script_name),
    .version = 1,
    .fields = &.{
        .{ .name = source_field, .type = .string },
        .{ .name = language_field, .type = .string },
    },
};

/// Every asset kind the engine itself defines, in a fixed order.
///
/// Fixed because `fpack` walks it to decide what a file becomes, and I9 wants that answer to
/// depend on the package and nothing else.
pub const kinds = [_]Kind{
    .{ .name = texture_name, .schema = texture, .extensions = &.{"png"} },
    .{ .name = mesh_name, .schema = mesh, .extensions = &.{mesh_extension} },
    .{ .name = model_import_name, .schema = model_import, .extensions = &.{ "gltf", "glb" } },
    .{ .name = tilegrid_name, .schema = tilegrid, .extensions = &.{tilegrid_extension} },
    .{ .name = sound_name, .schema = sound, .extensions = &.{ "wav", "ogg" } },
    .{
        .name = script_name,
        .schema = script,
        .extensions = &.{"lua"},
        .derived_strings = &.{.{ .field = language_field, .value = script_language }},
    },
    .{ .name = collision_mesh_name, .schema = collision_mesh, .extensions = &.{collision_mesh_extension} },
    .{ .name = skeleton_name, .schema = skeleton, .extensions = &.{"fskel"} },
    .{ .name = animation_name, .schema = animation, .extensions = &.{"fanim"} },
    .{ .name = collision_hull_name, .schema = collision_hull, .extensions = &.{collision_hull_extension} },
    .{ .name = color_lut_name, .schema = color_lut, .extensions = &.{color_lut_extension} },
    .{ .name = font_name, .schema = font, .extensions = &.{font_extension} },
};

/// Engine-defined record schemas with no source bytes of their own.
pub const records = [_]Schema{ material, model, light.schema, environment.schema, tone.tone_schema, tone.grade_schema };

pub const light = @import("light.zig");
pub const light_name = light.name;
pub const environment = @import("environment.zig");
pub const environment_name = environment.name;
/// `foundry:tone` and `foundry:color_grade` (ADR-0093, `tone.md` §7.1, §8).
pub const tone = @import("tone.zig");
pub const tone_name = tone.tone_name;
pub const color_grade_name = tone.grade_name;

pub const color_lut_name = "foundry:color_lut";
/// The runtime form, compiled by `author` from a `.cube` file (`color_lut.zig`).
pub const color_lut_extension = "flut";
/// A display-referred colour table (`tone.md` §7.2, ADR-0093). The record is a `source` alone:
/// its size and entries are in the `.flut` it names.
pub const color_lut: Schema = .{
    .id = SchemaId.fromStringUnchecked(color_lut_name),
    .version = 1,
    .fields = &.{.{ .name = source_field, .type = .string }},
};

pub const font_name = "foundry:font";
/// The runtime form, compiled by `author` from a `.ttf` file (`font.zig`, `sfnt.zig`).
pub const font_extension = "ffnt";
/// A scalable font (`text.md` §3, ADR-0094). The record is a `source` alone: its outlines,
/// map, metrics and kerning are in the `.ffnt` it names.
pub const font: Schema = .{
    .id = SchemaId.fromStringUnchecked(font_name),
    .version = 1,
    .fields = &.{.{ .name = source_field, .type = .string }},
};

/// Engine-defined authoring records that are compiled into others and never shipped, beside
/// `foundry:model_import`, which is a kind because an extension derives it. The compiler checks
/// both into its private import package, so neither reaches an FPK.
pub const build_only = [_]Schema{collision_import};

/// The kind a file extension derives, or null if that extension is not an asset.
///
/// `extension` is without the dot and is matched case-sensitively, because derivation
/// transforms nothing (`assets.md` §3): `SPRITES.PNG` is not a `png`, and saying so is
/// better than guessing which half of the name to lowercase.
pub fn kindForExtension(extension: []const u8) ?*const Kind {
    for (&kinds) |*kind| {
        for (kind.extensions) |candidate| {
            if (std.mem.eql(u8, candidate, extension)) return kind;
        }
    }
    return null;
}

/// The kind a schema id names, or null if it is not an asset kind at all.
pub fn kindForSchema(schema_id: SchemaId) ?*const Kind {
    for (&kinds) |*kind| {
        if (kind.schema.id.eql(schema_id)) return kind;
    }
    return null;
}

/// Registers every engine-defined asset schema.
///
/// Called by `fpack` before it compiles a package and by the engine before it loads one, so
/// that both see the same record types. Registering them twice is not an error — the
/// registry accepts a declaration that agrees with what it holds (`content-schemas.md` §3).
pub fn registerAll(gpa: Allocator, registry: *Registry) (data.schema.RegisterError || Allocator.Error)!void {
    for (&kinds) |kind| _ = try registry.register(gpa, kind.schema);
    for (&records) |schema| _ = try registry.register(gpa, schema);
    for (&build_only) |schema| _ = try registry.register(gpa, schema);
}

/// A string field of `record`, read against `newest` and filled from its default when the
/// record's own package predates the field.
///
/// A loader is compiled against the newest schema it knows — the constants above — while a
/// record it is handed was laid out against whatever version its package shipped. That gap
/// is what I8's additive versioning is for, and this is the two-line composition that
/// closes it: `Fields` can only answer for the fields its own version had, and
/// `missingDefault` supplies the rest.
///
/// **Here rather than in `data`.** It composes two of that module's primitives and adds no
/// third; `data`'s surface is seen by mod authors and is a compatibility decision
/// (CLAUDE.md §7), so a convenience with one consumer lives with the consumer.
pub fn stringField(record: Record, newest: Schema, name: []const u8) ?[]const u8 {
    const index = newest.fieldIndex(name) orelse return null;
    // A malformed block is the package's problem, not this call's: report absence and let
    // the loader's own read of `source` be the one that refuses the record.
    if (record.fields.stringAt(index) catch null) |present| return present;
    return switch (record.missingDefault(newest, index) orelse return null) {
        .string => |text| text,
        else => null,
    };
}

/// `stringField`'s twin for a `bool`: the record's value, or the default its version lacked.
pub fn boolField(record: Record, newest: Schema, name: []const u8) ?bool {
    const index = newest.fieldIndex(name) orelse return null;
    if (record.fields.boolAt(index) catch null) |present| return present;
    return switch (record.missingDefault(newest, index) orelse return null) {
        .bool => |value| value,
        else => null,
    };
}

const testing = std.testing;

test "every asset kind has a source field, and it is field zero" {
    for (&kinds) |kind| {
        try testing.expectEqual(@as(?u32, 0), kind.schema.fieldIndex(source_field));
        try testing.expect(kind.schema.fields[0].type == .string);
        // Field zero is `source` in every version, because versioning is additive: a
        // reader of version 1 content finds it at the same offset a version 2 reader does.
        try testing.expectEqual(@as(u32, 1), kind.schema.fields[0].since);
    }
}

test "a field added after version 1 carries a default, or old content could not be read" {
    for (&kinds) |kind| {
        for (kind.schema.fields) |field| {
            if (field.since == 1) continue;
            try testing.expect(field.presence != .required);
        }
    }
}

test "extensions map to kinds, and nothing else does" {
    try testing.expect(kindForExtension("png") == &kinds[0]);
    try testing.expect(kindForExtension("fmesh") == &kinds[1]);
    try testing.expect(kindForExtension("gltf") == &kinds[2]);
    try testing.expect(kindForExtension("glb") == &kinds[2]);
    try testing.expect(kindForExtension("fgrid") == &kinds[3]);
    try testing.expect(kindForExtension("wav") == &kinds[4]);
    try testing.expect(kindForExtension("ogg") == &kinds[4]);
    try testing.expect(kindForExtension("lua") == &kinds[5]);
    try testing.expect(kindForExtension("fcol") == &kinds[6]);
    try testing.expect(kindForExtension("PNG") == null);
    try testing.expect(kindForExtension("txt") == null);
    try testing.expect(kindForExtension("") == null);
}

test "no two asset kinds claim the same extension" {
    // A file would otherwise become whichever kind is listed first, which is a coin toss
    // decided by the order of a table nobody thinks about.
    for (&kinds, 0..) |kind, i| {
        for (kind.extensions) |extension| {
            for (kinds[i + 1 ..]) |other| {
                for (other.extensions) |candidate| {
                    try testing.expect(!std.mem.eql(u8, extension, candidate));
                }
            }
        }
    }
}

test "a kind's name and its id are the same fact twice" {
    for (&kinds) |*kind| {
        try testing.expect(kind.schema.id.eql(SchemaId.fromStringUnchecked(kind.name)));
        try testing.expect(kindForSchema(kind.schema.id) == kind);
    }
    try testing.expect(kindForSchema(SchemaId.fromStringUnchecked("foundry:item")) == null);
}

test "every derived extra names a string field in its own schema" {
    for (&kinds) |kind| {
        for (kind.derived_strings) |extra| {
            const index = kind.schema.fieldIndex(extra.field).?;
            try testing.expect(kind.schema.fields[index].type == .string);
        }
    }
}

test "the engine's asset schemas register, and register twice without complaint" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);

    try registerAll(gpa, &registry);
    try testing.expectEqual(@as(u32, kinds.len + records.len + build_only.len), registry.count());

    // The engine registers these at startup and `fpack` registers them at compile time; a
    // process that does both must not be a conflict.
    try registerAll(gpa, &registry);
    try testing.expectEqual(@as(u32, kinds.len + records.len + build_only.len), registry.count());

    const found = registry.lookup(SchemaId.fromStringUnchecked("foundry:texture")).?;
    try testing.expectEqualStrings(source_field, found.fields[0].name);
}

fn compileRecords(source: []const u8, registry: *Registry, package: *data.Package, diags: *data.Diagnostics) !void {
    var document = try data.parser.parse(testing.allocator, "m20.fdt", source, .{ .namespace = "test" }, diags);
    defer document.deinit(testing.allocator);
    try package.addDocument(testing.allocator, &document, registry, diags);
}

test "M20 asset and model schemas accept their representative records and reject wrong types" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try registerAll(gpa, &registry);
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);

    try compileRecords(
        \\foundry:texture test:texture { source "a.png" }
        \\foundry:mesh test:mesh { source "a.fmesh" }
        \\foundry:material test:material { base_color { r 1 g 0.5 b 0 a 1 } }
        \\foundry:model test:model {
        \\  slots [{ name "main" material test:material }]
        \\  parts [{ mesh test:mesh submesh 0 slot 0
        \\           translation { x 0 y 0 z 0 }
        \\           rotation { x 0 y 0 z 0 w 1 }
        \\           scale { x 1 y 1 z 1 } }]
        \\}
        \\foundry:model_import test:import { source "model.glb" }
    , &registry, &package, &diags);
    try testing.expectEqual(@as(u32, 5), package.count());

    var bad_package = try data.Package.init(gpa, "test:bad", 1, .default);
    defer bad_package.deinit(gpa);
    var bad_diags: data.Diagnostics = .init(gpa, .default);
    defer bad_diags.deinit(gpa);
    try testing.expectError(error.ContentInvalid, compileRecords(
        \\foundry:material test:bad.material { double_sided "false" }
        \\foundry:model test:bad.model { slots [] parts [{ mesh "not-an-id" }] }
    , &registry, &bad_package, &bad_diags));
    try testing.expect(bad_diags.count() >= 2);
}

test "texture versions 1 and 2 extend to version 3 with the new defaults" {
    const gpa = testing.allocator;
    const older = [_]Schema{
        .{ .id = texture.id, .version = 1, .fields = texture.fields[0..1] },
        .{ .id = texture.id, .version = 2, .fields = texture.fields[0..3] },
    };
    for (older) |old| {
        var registry: Registry = .init(gpa, .default);
        defer registry.deinit(gpa);
        _ = try registry.register(gpa, old);
        var package = try data.Package.init(gpa, "test:package", 1, .default);
        defer package.deinit(gpa);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);
        try compileRecords("foundry:texture test:old { source \"old.png\" }", &registry, &package, &diags);
        _ = try registry.register(gpa, texture);

        const record = package.records()[0];
        const newest = registry.lookup(texture.id).?.*;
        try testing.expectEqualStrings("srgb", record.value(newest, 3).?.string);
        try testing.expect(!record.value(newest, 4).?.bool);
    }
}

test "material version 1 extends to version 2 without changing unlit content" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    _ = try registry.register(gpa, .{ .id = material.id, .version = 1, .fields = material.fields[0..6] });
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try compileRecords("foundry:material test:old { base_color { r 1 g 0.5 b 0 a 1 } }", &registry, &package, &diags);
    _ = try registry.register(gpa, material);
    const record = package.records()[0];
    try testing.expectEqual(core.ContentId.fromString("foundry:shading.unlit").hash, material.fields[0].presence.default.id.hash);
    try testing.expectEqual(@as(f64, 0), record.value(material, 6).?.float);
    try testing.expectEqual(@as(f64, 1), record.value(material, 7).?.float);
    try testing.expectEqual(@as(f64, 1), record.value(material, 10).?.float);
    try testing.expect(record.value(material, 16).?.bool);
}

test "model_import v1 extends to v2 with collision disabled and no exclusions" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    _ = try registry.register(gpa, .{ .id = model_import.id, .version = 1, .fields = model_import.fields[0..3] });
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try compileRecords("foundry:model_import test:old { source \"model.gltf\" }", &registry, &package, &diags);
    _ = try registry.register(gpa, model_import);
    try testing.expect(!package.records()[0].value(model_import, 3).?.bool);
    try testing.expect(package.records()[0].value(model_import, 4) == null);
}

test "model_import v2 extends to v3 with no surfaces and no proxy" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    _ = try registry.register(gpa, .{ .id = model_import.id, .version = 2, .fields = model_import.fields[0..5] });
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try compileRecords("foundry:model_import test:old { source \"model.gltf\" collision true }", &registry, &package, &diags);
    _ = try registry.register(gpa, model_import);
    try testing.expect(package.records()[0].value(model_import, 3).?.bool);
    try testing.expect(package.records()[0].value(model_import, 5) == null);
    try testing.expect(package.records()[0].value(model_import, 6) == null);
    try compileRecords(
        "foundry:model_import test:new { source \"model.gltf\" collision true surfaces [ { material \"Grass\" surface test:grass one_sided true } ] }",
        &registry,
        &package,
        &diags,
    );
    const entry = package.records()[1].value(model_import, 5).?.list[0].nested;
    try testing.expectEqualStrings("Grass", entry[0].value.string);
    try testing.expect(entry[2].value.bool);
    try compileRecords("foundry:model_import test:proxied { source \"model.gltf\" collision_mesh test:proxy }", &registry, &package, &diags);
    try testing.expect(package.records()[2].value(model_import, 6).?.id.eql(core.ContentId.fromString("test:proxy")));
}

test "model v2 reads under v3 with no collision, and v3 names one" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try registerAll(gpa, &registry);
    // A v2 model compiled against the v2 schema, as an older package holds it.
    var old_registry: Registry = .init(gpa, .default);
    defer old_registry.deinit(gpa);
    _ = try old_registry.register(gpa, .{ .id = model.id, .version = 2, .fields = model.fields[0..4] });
    _ = try old_registry.register(gpa, material);
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try compileRecords("foundry:model test:old { slots [] parts [] }", &old_registry, &package, &diags);
    try testing.expectEqual(@as(usize, 4), package.records()[0].values.len);
    try testing.expect(package.records()[0].value(model, 4) == null);
    try compileRecords("foundry:model test:new { slots [] parts [] collision test:new.collision }", &registry, &package, &diags);
    try testing.expectEqual(model.fields.len, package.records()[1].values.len);
    try testing.expect(package.records()[1].value(model, 4).?.id.eql(core.ContentId.fromString("test:new.collision")));
}

test "model v3 reads under v4 with no lights, and v4 places them" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try registerAll(gpa, &registry);
    var old_registry: Registry = .init(gpa, .default);
    defer old_registry.deinit(gpa);
    _ = try old_registry.register(gpa, .{ .id = model.id, .version = 3, .fields = model.fields[0..5] });
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    const lights = model.fieldIndex("lights").?;
    try compileRecords("foundry:model test:old { slots [] parts [] }", &old_registry, &package, &diags);
    try testing.expect(package.records()[0].value(model, lights) == null);
    try compileRecords(
        \\foundry:light test:lamp { kind "point" color { r 1 g 1 b 1 } intensity 10 }
        \\foundry:model test:new { slots [] parts [] lights [ { light test:lamp translation { x 0 y 2 z 0 } rotation { x 0 y 0 z 0 w 1 } } ] }
    , &registry, &package, &diags);
    const placed = package.records()[2].value(model, lights).?.list;
    try testing.expectEqual(@as(usize, 1), placed.len);
    try testing.expect(placed[0].nested[0].value.id.eql(core.ContentId.fromString("test:lamp")));
}

test "model_import v3 reads under v4 with no light overrides, and v4 sets them by name" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try registerAll(gpa, &registry);
    var old_registry: Registry = .init(gpa, .default);
    defer old_registry.deinit(gpa);
    _ = try old_registry.register(gpa, .{ .id = model_import.id, .version = 3, .fields = model_import.fields[0..7] });
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    const lights = model_import.fieldIndex("lights").?;
    try compileRecords("foundry:model_import test:old { source \"lamp.gltf\" }", &old_registry, &package, &diags);
    try testing.expect(package.records()[0].value(model_import, lights) == null);
    try compileRecords("foundry:model_import test:new { source \"lamp.gltf\" lights [ { name \"Bulb\" casts_shadow true } ] }", &registry, &package, &diags);
    const entry = package.records()[1].value(model_import, lights).?.list[0].nested;
    try testing.expectEqualStrings("Bulb", entry[0].value.string);
    try testing.expect(entry[1].value.bool);
    try testing.expectEqual(@as(f64, 0), entry[2].value.float);
}

test "collision_import v1 reads under v2 as a mesh, and v2 names its shape" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try registerAll(gpa, &registry);
    // A v1 import compiled against the v1 schema, as an older source tree's compiler saw it.
    var old_registry: Registry = .init(gpa, .default);
    defer old_registry.deinit(gpa);
    _ = try old_registry.register(gpa, .{ .id = collision_import.id, .version = 1, .fields = collision_import.fields[0..4] });
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try compileRecords("foundry:collision_import test:old { source \"old.gltf\" exclude [ \"Moss\" ] }", &old_registry, &package, &diags);
    const shape = collision_import.fieldIndex(collision_import_shape_field).?;
    try testing.expectEqual(@as(usize, 4), package.records()[0].values.len);
    // Read under version 2, the field it lacks is its default.
    try testing.expectEqualStrings(collision_import_shape_mesh, package.records()[0].value(collision_import, shape).?.string);
    try testing.expectEqual(@as(usize, 1), package.records()[0].value(collision_import, 2).?.list.len);
    try compileRecords(
        \\foundry:collision_import test:plain { source "plain.gltf" }
        \\foundry:collision_import test:boulder { source "boulder.gltf" shape "hull" }
    , &registry, &package, &diags);
    try testing.expectEqualStrings(collision_import_shape_mesh, package.records()[1].value(collision_import, shape).?.string);
    try testing.expectEqualStrings(collision_import_shape_hull, package.records()[2].value(collision_import, shape).?.string);

    var bad_package = try data.Package.init(gpa, "test:bad", 1, .default);
    defer bad_package.deinit(gpa);
    var bad_diags: data.Diagnostics = .init(gpa, .default);
    defer bad_diags.deinit(gpa);
    try testing.expectError(error.ContentInvalid, compileRecords("foundry:collision_import test:bad { source \"a.gltf\" shape hull }", &registry, &bad_package, &bad_diags));
    try testing.expect(bad_diags.count() >= 1);
}

test "collision_hull is a kind a .fhul derives" {
    const kind = kindForExtension(collision_hull_extension).?;
    try testing.expectEqualStrings(collision_hull_name, kind.name);
    try testing.expect(kind.schema.id.eql(collision_hull.id));
    try testing.expect(kindForExtension("FHUL") == null);
}

test "collision_import accepts a proxy record and refuses wrong types" {
    const gpa = testing.allocator;
    var registry: Registry = .init(gpa, .default);
    defer registry.deinit(gpa);
    try registerAll(gpa, &registry);
    var package = try data.Package.init(gpa, "test:package", 1, .default);
    defer package.deinit(gpa);
    var diags: data.Diagnostics = .init(gpa, .default);
    defer diags.deinit(gpa);
    try compileRecords(
        \\foundry:collision_import test:rock.proxy {
        \\  source "rock_proxy.gltf"
        \\  exclude [ "Moss" ]
        \\  surfaces [ { material "Stone" surface test:surface.stone } { material "Ledge" surface test:surface.wood one_sided true } ]
        \\}
        \\foundry:collision_import test:plain { source "plain.glb" }
    , &registry, &package, &diags);
    const proxy = package.records()[0];
    try testing.expectEqualStrings("-z", proxy.value(collision_import, 1).?.string);
    try testing.expectEqual(@as(usize, 2), proxy.value(collision_import, 3).?.list.len);
    try testing.expect(package.records()[1].value(collision_import, 3) == null);

    var bad_package = try data.Package.init(gpa, "test:bad", 1, .default);
    defer bad_package.deinit(gpa);
    var bad_diags: data.Diagnostics = .init(gpa, .default);
    defer bad_diags.deinit(gpa);
    try testing.expectError(error.ContentInvalid, compileRecords(
        \\foundry:collision_import test:bad.a { source "a.gltf" surfaces [ { material "M" surface "not-an-id" } ] }
        \\foundry:collision_import test:bad.b { source "b.gltf" surfaces [ { material "M" surface test:s one_sided "yes" } ] }
        \\foundry:collision_import test:bad.c { surfaces [] }
        \\foundry:model test:bad.d { slots [] parts [] collision "not-an-id" }
    , &registry, &bad_package, &bad_diags));
    try testing.expect(bad_diags.count() >= 4);
}
