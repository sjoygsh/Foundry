//! What Lua can call, as a table (ADR-0110, `docs/design/lua-3d.md` §3).
//!
//! A row names one entry of `FoundryApi_v10` and says what a header cannot: which integer is a
//! flag, which is one of a set of names, and when the call may be made. Everything else comes from
//! the entry's own type in `foundry.h`, so a row that does not fit it does not compile. From the
//! row this builds what `described.c` reads arguments by, and the thunk that makes the call.
//!
//! **Every entry of the table is here,** as a row or in one of the lists after them, each with its
//! reason. An entry in neither, or in two, does not compile.
//!
//! No thunk touches Lua, so no Lua error can cross one (`scripting.md` §4).

const std = @import("std");
const root = @import("root.zig");
const c = root.c;

const Api = c.FoundryApi_v10;

// -- What a row says ----------------------------------------------------------------------------

/// How to read an integer the header leaves bare.
pub const Rule = union(enum) {
    /// Whatever the type says. A bare `u8` or `i32` needs one of the others.
    auto,
    /// A handle, an id or one of either, or nil for none; or a struct in `initials`, or nil for that.
    maybe,
    /// A struct behind a pointer, or nil for no pointer.
    or_null,
    /// An integer whose largest value means none, or every one, and is nil.
    rest,
    /// An answered integer for which this value means none, and is nil.
    none: u64,
    /// A field that says something only beside another: how to read it for each value of that one, and
    /// nil for any other.
    by: struct { field: [:0]const u8, cases: []const Case },
    number,
    flag,
    /// A `u32` that is one.
    wide_flag,
    /// One of these.
    one_of: *const c.ScriptNames,
    /// A bit for each of these.
    bits: *const c.ScriptNames,
    /// The same, over an array of 64-bit words.
    set: *const c.ScriptNames,
    /// A field that points at many numbers, and the field that says how many values they are.
    flat: [:0]const u8,
    /// A field that points at up to `limit` values, likewise.
    items: struct { count: [:0]const u8, limit: u32 },
    /// A `FoundryResult`, by its label.
    result,
};

pub const Case = struct { value: u64, rule: Rule = .auto };

pub const Param = union(enum) {
    /// The package's own identity.
    self,
    in: Rule,
    out: Rule,
    /// A value the entry reads and writes back.
    changed: Rule,
    /// A buffer of at most this many bytes the entry writes; the same with a string in it to edit; and
    /// after how much each holds, how long it is.
    words: u32,
    edited: u32,
    /// Bytes for the network, of at most this many: a string the entry reads, and then how many it has;
    /// and a buffer it writes, as `words` is.
    payload: u32,
    bytes: u32,
    length,
    /// A message's arguments, and then how many.
    args,
    /// A widget's id, taken from the text that is the next parameter.
    widget,
    /// An array the entry reads, of at most this many, and then how many it has.
    items: Items,
    /// Numbers, as a flat table or a string of bytes; `void` in the header is bytes.
    flat,
    count,
    /// An array the entry fills, of at most this many; how many fit; and how many it wrote.
    list: Items,
    capacity,
    found,
    /// An out struct whose field of this name is how many the list before it has.
    counted: [:0]const u8,
    /// Whether there is an answer at all, after it.
    whether,
    /// A place in a walk, which Lua gives back to go on: from nil at first; always, for a walk
    /// another call begins; and only answered, by the call that begins one.
    cursor: Walk,
    resumes: Walk,
    begins: Walk,
    /// Zero, or no pointer: something a script has no use for.
    zero,
};

pub const Items = struct { limit: u32, rule: Rule = .auto };
/// Which walk a cursor is part of.
pub const Walk = enum(u32) { query = 100, packages, languages, net_grants, net_channels, net_peers };

pub const Row = struct {
    entry: [:0]const u8,
    when: u32 = any,
    params: []const Param,
    /// The parameter, from 1, whose value this call puts in the ledger, or takes out (ADR-0112).
    takes: ?Mark = null,
    ends: ?Mark = null,
    /// It answers handles it did not make.
    borrows: bool = false,
    /// The parameter, from 1, whose entity this package has to have spawned.
    owned: u8 = 0,
    spawns: bool = false,
    /// The parameter, from 1, that has to be in the ledger, because the ABI keeps no owner for it.
    mine: u8 = 0,
    /// The parameter, from 1, that is a peer, whose session has to be in the ledger.
    peer: u8 = 0,
    /// The kind the ledger has to have one of, or the answer is `end`.
    holding: u8 = 0,
    /// The parameter, from 1, that is 0 for a mesh to look at.
    looks: u8 = 0,
    /// The parameter, from 1, whose answer says what was in the way of `already_exists`.
    tells: u8 = 0,
    /// A `ScriptNote`: what stays when no handle says so.
    notes: u8 = c.SCRIPT_NOTE_NONE,
    /// A `ScriptScope` it opens, and one it closes, which have to come out even in a frame.
    opens: u8 = c.SCRIPT_SCOPE_NONE,
    closes: u8 = c.SCRIPT_SCOPE_NONE,
};
pub const Mark = struct { param: u8, kind: u8 };

const prepare: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_PREPARE;
const update: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_UPDATE;
const frame: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_FRAME;
const setup: u32 = 1 << c.FOUNDRY_SCRIPT_PHASE_SETUP;
/// Where the world may be changed.
const changing = setup | update;
/// Where the host knows which mod is asking.
const running = changing | frame;
const any = prepare | running;

/// What a struct's bare integers are. Every one has to be said.
const FieldRule = struct {
    type: type,
    field: []const u8,
    rule: Rule = .auto,
    /// Names that index an array field, in place of 1, 2, 3.
    keys: ?*const c.ScriptNames = null,
};

pub const grants = namesOf("FOUNDRY_GRANT_", &.{}, false);
pub const keys = namesOf("FOUNDRY_KEY_", &.{}, false);
pub const modifiers = namesOf("FOUNDRY_MODIFIER_", &.{}, true);
const mouse_buttons = namesOf("FOUNDRY_MOUSE_", &.{}, false);
pub const pad_buttons = namesOf("FOUNDRY_PAD_", &.{ "FOUNDRY_PAD_AXIS_", "FOUNDRY_PAD_KIND_", "FOUNDRY_PAD_LABEL_" }, false);
const pad_axes = namesOf("FOUNDRY_PAD_AXIS_", &.{}, false);

const blends = literal(&.{ "alpha", "additive", "none" });
const alignments = namesOf("FOUNDRY_ALIGN_", &.{}, false);
const axes = namesOf("FOUNDRY_UI_AXIS_", &.{}, false);
const directions = literal(&.{ "up", "down", "top", "bottom" });
const package_lists = namesOf("FOUNDRY_PACKAGES_", &.{}, false);

const nav_ways = namesOf("FOUNDRY_NAV_", &.{ "FOUNDRY_NAV_AGENT_", "FOUNDRY_NAV_MAX_" }, false);
const nav_states = namesOf("FOUNDRY_NAV_AGENT_", &.{}, false);

const net_roles = constants("FOUNDRY_NET_", &.{ "SERVER", "CLIENT" });
const net_disconnects = namesOf("FOUNDRY_NET_DISCONNECT_", &.{}, false);
const net_refusals = namesOf("FOUNDRY_NET_REFUSAL_", &.{}, false);
const net_payload = c.FOUNDRY_SCRIPT_MAX_PAYLOAD;

