//! What the host hands `abi`, and the one place a table's functions find it.
//!
//! **The host supplies the subsystems** (ADR-0026). `abi` creates no engine, no world, no
//! renderer, no mixer and no collision world — a game hands it the ones it has, and a
//! capability whose subsystem is absent answers `unavailable` rather than being a null
//! function pointer. That is not a convenience: `app` owns none of them either, which is the
//! whole reason this module is a peer of `debug` rather than a layer over `app`.
//!
//! **Generic over the engine's type, for the reason `EngineOf` is generic over its ports.**
//! `app.Engine` is `EngineOf(platform.Platform, rhi.Device)`, and a `Host` that named it
//! would drag a window and a device into every test of a call that reads a record. A test
//! binds a fake engine instead, and `abi`'s unit tests run with no window, no device and no
//! frame — the same argument the null RHI backend makes one layer down.
//!
//! **The binding is ambient, because the table has no context parameter.** `FoundryApi_v1`'s
//! functions take handles and values and nothing else (`public-abi.md` §4), so there is one
//! host per process and these functions find it here. That is the same shape `app.log_sink`
//! already has and for the same reason: `std.log` reaches it from code with no pointer to
//! ask. §18's fourth open question — a table per mod, so that policy could differ per
//! consumer — was answered by ADR-0105: one table, and a policy the host keeps per mod
//! (`policy.zig`), read here by who is calling.
//!
//! Design: `docs/design/public-abi.md` §4, §9 and §13.

const std = @import("std");
const app = @import("app");
const asset = @import("asset");
const author = @import("author");
const core = @import("core");
const data = @import("data");
const scene = @import("scene");
const render2d = @import("render2d");
const ui = @import("ui");
const audio = @import("audio");
const net = @import("net");
const physics2d = @import("physics2d");
const physics3d = @import("physics3d");
const platform = @import("platform");
const input = @import("input");
const mod = @import("mod");
const render3d = @import("render3d");
const public3d = @import("public3d_types.zig");

const author_types = @import("author_types.zig");
const policy_mod = @import("policy.zig");
const work_mod = @import("work.zig");
const nav_mod = @import("navigation.zig");
const animation_mod = @import("animation.zig");
const frame_mod = @import("frame.zig");
const look_mod = @import("look.zig");
const words_mod = @import("words.zig");
const controls_mod = @import("controls.zig");
const body_calls = @import("calls_bodies.zig");
const frame_types = @import("frame_types.zig");
const render_calls = @import("calls_render.zig");
const types = @import("types.zig");
const ui_types = @import("ui_types.zig");
const save_types = @import("save_types.zig");

const Allocator = std.mem.Allocator;
const log = core.log.scoped(.abi);

/// A key label's capacity and a source name's, as `platform` and `input` bound them: what a v8
/// call copies into the host before lending it.
pub const input_label_capacity = platform.key.label_capacity;
pub const input_source_capacity = input.source.max_name;

/// The most counters one host will open for mods, and the longest name one may carry.
///
/// Fixed rather than allocated, and that is the decision. A counter is registered with the
/// engine **by pointer** and its name is borrowed by the report that prints it, so both have
/// to outlive every frame that reads them; storing them inline in the host makes that true
/// by construction instead of by an allocator nobody would think to check. The cost is a
/// bound, and a bound that is hit is a refusal with a name (`limit`) rather than a surprise.
pub const max_counters: u32 = 16;
pub const max_counter_name: u32 = 48;

/// Callback records are host-owned because `scene` borrows its callback context for the
/// lifetime of the world. The bounds are intentionally below the world's limits: this is
/// metadata only for types and systems a native mod registered through this ABI.
pub const max_component_callbacks: u32 = 64;
/// Native converters across every saved component type and storage record (`saves.md` §10).
/// Registered at startup and never released, as component types are.
pub const max_converters: u32 = 64;
pub const max_system_callbacks: u32 = 64;
pub const max_queries: u32 = 64;
/// M7 leaves native libraries mapped for the life of the process. This is therefore the
/// process-lifetime limit on identities the native loader may issue.
pub const max_mods: u32 = 64;

/// How many nested blocks a mod may have open views on at once.
///
/// A `FoundryRecord` for a top-level record is the store's own handle and needs no storage.
/// A **nested** block has no identity of its own — that is what nested means — and its view
/// is three slices into a package's bytes, which does not fit in sixty-four bits. So the
/// boundary keeps a ring of them and hands out generational handles into it.
///
/// The consequence is a rule worth stating plainly: **a nested view stays valid until this
/// many more are opened**, and one that has been recycled answers `invalid_handle` rather
/// than reading whatever now occupies the slot. That is I1's promise applied to a view rather
/// than an object, and sixty-four is far more than reading one record needs.
pub const max_nested_views: u32 = 64;

/// How deeply a mod may nest profiler spans before the boundary stops counting.
///
/// `core.profile` already survives an unbalanced span — it closes what is open at the frame
/// boundary — so this is not what protects the recorder. It is what lets `scope_end` refuse
/// to close a span the *engine or the game* opened, which the recorder cannot tell apart.
pub const max_scope_depth: u32 = 32;
pub const max_render_textures = render_calls.max_render_textures;
pub const max_ui_themes: u32 = 16;
pub const max_ui_theme_depth: u32 = 8;

/// The rings behind v4's authoring handles.
///
/// A workspace handle is `author.Service`'s own, because the service owns workspaces. The
/// other four name things the service has no handle for — one document of one workspace,
/// one node of one record's value tree, one node of one schema declaration, one build of
/// one workspace — so this boundary issues them, and issues them out of fixed rings for the
/// reason `max_nested_views` is a ring: a client holding one across a mutation must get
/// `invalid_handle` rather than whatever now occupies the slot (I1).
///
/// **A document and a build outlive edits; a node does not.** A document index never moves
/// while its workspace is open, so its handle is good for that workspace's life. A node is
/// a position in a parse that the next accepted command replaces, and `editor.md` §5 says
/// plainly that every old node goes stale even when its bytes did not move — so every node
/// and schema-node handle carries the service generation, and any mutation invalidates the
/// lot of them.
pub const max_author_nodes: u32 = 256;
pub const max_author_schema_nodes: u32 = 128;
pub const max_author_builds: u32 = 16;

/// How many background jobs this boundary can name at once (v7). A workspace runs one at a
/// time, and a service holds at most four workspaces.
pub const max_author_jobs: u32 = 4;

/// How deep a node path this boundary carries. Above `data.Limits`' shipped nesting depth
/// for a *record* in practice and far above what a form displays; a path deeper than this
/// is refused rather than truncated.
pub const max_author_path: u32 = 12;

/// How many records may be open for reading at once.
///
/// Reading a node's name or its text hands back a borrow, and a borrow needs something to
/// borrow from: a parse for a draft, an exact-value snapshot for a dependency or the loaded
/// preview. Those are held here, and the rule that follows is the one nested views already
/// have — **a borrow stays valid until this many more records have been read**, and until
/// the next mutation.
pub const max_author_readers: u32 = 4;

/// Scratch for one formatted number or boolean, valid until the next scalar read. A
/// client that wants to keep the text copies it, or asks for it with a buffer of its own.
pub const max_author_text: usize = 64;

/// How a document handle packs its workspace slot beside the document's own index. Twelve
/// bits of slot and twenty of index, which is a thousand times `editor.md` §4's source
/// limit and leaves no arithmetic to get wrong.
pub const author_document_shift: u5 = 20;
pub const author_document_mask: u32 = (1 << author_document_shift) - 1;

/// Set on a selector to say it names a list position rather than a field.
///
/// A schema has at most `max_fields_per_schema` fields and a list at most
/// `max_list_elements`, both far below this bit, so one `u32` carries the whole selector
/// and a path is a small fixed array instead of an allocation.
pub const item_selector: u32 = 0x8000_0000;

/// The host's explicit authority for the v3 calls that write profiles. Its presence grants
/// writes; the callback persists the selected profile key in the application's settings
/// after `ModSet.apply` has written that profile. Consent is intentionally not represented.
pub const ModsWriteGrant = struct {
    ctx: ?*anyopaque = null,
    save_active_profile: *const fn (ctx: ?*anyopaque, key: u32) bool,
};

/// A `Host` bound to a particular engine type.
pub fn HostOf(comptime E: type) type {
    return HostWithMixer(E, audio.Mixer);
}

