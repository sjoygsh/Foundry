//! `FoundryApi_v1`, and the query function a mod is handed.
//!
//! This file is the Zig half of the header's table. The C half is the specification; this
//! one has to match it exactly, and `agreement.zig` is what proves it does — every field's
//! offset, in order, so a capability added to one and not the other fails the build rather
//! than shifting every pointer after it.
//!
//! **The table is a value, not an interface.** It is built once per host type at comptime,
//! lives in static storage, and is handed out by pointer. `get_api` is the only way a mod
//! reaches it, which is what makes ADR-0004's "added alongside, never replacing"
//! implementable: a `_v2` is a second struct beside this one and a host offers both.
//!
//! Design: `docs/design/public-abi.md` §3 and §4.

const std = @import("std");

const asset_calls = @import("calls_asset.zig");
const author_calls = @import("calls_author.zig");
const author_types = @import("author_types.zig");
const content_calls = @import("calls_content.zig");
const input_calls = @import("calls_input.zig");
const input_types = @import("input_types.zig");
const save_calls = @import("calls_save.zig");
const save_types = @import("save_types.zig");
const policy_calls = @import("calls_policy.zig");
const work_calls = @import("calls_work.zig");
const frame_calls = @import("calls_frame.zig");
const geometry_calls = @import("calls_geometry.zig");
const policy_types = @import("policy_types.zig");
const work_types = @import("work_types.zig");
const frame_types = @import("frame_types.zig");
const geometry_types = @import("geometry_types.zig");
const effects_calls = @import("calls_effects.zig");
const effects_types = @import("effects_types.zig");
const body_calls = @import("calls_bodies.zig");
const body_types = @import("body_types.zig");
const nav_calls = @import("calls_nav.zig");
const nav_types = @import("nav_types.zig");
const animation_calls = @import("calls_animation.zig");
const animation_types = @import("animation_types.zig");
const sound_calls = @import("calls_sound.zig");
const audio_types = @import("audio_types.zig");
const words_calls = @import("calls_words.zig");
const panel_calls = @import("calls_panels.zig");
const words_types = @import("words_types.zig");
const controls_calls = @import("calls_controls.zig");
const controls_types = @import("controls_types.zig");
const mod_calls = @import("calls_mods.zig");
const net_calls = @import("calls_net.zig");
const net_types = @import("net_types.zig");
const engine_calls = @import("calls_engine.zig");
const audio_calls = @import("calls_audio.zig");
const physics_calls = @import("calls_physics.zig");
const render_calls = @import("calls_render.zig");
const scene_calls = @import("calls_scene.zig");
const ui_calls = @import("calls_ui.zig");
const mod_types = @import("mod_types.zig");
const types = @import("types.zig");
const physics_types = @import("physics_types.zig");
const render_types = @import("render_types.zig");
const ui_types = @import("ui_types.zig");

const Asset = types.Asset;
const Bool = types.Bool;
const ComponentDesc = types.ComponentDesc;
const ComponentType = types.ComponentType;
const ContentId = types.ContentId;
const Cursor = types.Cursor;
const Entity = types.Entity;
const FieldType = types.FieldType;
const Package = types.Package;
const Record = types.Record;
const Schema = types.Schema;
const SchemaId = types.SchemaId;
const LogRecord = types.LogRecord;
const MemoryCounter = types.MemoryCounter;
const MemoryStats = types.MemoryStats;
const Mod = types.Mod;
const Result = types.Result;
const Str = types.Str;
const Texture = types.Texture;
const View = types.View;
const Voice = types.Voice;
const SystemDesc = types.SystemDesc;
const BodyDesc = physics_types.BodyDesc;
const Hit = physics_types.Hit;
const MoveResult = physics_types.MoveResult;
const QueryHit = physics_types.QueryHit;
const PhysicsVec2 = physics_types.Vec2;
const RenderCamera = render_types.Camera;
const RenderFont = render_types.Font;
const RenderSprite = render_types.Sprite;
const RenderStats = render_types.Stats;
const RenderTextOptions = render_types.TextOptions;
const RenderVec2 = render_types.Vec2;
const RenderViewDesc = render_types.ViewDesc;
const UiId = ui_types.Id;
const UiRect = ui_types.Rect;
const UiStyle = ui_types.Style;
const UiPlotOptions = ui_types.PlotOptions;
const UiImageSource = ui_types.ImageSource;
const UiReorderMove = ui_types.ReorderMove;