const field_rules = [_]FieldRule{
    .{ .type = c.FoundryHostInfo, .field = "os", .rule = .{ .one_of = namesOf("FOUNDRY_OS_", &.{}, false) } },
    .{ .type = c.FoundryHostInfo, .field = "renderer", .rule = .{ .one_of = namesOf("FOUNDRY_RENDERER_", &.{}, false) } },
    .{ .type = c.FoundryHostInfo, .field = "has_window", .rule = .flag },
    .{ .type = c.FoundryKeyboardState, .field = "held", .rule = .{ .set = keys } },
    .{ .type = c.FoundryKeyboardState, .field = "pressed", .rule = .{ .set = keys } },
    .{ .type = c.FoundryKeyboardState, .field = "released", .rule = .{ .set = keys } },
    .{ .type = c.FoundryKeyboardState, .field = "modifiers", .rule = .{ .bits = modifiers } },
    .{ .type = c.FoundryKeyboardState, .field = "focused", .rule = .flag },
    .{ .type = c.FoundryMouseState, .field = "motion_unit", .rule = .{ .one_of = namesOf("FOUNDRY_MOTION_", &.{}, false) } },
    .{ .type = c.FoundryMouseState, .field = "buttons_held", .rule = .{ .bits = mouse_buttons } },
    .{ .type = c.FoundryMouseState, .field = "buttons_pressed", .rule = .{ .bits = mouse_buttons } },
    .{ .type = c.FoundryMouseState, .field = "buttons_released", .rule = .{ .bits = mouse_buttons } },
    .{ .type = c.FoundryMouseState, .field = "captured", .rule = .flag },
    .{ .type = c.FoundryGamepadState, .field = "connected", .rule = .flag },
    .{ .type = c.FoundryGamepadState, .field = "kind", .rule = .{ .one_of = namesOf("FOUNDRY_PAD_KIND_", &.{}, false) } },
    .{ .type = c.FoundryGamepadState, .field = "buttons_held", .rule = .{ .bits = pad_buttons } },
    .{ .type = c.FoundryGamepadState, .field = "buttons_pressed", .rule = .{ .bits = pad_buttons } },
    .{ .type = c.FoundryGamepadState, .field = "buttons_released", .rule = .{ .bits = pad_buttons } },
    .{ .type = c.FoundryGamepadState, .field = "axes", .keys = pad_axes },
    .{ .type = c.FoundryGamepadState, .field = "face", .rule = .{ .one_of = namesOf("FOUNDRY_PAD_LABEL_", &.{}, false) } },
    .{ .type = c.FoundryActionState, .field = "held", .rule = .flag },
    .{ .type = c.FoundryActionState, .field = "pressed", .rule = .flag },
    .{ .type = c.FoundryActionState, .field = "released", .rule = .flag },
    .{ .type = c.FoundryActionState, .field = "kind", .rule = .{ .one_of = namesOf("FOUNDRY_ACTION_", &.{}, false) } },
    .{ .type = c.FoundryLight3DDesc, .field = "kind", .rule = .{ .one_of = literal(&.{ "directional", "point", "spot" }) } },
    .{ .type = c.FoundryLight3DDesc, .field = "casts_shadow", .rule = .flag },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "flags", .rule = .{ .bits = namesOf("FOUNDRY_MESH_", &.{}, true) } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "positions", .rule = .{ .flat = "vertex_count" } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "normals", .rule = .{ .flat = "vertex_count" } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "tangents", .rule = .{ .flat = "vertex_count" } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "uvs", .rule = .{ .flat = "vertex_count" } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "colors", .rule = .{ .flat = "vertex_count" } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "indices", .rule = .{ .flat = "index_count" } },
    .{ .type = c.FoundryRuntimeMeshDesc, .field = "submeshes", .rule = .{ .items = .{ .count = "submesh_count", .limit = 64 } } },
    .{ .type = c.FoundryRuntimeTextureDesc, .field = "color_space", .rule = .{ .one_of = namesOf("FOUNDRY_COLOR_SPACE_", &.{}, false) } },
    .{ .type = c.FoundryRuntimeTextureDesc, .field = "filter", .rule = .{ .one_of = namesOf("FOUNDRY_FILTER_", &.{}, false) } },
    .{ .type = c.FoundryRuntimeTextureDesc, .field = "wrap", .rule = .{ .one_of = namesOf("FOUNDRY_WRAP_", &.{}, false) } },
    .{ .type = c.FoundryRuntimeTextureDesc, .field = "mipmaps", .rule = .wide_flag },
    .{ .type = c.FoundryRuntimeTextureDesc, .field = "pixels", .rule = .{ .flat = "pixel_bytes" } },
    .{ .type = c.FoundryRuntimeMaterialDesc, .field = "flags", .rule = .{ .bits = namesOf("FOUNDRY_MATERIAL_", &.{}, true) } },
    .{ .type = c.FoundryRuntimeMaterialDesc, .field = "alpha_mode", .rule = .{ .one_of = namesOf("FOUNDRY_ALPHA_", &.{}, false) } },
    // Two dimensions, and three.
    .{ .type = c.FoundryPhysicsShape, .field = "kind", .rule = .{ .one_of = literal(&.{ "box", "circle" }) } },
    .{ .type = c.FoundryPhysicsBodyDesc, .field = "kind", .rule = .{ .one_of = literal(&.{ "static", "movable", "trigger" }) } },
    .{ .type = c.FoundryPhysicsHit, .field = "body", .rule = .maybe },
    .{ .type = c.FoundryPhysicsHit, .field = "grid", .rule = .maybe },
    .{ .type = c.FoundryPhysicsQueryHit, .field = "body", .rule = .maybe },
    .{ .type = c.FoundryPhysicsQueryHit, .field = "grid", .rule = .maybe },
    .{ .type = c.FoundryPhysicsMoveResult, .field = "started_inside", .rule = .flag },
    .{ .type = c.FoundryShape3D, .field = "kind", .rule = .{ .one_of = namesOf("FOUNDRY_SHAPE_", &.{}, false) } },
    .{ .type = c.FoundryFilter3D, .field = "ignore", .rule = .maybe },
    .{ .type = c.FoundryBody3DDescEx, .field = "kind", .rule = .{ .one_of = literal(&.{ "static", "kinematic" }) } },
    .{ .type = c.FoundryBody3DDescEx, .field = "surface", .rule = .maybe },
    .{ .type = c.FoundryBody3DDescEx, .field = "content", .rule = .maybe },
    .{ .type = c.FoundryBody3DDescEx, .field = "positions", .rule = .{ .flat = "position_count" } },
    .{ .type = c.FoundryBody3DDescEx, .field = "indices", .rule = .{ .flat = "index_count" } },
    .{ .type = c.FoundryCharacterMove, .field = "ground_body", .rule = .maybe },
    .{ .type = c.FoundryCharacterMove, .field = "ground_triangle", .rule = .rest },
    .{ .type = c.FoundryCharacterMove, .field = "grounded", .rule = .flag },
    .{ .type = c.FoundryCharacterMove, .field = "ceiling", .rule = .flag },
    .{ .type = c.FoundryCharacterMove, .field = "snapped", .rule = .flag },
    .{ .type = c.FoundryCharacterMove, .field = "depenetrated", .rule = .flag },
    .{ .type = c.FoundryCharacterMove, .field = "stuck", .rule = .flag },
    .{ .type = c.FoundryCharacterMoveEx, .field = "ground_surface", .rule = .maybe },
    .{ .type = c.FoundryCharacterMoveEx, .field = "pushed_body", .rule = .maybe },
    .{ .type = c.FoundryHit3DEx, .field = "triangle", .rule = .rest },
    .{ .type = c.FoundryHit3DEx, .field = "started_inside", .rule = .flag },
    .{ .type = c.FoundryHit3DEx, .field = "one_sided", .rule = .flag },
    .{ .type = c.FoundryHit3DEx, .field = "surface", .rule = .maybe },
    .{ .type = c.FoundryOverlap3D, .field = "triangle", .rule = .rest },
    .{ .type = c.FoundryContact3D, .field = "triangle", .rule = .rest },
    .{ .type = c.FoundryContact3D, .field = "one_sided", .rule = .flag },
    .{ .type = c.FoundryContact3D, .field = "surface", .rule = .maybe },
    .{ .type = c.FoundryPhysics3DReport, .field = "queries", .keys = literal(&.{ "rays", "casts", "sweeps", "overlaps", "contacts", "character_moves" }) },

    // Navigation.
    .{ .type = c.FoundryNavMeshState, .field = "state", .rule = .{ .one_of = namesOf("FOUNDRY_WORK_", &.{}, false) } },
    .{ .type = c.FoundryNavMeshState, .field = "result", .rule = .result },
    .{ .type = c.FoundryNavLocation, .field = "area", .rule = .maybe },
    .{ .type = c.FoundryNavFilter, .field = "areas", .rule = .{ .items = .{ .count = "area_count", .limit = c.FOUNDRY_NAV_MAX_AREAS } } },
    .{ .type = c.FoundryNavFilter, .field = "excluded_links", .rule = .{ .bits = nav_ways } },
    .{ .type = c.FoundryNavCorner, .field = "by", .rule = .{ .one_of = nav_ways } },
    .{ .type = c.FoundryNavPath, .field = "complete", .rule = .flag },
    .{ .type = c.FoundryNavWish, .field = "state", .rule = .{ .one_of = nav_states } },
    .{ .type = c.FoundryNavWish, .field = "on_link", .rule = .flag },
    .{ .type = c.FoundryNavWish, .field = "complete", .rule = .flag },
    .{ .type = c.FoundryNavCrowdReport, .field = "agents_in", .keys = nav_states },

    // An asset asked for ahead.
    .{ .type = c.FoundryAssetStatus, .field = "state", .rule = .{ .one_of = namesOf("FOUNDRY_WORK_", &.{}, false) } },
    .{ .type = c.FoundryAssetStatus, .field = "result", .rule = .result },
    .{ .type = c.FoundryAssetStatus, .field = "asset", .rule = .maybe },

    // Drawing, panels and words.
    .{ .type = c.FoundryRenderSprite, .field = "blend", .rule = .{ .one_of = blends } },
    .{ .type = c.FoundryRenderSprite, .field = "flip_x", .rule = .flag },
    .{ .type = c.FoundryRenderSprite, .field = "flip_y", .rule = .flag },
    .{ .type = c.FoundryRenderTextOptions, .field = "blend", .rule = .{ .one_of = blends } },
    .{ .type = c.FoundryTextStyle, .field = "alignment", .rule = .{ .one_of = alignments } },
    .{ .type = c.FoundryTextStyle, .field = "distance", .rule = .flag },
    .{ .type = c.FoundryUiPlotOptions, .field = "has_min", .rule = .flag },
    .{ .type = c.FoundryUiPlotOptions, .field = "has_max", .rule = .flag },
    .{ .type = c.FoundryUiReorderMove, .field = "moved", .rule = .flag },
    .{ .type = c.FoundryUiTextOptions, .field = "alignment", .rule = .{ .one_of = alignments } },
    .{ .type = c.FoundryUiTextOptions, .field = "has_color", .rule = .flag },
    .{ .type = c.FoundryUiTextOptions, .field = "distance", .rule = .flag },
    .{ .type = c.FoundryUiChange, .field = "changed", .rule = .flag },
    .{ .type = c.FoundryUiChange, .field = "checked", .rule = .flag },
    .{ .type = c.FoundryPackageReport, .field = "known", .rule = .flag },
    .{ .type = c.FoundryPackageReport, .field = "reordered", .rule = .flag },
    .{ .type = c.FoundryPackageEntry, .field = "native", .rule = .flag },
    .{ .type = c.FoundryLocale, .field = "chosen", .rule = .flag },
    .{ .type = c.FoundryBindingChange, .field = "saved", .rule = .{ .one_of = namesOf("FOUNDRY_BINDINGS_", &.{}, false) } },
    .{ .type = c.FoundryBindingChange, .field = "conflict", .rule = .maybe },

    // Figures.
    .{ .type = c.FoundryAnimatorPlay, .field = "phase", .rule = .{ .one_of = namesOf("FOUNDRY_ANIMATOR_", &.{"FOUNDRY_ANIMATOR_MAX_"}, false) } },
    .{ .type = c.FoundryAnimatorState, .field = "machine", .rule = .maybe },
    .{ .type = c.FoundryAnimatorState, .field = "resolved", .rule = .flag },
    .{ .type = c.FoundryAnimatorState, .field = "finished", .rule = .flag },
    .{ .type = c.FoundryFootGround, .field = "hit", .rule = .flag },

    // Sound.
    .{ .type = c.FoundrySoundInfo, .field = "streamed", .rule = .flag },
    .{ .type = c.FoundrySoundInfo, .field = "loops", .rule = .flag },
    .{ .type = c.FoundryPlayDesc, .field = "priority", .rule = .number },
    .{ .type = c.FoundryPlayDesc, .field = "looping", .rule = .flag },
    .{ .type = c.FoundryPlayDesc, .field = "spatial", .rule = .flag },
    .{ .type = c.FoundryVoiceState, .field = "started", .rule = .flag },
    .{ .type = c.FoundryFadeDesc, .field = "what", .rule = .{ .one_of = literal(&.{ "envelope", "gain" }) } },
    .{ .type = c.FoundryFadeDesc, .field = "curve", .rule = .{ .one_of = literal(&.{ "linear", "equal_power" }) } },
    .{ .type = c.FoundryFadeDesc, .field = "stop", .rule = .flag },
    .{ .type = c.FoundryBinding, .field = "axis", .rule = .{ .one_of = namesOf("FOUNDRY_AXIS_", &.{}, false) } },
    .{ .type = c.FoundryBinding, .field = "overridden", .rule = .flag },

    // The network.
    .{ .type = c.FoundryNetEndpoint, .field = "address", .rule = .number },
    .{ .type = c.FoundryNetGrantInfo, .field = "role", .rule = .{ .one_of = net_roles } },
    .{ .type = c.FoundryNetChannelDesc, .field = "direction", .rule = .{ .one_of = constants("FOUNDRY_NET_", &.{ "CLIENT_TO_SERVER", "SERVER_TO_CLIENT", "BIDIRECTIONAL" }) } },
    .{ .type = c.FoundryNetChannelDesc, .field = "delivery", .rule = .{ .one_of = constants("FOUNDRY_NET_", &.{ "RELIABLE", "LATEST_STATE" }) } },
    .{ .type = c.FoundryNetSessionInfo, .field = "role", .rule = .{ .one_of = net_roles } },
    .{ .type = c.FoundryNetSessionInfo, .field = "state", .rule = .{ .one_of = namesOf("FOUNDRY_NET_SESSION_", &.{}, false) } },
    .{ .type = c.FoundryNetSessionInfo, .field = "listening", .rule = .flag },
    .{ .type = c.FoundryNetSessionInfo, .field = "listen_endpoint", .rule = .{ .by = .{ .field = "listening", .cases = &.{.{ .value = 1 }} } } },
    .{ .type = c.FoundryNetPeerInfo, .field = "state", .rule = .{ .one_of = namesOf("FOUNDRY_NET_PEER_", &.{}, false) } },
    .{ .type = c.FoundryNetEvent, .field = "kind", .rule = .{ .one_of = namesOf("FOUNDRY_NET_EVENT_", &.{}, false) } },
    .{ .type = c.FoundryNetEvent, .field = "ending", .rule = .{ .by = .{ .field = "kind", .cases = &.{.{ .value = c.FOUNDRY_NET_EVENT_ENDED }} } } },
    .{ .type = c.FoundryNetEnding, .field = "kind", .rule = .{ .one_of = namesOf("FOUNDRY_NET_ENDING_", &.{}, false) } },
    // Whose names a code is among, the header says by the ending's kind.
    .{ .type = c.FoundryNetEnding, .field = "code", .rule = .{ .by = .{ .field = "kind", .cases = &.{
        .{ .value = c.FOUNDRY_NET_ENDING_LOCAL, .rule = .{ .one_of = net_disconnects } },
        .{ .value = c.FOUNDRY_NET_ENDING_PEER_DISCONNECTED, .rule = .{ .one_of = net_disconnects } },
        .{ .value = c.FOUNDRY_NET_ENDING_REFUSED, .rule = .{ .one_of = net_refusals } },
        .{ .value = c.FOUNDRY_NET_ENDING_REFUSED_BY_PEER, .rule = .{ .one_of = net_refusals } },
        .{ .value = c.FOUNDRY_NET_ENDING_TIMED_OUT, .rule = .{ .one_of = namesOf("FOUNDRY_NET_DEADLINE_", &.{}, false) } },
        .{ .value = c.FOUNDRY_NET_ENDING_PROTOCOL, .rule = .{ .one_of = namesOf("FOUNDRY_NET_FAULT_", &.{}, false) } },
        .{ .value = c.FOUNDRY_NET_ENDING_TRANSPORT, .rule = .{ .one_of = namesOf("FOUNDRY_NET_FAILURE_", &.{}, false) } },
    } } } },
    .{ .type = c.FoundryNetEnding, .field = "index", .rule = .{ .by = .{ .field = "kind", .cases = &.{
        .{ .value = c.FOUNDRY_NET_ENDING_REFUSED, .rule = .{ .none = c.FOUNDRY_NET_NO_INDEX } },
        .{ .value = c.FOUNDRY_NET_ENDING_REFUSED_BY_PEER, .rule = .{ .none = c.FOUNDRY_NET_NO_INDEX } },
    } } } },
    .{ .type = c.FoundryNetDelivery, .field = "kind", .rule = .{ .one_of = namesOf("FOUNDRY_NET_DELIVERY_", &.{}, false) } },
};