/// The same host with an explicitly selected mixer, for a stepped null-device test.
/// This changes no C type or table shape; backends remain an implementation detail.
pub fn HostWithMixer(comptime E: type, comptime M: type) type {
    return struct {
        const Self = @This();

        /// The engine: the frame, the profiler, the memory report, the content store, the
        /// schema registry and the asset registry. Optional like everything else, because a
        /// tool that only wants to read a package is a legitimate host.
        engine: ?*E = null,

        /// The exact built-in source loader registered by the application. The v2 source
        /// call needs its identity as well as the engine's registry: a matching schema is
        /// not proof that an opaque payload was created by this loader instance.
        script_source_loader: ?*asset.ScriptSourceLoader = null,

        /// The world's ownership stays with the game. Its presence turns on the `scene`
        /// group; its absence is an `unavailable` answer, never a missing table entry.
        world: ?*scene.World = null,

        renderer: ?*render2d.Renderer = null,
        /// Lent subsystems; v6 retains no device and owns no simulation.
        render3d_content: ?*render3d.Content = null,
        render3d_instances: ?*render3d.Instances = null,
        render3d_camera: ?public3d.Camera3D = null,
        /// Where mods' particle emitters run: a set the host steps on its tick, prepares and draws.
        render3d_particles: ?*render3d.Particles = null,
        collision3d: ?*physics3d.World = null,
        collision3d_allocator: ?Allocator = null,
        bodies3d: [256]OwnedBody3D = @splat(.{}),
        characters3d: [16]OwnedCharacter3D = @splat(.{}),
        /// Applied by the host at its next renderer begin, not to already recorded draws.
        camera: ?*render2d.Camera2D = null,
        render_textures: [max_render_textures]render_calls.RenderTextureSlot = @splat(.{}),
        render_texture_next: u32 = 0,
        ui_context: ?*ui.Context = null,
        /// The host refreshes this snapshot before each ABI UI frame. Its text is borrowed
        /// until ui_end, just as it is when a game calls Context.begin directly.
        ui_input: ?ui.Input = null,
        ui_state: ui_types.State = .{},
        /// The single application-owned model behind the v3 mod-management calls. Reads
        /// require only this pointer; every mutation also requires `mods_write`. A host
        /// that changes the set itself, outside the table, calls `changedMods` afterwards.
        mod_set: ?*app.ModSet = null,
        mods_write: ?ModsWriteGrant = null,
        /// Moved by every successful change, and carried in every mod-management cursor.
        mods_generation: u32 = 1,

        /// The one application-owned authoring service behind the v4 calls (ADR-0042).
        /// Absent is the ordinary case: a game that ships does not author content, and
        /// every authoring entry point answers `unavailable` without it.
        author_service: ?*author.Service = null,
        author_nodes: [max_author_nodes]AuthorNode = @splat(.{}),
        author_node_next: u32 = 0,
        author_schema_nodes: [max_author_schema_nodes]AuthorSchemaNode = @splat(.{}),
        author_schema_node_next: u32 = 0,
        author_builds: [max_author_builds]AuthorBuild = @splat(.{}),
        author_build_next: u32 = 0,
        author_jobs: [max_author_jobs]AuthorJob = @splat(.{}),
        author_job_next: u32 = 0,
        author_readers: [max_author_readers]AuthorReader = @splat(.{}),
        author_reader_next: u32 = 0,
        author_text: [max_author_text]u8 = @splat(0),

        /// The one application-owned network service behind the v5 calls
        /// (`networking.md` §8). Absent, every networking call answers `unavailable`.
        /// The host keeps pumping it; the table never does.
        net_service: ?*net.Service = null,
        /// The grants the table may use: the rights a consumer has. A grant the service
        /// holds and this list omits is `refused`, as is every handle into its sessions,
        /// and its events stay queued for the host.
        net_grants: []const core.ContentId = &.{},

        /// Content-derived themes are owned here so their public handles stay stable. They
        /// are all released together when the content generation changes.
        ui_themes: [max_ui_themes]ThemeSlot = @splat(.{}),
        ui_theme_next: u32 = 0,
        ui_theme_content_generation: ?u64 = null,
        ui_theme_stack: [max_ui_theme_depth]types.Theme = @splat(.none),
        ui_theme_depth: u32 = 0,
        ui_theme_base_style: ?ui.Style = null,
        ui_theme_base_skin: ?ui.Skin = null,
        ui_frame_theme: types.Theme = .none,
        ui_completed_theme: types.Theme = .none,
        /// The string generation the themes' fallback fonts are for.
        ui_theme_strings: u64 = 0,
        /// The fonts mods draw text in, and the layouts they run (`public-api-v10.md` §10).
        fonts: words_mod.Fonts = .{},
        screens: words_mod.Screens = .{},
        /// The contexts, rumble and audio output mods changed, to put back (`public-api-v10.md` §11).
        controls: controls_mod.Controls = .{},
        /// The engine's input, as the v8 calls publish it (`input.md` §10, ADR-0090): the frame
        /// and tick views, the map and the enabled contexts, borrowed. Absent, every input call
        /// answers `unavailable`. `Engine.inputSources` fills one; the host keeps it where this
        /// can point at it.
        input: ?*const app.InputSources = null,
        /// The label and the source name a call last answered, borrowed by the mod until the
        /// next call of the same kind.
        input_label: [input_label_capacity]u8 = @splat(0),
        input_source_text: [input_source_capacity]u8 = @splat(0),
        /// Each package's own storage, behind `mod_storage_register` and `mod_storage_bytes`
        /// (`saves.md` §7, §10). Absent, both answer `unavailable`. The host saves and loads
        /// it beside its world.
        storages: ?*scene.Storages = null,
        /// The last load's package report, borrowed, behind `save_package_report`. The host
        /// sets it after a load and keeps what it borrows (both package sets) alive until the
        /// next; absent, the report answers `unavailable`.
        package_report: ?*const scene.PackageReport = null,
        /// Native converters, whose slots are the `ctx` of each `scene.Upgrade`.
        converters: [max_converters]Converter = @splat(.{}),
        mixer: ?*M = null,
        /// The game's one sequencer over `mixer`, which a mod plays through while it holds the
        /// music (`public-api-v10.md` §9). Both outlive the binding.
        music: ?*audio.MusicOf(M) = null,
        collision: ?*physics2d.World = null,
        /// Must be the allocator the host uses for this collision world's storage.
        collision_allocator: ?Allocator = null,

        /// Counters opened by mods, and registered with the engine on their behalf.
        counters: [max_counters]Counter = @splat(.{}),
        counter_count: u32 = 0,

        /// Open views on nested blocks, as a ring.
        nested: [max_nested_views]NestedView = @splat(.{}),
        nested_next: u32 = 0,

        /// How many profiler spans this boundary has open. Not the recorder's depth — the
        /// recorder counts the engine's and the game's too, and this must not close one of
        /// those.
        scope_depth: u32 = 0,

        /// Stable callback contexts for component types and systems native mods register.
        components: [max_component_callbacks]Component = @splat(.{}),
        systems: [max_system_callbacks]System = @splat(.{}),

        /// Queries borrow the world's stores and have mutable progress, so a cursor names a
        /// host-owned slot rather than exposing `scene.Query` itself.
        queries: [max_queries]Query = @splat(.{}),
        query_next: u32 = 0,

        /// Identities handed to native libraries at `foundry_mod_init`. A mod can receive
        /// one but cannot manufacture one through the API.
        mods: [max_mods]ModSlot = @splat(.{}),
        mod_next: u32 = 0,

        /// What each mod may do (ADR-0105), asked once when it is given its identity. Absent,
        /// every mod gets the default: no grants, and the default limits.
        policy: ?policy_mod.PolicySource = null,
        /// The policy of a call made with no mod running: the application's own client's.
        client_policy: policy_mod.Policy = .{},
        /// Who has each held grant: a mod, or `.none` for the application's client. Null is the
        /// host itself, whose own camera, look, music and mix are then in force. Written only by
        /// `acquireHold` and `endHold`; a subsystem that honours a hold reads `holder`.
        holds: std.EnumArray(mod.Grant, ?types.Mod) = .initFill(null),
        /// Where mods' jobs and navigation builds run (ADR-0106), usually `Engine.tasks`, and what
        /// holds their memory, which a build also uses from the executor's threads. Both or
        /// neither: absent, the job and navigation calls answer `unavailable`. **A host that
        /// lends them calls `pump` before every fixed step.**
        tasks: ?core.Tasks = null,
        tasks_allocator: ?Allocator = null,
        work: work_mod.Work = .{},
        /// Mods' navigation meshes and crowds. A crowd borrows its mesh from here.
        navigation: nav_mod.Navigation = .{},
        /// The game's rigs, and what its own `scene.animation.advance` fired on the last tick, for a
        /// host whose world has animation (`public-api-v10.md` §8). Without the rigs every
        /// animator call answers `unavailable`, and without the events that one does. **A host that
        /// lends them calls `pump`, then advances its world's animators, then runs its systems; and
        /// `prepareFrame` before it submits its instances.** The rigs outlive the binding.
        rigs: ?*asset.Rigs = null,
        animator_events: ?*const scene.animation.Events = null,
        animation: animation_mod.Animation = .{},
        /// Set by a host that calls `frame` every frame. Without it registering a frame callback
        /// answers `unavailable`, so a mod learns that it will never be drawn (ADR-0107).
        calls_frames: bool = false,
        /// The camera the holder last set, which `heldCamera` hands the host.
        held_camera: ?render3d.Camera = null,
        /// What the look's holder chose, which `applyLook` puts into the host's frame.
        held_look: look_mod.Look = .{},
        /// The holder has the pointer captured, for `endHold` to release.
        pointer_captured: bool = false,
        /// What a mod may learn about this program (ADR-0108), from `Engine.hostInfo`. Absent,
        /// `host_info` answers `unavailable`.
        info: ?app.HostInfo = null,

        /// The bound host, which is what a table's functions find. One per process and per
        /// engine type; binding a second replaces the first and says so.
        var bound: ?*Self = null;
        /// Inside a native system's callback: what makes an input call answer the step's tick
        /// view rather than the frame's (ADR-0090).
        threadlocal var in_system: bool = false;
        threadlocal var caller_host: ?*Self = null;
        threadlocal var caller_mod: types.Mod = .none;

        pub const OwnedBody3D = struct {
            handle: public3d.Body3D = .none,
            owner: types.Mod = .none,
            geometry: body_calls.Geometry = .{},
        };
        pub const OwnedCharacter3D = struct {
            handle: public3d.Character = .none,
            owner: types.Mod = .none,
        };
        /// Empties a slot: its body, and the geometry this boundary made for it.
        pub fn dropBody3d(self: *Self, entry: *OwnedBody3D) void {
            defer entry.* = .{};
            const w = self.collision3d orelse return;
            const gpa = self.collision3d_allocator orelse return;
            _ = w.removeBody(gpa, entry.handle.unwrap(physics3d.BodyHandle));
            entry.geometry.release(w, gpa);
        }
        pub const CallerScope = struct {
            host: ?*Self,
            mod: types.Mod,
            pub fn restore(scope: CallerScope) void {
                caller_host = scope.host;
                caller_mod = scope.mod;
            }
        };
        /// Host-only scope for entry into native code; nesting restores the prior caller.
        pub fn enterCaller(self: *Self, owner: types.Mod) CallerScope {
            const previous: CallerScope = .{ .host = caller_host, .mod = caller_mod };
            caller_host = self;
            caller_mod = if (self.modId(owner) != null) owner else .none;
            return previous;
        }
        pub fn caller(self: *const Self) ?types.Mod {
            if (caller_host != self or self.modId(caller_mod) == null) return null;
            return caller_mod;
        }
        /// Shared by every host instance of this type so a handle issued by a replaced host
        /// cannot alias the same slot in its successor.
        var next_mod_generation: u32 = 0;
        var next_theme_generation: u32 = 0;

        /// One borrowed view of a nested block.
        pub const NestedView = struct {
            /// Bumped every time the slot is reused, so a handle to a recycled view fails to
            /// resolve. Zero means the slot has never been used.
            generation: u32 = 0,
            /// What the content generation was when the view was opened. A reload rebuilds
            /// the store and the package bytes underneath, so a view that survived one is
            /// pointing at memory that has been freed — and this is what notices.
            content_generation: u64 = 0,
            /// The frame the view was opened in, for a view over memory the **frame arena**
            /// owns rather than a loaded package's: `world_read_component` serializes a
            /// component into the arena, and the next `beginFrame` reclaims it. Null for a
            /// view into package bytes, which live until a reload and are what
            /// `content_generation` above guards.
            ///
            /// Two lifetimes rather than one because they really are two: a content view is
            /// legitimately usable across frames and a described component never is.
            frame: ?u64 = null,
            fields: data.fpk.Fields = undefined,
            /// The schema the block is laid out against: the parent field's `nested` list.
            schema: data.Schema = undefined,
        };

        /// Set on a record handle's index to say the handle names a nested view rather than
        /// a record in the store.
        ///
        /// The store's own indices come from a pool that grows one slot at a time, so
        /// reaching two billion records is not a thing that happens; the top bit is free and
        /// using it keeps `FoundryRecord` sixty-four opaque bits, which is what every other
        /// handle at this boundary is.
        pub const nested_flag: u32 = 0x8000_0000;

        /// Opens a view on a nested block and hands back the handle that names it.
        pub fn openNested(
            self: *Self,
            content_generation: u64,
            at_frame: ?u64,
            fields: data.fpk.Fields,
            schema: data.Schema,
        ) types.Record {
            const slot = self.nested_next;
            self.nested_next = (slot + 1) % max_nested_views;

            const view = &self.nested[slot];
            view.generation +%= 1;
            if (view.generation == 0) view.generation = 1;
            view.content_generation = content_generation;
            view.frame = at_frame;
            view.fields = fields;
            view.schema = schema;

            const handle: core.Handle(NestedView) = .{
                .index = slot | nested_flag,
                .generation = view.generation,
            };
            return .{ .bits = handle.bits() };
        }

        /// Whether a record handle names a nested view at all.
        pub fn namesNested(handle: types.Record) bool {
            return handle.unwrap(core.Handle(NestedView)).index & nested_flag != 0;
        }

        /// Resolves one, or null for a view that was recycled, never issued, or opened
        /// against content that has since been reloaded.
        pub fn nestedView(
            self: *Self,
            handle: types.Record,
            content_generation: u64,
            at_frame: u64,
        ) ?*const NestedView {
            const unpacked = handle.unwrap(core.Handle(NestedView));
            if (unpacked.index & nested_flag == 0) return null;

            const slot = unpacked.index & ~nested_flag;
            if (slot >= max_nested_views) return null;

            const view = &self.nested[slot];
            if (view.generation == 0 or view.generation != unpacked.generation) return null;
            if (view.content_generation != content_generation) return null;
            if (view.frame) |opened| {
                if (opened != at_frame) return null;
            }
            return view;
        }

        pub const Counter = struct {
            open: bool = false,
            /// The engine holds a **pointer** to this, so the host must not move after
            /// `bind`. `bind` takes `*Self`, which is what makes that visible at the call
            /// site rather than only here.
            counted: core.mem.Counted = .{ .name = "", .child = noAllocator() },
            name_buffer: [max_counter_name]u8 = @splat(0),
            /// What the engine gave back, so `unbind` can take it away again.
            registration: ?RegistrationOf(E) = null,
            /// Which mod opened it. Diagnostics for now; the seed of what would be
            /// unregistered if a mod ever became unloadable (§14).
            owner: types.Mod = .none,
        };

        pub const Component = struct {
            active: bool = false,
            owner: types.Mod = .none,
            type: scene.ComponentType = .none,
            ctx: ?*anyopaque = null,
            construct: ?types.ComponentConstruct = null,
            destruct: ?types.ComponentDestruct = null,
            /// Set for a type registered with a layout (v9), which `world_component_set_*`
            /// writes through.
            layout: ?scene.layout.Layout = null,
        };

        pub const Converter = struct {
            active: bool = false,
            owner: types.Mod = .none,
            ctx: ?*anyopaque = null,
            convert: ?save_types.ConvertFn = null,
        };

        pub const System = struct {
            active: bool = false,
            owner: types.Mod = .none,
            ctx: ?*anyopaque = null,
            update: ?types.SystemUpdate = null,
        };

        pub const Query = struct {
            generation: u32 = 0,
            inner: scene.Query = undefined,
        };

        pub const ModSlot = struct {
            active: bool = false,
            generation: u32 = 0,
            id: core.ContentId = .none,
            name_buffer: [data.id.max_bytes]u8 = @splat(0),
            name_len: usize = 0,
            policy: policy_mod.Policy = .{},
            /// Times a tick had to wait for work this mod asked for too soon.
            waits: u64 = 0,
            frame: frame_mod.Callback = .{},
            /// `mod.frame:<name>`, kept because a profiler may borrow a scope's name.
            scope_buffer: [frame_mod.scope_prefix.len + data.id.max_bytes]u8 = @splat(0),
        };

        pub const ThemeSlot = struct {
            active: bool = false,
            generation: u32 = 0,
            id: core.ContentId = .none,
            content_generation: u64 = 0,
            theme: ?app.UiTheme = null,
        };

        /// Which workspace a document handle names, and which of its documents. Not a
        /// slot: the handle carries both, so there is nothing to keep (see
        /// `authorDocumentHandle`).
        pub const AuthorDocument = struct {
            workspace: author.ServiceHandle = .none,
            index: u32 = 0,
        };

        /// One successful build of one workspace.
        pub const AuthorBuild = struct {
            active: bool = false,
            generation: u32 = 0,
            workspace: author.ServiceHandle = .none,
            build: author.BuildHandle = .none,
        };

        /// One background job, and the build handle its success was published as. Kept
        /// here, with the host's other handles, so a poll answers the same build every time
        /// and `abi` itself holds nothing.
        pub const AuthorJob = struct {
            active: bool = false,
            generation: u32 = 0,
            job: author.JobHandle = .none,
            build: types.Build = .none,
            /// A success this boundary could not name: more live builds than it holds.
            refused: bool = false,
        };

        /// One node of one record's value tree.
        ///
        /// The path is stored rather than an offset, because an offset is exactly the thing
        /// that survives an edit while meaning something else. `service_generation` is what
        /// makes a node from before a command refuse instead of resolving somewhere new.
        pub const AuthorNode = struct {
            active: bool = false,
            generation: u32 = 0,
            service_generation: u32 = 0,
            workspace: author.ServiceHandle = .none,
            root: author_types.NodeRoot = .source,
            /// The document for a source node, the package for a dependency node, the
            /// schema's registry index for a default. Unused for a preview node.
            container: u32 = 0,
            /// The record's index in its document or package, or a store record handle's
            /// bits for a preview node.
            record: u64 = 0,
            depth: u8 = 0,
            /// One selector per step, a field index with `item_selector` set for a list
            /// position.
            path: [max_author_path]u32 = @splat(0),
        };

        /// One node of one schema declaration. Declarations do not change while a
        /// workspace is open, and the generation is carried anyway: a client that has to
        /// reacquire its value nodes after a command should not have to reason about which
        /// of its handles survived.
        pub const AuthorSchemaNode = struct {
            active: bool = false,
            generation: u32 = 0,
            service_generation: u32 = 0,
            workspace: author.ServiceHandle = .none,
            schema: data.SchemaId = .{ .hash = 0 },
            depth: u8 = 0,
            path: [max_author_path]u32 = @splat(0),
        };

        /// One record open for reading, and whatever owns the values being read out of it.
        pub const AuthorReader = struct {
            kind: Kind = .none,
            service_generation: u32 = 0,
            workspace: author.ServiceHandle = .none,
            root: author_types.NodeRoot = .source,
            container: u32 = 0,
            record: u64 = 0,
            source: author.Inspection = undefined,
            stored: author.snapshot.Record = undefined,

            pub const Kind = enum { none, source, stored };

            fn release(self: *AuthorReader) void {
                switch (self.kind) {
                    .none => {},
                    .source => self.source.deinit(),
                    .stored => self.stored.deinit(),
                }
                self.* = .{};
            }
        };

        /// Publishes this host to the table. **The host must outlive the binding and must
        /// not be moved**, because the engine holds pointers into its counters.
        pub fn bind(self: *Self) void {
            if (bound) |previous| {
                if (previous != self) log.warn("a second host was bound; the first is replaced", .{});
            }
            bound = self;
        }

        /// Issue a process-lifetime identity to a library about to run. M7 deliberately
        /// never unloads a native mod, so reusing a slot would make an old callback's
        /// `self` name a different library — exactly the stale-handle failure I1 forbids.
        pub fn issueMod(self: *Self, id: core.ContentId, name: []const u8) error{ InvalidArgument, Limit }!types.Mod {
            const named = data.contentId(name) catch return error.InvalidArgument;
            if (id.isNone() or !named.eql(id)) return error.InvalidArgument;

            var tried: u32 = 0;
            while (tried < max_mods) : (tried += 1) {
                const index = self.mod_next;
                self.mod_next = (self.mod_next + 1) % max_mods;
                const slot = &self.mods[index];
                if (slot.active) continue;
                next_mod_generation +%= 1;
                if (next_mod_generation == 0) next_mod_generation = 1;
                slot.generation = next_mod_generation;
                slot.active = true;
                slot.id = id;
                @memcpy(slot.name_buffer[0..name.len], name);
                slot.name_len = name.len;
                slot.waits = 0;
                slot.frame = .{};
                slot.scope_buffer[0..frame_mod.scope_prefix.len].* = frame_mod.scope_prefix.*;
                @memcpy(slot.scope_buffer[frame_mod.scope_prefix.len..][0..name.len], name);
                slot.policy = if (self.policy) |source| source.of(source.ctx, id) else .{};
                return .wrap(core.Handle(ModSlot){ .index = index, .generation = slot.generation });
            }
            return error.Limit;
        }

        /// Resolves an identity issued by the native loader. A `FoundryMod` is opaque,
        /// not authority by possession of arbitrary bits: every self-scoped call uses this
        /// before recording ownership.
        pub fn modId(self: *const Self, handle: types.Mod) ?core.ContentId {
            return (self.modSlot(handle) orelse return null).id;
        }

        /// The validated package spelling carried by a native identity, for log attribution.
        pub fn modName(self: *const Self, handle: types.Mod) ?[]const u8 {
            const slot = self.modSlot(handle) orelse return null;
            return slot.name_buffer[0..slot.name_len];
        }

        // -- Policy (ADR-0105) -----------------------------------------------------

        /// What `who` may do: a mod's policy, or for `.none` the application's client's. A
        /// stale identity has none, which is a default that grants nothing.
        pub fn policyOf(self: *const Self, who: types.Mod) *const policy_mod.Policy {
            const nothing = struct {
                const policy: policy_mod.Policy = .{};
            };
            if (who.isNone()) return &self.client_policy;
            return &(self.modSlot(who) orelse return &nothing.policy).policy;
        }

        /// How much of `resource` `who` owns now, counted from the slots that hold it. What v6
        /// created is included. For `.none` that is whatever the application itself left
        /// untagged. A resource no published call creates yet is zero.
        pub fn used(self: *const Self, who: types.Mod, resource: policy_mod.Resource) u64 {
            return switch (resource) {
                .instances, .lights, .casting_lights => blk: {
                    const set = self.render3d_instances orelse break :blk 0;
                    const owned = set.countOwned(who.bits);
                    break :blk switch (resource) {
                        .instances => owned.instances,
                        .lights => owned.lights,
                        else => owned.casting_lights,
                    };
                },
                // A slot can outlast its body when the host clears its world, so ask the world.
                .bodies => blk: {
                    const w = self.collision3d orelse break :blk 0;
                    var n: u64 = 0;
                    for (self.bodies3d) |entry| {
                        if (entry.handle.isNone() or !entry.owner.eql(who)) continue;
                        n += @intFromBool(w.body(entry.handle.unwrap(physics3d.BodyHandle)) != null);
                    }
                    break :blk n;
                },
                .characters => blk: {
                    const w = self.collision3d orelse break :blk 0;
                    var n: u64 = 0;
                    for (self.characters3d) |entry| {
                        if (entry.handle.isNone() or !entry.owner.eql(who)) continue;
                        n += @intFromBool(w.character(entry.handle.unwrap(physics3d.CharacterHandle)) != null);
                    }
                    break :blk n;
                },
                // A body's mesh is geometry as much as a drawn one is.
                .geometry_bytes => blk: {
                    var n: u64 = if (self.geometry()) |set| set.countOwned(who.bits).bytes else 0;
                    const w = self.collision3d orelse break :blk n;
                    for (self.bodies3d) |entry| {
                        if (entry.geometry.bytes != 0 and entry.owner.eql(who) and entry.geometry.live(w)) n += entry.geometry.bytes;
                    }
                    break :blk n;
                },
                .meshes, .textures, .materials => blk: {
                    const set = self.geometry() orelse break :blk 0;
                    const owned = set.countOwned(who.bits);
                    break :blk switch (resource) {
                        .meshes => owned.meshes,
                        .textures => owned.textures,
                        else => owned.materials,
                    };
                },
                .particles, .emitters => blk: {
                    const set = self.render3d_particles orelse break :blk 0;
                    const owned = set.countOwned(who.bits);
                    break :blk if (resource == .emitters) owned.emitters else owned.particles;
                },
                .nav_meshes, .crowds, .agents => blk: {
                    const owned = self.navigation.used(who, self.work.ticks);
                    break :blk switch (resource) {
                        .nav_meshes => owned.meshes,
                        .crowds => owned.crowds,
                        else => owned.agents,
                    };
                },
                .animated_instances => if (self.render3d_instances) |set| self.animation.used(set, who) else 0,
                .voices => if (self.mixer) |mixer| mixer.countOwned(who.bits) else 0,
                .screens => self.screens.used(who),
                .jobs => self.work.used(who).count,
                .job_bytes => self.work.used(who).bytes,
            };
        }

        /// Where mods' runtime geometry is kept: the instances' own, so what draws a mesh and
        /// what made it cannot be two different sets.
        pub fn geometry(self: *const Self) ?*render3d.Geometry {
            return (self.render3d_instances orelse return null).geometry;
        }

        /// Whether `who` may own `more` of `resource`. A v10 call asks before it creates; v1 to
        /// v9 never do, because a frozen call may not start refusing what it accepted.
        pub fn hasRoom(self: *const Self, who: types.Mod, resource: policy_mod.Resource, more: u64) bool {
            return self.used(who, resource) +| more <= self.policyOf(who).limit(resource);
        }

        /// Gives `who` a held grant: true if it was granted and nobody else has it. Asking
        /// again while holding it is true and changes nothing.
        pub fn acquireHold(self: *Self, who: types.Mod, grant: mod.Grant) bool {
            std.debug.assert(grant.isHeld());
            if (!self.policyOf(who).grants.contains(grant)) return false;
            if (self.holds.get(grant)) |current_holder| return current_holder.eql(who);
            self.holds.set(grant, who);
            return true;
        }

        pub fn holder(self: *const Self, grant: mod.Grant) ?types.Mod {
            return self.holds.get(grant);
        }

        pub fn hasHold(self: *const Self, who: types.Mod, grant: mod.Grant) bool {
            return if (self.holds.get(grant)) |current_holder| current_holder.eql(who) else false;
        }

        /// Ends a hold, whoever has it. The host calls this to take one back; the consumer
        /// learns when its next call that needed it answers `refused`.
        pub fn endHold(self: *Self, grant: mod.Grant) void {
            const held = self.holds.get(grant) != null;
            self.holds.set(grant, null);
            switch (grant) {
                .camera => self.held_camera = null,
                .look => self.held_look.release(self.render3d_content),
                .pointer => if (self.pointer_captured) {
                    self.pointer_captured = false;
                    // The window went, or never could: either way nothing holds the pointer.
                    if (self.engine) |engine| engine.setPointerCapture(false) catch {};
                },
                .mix => if (held) if (self.mixer) |mixer| mixer.endHold(),
                .music => if (held) if (self.music) |music| music.endHold(),
                else => {},
            }
        }

        /// The camera to draw the next frame with, when a mod holds it and has placed it. Null
        /// is the host's own.
        pub fn heldCamera(self: *const Self) ?render3d.Camera {
            return self.held_camera;
        }

        /// Puts the held environment, tone and exposure into `view`, or changes nothing. **Outside
        /// the renderer's window, and just before it begins `view`.** `dt` is the time since the
        /// last frame, which a held tone's automatic exposure adapts by.
        pub fn applyLook(self: *Self, view: *render3d.FrameView, dt: f32) void {
            if (self.holds.get(.look) == null) return;
            self.held_look.apply(self.render3d_content orelse return, view, dt);
        }

        /// Calls every registered frame callback, in load order. **Between the host's own 2D and
        /// its overlays, with its `render2d` frame and its UI both open;** whichever is not, the
        /// calls that need it are refused. Once a frame, and never inside a step.
        pub fn frame(self: *Self, view: frame_types.Frame) void {
            var given = view;
            given.size = @sizeOf(frame_types.Frame);
            frame_mod.Of(Self).run(self, given);
        }

        /// Poses what mods' instances follow, `alpha` of the way from the last tick but one to the
        /// last. **Once a frame, after `frame` and before the host submits `render3d_instances`.**
        pub fn prepareFrame(self: *Self, alpha: f32) void {
            // Written so a NaN is the last tick itself.
            self.animation.prepare(self, if (alpha < 1) @max(alpha, 0) else 1);
        }

        /// Whether a frame callback is running here: what makes a call that changes the
        /// simulation answer `refused`. A job has no table at all, wherever it runs.
        pub fn inFrame() bool {
            return frame_mod.inFrame() and !work_mod.inJob();
        }

        pub fn frameCallback(self: *Self, who: types.Mod) ?*frame_mod.Callback {
            return &@constCast(self.modSlot(who) orelse return null).frame;
        }

        pub fn modHandle(self: *const Self, slot: *const ModSlot) types.Mod {
            const index: u32 = @intCast(slot - &self.mods[0]);
            return .wrap(core.Handle(ModSlot){ .index = index, .generation = slot.generation });
        }

        /// Ends every hold `who` has, and puts back the controls and output it changed: after a
        /// refused init, and after a shutdown.
        pub fn endHoldsOf(self: *Self, who: types.Mod) void {
            for (std.enums.values(mod.Grant)) |grant| if (self.hasHold(who, grant)) self.endHold(grant);
            self.controls.release(self, who);
        }

        /// Begins a tick: work due on it is finished and becomes visible. The host calls this
        /// before each fixed step, and never otherwise.
        pub fn pump(self: *Self) void {
            self.work.advance(self);
            self.navigation.advance(self);
            self.animation.advance(self);
        }

        /// A tick waited for work that was not ready. Said at 1, 2, 4, 8…, so a mod that asks
        /// too soon every tick is named without filling the log.
        pub fn countWait(self: *Self, who: types.Mod, what: []const u8) void {
            const slot = @constCast(self.modSlot(who));
            const waits = if (slot) |s| &s.waits else &self.work.client_waits;
            waits.* += 1;
            if (std.math.isPowerOfTwo(waits.*)) {
                log.warn("tick {d} waited for {s}'s {s}; it has made {d} tick(s) wait", .{
                    self.work.ticks, self.modName(who) orelse "the application", what, waits.*,
                });
            }
        }

        pub fn waitsOf(self: *const Self, who: types.Mod) u64 {
            return if (self.modSlot(who)) |slot| slot.waits else self.work.client_waits;
        }

        /// Neutralizes everything a library registered before refusing initialization.
        /// World registrations cannot be removed, so their stable host slots stay reserved
        /// but lose every foreign pointer. Counters can be unregistered outright.
        pub fn refuseMod(self: *Self, handle: types.Mod) void {
            const mod_slot = @constCast(self.modSlot(handle) orelse return);
            self.endHoldsOf(handle);
            self.work.releaseOwner(self, handle);
            self.navigation.releaseOwner(self, handle);
            self.animation.releaseOwner(self, handle);
            self.screens.releaseOwner(handle);
            if (self.render3d_instances) |instances| {
                instances.releaseOwner(self.render3d_content, handle.bits);
                if (instances.geometry) |set| set.releaseOwner(handle.bits);
            }
            if (self.render3d_particles) |set| set.releaseOwner(handle.bits);
            if (self.mixer) |mixer| mixer.stopOwned(handle.bits);
            if (self.collision3d) |world| {
                if (self.collision3d_allocator) |gpa| {
                    for (&self.characters3d) |*entry| {
                        if (!entry.owner.eql(handle)) continue;
                        _ = physics3d.character.remove(world, gpa, entry.handle.unwrap(physics3d.CharacterHandle));
                        entry.* = .{};
                    }
                    for (&self.bodies3d) |*entry| {
                        if (!entry.owner.eql(handle)) continue;
                        self.dropBody3d(entry);
                    }
                }
            }
            for (&self.components) |*component| {
                if (!component.active or !component.owner.eql(handle)) continue;
                component.owner = .none;
                component.ctx = null;
                component.construct = null;
                component.destruct = null;
            }
            for (&self.systems) |*system| {
                if (!system.active or !system.owner.eql(handle)) continue;
                system.owner = .none;
                system.ctx = null;
                system.update = null;
            }
            for (&self.counters) |*counter_slot| {
                if (!counter_slot.open or !counter_slot.owner.eql(handle)) continue;
                if (counter_slot.registration) |registration| {
                    if (self.engine) |engine| engine.unregisterMemory(registration);
                }
                counter_slot.* = .{};
                self.counter_count -= 1;
            }
            const generation = mod_slot.generation;
            mod_slot.* = .{};
            mod_slot.generation = generation;
        }

        /// Takes the host away and hands back everything it registered on a mod's behalf.
        ///
        /// Unregistering here rather than leaving it to teardown is the point: the counters
        /// are the host's memory, and an engine still holding pointers into a host that has
        /// gone is exactly the failure this whole module exists to make impossible.
        pub fn unbind(self: *Self) void {
            // A mod can disappear while it is midway through describing a UI frame (for
            // example, a loader refusing the next callback). Do not leave the borrowed
            // context in-frame: the next bind must be able to begin a fresh frame, and the
            // context's own end path is what resolves its interaction state.
            if (self.ui_context) |ctx| {
                if (ctx.in_frame) ctx.end();
                ctx.clearInteraction();
            }
            self.work.releaseOwner(self, null);
            self.navigation.releaseOwner(self, null);
            self.animation.releaseOwner(self, null);
            self.screens.releaseOwner(null);
            if (self.engine) |engine| self.fonts.release(&engine.assets);
            self.releaseUiThemes();
            self.releaseRenderTextures();
            self.releaseAuthoring();
            self.releaseCounters();
            self.nested = @splat(.{});
            self.nested_next = 0;
            self.components = @splat(.{});
            self.converters = @splat(.{});
            self.systems = @splat(.{});
            self.queries = @splat(.{});
            self.query_next = 0;
            self.ui_state.reset();
            self.mods_generation = 1;
            self.releaseMods();
            self.mod_next = 0;
            for (std.enums.values(mod.Grant)) |grant| self.endHold(grant);
            self.controls.release(self, null);
            if (bound == self) bound = null;
        }

        /// Forgets whatever is bound, without needing it. For a teardown path that has lost
        /// track of the host, and for a test that has to prove what an unbound table does.
        pub fn unbindAny() void {
            bound = null;
        }

        /// Invalidates native identities without resetting their generations. A library
        /// remains mapped after unbind and may still hold its old `self`; rebinding this
        /// host must not make those bits identify a newly loaded mod.
        fn releaseMods(self: *Self) void {
            for (self.mods, 0..) |slot, index| {
                if (slot.active) self.refuseMod(.wrap(core.Handle(ModSlot){ .index = @intCast(index), .generation = slot.generation }));
            }
            for (&self.mods) |*slot| {
                const generation = slot.generation;
                slot.* = .{};
                slot.generation = generation;
            }
        }

        fn modSlot(self: *const Self, handle: types.Mod) ?*const ModSlot {
            const unpacked = handle.unwrap(core.Handle(ModSlot));
            if (unpacked.index >= max_mods) return null;
            const slot = &self.mods[unpacked.index];
            if (!slot.active or slot.generation == 0 or slot.generation != unpacked.generation) return null;
            return slot;
        }

        /// Releases the extra asset references held by ABI texture wrappers while the
        /// engine is still available, then invalidates every wrapper without resetting its
        /// generations. A stale wrapper must not become valid if this host is rebound.
        pub fn releaseRenderTextures(self: *Self) void {
            if (self.engine) |engine| {
                for (&self.render_textures) |*slot| {
                    if (!slot.active) continue;
                    engine.assets.release(slot.asset);
                    const generation = slot.generation;
                    slot.* = .{};
                    slot.generation = generation;
                }
            } else {
                for (&self.render_textures) |*slot| {
                    const generation = slot.generation;
                    slot.* = .{};
                    slot.generation = generation;
                }
            }
            self.render_texture_next = 0;
        }

        /// The bound host, or null when nothing has been bound. Every entry point starts
        /// here, and a null answer is `unavailable` rather than a crash: a mod's library
        /// stays loaded for the life of the process (§14), so a call after teardown is a
        /// case that can actually happen.
        pub fn current() ?*Self {
            // A job's thread has no table, whatever version its mod kept (ADR-0106).
            if (work_mod.inJob()) return null;
            return bound;
        }

        // -- Authoring handles (v4) ------------------------------------------------

        /// The service's generation, or zero when there is no service. Every node handle
        /// and every authoring cursor is stamped with it.
        pub fn authorGeneration(self: *const Self) u32 {
            const service = self.author_service orelse return 0;
            return service.generation;
        }

        /// Invalidates every open reader after something that changes what a node would
        /// resolve to.
        ///
        /// The service moves its own generation for the same event, which is what makes
        /// outstanding node handles refuse. This additionally drops the parses their
        /// borrows pointed into, because keeping them would hand out text from before the
        /// edit.
        pub fn changedAuthoring(self: *Self) void {
            for (&self.author_readers) |*reader| reader.release();
            self.author_reader_next = 0;
        }

        /// A document handle is **derived, not issued**: the workspace slot it belongs to,
        /// the document's index inside it, and the workspace's own generation.
        ///
        /// A ring would have been wrong here. A workspace may hold a thousand sources and a
        /// client legitimately enumerates and keeps all of them, so a fixed ring would
        /// silently invalidate the handles it had just handed out. Deriving instead costs
        /// nothing and gives the honest lifetime: a document handle is good for exactly as
        /// long as its workspace is open, because a document index never moves — creating
        /// one appends, and nothing removes.
        pub fn authorDocumentHandle(workspace: author.ServiceHandle, index: u32) ?types.Document {
            if (workspace.index >= author.service.max_workspaces) return null;
            if (index > author_document_mask) return null;
            return .wrap(core.Handle(AuthorDocument){
                .index = (workspace.index << author_document_shift) | index,
                .generation = workspace.generation,
            });
        }

        /// Which workspace and which document, or null for bits no workspace slot owns.
        /// Whether that workspace is still open is the service's question, asked next.
        pub fn authorDocumentOf(handle: types.Document) ?AuthorDocument {
            const unpacked = handle.unwrap(core.Handle(AuthorDocument));
            if (unpacked.generation == 0) return null;
            const slot = unpacked.index >> author_document_shift;
            if (slot >= author.service.max_workspaces) return null;
            return .{
                .workspace = .{ .index = slot, .generation = unpacked.generation },
                .index = unpacked.index & author_document_mask,
            };
        }

        /// A build is issued out of a ring and **released explicitly**, which is why a full
        /// ring is a refusal rather than a recycle: releasing a build deletes a candidate
        /// tree, and a handle that quietly started naming a different one would delete the
        /// wrong files.
        pub fn issueAuthorBuild(self: *Self, workspace: author.ServiceHandle, build: author.BuildHandle) ?types.Build {
            const index = freeSlot(AuthorBuild, &self.author_builds, &self.author_build_next, max_author_builds) orelse return null;
            const slot = &self.author_builds[index];
            slot.workspace = workspace;
            slot.build = build;
            return .wrap(core.Handle(AuthorBuild){ .index = index, .generation = slot.generation });
        }

        pub fn authorBuild(self: *const Self, handle: types.Build) ?AuthorBuild {
            const unpacked = handle.unwrap(core.Handle(AuthorBuild));
            if (unpacked.index >= max_author_builds) return null;
            const slot = self.author_builds[unpacked.index];
            if (!slot.active or slot.generation == 0 or slot.generation != unpacked.generation) return null;
            return slot;
        }

        /// Forgets a build handle once its candidate is gone, so the bits name nothing
        /// rather than a build the workspace no longer has.
        pub fn forgetAuthorBuild(self: *Self, handle: types.Build) void {
            const unpacked = handle.unwrap(core.Handle(AuthorBuild));
            if (unpacked.index >= max_author_builds) return;
            const slot = &self.author_builds[unpacked.index];
            if (!slot.active or slot.generation != unpacked.generation) return;
            const generation = slot.generation;
            slot.* = .{ .generation = generation };
        }

        pub fn issueAuthorJob(self: *Self, job: author.JobHandle) ?types.AuthorJob {
            const index = freeSlot(AuthorJob, &self.author_jobs, &self.author_job_next, max_author_jobs) orelse return null;
            const slot = &self.author_jobs[index];
            slot.job = job;
            slot.build = .none;
            slot.refused = false;
            return .wrap(core.Handle(AuthorJob){ .index = index, .generation = slot.generation });
        }

        pub fn authorJob(self: *Self, handle: types.AuthorJob) ?*AuthorJob {
            const unpacked = handle.unwrap(core.Handle(AuthorJob));
            if (unpacked.index >= max_author_jobs) return null;
            const slot = &self.author_jobs[unpacked.index];
            if (!slot.active or slot.generation == 0 or slot.generation != unpacked.generation) return null;
            return slot;
        }

        pub fn forgetAuthorJob(self: *Self, handle: types.AuthorJob) void {
            const slot = self.authorJob(handle) orelse return;
            const generation = slot.generation;
            slot.* = .{ .generation = generation };
        }

        /// Nodes recycle, like nested views and for the same reason: nothing releases one,
        /// so the ring is the lifetime. A recycled handle answers `invalid_handle`.
        pub fn issueAuthorNode(self: *Self, node: AuthorNode) types.SourceNode {
            const index = self.author_node_next;
            self.author_node_next = (index + 1) % max_author_nodes;
            const slot = &self.author_nodes[index];
            const generation = nextGeneration(slot.generation);
            slot.* = node;
            slot.active = true;
            slot.generation = generation;
            slot.service_generation = self.authorGeneration();
            return .wrap(core.Handle(AuthorNode){ .index = index, .generation = generation });
        }

        pub fn authorNode(self: *const Self, handle: types.SourceNode) ?AuthorNode {
            const unpacked = handle.unwrap(core.Handle(AuthorNode));
            if (unpacked.index >= max_author_nodes) return null;
            const slot = self.author_nodes[unpacked.index];
            if (!slot.active or slot.generation == 0 or slot.generation != unpacked.generation) return null;
            if (slot.service_generation != self.authorGeneration()) return null;
            return slot;
        }

        pub fn issueAuthorSchemaNode(self: *Self, node: AuthorSchemaNode) types.SchemaNode {
            const index = self.author_schema_node_next;
            self.author_schema_node_next = (index + 1) % max_author_schema_nodes;
            const slot = &self.author_schema_nodes[index];
            const generation = nextGeneration(slot.generation);
            slot.* = node;
            slot.active = true;
            slot.generation = generation;
            slot.service_generation = self.authorGeneration();
            return .wrap(core.Handle(AuthorSchemaNode){ .index = index, .generation = generation });
        }

        pub fn authorSchemaNode(self: *const Self, handle: types.SchemaNode) ?AuthorSchemaNode {
            const unpacked = handle.unwrap(core.Handle(AuthorSchemaNode));
            if (unpacked.index >= max_author_schema_nodes) return null;
            const slot = self.author_schema_nodes[unpacked.index];
            if (!slot.active or slot.generation == 0 or slot.generation != unpacked.generation) return null;
            if (slot.service_generation != self.authorGeneration()) return null;
            return slot;
        }

        /// The reader already open on this record, or null. Never opens one: what it takes
        /// to open depends on the root, and that is the caller's to know.
        pub fn authorReader(self: *Self, node: AuthorNode) ?*AuthorReader {
            for (&self.author_readers) |*reader| {
                if (reader.kind == .none) continue;
                if (reader.service_generation != self.authorGeneration()) continue;
                if (!reader.workspace.eql(node.workspace)) continue;
                if (reader.root != node.root or reader.container != node.container) continue;
                if (reader.record != node.record) continue;
                return reader;
            }
            return null;
        }

        /// The next reader slot, with whatever was in it released. Round-robin, which is
        /// what makes the borrow rule a countable one.
        pub fn openAuthorReader(self: *Self, node: AuthorNode) *AuthorReader {
            const index = self.author_reader_next;
            self.author_reader_next = (index + 1) % max_author_readers;
            const reader = &self.author_readers[index];
            reader.release();
            reader.service_generation = self.authorGeneration();
            reader.workspace = node.workspace;
            reader.root = node.root;
            reader.container = node.container;
            reader.record = node.record;
            return reader;
        }

        /// Drops everything this boundary issued for authoring. The service itself is the
        /// host's and is not touched.
        pub fn releaseAuthoring(self: *Self) void {
            self.changedAuthoring();
            for (&self.author_nodes) |*slot| {
                const generation = slot.generation;
                slot.* = .{};
                slot.generation = generation;
            }
            for (&self.author_schema_nodes) |*slot| {
                const generation = slot.generation;
                slot.* = .{};
                slot.generation = generation;
            }
            for (&self.author_builds) |*slot| {
                const generation = slot.generation;
                slot.* = .{};
                slot.generation = generation;
            }
            self.author_node_next = 0;
            self.author_schema_node_next = 0;
            self.author_build_next = 0;
        }

        /// The next unused slot of a ring, with its generation already advanced, or null
        /// when every slot is live.
        fn freeSlot(comptime T: type, slots: []T, next: *u32, comptime capacity: u32) ?u32 {
            var tried: u32 = 0;
            while (tried < capacity) : (tried += 1) {
                const index = next.*;
                next.* = (index + 1) % capacity;
                const slot = &slots[index];
                if (slot.active) continue;
                slot.generation = nextGeneration(slot.generation);
                slot.active = true;
                return index;
            }
            return null;
        }

        fn nextGeneration(previous: u32) u32 {
            const next = previous +% 1;
            return if (next == 0) 1 else next;
        }

        /// Bumps every mod-management cursor after a successful edit, so a caller cannot
        /// continue a walk through a different pending selection or profile list.
        pub fn changedMods(self: *Self) void {
            self.mods_generation +%= 1;
            if (self.mods_generation == 0) self.mods_generation = 1;
        }

        /// Releases every resolved v3 theme and restores the context the host supplied.
        pub fn releaseUiThemes(self: *Self) void {
            if (self.ui_context) |ctx| {
                if (self.ui_theme_base_style) |style| ctx.style = style;
                ctx.skin = self.ui_theme_base_skin;
            }
            if (self.engine) |engine| {
                for (&self.ui_themes) |*slot| {
                    if (slot.theme) |*theme| theme.deinit(&engine.assets);
                    const generation = slot.generation;
                    slot.* = .{ .generation = generation };
                }
            } else {
                for (&self.ui_themes) |*slot| {
                    const generation = slot.generation;
                    slot.* = .{ .generation = generation };
                }
            }
            self.ui_theme_next = 0;
            self.ui_theme_content_generation = null;
            self.ui_theme_stack = @splat(.none);
            self.ui_theme_depth = 0;
            self.ui_theme_base_style = null;
            self.ui_theme_base_skin = null;
            self.ui_frame_theme = .none;
            self.ui_completed_theme = .none;
        }

        /// Invalidates themes at a content boundary. This is called before every theme
        /// operation and frame begin, so a stale public handle cannot reach released assets.
        pub fn syncUiThemes(self: *Self) error{Refused}!void {
            const engine = self.engine orelse return;
            const generation = engine.contentGeneration();
            if (self.ui_theme_content_generation == null) {
                self.ui_theme_content_generation = generation;
                return;
            }
            if (self.ui_theme_content_generation.? == generation) return;
            if (self.ui_context) |ctx| if (ctx.in_frame) return error.Refused;
            self.releaseUiThemes();
            self.ui_theme_content_generation = generation;
        }

        /// Gives each theme's face the chosen language's fonts to fall back on (ADR-0100), when
        /// the language has moved since. Between frames, as `syncUiThemes` is.
        pub fn syncThemeFonts(self: *Self) void {
            const engine = self.engine orelse return;
            if (self.ui_theme_strings == engine.stringGeneration()) return;
            self.ui_theme_strings = engine.stringGeneration();
            for (&self.ui_themes) |*slot| {
                if (slot.theme) |*theme| theme.useFallbacks(engine.gpa, &engine.assets, engine.localeFonts());
            }
        }

        pub fn findUiTheme(self: *Self, id: core.ContentId) ?types.Theme {
            const generation = self.ui_theme_content_generation orelse return null;
            for (&self.ui_themes, 0..) |*slot, index| {
                if (slot.active and slot.content_generation == generation and slot.id.eql(id)) {
                    return .wrap(core.Handle(ThemeSlot){ .index = @intCast(index), .generation = slot.generation });
                }
            }
            return null;
        }

        pub fn putUiTheme(self: *Self, id: core.ContentId, value: app.UiTheme) error{Limit}!types.Theme {
            const content_generation = self.ui_theme_content_generation orelse return error.Limit;
            var tried: u32 = 0;
            while (tried < max_ui_themes) : (tried += 1) {
                const index = self.ui_theme_next;
                self.ui_theme_next = (self.ui_theme_next + 1) % max_ui_themes;
                const slot = &self.ui_themes[index];
                if (slot.active) continue;
                next_theme_generation +%= 1;
                if (next_theme_generation == 0) next_theme_generation = 1;
                slot.* = .{
                    .active = true,
                    .generation = next_theme_generation,
                    .id = id,
                    .content_generation = content_generation,
                    .theme = value,
                };
                return .wrap(core.Handle(ThemeSlot){ .index = index, .generation = slot.generation });
            }
            return error.Limit;
        }

        pub fn uiTheme(self: *const Self, handle: types.Theme) ?*const app.UiTheme {
            const unpacked = handle.unwrap(core.Handle(ThemeSlot));
            if (unpacked.index >= max_ui_themes) return null;
            const slot = &self.ui_themes[unpacked.index];
            const content_generation = self.ui_theme_content_generation orelse return null;
            if (!slot.active or slot.generation == 0 or slot.generation != unpacked.generation or
                slot.content_generation != content_generation) return null;
            return if (slot.theme) |*theme| theme else null;
        }

        pub fn activeUiTheme(self: *const Self) ?*const app.UiTheme {
            if (self.ui_theme_depth == 0) return null;
            return self.uiTheme(self.ui_theme_stack[self.ui_theme_depth - 1]);
        }

        /// The theme the last balanced ABI frame was described in: the font and image
        /// table a host walks that frame's draw list with. Walk it before content can
        /// change, since a reload replaces the textures a theme names.
        pub fn completedUiTheme(self: *const Self) ?*const app.UiTheme {
            if (self.ui_completed_theme.isNone()) return null;
            return self.uiTheme(self.ui_completed_theme);
        }

        /// Opens a counter for `owner`, copying the name.
        pub fn openCounter(self: *Self, owner: types.Mod, name: []const u8) error{ Limit, Unavailable, OutOfMemory }!types.MemoryCounter {
            if (name.len == 0 or name.len > max_counter_name) return error.Limit;
            const engine = self.engine orelse return error.Unavailable;

            const slot = for (self.counters[0..], 0..) |*c, i| {
                if (!c.open) break @as(u32, @intCast(i));
            } else return error.Limit;

            const entry = &self.counters[slot];
            @memcpy(entry.name_buffer[0..name.len], name);
            entry.counted = .{ .name = entry.name_buffer[0..name.len], .child = noAllocator() };
            entry.owner = owner;
            entry.registration = try engine.registerMemory(&entry.counted);
            entry.open = true;
            self.counter_count += 1;

            // Generation 1 for every counter, because a counter is never released
            // individually in `_v1` — `unbind` releases all of them at once. The field is
            // still there, and the day a counter can be closed is the day it starts moving.
            return .{ .bits = (core.Handle(Counter){ .index = slot, .generation = 1 }).bits() };
        }

        /// Resolves a counter handle. Null for anything that was never issued, which is what
        /// makes a handle from a mod safe to receive.
        pub fn counter(self: *Self, handle: types.MemoryCounter) ?*Counter {
            const unpacked = handle.unwrap(core.Handle(Counter));
            if (unpacked.generation != 1) return null;
            if (unpacked.index >= max_counters) return null;
            const c = &self.counters[unpacked.index];
            if (!c.open) return null;
            return c;
        }

        /// Reserves a stable context before `scene` records its callbacks. A failed world
        /// registration is discarded by the caller, so no unused record remains visible.
        pub fn openComponent(self: *Self, owner: types.Mod, desc: types.ComponentDesc) ?*Component {
            const slot = for (self.components[0..]) |*component| {
                if (!component.active) break component;
            } else return null;

            slot.* = .{
                .active = true,
                .owner = owner,
                .ctx = desc.ctx,
                .construct = desc.construct,
                .destruct = desc.destruct,
            };
            return slot;
        }

        pub fn closeComponent(_: *Self, component: *Component) void {
            component.* = .{};
        }

        pub fn ownComponent(self: *const Self, owner: types.Mod, t: scene.ComponentType) bool {
            for (self.components) |component| {
                if (component.active and component.owner.eql(owner) and component.type.eql(t)) return true;
            }
            return false;
        }

        /// `scene` calls these with the slot as its context, so **the host must outlive
        /// every world it was lent to**: the world keeps registrations pointing here.
        ///
        /// A released slot is a no-op rather than a null call. A host that unbinds while a
        /// world still holds its registrations has made a mistake, and the ABI's job at that
        /// point is to not be the thing that crashes — which is the same rule every entry
        /// point above follows, applied to the direction the calls run the other way.
        pub fn componentConstruct(ctx: ?*anyopaque, out: [*]u8) void {
            const slot: *Component = @ptrCast(@alignCast(ctx.?));
            const construct = slot.construct orelse return;
            const h = current() orelse return;
            const scope = h.enterCaller(slot.owner);
            defer scope.restore();
            construct(slot.ctx, @ptrCast(out));
        }

        /// Claims `count` converter slots for `owner`, or null when too few are free. The
        /// caller releases them with `closeConverters` if its registration then fails.
        pub fn openConverters(self: *Self, owner: types.Mod, given: []const save_types.Converter, out: []scene.component.Upgrade) bool {
            var free: usize = 0;
            for (self.converters) |c| {
                if (!c.active) free += 1;
            }
            if (free < given.len) return false;
            var next: usize = 0;
            for (given, out) |g, *up| {
                while (self.converters[next].active) next += 1;
                const slot = &self.converters[next];
                slot.* = .{ .active = true, .owner = owner, .ctx = g.ctx, .convert = g.convert };
                up.* = .{ .from_version = g.from_version, .ctx = slot, .convert = &converterRun };
            }
            return true;
        }

        pub fn closeConverters(_: *Self, ups: []const scene.component.Upgrade) void {
            for (ups) |up| {
                const slot: *Converter = @ptrCast(@alignCast(up.ctx.?));
                slot.* = .{};
            }
        }

        /// A native converter, run inside a load: the old block as a record the mod reads
        /// with the `record_*` calls, valid for the length of the call.
        fn converterRun(ctx: ?*anyopaque, old: data.fpk.Fields, old_schema: data.Schema, out: [*]u8) bool {
            const slot: *Converter = @ptrCast(@alignCast(ctx.?));
            const convert = slot.convert orelse return false;
            const h = current() orelse return false;
            const engine = h.engine orelse return false;
            const record = h.openNested(engine.contentGeneration(), engine.frame_index, old, old_schema);
            const scope = h.enterCaller(slot.owner);
            defer scope.restore();
            return convert(slot.ctx, record, old_schema.version, @ptrCast(out)) == .ok;
        }

        pub fn componentDestruct(ctx: ?*anyopaque, bytes: [*]u8) void {
            const slot: *Component = @ptrCast(@alignCast(ctx.?));
            const destruct = slot.destruct orelse return;
            const h = current() orelse return;
            const scope = h.enterCaller(slot.owner);
            defer scope.restore();
            destruct(slot.ctx, @ptrCast(bytes));
        }

        pub fn openSystem(self: *Self, owner: types.Mod, desc: types.SystemDesc) ?*System {
            const slot = for (self.systems[0..]) |*system| {
                if (!system.active) break system;
            } else return null;

            slot.* = .{
                .active = true,
                .owner = owner,
                .ctx = desc.ctx,
                .update = desc.update,
            };
            return slot;
        }

        pub fn closeSystem(_: *Self, system: *System) void {
            system.* = .{};
        }

        /// The world is dropped rather than passed on: a native system reaches it through
        /// the table it kept from init, so no engine pointer crosses and `scene` never
        /// learns that one of its systems came from outside the process image.
        pub fn systemUpdate(ctx: ?*anyopaque, _: *scene.World, tick: scene.Tick) void {
            const slot: *System = @ptrCast(@alignCast(ctx.?));
            const update = slot.update orelse return;
            const h = current() orelse return;
            const scope = h.enterCaller(slot.owner);
            defer scope.restore();
            const outer = in_system;
            in_system = true;
            defer in_system = outer;
            const step: types.Step = .{ .tick = tick.tick, .delta_ns = @intCast(tick.delta.ns) };
            update(slot.ctx, &step);
        }

        /// Whether the calling thread is inside a native system's callback.
        pub fn inSystem() bool {
            return in_system;
        }

        pub fn openQuery(self: *Self, opened: scene.Query) types.Cursor {
            const slot = self.query_next;
            self.query_next = (slot + 1) % max_queries;

            const entry = &self.queries[slot];
            entry.generation +%= 1;
            if (entry.generation == 0) entry.generation = 1;
            entry.inner = opened;

            return .{ .bits = (core.Handle(Query){ .index = slot, .generation = entry.generation }).bits() };
        }

        pub fn query(self: *Self, cursor: types.Cursor) ?*Query {
            const handle = core.Handle(Query).fromBits(cursor.bits);
            if (handle.generation == 0 or handle.index >= max_queries) return null;
            const entry = &self.queries[handle.index];
            if (entry.generation != handle.generation) return null;
            return entry;
        }

        fn releaseCounters(self: *Self) void {
            for (self.counters[0..]) |*c| {
                if (!c.open) continue;
                if (c.registration) |handle| {
                    if (self.engine) |engine| engine.unregisterMemory(handle);
                }
                c.* = .{};
            }
            self.counter_count = 0;
        }
    };
}