/// Everything a mod may call.
///
/// **Enumerations arrive as `i32`, never as a Zig enum**, and that is a rule rather than a
/// style. A value from the other side is untrusted, and an enum-typed parameter holding a
/// number the enum does not have is illegal behaviour in Zig before any validation can run —
/// so a number crosses as a number and is looked up. Enumerations *leaving* are enums,
/// because those the engine produces.
///
/// Field order is the contract. Append only, and never insert.
pub const Api_v1 = extern struct {
    version: u32,
    size: u32,

    // -- Results and logging -----------------------------------------------------------

    result_name: *const fn (result: i32) callconv(.c) Str,
    log_write: *const fn (self: Mod, level: i32, message: Str) callconv(.c) Result,
    log_next: *const fn (cursor: ?*Cursor, out: ?*LogRecord) callconv(.c) Result,

    // -- Content identity --------------------------------------------------------------

    id_from_string: *const fn (text: Str, out: ?*ContentId) callconv(.c) Result,
    id_to_string: *const fn (id: ContentId, out: ?*Str) callconv(.c) Result,
    id_copy_string: *const fn (id: ContentId, buffer: ?[*]u8, capacity: u64, needed: ?*u64) callconv(.c) Result,

    // -- The frame ---------------------------------------------------------------------

    frame_index: *const fn (out: ?*u64) callconv(.c) Result,
    frame_delta_ns: *const fn (out: ?*u64) callconv(.c) Result,
    elapsed_ns: *const fn (out: ?*u64) callconv(.c) Result,
    tick_delta_ns: *const fn (out: ?*u64) callconv(.c) Result,

    // -- The profiler ------------------------------------------------------------------

    scope_begin: *const fn (name: Str) callconv(.c) Result,
    scope_end: *const fn () callconv(.c) Result,

    // -- Memory ------------------------------------------------------------------------

    memory_counter_open: *const fn (self: Mod, name: Str, out: ?*MemoryCounter) callconv(.c) Result,
    memory_counter_set: *const fn (counter: MemoryCounter, stats: ?*const MemoryStats) callconv(.c) Result,

    // -- Content -----------------------------------------------------------------------

    content_generation: *const fn (out: ?*u64) callconv(.c) Result,
    content_find: *const fn (id: ContentId, out: ?*Record) callconv(.c) Result,
    content_next: *const fn (cursor: ?*Cursor, out: ?*Record) callconv(.c) Result,
    content_next_of_schema: *const fn (schema: SchemaId, cursor: ?*Cursor, out: ?*Record) callconv(.c) Result,

    // -- Reading a record --------------------------------------------------------------

    record_id: *const fn (record: Record, out: ?*ContentId) callconv(.c) Result,
    record_name: *const fn (record: Record, out: ?*Str) callconv(.c) Result,
    record_schema: *const fn (record: Record, out: ?*SchemaId) callconv(.c) Result,
    record_package: *const fn (record: Record, out: ?*Package) callconv(.c) Result,

    record_field_count: *const fn (record: Record, out: ?*u32) callconv(.c) Result,
    record_field_index: *const fn (record: Record, name: Str, out: ?*u32) callconv(.c) Result,
    record_field_name: *const fn (record: Record, field: u32, out: ?*Str) callconv(.c) Result,
    record_field_type: *const fn (record: Record, field: u32, out: ?*FieldType) callconv(.c) Result,
    record_field_present: *const fn (record: Record, field: u32, out: ?*Bool) callconv(.c) Result,

    record_get_bool: *const fn (record: Record, field: u32, out: ?*Bool) callconv(.c) Result,
    record_get_i64: *const fn (record: Record, field: u32, out: ?*i64) callconv(.c) Result,
    record_get_u64: *const fn (record: Record, field: u32, out: ?*u64) callconv(.c) Result,
    record_get_f32: *const fn (record: Record, field: u32, out: ?*f32) callconv(.c) Result,
    record_get_string: *const fn (record: Record, field: u32, out: ?*Str) callconv(.c) Result,
    record_copy_string: *const fn (record: Record, field: u32, buffer: ?[*]u8, capacity: u64, needed: ?*u64) callconv(.c) Result,
    record_get_id: *const fn (record: Record, field: u32, out: ?*ContentId) callconv(.c) Result,
    record_nested: *const fn (record: Record, field: u32, out: ?*Record) callconv(.c) Result,

    record_list_len: *const fn (record: Record, field: u32, out: ?*u32) callconv(.c) Result,
    record_list_get_i64: *const fn (record: Record, field: u32, index: u32, out: ?*i64) callconv(.c) Result,
    record_list_get_f32: *const fn (record: Record, field: u32, index: u32, out: ?*f32) callconv(.c) Result,
    record_list_get_string: *const fn (record: Record, field: u32, index: u32, out: ?*Str) callconv(.c) Result,
    record_list_get_id: *const fn (record: Record, field: u32, index: u32, out: ?*ContentId) callconv(.c) Result,
    record_list_nested: *const fn (record: Record, field: u32, index: u32, out: ?*Record) callconv(.c) Result,

    // -- Packages ----------------------------------------------------------------------

    package_count: *const fn (out: ?*u32) callconv(.c) Result,
    package_next: *const fn (cursor: ?*Cursor, out: ?*Package) callconv(.c) Result,
    package_find: *const fn (id: ContentId, out: ?*Package) callconv(.c) Result,
    package_id: *const fn (package: Package, out: ?*ContentId) callconv(.c) Result,
    package_name: *const fn (package: Package, out: ?*Str) callconv(.c) Result,
    package_version: *const fn (package: Package, out: ?*u32) callconv(.c) Result,
    package_order: *const fn (package: Package, out: ?*u32) callconv(.c) Result,

    // -- Schemas -----------------------------------------------------------------------

    schema_count: *const fn (out: ?*u32) callconv(.c) Result,
    schema_next: *const fn (cursor: ?*Cursor, out: ?*Schema) callconv(.c) Result,
    schema_find: *const fn (id: SchemaId, out: ?*Schema) callconv(.c) Result,
    schema_id: *const fn (schema: Schema, out: ?*SchemaId) callconv(.c) Result,
    schema_version: *const fn (schema: Schema, out: ?*u32) callconv(.c) Result,
    schema_field_count: *const fn (schema: Schema, out: ?*u32) callconv(.c) Result,
    schema_field_name: *const fn (schema: Schema, field: u32, out: ?*Str) callconv(.c) Result,
    schema_field_type: *const fn (schema: Schema, field: u32, out: ?*FieldType) callconv(.c) Result,

    // -- Assets ------------------------------------------------------------------------

    asset_acquire: *const fn (id: ContentId, out: ?*Asset) callconv(.c) Result,
    asset_release: *const fn (handle: Asset) callconv(.c) Result,
    asset_find: *const fn (id: ContentId, out: ?*Asset) callconv(.c) Result,
    asset_next: *const fn (cursor: ?*Cursor, out: ?*Asset) callconv(.c) Result,
    asset_content_id: *const fn (handle: Asset, out: ?*ContentId) callconv(.c) Result,
    asset_schema: *const fn (handle: Asset, out: ?*SchemaId) callconv(.c) Result,
    asset_refcount: *const fn (handle: Asset, out: ?*u32) callconv(.c) Result,

    // -- Scene -------------------------------------------------------------------------

    world_register_component: *const fn (self: Mod, desc: ?*const ComponentDesc, out: ?*ComponentType) callconv(.c) Result,
    world_find_component_type: *const fn (schema: SchemaId, out: ?*ComponentType) callconv(.c) Result,
    world_component_type_next: *const fn (cursor: ?*Cursor, out: ?*ComponentType) callconv(.c) Result,
    world_component_type_schema: *const fn (t: ComponentType, out: ?*SchemaId) callconv(.c) Result,
    world_component_type_name: *const fn (t: ComponentType, out: ?*Str) callconv(.c) Result,
    world_component_type_size: *const fn (t: ComponentType, out: ?*u32) callconv(.c) Result,
    world_component_type_alignment: *const fn (t: ComponentType, out: ?*u32) callconv(.c) Result,
    world_component_type_count: *const fn (t: ComponentType, out: ?*u32) callconv(.c) Result,
    world_component_type_savable: *const fn (t: ComponentType, out: ?*Bool) callconv(.c) Result,

    world_create_entity: *const fn (out: ?*Entity) callconv(.c) Result,
    world_destroy_entity: *const fn (entity: Entity) callconv(.c) Result,
    world_contains: *const fn (entity: Entity, out: ?*Bool) callconv(.c) Result,
    world_entity_count: *const fn (out: ?*u32) callconv(.c) Result,
    world_next_entity: *const fn (cursor: ?*Cursor, out: ?*Entity) callconv(.c) Result,

    world_add_component: *const fn (entity: Entity, t: ComponentType, initial: ?[*]const u8, initial_size: u32) callconv(.c) Result,
    world_remove_component: *const fn (entity: Entity, t: ComponentType) callconv(.c) Result,
    world_has_component: *const fn (entity: Entity, t: ComponentType, out: ?*Bool) callconv(.c) Result,

    world_register_system: *const fn (self: Mod, desc: ?*const SystemDesc) callconv(.c) Result,
    world_query_begin: *const fn (wanted: ?[*]const ComponentType, count: u32, out: ?*Cursor) callconv(.c) Result,
    world_query_next: *const fn (cursor: ?*Cursor, out: ?*Entity) callconv(.c) Result,

    world_spawn: *const fn (template: ContentId, out: ?*Entity) callconv(.c) Result,
    world_spawn_scene: *const fn (id: ContentId, out: ?*u32) callconv(.c) Result,
    world_read_component: *const fn (entity: Entity, t: ComponentType, out: ?*Record) callconv(.c) Result,
    world_component_bytes: *const fn (self: Mod, entity: Entity, t: ComponentType, out: ?*?*anyopaque, size: ?*u32) callconv(.c) Result,

    // -- Render2d ---------------------------------------------------------------------

    render_texture_of_asset: *const fn (asset: Asset, out: ?*Texture) callconv(.c) Result,
    render_destroy_texture: *const fn (texture: Texture) callconv(.c) Result,
    render_draw_sprite: *const fn (sprite: ?*const RenderSprite) callconv(.c) Result,
    render_draw_text: *const fn (font: ?*const RenderFont, text: Str, options: ?*const RenderTextOptions) callconv(.c) Result,
    render_add_view: *const fn (desc: ?*const RenderViewDesc, out: ?*View) callconv(.c) Result,
    render_select_view: *const fn (view: View) callconv(.c) Result,
    render_camera_get: *const fn (out: ?*RenderCamera) callconv(.c) Result,
    render_camera_set: *const fn (camera: ?*const RenderCamera) callconv(.c) Result,
    render_world_to_screen: *const fn (world: RenderVec2, out: ?*RenderVec2) callconv(.c) Result,
    render_screen_to_world: *const fn (screen: RenderVec2, out: ?*RenderVec2) callconv(.c) Result,
    render_stats: *const fn (out: ?*RenderStats) callconv(.c) Result,

    // -- UI ---------------------------------------------------------------------------

    ui_begin: *const fn (viewport: ?*const UiRect) callconv(.c) Result,
    ui_end: *const fn () callconv(.c) Result,
    ui_push_id: *const fn (id: UiId) callconv(.c) Result,
    ui_pop_id: *const fn () callconv(.c) Result,
    ui_begin_panel: *const fn (id: UiId, bounds: ?*const UiRect) callconv(.c) Result,
    ui_end_panel: *const fn () callconv(.c) Result,
    ui_begin_row: *const fn (id: UiId, height: f32) callconv(.c) Result,
    ui_end_row: *const fn () callconv(.c) Result,
    ui_begin_scroll: *const fn (id: UiId, bounds: ?*const UiRect, content: f32) callconv(.c) Result,
    ui_end_scroll: *const fn () callconv(.c) Result,
    ui_label: *const fn (text: Str) callconv(.c) Result,
    ui_button: *const fn (id: UiId, text: Str, out: ?*Bool) callconv(.c) Result,
    ui_checkbox: *const fn (id: UiId, text: Str, checked: ?*Bool, changed: ?*Bool) callconv(.c) Result,
    ui_slider: *const fn (id: UiId, text: Str, value: ?*f32, min: f32, max: f32, changed: ?*Bool) callconv(.c) Result,
    ui_slider_int: *const fn (id: UiId, text: Str, value: ?*i32, min: i32, max: i32, changed: ?*Bool) callconv(.c) Result,
    ui_separator: *const fn () callconv(.c) Result,
    ui_spacer: *const fn (size: f32) callconv(.c) Result,
    ui_collapsing_header: *const fn (id: UiId, text: Str, open: ?*Bool) callconv(.c) Result,
    ui_text_field: *const fn (id: UiId, buffer: ?[*]u8, capacity: u64, length: ?*u64, changed: ?*Bool) callconv(.c) Result,
    ui_plot: *const fn (samples: ?[*]const f32, count: u64, options: ?*const UiPlotOptions) callconv(.c) Result,
    ui_style_get: *const fn (out: ?*UiStyle) callconv(.c) Result,
    ui_style_set: *const fn (style: ?*const UiStyle) callconv(.c) Result,
    ui_wants_keyboard: *const fn (out: ?*Bool) callconv(.c) Result,
    ui_wants_pointer: *const fn (out: ?*Bool) callconv(.c) Result,

    // -- Audio ------------------------------------------------------------------------

    audio_play: *const fn (id: ContentId, gain: f32, pan: f32, pitch: f32, looping: Bool, out: ?*Voice) callconv(.c) Result,
    audio_stop: *const fn (voice: Voice) callconv(.c) Result,
    audio_set_gain: *const fn (voice: Voice, gain: f32) callconv(.c) Result,
    audio_set_pan: *const fn (voice: Voice, pan: f32) callconv(.c) Result,
    audio_set_pitch: *const fn (voice: Voice, pitch: f32) callconv(.c) Result,
    audio_set_master_gain: *const fn (gain: f32) callconv(.c) Result,

    // -- Physics2d --------------------------------------------------------------------

    physics_create_body: *const fn (desc: ?*const BodyDesc, out: ?*types.Body) callconv(.c) Result,
    physics_destroy_body: *const fn (body: types.Body) callconv(.c) Result,
    physics_move_body: *const fn (body: types.Body, motion: PhysicsVec2, hits: ?[*]Hit, capacity: u32, out: ?*MoveResult) callconv(.c) Result,
    physics_query_point: *const fn (point: PhysicsVec2, mask: u32, hits: ?[*]QueryHit, capacity: u32, count: ?*u32, total: ?*u32) callconv(.c) Result,
    physics_query_aabb: *const fn (min: PhysicsVec2, max: PhysicsVec2, mask: u32, hits: ?[*]QueryHit, capacity: u32, count: ?*u32, total: ?*u32) callconv(.c) Result,
    physics_query_ray: *const fn (from: PhysicsVec2, to: PhysicsVec2, mask: u32, hits: ?[*]Hit, capacity: u32, count: ?*u32, total: ?*u32) callconv(.c) Result,
    physics_body_contacts: *const fn (body: types.Body, hits: ?[*]QueryHit, capacity: u32, count: ?*u32, total: ?*u32) callconv(.c) Result,
};

/// ABI v2 is the complete, flat v1 surface followed by typed script-source copying.
/// Constructing its type from v1's fields is intentional: it makes changing a common
/// field's type or relative position in only one Zig table impossible, while the independent
/// hand-written C header and agreement translation unit still prove the public contract.
const ScriptSourceCopy = *const fn (
    asset: Asset,
    buffer: ?[*]u8,
    capacity: u64,
    needed: ?*u64,
    revision: ?*u64,
) callconv(.c) Result;

const api_v1_fields = @typeInfo(Api_v1).@"struct".fields;
const api_v2_names = blk: {
    var names: [api_v1_fields.len + 1][:0]const u8 = undefined;
    for (api_v1_fields, 0..) |field, i| names[i] = field.name;
    names[api_v1_fields.len] = "script_source_copy";
    break :blk names;
};
const api_v2_types = blk: {
    var field_types: [api_v1_fields.len + 1]type = undefined;
    for (api_v1_fields, 0..) |field, i| field_types[i] = field.type;
    field_types[api_v1_fields.len] = ScriptSourceCopy;
    break :blk field_types;
};

pub const Api_v2 = @Struct(
    .@"extern",
    null,
    &api_v2_names,
    &api_v2_types,
    &@splat(.{}),
);

fn extendV1(v1: Api_v1, script_source_copy: ScriptSourceCopy) Api_v2 {
    var v2: Api_v2 = undefined;
    inline for (@typeInfo(Api_v1).@"struct".fields) |field| {
        @field(v2, field.name) = @field(v1, field.name);
    }
    v2.version = types.api_version_2;
    v2.size = @sizeOf(Api_v2);
    v2.script_source_copy = script_source_copy;
    return v2;
}

/// ABI v3 is the whole v2 surface followed by mod management, content themes and the game
/// widget set. The final public table is still flat; this tail exists only to build its type
/// and value without duplicating the frozen v2 declarations in Zig.
const Api_v3_tail = extern struct {
    mods_installed_next: *const fn (?*Cursor, ?*mod_types.Info) callconv(.c) Result,
    mods_pending_next: *const fn (?*Cursor, ?*mod_types.Pending) callconv(.c) Result,
    mods_requirement_next: *const fn (ContentId, ?*Cursor, ?*mod_types.Requirement) callconv(.c) Result,
    mods_conflict_next: *const fn (ContentId, ?*Cursor, ?*mod_types.Conflict) callconv(.c) Result,
    mods_provider_next: *const fn (ContentId, ?*Cursor, ?*mod_types.Provider) callconv(.c) Result,
    mods_profile_next: *const fn (?*Cursor, ?*mod_types.Profile) callconv(.c) Result,
    mods_profile_active: *const fn (?*mod_types.ProfileState) callconv(.c) Result,
    mods_set_enabled: *const fn (ContentId, Bool) callconv(.c) Result,
    mods_move: *const fn (ContentId, u32) callconv(.c) Result,
    mods_revert: *const fn () callconv(.c) Result,
    mods_apply: *const fn () callconv(.c) Result,
    mods_profile_create: *const fn (Str, ?*u32) callconv(.c) Result,
    mods_profile_copy: *const fn (u32, Str, ?*u32) callconv(.c) Result,
    mods_profile_rename: *const fn (u32, Str) callconv(.c) Result,
    mods_profile_delete: *const fn (u32) callconv(.c) Result,
    mods_profile_select: *const fn (u32) callconv(.c) Result,

    ui_theme_resolve: *const fn (ContentId, ?*types.Theme) callconv(.c) Result,
    ui_theme_push: *const fn (types.Theme) callconv(.c) Result,
    ui_theme_pop: *const fn () callconv(.c) Result,
    ui_begin_disabled: *const fn () callconv(.c) Result,
    ui_end_disabled: *const fn () callconv(.c) Result,
    ui_region_remaining: *const fn (?*UiRect) callconv(.c) Result,
    ui_tabs: *const fn (ui_types.Id, ?[*]const Str, u32, ?*u32) callconv(.c) Result,
    ui_selectable: *const fn (ui_types.Id, Str, Bool, ?*Bool) callconv(.c) Result,
    ui_reorder_list: *const fn (ui_types.Id, ?*const UiRect, u32, ?*UiReorderMove) callconv(.c) Result,
    ui_reorder_button: *const fn (ui_types.Id, Str, u32, u32, i32, ?*UiReorderMove) callconv(.c) Result,
    ui_icon: *const fn (Str, ui_types.Vec2, ui_types.Color, ?*Bool) callconv(.c) Result,
    ui_image: *const fn (?*const UiImageSource, ui_types.Vec2, ui_types.Color) callconv(.c) Result,
};