/// The handles Lua may hold. A handle type that is not here cannot cross. `made` is what the ledger
/// keeps one as, for what a script can make.
const Handle = struct { type: type, tag: u8, what: [:0]const u8, scoped: bool = false, made: u8 = 0, fleeting: bool = false };
const handles = [_]Handle{
    .{ .type = c.FoundryEntity, .tag = c.TAG_ENTITY, .what = "an entity" },
    .{ .type = c.FoundryRecord, .tag = c.TAG_RECORD, .what = "a record", .scoped = true },
    .{ .type = c.FoundryPackage, .tag = c.TAG_PACKAGE, .what = "a package", .scoped = true },
    .{ .type = c.FoundryComponentType, .tag = c.TAG_COMPONENT_TYPE, .what = "a component type", .scoped = true },
    .{ .type = c.FoundryInstance, .tag = c.TAG_INSTANCE, .what = "an instance", .made = c.SCRIPT_MADE_INSTANCE },
    .{ .type = c.FoundryLight, .tag = c.TAG_LIGHT, .what = "a light", .made = c.SCRIPT_MADE_LIGHT },
    .{ .type = c.FoundryRuntimeMesh, .tag = c.TAG_RUNTIME_MESH, .what = "a runtime mesh", .made = c.SCRIPT_MADE_MESH },
    .{ .type = c.FoundryRuntimeTexture, .tag = c.TAG_RUNTIME_TEXTURE, .what = "a runtime texture", .made = c.SCRIPT_MADE_TEXTURE },
    .{ .type = c.FoundryRuntimeMaterial, .tag = c.TAG_RUNTIME_MATERIAL, .what = "a runtime material", .made = c.SCRIPT_MADE_MATERIAL },
    .{ .type = c.FoundryParticleEmitter, .tag = c.TAG_EMITTER, .what = "a particle emitter", .made = c.SCRIPT_MADE_EMITTER },
    .{ .type = c.FoundryBody, .tag = c.TAG_BODY_2D, .what = "a 2D body", .made = c.SCRIPT_MADE_BODY_2D },
    .{ .type = c.FoundryGrid, .tag = c.TAG_GRID_2D, .what = "a grid" },
    .{ .type = c.FoundryBody3D, .tag = c.TAG_BODY, .what = "a body", .made = c.SCRIPT_MADE_BODY },
    .{ .type = c.FoundryCharacter, .tag = c.TAG_CHARACTER, .what = "a character", .made = c.SCRIPT_MADE_CHARACTER },
    .{ .type = c.FoundryNavMesh, .tag = c.TAG_NAV_MESH, .what = "a navigation mesh", .made = c.SCRIPT_MADE_NAV_MESH },
    .{ .type = c.FoundryNavCrowd, .tag = c.TAG_NAV_CROWD, .what = "a crowd", .made = c.SCRIPT_MADE_NAV_CROWD },
    .{ .type = c.FoundryNavAgent, .tag = c.TAG_NAV_AGENT, .what = "an agent" },
    .{ .type = c.FoundryAsset, .tag = c.TAG_ASSET, .what = "an asset", .made = c.SCRIPT_MADE_ASSET },
    .{ .type = c.FoundryAssetRequest, .tag = c.TAG_ASSET_REQUEST, .what = "an asset request", .made = c.SCRIPT_MADE_REQUEST },
    .{ .type = c.FoundryTexture, .tag = c.TAG_TEXTURE, .what = "a texture", .made = c.SCRIPT_MADE_SPRITE_TEXTURE },
    .{ .type = c.FoundryUiScreen, .tag = c.TAG_SCREEN, .what = "a screen", .made = c.SCRIPT_MADE_SCREEN },
    .{ .type = c.FoundryVoice, .tag = c.TAG_VOICE, .what = "a voice", .made = c.SCRIPT_MADE_VOICE, .fleeting = true },
    .{ .type = c.FoundryNetSession, .tag = c.TAG_NET_SESSION, .what = "a network session", .made = c.SCRIPT_MADE_NET_SESSION },
    .{ .type = c.FoundryNetPeer, .tag = c.TAG_NET_PEER, .what = "a network peer", .fleeting = true },
};

const no_turn: c.FoundryQuat = .{ .x = 0, .y = 0, .z = 0, .w = 1 };
/// What a struct holds before its fields are read, where zero would never do. It may then be given
/// in part.
const Initial = struct { type: type, value: *const anyopaque };
const initials = [_]Initial{
    .{ .type = c.FoundryTransform, .value = &c.FoundryTransform{ .translation = std.mem.zeroes(c.FoundryVec3), .rotation = no_turn, .scale = .{ .x = 1, .y = 1, .z = 1 } } },
    .{ .type = c.FoundryLight3DDesc, .value = &blk: {
        var light = std.mem.zeroes(c.FoundryLight3DDesc);
        light.rotation = no_turn;
        const kept = light;
        break :blk kept;
    } },
    .{ .type = c.FoundryPhysicsBodyDesc, .value = &std.mem.zeroInit(c.FoundryPhysicsBodyDesc, .{ .layer = 1, .mask = std.math.maxInt(u32) }) },
    .{ .type = c.FoundryPose3D, .value = &c.FoundryPose3D{ .position = std.mem.zeroes(c.FoundryVec3), .rotation = no_turn } },
    .{ .type = c.FoundryShape3D, .value = &std.mem.zeroes(c.FoundryShape3D) },
    .{ .type = c.FoundryFilter3D, .value = &std.mem.zeroInit(c.FoundryFilter3D, .{ .mask = std.math.maxInt(u32) }) },
    .{ .type = c.FoundryNavFilter, .value = &std.mem.zeroes(c.FoundryNavFilter) },
    .{ .type = c.FoundryFootGround, .value = &std.mem.zeroes(c.FoundryFootGround) },
    // The rest are the header's own `foundry_*()`, which a test holds them to.
    .{ .type = c.FoundryBody3DDescEx, .value = &std.mem.zeroInit(c.FoundryBody3DDescEx, .{
        .size = @sizeOf(c.FoundryBody3DDescEx),
        .pose = .{ .position = std.mem.zeroes(c.FoundryVec3), .rotation = no_turn },
        .scale = .{ .x = 1, .y = 1, .z = 1 },
        .layer = 1,
        .mask = std.math.maxInt(u32),
    }) },
    .{ .type = c.FoundryNavCrowdDesc, .value = &c.FoundryNavCrowdDesc{
        .size = @sizeOf(c.FoundryNavCrowdDesc),
        .max_agents = 16,
        .max_searches_per_step = 8,
        .max_nodes = 4096,
        .blocked_ticks = 60,
        .horizon = 1.5,
    } },
    .{ .type = c.FoundryRenderSprite, .value = &std.mem.zeroInit(c.FoundryRenderSprite, .{
        .uv = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .tint = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    }) },
    .{ .type = c.FoundryRenderTextOptions, .value = &std.mem.zeroInit(c.FoundryRenderTextOptions, .{ .scale = 1, .tint = .{ .r = 1, .g = 1, .b = 1, .a = 1 } }) },
    .{ .type = c.FoundryUiPlotOptions, .value = &std.mem.zeroInit(c.FoundryUiPlotOptions, .{ .height = 40 }) },
    .{ .type = c.FoundryUiTextOptions, .value = &std.mem.zeroInit(c.FoundryUiTextOptions, .{
        .size = @sizeOf(c.FoundryUiTextOptions),
        .scale = 1,
        .color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    }) },
    .{ .type = c.FoundryBinding, .value = &std.mem.zeroInit(c.FoundryBinding, .{ .scale = 1, .threshold = 0.5, .deadzone = 0.15 }) },
    .{ .type = c.FoundryAnimatorPlay, .value = &std.mem.zeroInit(c.FoundryAnimatorPlay, .{ .size = @sizeOf(c.FoundryAnimatorPlay), .speed = 1 }) },
    .{ .type = c.FoundryPlayDesc, .value = &std.mem.zeroInit(c.FoundryPlayDesc, .{
        .size = @sizeOf(c.FoundryPlayDesc),
        .priority = c.FOUNDRY_AUDIO_PRIORITY_DEFAULT,
        .gain = 1,
        .pitch = 1,
        .envelope = 1,
    }) },
    .{ .type = c.FoundryNavAgentDesc, .value = &std.mem.zeroInit(c.FoundryNavAgentDesc, .{
        .size = @sizeOf(c.FoundryNavAgentDesc),
        .radius = 0.3,
        .height = 1.8,
        .speed = 1.4,
        .acceleration = 8,
        .arrival_radius = 0.25,
        .replan_ticks = 15,
        .target_extent = .{ .x = 0.5, .y = 2, .z = 0.5 },
    }) },
    .{ .type = c.FoundryRuntimeMaterialDesc, .value = &blk: {
        var material = std.mem.zeroes(c.FoundryRuntimeMaterialDesc);
        material.size = @sizeOf(c.FoundryRuntimeMaterialDesc);
        material.base_color = @splat(1);
        material.alpha_cutoff = 0.5;
        material.roughness = 1;
        material.normal_scale = 1;
        material.occlusion_strength = 1;
        material.emissive_strength = 1;
        const kept = material;
        break :blk kept;
    } },
};

/// Structs that are one of their fields, and what a refusal asks for.
const Either = struct { type: type, what: [:0]const u8 };
const eithers = [_]Either{
    .{ .type = c.FoundryMaterialRef, .what = "a material's id or a runtime material" },
    .{ .type = c.FoundryTextureRef, .what = "a texture's id or a runtime texture" },
};

const hold: u8 = c.SCRIPT_MADE_HOLD;
const upload = namesOf("FOUNDRY_RUNTIME_", &.{}, false);
fn ending(comptime T: type) Mark {
    return .{ .param = 1, .kind = handleOf(T).?.made };
}

// -- The rows -----------------------------------------------------------------------------------