/// The type `E.registerMemory` hands back, named without naming `app`.
///
/// `abi` does import `app`, so this could have been `app.MemoryHandle` — but writing it this
/// way is what lets a test bind a fake engine whose handle type is its own, and a `Host` that
/// only worked for one engine type would have defeated the reason it is generic at all.
fn RegistrationOf(comptime E: type) type {
    return @typeInfo(@typeInfo(@TypeOf(E.registerMemory)).@"fn".return_type.?).error_union.payload;
}

/// An allocator that allocates nothing, for a `core.mem.Counted` nobody allocates through.
///
/// A mod's counter is a *report*, not a wrapper: the ABI cannot wrap a mod's allocator,
/// because a native mod allocates however its own language does. So the `Counted` here is
/// only ever written to by `memory_counter_set` and read by the memory report, and the child
/// allocator exists to satisfy the type. Making it refuse rather than leaving it undefined
/// means a mistake is a null return instead of a jump through uninitialised memory.
fn noAllocator() Allocator {
    const vtable: Allocator.VTable = .{
        .alloc = struct {
            fn f(_: *anyopaque, _: usize, _: std.mem.Alignment, _: usize) ?[*]u8 {
                return null;
            }
        }.f,
        .resize = struct {
            fn f(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
                return false;
            }
        }.f,
        .remap = struct {
            fn f(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
                return null;
            }
        }.f,
        .free = struct {
            fn f(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}
        }.f,
    };
    return .{ .ptr = undefined, .vtable = &vtable };
}