/// ABI v4 is the whole v3 surface followed by authoring (ADR-0042, `editor.md` §9).
///
/// Forty-seven calls, frozen in that document's Step 5 Resolution before any of them was
/// written, because the editor is the first consumer and a surface designed alongside its
/// only client is a surface shaped by that client's convenience. The groups are the ones §9
/// names: workspaces, documents, the schema tree, the source tree, commands, persistence,
/// diagnostics and products.
const Api_v4_tail = extern struct {
    author_workspace_next: *const fn (?*Cursor, ?*types.Workspace) callconv(.c) Result,
    author_workspace_info: *const fn (types.Workspace, ?*author_types.WorkspaceInfo) callconv(.c) Result,
    author_workspace_revision: *const fn (types.Workspace, ?*u64) callconv(.c) Result,
    author_workspace_limits: *const fn (types.Workspace, ?*author_types.Limits) callconv(.c) Result,

    author_document_next: *const fn (types.Workspace, ?*Cursor, ?*types.Document) callconv(.c) Result,
    author_document_info: *const fn (types.Document, ?*author_types.DocumentInfo) callconv(.c) Result,
    author_document_create: *const fn (types.Workspace, u64, Str, ?*types.Document) callconv(.c) Result,
    author_document_refresh: *const fn (types.Document, u64, ?*u64) callconv(.c) Result,
    author_document_discard: *const fn (types.Document, u64, ?*u64) callconv(.c) Result,
    author_document_copy_source: *const fn (types.Document, ?[*]u8, u64, ?*u64) callconv(.c) Result,

    author_schema_next: *const fn (types.Workspace, ?*Cursor, ?*types.SchemaNode) callconv(.c) Result,
    author_schema_find: *const fn (types.Workspace, Str, ?*types.SchemaNode) callconv(.c) Result,
    author_schema_node_info: *const fn (types.SchemaNode, ?*author_types.SchemaNodeInfo) callconv(.c) Result,
    author_schema_node_child: *const fn (types.SchemaNode, u32, ?*types.SchemaNode) callconv(.c) Result,
    author_schema_node_default: *const fn (types.SchemaNode, ?*types.SourceNode) callconv(.c) Result,

    author_record_next: *const fn (types.Document, ?*Cursor, ?*types.SourceNode) callconv(.c) Result,
    author_dependency_next: *const fn (types.Workspace, ?*Cursor, ?*author_types.PackageInfo) callconv(.c) Result,
    author_dependency_record_next: *const fn (types.Workspace, u32, ?*Cursor, ?*types.SourceNode) callconv(.c) Result,
    author_preview_record_next: *const fn (types.Workspace, ?*Cursor, ?*types.SourceNode) callconv(.c) Result,
    author_node_info: *const fn (types.SourceNode, ?*author_types.NodeInfo) callconv(.c) Result,
    author_node_child: *const fn (types.SourceNode, u32, ?*types.SourceNode) callconv(.c) Result,
    author_node_field: *const fn (types.SourceNode, Str, ?*types.SourceNode) callconv(.c) Result,
    author_node_scalar: *const fn (types.SourceNode, ?*author_types.Value) callconv(.c) Result,
    author_node_copy_text: *const fn (types.SourceNode, ?[*]u8, u64, ?*u64) callconv(.c) Result,

    author_record_create: *const fn (types.Document, u64, Str, Str, ?*author_types.Edit) callconv(.c) Result,
    author_record_duplicate: *const fn (types.SourceNode, types.Document, u64, Str, ?*author_types.Edit) callconv(.c) Result,
    author_record_override: *const fn (types.SourceNode, types.Document, u64, ?*author_types.Edit) callconv(.c) Result,
    author_record_delete: *const fn (types.SourceNode, u64, ?*author_types.Edit) callconv(.c) Result,
    author_value_set: *const fn (types.SourceNode, u64, ?*const author_types.Value, ?*author_types.Edit) callconv(.c) Result,
    author_value_unset: *const fn (types.SourceNode, u64, ?*author_types.Edit) callconv(.c) Result,
    author_list_insert: *const fn (types.SourceNode, u64, u32, ?*const author_types.Value, ?*author_types.Edit) callconv(.c) Result,
    author_list_remove: *const fn (types.SourceNode, u64, u32, ?*author_types.Edit) callconv(.c) Result,
    author_list_move: *const fn (types.SourceNode, u64, u32, u32, ?*author_types.Edit) callconv(.c) Result,
    author_undo: *const fn (types.Workspace, u64, ?*author_types.Edit) callconv(.c) Result,
    author_redo: *const fn (types.Workspace, u64, ?*author_types.Edit) callconv(.c) Result,

    author_save_document: *const fn (types.Document, u64, ?*author_types.SaveResult) callconv(.c) Result,
    author_save_all: *const fn (types.Workspace, u64, ?*author_types.SaveAll) callconv(.c) Result,
    author_save_entry_next: *const fn (types.Workspace, ?*Cursor, ?*author_types.SaveEntry) callconv(.c) Result,

    author_validate: *const fn (types.Workspace, u64) callconv(.c) Result,
    author_diagnostic_next: *const fn (types.Workspace, ?*Cursor, ?*author_types.Diagnostic) callconv(.c) Result,

    author_build: *const fn (types.Workspace, u64, ?*types.Build) callconv(.c) Result,
    author_build_info: *const fn (types.Build, ?*author_types.BuildInfo) callconv(.c) Result,
    author_build_release: *const fn (types.Build) callconv(.c) Result,
    author_export_next: *const fn (types.Workspace, ?*Cursor, ?*author_types.ExportInfo) callconv(.c) Result,
    author_build_export: *const fn (types.Build, u32, ?*u32) callconv(.c) Result,
    author_preview_activate: *const fn (types.Build) callconv(.c) Result,
    author_preview_info: *const fn (types.Workspace, ?*author_types.PreviewInfo) callconv(.c) Result,
};

const api_v2_fields = @typeInfo(Api_v2).@"struct".fields;
const api_v3_tail_fields = @typeInfo(Api_v3_tail).@"struct".fields;
const api_v3_names = blk: {
    var names: [api_v2_fields.len + api_v3_tail_fields.len][:0]const u8 = undefined;
    for (api_v2_fields, 0..) |field, i| names[i] = field.name;
    for (api_v3_tail_fields, api_v2_fields.len..) |field, i| names[i] = field.name;
    break :blk names;
};
const api_v3_types = blk: {
    var field_types: [api_v2_fields.len + api_v3_tail_fields.len]type = undefined;
    for (api_v2_fields, 0..) |field, i| field_types[i] = field.type;
    for (api_v3_tail_fields, api_v2_fields.len..) |field, i| field_types[i] = field.type;
    break :blk field_types;
};

pub const Api_v3 = @Struct(
    .@"extern",
    null,
    &api_v3_names,
    &api_v3_types,
    &@splat(.{}),
);

fn extendV2(v2: Api_v2, tail: Api_v3_tail) Api_v3 {
    var v3: Api_v3 = undefined;
    inline for (api_v2_fields) |field| @field(v3, field.name) = @field(v2, field.name);
    inline for (api_v3_tail_fields) |field| @field(v3, field.name) = @field(tail, field.name);
    v3.version = types.api_version_3;
    v3.size = @sizeOf(Api_v3);
    return v3;
}

const api_v3_fields = @typeInfo(Api_v3).@"struct".fields;
const api_v4_tail_fields = @typeInfo(Api_v4_tail).@"struct".fields;
const api_v4_names = blk: {
    var names: [api_v3_fields.len + api_v4_tail_fields.len][:0]const u8 = undefined;
    for (api_v3_fields, 0..) |field, i| names[i] = field.name;
    for (api_v4_tail_fields, api_v3_fields.len..) |field, i| names[i] = field.name;
    break :blk names;
};
const api_v4_types = blk: {
    var field_types: [api_v3_fields.len + api_v4_tail_fields.len]type = undefined;
    for (api_v3_fields, 0..) |field, i| field_types[i] = field.type;
    for (api_v4_tail_fields, api_v3_fields.len..) |field, i| field_types[i] = field.type;
    break :blk field_types;
};

pub const Api_v4 = @Struct(
    .@"extern",
    null,
    &api_v4_names,
    &api_v4_types,
    &@splat(.{}),
);

fn extendV3(v3: Api_v3, tail: Api_v4_tail) Api_v4 {
    var v4: Api_v4 = undefined;
    inline for (api_v3_fields) |field| @field(v4, field.name) = @field(v3, field.name);
    inline for (api_v4_tail_fields) |field| @field(v4, field.name) = @field(tail, field.name);
    v4.version = types.api_version_4;
    v4.size = @sizeOf(Api_v4);
    return v4;
}

/// Networking, published: `networking.md` §8 and its Step 5 Resolution, which froze these
/// 22 calls before any was written. The host owns, grants and pumps the service; these only
/// translate. The groups are §8's: grants, sessions, channels, starting, peers, events and
/// stats, initial state, sending, receiving and admission.
const Api_v5_tail = extern struct {
    net_grant_next: *const fn (?*Cursor, ?*net_types.GrantInfo) callconv(.c) Result,

    net_session_create: *const fn (ContentId, ?*types.NetSession) callconv(.c) Result,
    net_session_close: *const fn (types.NetSession) callconv(.c) Result,
    net_session_info: *const fn (types.NetSession, ?*net_types.SessionInfo) callconv(.c) Result,

    net_channel_register: *const fn (types.NetSession, ?*const net_types.ChannelDesc) callconv(.c) Result,
    net_channel_next: *const fn (types.NetSession, ?*Cursor, ?*net_types.ChannelDesc) callconv(.c) Result,

    net_session_listen: *const fn (types.NetSession) callconv(.c) Result,
    net_session_connect: *const fn (types.NetSession, ?*types.NetPeer) callconv(.c) Result,

    net_peer_next: *const fn (types.NetSession, ?*Cursor, ?*types.NetPeer) callconv(.c) Result,
    net_peer_info: *const fn (types.NetPeer, ?*net_types.PeerInfo) callconv(.c) Result,
    net_peer_disconnect: *const fn (types.NetPeer, i32) callconv(.c) Result,

    net_event_next: *const fn (?*net_types.Event) callconv(.c) Result,
    net_stats: *const fn (?*net_types.Stats) callconv(.c) Result,

    net_baseline_send: *const fn (types.NetPeer, u64, ?[*]const u8, u32) callconv(.c) Result,
    net_baseline_acknowledge: *const fn (types.NetPeer, u64, u64) callconv(.c) Result,

    net_state_publish: *const fn (types.NetPeer, u64, ?[*]const u8, u32) callconv(.c) Result,
    net_command_send: *const fn (types.NetPeer, ContentId, ?[*]const u8, u32, ?*u64) callconv(.c) Result,

    net_delivery_next: *const fn (types.NetPeer, ?*net_types.Delivery) callconv(.c) Result,
    net_delivery_take: *const fn (types.NetPeer, ?[*]u8, u64, ?*u64, ?*net_types.Delivery) callconv(.c) Result,

    net_batch_admit: *const fn (types.NetSession, u64, ?*u32) callconv(.c) Result,
    net_batch_command: *const fn (types.NetSession, u32, ?*net_types.Command) callconv(.c) Result,
    net_batch_copy: *const fn (types.NetSession, u32, ?[*]u8, u64, ?*u64) callconv(.c) Result,
};