/// Binding 3's calls. The policy and the input reads belong to a package that is running: only then
/// does the host know which mod is asking, and only then is there a tick or a frame to have an input.
const rows = [_]Row{
    // The policy, and the program this is (ADR-0105, ADR-0108).
    .{ .entry = "mod_granted", .when = running, .params = &.{ .self, .{ .in = .{ .one_of = grants } }, .{ .out = .flag } } },
    .{ .entry = "mod_limits", .when = running, .params = &.{ .self, .{ .out = .auto } } },
    .{ .entry = "mod_hold_acquire", .when = running, .takes = .{ .param = 2, .kind = hold }, .params = &.{ .self, .{ .in = .{ .one_of = grants } } } },
    .{ .entry = "mod_hold_release", .when = running, .ends = .{ .param = 2, .kind = hold }, .params = &.{ .self, .{ .in = .{ .one_of = grants } } } },
    .{ .entry = "host_info", .params = &.{.{ .out = .auto }} },

    // Input, as the tick sees it (ADR-0090).
    .{ .entry = "input_keyboard", .when = running, .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_key_from_name", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .{ .one_of = keys } } } },
    .{ .entry = "input_key_name", .when = running, .params = &.{ .{ .in = .{ .one_of = keys } }, .{ .out = .auto } } },
    .{ .entry = "input_key_label", .when = running, .params = &.{ .{ .in = .{ .one_of = keys } }, .{ .out = .auto } } },
    .{ .entry = "input_mouse", .when = running, .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_gamepad_slots", .when = running, .params = &.{.{ .out = .auto }} },
    .{ .entry = "input_gamepad", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "input_action", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "input_action_binding_count", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "input_action_binding", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "input_context_enabled", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .flag } } },

    // The world. A script changes only the entities it spawned, as it does their components.
    .{ .entry = "record_get_f64", .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "world_add_component", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .zero, .zero } },
    .{ .entry = "world_remove_component", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "world_query_begin", .params = &.{ .{ .items = .{ .limit = 8 } }, .count, .{ .begins = .query } } },
    .{ .entry = "world_query_next", .params = &.{ .{ .resumes = .query }, .{ .out = .auto } } },
    .{ .entry = "world_spawn_scene", .when = changing, .spawns = true, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "world_transform_get", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "world_transform_set", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "world_parent_get", .params = &.{ .{ .in = .auto }, .{ .out = .maybe } } },
    .{ .entry = "world_parent_set", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .maybe }, .{ .in = .{ .one_of = literal(&.{ "local", "keep_world" }) } } } },
    .{ .entry = "world_world_transform", .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },

    // Instances and lights, which the frame may make and move too (ADR-0059).
    .{ .entry = "render3d_instance_create_ex", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "render3d_instance_create_mesh", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .items = .{ .limit = 8 } }, .count, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "render3d_instance_destroy", .when = running, .ends = ending(c.FoundryInstance), .params = &.{.{ .in = .auto }} },
    .{ .entry = "render3d_instance_set_world", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "render3d_instance_set_visible", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .flag } } },
    .{ .entry = "render3d_instance_set_material_ex", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe } } },
    .{ .entry = "render3d_light_create_ex", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "render3d_light_set_ex", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "render3d_light_destroy", .when = running, .ends = ending(c.FoundryLight), .params = &.{.{ .in = .auto }} },
    .{ .entry = "render3d_model_lights_create", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .list = .{ .limit = 64 } }, .capacity, .found } },

    .{ .entry = "render3d_instances_set_worlds", .when = running, .params = &.{ .self, .{ .items = .{ .limit = 1024 } }, .{ .items = .{ .limit = 1024 } }, .count } },
    .{ .entry = "render3d_stats", .when = running, .params = &.{.{ .out = .auto }} },

    // What a script computes (ADR-0063). How its upload stands is the frame's to ask, never a tick's.
    .{ .entry = "runtime_mesh_create", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "runtime_mesh_update", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "runtime_mesh_destroy", .when = running, .ends = ending(c.FoundryRuntimeMesh), .params = &.{.{ .in = .auto }} },
    .{ .entry = "runtime_mesh_state", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .{ .one_of = upload } } } },
    .{ .entry = "runtime_texture_create", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "runtime_texture_write", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .flat, .count } },
    .{ .entry = "runtime_texture_destroy", .when = running, .ends = ending(c.FoundryRuntimeTexture), .params = &.{.{ .in = .auto }} },
    .{ .entry = "runtime_texture_state", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .{ .one_of = upload } } } },
    .{ .entry = "runtime_material_create", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "runtime_material_set", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "runtime_material_destroy", .when = running, .ends = ending(c.FoundryRuntimeMaterial), .params = &.{.{ .in = .auto }} },
    .{ .entry = "runtime_material_state", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .{ .one_of = upload } } } },

    // Particles, stepped on the tick, so only a tick may touch them (ADR-0064).
    .{ .entry = "particles_create", .when = changing, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "particles_destroy", .when = changing, .ends = ending(c.FoundryParticleEmitter), .params = &.{.{ .in = .auto }} },
    .{ .entry = "particles_set_transform", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "particles_play", .when = changing, .params = &.{.{ .in = .auto }} },
    .{ .entry = "particles_stop", .when = changing, .params = &.{.{ .in = .auto }} },
    .{ .entry = "particles_clear", .when = changing, .params = &.{.{ .in = .auto }} },
    .{ .entry = "particles_count", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },

    // Two-dimensional bodies. The ABI keeps no owner for one, so the ledger does.
    .{ .entry = "physics_create_body", .when = changing, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics_destroy_body", .when = changing, .mine = 1, .ends = ending(c.FoundryBody), .params = &.{.{ .in = .auto }} },
    .{ .entry = "physics_move_body", .when = changing, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 16 } }, .capacity, .{ .counted = "hit_count" } } },
    .{ .entry = "physics_query_point", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 64 } }, .capacity, .found, .{ .out = .auto } } },
    .{ .entry = "physics_query_aabb", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 64 } }, .capacity, .found, .{ .out = .auto } } },
    .{ .entry = "physics_query_ray", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 64 } }, .capacity, .found, .{ .out = .auto } } },
    .{ .entry = "physics_body_contacts", .when = running, .params = &.{ .{ .in = .auto }, .{ .list = .{ .limit = 64 } }, .capacity, .found, .{ .out = .auto } } },

    // Bodies and characters, moved in a tick and asked about anywhere (ADR-0075, ADR-0076).
    .{ .entry = "physics3d_body_create_ex", .when = changing, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics3d_body_get_ex", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics3d_body_set_pose", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "physics3d_body_set_filter", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "physics3d_body_set_scale", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "physics3d_body_set_push", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "physics3d_body_move", .when = changing, .borrows = true, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 16 } }, .capacity, .{ .counted = "crushed" } } },
    .{ .entry = "physics3d_body_destroy", .when = changing, .ends = ending(c.FoundryBody3D), .params = &.{.{ .in = .auto }} },
    .{ .entry = "physics3d_character_create_ex", .when = changing, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics3d_character_move_ex", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics3d_character_set_feet", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "physics3d_character_feet", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics3d_character_body", .when = running, .borrows = true, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "physics3d_character_destroy", .when = changing, .ends = ending(c.FoundryCharacter), .params = &.{.{ .in = .auto }} },
    .{ .entry = "physics3d_raycast_ex", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .out = .auto }, .whether } },
    .{ .entry = "physics3d_shape_cast_ex", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .out = .auto }, .whether } },
    .{ .entry = "physics3d_shape_sweep", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .out = .auto }, .whether } },
    .{ .entry = "physics3d_overlap", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .list = .{ .limit = 64 } }, .capacity, .found, .{ .out = .auto } } },
    .{ .entry = "physics3d_contacts", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .list = .{ .limit = 64 } }, .capacity, .found, .{ .out = .auto } } },
    .{ .entry = "physics3d_world_up", .when = running, .params = &.{.{ .out = .auto }} },
    .{ .entry = "physics3d_report", .when = frame, .params = &.{.{ .out = .auto }} },

    // Navigation (ADR-0069, ADR-0070). A mesh to look at is the frame's; one to walk on, the tick's.
    .{ .entry = "nav_mesh_build", .when = running, .looks = 5, .params = &.{ .self, .{ .in = .auto }, .{ .items = .{ .limit = c.FOUNDRY_NAV_MAX_BOXES } }, .count, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "nav_mesh_state", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "nav_locate", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "nav_path", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .list = .{ .limit = 256 } }, .capacity, .{ .counted = "count" } } },
    .{ .entry = "nav_mesh_destroy", .when = running, .ends = ending(c.FoundryNavMesh), .params = &.{.{ .in = .auto }} },
    .{ .entry = "nav_crowd_create", .when = changing, .params = &.{ .self, .{ .in = .auto }, .{ .in = .maybe }, .{ .out = .auto } } },
    .{ .entry = "nav_crowd_destroy", .when = changing, .ends = ending(c.FoundryNavCrowd), .params = &.{.{ .in = .auto }} },
    .{ .entry = "nav_crowd_set_mesh", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_add", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .maybe }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "nav_crowd_remove", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_set_target", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_clear_target", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_set_speed", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_set_area_cost", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_step", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_wish", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "nav_crowd_place", .when = changing, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "nav_crowd_report", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },

    // Figures (ADR-0071 to ADR-0074). What moves one is the tick's; how it stands is only drawn.
    .{ .entry = "animator_add", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe } } },
    .{ .entry = "animator_play", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "animator_set_speed", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "animator_seek", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "animator_state", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "animator_param_get", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "animator_param_set", .when = changing, .owned = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "animator_events", .when = running, .params = &.{ .{ .in = .auto }, .{ .list = .{ .limit = 32 } }, .capacity, .found } },
    .{ .entry = "animator_root_motion", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "render3d_instance_follow", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .in = .maybe } } },
    .{ .entry = "render3d_instance_foot_probes", .when = running, .params = &.{ .{ .in = .auto }, .{ .list = .{ .limit = c.FOUNDRY_ANIMATOR_MAX_LEGS } }, .capacity, .found } },
    .{ .entry = "render3d_instance_feet", .when = running, .params = &.{ .{ .in = .auto }, .{ .items = .{ .limit = c.FOUNDRY_ANIMATOR_MAX_LEGS } }, .count, .{ .in = .flag } } },
    .{ .entry = "render3d_instance_aim", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .or_null } } },

    // Sound (ADR-0066 to ADR-0068). What follows the device is the frame's to ask. v1's four controls
    // look at no owner, so the ledger does.
    .{ .entry = "audio_play_ex", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_stop", .when = running, .mine = 1, .params = &.{.{ .in = .auto }} },
    .{ .entry = "audio_set_gain", .when = running, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_set_pan", .when = running, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_set_pitch", .when = running, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_voice_state", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_voice_set_position", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_voice_set_occlusion", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_voice_fade", .when = running, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_clock", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "audio_sound_info", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_report", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "audio_listener_set", .when = running, .params = &.{ .self, .{ .in = .or_null } } },
    .{ .entry = "audio_bus_set_gain", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "audio_effect_set", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .in = .auto } } },
    .{ .entry = "music_play", .when = running, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "music_stop", .when = running, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "music_stinger", .when = running, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "music_set_gain", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "music_current", .when = frame, .params = &.{ .self, .{ .out = .maybe } } },

    // Drawing in 2D, in a frame (ADR-0107). A texture is an asset's, kept by a reference of its own.
    .{ .entry = "asset_acquire", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "asset_release", .when = running, .mine = 1, .ends = ending(c.FoundryAsset), .params = &.{.{ .in = .auto }} },
    .{ .entry = "asset_acquire_start", .when = running, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "asset_acquire_poll", .when = running, .notes = c.SCRIPT_NOTE_ARRIVED, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "asset_acquire_release", .when = running, .ends = ending(c.FoundryAssetRequest), .params = &.{.{ .in = .auto }} },
    .{ .entry = "render_texture_of_asset", .when = running, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "render_destroy_texture", .when = running, .mine = 1, .ends = ending(c.FoundryTexture), .params = &.{.{ .in = .auto }} },
    .{ .entry = "render_draw_sprite", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "render_draw_text", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe } } },
    .{ .entry = "render_draw_face_text", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe } } },
    .{ .entry = "render_measure_face_text", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .maybe }, .{ .out = .auto } } },
    .{ .entry = "render_camera_get", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "render_stats", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "render_world_to_screen", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "render_screen_to_world", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },

    // Widgets. One that says something is known by it, and any other by a name given first.
    .{ .entry = "ui_begin_row", .when = frame, .opens = c.SCRIPT_SCOPE_ROW, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_end_row", .when = frame, .closes = c.SCRIPT_SCOPE_ROW, .params = &.{} },
    .{ .entry = "ui_begin_scroll", .when = frame, .opens = c.SCRIPT_SCOPE_SCROLL, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_end_scroll", .when = frame, .closes = c.SCRIPT_SCOPE_SCROLL, .params = &.{} },
    .{ .entry = "ui_checkbox", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .changed = .flag }, .{ .out = .flag } } },
    .{ .entry = "ui_slider", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .changed = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_slider_int", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .changed = .number }, .{ .in = .number }, .{ .in = .number }, .{ .out = .flag } } },
    .{ .entry = "ui_collapsing_header", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .changed = .flag } } },
    .{ .entry = "ui_selectable", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .in = .flag }, .{ .out = .flag } } },
    .{ .entry = "ui_separator", .when = frame, .params = &.{} },
    .{ .entry = "ui_spacer", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_text_field", .when = frame, .params = &.{ .{ .in = .auto }, .{ .edited = 4096 }, .capacity, .length, .{ .out = .flag } } },
    .{ .entry = "ui_text_area", .when = frame, .params = &.{ .{ .in = .auto }, .{ .edited = c.FOUNDRY_SCRIPT_MAX_STRING }, .capacity, .length, .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_text_ex", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .maybe } } },
    .{ .entry = "ui_plot", .when = frame, .params = &.{ .flat, .count, .{ .in = .maybe } } },
    .{ .entry = "ui_tabs", .when = frame, .params = &.{ .{ .in = .auto }, .{ .items = .{ .limit = 256 } }, .count, .{ .changed = .auto } } },
    .{ .entry = "ui_dropdown", .when = frame, .params = &.{ .{ .in = .auto }, .{ .items = .{ .limit = 256 } }, .count, .{ .changed = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_radio_group", .when = frame, .params = &.{ .{ .in = .auto }, .{ .items = .{ .limit = 256 } }, .count, .{ .in = .{ .one_of = axes } }, .{ .changed = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_stepper", .when = frame, .params = &.{ .{ .in = .auto }, .{ .items = .{ .limit = 256 } }, .count, .{ .changed = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_reorder_list", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "ui_reorder_button", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .{ .one_of = directions } }, .{ .out = .auto } } },
    .{ .entry = "ui_progress", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_icon", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_image", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_icon_button", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_popup_open", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_popup_close", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_popup_begin", .when = frame, .opens = c.SCRIPT_SCOPE_POPUP, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .{ .one_of = namesOf("FOUNDRY_UI_POPUP_", &.{}, false) } }, .{ .out = .flag } } },
    .{ .entry = "ui_modal_begin", .when = frame, .opens = c.SCRIPT_SCOPE_POPUP, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_popup_end", .when = frame, .closes = c.SCRIPT_SCOPE_POPUP, .params = &.{} },
    .{ .entry = "ui_tooltip", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_focus_set", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_focus_get", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_animate", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .{ .one_of = namesOf("FOUNDRY_UI_EASE_", &.{}, false) } }, .{ .out = .auto } } },
    .{ .entry = "ui_begin_disabled", .when = frame, .opens = c.SCRIPT_SCOPE_DISABLED, .params = &.{} },
    .{ .entry = "ui_end_disabled", .when = frame, .closes = c.SCRIPT_SCOPE_DISABLED, .params = &.{} },
    .{ .entry = "ui_region_remaining", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "ui_style_get", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "ui_wants_keyboard", .when = frame, .params = &.{.{ .out = .flag }} },
    .{ .entry = "ui_wants_pointer", .when = frame, .params = &.{.{ .out = .flag }} },

    // Screens of a `foundry:ui_layout` (ADR-0096). A `nil` item is every item, or none.
    .{ .entry = "ui_screen_open", .when = frame, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "ui_screen_close", .when = frame, .ends = ending(c.FoundryUiScreen), .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_screen_begin", .when = frame, .notes = c.SCRIPT_NOTE_BEGUN, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_screen_text", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .rest }, .{ .in = .auto } } },
    .{ .entry = "ui_screen_value", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .rest }, .{ .in = .auto } } },
    .{ .entry = "ui_screen_checked", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .rest }, .{ .in = .flag } } },
    .{ .entry = "ui_screen_choice", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .rest }, .{ .items = .{ .limit = 256 } }, .count, .{ .in = .auto } } },
    .{ .entry = "ui_screen_field", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .rest }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_screen_visible", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .flag } } },
    .{ .entry = "ui_screen_enabled", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .flag } } },
    .{ .entry = "ui_screen_count", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_screen_focus", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_screen_run", .when = frame, .notes = c.SCRIPT_NOTE_RUN, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_screen_clicked", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .flag } } },
    .{ .entry = "ui_screen_changed", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "ui_screen_item", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "ui_screen_field_text", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .rest }, .{ .words = c.FOUNDRY_SCRIPT_MAX_STRING }, .capacity, .length } },
    .{ .entry = "ui_screen_report", .when = frame, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },

    // Words, in the player's language (ADR-0099), which no tick may read.
    .{ .entry = "string_format", .when = frame, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .args, .count, .{ .words = c.FOUNDRY_SCRIPT_MAX_STRING }, .capacity, .length } },
    .{ .entry = "locale_current", .when = frame, .params = &.{.{ .out = .auto }} },
    .{ .entry = "locale_next", .when = frame, .params = &.{ .{ .cursor = .languages }, .{ .out = .auto } } },
    .{ .entry = "locale_choose", .when = frame, .params = &.{ .self, .{ .in = .auto } } },

    // What is loaded, and what a save was written under.
    .{ .entry = "package_count", .when = any, .params = &.{.{ .out = .auto }} },
    .{ .entry = "package_next", .when = any, .params = &.{ .{ .cursor = .packages }, .{ .out = .auto } } },
    .{ .entry = "package_find", .when = any, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "package_id", .when = any, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "package_name", .when = any, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "package_version", .when = any, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "package_order", .when = any, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "save_package_report", .when = running, .params = &.{.{ .out = .auto }} },
    .{ .entry = "save_package_report_entry", .when = running, .params = &.{ .{ .in = .{ .one_of = package_lists } }, .{ .in = .auto }, .{ .out = .auto } } },

    // Input's writes, and the outputs (ADR-0105, ADR-0108). A binding is the player's own, and an output
    // one they chose, so a script that stops leaves both. A context and a rumble it puts back.
    .{ .entry = "input_context_set", .when = running, .notes = c.SCRIPT_NOTE_CONTEXT, .params = &.{ .self, .{ .in = .auto }, .{ .in = .flag } } },
    .{ .entry = "input_rumble", .when = running, .notes = c.SCRIPT_NOTE_RUMBLE, .params = &.{ .self, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "input_binding_set", .when = frame, .tells = 5, .params = &.{ .self, .{ .in = .auto }, .{ .items = .{ .limit = 8 } }, .count, .{ .out = .auto } } },
    .{ .entry = "input_binding_clear", .when = frame, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_output_count", .when = frame, .params = &.{ .self, .{ .out = .auto }, .{ .out = .rest } } },
    .{ .entry = "audio_output_name", .when = frame, .params = &.{ .self, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "audio_output_choose", .when = frame, .params = &.{ .self, .{ .in = .rest } } },

    // The network (`networking.md` §8), by a grant the host published. The ABI keeps no owner, so a
    // session is one of the script's own, and a peer is one of a session's.
    .{ .entry = "net_grant_next", .when = update, .params = &.{ .{ .cursor = .net_grants }, .{ .out = .auto } } },
    .{ .entry = "net_session_create", .when = update, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_session_close", .when = update, .mine = 1, .ends = ending(c.FoundryNetSession), .params = &.{.{ .in = .auto }} },
    .{ .entry = "net_session_info", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_channel_register", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "net_channel_next", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .cursor = .net_channels }, .{ .out = .auto } } },
    .{ .entry = "net_session_listen", .when = update, .mine = 1, .params = &.{.{ .in = .auto }} },
    .{ .entry = "net_session_connect", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_peer_next", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .cursor = .net_peers }, .{ .out = .auto } } },
    .{ .entry = "net_peer_info", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_peer_disconnect", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .{ .one_of = net_disconnects } } } },
    // One queue for the whole host: a script with no session has no event in it, and must not take one.
    .{ .entry = "net_event_next", .when = update, .holding = c.SCRIPT_MADE_NET_SESSION, .params = &.{.{ .out = .auto }} },
    .{ .entry = "net_stats", .when = update, .params = &.{.{ .out = .auto }} },
    .{ .entry = "net_baseline_send", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .payload = net_payload }, .count } },
    .{ .entry = "net_baseline_acknowledge", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "net_state_publish", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .payload = net_payload }, .count } },
    .{ .entry = "net_command_send", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .payload = net_payload }, .count, .{ .out = .auto } } },
    .{ .entry = "net_delivery_next", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_delivery_take", .when = update, .peer = 1, .params = &.{ .{ .in = .auto }, .{ .bytes = net_payload }, .capacity, .length, .{ .out = .auto } } },
    .{ .entry = "net_batch_admit", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_batch_command", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .out = .auto } } },
    .{ .entry = "net_batch_copy", .when = update, .mine = 1, .params = &.{ .{ .in = .auto }, .{ .in = .auto }, .{ .bytes = net_payload }, .capacity, .length } },

    // What a hold is for: the camera, the pointer and the look (ADR-0105).
    .{ .entry = "render3d_camera_get", .when = running, .params = &.{.{ .out = .auto }} },
    .{ .entry = "render3d_camera_set", .when = running, .params = &.{ .self, .{ .in = .auto } } },
    .{ .entry = "pointer_capture_set", .when = running, .params = &.{ .self, .{ .in = .flag } } },
    .{ .entry = "frame_environment_set", .when = running, .params = &.{ .self, .{ .in = .maybe } } },
    .{ .entry = "frame_tone_set", .when = running, .params = &.{ .self, .{ .in = .maybe } } },
    .{ .entry = "frame_exposure", .when = frame, .params = &.{.{ .out = .auto }} },

    // A panel, in the frame (ADR-0107). A widget is named by a string, or by its own text.
    .{ .entry = "ui_push_id", .when = frame, .opens = c.SCRIPT_SCOPE_ID, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_pop_id", .when = frame, .closes = c.SCRIPT_SCOPE_ID, .params = &.{} },
    .{ .entry = "ui_begin_panel", .when = frame, .opens = c.SCRIPT_SCOPE_PANEL, .params = &.{ .{ .in = .auto }, .{ .in = .auto } } },
    .{ .entry = "ui_end_panel", .when = frame, .closes = c.SCRIPT_SCOPE_PANEL, .params = &.{} },
    .{ .entry = "ui_label", .when = frame, .params = &.{.{ .in = .auto }} },
    .{ .entry = "ui_button", .when = frame, .params = &.{ .widget, .{ .in = .auto }, .{ .out = .flag } } },
};

/// What `foundry` gains in binding 3.
pub const table: []const c.ScriptCall = &struct {
    const built = build(&rows);
}.built;

// -- Every other entry --------------------------------------------------------------------------

pub const Withheld = struct { why: []const u8, entries: []const [:0]const u8 };

/// Reached by bindings 1 and 2, whose wrappers `binding.c` keeps.
pub const earlier = [_][:0]const u8{
    "log_write",               "id_from_string",         "id_to_string",             "content_generation",      "content_find",
    "content_next",            "content_next_of_schema", "record_id",                "record_name",             "record_schema",
    "record_package",          "record_field_count",     "record_field_index",       "record_field_name",       "record_field_type",
    "record_field_present",    "record_get_bool",        "record_get_i64",           "record_get_u64",          "record_get_f32",
    "record_get_string",       "record_get_id",          "record_nested",            "record_list_len",         "record_list_get_i64",
    "record_list_get_f32",     "record_list_get_string", "record_list_get_id",       "record_list_nested",      "world_find_component_type",
    "world_destroy_entity",    "world_contains",         "world_entity_count",       "world_next_entity",       "world_has_component",
    "world_spawn",             "world_read_component",   "world_component_get_bool", "world_component_get_i64", "world_component_get_u64",
    "world_component_get_f64", "world_component_get_id", "world_component_set_bool", "world_component_set_i64", "world_component_set_u64",
    "world_component_set_f64", "world_component_set_id",
};

/// Binding 3's own wrappers in `binding.c`: what one description cannot say.
pub const written = [_][:0]const u8{
    // The entity goes in the ledger that a save keeps.
    "world_create_entity",
};

/// A later entry does the same and more, and is the one Lua gets.
pub const superseded = [_][2][:0]const u8{
    .{ "render3d_instance_create", "render3d_instance_create_ex" },
    .{ "render3d_instance_set_material", "render3d_instance_set_material_ex" },
    .{ "render3d_light_create", "render3d_light_create_ex" },
    .{ "render3d_light_set", "render3d_light_set_ex" },
    .{ "physics3d_body_create", "physics3d_body_create_ex" },
    .{ "physics3d_body_get", "physics3d_body_get_ex" },
    .{ "physics3d_character_create", "physics3d_character_create_ex" },
    .{ "physics3d_character_move", "physics3d_character_move_ex" },
    .{ "physics3d_raycast", "physics3d_raycast_ex" },
    .{ "physics3d_shape_cast", "physics3d_shape_cast_ex" },
    .{ "audio_play", "audio_play_ex" },
};

/// Used by the manager or the bridge on a script's behalf. A job's three are under `jobs.c`, whose
/// functions have their names and give and take bytes.
pub const trusted = [_][:0]const u8{
    "result_name",                "script_source_copy",             "world_register_system",        "scope_begin",                 "scope_end",
    "job_start",                  "job_poll",                       "job_release",                  "frame_callback_register",     "frame_callback_unregister",
    "world_component_type_size",  "world_component_type_alignment", "world_component_type_savable", "world_component_type_schema", "world_component_type_field_offset",
    "world_component_converters", "schema_find",                    "schema_field_count",           "schema_field_name",           "schema_field_type",
    "id_copy_string",             "record_copy_string",
};

/// Not for scripts.
pub const withheld = [_]Withheld{
    .{ .why = "Authoring content is a tool's work, and a script is content.", .entries = &.{
        "author_workspace_next",       "author_workspace_info",    "author_workspace_revision",
        "author_workspace_limits",     "author_document_next",     "author_document_info",
        "author_document_create",      "author_document_refresh",  "author_document_discard",
        "author_document_copy_source", "author_schema_next",       "author_schema_find",
        "author_schema_node_info",     "author_schema_node_child", "author_schema_node_default",
        "author_record_next",          "author_dependency_next",   "author_dependency_record_next",
        "author_preview_record_next",  "author_node_info",         "author_node_child",
        "author_node_field",           "author_node_scalar",       "author_node_copy_text",
        "author_record_create",        "author_record_duplicate",  "author_record_override",
        "author_record_delete",        "author_value_set",         "author_value_unset",
        "author_list_insert",          "author_list_remove",       "author_list_move",
        "author_undo",                 "author_redo",              "author_save_document",
        "author_save_all",             "author_save_entry_next",   "author_validate",
        "author_diagnostic_next",      "author_build",             "author_build_info",
        "author_build_release",        "author_export_next",       "author_build_export",
        "author_preview_activate",     "author_preview_info",      "author_job_start",
        "author_job_poll",             "author_job_release",
    } },
    .{ .why = "Choosing which mods run is a mod manager's, by a grant of the host's.", .entries = &.{
        "mods_installed_next", "mods_pending_next",   "mods_requirement_next", "mods_conflict_next",
        "mods_provider_next",  "mods_profile_next",   "mods_profile_active",   "mods_set_enabled",
        "mods_move",           "mods_revert",         "mods_apply",            "mods_profile_create",
        "mods_profile_copy",   "mods_profile_rename", "mods_profile_delete",   "mods_profile_select",
    } },
    .{ .why = "Lists of what the engine registered, for inspectors.", .entries = &.{
        "schema_count",     "schema_next",  "schema_id",      "schema_version",            "asset_find",                "asset_next",
        "asset_content_id", "asset_schema", "asset_refcount", "world_component_type_next", "world_component_type_name", "world_component_type_count",
    } },
    .{ .why = "The host's own frame, which a consumer draws inside.", .entries = &.{
        "ui_begin",          "ui_end",                "ui_style_set", "render_add_view", "render_select_view",
        "render_camera_set", "audio_set_master_gain",
    } },
    .{ .why = "Raw memory. Record components and `state` stand in its place.", .entries = &.{
        "world_register_component", "world_register_saved_component", "world_component_bytes",
        "mod_storage_register",     "mod_storage_bytes",
    } },
    .{ .why = "A pushed style stays for every frame after, the game's own too, with nobody to pop it when a script stops.", .entries = &.{
        "ui_theme_resolve", "ui_theme_push", "ui_theme_pop",
    } },
    .{ .why = "Clocks. `step` and `frame` carry the time a script may know (I9).", .entries = &.{
        "frame_index", "frame_delta_ns", "elapsed_ns", "tick_delta_ns",
    } },
    .{ .why = "The engine's own log and memory, for its overlay.", .entries = &.{
        "log_next", "memory_counter_open", "memory_counter_set",
    } },
};

comptime {
    @setEvalBranchQuota(4_000_000);
    if (account(true)) |name| @compileError("FoundryApi_v10's '" ++ name ++ "' is not in calls.zig exactly once: bind it, or say why not");
}

/// The first entry that is listed twice, or not at all, or that the table does not have. Leaving
/// `earlier` out is how a test sees a gap.
pub fn account(comptime with_earlier: bool) ?[]const u8 {
    const fields = @typeInfo(Api).@"struct".fields;
    var seen: [fields.len]u8 = @splat(0);
    const lists = struct {
        fn mark(counts: []u8, name: []const u8) ?[]const u8 {
            if (!@hasField(Api, name)) return name;
            counts[@intFromEnum(@field(std.meta.FieldEnum(Api), name))] += 1;
            return null;
        }
    };
    for (rows) |row| if (lists.mark(&seen, row.entry)) |bad| return bad;
    for (written) |name| if (lists.mark(&seen, name)) |bad| return bad;
    if (with_earlier) for (earlier) |name| if (lists.mark(&seen, name)) |bad| return bad;
    for (superseded) |pair| {
        if (lists.mark(&seen, pair[0])) |bad| return bad;
        if (!@hasField(Api, pair[1])) return pair[1];
    }
    for (trusted) |name| if (lists.mark(&seen, name)) |bad| return bad;
    for (withheld) |group| for (group.entries) |name| if (lists.mark(&seen, name)) |bad| return bad;
    for (fields, seen) |field, count| {
        const wanted: u8 = if (EntryFn(field.name) == null) 0 else 1;
        if (count != wanted) return field.name;
    }
    return null;
}

// -- Checking a row against its entry -----------------------------------------------------------

/// The function type behind a table field, or null for `version` and `size`.
fn EntryFn(comptime entry: []const u8) ?type {
    const T = @FieldType(Api, entry);
    if (@typeInfo(T) != .optional) return null;
    return @typeInfo(@typeInfo(T).optional.child).pointer.child;
}

fn startsAny(name: []const u8, starts: []const []const u8) bool {
    for (starts) |start| if (std.mem.startsWith(u8, name, start)) return true;
    return false;
}

/// Why a row does not fit its entry, or null when it does.
pub fn misfit(comptime row: Row) ?[]const u8 {
    if (!@hasField(Api, row.entry)) return "the table has no such entry";
    const F = EntryFn(row.entry) orelse return "the entry is not a function";
    const params = @typeInfo(F).@"fn".params;
    if (@typeInfo(F).@"fn".return_type.? != c.FoundryResult) return "the entry does not return a FoundryResult";
    if (params.len != row.params.len) return "the entry takes another number of parameters";
    if (row.when == 0 or row.when & ~any != 0) return "the row does not say when it may be called";
    for (params, row.params, 0..) |param, said, i| {
        const P = param.type.?;
        const pointer: ?std.builtin.Type.Pointer = switch (@typeInfo(P)) {
            .pointer => |to| to,
            .optional => |o| if (@typeInfo(o.child) == .pointer) @typeInfo(o.child).pointer else null,
            else => null,
        };
        switch (said) {
            .self => if (P != c.FoundryMod) return "'self' is not a FoundryMod",
            .widget => {
                if (P != c.FoundryUiId) return "'widget' is not a FoundryUiId";
                if (i + 1 >= params.len or params[i + 1].type.? != c.FoundryStr) return "no text follows the widget it names";
            },
            .in => |rule| {
                if (P == c.FoundryMod) return "a FoundryMod never comes from Lua";
                if (pointer) |to| if (!to.is_const) return "an in value is a pointer the entry writes through";
                if (rule == .or_null and pointer == null) return "only a pointer may be null";
                if (unread(if (pointer) |to| to.child else P, rule, false)) |why| return why;
            },
            .out => |rule| {
                const to = pointer orelse return "an out value is not a pointer";
                if (to.is_const) return "an out value is a pointer the entry only reads";
                if (unread(to.child, rule, true)) |why| return why;
            },
            .changed => |rule| {
                const to = pointer orelse return "a changed value is not a pointer";
                if (to.is_const) return "a changed value is a pointer the entry only reads";
                if (@typeInfo(to.child) != .int and @typeInfo(to.child) != .float) return "a changed value is one number or flag";
                if (unread(to.child, rule, false)) |why| return why;
            },
            .words, .edited => |most| {
                if (most > c.FOUNDRY_SCRIPT_MAX_STRING) return "words are longer than a script's string may be";
                if (pointer == null or pointer.?.is_const or pointer.?.child != u8) return "words are not a buffer of bytes";
                if (i + 2 >= params.len or row.params[i + 1] != .capacity or row.params[i + 2] != .length) return "no capacity and length follow the words";
                if (params[i + 1].type.? != u64) return "a capacity of words is a u64";
            },
            .payload => |most| {
                if (most > c.FOUNDRY_SCRIPT_MAX_PAYLOAD) return "a payload is longer than the network carries";
                if (pointer == null or !pointer.?.is_const or pointer.?.child != anyopaque) return "a payload is not bytes the entry reads";
                if (i + 1 >= params.len or row.params[i + 1] != .count) return "no count follows the payload";
            },
            .bytes => |most| {
                if (most > c.FOUNDRY_SCRIPT_MAX_PAYLOAD) return "a payload is longer than the network carries";
                if (pointer == null or pointer.?.is_const or pointer.?.child != u8) return "a payload is not a buffer of bytes";
                if (i + 2 >= params.len or row.params[i + 1] != .capacity or row.params[i + 2] != .length) return "no capacity and length follow the payload";
                if (params[i + 1].type.? != u64) return "a capacity of bytes is a u64";
            },
            .length => if (pointer == null or pointer.?.is_const or pointer.?.child != u64) return "a length is a pointer to a u64",
            .args => {
                if (pointer == null or !pointer.?.is_const or pointer.?.child != c.FoundryStringArg) return "arguments are not FoundryStringArgs";
                if (i + 1 >= params.len or row.params[i + 1] != .count) return "no count follows the arguments";
            },
            .items => |of| {
                const to = pointer orelse return "items are not a pointer";
                if (!to.is_const) return "items are a pointer the entry writes through";
                if (unread(to.child, of.rule, false)) |why| return why;
                if (!followed(row.params[i + 1 ..], .items, .count)) return "no count follows the items";
            },
            .flat => {
                const to = pointer orelse return "numbers are not a pointer";
                if (!to.is_const) return "numbers are a pointer the entry writes through";
                if (to.child != anyopaque and numberOf(to.child) == null) return "that does not hold numbers alone";
                if (!followed(row.params[i + 1 ..], .flat, .count)) return "no count follows the numbers";
            },
            .list => |of| {
                const to = pointer orelse return "a list is not a pointer";
                if (to.is_const) return "a list is a pointer the entry only reads";
                if (unread(to.child, of.rule, true)) |why| return why;
                if (i + 1 >= params.len or row.params[i + 1] != .capacity) return "no capacity follows the list";
                if (!followed(row.params[i + 2 ..], .capacity, .found) and !followed(row.params[i + 2 ..], .capacity, .counted)) return "nothing says how many the list has";
            },
            .counted => |field| {
                const to = pointer orelse return "an out value is not a pointer";
                if (to.is_const) return "an out value is a pointer the entry only reads";
                if (@typeInfo(to.child) != .@"struct" or !@hasField(to.child, field) or @FieldType(to.child, field) != u32) return "what says how many the list has is not there";
                if (unread(to.child, .auto, true)) |why| return why;
            },
            .whether => if (pointer == null or pointer.?.is_const or pointer.?.child != u8 or i == 0 or row.params[i - 1] != .out) return "'whether' is a FoundryBool after an answer",
            .count, .capacity => if (P != u32 and P != u64) return "a count is an unsigned integer",
            .found => if (pointer == null or pointer.?.is_const or (pointer.?.child != u32 and pointer.?.child != u64)) return "a count found is a pointer to an unsigned integer",
            .cursor, .resumes, .begins => if (pointer == null or pointer.?.is_const or pointer.?.child != c.FoundryCursor) return "a cursor is a pointer to a FoundryCursor",
            .zero => {},
        }
    }
    return mismarked(row, params);
}

/// Whether `wanted` comes next, past any more of `skipped`.
fn followed(comptime rest: []const Param, comptime skipped: std.meta.Tag(Param), comptime wanted: std.meta.Tag(Param)) bool {
    for (rest) |param| {
        if (param == wanted) return true;
        if (param != skipped) return false;
    }
    return false;
}

/// Why a row's word on the ledgers cannot be right, or null. A script that stops leaves behind
/// whatever a row forgets to say here, so what can be seen from the names is.
fn mismarked(comptime row: Row, comptime params: []const std.builtin.Type.Fn.Param) ?[]const u8 {
    for ([_]?Mark{ row.takes, row.ends }) |given| if (given) |mark| {
        if (mark.param == 0 or mark.param > params.len or row.params[mark.param - 1] != .in) return "the ledger is told of a parameter Lua does not give";
        const P = params[mark.param - 1].type.?;
        if (handleOf(P)) |handle| if (handle.made != mark.kind) return "the ledger keeps that handle as another kind";
        if (mark.kind == 0) return "the ledger does not keep that";
    };
    if (row.takes != null and row.ends != null) return "a call both makes and ends";
    if (row.owned != 0 and (row.owned > params.len or params[row.owned - 1].type.? != c.FoundryEntity)) return "'owned' is not an entity";
    if (row.mine != 0 and (row.mine > params.len or (handleOf(params[row.mine - 1].type.?) orelse Handle{ .type = u8, .tag = 0, .what = "" }).made == 0)) return "the ledger does not keep 'mine'";
    for (params, row.params, 1..) |param, said, number| {
        if (said != .in) continue;
        if (param.type.? == c.FoundryNetSession and row.mine != number) return "the row does not say the session is the script's own";
        if (param.type.? == c.FoundryNetPeer and row.peer != number) return "the row does not say whose the peer is";
    }
    if (row.peer != 0 and (row.peer > params.len or params[row.peer - 1].type.? != c.FoundryNetPeer)) return "'peer' is not a network peer";
    if (row.tells != 0 and (row.tells > params.len or row.params[row.tells - 1] != .out)) return "'tells' is not an answer";
    if (row.notes != c.SCRIPT_NOTE_NONE and !std.mem.eql(u8, row.entry, switch (row.notes) {
        c.SCRIPT_NOTE_CONTEXT => "input_context_set",
        c.SCRIPT_NOTE_RUMBLE => "input_rumble",
        c.SCRIPT_NOTE_BEGUN => "ui_screen_begin",
        c.SCRIPT_NOTE_RUN => "ui_screen_run",
        else => "asset_acquire_poll",
    })) return "that note is another call's";
    if ((row.opens != 0) != startsAny(row.entry, &.{ "ui_begin_", "ui_push_", "ui_popup_begin", "ui_modal_begin" })) return "'opens' does not go with its name";
    if ((row.closes != 0) != startsAny(row.entry, &.{ "ui_end_", "ui_pop_", "ui_popup_end" })) return "'closes' does not go with its name";
    if (row.looks != 0 and (row.looks > params.len or params[row.looks - 1].type.? != u32)) return "'looks' is not a number of ticks";
    // A call that ends something names it last: `nav_crowd_remove` takes the crowd, and ends an agent.
    var last: ?Handle = null;
    for (params) |param| last = handleOf(param.type.?) orelse last;
    if (row.ends == null) if (last) |handle| {
        for ([_][]const u8{ "_destroy", "_close", "_release", "_remove" }) |tail| {
            if (handle.made != 0 and std.mem.endsWith(u8, row.entry, tail)) return "the row does not say what it ends";
        }
    };
    return null;
}

/// Why a value of this type cannot cross under this rule, or null when it can.
fn unread(comptime T: type, comptime rule: Rule, comptime out: bool) ?[]const u8 {
    if (rule == .or_null) {
        if (out or @typeInfo(T) != .@"struct") return "only a struct that is given may be left out";
        return unread(T, .auto, false);
    }
    if (rule == .maybe) {
        if (T == c.FoundryContentId or handleOf(T) != null or (eitherOf(T) != null and !out) or (initialOf(T) != null and !out)) return null;
        return "only a handle, an id, one of either or a struct with a beginning may be nil";
    }
    switch (@typeInfo(T)) {
        .int => |int| switch (rule) {
            .auto => if (int.bits == 8 or (int.bits == 32 and int.signedness == .signed))
                return "a bare u8 or i32 must be called a number, a flag or one of some names",
            .number, .one_of => {},
            .rest => if (T != u32) return "what stands for none is a u32",
            .none => if (int.signedness != .unsigned or !out) return "what stands for none is only answered",
            .by => return "only a field hangs on another",
            .flag => if (T != u8) return "a flag is a FoundryBool",
            .wide_flag => if (T != u32) return "a wide flag is a u32",
            .bits => if (int.signedness != .unsigned) return "bits are unsigned",
            .set => return "a set is an array of 64-bit words",
            .flat, .items => return "one number is not many",
            .result => if (T != c.FoundryResult or !out) return "that is not a FoundryResult",
            .maybe, .or_null => unreachable,
        },
        .float => if (rule != .auto) return "a float needs no rule",
        .@"struct" => |info| {
            if (rule != .auto) return "a struct needs no rule";
            if (T == c.FoundryStr or T == c.FoundryContentId or T == c.FoundrySchemaId) return null;
            if (T == c.FoundryMat4) return null;
            if (eitherOf(T) != null) return if (out) "one of either is only given" else null;
            if (T == c.FoundryUiId) return if (out) "a widget's name does not come back" else null;
            if (handleOf(T) != null) return null;
            if (T == c.FoundryMod or T == c.FoundryCursor) return "that handle needs a row kind of its own";
            if (info.fields.len == 1 and std.mem.eql(u8, info.fields[0].name, "bits")) return "calls.zig does not name that handle";
            for (info.fields, 0..) |field, i| {
                if (isHidden(T, field.name, i)) continue;
                const said = fieldRule(T, field.name);
                if (said.rule == .flat or said.rule == .items) {
                    const to = if (@typeInfo(field.type) == .pointer) @typeInfo(field.type).pointer else return "many values are behind a pointer";
                    // The translated header has no `const` on a pointer to a constant array.
                    if (!to.is_const and @typeInfo(to.child) != .array) return "many values are behind a pointer the entry writes through";
                    const count = if (said.rule == .flat) said.rule.flat else said.rule.items.count;
                    if (@FieldType(T, count) != u32 and @FieldType(T, count) != u64) return "a count is an unsigned integer";
                    if (said.rule == .flat) {
                        if (numberOf(to.child) == null) return T_name(T) ++ "." ++ field.name ++ ": that does not hold numbers alone";
                    } else if (unread(to.child, .auto, false)) |why| return T_name(T) ++ "." ++ field.name ++ ": " ++ why;
                    continue;
                }
                if (said.rule == .by) {
                    if (!out) return "a field that hangs on another is only answered";
                    if (!@hasField(T, said.rule.by.field) or @typeInfo(@FieldType(T, said.rule.by.field)) != .int) return "what a field hangs on is not a number beside it";
                    for (said.rule.by.cases) |case| if (unread(field.type, case.rule, true)) |why| return T_name(T) ++ "." ++ field.name ++ ": " ++ why;
                    continue;
                }
                const array: ?std.builtin.Type.Array = if (@typeInfo(field.type) == .array) @typeInfo(field.type).array else null;
                if (said.rule == .set) {
                    if (!out) return "a set is only read";
                    if (array == null or array.?.child != u64) return "a set is an array of 64-bit words";
                    continue;
                }
                if (said.keys) |names| if (array == null or names.count != array.?.len) return "an array has another length than the names that index it";
                if (unread(if (array) |a| a.child else field.type, said.rule, out)) |why| return T_name(T) ++ "." ++ field.name ++ ": " ++ why;
            }
        },
        else => return "a value of this type needs a row kind of its own",
    }
    return null;
}

fn T_name(comptime T: type) [:0]const u8 {
    const full = @typeName(T);
    const at = std.mem.lastIndexOfScalar(u8, full, '.') orelse return full;
    return full[at + 1 .. :0];
}

fn handleOf(comptime T: type) ?Handle {
    for (handles) |handle| if (handle.type == T) return handle;
    return null;
}

fn eitherOf(comptime T: type) ?Either {
    for (eithers) |either| if (either.type == T) return either;
    return null;
}

pub fn initialOf(comptime T: type) ?*const anyopaque {
    for (initials) |initial| if (initial.type == T) return initial.value;
    return null;
}

/// The number a type is made of and nothing else, or null: `f32`, `[4]f32` and `FoundryVec3` all of
/// `f32`.
fn numberOf(comptime T: type) ?type {
    switch (@typeInfo(T)) {
        .int, .float => return if (@sizeOf(T) == 1 or @sizeOf(T) == 4) T else null,
        .array => |array| return numberOf(array.child),
        .@"struct" => |info| {
            for (info.fields) |field| if (field.type != info.fields[0].type) return null;
            return numberOf(info.fields[0].type);
        },
        else => return null,
    }
}

/// `size` in front, padding, and the count of what a pointer beside it points at: filled in here,
/// and never seen in Lua.
fn isHidden(comptime T: type, comptime name: []const u8, comptime index: usize) bool {
    for (field_rules) |said| {
        if (said.type != T) continue;
        const count = switch (said.rule) {
            .flat => |count| count,
            .items => |of| of.count,
            else => continue,
        };
        if (std.mem.eql(u8, count, name)) return true;
    }
    // A count of what is reserved, and not room for later.
    if (T == c.FoundryNetStats and std.mem.eql(u8, name, "reserved_events")) return false;
    return (index == 0 and std.mem.eql(u8, name, "size")) or std.mem.startsWith(u8, name, "reserved") or std.mem.startsWith(u8, name, "_padding");
}

fn fieldRule(comptime T: type, comptime name: []const u8) FieldRule {
    for (field_rules) |said| if (said.type == T and std.mem.eql(u8, said.field, name)) return said;
    return .{ .type = T, .field = name };
}

comptime {
    // A rule for a field that is not there would be a rule for nothing.
    for (field_rules) |said| if (!@hasField(said.type, said.field))
        @compileError(T_name(said.type) ++ " has no field '" ++ said.field ++ "'");
}

// -- Building what the bridge reads -------------------------------------------------------------

pub fn build(comptime from: []const Row) [from.len]c.ScriptCall {
    @setEvalBranchQuota(2_000_000);
    var built: [from.len]c.ScriptCall = undefined;
    for (from, &built) |row, *call| {
        if (misfit(row)) |why| @compileError("calls.zig: '" ++ row.entry ++ "': " ++ why);
        const Params = Layout(row);
        call.* = .{
            .name = c.FOUNDRY_SCRIPT_NAME_PREFIX ++ row.entry,
            .when = row.when,
            .param_count = row.params.len,
            .params = &Params.params,
            .takes = if (row.takes) |mark| mark.param else 0,
            .ends = if (row.ends) |mark| mark.param else 0,
            .marks = if (row.takes) |mark| mark.kind else if (row.ends) |mark| mark.kind else 0,
            .owned = row.owned,
            .mine = row.mine,
            .peer = row.peer,
            .holding = row.holding,
            .looks = row.looks,
            .tells = row.tells,
            .notes = row.notes,
            .opens = row.opens,
            .closes = row.closes,
            .spawns = @intFromBool(row.spawns),
            .thunk = &Params.thunk,
        };
    }
    return built;
}

/// Where each parameter lies in the call's storage, and the thunk that reads them from there.
fn Layout(comptime row: Row) type {
    const F = EntryFn(row.entry).?;
    const Args = std.meta.ArgsTuple(F);
    return struct {
        const params = blk: {
            @setEvalBranchQuota(100_000);
            var out: [row.params.len]c.ScriptParam = undefined;
            var end: usize = 0;
            for (@typeInfo(F).@"fn".params, row.params, &out) |param, said, *slot| {
                const Value = Held(param.type.?, said);
                const offset = std.mem.alignForward(usize, end, @alignOf(Value));
                end = offset + @sizeOf(Value);
                const nullable = said == .in and said.in == .or_null;
                if (nullable) end += 1;
                slot.* = .{
                    .role = switch (said) {
                        .self => c.SCRIPT_ROLE_SELF,
                        .in => c.SCRIPT_ROLE_IN,
                        .out => c.SCRIPT_ROLE_OUT,
                        .changed => c.SCRIPT_ROLE_CHANGED,
                        .words => c.SCRIPT_ROLE_WORDS,
                        .edited => c.SCRIPT_ROLE_EDITED,
                        .payload => c.SCRIPT_ROLE_PAYLOAD,
                        .bytes => c.SCRIPT_ROLE_BYTES,
                        .length => c.SCRIPT_ROLE_LENGTH,
                        .args => c.SCRIPT_ROLE_ARGS,
                        .widget => c.SCRIPT_ROLE_WIDGET,
                        .items => c.SCRIPT_ROLE_ITEMS,
                        .flat => c.SCRIPT_ROLE_FLAT,
                        .count => c.SCRIPT_ROLE_COUNT,
                        .list => c.SCRIPT_ROLE_LIST,
                        .capacity => c.SCRIPT_ROLE_CAPACITY,
                        .found => c.SCRIPT_ROLE_FOUND,
                        .counted => c.SCRIPT_ROLE_OUT,
                        .whether => c.SCRIPT_ROLE_WHETHER,
                        .cursor, .resumes, .begins => c.SCRIPT_ROLE_CURSOR,
                        .zero => c.SCRIPT_ROLE_ZERO,
                    },
                    .type = switch (said) {
                        .self, .zero, .cursor, .resumes, .begins, .words, .edited, .payload, .bytes, .args => std.mem.zeroes(c.ScriptType),
                        .in, .out, .changed => |rule| typeOf(Value, rule),
                        .widget, .count, .capacity, .found, .counted, .length => typeOf(Value, .auto),
                        .whether => typeOf(Value, .flag),
                        .items, .list => |of| typeOf(@typeInfo(Value).pointer.child, of.rule),
                        .flat => typeOf(numberOf(Pointed(Value)).?, .number),
                    },
                    .offset = offset,
                    .limit = switch (said) {
                        .items, .list => |of| of.limit,
                        .words, .edited, .payload, .bytes => |most| most,
                        .args => 16,
                        .resumes => 1,
                        .begins => 2,
                        else => 0,
                    },
                    .stride = switch (said) {
                        .items, .list, .flat => @sizeOf(Pointed(Value)),
                        else => 0,
                    },
                    .counted = switch (said) {
                        .counted => |field| @offsetOf(Value, field) + 1,
                        else => 0,
                    },
                    .present = if (nullable) end else 0,
                    .walk = switch (said) {
                        .cursor, .resumes, .begins => |walk| @intFromEnum(walk),
                        else => 0,
                    },
                };
                if (row.borrows and (said == .out or said == .list)) slot.type.made = 0;
            }
            if (end > c.FOUNDRY_SCRIPT_CALL_STORAGE) @compileError("calls.zig: '" ++ row.entry ++ "' needs more storage than a call has");
            break :blk out;
        };

        fn thunk(api: [*c]const Api, storage: [*c]u8) callconv(.c) c.FoundryResult {
            const entry = @field(api.*, row.entry) orelse return c.FOUNDRY_ERR_UNAVAILABLE;
            var args: Args = undefined;
            inline for (@typeInfo(F).@"fn".params, params, row.params, 0..) |param, slot, said, i| {
                const at: *Held(param.type.?, said) = @ptrCast(@alignCast(storage + slot.offset));
                args[i] = switch (said) {
                    .zero, .items, .flat, .list, .words, .edited, .payload, .bytes, .args => at.*,
                    else => if (@typeInfo(param.type.?) == .pointer) blk: {
                        if (slot.present != 0 and storage[slot.present - 1] == 0) break :blk null;
                        break :blk at;
                    } else at.*,
                };
            }
            return @call(.auto, entry, args);
        }
    };
}

/// What storage holds for a parameter: the value, or what a pointer points at. An array lies apart,
/// and its address is held.
fn Held(comptime P: type, comptime said: Param) type {
    switch (said) {
        .items, .flat, .list, .zero, .words, .edited, .payload, .bytes, .args => return P,
        else => {},
    }
    return if (@typeInfo(P) == .pointer) @typeInfo(P).pointer.child else P;
}

/// What an array holds. `void` is bytes.
fn Pointed(comptime P: type) type {
    const T = switch (@typeInfo(P)) {
        .optional => |o| @typeInfo(o.child).pointer.child,
        else => @typeInfo(P).pointer.child,
    };
    return if (T == anyopaque) u8 else T;
}

fn typeOf(comptime T: type, comptime rule: Rule) c.ScriptType {
    var out = std.mem.zeroes(c.ScriptType);
    out.width = @sizeOf(T);
    out.maybe = @intFromBool(rule == .maybe or rule == .or_null or rule == .rest);
    out.rest = @intFromBool(rule == .rest or rule == .none);
    out.none = switch (rule) {
        .rest => std.math.maxInt(u32),
        .none => |value| value,
        else => 0,
    };
    switch (@typeInfo(T)) {
        .int => |int| {
            out.is_signed = @intFromBool(int.signedness == .signed);
            switch (rule) {
                .auto, .number, .rest, .none => {
                    out.kind = c.SCRIPT_KIND_INTEGER;
                    out.what = "an integer";
                },
                .flag, .wide_flag => {
                    out.kind = c.SCRIPT_KIND_FLAG;
                    out.what = "a boolean";
                },
                .one_of => |names| {
                    out.kind = c.SCRIPT_KIND_NAME;
                    out.what = "a name";
                    out.names = names;
                },
                .bits => |names| {
                    out.kind = c.SCRIPT_KIND_NAME_BITS;
                    out.what = "a table of names, each true";
                    out.names = names;
                },
                .result => out.kind = c.SCRIPT_KIND_RESULT,
                .set, .maybe, .or_null, .flat, .items, .by => unreachable,
            }
        },
        .float => {
            out.kind = c.SCRIPT_KIND_FLOAT;
            out.what = "a number";
        },
        .@"struct" => if (T == c.FoundryStr) {
            out.kind = c.SCRIPT_KIND_TEXT;
            out.what = "a string";
        } else if (T == c.FoundryContentId) {
            out.kind = c.SCRIPT_KIND_ID;
            out.what = "a content id";
        } else if (T == c.FoundrySchemaId) {
            out.kind = c.SCRIPT_KIND_SCHEMA;
            out.what = "a schema id";
        } else if (T == c.FoundryUiId) {
            out.kind = c.SCRIPT_KIND_WIDGET;
            out.what = "a string";
        } else if (handleOf(T)) |handle| {
            out.kind = c.SCRIPT_KIND_HANDLE;
            out.tag = handle.tag;
            out.scoped = @intFromBool(handle.scoped);
            out.made = handle.made;
            out.fleeting = @intFromBool(handle.fleeting);
            out.what = handle.what;
        } else if (T == c.FoundryMat4) {
            out.kind = c.SCRIPT_KIND_MATRIX;
            out.what = "sixteen numbers, or a table with translation, rotation and scale";
            out.fields = structOf(c.FoundryTransform);
        } else {
            out.kind = c.SCRIPT_KIND_STRUCT;
            out.what = if (eitherOf(T)) |either| either.what else "a table";
            out.fields = structOf(T);
        },
        else => unreachable,
    }
    return out;
}

fn structOf(comptime T: type) *const c.ScriptStruct {
    return &struct {
        const all = @typeInfo(T).@"struct".fields;
        const shown = blk: {
            @setEvalBranchQuota(100_000);
            var count = 0;
            for (all, 0..) |field, i| count += @intFromBool(!isHidden(T, field.name, i));
            break :blk count;
        };
        const list = blk: {
            @setEvalBranchQuota(100_000);
            var out: [shown]c.ScriptField = undefined;
            var at = 0;
            for (all, 0..) |field, i| {
                if (isHidden(T, field.name, i)) continue;
                const said = fieldRule(T, field.name);
                var described = std.mem.zeroes(c.ScriptField);
                described.name = field.name;
                described.offset = @offsetOf(T, field.name);
                if (said.rule == .set) {
                    described.type.kind = c.SCRIPT_KIND_NAME_SET;
                    described.type.width = @sizeOf(field.type);
                    described.type.names = said.rule.set;
                } else if (said.rule == .flat or said.rule == .items) {
                    const Of = Pointed(field.type);
                    const count = if (said.rule == .flat) said.rule.flat else said.rule.items.count;
                    const one = typeOf(if (said.rule == .flat) numberOf(Of).? else Of, if (said.rule == .flat) .number else .auto);
                    described.type.kind = if (said.rule == .flat) c.SCRIPT_KIND_FLAT else c.SCRIPT_KIND_ITEMS;
                    described.type.of = &one;
                    described.type.stride = @sizeOf(Of);
                    described.type.limit = if (said.rule == .items) said.rule.items.limit else 0;
                    described.count_offset = @offsetOf(T, count);
                    described.count_name = count.ptr;
                    described.count_width = @sizeOf(@FieldType(T, count));
                } else if (said.rule == .by) {
                    const by = said.rule.by;
                    var each: [by.cases.len]c.ScriptCase = undefined;
                    for (by.cases, &each) |case, *slot| slot.* = .{ .value = case.value, .type = typeOf(field.type, case.rule) };
                    const kept = each;
                    described.cases = &kept;
                    described.case_count = kept.len;
                    described.by_offset = @offsetOf(T, by.field);
                    described.by_width = @sizeOf(@FieldType(T, by.field));
                } else if (@typeInfo(field.type) == .array) {
                    const array = @typeInfo(field.type).array;
                    described.count = array.len;
                    described.stride = @sizeOf(array.child);
                    described.type = typeOf(array.child, said.rule);
                    described.keys = said.keys orelse null;
                } else described.type = typeOf(field.type, said.rule);
                out[at] = described;
                at += 1;
            }
            break :blk out;
        };
        const value: c.ScriptStruct = .{
            .name = T_name(T),
            .size = @sizeOf(T),
            .sized = @intFromBool(std.mem.eql(u8, all[0].name, "size")),
            .either = @intFromBool(eitherOf(T) != null),
            .initial = initialOf(T),
            .field_count = shown,
            .fields = &list,
        };
    }.value;
}

/// Names the header gives only in words, for 0, 1 and on.
pub fn literal(comptime given: []const [:0]const u8) *const c.ScriptNames {
    return &struct {
        const items = blk: {
            var out: [given.len]c.ScriptName = undefined;
            for (given, &out, 0..) |text, *item, number| item.* = .{ .text = text.ptr, .value = number };
            break :blk out;
        };
        const value: c.ScriptNames = .{ .items = &items, .count = items.len };
    }.value;
}

/// These of the header's names, where nothing in how they begin tells them from others.
pub fn constants(comptime prefix: []const u8, comptime given: []const []const u8) *const c.ScriptNames {
    return &struct {
        const items = blk: {
            var out: [given.len]c.ScriptName = undefined;
            for (given, &out) |name, *item| {
                var lower: [name.len:0]u8 = undefined;
                for (name, 0..) |byte, i| lower[i] = std.ascii.toLower(byte);
                const text = lower;
                item.* = .{ .text = &text, .value = @field(c, prefix ++ name) };
            }
            break :blk out;
        };
        const value: c.ScriptNames = .{ .items = &items, .count = items.len };
    }.value;
}

/// The header's names that begin with `prefix`, in lower case without it, with their values. With
/// `masks` each value is one bit, and what is kept is which.
pub fn namesOf(comptime prefix: []const u8, comptime except: []const []const u8, comptime masks: bool) *const c.ScriptNames {
    return &struct {
        const items = blk: {
            @setEvalBranchQuota(4_000_000);
            const decls = @typeInfo(c).@"struct".decls;
            var out: [decls.len]c.ScriptName = undefined;
            var count = 0;
            next: for (decls) |decl| {
                if (!std.mem.startsWith(u8, decl.name, prefix)) continue;
                for (except) |other| if (std.mem.startsWith(u8, decl.name, other)) continue :next;
                var lower: [decl.name.len - prefix.len:0]u8 = undefined;
                for (decl.name[prefix.len..], 0..) |byte, i| lower[i] = std.ascii.toLower(byte);
                const text = lower;
                const number: u64 = @field(c, decl.name);
                out[count] = .{ .text = &text, .value = if (masks) @ctz(number) else number };
                count += 1;
            }
            if (count == 0) @compileError("foundry.h names nothing " ++ prefix ++ "*");
            const kept = out[0..count].*;
            break :blk kept;
        };
        const value: c.ScriptNames = .{ .items = &items, .count = items.len };
    }.value;
}