const api_v4_fields = @typeInfo(Api_v4).@"struct".fields;
const api_v5_tail_fields = @typeInfo(Api_v5_tail).@"struct".fields;
const api_v5_names = blk: {
    var names: [api_v4_fields.len + api_v5_tail_fields.len][:0]const u8 = undefined;
    for (api_v4_fields, 0..) |field, i| names[i] = field.name;
    for (api_v5_tail_fields, api_v4_fields.len..) |field, i| names[i] = field.name;
    break :blk names;
};
const api_v5_types = blk: {
    var field_types: [api_v4_fields.len + api_v5_tail_fields.len]type = undefined;
    for (api_v4_fields, 0..) |field, i| field_types[i] = field.type;
    for (api_v5_tail_fields, api_v4_fields.len..) |field, i| field_types[i] = field.type;
    break :blk field_types;
};

pub const Api_v5 = @Struct(
    .@"extern",
    null,
    &api_v5_names,
    &api_v5_types,
    &@splat(.{}),
);

fn extendV4(v4: Api_v4, tail: Api_v5_tail) Api_v5 {
    var v5: Api_v5 = undefined;
    inline for (api_v4_fields) |field| @field(v5, field.name) = @field(v4, field.name);
    inline for (api_v5_tail_fields) |field| @field(v5, field.name) = @field(tail, field.name);
    v5.version = types.api_version_5;
    v5.size = @sizeOf(Api_v5);
    return v5;
}

const d3 = @import("public3d_types.zig");
const public3d_calls = @import("calls_public3d.zig");
const Api_v6_tail = extern struct {
    render3d_instance_create: *const fn (types.Mod, ContentId, ?*const d3.Mat4, ?*d3.Instance) callconv(.c) Result,
    render3d_instance_destroy: *const fn (d3.Instance) callconv(.c) Result,
    render3d_instance_set_world: *const fn (d3.Instance, ?*const d3.Mat4) callconv(.c) Result,
    render3d_instance_set_material: *const fn (d3.Instance, u32, ContentId) callconv(.c) Result,
    render3d_instance_set_visible: *const fn (d3.Instance, Bool) callconv(.c) Result,
    render3d_light_create: *const fn (types.Mod, ?*const d3.Light3D, ?*d3.Light) callconv(.c) Result,
    render3d_light_set: *const fn (d3.Light, ?*const d3.Light3D) callconv(.c) Result,
    render3d_light_destroy: *const fn (d3.Light) callconv(.c) Result,
    render3d_camera_get: *const fn (?*d3.Camera3D) callconv(.c) Result,
    world_transform_get: *const fn (Entity, ?*d3.Transform) callconv(.c) Result,
    world_transform_set: *const fn (Entity, ?*const d3.Transform) callconv(.c) Result,
    world_parent_get: *const fn (Entity, ?*Entity) callconv(.c) Result,
    world_parent_set: *const fn (Entity, Entity, i32) callconv(.c) Result,
    world_world_transform: *const fn (Entity, ?*d3.Mat4) callconv(.c) Result,
    physics3d_raycast: *const fn (d3.Vec3, d3.Vec3, f32, ?*const d3.Filter3D, ?*d3.RayHit3D, ?*Bool) callconv(.c) Result,
    physics3d_shape_cast: *const fn (?*const d3.Shape3D, ?*const d3.Pose3D, d3.Vec3, ?*const d3.Filter3D, ?*d3.Hit3D, ?*Bool) callconv(.c) Result,
    physics3d_overlap: *const fn (?*const d3.Shape3D, ?*const d3.Pose3D, ?*const d3.Filter3D, ?[*]d3.Overlap3D, u32, ?*u32, ?*u32) callconv(.c) Result,
    physics3d_body_create: *const fn (types.Mod, ?*const d3.Body3DDesc, ?*d3.Body3D) callconv(.c) Result,
    physics3d_body_destroy: *const fn (d3.Body3D) callconv(.c) Result,
    physics3d_body_set_pose: *const fn (d3.Body3D, ?*const d3.Pose3D) callconv(.c) Result,
    physics3d_body_set_filter: *const fn (d3.Body3D, u32, u32) callconv(.c) Result,
    physics3d_body_get: *const fn (d3.Body3D, ?*d3.Body3DDesc) callconv(.c) Result,
    physics3d_character_create: *const fn (types.Mod, ?*const d3.CharacterConfig, d3.Vec3, u64, ?*d3.Character) callconv(.c) Result,
    physics3d_character_destroy: *const fn (d3.Character) callconv(.c) Result,
    physics3d_character_move: *const fn (d3.Character, d3.Vec3, ?*d3.CharacterMove) callconv(.c) Result,
    physics3d_character_set_feet: *const fn (d3.Character, d3.Vec3) callconv(.c) Result,
    physics3d_character_feet: *const fn (d3.Character, ?*d3.Vec3) callconv(.c) Result,
    physics3d_character_body: *const fn (d3.Character, ?*d3.Body3D) callconv(.c) Result,
};
const api_v5_fields = @typeInfo(Api_v5).@"struct".fields;
const api_v6_tail_fields = @typeInfo(Api_v6_tail).@"struct".fields;
pub const Api_v6 = blk: {
    var names: [api_v5_fields.len + api_v6_tail_fields.len][:0]const u8 = undefined;
    var field_types: [names.len]type = undefined;
    for (api_v5_fields, 0..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    for (api_v6_tail_fields, api_v5_fields.len..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    break :blk @Struct(.@"extern", null, &names, &field_types, &@splat(.{}));
};
fn extendV5(v5: Api_v5, tail: Api_v6_tail) Api_v6 {
    var v6: Api_v6 = undefined;
    inline for (api_v5_fields) |f| @field(v6, f.name) = @field(v5, f.name);
    inline for (api_v6_tail_fields) |f| @field(v6, f.name) = @field(tail, f.name);
    v6.version = types.api_version_6;
    v6.size = @sizeOf(Api_v6);
    return v6;
}

/// v7 (`background.md` §9.3): a background validate or build, so a client that draws keeps
/// drawing while its package compiles. Additive; v4's synchronous calls are unchanged.
const Api_v7_tail = extern struct {
    author_job_start: *const fn (types.Workspace, u32, u64, ?*types.AuthorJob) callconv(.c) Result,
    author_job_poll: *const fn (types.AuthorJob, ?*author_types.JobStatus) callconv(.c) Result,
    author_job_release: *const fn (types.AuthorJob) callconv(.c) Result,
};
const api_v6_fields = @typeInfo(Api_v6).@"struct".fields;
const api_v7_tail_fields = @typeInfo(Api_v7_tail).@"struct".fields;
pub const Api_v7 = blk: {
    var names: [api_v6_fields.len + api_v7_tail_fields.len][:0]const u8 = undefined;
    var field_types: [names.len]type = undefined;
    for (api_v6_fields, 0..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    for (api_v7_tail_fields, api_v6_fields.len..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    break :blk @Struct(.@"extern", null, &names, &field_types, &@splat(.{}));
};
fn extendV6(v6: Api_v6, tail: Api_v7_tail) Api_v7 {
    var v7: Api_v7 = undefined;
    inline for (api_v6_fields) |f| @field(v7, f.name) = @field(v6, f.name);
    inline for (api_v7_tail_fields) |f| @field(v7, f.name) = @field(tail, f.name);
    v7.version = types.api_version_7;
    v7.size = @sizeOf(Api_v7);
    return v7;
}

/// v8 (`input.md` §10, ADR-0090): input, read-only, as the tick sees it inside a system and as
/// the frame does elsewhere. Additive; v1-v7 are unchanged.
const Api_v8_tail = extern struct {
    input_keyboard: *const fn (?*input_types.KeyboardState) callconv(.c) Result,
    input_key_from_name: *const fn (Str, ?*u32) callconv(.c) Result,
    input_key_name: *const fn (u32, ?*Str) callconv(.c) Result,
    input_key_label: *const fn (u32, ?*Str) callconv(.c) Result,
    input_mouse: *const fn (?*input_types.MouseState) callconv(.c) Result,
    input_gamepad_slots: *const fn (?*u32) callconv(.c) Result,
    input_gamepad: *const fn (u32, ?*input_types.GamepadState) callconv(.c) Result,
    input_action: *const fn (ContentId, ?*input_types.ActionState) callconv(.c) Result,
    input_action_binding_count: *const fn (ContentId, ?*u32) callconv(.c) Result,
    input_action_binding: *const fn (ContentId, u32, ?*input_types.Binding) callconv(.c) Result,
    input_context_enabled: *const fn (ContentId, ?*Bool) callconv(.c) Result,
};
const api_v7_fields = @typeInfo(Api_v7).@"struct".fields;
const api_v8_tail_fields = @typeInfo(Api_v8_tail).@"struct".fields;
pub const Api_v8 = blk: {
    var names: [api_v7_fields.len + api_v8_tail_fields.len][:0]const u8 = undefined;
    var field_types: [names.len]type = undefined;
    for (api_v7_fields, 0..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    for (api_v8_tail_fields, api_v7_fields.len..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    break :blk @Struct(.@"extern", null, &names, &field_types, &@splat(.{}));
};
fn extendV7(v7: Api_v7, tail: Api_v8_tail) Api_v8 {
    var v8: Api_v8 = undefined;
    inline for (api_v7_fields) |f| @field(v8, f.name) = @field(v7, f.name);
    inline for (api_v8_tail_fields) |f| @field(v8, f.name) = @field(tail, f.name);
    v8.version = types.api_version_8;
    v8.size = @sizeOf(Api_v8);
    return v8;
}

/// v9 (`saves.md` §10, ADR-0102 to ADR-0104): native components saved by layout, fields of
/// any savable component, each package's storage and the last load's package report.
/// Additive; v1-v8 are unchanged.
const Api_v9_tail = extern struct {
    world_register_saved_component: *const fn (Mod, ?*const ComponentDesc, ?[*]const save_types.FieldLayout, u32, ?[*]const save_types.Converter, u32, ?*ComponentType) callconv(.c) Result,
    world_component_get_bool: *const fn (Entity, ComponentType, u32, ?*Bool) callconv(.c) Result,
    world_component_get_i64: *const fn (Entity, ComponentType, u32, ?*i64) callconv(.c) Result,
    world_component_get_u64: *const fn (Entity, ComponentType, u32, ?*u64) callconv(.c) Result,
    world_component_get_f64: *const fn (Entity, ComponentType, u32, ?*f64) callconv(.c) Result,
    world_component_get_id: *const fn (Entity, ComponentType, u32, ?*ContentId) callconv(.c) Result,
    world_component_set_bool: *const fn (Mod, Entity, ComponentType, u32, Bool) callconv(.c) Result,
    world_component_set_i64: *const fn (Mod, Entity, ComponentType, u32, i64) callconv(.c) Result,
    world_component_set_u64: *const fn (Mod, Entity, ComponentType, u32, u64) callconv(.c) Result,
    world_component_set_f64: *const fn (Mod, Entity, ComponentType, u32, f64) callconv(.c) Result,
    world_component_set_id: *const fn (Mod, Entity, ComponentType, u32, ContentId) callconv(.c) Result,
    world_component_type_field_offset: *const fn (ComponentType, u32, ?*u32) callconv(.c) Result,
    world_component_converters: *const fn (Mod, ComponentType, ?[*]const save_types.Converter, u32) callconv(.c) Result,
    record_get_f64: *const fn (Record, u32, ?*f64) callconv(.c) Result,
    mod_storage_register: *const fn (Mod, SchemaId, ?[*]const save_types.FieldLayout, u32, u32, ?[*]const save_types.Converter, u32) callconv(.c) Result,
    mod_storage_bytes: *const fn (Mod, ?*?*anyopaque, ?*u32) callconv(.c) Result,
    save_package_report: *const fn (?*save_types.PackageReport) callconv(.c) Result,
    save_package_report_entry: *const fn (u32, u32, ?*save_types.PackageEntry) callconv(.c) Result,
};
const api_v8_fields = @typeInfo(Api_v8).@"struct".fields;
const api_v9_tail_fields = @typeInfo(Api_v9_tail).@"struct".fields;
pub const Api_v9 = blk: {
    var names: [api_v8_fields.len + api_v9_tail_fields.len][:0]const u8 = undefined;
    var field_types: [names.len]type = undefined;
    for (api_v8_fields, 0..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    for (api_v9_tail_fields, api_v8_fields.len..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    break :blk @Struct(.@"extern", null, &names, &field_types, &@splat(.{}));
};
fn extendV8(v8: Api_v8, tail: Api_v9_tail) Api_v9 {
    var v9: Api_v9 = undefined;
    inline for (api_v8_fields) |f| @field(v9, f.name) = @field(v8, f.name);
    inline for (api_v9_tail_fields) |f| @field(v9, f.name) = @field(tail, f.name);
    v9.version = types.api_version_9;
    v9.size = @sizeOf(Api_v9);
    return v9;
}

/// v10 (`public-api-v10.md`, ADR-0105 to ADR-0109): what M27 to M47 built, by grant and within
/// limits. Additive; v1-v9 are unchanged. **Not frozen until M48 closes**, so its steps append
/// their calls here.
const Api_v10_tail = extern struct {
    mod_granted: *const fn (Mod, u32, ?*Bool) callconv(.c) Result,
    mod_limits: *const fn (Mod, ?*policy_types.ModLimits) callconv(.c) Result,
    mod_hold_acquire: *const fn (Mod, u32) callconv(.c) Result,
    mod_hold_release: *const fn (Mod, u32) callconv(.c) Result,
    host_info: *const fn (?*policy_types.HostInfo) callconv(.c) Result,
    render3d_stats: *const fn (?*policy_types.Render3DStats) callconv(.c) Result,
    job_start: *const fn (Mod, ?*const work_types.JobDesc, ?*work_types.Job) callconv(.c) Result,
    job_poll: *const fn (work_types.Job, ?*work_types.JobStatus) callconv(.c) Result,
    job_release: *const fn (work_types.Job) callconv(.c) Result,
    asset_acquire_start: *const fn (Mod, ContentId, u32, ?*work_types.AssetRequest) callconv(.c) Result,
    asset_acquire_poll: *const fn (work_types.AssetRequest, ?*work_types.AssetStatus) callconv(.c) Result,
    asset_acquire_release: *const fn (work_types.AssetRequest) callconv(.c) Result,
    frame_callback_register: *const fn (Mod, ?*const frame_types.FrameCallbackDesc) callconv(.c) Result,
    frame_callback_unregister: *const fn (Mod) callconv(.c) Result,
    render3d_camera_set: *const fn (Mod, ?*const d3.Camera3D) callconv(.c) Result,
    pointer_capture_set: *const fn (Mod, Bool) callconv(.c) Result,
    runtime_mesh_create: *const fn (Mod, ?*const geometry_types.MeshDesc, ?*geometry_types.Mesh) callconv(.c) Result,
    runtime_mesh_update: *const fn (geometry_types.Mesh, ?*const geometry_types.MeshDesc) callconv(.c) Result,
    runtime_mesh_destroy: *const fn (geometry_types.Mesh) callconv(.c) Result,
    runtime_mesh_state: *const fn (geometry_types.Mesh, ?*u32) callconv(.c) Result,
    runtime_texture_create: *const fn (Mod, ?*const geometry_types.TextureDesc, ?*geometry_types.Texture) callconv(.c) Result,
    runtime_texture_write: *const fn (geometry_types.Texture, u32, u32, u32, u32, ?[*]const u8, u64) callconv(.c) Result,
    runtime_texture_destroy: *const fn (geometry_types.Texture) callconv(.c) Result,
    runtime_texture_state: *const fn (geometry_types.Texture, ?*u32) callconv(.c) Result,
    runtime_material_create: *const fn (Mod, ?*const geometry_types.MaterialDesc, ?*geometry_types.Material) callconv(.c) Result,
    runtime_material_set: *const fn (geometry_types.Material, ?*const geometry_types.MaterialDesc) callconv(.c) Result,
    runtime_material_destroy: *const fn (geometry_types.Material) callconv(.c) Result,
    runtime_material_state: *const fn (geometry_types.Material, ?*u32) callconv(.c) Result,
    render3d_instance_create_mesh: *const fn (Mod, geometry_types.Mesh, ?[*]const geometry_types.MaterialRef, u32, ?*const d3.Mat4, ?*d3.Instance) callconv(.c) Result,
    render3d_instance_set_material_ex: *const fn (d3.Instance, u32, ?*const geometry_types.MaterialRef) callconv(.c) Result,
    render3d_instances_set_worlds: *const fn (Mod, ?[*]const d3.Instance, ?[*]const d3.Mat4, u32) callconv(.c) Result,
    particles_create: *const fn (Mod, ContentId, ?*const d3.Mat4, u64, ?*effects_types.Emitter) callconv(.c) Result,
    particles_destroy: *const fn (effects_types.Emitter) callconv(.c) Result,
    particles_set_transform: *const fn (effects_types.Emitter, ?*const d3.Mat4) callconv(.c) Result,
    particles_play: *const fn (effects_types.Emitter) callconv(.c) Result,
    particles_stop: *const fn (effects_types.Emitter) callconv(.c) Result,
    particles_clear: *const fn (effects_types.Emitter) callconv(.c) Result,
    particles_count: *const fn (effects_types.Emitter, ?*u32) callconv(.c) Result,
    render3d_light_create_ex: *const fn (Mod, ?*const effects_types.LightDesc, ?*d3.Light) callconv(.c) Result,
    render3d_light_set_ex: *const fn (d3.Light, ?*const effects_types.LightDesc) callconv(.c) Result,
    render3d_model_lights_create: *const fn (Mod, d3.Instance, ?[*]d3.Light, u32, ?*u32) callconv(.c) Result,
    frame_environment_set: *const fn (Mod, ContentId) callconv(.c) Result,
    frame_tone_set: *const fn (Mod, ContentId) callconv(.c) Result,
    frame_exposure: *const fn (?*f32) callconv(.c) Result,
    physics3d_body_create_ex: *const fn (Mod, ?*const body_types.BodyDesc, ?*d3.Body3D) callconv(.c) Result,
    physics3d_body_get_ex: *const fn (d3.Body3D, ?*body_types.BodyDesc) callconv(.c) Result,
    physics3d_body_set_scale: *const fn (d3.Body3D, d3.Vec3) callconv(.c) Result,
    physics3d_body_set_push: *const fn (d3.Body3D, f32) callconv(.c) Result,
    physics3d_body_move: *const fn (d3.Body3D, ?*const d3.Pose3D, ?[*]d3.Character, u32, ?*body_types.BodyMove) callconv(.c) Result,
    physics3d_character_create_ex: *const fn (Mod, ?*const body_types.CharacterConfig, d3.Vec3, u64, ?*d3.Character) callconv(.c) Result,
    physics3d_character_move_ex: *const fn (d3.Character, d3.Vec3, ?*body_types.CharacterMove) callconv(.c) Result,
    physics3d_raycast_ex: *const fn (d3.Vec3, d3.Vec3, f32, ?*const d3.Filter3D, ?*body_types.Hit, ?*Bool) callconv(.c) Result,
    physics3d_shape_cast_ex: *const fn (?*const d3.Shape3D, ?*const d3.Pose3D, d3.Vec3, ?*const d3.Filter3D, ?*body_types.Hit, ?*Bool) callconv(.c) Result,
    physics3d_shape_sweep: *const fn (?*const d3.Shape3D, ?*const d3.Pose3D, ?*const d3.Pose3D, ?*const d3.Filter3D, ?*body_types.Hit, ?*Bool) callconv(.c) Result,
    physics3d_contacts: *const fn (?*const d3.Shape3D, ?*const d3.Pose3D, ?*const d3.Filter3D, ?[*]body_types.Contact, u32, ?*u32, ?*u32) callconv(.c) Result,
    physics3d_world_up: *const fn (?*d3.Vec3) callconv(.c) Result,
    physics3d_report: *const fn (?*body_types.Report) callconv(.c) Result,
    nav_mesh_build: *const fn (Mod, ContentId, ?[*]const nav_types.Box, u32, u32, ?*nav_types.Mesh) callconv(.c) Result,
    nav_mesh_state: *const fn (nav_types.Mesh, ?*nav_types.MeshState) callconv(.c) Result,
    nav_locate: *const fn (nav_types.Mesh, d3.Vec3, d3.Vec3, ?*nav_types.Location) callconv(.c) Result,
    nav_path: *const fn (nav_types.Mesh, ?*const nav_types.PathDesc, ?[*]nav_types.Corner, u32, ?*nav_types.Path) callconv(.c) Result,
    nav_mesh_destroy: *const fn (nav_types.Mesh) callconv(.c) Result,
    nav_crowd_create: *const fn (Mod, nav_types.Mesh, ?*const nav_types.CrowdDesc, ?*nav_types.Crowd) callconv(.c) Result,
    nav_crowd_destroy: *const fn (nav_types.Crowd) callconv(.c) Result,
    nav_crowd_set_mesh: *const fn (nav_types.Crowd, nav_types.Mesh) callconv(.c) Result,
    nav_crowd_add: *const fn (nav_types.Crowd, ?*const nav_types.AgentDesc, d3.Vec3, ?*nav_types.Agent) callconv(.c) Result,
    nav_crowd_remove: *const fn (nav_types.Crowd, nav_types.Agent) callconv(.c) Result,
    nav_crowd_set_target: *const fn (nav_types.Crowd, nav_types.Agent, d3.Vec3) callconv(.c) Result,
    nav_crowd_clear_target: *const fn (nav_types.Crowd, nav_types.Agent) callconv(.c) Result,
    nav_crowd_set_speed: *const fn (nav_types.Crowd, nav_types.Agent, f32) callconv(.c) Result,
    nav_crowd_set_area_cost: *const fn (nav_types.Crowd, nav_types.Agent, ContentId, f32) callconv(.c) Result,
    nav_crowd_step: *const fn (nav_types.Crowd, f32) callconv(.c) Result,
    nav_crowd_wish: *const fn (nav_types.Crowd, nav_types.Agent, ?*nav_types.Wish) callconv(.c) Result,
    nav_crowd_place: *const fn (nav_types.Crowd, nav_types.Agent, d3.Vec3) callconv(.c) Result,
    nav_crowd_report: *const fn (nav_types.Crowd, ?*nav_types.CrowdReport) callconv(.c) Result,
    animator_add: *const fn (Entity, ContentId, ContentId) callconv(.c) Result,
    animator_play: *const fn (Entity, ?*const animation_types.Play) callconv(.c) Result,
    animator_set_speed: *const fn (Entity, f32) callconv(.c) Result,
    animator_seek: *const fn (Entity, f32) callconv(.c) Result,
    animator_state: *const fn (Entity, u32, ?*animation_types.State) callconv(.c) Result,
    animator_param_get: *const fn (Entity, Str, ?*f32) callconv(.c) Result,
    animator_param_set: *const fn (Entity, Str, f32) callconv(.c) Result,
    animator_events: *const fn (Entity, ?[*]ContentId, u32, ?*u32) callconv(.c) Result,
    animator_root_motion: *const fn (Entity, ?*animation_types.RootMotion) callconv(.c) Result,
    render3d_instance_create_ex: *const fn (Mod, ContentId, ?*const d3.Mat4, ?*d3.Instance) callconv(.c) Result,
    render3d_instance_follow: *const fn (Mod, d3.Instance, Entity) callconv(.c) Result,
    render3d_instance_foot_probes: *const fn (d3.Instance, ?[*]animation_types.Probe, u32, ?*u32) callconv(.c) Result,
    render3d_instance_feet: *const fn (d3.Instance, ?[*]const animation_types.Ground, u32, Bool) callconv(.c) Result,
    render3d_instance_aim: *const fn (d3.Instance, Str, ?*const d3.Vec3) callconv(.c) Result,
    audio_clock: *const fn (?*audio_types.Clock) callconv(.c) Result,
    audio_sound_info: *const fn (ContentId, ?*audio_types.SoundInfo) callconv(.c) Result,
    audio_report: *const fn (?*audio_types.Report) callconv(.c) Result,
    audio_play_ex: *const fn (Mod, ?*const audio_types.PlayDesc, ?*Voice) callconv(.c) Result,
    audio_voice_state: *const fn (Voice, ?*audio_types.VoiceState) callconv(.c) Result,
    audio_voice_set_position: *const fn (Voice, ?*const d3.Vec3) callconv(.c) Result,
    audio_voice_set_occlusion: *const fn (Voice, f32) callconv(.c) Result,
    audio_voice_fade: *const fn (Voice, ?*const audio_types.FadeDesc) callconv(.c) Result,
    audio_listener_set: *const fn (Mod, ?*const audio_types.Listener) callconv(.c) Result,
    audio_bus_set_gain: *const fn (Mod, ContentId, f32, u32) callconv(.c) Result,
    audio_effect_set: *const fn (Mod, ContentId, u32, ContentId, u32) callconv(.c) Result,
    music_play: *const fn (Mod, ContentId) callconv(.c) Result,
    music_stop: *const fn (Mod, f32) callconv(.c) Result,
    music_stinger: *const fn (Mod, ContentId) callconv(.c) Result,
    music_set_gain: *const fn (Mod, f32, f32) callconv(.c) Result,
    music_current: *const fn (Mod, ?*ContentId) callconv(.c) Result,
    render_draw_face_text: *const fn (?*const words_types.TextStyle, Str, ?*const render_types.TextOptions) callconv(.c) Result,
    render_measure_face_text: *const fn (?*const words_types.TextStyle, Str, ?*const render_types.TextOptions, ?*render_types.Vec2) callconv(.c) Result,
    string_format: *const fn (ContentId, Str, ?[*]const words_types.StringArg, u32, ?[*]u8, u64, ?*u64) callconv(.c) Result,
    locale_current: *const fn (?*Str) callconv(.c) Result,
    locale_next: *const fn (?*Cursor, ?*words_types.Locale) callconv(.c) Result,
    locale_choose: *const fn (Mod, Str) callconv(.c) Result,
    ui_screen_open: *const fn (Mod, ContentId, ?*words_types.Screen) callconv(.c) Result,
    ui_screen_close: *const fn (words_types.Screen) callconv(.c) Result,
    ui_screen_begin: *const fn (words_types.Screen) callconv(.c) Result,
    ui_screen_text: *const fn (words_types.Screen, Str, u32, Str) callconv(.c) Result,
    ui_screen_value: *const fn (words_types.Screen, Str, u32, f32) callconv(.c) Result,
    ui_screen_checked: *const fn (words_types.Screen, Str, u32, Bool) callconv(.c) Result,
    ui_screen_choice: *const fn (words_types.Screen, Str, u32, ?[*]const Str, u32, u32) callconv(.c) Result,
    ui_screen_field: *const fn (words_types.Screen, Str, u32, Str, u32) callconv(.c) Result,
    ui_screen_visible: *const fn (words_types.Screen, Str, Bool) callconv(.c) Result,
    ui_screen_enabled: *const fn (words_types.Screen, Str, Bool) callconv(.c) Result,
    ui_screen_count: *const fn (words_types.Screen, Str, u32) callconv(.c) Result,
    ui_screen_focus: *const fn (words_types.Screen, Str) callconv(.c) Result,
    ui_screen_run: *const fn (words_types.Screen) callconv(.c) Result,
    ui_screen_clicked: *const fn (words_types.Screen, Str, ?*Bool) callconv(.c) Result,
    ui_screen_changed: *const fn (words_types.Screen, Str, ?*words_types.Change) callconv(.c) Result,
    ui_screen_item: *const fn (words_types.Screen, Str, ?*u32) callconv(.c) Result,
    ui_screen_field_text: *const fn (words_types.Screen, Str, u32, ?[*]u8, u64, ?*u64) callconv(.c) Result,
    ui_screen_report: *const fn (words_types.Screen, ?*words_types.ScreenReport) callconv(.c) Result,
    ui_text_ex: *const fn (Str, ?*const words_types.UiText) callconv(.c) Result,
    ui_text_area: *const fn (ui_types.Id, ?[*]u8, u64, ?*u64, u32, ?*Bool) callconv(.c) Result,
    ui_dropdown: *const fn (ui_types.Id, ?[*]const Str, u32, ?*u32, ?*Bool) callconv(.c) Result,
    ui_radio_group: *const fn (ui_types.Id, ?[*]const Str, u32, i32, ?*u32, ?*Bool) callconv(.c) Result,
    ui_stepper: *const fn (ui_types.Id, ?[*]const Str, u32, ?*u32, ?*Bool) callconv(.c) Result,
    ui_progress: *const fn (f32) callconv(.c) Result,
    ui_icon_button: *const fn (ui_types.Id, Str, Str, ?*Bool) callconv(.c) Result,
    ui_popup_open: *const fn (ui_types.Id) callconv(.c) Result,
    ui_popup_close: *const fn (ui_types.Id) callconv(.c) Result,
    ui_popup_begin: *const fn (ui_types.Id, ?*const ui_types.Rect, ui_types.Vec2, i32, ?*Bool) callconv(.c) Result,
    ui_modal_begin: *const fn (ui_types.Id, ui_types.Vec2, ?*Bool) callconv(.c) Result,
    ui_popup_end: *const fn () callconv(.c) Result,
    ui_tooltip: *const fn (Str) callconv(.c) Result,
    ui_focus_set: *const fn (ui_types.Id) callconv(.c) Result,
    ui_focus_get: *const fn (ui_types.Id, ?*Bool) callconv(.c) Result,
    ui_animate: *const fn (ui_types.Id, f32, f32, f32, i32, ?*f32) callconv(.c) Result,
    input_context_set: *const fn (Mod, ContentId, Bool) callconv(.c) Result,
    input_binding_set: *const fn (Mod, ContentId, ?[*]const input_types.Binding, u32, ?*controls_types.BindingChange) callconv(.c) Result,
    input_binding_clear: *const fn (Mod, ContentId, ?*controls_types.BindingChange) callconv(.c) Result,
    input_rumble: *const fn (Mod, u32, f32, f32, u32) callconv(.c) Result,
    audio_output_count: *const fn (Mod, ?*u32, ?*u32) callconv(.c) Result,
    audio_output_name: *const fn (Mod, u32, ?*Str) callconv(.c) Result,
    audio_output_choose: *const fn (Mod, u32) callconv(.c) Result,
};
const api_v9_fields = @typeInfo(Api_v9).@"struct".fields;
const api_v10_tail_fields = @typeInfo(Api_v10_tail).@"struct".fields;
pub const Api_v10 = blk: {
    var names: [api_v9_fields.len + api_v10_tail_fields.len][:0]const u8 = undefined;
    var field_types: [names.len]type = undefined;
    for (api_v9_fields, 0..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    for (api_v10_tail_fields, api_v9_fields.len..) |f, i| {
        names[i] = f.name;
        field_types[i] = f.type;
    }
    break :blk @Struct(.@"extern", null, &names, &field_types, &@splat(.{}));
};
fn extendV9(v9: Api_v9, tail: Api_v10_tail) Api_v10 {
    var v10: Api_v10 = undefined;
    inline for (api_v9_fields) |f| @field(v10, f.name) = @field(v9, f.name);
    inline for (api_v10_tail_fields) |f| @field(v10, f.name) = @field(tail, f.name);
    v10.version = types.api_version_10;
    v10.size = @sizeOf(Api_v10);
    return v10;
}

/// The table for one host type, and the `get_api` that hands it out.
pub fn TableOf(comptime H: type) type {
    const engine = engine_calls.Of(H);
    const content = content_calls.Of(H);
    const mods = mod_calls.Of(H);
    const assets = asset_calls.Of(H);
    const world = scene_calls.Of(H);
    const render = render_calls.Of(H);
    const ui = ui_calls.Of(H);
    const audio = audio_calls.Of(H);
    const physics = physics_calls.Of(H);
    const authoring = author_calls.Of(H);
    const networking = net_calls.Of(H);
    const public3d = public3d_calls.Of(H);
    const inputs = input_calls.Of(H);
    const saves = save_calls.Of(H);
    const policy = policy_calls.Of(H);
    const work = work_calls.Of(H);
    const frames = frame_calls.Of(H);
    const geometry = geometry_calls.Of(H);
    const effects = effects_calls.Of(H);
    const bodies = body_calls.Of(H);
    const navs = nav_calls.Of(H);
    const figures = animation_calls.Of(H);
    const sounds = sound_calls.Of(H);
    const texts = words_calls.Of(H);
    const panels = panel_calls.Of(H);
    const controls = controls_calls.Of(H);

    return struct {
        pub const v1: Api_v1 = .{
            .version = types.api_version_1,
            .size = @sizeOf(Api_v1),

            .result_name = engine.resultName,
            .log_write = engine.logWrite,
            .log_next = engine.logNext,

            .id_from_string = engine.idFromString,
            .id_to_string = engine.idToString,
            .id_copy_string = engine.idCopyString,

            .frame_index = engine.frameIndex,
            .frame_delta_ns = engine.frameDeltaNs,
            .elapsed_ns = engine.elapsedNs,
            .tick_delta_ns = engine.tickDeltaNs,

            .scope_begin = engine.scopeBegin,
            .scope_end = engine.scopeEnd,

            .memory_counter_open = engine.memoryCounterOpen,
            .memory_counter_set = engine.memoryCounterSet,

            .content_generation = content.contentGeneration,
            .content_find = content.contentFind,
            .content_next = content.contentNext,
            .content_next_of_schema = content.contentNextOfSchema,

            .record_id = content.recordId,
            .record_name = content.recordName,
            .record_schema = content.recordSchema,
            .record_package = content.recordPackage,

            .record_field_count = content.recordFieldCount,
            .record_field_index = content.recordFieldIndex,
            .record_field_name = content.recordFieldName,
            .record_field_type = content.recordFieldType,
            .record_field_present = content.recordFieldPresent,

            .record_get_bool = content.recordGetBool,
            .record_get_i64 = content.recordGetI64,
            .record_get_u64 = content.recordGetU64,
            .record_get_f32 = content.recordGetF32,
            .record_get_string = content.recordGetString,
            .record_copy_string = content.recordCopyString,
            .record_get_id = content.recordGetId,
            .record_nested = content.recordNested,

            .record_list_len = content.recordListLen,
            .record_list_get_i64 = content.recordListGetI64,
            .record_list_get_f32 = content.recordListGetF32,
            .record_list_get_string = content.recordListGetString,
            .record_list_get_id = content.recordListGetId,
            .record_list_nested = content.recordListNested,

            .package_count = content.packageCount,
            .package_next = content.packageNext,
            .package_find = content.packageFind,
            .package_id = content.packageId,
            .package_name = content.packageName,
            .package_version = content.packageVersion,
            .package_order = content.packageOrder,

            .schema_count = content.schemaCount,
            .schema_next = content.schemaNext,
            .schema_find = content.schemaFind,
            .schema_id = content.schemaId,
            .schema_version = content.schemaVersion,
            .schema_field_count = content.schemaFieldCount,
            .schema_field_name = content.schemaFieldName,
            .schema_field_type = content.schemaFieldType,

            .asset_acquire = assets.assetAcquire,
            .asset_release = assets.assetRelease,
            .asset_find = assets.assetFind,
            .asset_next = assets.assetNext,
            .asset_content_id = assets.assetContentId,
            .asset_schema = assets.assetSchema,
            .asset_refcount = assets.assetRefcount,

            .world_register_component = world.worldRegisterComponent,
            .world_find_component_type = world.worldFindComponentType,
            .world_component_type_next = world.worldComponentTypeNext,
            .world_component_type_schema = world.worldComponentTypeSchema,
            .world_component_type_name = world.worldComponentTypeName,
            .world_component_type_size = world.worldComponentTypeSize,
            .world_component_type_alignment = world.worldComponentTypeAlignment,
            .world_component_type_count = world.worldComponentTypeCount,
            .world_component_type_savable = world.worldComponentTypeSavable,

            .world_create_entity = world.worldCreateEntity,
            .world_destroy_entity = world.worldDestroyEntity,
            .world_contains = world.worldContains,
            .world_entity_count = world.worldEntityCount,
            .world_next_entity = world.worldNextEntity,

            .world_add_component = world.worldAddComponent,
            .world_remove_component = world.worldRemoveComponent,
            .world_has_component = world.worldHasComponent,

            .world_register_system = world.worldRegisterSystem,
            .world_query_begin = world.worldQueryBegin,
            .world_query_next = world.worldQueryNext,

            .world_spawn = world.worldSpawn,
            .world_spawn_scene = world.worldSpawnScene,
            .world_read_component = world.worldReadComponent,
            .world_component_bytes = world.worldComponentBytes,

            .render_texture_of_asset = render.renderTextureOfAsset,
            .render_destroy_texture = render.renderDestroyTexture,
            .render_draw_sprite = render.renderDrawSprite,
            .render_draw_text = render.renderDrawText,
            .render_add_view = render.renderAddView,
            .render_select_view = render.renderSelectView,
            .render_camera_get = render.renderCameraGet,
            .render_camera_set = render.renderCameraSet,
            .render_world_to_screen = render.renderWorldToScreen,
            .render_screen_to_world = render.renderScreenToWorld,
            .render_stats = render.renderStats,

            .ui_begin = ui.uiBegin,
            .ui_end = ui.uiEnd,
            .ui_push_id = ui.uiPushId,
            .ui_pop_id = ui.uiPopId,
            .ui_begin_panel = ui.uiBeginPanel,
            .ui_end_panel = ui.uiEndPanel,
            .ui_begin_row = ui.uiBeginRow,
            .ui_end_row = ui.uiEndRow,
            .ui_begin_scroll = ui.uiBeginScroll,
            .ui_end_scroll = ui.uiEndScroll,
            .ui_label = ui.uiLabel,
            .ui_button = ui.uiButton,
            .ui_checkbox = ui.uiCheckbox,
            .ui_slider = ui.uiSlider,
            .ui_slider_int = ui.uiSliderInt,
            .ui_separator = ui.uiSeparator,
            .ui_spacer = ui.uiSpacer,
            .ui_collapsing_header = ui.uiCollapsingHeader,
            .ui_text_field = ui.uiTextField,
            .ui_plot = ui.uiPlot,
            .ui_style_get = ui.uiStyleGet,
            .ui_style_set = ui.uiStyleSet,
            .ui_wants_keyboard = ui.uiWantsKeyboard,
            .ui_wants_pointer = ui.uiWantsPointer,

            .audio_play = audio.audioPlay,
            .audio_stop = audio.audioStop,
            .audio_set_gain = audio.audioSetGain,
            .audio_set_pan = audio.audioSetPan,
            .audio_set_pitch = audio.audioSetPitch,
            .audio_set_master_gain = audio.audioSetMasterGain,

            .physics_create_body = physics.physicsCreateBody,
            .physics_destroy_body = physics.physicsDestroyBody,
            .physics_move_body = physics.physicsMoveBody,
            .physics_query_point = physics.physicsQueryPoint,
            .physics_query_aabb = physics.physicsQueryAabb,
            .physics_query_ray = physics.physicsQueryRay,
            .physics_body_contacts = physics.physicsBodyContacts,
        };

        pub const v2: Api_v2 = extendV1(v1, assets.scriptSourceCopy);
        pub const v3: Api_v3 = extendV2(v2, .{
            .mods_installed_next = mods.modsInstalledNext,
            .mods_pending_next = mods.modsPendingNext,
            .mods_requirement_next = mods.modsRequirementNext,
            .mods_conflict_next = mods.modsConflictNext,
            .mods_provider_next = mods.modsProviderNext,
            .mods_profile_next = mods.modsProfileNext,
            .mods_profile_active = mods.modsProfileActive,
            .mods_set_enabled = mods.modsSetEnabled,
            .mods_move = mods.modsMove,
            .mods_revert = mods.modsRevert,
            .mods_apply = mods.modsApply,
            .mods_profile_create = mods.modsProfileCreate,
            .mods_profile_copy = mods.modsProfileCopy,
            .mods_profile_rename = mods.modsProfileRename,
            .mods_profile_delete = mods.modsProfileDelete,
            .mods_profile_select = mods.modsProfileSelect,
            .ui_theme_resolve = ui.uiThemeResolve,
            .ui_theme_push = ui.uiThemePush,
            .ui_theme_pop = ui.uiThemePop,
            .ui_begin_disabled = ui.uiBeginDisabled,
            .ui_end_disabled = ui.uiEndDisabled,
            .ui_region_remaining = ui.uiRegionRemaining,
            .ui_tabs = ui.uiTabs,
            .ui_selectable = ui.uiSelectable,
            .ui_reorder_list = ui.uiReorderList,
            .ui_reorder_button = ui.uiReorderButton,
            .ui_icon = ui.uiIcon,
            .ui_image = ui.uiImage,
        });

        pub const v4: Api_v4 = extendV3(v3, .{
            .author_workspace_next = authoring.workspaceNext,
            .author_workspace_info = authoring.workspaceInfo,
            .author_workspace_revision = authoring.workspaceRevision,
            .author_workspace_limits = authoring.workspaceLimits,

            .author_document_next = authoring.documentNext,
            .author_document_info = authoring.documentInfo,
            .author_document_create = authoring.documentCreate,
            .author_document_refresh = authoring.documentRefresh,
            .author_document_discard = authoring.documentDiscard,
            .author_document_copy_source = authoring.documentCopySource,

            .author_schema_next = authoring.schemaNext,
            .author_schema_find = authoring.schemaFind,
            .author_schema_node_info = authoring.schemaNodeInfo,
            .author_schema_node_child = authoring.schemaNodeChild,
            .author_schema_node_default = authoring.schemaNodeDefault,

            .author_record_next = authoring.recordNext,
            .author_dependency_next = authoring.dependencyNext,
            .author_dependency_record_next = authoring.dependencyRecordNext,
            .author_preview_record_next = authoring.previewRecordNext,
            .author_node_info = authoring.nodeInfo,
            .author_node_child = authoring.nodeChild,
            .author_node_field = authoring.nodeField,
            .author_node_scalar = authoring.nodeScalar,
            .author_node_copy_text = authoring.nodeCopyText,

            .author_record_create = authoring.recordCreate,
            .author_record_duplicate = authoring.recordDuplicate,
            .author_record_override = authoring.recordOverride,
            .author_record_delete = authoring.recordDelete,
            .author_value_set = authoring.valueSet,
            .author_value_unset = authoring.valueUnset,
            .author_list_insert = authoring.listInsert,
            .author_list_remove = authoring.listRemove,
            .author_list_move = authoring.listMove,
            .author_undo = authoring.undo,
            .author_redo = authoring.redo,

            .author_save_document = authoring.saveDocument,
            .author_save_all = authoring.saveAll,
            .author_save_entry_next = authoring.saveEntryNext,

            .author_validate = authoring.validate,
            .author_diagnostic_next = authoring.diagnosticNext,

            .author_build = authoring.build,
            .author_build_info = authoring.buildInfo,
            .author_build_release = authoring.buildRelease,
            .author_export_next = authoring.exportNext,
            .author_build_export = authoring.buildExport,
            .author_preview_activate = authoring.previewActivate,
            .author_preview_info = authoring.previewInfo,
        });

        pub const v5: Api_v5 = extendV4(v4, .{
            .net_grant_next = networking.grantNext,
            .net_session_create = networking.sessionCreate,
            .net_session_close = networking.sessionClose,
            .net_session_info = networking.sessionInfo,
            .net_channel_register = networking.channelRegister,
            .net_channel_next = networking.channelNext,
            .net_session_listen = networking.sessionListen,
            .net_session_connect = networking.sessionConnect,
            .net_peer_next = networking.peerNext,
            .net_peer_info = networking.peerInfo,
            .net_peer_disconnect = networking.peerDisconnect,
            .net_event_next = networking.eventNext,
            .net_stats = networking.stats,
            .net_baseline_send = networking.baselineSend,
            .net_baseline_acknowledge = networking.baselineAcknowledge,
            .net_state_publish = networking.statePublish,
            .net_command_send = networking.commandSend,
            .net_delivery_next = networking.deliveryNext,
            .net_delivery_take = networking.deliveryTake,
            .net_batch_admit = networking.batchAdmit,
            .net_batch_command = networking.batchCommand,
            .net_batch_copy = networking.batchCopy,
        });

        /// What a native mod is handed (§3). **Never a crash and never a Zig error** — a
        /// version this host does not offer is null, which is a legible refusal on the
        /// mod's side rather than a fault on ours.
        pub const v6: Api_v6 = extendV5(v5, .{
            .render3d_instance_create = public3d.render3dInstanceCreate,
            .render3d_instance_destroy = public3d.render3dInstanceDestroy,
            .render3d_instance_set_world = public3d.render3dInstanceSetWorld,
            .render3d_instance_set_material = public3d.render3dInstanceSetMaterial,
            .render3d_instance_set_visible = public3d.render3dInstanceSetVisible,
            .render3d_light_create = public3d.render3dLightCreate,
            .render3d_light_set = public3d.render3dLightSet,
            .render3d_light_destroy = public3d.render3dLightDestroy,
            .render3d_camera_get = public3d.render3dCameraGet,
            .world_transform_get = public3d.worldTransformGet,
            .world_transform_set = public3d.worldTransformSet,
            .world_parent_get = public3d.worldParentGet,
            .world_parent_set = public3d.worldParentSet,
            .world_world_transform = public3d.worldWorldTransform,
            .physics3d_raycast = public3d.physics3dRaycast,
            .physics3d_shape_cast = public3d.physics3dShapeCast,
            .physics3d_overlap = public3d.physics3dOverlap,
            .physics3d_body_create = public3d.physics3dBodyCreate,
            .physics3d_body_destroy = public3d.physics3dBodyDestroy,
            .physics3d_body_set_pose = public3d.physics3dBodySetPose,
            .physics3d_body_set_filter = public3d.physics3dBodySetFilter,
            .physics3d_body_get = public3d.physics3dBodyGet,
            .physics3d_character_create = public3d.physics3dCharacterCreate,
            .physics3d_character_destroy = public3d.physics3dCharacterDestroy,
            .physics3d_character_move = public3d.physics3dCharacterMove,
            .physics3d_character_set_feet = public3d.physics3dCharacterSetFeet,
            .physics3d_character_feet = public3d.physics3dCharacterFeet,
            .physics3d_character_body = public3d.physics3dCharacterBody,
        });

        pub const v7: Api_v7 = extendV6(v6, .{
            .author_job_start = authoring.jobStart,
            .author_job_poll = authoring.jobPoll,
            .author_job_release = authoring.jobRelease,
        });

        pub const v8: Api_v8 = extendV7(v7, .{
            .input_keyboard = inputs.keyboard,
            .input_key_from_name = inputs.keyFromName,
            .input_key_name = inputs.keyName,
            .input_key_label = inputs.keyLabel,
            .input_mouse = inputs.mouse,
            .input_gamepad_slots = inputs.gamepadSlots,
            .input_gamepad = inputs.gamepad,
            .input_action = inputs.action,
            .input_action_binding_count = inputs.actionBindingCount,
            .input_action_binding = inputs.actionBinding,
            .input_context_enabled = inputs.contextEnabled,
        });

        pub const v9: Api_v9 = extendV8(v8, .{
            .world_register_saved_component = saves.worldRegisterSavedComponent,
            .world_component_get_bool = saves.worldComponentGetBool,
            .world_component_get_i64 = saves.worldComponentGetI64,
            .world_component_get_u64 = saves.worldComponentGetU64,
            .world_component_get_f64 = saves.worldComponentGetF64,
            .world_component_get_id = saves.worldComponentGetId,
            .world_component_set_bool = saves.worldComponentSetBool,
            .world_component_set_i64 = saves.worldComponentSetI64,
            .world_component_set_u64 = saves.worldComponentSetU64,
            .world_component_set_f64 = saves.worldComponentSetF64,
            .world_component_set_id = saves.worldComponentSetId,
            .world_component_type_field_offset = saves.worldComponentTypeFieldOffset,
            .world_component_converters = saves.worldComponentConverters,
            .record_get_f64 = content.recordGetF64,
            .mod_storage_register = saves.modStorageRegister,
            .mod_storage_bytes = saves.modStorageBytes,
            .save_package_report = saves.savePackageReport,
            .save_package_report_entry = saves.savePackageReportEntry,
        });

        pub const v10: Api_v10 = extendV9(v9, .{
            .mod_granted = policy.modGranted,
            .mod_limits = policy.modLimits,
            .mod_hold_acquire = policy.modHoldAcquire,
            .mod_hold_release = policy.modHoldRelease,
            .host_info = policy.hostInfo,
            .render3d_stats = policy.render3dStats,
            .job_start = work.jobStart,
            .job_poll = work.jobPoll,
            .job_release = work.jobRelease,
            .asset_acquire_start = work.assetAcquireStart,
            .asset_acquire_poll = work.assetAcquirePoll,
            .asset_acquire_release = work.assetAcquireRelease,
            .frame_callback_register = frames.frameCallbackRegister,
            .frame_callback_unregister = frames.frameCallbackUnregister,
            .render3d_camera_set = frames.render3dCameraSet,
            .pointer_capture_set = frames.pointerCaptureSet,
            .runtime_mesh_create = geometry.runtimeMeshCreate,
            .runtime_mesh_update = geometry.runtimeMeshUpdate,
            .runtime_mesh_destroy = geometry.runtimeMeshDestroy,
            .runtime_mesh_state = geometry.runtimeMeshState,
            .runtime_texture_create = geometry.runtimeTextureCreate,
            .runtime_texture_write = geometry.runtimeTextureWrite,
            .runtime_texture_destroy = geometry.runtimeTextureDestroy,
            .runtime_texture_state = geometry.runtimeTextureState,
            .runtime_material_create = geometry.runtimeMaterialCreate,
            .runtime_material_set = geometry.runtimeMaterialSet,
            .runtime_material_destroy = geometry.runtimeMaterialDestroy,
            .runtime_material_state = geometry.runtimeMaterialState,
            .render3d_instance_create_mesh = geometry.render3dInstanceCreateMesh,
            .render3d_instance_set_material_ex = geometry.render3dInstanceSetMaterialEx,
            .render3d_instances_set_worlds = geometry.render3dInstancesSetWorlds,
            .particles_create = effects.particlesCreate,
            .particles_destroy = effects.particlesDestroy,
            .particles_set_transform = effects.particlesSetTransform,
            .particles_play = effects.particlesPlay,
            .particles_stop = effects.particlesStop,
            .particles_clear = effects.particlesClear,
            .particles_count = effects.particlesCount,
            .render3d_light_create_ex = effects.render3dLightCreateEx,
            .render3d_light_set_ex = effects.render3dLightSetEx,
            .render3d_model_lights_create = effects.render3dModelLightsCreate,
            .frame_environment_set = effects.frameEnvironmentSet,
            .frame_tone_set = effects.frameToneSet,
            .frame_exposure = effects.frameExposure,
            .physics3d_body_create_ex = bodies.physics3dBodyCreateEx,
            .physics3d_body_get_ex = bodies.physics3dBodyGetEx,
            .physics3d_body_set_scale = bodies.physics3dBodySetScale,
            .physics3d_body_set_push = bodies.physics3dBodySetPush,
            .physics3d_body_move = bodies.physics3dBodyMove,
            .physics3d_character_create_ex = bodies.physics3dCharacterCreateEx,
            .physics3d_character_move_ex = bodies.physics3dCharacterMoveEx,
            .physics3d_raycast_ex = bodies.physics3dRaycastEx,
            .physics3d_shape_cast_ex = bodies.physics3dShapeCastEx,
            .physics3d_shape_sweep = bodies.physics3dShapeSweep,
            .physics3d_contacts = bodies.physics3dContacts,
            .physics3d_world_up = bodies.physics3dWorldUp,
            .physics3d_report = bodies.physics3dReport,
            .nav_mesh_build = navs.navMeshBuild,
            .nav_mesh_state = navs.navMeshState,
            .nav_locate = navs.navLocate,
            .nav_path = navs.navPath,
            .nav_mesh_destroy = navs.navMeshDestroy,
            .nav_crowd_create = navs.navCrowdCreate,
            .nav_crowd_destroy = navs.navCrowdDestroy,
            .nav_crowd_set_mesh = navs.navCrowdSetMesh,
            .nav_crowd_add = navs.navCrowdAdd,
            .nav_crowd_remove = navs.navCrowdRemove,
            .nav_crowd_set_target = navs.navCrowdSetTarget,
            .nav_crowd_clear_target = navs.navCrowdClearTarget,
            .nav_crowd_set_speed = navs.navCrowdSetSpeed,
            .nav_crowd_set_area_cost = navs.navCrowdSetAreaCost,
            .nav_crowd_step = navs.navCrowdStep,
            .nav_crowd_wish = navs.navCrowdWish,
            .nav_crowd_place = navs.navCrowdPlace,
            .nav_crowd_report = navs.navCrowdReport,
            .animator_add = figures.animatorAdd,
            .animator_play = figures.animatorPlay,
            .animator_set_speed = figures.animatorSetSpeed,
            .animator_seek = figures.animatorSeek,
            .animator_state = figures.animatorState,
            .animator_param_get = figures.animatorParamGet,
            .animator_param_set = figures.animatorParamSet,
            .animator_events = figures.animatorEvents,
            .animator_root_motion = figures.animatorRootMotion,
            .render3d_instance_create_ex = figures.render3dInstanceCreateEx,
            .render3d_instance_follow = figures.render3dInstanceFollow,
            .render3d_instance_foot_probes = figures.render3dInstanceFootProbes,
            .render3d_instance_feet = figures.render3dInstanceFeet,
            .render3d_instance_aim = figures.render3dInstanceAim,
            .audio_clock = sounds.audioClock,
            .audio_sound_info = sounds.audioSoundInfo,
            .audio_report = sounds.audioReport,
            .audio_play_ex = sounds.audioPlayEx,
            .audio_voice_state = sounds.audioVoiceState,
            .audio_voice_set_position = sounds.audioVoiceSetPosition,
            .audio_voice_set_occlusion = sounds.audioVoiceSetOcclusion,
            .audio_voice_fade = sounds.audioVoiceFade,
            .audio_listener_set = sounds.audioListenerSet,
            .audio_bus_set_gain = sounds.audioBusSetGain,
            .audio_effect_set = sounds.audioEffectSet,
            .music_play = sounds.musicPlay,
            .music_stop = sounds.musicStop,
            .music_stinger = sounds.musicStinger,
            .music_set_gain = sounds.musicSetGain,
            .music_current = sounds.musicCurrent,
            .render_draw_face_text = texts.renderDrawFaceText,
            .render_measure_face_text = texts.renderMeasureFaceText,
            .string_format = texts.stringFormat,
            .locale_current = texts.localeCurrent,
            .locale_next = texts.localeNext,
            .locale_choose = texts.localeChoose,
            .ui_screen_open = panels.uiScreenOpen,
            .ui_screen_close = panels.uiScreenClose,
            .ui_screen_begin = panels.uiScreenBegin,
            .ui_screen_text = panels.uiScreenText,
            .ui_screen_value = panels.uiScreenValue,
            .ui_screen_checked = panels.uiScreenChecked,
            .ui_screen_choice = panels.uiScreenChoice,
            .ui_screen_field = panels.uiScreenField,
            .ui_screen_visible = panels.uiScreenVisible,
            .ui_screen_enabled = panels.uiScreenEnabled,
            .ui_screen_count = panels.uiScreenCount,
            .ui_screen_focus = panels.uiScreenFocus,
            .ui_screen_run = panels.uiScreenRun,
            .ui_screen_clicked = panels.uiScreenClicked,
            .ui_screen_changed = panels.uiScreenChanged,
            .ui_screen_item = panels.uiScreenItem,
            .ui_screen_field_text = panels.uiScreenFieldText,
            .ui_screen_report = panels.uiScreenReport,
            .ui_text_ex = panels.uiTextEx,
            .ui_text_area = panels.uiTextArea,
            .ui_dropdown = panels.uiDropdown,
            .ui_radio_group = panels.uiRadioGroup,
            .ui_stepper = panels.uiStepper,
            .ui_progress = panels.uiProgress,
            .ui_icon_button = panels.uiIconButton,
            .ui_popup_open = panels.uiPopupOpen,
            .ui_popup_close = panels.uiPopupClose,
            .ui_popup_begin = panels.uiPopupBegin,
            .ui_modal_begin = panels.uiModalBegin,
            .ui_popup_end = panels.uiPopupEnd,
            .ui_tooltip = panels.uiTooltip,
            .ui_focus_set = panels.uiFocusSet,
            .ui_focus_get = panels.uiFocusGet,
            .ui_animate = panels.uiAnimate,
            .input_context_set = controls.inputContextSet,
            .input_binding_set = controls.inputBindingSet,
            .input_binding_clear = controls.inputBindingClear,
            .input_rumble = controls.inputRumble,
            .audio_output_count = controls.audioOutputCount,
            .audio_output_name = controls.audioOutputName,
            .audio_output_choose = controls.audioOutputChoose,
        });

        pub fn getApi(version: u32) callconv(.c) ?*const anyopaque {
            if (version == types.api_version_1) return @ptrCast(&v1);
            if (version == types.api_version_2) return @ptrCast(&v2);
            if (version == types.api_version_3) return @ptrCast(&v3);
            if (version == types.api_version_4) return @ptrCast(&v4);
            if (version == types.api_version_5) return @ptrCast(&v5);
            if (version == types.api_version_6) return @ptrCast(&v6);
            if (version == types.api_version_7) return @ptrCast(&v7);
            if (version == types.api_version_8) return @ptrCast(&v8);
            if (version == types.api_version_9) return @ptrCast(&v9);
            if (version == types.api_version_10) return @ptrCast(&v10);
            return null;
        }
    };
}

test {
    _ = asset_calls;
    _ = author_calls;
    _ = author_types;
    _ = content_calls;
    _ = input_calls;
    _ = input_types;
    _ = save_calls;
    _ = save_types;
    _ = policy_calls;
    _ = policy_types;
    _ = mod_calls;
    _ = net_calls;
    _ = net_types;
    _ = engine_calls;
    _ = audio_calls;
    _ = physics_calls;
    _ = render_calls;
    _ = scene_calls;
    _ = ui_calls;
}
