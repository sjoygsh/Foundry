//! The engine loop, subsystem lifecycle, and what owns what.
//!
//! `Engine` is a thing you initialise and drive. **It does not call you back.** A
//! framework would have to grow a knob for every application shape that did not fit, and
//! tools — the editor included — are Foundry applications too (ADR-0011). It also inverts
//! control, which is the same objection `platform` raised against event callbacks: engine
//! code running at arbitrary points inside someone else's loop makes the ordering of state
//! changes a property of the framework rather than of the program, and I9 is about not
//! depending on that.
//!
//!     var engine = try app.Engine.init(gpa, .{ .window = .{ .title = "Sandbox" } });
//!     defer engine.deinit();
//!
//!     while (!engine.shouldQuit()) {
//!         engine.beginFrame();
//!         while (engine.nextEvent()) |ev| { ... }
//!         while (engine.nextStep()) |step| { ...simulate with step.input... }
//!         // ...render, interpolated by engine.alpha()...
//!         engine.endFrame();
//!     }
//!
//! Design: `docs/design/app-and-frame-loop.md`

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const data = @import("data");
const platform = @import("platform");
const rhi = @import("rhi");
const asset = @import("asset");
const input = @import("input");
const locale = @import("locale");
const mod = @import("mod");

const log_sink = @import("log_sink.zig");
const input_bindings = @import("input_bindings.zig");
const InputSources = @import("input_sources.zig").InputSources;
const host_info = @import("host_info.zig");

const Allocator = std.mem.Allocator;
const log = core.log.scoped(.app);

pub const InitError = error{
    /// A configured content package could not be read, or was refused. Package zero
    /// failing is not a condition a game can carry on from, and neither is a mod the
    /// player asked for: both are reported with the reason and stop startup.
    ContentUnavailable,
} || platform.InitError || platform.os.InitError || platform.WindowError || rhi.InitError;

/// One package to load, in load order.
///
/// All fields are **locations, never identity** (ADR-0021). The compiled package states
/// its own content id and the store checks it; these only say where the bytes are.
pub const ContentPackage = struct {
    /// An optional host-supplied base for this package. Null retains the original contract:
    /// `Config.content_dir` is the base. Content and manifests can never choose this path.
    base_dir: ?[]const u8 = null,
    /// The compiled `.fpk`, relative to this package's base.
    file: []const u8,
    /// Where that package's source files live, relative to this package's base. An
    /// asset record names its bytes relative to this.
    root: []const u8,
};

pub const Config = struct {
    /// The process environment, from `main`. See `app.environment`.
    env: []const platform.os.EnvVar = &.{},
    /// Names the per-user data directory on disk. Users and mods will see it, so it is
    /// chosen once and not changed casually.
    app_name: []const u8 = "foundry",

    /// Whether to open a window at all. A content compiler or a headless server wants
    /// the loop and the filesystem without a display.
    headless: bool = false,
    window: platform.WindowConfig = .{},

    /// Simulation rate. An exact rational internally, so tick N lands on an exact
    /// instant however large N gets (I9).
    tick_rate_hz: u32 = 60,
    /// Upper bound on simulation steps per frame. Without it, a frame that ran long
    /// produces more steps, which takes longer, which produces more steps.
    max_steps_per_frame: u32 = 8,

    /// How far the CPU may run ahead of the GPU. Passed straight to the RHI, which owns
    /// the frame ring — see `docs/design/rhi.md` §7.
    frames_in_flight: u32 = 2,

    /// Runtime log verbosity. Independent of the compile-time level, which decides what
    /// is *built* (`log_sink`).
    log_level: core.log.Level = .info,

    /// Verbosity kept in the in-memory ring a log console reads, or null to keep nothing.
    ///
    /// **Independent of `log_level` on purpose.** Quietening the terminal must not blind
    /// the console you opened to find out what happened, which is why a shipped build
    /// still keeps warnings and errors: a player's report is worth more when the last
    /// hundred warnings are in it. The cost of the two being separate is that a line
    /// formatted for the ring and not printed is work done for a reader who may never
    /// look, so a build that wants neither says `null`.
    log_capture: ?core.log.Level = if (builtin.mode == .Debug) core.log.compiled_level else .warn,

    /// Where compiled content packages and their files live. Null means beside the
    /// executable, in `../content` — which is where `zig build` installs them.
    content_dir: ?[]const u8 = null,

    /// The packages to load, **in load order**.
    ///
    /// The first is package zero (I3), and the engine's own content is in it — loaded
    /// through the same call, in the same format, with no privileged path. The engine
    /// consumes this order and does not compute one: discovering packages, resolving
    /// dependencies between them and deciding what a player has enabled is M7's problem
    /// (`content-schemas.md` §11), and answering it here would answer it in the wrong
    /// place.
    ///
    /// Empty by default. A tool or a test that wants the loop and the filesystem without
    /// any content should pay nothing for it.
    content: []const ContentPackage = &.{},

    /// Bound on one compiled package. Generous, because a package is records and not
    /// payloads — the assets themselves are files beside it, bounded separately.
    max_package_bytes: usize = 64 << 20,

    /// Watch content for changes and apply them at the start of a frame.
    ///
    /// **Development builds only** (`assets.md` §6), which is why the default is the build
    /// mode rather than `true`. A shipped game watching its own files would be paying for
    /// something nobody can use and reading the disk on a schedule forever. Overridable
    /// either way, because "development" is a judgement the application makes and a tool
    /// that wants it in a release build should be able to say so.
    hot_reload: bool = builtin.mode == .Debug,

    /// Frames between checks. Thirty is twice a second at 60Hz, which is faster than
    /// anyone can alt-tab and cheap enough not to think about.
    hot_reload_frames: u32 = 30,

    /// Record per-frame timing spans.
    ///
    /// **Development builds only by default**, the same shape and the same argument as
    /// `hot_reload`: a shipped game paying for a profile nobody opens is paying for
    /// nothing. Overridable either way, because a release build being profiled is exactly
    /// when the number matters, and "development" is a judgement the application makes.
    ///
    /// When off, `beginScope` reads no clock at all — the recorder answers `enabled()`
    /// false and the call returns before it would have asked `platform` the time.
    profiler: bool = builtin.mode == .Debug,

    /// Capacity for the above. Allocated once, at `init`, and never grown: a profiler
    /// that allocated mid-frame could fail inside the thing it was measuring.
    profiler_options: core.profile.Options = .{},

    /// Worker threads behind `Engine.jobs`, besides the thread that splits the work. `0` is
    /// serial; null is `platform.workers.defaultCount()`, one fewer than the logical CPUs, which
    /// M12's exit sweep kept (`jobs-and-threading.md`, Step 6).
    ///
    /// Changes how fast a split runs and never what it computes (ADR-0036).
    workers: ?u16 = null,

    /// Threads behind `Engine.tasks`, for work that outlives a frame. `0` runs every task on
    /// the thread that starts it; null is `platform.background.defaultCount()`, two, or one on
    /// a machine with four logical CPUs or fewer (`docs/design/background.md` §4.1).
    ///
    /// **Above zero, the allocator handed to `Engine.init` must be thread-safe**, because
    /// background tasks allocate through `Engine.taskAllocator`, which counts on top of it.
    /// `std.process.Init`'s `gpa` is, in every build mode; nothing here can check it.
    background_workers: ?u16 = null,

    /// What `beginFrame`'s pump may spend finishing requested assets on the main thread
    /// (`background.md` §6.4). The defaults are measured in M27 Step 9.
    asset_pump: asset.PumpBudget = .{},

    /// Actions and the player's bindings (`docs/design/input.md` §9).
    input: InputConfig = .{},

    /// The language chosen at start (`docs/design/localization.md` §3.5): a BCP 47 tag, the
    /// pseudo-locale `qps-ploc`, or empty for the system's. A game passes its preference file's
    /// value here, or calls `setLocale` later. Borrowed for `init` only. A value that is not a
    /// tag's shape came from a file, so it is said once and read as empty, never asserted on.
    locale: []const u8 = "",

    /// How captured mouse motion is reported, forwarded to the platform at start (ADR-0089):
    /// the device's own counts where the platform can deliver them, `motion_unit` saying which
    /// arrived.
    captured_motion: platform.MotionMode = .raw,
};

/// What `Engine` does with actions (`docs/design/input.md` §9).
pub const InputConfig = struct {
    /// Build `engine.actions` from the content's `foundry:input_action` records, with the
    /// player's bindings file applied. Off, the map stays empty, no file is read, and every
    /// step's `actions` is an empty frame; `Step.tick_input` is the tick view either way.
    enabled: bool = true,
    /// Whether this run may write `<user data>/bindings.fset`. A scripted run with a frame
    /// budget says `false`: a run nobody is watching leaves a player's choices as it found them
    /// (`distribution.md` §4). The file is still read, and `saveBindings` still applies.
    persist_bindings: bool = true,
};

/// What `saveBindings` did with the file. **The overrides apply this run in every case**;
/// only the disk differs.
pub const BindingsSaved = enum {
    /// Merged by action with the file as it was, and written.
    written,
    /// This run may not write, or has no user data directory.
    read_only,
    /// The stored file was written by another build, or was refused at load; it is kept as it
    /// is for the rest of the run.
    kept,
    /// The filesystem refused. Said once, in the log.
    write_failed,
};

pub const SaveBindingsError = Allocator.Error || error{
    /// An override for an action neither the loaded content nor the file can spell: it cannot
    /// be written by content ID. Nothing was changed.
    UnknownAction,
    /// The merged set would override more than 256 actions. Nothing was changed.
    TooManyOverrides,
};

/// The names the engine gives its own timing spans.
///
/// **Named once and never renamed.** A span name is what a person recognises across
/// builds and what one saved profile is compared against, so these are treated like the
/// content and component names `CLAUDE.md` §7 calls compatibility decisions rather than
/// style ones — and from M7 a mod reads them.
///
/// Everything else in a frame is the game's, opened through `Engine.beginScope`. `app`
/// cannot know what a step of this game is made of, and guessing would produce a profile
/// that describes the engine rather than the program.
pub const span = struct {
    /// Pumping the OS, draining events and freezing the frame's input.
    pub const input = "input";
    /// Inside `input`: the OS's event pump and the drain of its events, the platform's time
    /// (`input.md` §13's 2026-11-17 note: measured, not budgeted).
    pub const input_pump = "input.pump";
    /// Inside `input`, after `input.pump`: the snapshot, the actions evaluated from it and the
    /// tick view fed, Foundry's own input work, which §13's 0.05 ms budgets.
    pub const input_actions = "input.actions";
    /// The hot-reload watcher's pass. Only present on the frames it runs.
    pub const content = "content";
    /// After `input`, before any step: where the asset registry's main-thread work for the
    /// frame runs (`background.md` §6.2): finishing what background decodes made.
    pub const assets_pump = "assets.pump";
    /// Waiting for the ring slot and for the display's next drawable.
    pub const render_acquire = "render.acquire";
    /// Sorting, uploads and copies, before the pass opens.
    pub const render_prepare = "render.prepare";
    /// Inside `render.prepare`, for a recorder that plans as a step of its own: ordering the
    /// frame's draws and working out its draw calls. Added in M12 so that the sort and the
    /// writes can be told apart (`jobs-and-threading.md` §8).
    pub const render_plan = "render.plan";
    /// Inside `render.prepare`, after `render.plan`: writing vertices and recording copies.
    pub const render_write = "render.write";
    /// CPU skinning and its upload, timed by the host, never by a worker (M24).
    pub const render_skin = "render.skin";
    /// The render pass, and the draw calls recorded into it.
    pub const render_record = "render.record";
    /// In place of `render.record` in a scene frame (M19): the 3D world's pass, its
    /// multisampled colour resolving into the surface.
    pub const render_world = "render.world";
    /// After `render.world`: the 2D overlay's pass, loading the resolved surface. What it
    /// costs over drawing into the world's pass is what decides whether the two-pass frame
    /// stays (`render3d.md` §7).
    pub const render_overlay = "render.overlay";
    /// Handing the command buffer to the queue.
    pub const render_submit = "render.submit";
    /// Scheduling the present and closing the frame.
    pub const render_present = "render.present";
};

/// Phantom tag for `MemoryHandle` (I1).
pub const Memories = opaque {};

/// A registered counter: one thread's, or one several threads allocate through.
const Counter = union(enum) {
    single: *core.mem.Counted,
    shared: *core.mem.SharedCounted,
};

/// A registered memory counter.
pub const MemoryHandle = core.Handle(Memories);

/// One counter, as a reader sees it.
///
/// A **snapshot**, not a pointer into the registry: what crosses this boundary is a value,
/// because at M7 the same answer crosses a C ABI and a borrow into engine storage is what
/// I1 exists to refuse. Cheap enough that copying it is not worth thinking about.
pub const MemoryReport = struct {
    handle: MemoryHandle,
    name: []const u8,
    live_bytes: usize,
    peak_bytes: usize,
    allocations: u64,
    frees: u64,
    failures: u64,
};

/// One fixed simulation step.
pub const Step = struct {
    /// Monotonically increasing from 1. Simulation time is this integer, never a float.
    tick: u64,
    /// Exact length of one step.
    delta: core.time.Duration,
    /// **The frame's input, frozen.** Every step in a frame sees this same value, rather
    /// than whatever the OS delivered between them — which is what makes a fixed
    /// timestep actually reproducible, and what makes replay possible later (I9).
    input: platform.InputSnapshot,
    /// Total simulation time at the end of this step.
    elapsed: core.time.Duration,
    /// **The actions as this tick sees them** (`docs/design/input.md` §7): an edge or a delta
    /// reaches exactly one step, the first after it happened, whatever the frame rate; later
    /// steps in the frame see held state only. Borrowed until the next `nextStep`.
    actions: *const input.Frame,
    /// The raw snapshot by the same rule: key, button and pad edges kept until a step takes
    /// them, motion and wheel summed across frames that ran no step. `input` above stays the
    /// frame's snapshot, unchanged. Borrowed until the next `nextStep`.
    tick_input: *const platform.InputSnapshot,
};

/// The engine, parameterised by its platform backend.
///
/// Generic over **both** ports, so that `app`'s own tests always run against the null
/// platform's synthetic clock and the null RHI's validating device, whatever backend the
/// build selected. The frame loop is precisely the thing that has to be tested
/// deterministically: a test against SDL would be measuring the machine, and a test against
/// Metal would be measuring the GPU. It also keeps `app` honest — nothing here may depend on
/// a particular backend, because neither type is fixed until instantiation.
///
/// Games and tools want `app.Engine`, which is this with the selected backends.
/// Timer periods between the stamp checks a watched engine makes anyway: five seconds at the
/// default thirty frames and 60 Hz.
const backstop_periods = 10;

pub fn EngineOf(comptime P: type, comptime G: type) type {
    return struct {
        const Self = @This();

        gpa: Allocator,
        /// Memory whose lifetime is exactly one frame. Reset, never freed piecewise.
        frame_arena: core.Arena,

        // Subsystems, in initialisation order. Teardown is strictly the reverse.
        os: *platform.Os,
        workers: *platform.Workers,
        background: *platform.Background,
        platform: *P,
        gpu: *G,

        window: platform.WindowHandle,

        stepper: core.time.FixedStepper,
        step_delta: core.time.Duration,
        /// The clock reading taken at creation, and the origin a log line's elapsed time is
        /// measured from. **Presentation only**, like `frame_delta`.
        started: core.time.Instant,
        previous: core.time.Instant,
        /// Wall-clock time the previous frame took. **Presentation only** — see
        /// `frameDelta`.
        frame_delta: core.time.Duration,

        /// This frame's events, drained from the platform so that engine-level handling
        /// does not depend on the caller draining them.
        events: std.ArrayList(platform.Event),
        event_cursor: usize,

        input: platform.InputSnapshot,
        frame_index: u64,
        frames_in_flight: u32,
        quit: bool,

        // -- content -----------------------------------------------------------------

        /// Default base for packages whose `ContentPackage.base_dir` is null. Owned.
        content_dir: []u8,
        /// The load order, **owned**, because a reload has to read it again long after the
        /// caller's `Config` has gone.
        content: []ContentPackage,
        /// What each package's file looked like when it was loaded. Same order as
        /// `content`.
        package_stamps: std.ArrayList(asset.Registry.Stamp),
        /// One watch per distinct package base when hot reload could have one for each:
        /// then a change is noticed by the system's word rather than by the clock.
        watches: std.ArrayList(platform.watch.Watch) = .empty,
        /// Bumped whenever content changes under the program. **The one signal a game
        /// needs**: anything it derived from content — a string borrowed from a package's
        /// bytes, a `Region` cut from a texture — is derived again when this moves.
        content_generation: u64,
        hot_reload: bool,
        hot_reload_frames: u32,
        asset_pump: asset.PumpBudget,
        /// What the last frame's `assets.pump` did, for the overlay's profiler.
        last_pump: asset.PumpStats = .{},
        max_package_bytes: usize,
        /// The compiled bytes of every loaded package, kept alive because the store reads
        /// records **in place** out of them rather than copying (`content-schemas.md`
        /// §5.3). Freeing one would leave the store pointing at nothing.
        package_bytes: std.ArrayList([]u8),
        /// Named allocators someone asked to be reported, in registration order.
        ///
        /// **Runtime-populated, and that is I6 rather than convenience.** There is no
        /// global allocator in Foundry, so there is no global to enumerate — the owner of
        /// an allocator is the only one who can answer for it, and this is where they say
        /// so. The engine's own is registered by whoever built the engine, because the
        /// engine does not own the allocator it was handed; a game registers its
        /// renderer's and its world's through the same call a mod will use at M7.
        ///
        /// Each entry is **borrowed**: a counter must outlive its registration, or be
        /// unregistered first. Every current caller keeps one for the process's life.
        memories: core.HandlePool(Memories, Counter),
        /// What background tasks allocate through (`taskAllocator`), counted on top of `gpa`.
        /// Not in the memory report unless a game registers it, as with any other counter.
        task_memory: core.mem.SharedCounted,

        /// Per-frame timing, or `.off`. **The engine's spans are the frame's skeleton**;
        /// everything inside `simulate` is the game's, opened through `beginScope`.
        ///
        /// It lives here rather than being handed downward, and that is the decision
        /// rather than the convenience: `scene` and `physics2d` have no `platform`
        /// dependency and therefore cannot read a clock, which is what makes I9's fourth
        /// rule structural. A recorder carrying a clock, passed down so each subsystem
        /// could time itself, would be a clock inside `scene` with a polite interface
        /// (`debug-overlay.md` §4.1).
        profile: core.profile.Recorder,

        /// Every record type the engine and its content know about, registered at runtime
        /// through the same call a mod's `@schema` uses (I6).
        schemas: data.Registry,
        /// The merged content of every loaded package, in load order.
        store: data.Store,
        /// Content id in, loaded asset out. **The game registers the loaders**: `app` has
        /// no `render2d` and no opinion about what a texture is, which is what keeps the
        /// capability pointing up while the dependency points down.
        assets: asset.Registry,

        // -- input -----------------------------------------------------------------------

        /// **What each action reads this frame** (`docs/design/input.md` §9), evaluated in the
        /// `input` span from the snapshot and the blocking set last frame. The game enables
        /// and disables contexts here; which are enabled is its state, kept across a reload.
        /// Borrows `input_map`.
        actions: input.Actions = undefined,
        input_enabled: bool,
        /// The content's map, before the player's overrides: what "Reset" returns to.
        input_base: input.Map = .empty,
        /// `input_base` with the overrides applied: what `actions` reads.
        input_map: input.Map = .empty,
        tick_view: input.TickView = .empty,
        input_blocked: input.Blocked = .{},
        /// The player's overrides, from `bindings_file`.
        input_overrides: input.Overrides = .empty,
        /// The bindings file as read or last written: what a save merges against. Owned.
        bindings_file: input_bindings.Contents,
        bindings_store: ?input_bindings.Store = null,

        // -- strings ---------------------------------------------------------------------

        /// Every language and string table in `store`, and the chain the preference chooses
        /// (`docs/design/localization.md` §3.3). Built again with each content generation, since
        /// it borrows the store's packages. Presentation only (I9): nothing in a step reads it.
        string_set: locale.Strings = .empty,
        /// The preference: a tag, or empty for the system's. Kept as set even when nothing
        /// installed matches it, so removing a mod and adding it back brings its language back.
        locale_pref: [platform.locales.max_tag_len]u8 = undefined,
        locale_pref_len: u8 = 0,
        /// Moves whenever the words may differ: a language chosen, or content changed.
        string_generation: u64 = 1,
        bindings_problem: ?input_bindings.Problem = null,

        pub fn init(gpa: Allocator, config: Config) InitError!*Self {
            log_sink.setLevel(config.log_level);
            log_sink.setCaptureLevel(config.log_capture);

            const timestep: core.time.Timestep = .fromHz(config.tick_rate_hz);

            // Initialisation order is dependency order. `os` first: it is what a future
            // subsystem would read its configuration through, and it depends on nothing.
            const os = try platform.Os.init(gpa, .{
                .env = config.env,
                .app_name = config.app_name,
            });
            errdefer os.deinit();

            // After `os`, whose I/O instance its threads wait on, and before anything that might
            // be handed its jobs.
            const workers = try os.startWorkers(gpa, .{
                .count = config.workers orelse platform.workers.defaultCount(),
            });
            errdefer workers.deinit();
            log.debug("worker pool: {d} thread(s) besides the caller", .{workers.threadCount()});

            // Beside the frame's pool, never inside it: a frame's join must not wait behind a
            // decode (ADR-0061).
            const background = try os.startBackground(gpa, .{
                .count = config.background_workers orelse platform.background.defaultCount(),
            });
            errdefer background.deinit();
            log.debug("background pool: {d} thread(s)", .{background.threadCount()});

            const plat = try P.init(gpa, .{});
            errdefer plat.deinit();
            plat.setCapturedMotion(config.captured_motion);

            var window: platform.WindowHandle = .none;
            if (!config.headless) {
                window = try plat.openWindow(config.window);
            }

            // The one place `platform` and `rhi` meet: an opaque tagged surface handle
            // crosses, and neither module learns what the other's library is (ADR-0002,
            // ADR-0003). `rhi` comes up after `platform` because it consumes that handle,
            // and goes down before it for the same reason.
            const surface: platform.NativeSurfaceHandle = if (window.isNone())
                .none
            else
                plat.nativeSurface(window) orelse .none;
            const surface_size = if (plat.windowInfo(window)) |info|
                rhi.Extent2D{ .width = info.pixel_size.width, .height = info.pixel_size.height }
            else
                rhi.Extent2D{ .width = config.window.logical_width, .height = config.window.logical_height };

            const gpu = try G.init(gpa, .{
                .label = "engine",
                .surface = surface,
                .surface_size = surface_size,
                .frames_in_flight = config.frames_in_flight,
            });
            errdefer gpu.deinit();

            var profile: core.profile.Recorder = if (config.profiler)
                try .init(gpa, config.profiler_options)
            else
                .off;
            errdefer profile.deinit(gpa);

            // Resolved before anything owns it. Per-package bases are copied and kept
            // beside their relative locations below; content can never supply one.
            const content_dir = try contentDirOf(gpa, os, config.content_dir);
            const content = dupePackages(gpa, config.content) catch |err| {
                gpa.free(content_dir);
                return err;
            };
            // Handed over explicitly rather than guarded by an `errdefer`: from the
            // assignment below, `deinitOwned` is their only owner, and an `errdefer` here
            // would make it two.
            const self = gpa.create(Self) catch |err| {
                freePackages(gpa, content);
                gpa.free(content);
                gpa.free(content_dir);
                return err;
            };
            errdefer gpa.destroy(self);
            // Read once, now: the first frame's delta is the time spent getting to it rather
            // than everything since the process started, and log lines measure from it.
            const started = plat.now();
            self.* = .{
                .gpa = gpa,
                .frame_arena = .init(gpa),
                .os = os,
                .workers = workers,
                .background = background,
                .platform = plat,
                .gpu = gpu,
                .window = window,
                .stepper = .init(timestep),
                .step_delta = timestep.elapsedAt(1),
                .frame_delta = .zero,
                .started = started,
                .previous = started,
                .events = .empty,
                .event_cursor = 0,
                .input = .{},
                .frame_index = 0,
                .frames_in_flight = config.frames_in_flight,
                .quit = false,
                .content_dir = content_dir,
                .content = content,
                .package_stamps = .empty,
                .content_generation = 1,
                .hot_reload = config.hot_reload,
                .hot_reload_frames = @max(config.hot_reload_frames, 1),
                .asset_pump = config.asset_pump,
                .max_package_bytes = config.max_package_bytes,
                .package_bytes = .empty,
                .memories = .empty,
                .task_memory = .init("background", gpa),
                .profile = profile,
                .schemas = .init(gpa, .default),
                .store = .init(gpa, .default),
                // Assigned below: it borrows `&self.store`, which has no address until
                // the struct is in its final home.
                .assets = undefined,
                .input_enabled = config.input.enabled,
                .bindings_file = .init(gpa),
            };
            // From here the struct owns the recorder, so the `errdefer` above must not
            // free it a second time. Disarmed by emptying the local — the same handover
            // `content_dir` and `content` make by not being guarded at all.
            profile = .off;
            self.assets = .init(gpa, os, &self.store, .{});
            // Requests decode on the background pool, through `gpa`, which their payloads are
            // unloaded with (thread-safe whenever there are background workers).
            self.assets.useTasks(self.background.tasks());
            // The one asset kind the engine can load without help from above. A texture
            // needs a renderer and therefore has to be registered by whoever has one (I6);
            // a tile grid is `[]u16` and needs nothing, and registering it here is the same
            // decision as registering its schemas — a game that can compile a map should
            // not then find it cannot load one.
            self.assets.registerLoader(gpa, asset.tilegridLoader()) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // The registry is one line old and has nothing in it.
                error.LoaderExists => unreachable,
            };
            // A font, likewise, is decoded values and needs no device: the renderer
            // rasterizes from the payload (`text.md` §3).
            self.assets.registerLoader(gpa, asset.font.fontLoader()) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.LoaderExists => unreachable,
            };
            self.stepper.max_steps_per_frame = config.max_steps_per_frame;

            // From here what the engine logs — loading content, coming up — carries frame 0 at
            // its origin. A line before this has no time, which is the truth: nothing had been
            // observed (`log_sink.Stamp`).
            log_sink.setStamp(.{ .frame = 0, .elapsed = .zero });

            errdefer self.deinitOwned();
            // Borrows `input_map`, which has an address only now. Empty until content loads.
            self.actions = .init(&self.input_map);
            // Before content, whose map is built with the player's overrides applied.
            if (config.input.enabled) try self.openBindings(config.input.persist_bindings);
            // Before content, whose load chooses the language.
            self.keepLocale(config.locale) catch log.warn("the configured locale is not a language tag; following the system's", .{});
            try self.loadContent();
            if (config.hot_reload) self.startWatching();

            log.info("engine up: {d}Hz simulation, {s}, rhi backend '{t}', {d} frames in flight", .{
                config.tick_rate_hz,
                if (config.headless) "headless" else "windowed",
                rhi.backend,
                config.frames_in_flight,
            });
            return self;
        }

        /// Tears down in strictly reverse order of initialisation.
        ///
        /// Explicit rather than a registry of callbacks. At two subsystems a registry is
        /// machinery guarding nothing; at perhaps six it becomes the right answer, and
        /// that is also when the ordering stops being obvious by inspection.
        pub fn deinit(self: *Self) void {
            const gpa = self.gpa;

            self.deinitOwned();
            self.gpu.deinit();
            self.platform.deinit();
            // After everything the engine owns, the registry among them, which may have had
            // background work in flight; it runs whatever is still queued before it stops.
            self.background.deinit();
            self.workers.deinit();
            self.os.deinit();
            gpa.destroy(self);
        }

        /// The engine's worker pool, as the capability to hand whatever splits work.
        ///
        /// The engine owns no world and no renderer (ADR-0026), so the game passes this to the
        /// ones it owns. Like an allocator, it must not outlive the engine.
        ///
        /// Design: `docs/design/jobs-and-threading.md` §4.
        pub fn jobs(self: *Self) core.Jobs {
            return self.workers.jobs();
        }

        /// The engine's background pool, as the capability to hand whatever starts work that
        /// outlives a frame. As with `jobs`, the game hands it to what it owns, and it must not
        /// outlive the engine.
        ///
        /// Design: `docs/design/background.md` §4.
        pub fn tasks(self: *Self) core.Tasks {
            return self.background.tasks();
        }

        /// The allocator background tasks use, and the finishes that free what they made. Safe
        /// from any thread, given a thread-safe `gpa` (`Config.background_workers`).
        pub fn taskAllocator(self: *Self) Allocator {
            return self.task_memory.allocator();
        }

        /// Its counter, for a game that wants it in the memory report (`registerSharedMemory`).
        pub fn taskMemory(self: *Self) *core.mem.SharedCounted {
            return &self.task_memory;
        }

        /// Everything the engine struct itself owns, in reverse order of construction.
        ///
        /// Separate from `deinit` because a failed `init` has to undo exactly this much and
        /// no more: the subsystems below have their own `errdefer`s already.
        ///
        /// **The asset registry goes first, and its loaders must still be alive.** It
        /// unloads through them, and a game whose renderer is about to go should have
        /// called `assets.unregisterLoader` before tearing it down — which hands everything
        /// back while there is still something to hand it to.
        fn deinitOwned(self: *Self) void {
            const gpa = self.gpa;

            self.memories.deinit(gpa);
            self.input_map.deinit(gpa);
            self.input_base.deinit(gpa);
            self.input_overrides.deinit(gpa);
            self.string_set.deinit(gpa);
            self.bindings_file.deinit();
            if (self.bindings_store) |*store| store.deinit(gpa);
            self.profile.deinit(gpa);
            self.assets.deinit(gpa);
            self.store.deinit(gpa);
            self.schemas.deinit(gpa);
            for (self.package_bytes.items) |bytes| gpa.free(bytes);
            self.package_bytes.deinit(gpa);
            self.package_stamps.deinit(gpa);
            for (self.watches.items) |*w| w.deinit();
            self.watches.deinit(gpa);
            freePackages(gpa, self.content);
            gpa.free(self.content);
            gpa.free(self.content_dir);
            self.events.deinit(gpa);
            self.frame_arena.deinit();
        }

        // -- content -------------------------------------------------------------------

        /// A complete set of content, built to one side before anything replaces what is
        /// running.
        ///
        /// **This shape is `assets.md` §6's rule 2.** A reload compiles and validates the
        /// new state in full, and only a complete one is ever swapped in — so a package
        /// mid-save, or a schema edited without a version bump, leaves the running program
        /// with the last thing that worked and a line saying why.
        const Loaded = struct {
            schemas: data.Registry,
            store: data.Store,
            bytes: std.ArrayList([]u8),
            stamps: std.ArrayList(asset.Registry.Stamp),
            /// The new content's actions, and those with the player's overrides applied. Built
            /// here, so a reload that cannot build them is a reload that does not happen.
            input_base: input.Map = .empty,
            input_map: input.Map = .empty,
            /// The new content's languages and tables, with no language chosen yet.
            strings: locale.Strings = .empty,

            fn deinit(self: *Loaded, gpa: Allocator) void {
                self.strings.deinit(gpa);
                self.input_map.deinit(gpa);
                self.input_base.deinit(gpa);
                self.store.deinit(gpa);
                self.schemas.deinit(gpa);
                for (self.bytes.items) |b| gpa.free(b);
                self.bytes.deinit(gpa);
                self.stamps.deinit(gpa);
            }
        };

        /// Loads every configured package, in the order given.
        ///
        /// **This is I3, and it is deliberately unremarkable code.** The engine's own
        /// package goes through `store.add` exactly as a mod's does — same reader, same
        /// validation, same merge — because the only durable way to know the mod path works
        /// is to be on it ourselves.
        fn loadContent(self: *Self) InitError!void {
            var loaded = try self.readAll();
            self.adopt(&loaded);

            if (self.content.len == 0) return;
            log.info("content: {d} package(s), {d} record(s)", .{
                self.store.packageCount(),
                self.store.count(),
            });
        }

        fn readAll(self: *Self) InitError!Loaded {
            const gpa = self.gpa;

            var out: Loaded = .{
                .schemas = .init(gpa, .default),
                .store = .init(gpa, .default),
                .bytes = .empty,
                .stamps = .empty,
            };
            errdefer out.deinit(gpa);

            // The record types the engine can load, before any package that uses them. A
            // package carrying its own copy of one is checked against these rather than
            // trusted (`content-schemas.md` §3).
            asset.schemas.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own asset schemas were refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // The tilemap record types, for the same reason: an author describing a map must
            // not have to declare an engine-owned record type themselves.
            asset.tilemap.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own tilemap schemas were refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:ui_theme`, beside `foundry:texture` as ADR-0041 places it: a game's look
            // is content, so its record type is the engine's to declare.
            asset.ui_theme.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own ui theme schema was refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:ui_layout` (ADR-0096): where a screen's widgets go is content too.
            asset.ui_layout.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own ui layout schema was refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:particle_emitter` (ADR-0064): an effect is content, so its record type
            // is the engine's to declare.
            asset.particle_emitter.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own particle emitter schema was refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:music_playlist` and `foundry:music_stinger` (ADR-0066): a soundtrack is
            // content, so its record types are the engine's to declare.
            asset.music.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own music schemas were refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:audio_bus`, the effects and `foundry:audio_attenuation` (ADR-0067,
            // ADR-0068): a game's mix is content, so its record types are the engine's.
            asset.mix.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own mixing schemas were refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:nav_mesh` (ADR-0069): a navigation mesh's recipe is content, so its
            // record type is the engine's to declare.
            asset.nav_mesh.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own navigation mesh schema was refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:animation_set` (ADR-0071): what a clip means is content too.
            asset.animation_set.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own animation set schema was refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:input_action` and `foundry:input_context` (ADR-0087): what a player can
            // do is content, so its record types are the engine's to declare.
            input.schemas.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own input schemas were refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };
            // `foundry:locale` and `foundry:string_table` (ADR-0099): languages and their words
            // are content, and package zero ships two languages.
            locale.schemas.registerAll(gpa, &out.schemas) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.warn("the engine's own locale schemas were refused: {t}", .{err});
                    return error.ContentUnavailable;
                },
            };

            var diags: data.Diagnostics = .init(gpa, .default);
            defer diags.deinit(gpa);

            for (self.content) |pkg| {
                self.readPackage(&out, pkg, &diags) catch |err| {
                    reportContent(&diags);
                    return err;
                };
            }
            reportContent(&diags);

            if (self.input_enabled) {
                out.input_base = try input.Map.build(gpa, &out.store);
                out.input_map = try out.input_base.apply(gpa, &self.input_overrides);
            }
            out.strings = try locale.Strings.build(gpa, &out.store);
            for (out.strings.warnings) |w| {
                const name = if (out.store.lookup(w.record)) |r| r.name else "?";
                if (w.message) |m| {
                    log.warn("strings: '{s}' {s} (message {d})", .{ name, locale.strings.describe(w.problem), m });
                } else log.warn("strings: '{s}' {s}", .{ name, locale.strings.describe(w.problem) });
            }
            if (out.strings.warnings_dropped > 0) log.warn("strings: {d} more problem(s) not listed", .{out.strings.warnings_dropped});
            return out;
        }

        fn readPackage(
            self: *Self,
            into: *Loaded,
            pkg: ContentPackage,
            diags: *data.Diagnostics,
        ) InitError!void {
            const gpa = self.gpa;

            const base = self.packageBase(pkg);

            // Read and stamp one opened object, through the same confined path walk asset
            // sources use. A user package cannot replace discovery's ordinary file with
            // a symlink and make loading escape the root the host granted.
            //
            // Reported at `warn` and returned as an error, which is the convention the
            // asset registry already follows: the returned error is the signal and the log
            // line is the context. It is also what keeps these paths testable — the test
            // runner counts an `err`-level log as a failed test, so a failure nothing can
            // exercise is a failure nothing checks.
            const read = self.os.readFileConfined(gpa, base, pkg.file, self.max_package_bytes) catch |err| {
                log.warn("content package '{s}/{s}' could not be read: {t}", .{ base, pkg.file, err });
                return error.ContentUnavailable;
            };
            // Appended before the store can borrow it, so exactly one thing frees it.
            into.bytes.append(gpa, read.bytes) catch |err| {
                gpa.free(read.bytes);
                return err;
            };
            try into.stamps.append(gpa, .{ .modified_ns = read.info.modified_ns, .size = read.info.size });

            _ = into.store.add(gpa, pkg.file, read.bytes, &into.schemas, diags) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.PackageRejected => {
                    log.warn("content package '{s}' was refused", .{pkg.file});
                    return error.ContentUnavailable;
                },
            };
        }

        /// Puts a complete `Loaded` in place of what is running, and mounts it.
        ///
        /// The old set goes only once the new one exists, and the swap itself cannot fail.
        /// Mounting is after, because a root is keyed by a handle into *this* store and a
        /// handle from the old one means nothing to the new.
        fn adopt(self: *Self, loaded: *Loaded) void {
            const gpa = self.gpa;

            self.assets.clearMounts();
            self.store.deinit(gpa);
            self.schemas.deinit(gpa);
            for (self.package_bytes.items) |b| gpa.free(b);
            self.package_bytes.deinit(gpa);
            self.package_stamps.deinit(gpa);

            self.schemas = loaded.schemas;
            self.store = loaded.store;
            self.package_bytes = loaded.bytes;
            self.package_stamps = loaded.stamps;
            // In place, so `actions`' borrow keeps its address; `setMap` carries each surviving
            // action's held state by content ID, so a reload invents no press and loses no
            // release.
            self.input_base.deinit(gpa);
            self.input_base = loaded.input_base;
            var old_map = self.input_map;
            self.input_map = loaded.input_map;
            self.actions.setMap(&self.input_map);
            old_map.deinit(gpa);
            // The preference is chosen again against what the new content installs.
            self.string_set.deinit(gpa);
            self.string_set = loaded.strings;
            loaded.* = undefined;
            self.applyLocale();

            const order = self.store.loadOrder();
            std.debug.assert(order.len == self.content.len);
            for (order, self.content) |handle, pkg| {
                const root = joinUnder(gpa, self.packageBase(pkg), pkg.root) catch continue;
                defer gpa.free(root);
                self.assets.mount(gpa, handle, root) catch {
                    log.warn("package '{s}' could not be mounted; its assets will not load", .{pkg.root});
                };
            }
            self.content_generation +%= 1;
        }

        // -- hot reload ---------------------------------------------------------------

        /// Moves whenever content has changed under the program.
        ///
        /// **The one signal a game needs.** A handle follows a reload on its own; anything
        /// *derived* from content does not — a string borrowed from a package's bytes, a
        /// region cut from a texture, a value copied into a struct. Compare this to what you
        /// saw last frame and derive again when it differs.
        pub fn contentGeneration(self: *const Self) u64 {
            return self.content_generation;
        }

        /// The packages loaded now, in load order, as a save records them (`saves.md` §8):
        /// content ID, spelling, version, and whether the package's manifest names a native
        /// library. Never a path. A host hands it to `scene`'s save and compares a load's
        /// set against it.
        ///
        /// Allocated in `gpa`, which the caller frees; the spellings borrow the packages'
        /// bytes, so the list is good until the next content reload.
        pub fn packageSet(self: *const Self, gpa: Allocator) Allocator.Error![]data.package_set.Package {
            const order = self.store.loadOrder();
            const out = try gpa.alloc(data.package_set.Package, order.len);
            for (out, order) |*p, handle| {
                const loaded = self.store.package(handle).?;
                p.* = .{
                    .id = loaded.id,
                    .name = loaded.name,
                    .version = loaded.version,
                    .native = namesNativeLibrary(loaded.reader),
                };
            }
            return out;
        }

        /// What a mod may learn about this program (ADR-0108), for a host to lend to `abi`.
        /// `application` is the game's own package; null when it is not loaded.
        pub fn hostInfo(self: *Self, application: core.ContentId) ?host_info.HostInfo {
            for (self.store.loadOrder()) |handle| {
                const loaded = self.store.package(handle).?;
                if (!loaded.id.eql(application)) continue;
                return .{
                    .application = loaded.id,
                    .application_version = loaded.version,
                    .renderer = host_info.renderer,
                    .has_window = self.windowInfo() != null,
                };
            }
            return null;
        }

        /// Re-reads every package and every loaded asset, now.
        ///
        /// Public because a game may have a better trigger than a timer — a key, an editor
        /// telling it something changed — and because the watcher is only a convenience
        /// over this.
        ///
        /// **Never fails.** A reload that cannot complete leaves everything as it was, says
        /// so, and does not move the generation.
        pub fn reloadContent(self: *Self) void {
            const gpa = self.gpa;

            var loaded = self.readAll() catch |err| {
                log.warn("content reload failed ({t}); keeping what is loaded", .{err});
                return;
            };
            // Records in flight are borrowed from the store `adopt` is about to free (§6.3).
            // Held entries start again at the next pump, against the new one.
            self.assets.quiesce();
            self.adopt(&loaded);

            // Records may now name different files, different sampler settings, or a
            // different record type, and none of that shows as a changed source file.
            const reloaded = self.assets.reloadAll(gpa);
            log.info("content reloaded: {d} package(s), {d} record(s), {d} asset(s)", .{
                self.store.packageCount(),
                self.store.count(),
                reloaded,
            });
        }

        /// Whether hot reload hears of changes from the system rather than by the clock.
        pub fn watchingContent(self: *const Self) bool {
            return self.watches.items.len != 0;
        }

        /// A watch on every distinct package base, which holds the packages and the assets
        /// mounted under them. All or none: a base that cannot be watched leaves hot reload
        /// on the clock, which is a normal answer (`platform.watch`).
        fn startWatching(self: *Self) void {
            for (self.content, 0..) |pkg, i| {
                const base = self.packageBase(pkg);
                const seen = for (self.content[0..i]) |earlier| {
                    if (std.mem.eql(u8, self.packageBase(earlier), base)) break true;
                } else false;
                if (seen) continue;
                const w = platform.watch.Watch.init(self.gpa, self.os, base) catch |err| {
                    log.info("hot reload: '{s}' cannot be watched ({t}); checking every {d} frames", .{ base, err, self.hot_reload_frames });
                    for (self.watches.items) |*started| started.deinit();
                    self.watches.clearRetainingCapacity();
                    return;
                };
                self.watches.append(self.gpa, w) catch {
                    var lost = w;
                    lost.deinit();
                    for (self.watches.items) |*started| started.deinit();
                    self.watches.clearRetainingCapacity();
                    return;
                };
            }
            log.info("hot reload: watching {d} content directory(ies)", .{self.watches.items.len});
        }

        /// Whether the stamps are worth comparing this frame. With watches: when one says
        /// something changed, and on a slow backstop for what a watch can miss (an overflowed
        /// queue, a file replaced between two rebuilds). Without: on the clock.
        fn contentDue(self: *Self) bool {
            if (self.watches.items.len == 0) return self.frame_index % self.hot_reload_frames == 0;
            var any = false;
            // Every watch drained, so one change is never reported over two frames.
            for (self.watches.items) |*w| any = w.changed() or any;
            return any or self.frame_index % (@as(u64, self.hot_reload_frames) * backstop_periods) == 0;
        }

        /// One watcher pass. **Packages first, then assets**, which is the documented order
        /// §6's third rule asks for: reloading a package reloads its assets anyway, so
        /// doing it the other way round would load some of them twice.
        fn pollContent(self: *Self) void {
            for (self.content, self.package_stamps.items) |pkg, stamp| {
                const now: asset.Registry.Stamp = if (self.os.statFileConfined(self.packageBase(pkg), pkg.file)) |info|
                    .{ .modified_ns = info.modified_ns, .size = info.size }
                else |_|
                    .{};
                if (now.eql(stamp)) continue;

                log.info("'{s}' changed on disk", .{pkg.file});
                self.reloadContent();
                return;
            }

            if (self.assets.reloadChanged(self.gpa) > 0) self.content_generation +%= 1;
        }

        /// Puts whatever the content pipeline had to say into the log, and clears it.
        ///
        /// One line each rather than the caret-and-source rendering `fpack` prints: a
        /// running game's log is a stream of lines, and the tool that can show a caret is
        /// the one whose job it is. The diagnostic's own severity is in the text, where a
        /// reader can see it.
        ///
        /// **Nothing here logs at `err`, and the rule behind that is worth stating once:**
        /// `log.err` is for a failure the program has no other way to report. These have
        /// one — the reload does not happen, or `init` returns `ContentUnavailable` — so
        /// the log line is context rather than the report. The practical consequence is
        /// that these paths stay testable, because the test runner counts an `err`-level
        /// log as a failed test.
        fn reportContent(diags: *data.Diagnostics) void {
            for (diags.items.items) |d| {
                switch (d.severity) {
                    .err, .warning => log.warn("content: {s}: {f}: {s}", .{
                        d.severity.text(), d.location, d.message,
                    }),
                    .note => log.info("content: {f}: {s}", .{ d.location, d.message }),
                }
            }
            if (diags.suppressed > 0) {
                log.warn("content: {d} further diagnostic(s) not shown", .{diags.suppressed});
            }
            diags.items.clearRetainingCapacity();
            diags.suppressed = 0;
        }

        fn packageBase(self: *const Self, pkg: ContentPackage) []const u8 {
            return pkg.base_dir orelse self.content_dir;
        }

        /// Joins a configured name onto its host-supplied base.
        ///
        /// `joinPath`'s wider error set collapses here: out of memory is out of memory, and
        /// everything else means the configured location is unusable, which is the same
        /// answer as a package that will not open.
        fn joinUnder(gpa: Allocator, dir: []const u8, name: []const u8) InitError![]u8 {
            return platform.os.joinPath(gpa, &.{ dir, name }) catch |err| switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => {
                    log.warn("content location '{s}/{s}' is not a usable path", .{ dir, name });
                    return error.ContentUnavailable;
                },
            };
        }

        /// Copies a load order the caller owns into one the engine owns.
        fn dupePackages(gpa: Allocator, from: []const ContentPackage) InitError![]ContentPackage {
            const out = try gpa.alloc(ContentPackage, from.len);
            // Last to be freed: the packages in it are read to free them.
            errdefer gpa.free(out);
            var made: usize = 0;
            errdefer freePackages(gpa, out[0..made]);
            for (from, out) |src, *dst| {
                if (!platform.os.isSafeRelativePath(src.file) or !platform.os.isSafeRelativePath(src.root)) {
                    log.warn("content package locations must stay beneath their base: file '{s}', root '{s}'", .{ src.file, src.root });
                    return error.ContentUnavailable;
                }
                dst.* = try dupePackage(gpa, src);
                made += 1;
            }
            return out;
        }

        fn dupePackage(gpa: Allocator, src: ContentPackage) Allocator.Error!ContentPackage {
            const base = if (src.base_dir) |value| try gpa.dupe(u8, value) else null;
            errdefer if (base) |value| gpa.free(value);
            const file = try gpa.dupe(u8, src.file);
            errdefer gpa.free(file);
            const root = try gpa.dupe(u8, src.root);
            return .{ .base_dir = base, .file = file, .root = root };
        }

        fn freePackages(gpa: Allocator, packages: []const ContentPackage) void {
            for (packages) |pkg| {
                if (pkg.base_dir) |base| gpa.free(base);
                gpa.free(pkg.file);
                gpa.free(pkg.root);
            }
        }

        /// Where content lives: what the caller said, or `../content` beside the executable.
        ///
        /// Beside the executable rather than beside the working directory, because a game
        /// is launched from anywhere and its content is part of its installation. `zig
        /// build` installs to exactly this shape.

        // -- the frame -------------------------------------------------------------

        /// Pumps the OS, captures input, and advances simulation time.
        ///
        /// Everything that reads the outside world happens here, once, at one known point
        /// in the frame. That is what lets the rest of the frame be a pure function of
        /// values.
        pub fn beginFrame(self: *Self) void {
            // **Clock readings are shared, not repeated**, and this is the same argument
            // `frameDelta` already makes: a second read of the same moment gives a second,
            // slightly different answer. (The null backend's synthetic clock no longer
            // advances per reading — a frame's time passes at `pumpEvents` — so a reading
            // here cannot change a headless frame's steps; that is tested below.)
            // Stamped before anything can log, so every line this frame produces carries the
            // frame it belongs to — what lines a log line up against a profiler span — and the
            // latest time the engine has observed. **No reading is taken for it.** Until
            // `current` is read below, that is the profiler's reading when there is one and
            // otherwise the one the previous frame's input ended on (`hardening.md` §9).
            const profiling = self.profile.enabled();
            var mark: core.time.Instant = if (profiling) self.platform.now() else self.previous;
            log_sink.setStamp(.{ .frame = self.frame_index, .elapsed = mark.since(self.started) });
            if (profiling) self.profile.beginFrame(self.frame_index, mark);

            // **Before anything else in the frame** (`assets.md` §6, rule 1). A texture
            // replaced between two draws of one frame is a class of bug worth never having,
            // so the swap happens here, before events, before input, before simulation.
            //
            // Safe against the GPU for a reason worth naming: the RHI keeps a destroyed
            // texture's objects until the work that could use them has finished, so an unload
            // at the top of a frame does not free something in flight (`rhi.md` §3).
            if (self.hot_reload and self.contentDue()) {
                if (profiling) self.profile.open(span.content, mark);
                self.pollContent();
                if (profiling) {
                    mark = self.platform.now();
                    self.profile.close(mark);
                }
            }

            if (profiling) {
                self.profile.open(span.input, mark);
                self.profile.open(span.input_pump, mark);
            }
            self.platform.pumpEvents();

            // Drained into our own list rather than read straight through, so that
            // noticing a quit request does not depend on the caller bothering to drain
            // events. A game that ignores events entirely still exits when asked.
            self.events.clearRetainingCapacity();
            self.event_cursor = 0;
            while (self.platform.nextEvent()) |ev| {
                self.consider(ev);
                self.events.append(self.gpa, ev) catch {
                    log.err("dropped a frame event: out of memory", .{});
                    break;
                };
            }

            if (profiling) {
                const drained = self.platform.now();
                self.profile.close(drained);
                self.profile.open(span.input_actions, drained);
            }
            // After every event has been applied by the backend, so the snapshot is the
            // whole frame's input and not a prefix of it.
            self.input = self.platform.captureInput();
            // Right after it, inside `input`: a pure function of the snapshot, the enabled
            // contexts and the blocking the game set last frame (`input.md` §9). The tick view
            // is fed whether or not this frame runs a step.
            const frame = self.actions.evaluate(&self.input, .{ .blocked = self.input_blocked });
            self.tick_view.feed(frame, &self.input);

            const current = self.platform.now();
            if (profiling) {
                self.profile.close(current);
                self.profile.close(current);
            }
            // Once a frame, at this one point, before the caller takes a step: what background
            // work finishes on the main thread is presentation and never simulation, so it
            // happens before simulation reads anything (ADR-0061, decision 4).
            if (profiling) self.profile.open(span.assets_pump, current);
            const pumped = self.assets.pump(self.gpa, self.asset_pump);
            self.last_pump = pumped;
            // A background reload swapped a payload, which is a content change like any other.
            if (pumped.reloaded > 0) self.content_generation +%= 1;
            if (profiling) self.profile.close(self.platform.now());
            // The reading the delta is made of, so the rest of the frame — simulation,
            // rendering, whatever the game logs — carries this frame's time.
            log_sink.setStamp(.{ .frame = self.frame_index, .elapsed = current.since(self.started) });
            self.frame_delta = current.since(self.previous);
            self.stepper.advance(self.frame_delta);
            self.previous = current;
        }

        /// Engine-level event handling.
        ///
        /// Deliberately tiny. A quit request sets the flag, and the event is still passed
        /// on, because a game may want to ask "save first?" rather than exit. Input events
        /// are never intercepted: what looks like an obviously engine-level key today is
        /// a game's binding tomorrow.
        fn consider(self: *Self, ev: platform.Event) void {
            switch (ev) {
                .quit_requested => self.quit = true,
                .window_closed => |e| if (e.window.eql(self.window)) {
                    self.quit = true;
                },
                // The RHI is told explicitly rather than discovering it inside
                // `beginFrame`, because a resize invalidates textures the caller may hold
                // handles to — a fact the caller must be told (`rhi.md` §7).
                .window_resized => |e| if (e.window.eql(self.window)) {
                    self.gpu.resizeSurface(.{
                        .width = e.pixel_size.width,
                        .height = e.pixel_size.height,
                    }) catch |err| log.err("surface resize failed: {t}", .{err});
                },
                // The user's languages changed in the OS: chosen again on this frame, so a game
                // following the system's language follows it live.
                .locales_changed => self.applyLocale(),
                else => {},
            }
        }

        /// This frame's events, in the order the OS produced them.
        pub fn nextEvent(self: *Self) ?platform.Event {
            if (self.event_cursor >= self.events.items.len) return null;
            defer self.event_cursor += 1;
            return self.events.items[self.event_cursor];
        }

        /// Consumes one fixed simulation step if one is due.
        pub fn nextStep(self: *Self) ?Step {
            if (!self.stepper.next()) return null;
            const seen = self.tick_view.take();
            return .{
                .tick = self.stepper.tick,
                .delta = self.step_delta,
                .input = self.input,
                .elapsed = self.stepper.elapsed(),
                .actions = seen.actions,
                .tick_input = seen.input,
            };
        }

        // -- actions -------------------------------------------------------------------

        /// This frame's actions, for presentation and UI: every edge this frame had, whether
        /// or not a step ran. Simulation reads `Step.actions` instead.
        pub fn actionFrame(self: *const Self) *const input.Frame {
            return self.actions.current();
        }

        /// Hides the keyboard or the pointer from every action, from the next frame's
        /// evaluation on: what a game sets while its UI wants the keys (`input.md` §7). Kept
        /// until changed.
        pub fn setInputBlocked(self: *Self, blocked: input.Blocked) void {
            self.input_blocked = blocked;
        }

        /// What the public table publishes input from (`input.md` §10): borrows of the frame and
        /// tick views, the map, the enabled contexts and the overrides, each at the address it
        /// keeps for the engine's life, and the platform's key labels. A host keeps the answer
        /// where `abi`'s host can point at it; it never needs refreshing.
        pub fn inputSources(self: *Self) InputSources {
            return .{
                .frame = .{ .input = &self.input, .actions = self.actions.current() },
                .tick = .{ .input = &self.tick_view.taken_input, .actions = &self.tick_view.taken },
                .map = &self.input_map,
                .actions = &self.actions,
                .overrides = &self.input_overrides,
                .labels = .{ .ctx = self, .label = labelOf },
            };
        }

        fn labelOf(ctx: *anyopaque, key: platform.Key, buf: *[platform.key.label_capacity]u8) []const u8 {
            const self: *Self = @ptrCast(@alignCast(ctx));
            return self.platform.keyLabel(key, buf);
        }

        pub const SetLocaleError = error{
            /// Not empty, and not a BCP 47 tag's shape.
            InvalidLocale,
        };

        /// Makes `tag` the preferred language, or empty for the system's, and chooses again now
        /// (`docs/design/localization.md` §3.5): the next frame's words are the new language's,
        /// with no reload, and `stringGeneration` has moved so anything holding resolved words
        /// resolves them again. A tag nothing installed matches is kept, said once, and skipped:
        /// the system's list decides until content brings it back. `qps-ploc` chooses the
        /// pseudo-locale. An error changes nothing.
        pub fn setLocale(self: *Self, tag: []const u8) SetLocaleError!void {
            try self.keepLocale(tag);
            self.applyLocale();
        }

        /// Stores the preference without choosing: `init`'s, before there is content to choose
        /// from.
        fn keepLocale(self: *Self, tag: []const u8) SetLocaleError!void {
            if (tag.len > 0 and !locale.tag.valid(tag)) return error.InvalidLocale;
            @memcpy(self.locale_pref[0..tag.len], tag);
            self.locale_pref_len = @intCast(tag.len);
        }

        /// The preference as set: a tag, or empty for the system's.
        pub fn localePreference(self: *const Self) []const u8 {
            return self.locale_pref[0..self.locale_pref_len];
        }

        /// The language words are drawn in, or null for every domain's base (no match, or the
        /// pseudo-locale).
        pub fn chosenLocale(self: *const Self) ?*const locale.Locale {
            return self.string_set.chosen();
        }

        /// The fonts the chosen language names, after a theme's face (`localization.md` §7):
        /// what a host hands `Theme.useFallbacks` whenever the string generation moves. Empty
        /// when no language is chosen, or for the pseudo-locale, whose letters are Latin.
        /// Borrowed until the content generation moves.
        pub fn localeFonts(self: *const Self) []const core.ContentId {
            const chosen = self.string_set.chosen() orelse return &.{};
            return chosen.fonts();
        }

        /// Every installed language and table, for lookup and formatting, and the installed
        /// languages a menu lists (`strings().locales`, in tag order). Borrowed until the
        /// content generation moves. Mutable only because a lookup counts what it misses.
        pub fn strings(self: *Self) *locale.Strings {
            return &self.string_set;
        }

        /// Moves whenever the words may differ: a language chosen, the OS's list changed, or
        /// content reloaded. Compare it with what you saw last frame and resolve again.
        pub fn stringGeneration(self: *const Self) u64 {
            return self.string_generation;
        }

        /// Writes the message for `key` in `domain`, formatted for the chosen language
        /// (`locale.Strings.format`).
        pub fn formatString(self: *Self, writer: *std.Io.Writer, domain: locale.Domain, key: []const u8, args: []const locale.Arg) std.Io.Writer.Error!void {
            return self.string_set.format(writer, domain, key, args);
        }

        /// Chooses the language again: the preference first, then the OS's list, then each
        /// domain's base. Presentation only: no step reads the answer (I9).
        fn applyLocale(self: *Self) void {
            var os_tags: [platform.locales.max_preferred]platform.LocaleTag = undefined;
            const os_count = self.platform.preferredLocales(&os_tags);
            var wanted: [1 + platform.locales.max_preferred][]const u8 = undefined;
            var count: usize = 0;
            const pref = self.localePreference();
            if (pref.len > 0) {
                const alone = locale.Chain.negotiate(&self.string_set, &.{pref});
                if (alone.len == 0 and !alone.pseudo) {
                    log.warn("locale '{s}' is not installed; it is kept, and the system's languages are used", .{pref});
                } else {
                    wanted[0] = pref;
                    count = 1;
                }
            }
            for (os_tags[0..os_count]) |*t| {
                wanted[count] = t.slice();
                count += 1;
            }
            self.string_set.choose(.negotiate(&self.string_set, wanted[0..count]));
            self.string_generation +%= 1;
            // The OS's list, as `platform` read it: the proof that each platform's is read
            // (`localization.md` Step 8). Tags only, in the OS's order.
            var listed: [platform.locales.max_preferred * (platform.locales.max_tag_len + 2)]u8 = undefined;
            var list: std.Io.Writer = .fixed(&listed);
            for (os_tags[0..os_count], 0..) |*t, i| list.print("{s}{s}", .{ if (i == 0) "" else ", ", t.slice() }) catch break;
            const system = if (os_count == 0) "none" else list.buffered();
            if (self.string_set.chain.pseudo) {
                log.info("language: the pseudo-locale (the system's: {s})", .{system});
            } else if (self.string_set.chosen()) |l| {
                log.info("language: {s} (the system's: {s})", .{ l.tag, system });
            } else if (self.string_set.locales.len > 0) {
                log.info("language: each domain's base (the system's: {s})", .{system});
            }
        }

        /// The map `actions` reads: the content's actions with the player's overrides applied.
        pub fn inputMap(self: *const Self) *const input.Map {
            return &self.input_map;
        }

        /// The content's actions before the player's overrides: what a Controls screen's
        /// "Reset" shows.
        pub fn defaultInputMap(self: *const Self) *const input.Map {
            return &self.input_base;
        }

        /// The player's overrides in force, including those for actions the loaded content
        /// lacks, which the file keeps. A Controls screen copies this, changes it, and hands it
        /// to `saveBindings`.
        pub fn bindings(self: *const Self) *const input.Overrides {
            return &self.input_overrides;
        }

        /// Why the bindings file read as no overrides at start, or null.
        pub fn bindingsProblem(self: *const Self) ?input_bindings.Problem {
            return self.bindings_problem;
        }

        /// Makes `overrides` the player's bindings: writes `<user data>/bindings.fset`, merged
        /// by action with the file as it is now, and applies the result, so the next frame's
        /// evaluation uses it (ADR-0088). An action `overrides` omits that the loaded content
        /// lacks is not a reset: the file keeps it, as it keeps every action this process did
        /// not change. Held actions stay held across the change.
        ///
        /// The answer says what reached the disk; an error changes nothing.
        pub fn saveBindings(self: *Self, overrides: *const input.Overrides) SaveBindingsError!BindingsSaved {
            const gpa = self.gpa;
            var scratch: std.heap.ArenaAllocator = .init(gpa);
            defer scratch.deinit();
            const arena = scratch.allocator();
            const baseline = self.bindings_file.entries;

            const spelled = input_bindings.fromOverrides(arena, overrides, &self.store, baseline) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unnamed => return error.UnknownAction,
            };
            // An entry for an action the content lacks, which the caller did not mention, is
            // carried as it was, and so is unchanged against the baseline.
            var mine: std.ArrayList(input_bindings.Entry) = .empty;
            try mine.appendSlice(arena, spelled);
            for (baseline) |e| {
                if (self.input_base.find(e.id()) != null or overrides.get(e.id()) != null) continue;
                try mine.append(arena, e);
            }
            std.mem.sort(input_bindings.Entry, mine.items, {}, input_bindings.lessById);

            var outcome: BindingsSaved = .written;
            var next: input_bindings.Contents = written: {
                if (self.bindings_store) |*store| {
                    if (store.write(gpa, mine.items, baseline)) |contents| break :written contents else |err| {
                        outcome = switch (err) {
                            error.OutOfMemory => return error.OutOfMemory,
                            error.TooMany => return error.TooManyOverrides,
                            error.ReadOnly => .read_only,
                            error.OtherBuild, error.Refused => .kept,
                            error.WriteFailed => .write_failed,
                        };
                    }
                } else outcome = .read_only;
                // Not on disk: this run's set is the same merge over what it last had.
                var contents = input_bindings.Contents.init(gpa);
                errdefer contents.deinit();
                contents.entries = try input_bindings.merge(contents.arena.allocator(), baseline, mine.items, baseline);
                if (contents.entries.len > input_bindings.max_actions) return error.TooManyOverrides;
                break :written contents;
            };
            errdefer next.deinit();

            var next_overrides: input.Overrides = .empty;
            errdefer next_overrides.deinit(gpa);
            _ = try input_bindings.toOverrides(gpa, next.entries, &next_overrides);
            var next_map: input.Map = if (self.input_enabled) try self.input_base.apply(gpa, &next_overrides) else .empty;
            errdefer next_map.deinit(gpa);

            self.bindings_file.deinit();
            self.bindings_file = next;
            self.input_overrides.deinit(gpa);
            self.input_overrides = next_overrides;
            var old_map = self.input_map;
            self.input_map = next_map;
            self.actions.setMap(&self.input_map);
            old_map.deinit(gpa);
            return outcome;
        }

        /// Opens and reads `<user data>/bindings.fset`. No user data directory is an ordinary
        /// answer for a tool or a test: no overrides, and nothing is ever written.
        fn openBindings(self: *Self, persist: bool) Allocator.Error!void {
            const gpa = self.gpa;
            const root = self.os.userDataDirAlloc(gpa) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    log.debug("bindings: no user data directory ({t}); the player's bindings are not kept", .{err});
                    return;
                },
            };
            defer gpa.free(root);
            var store = input_bindings.Store.open(gpa, self.os, root, persist) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.RootNotAbsolute => return,
            };
            errdefer store.deinit(gpa);
            const read = try store.read(gpa);
            self.bindings_file.deinit();
            self.bindings_file = read.contents;
            self.bindings_problem = read.problem;
            _ = try input_bindings.toOverrides(gpa, self.bindings_file.entries, &self.input_overrides);
            self.bindings_store = store;
        }

        /// How long the previous frame took, in wall-clock time.
        ///
        /// **For presentation, and never for simulation.** Simulation advances by
        /// `Step.delta`, which is fixed; anything integrated against this number depends
        /// on how fast the machine happened to be, which is what the fixed step exists to
        /// prevent (I9). Camera smoothing, UI animation and frame-time readouts are what
        /// it is for.
        ///
        /// The engine already measured it in order to drive the stepper. It is exposed
        /// rather than recomputed by the caller, because a second clock read would give a
        /// second, slightly different answer.
        pub fn frameDelta(self: *const Self) core.time.Duration {
            return self.frame_delta;
        }

        /// How far the next step has progressed, in `[0, 1)`.
        ///
        /// **For interpolating the render between two simulation states, and nothing
        /// else.** Feeding it back into simulation state would make the simulation depend
        /// on frame timing, which is exactly what the fixed step exists to prevent.
        pub fn alpha(self: *const Self) f32 {
            return self.stepper.alpha();
        }

        /// Ends the frame and invalidates everything allocated from the frame arena.
        pub fn endFrame(self: *Self) void {
            // Before the arena is reset, because the frame's total is the last thing the
            // frame contains and a reader wants a *finished* frame to look at. The panel
            // drawn next frame therefore shows this one, which is the only honest order.
            if (self.profile.enabled()) self.profile.endFrame(self.platform.now());
            self.frame_arena.reset();
            self.frame_index += 1;
        }

        // -- profiling -----------------------------------------------------------------

        /// Opens a named timing span, closed by the returned value's `end`.
        ///
        ///     var s = engine.beginScope("simulate");
        ///     defer s.end();
        ///
        /// **The game times what the game owns.** `app` opens the frame's skeleton — the
        /// spans in `span` below — and everything inside them is the caller's, because
        /// `app` cannot know what a step of *this* game is made of. A subsystem is never
        /// handed a recorder and never times itself: `scene` and `physics2d` cannot read a
        /// clock at all, and that is I9's fourth rule made structural rather than
        /// remembered (`debug-overlay.md` §4.1).
        ///
        /// Costs one branch when the profiler is off — the clock is not read.
        pub fn beginScope(self: *Self, name: []const u8) Scope {
            self.openScope(name);
            return .{ .engine = self };
        }

        /// What `beginScope` hands back. A value, so an early return cannot leave a span
        /// open — and if one does anyway, `core.profile` counts it and closes it at the
        /// frame boundary rather than losing the frame.
        pub const Scope = struct {
            engine: *Self,

            pub fn end(self: Scope) void {
                self.engine.closeScope();
            }
        };

        /// Closes the innermost open span, for a caller with nowhere to keep a `Scope`.
        ///
        /// `Scope` is the form to use in Zig, because a value cannot be forgotten on an
        /// early return. A C ABI has no such value to hand across — the public table's
        /// `scope_begin` and `scope_end` are two calls with nothing between them — so the
        /// pairing has to be counted by the caller instead. `abi` counts its own depth and
        /// refuses an unbalanced close rather than closing a span the game opened.
        pub fn endScope(self: *Self) void {
            self.closeScope();
        }

        /// This frame's timing, read-only. Null when the profiler is off.
        ///
        /// **An output, never an input** — `render2d.Stats` carries the same sentence.
        /// Nothing in a simulation may branch on a number from here (I9).
        pub fn profiler(self: *const Self) ?*const core.profile.Recorder {
            if (!self.profile.enabled()) return null;
            return &self.profile;
        }

        pub const SaveProfileError = platform.os.FileError || platform.os.PathError || error{ProfilerOff};

        /// Writes the profiler's retained frames into `dir`, which is created, as
        /// `profile-<frame>.fprof` in `core.profile`'s versioned format (`debug-overlay.md`
        /// §15). Returns the path, caller-owned.
        pub fn saveProfile(self: *Self, gpa: Allocator, dir: []const u8) SaveProfileError![]u8 {
            const recorder = self.profiler() orelse return error.ProfilerOff;
            const bytes = try core.profile.encode(recorder, gpa);
            defer gpa.free(bytes);
            try self.os.createDirPath(dir);
            var name_buf: [64]u8 = undefined;
            const name = std.fmt.bufPrint(&name_buf, "profile-{d}.fprof", .{self.frame_index}) catch unreachable;
            const path = try platform.os.joinPath(gpa, &.{ dir, name });
            errdefer gpa.free(path);
            try self.os.writeFile(path, bytes);
            return path;
        }

        /// `saveProfile` into the user data directory's `profiles`, saying where in the log.
        /// What the overlay's button calls: a failure is logged, never fatal.
        pub fn saveProfileToUserData(self: *Self) void {
            const root = self.os.userDataDirAlloc(self.gpa) catch |err| {
                log.warn("profile not saved: no user data directory ({t})", .{err});
                return;
            };
            defer self.gpa.free(root);
            const dir = platform.os.joinPath(self.gpa, &.{ root, "profiles" }) catch |err| {
                log.warn("profile not saved ({t})", .{err});
                return;
            };
            defer self.gpa.free(dir);
            const path = self.saveProfile(self.gpa, dir) catch |err| {
                log.warn("profile not saved to '{s}' ({t})", .{ dir, err });
                return;
            };
            defer self.gpa.free(path);
            log.info("profile saved to '{s}'", .{path});
        }

        /// One small file of this application's own, by bare name, in its user data
        /// directory: what a tool's remembered layout is kept in (`debug-overlay.md` §15).
        /// Null when there is none, or none can be read; never an error a caller must handle.
        pub fn readUserFile(self: *Self, gpa: Allocator, name: []const u8, max_bytes: usize) ?[]u8 {
            const path = self.userFilePath(gpa, name) orelse return null;
            defer gpa.free(path);
            return self.os.readFile(gpa, path, max_bytes) catch |err| {
                if (err != error.FileNotFound) log.warn("'{s}' not read ({t})", .{ path, err });
                return null;
            };
        }

        /// Writes `bytes` as `name` in the user data directory, creating it. A failure is
        /// logged and otherwise ignored: losing a remembered layout is not worth a frame.
        pub fn writeUserFile(self: *Self, name: []const u8, bytes: []const u8) void {
            const path = self.userFilePath(self.gpa, name) orelse return;
            defer self.gpa.free(path);
            if (std.fs.path.dirname(path)) |dir| self.os.createDirPath(dir) catch |err| {
                log.warn("'{s}' not written ({t})", .{ path, err });
                return;
            };
            self.os.writeFile(path, bytes) catch |err| log.warn("'{s}' not written ({t})", .{ path, err });
        }

        fn userFilePath(self: *Self, gpa: Allocator, name: []const u8) ?[]u8 {
            // A bare name: a separator or a dot-name would reach outside this directory.
            if (name.len == 0 or name[0] == '.' or std.mem.indexOfAny(u8, name, "/\\:") != null) {
                log.warn("'{s}' is not a bare file name", .{name});
                return null;
            }
            const root = self.os.userDataDirAlloc(gpa) catch return null;
            defer gpa.free(root);
            return platform.os.joinPath(gpa, &.{ root, name }) catch null;
        }

        // -- memory --------------------------------------------------------------------

        /// Adds a named counter to the memory report.
        ///
        /// **The engine does not wrap its own allocator**, and that is the decision rather
        /// than an omission: it was *handed* one, so counting it is the caller's choice to
        /// make and the caller's to name. A game that wants the engine in its report does
        ///
        ///     var engine_memory = core.mem.Counted.init("engine", gpa);
        ///     const engine = try app.Engine.init(engine_memory.allocator(), .{ ... });
        ///     _ = try engine.registerMemory(&engine_memory);
        ///
        /// which counts everything the engine allocates, including the engine struct
        /// itself, with no allocation crossing between a counted and an uncounted path.
        ///
        /// `counter` is borrowed and must outlive the registration or be unregistered.
        pub fn registerMemory(self: *Self, counter: *core.mem.Counted) Allocator.Error!MemoryHandle {
            return self.memories.add(self.gpa, .{ .single = counter });
        }

        /// The same, for a counter more than one thread allocates through, such as
        /// `taskMemory()`. Reported in the same order, beside the others.
        pub fn registerSharedMemory(self: *Self, counter: *core.mem.SharedCounted) Allocator.Error!MemoryHandle {
            return self.memories.add(self.gpa, .{ .shared = counter });
        }

        /// Removes one. Safe with a handle that is already gone.
        pub fn unregisterMemory(self: *Self, handle: MemoryHandle) void {
            _ = self.memories.remove(handle);
        }

        /// Every registered counter, in registration order.
        ///
        /// **Outputs only: statistics never feed simulation (I9)** — the same sentence
        /// `render2d.Stats` carries, and it applies to every number here.
        pub fn memory(self: *Self) MemoryIterator {
            return .{ .inner = self.memories.iterator() };
        }

        pub const MemoryIterator = struct {
            inner: core.HandlePool(Memories, Counter).Iterator,

            pub fn next(self: *MemoryIterator) ?MemoryReport {
                const entry = self.inner.next() orelse return null;
                return switch (entry.value.*) {
                    .single => |counter| .{
                        .handle = entry.id,
                        .name = counter.name,
                        .live_bytes = counter.live_bytes,
                        .peak_bytes = counter.peak_bytes,
                        .allocations = counter.allocations,
                        .frees = counter.frees,
                        .failures = counter.failures,
                    },
                    .shared => |counter| blk: {
                        const counts = counter.counts();
                        break :blk .{
                            .handle = entry.id,
                            .name = counter.name,
                            .live_bytes = counts.live_bytes,
                            .peak_bytes = counts.peak_bytes,
                            .allocations = counts.allocations,
                            .frees = counts.frees,
                            .failures = counts.failures,
                        };
                    },
                };
            }
        };

        /// The most the frame arena has ever held at a reset.
        ///
        /// Reported separately from the counters because it is a different question: a
        /// counter answers "how much is this subsystem holding", and an arena that is
        /// emptied every frame holds nothing between them. What it costs is its **peak**,
        /// which is the number that says what per-frame garbage is actually worth.
        /// What this frame's `assets.pump` finished, failed, left pending and uploaded
        /// (`background.md` §8): counts only, as the public ABI could give them.
        pub fn assetPumpStats(self: *const Self) asset.PumpStats {
            return self.last_pump;
        }

        pub fn frameArenaHighWater(self: *const Self) usize {
            return self.frame_arena.highWater();
        }

        fn openScope(self: *Self, name: []const u8) void {
            if (!self.profile.enabled()) return;
            self.profile.open(name, self.platform.now());
        }

        fn closeScope(self: *Self) void {
            if (!self.profile.enabled()) return;
            self.profile.close(self.platform.now());
        }

        // -- accessors ---------------------------------------------------------------

        /// Memory valid until the next `endFrame`. Nothing allocated here may outlive it.
        pub fn frameAllocator(self: *Self) Allocator {
            return self.frame_arena.allocator();
        }

        pub fn shouldQuit(self: *const Self) bool {
            return self.quit;
        }

        /// Asks the loop to stop. What a game calls from its own menu.
        pub fn requestQuit(self: *Self) void {
            self.quit = true;
        }

        /// Total simulation time — the tick count, exactly. Not the wall clock.
        pub fn elapsed(self: *const Self) core.time.Duration {
            return self.stepper.elapsed();
        }

        pub fn windowInfo(self: *Self) ?platform.WindowInfo {
            return self.platform.windowInfo(self.window);
        }

        /// The surface `rhi` will render into, once `rhi` exists.
        pub fn nativeSurface(self: *Self) ?platform.NativeSurfaceHandle {
            return self.platform.nativeSurface(self.window);
        }

        /// Asks for a new **logical** window size — what a settings menu calls.
        ///
        /// A request, not a change: the new size arrives as a `window_resized` event on a
        /// later frame, and `beginFrame` resizes the swapchain from that event exactly as
        /// it does for a user dragging an edge. So there is one resize path, and calling
        /// this exercises it.
        pub fn setWindowSize(self: *Self, logical: platform.Size) platform.WindowError!void {
            return self.platform.setWindowSize(self.window, logical);
        }

        /// Names the window, from bytes borrowed for the call: what a host whose content
        /// names its window calls once that content has loaded. Headless, only validated.
        pub fn setWindowTitle(self: *Self, title: []const u8) platform.WindowTitleError!void {
            if (self.window.isNone()) {
                if (!platform.validWindowTitle(title)) return error.InvalidWindowTitle;
                return;
            }
            return self.platform.setWindowTitle(self.window, title);
        }

        /// Captures or releases the pointer for a first-person look: hidden, held inside the
        /// window, `input.mouse.motion` relative and unbounded (`playable3d.md` §4).
        ///
        /// **Read `input.mouse.captured` for what is true.** `Unsupported` is a normal answer
        /// from a window system that cannot capture, and losing keyboard focus releases the
        /// pointer without asking; the game asks again when the player returns. Headless,
        /// there is no window to hold a pointer in, which is `Unsupported` too.
        pub fn setPointerCapture(self: *Self, captured: bool) platform.PointerCaptureError!void {
            if (self.window.isNone()) return error.Unsupported;
            return self.platform.setPointerCapture(self.window, captured);
        }

        /// Turns a seated pad's two motors, for up to ten seconds; zeros stop them (`input.md` §4.3).
        /// The last call has the motors. `Unsupported` is a normal answer from a pad with none.
        pub fn setGamepadRumble(self: *Self, pad: platform.GamepadHandle, low: f32, high: f32, duration_ms: u32) platform.GamepadRumbleError!void {
            return self.platform.setGamepadRumble(pad, low, high, duration_ms);
        }

        /// Gives the window the application's icon, from bytes borrowed for the call
        /// (`vulkan.md` §9). The engine has no icon of its own to fall back on.
        ///
        /// Headless, there is no window to wear it and the icon is only validated, so a package
        /// supplying a malformed one is caught by a headless run as well as a windowed one.
        pub fn setWindowIcon(self: *Self, icon: platform.WindowIcon) platform.WindowIconError!void {
            if (self.window.isNone()) return icon.validate();
            return self.platform.setWindowIcon(self.window, icon);
        }

        /// Whether a failed `renderFrame` may be skipped and the loop carry on.
        ///
        /// **Only `SurfaceUnavailable`**: no presentation image this frame, which is what a
        /// minimised or occluded window gives. A lost surface, a lost device or running out of
        /// memory is a failure the host reports and stops on, because this host implements no
        /// recovery from any of them (ADR-0035). One function, so the samples cannot drift.
        pub fn frameSkippable(err: anyerror) bool {
            return err == error.SurfaceUnavailable;
        }

        /// What a frame does besides draw: clear, and label itself in a GPU capture.
        pub const FrameOptions = struct {
            /// `null` keeps the previous contents, which is almost never what a 2D game
            /// wants and is offered because a game drawing a full-screen background
            /// legitimately does not need the clear.
            clear: ?[4]f32 = .{ 0, 0, 0, 1 },
            label: []const u8 = "frame",
        };

        /// Runs one frame of rendering: opens the frame and the render pass, lets
        /// `recorder` fill it, and submits.
        ///
        /// **The engine owns the frame, not the renderer** (`docs/design/render2d.md` §3).
        /// A frame will later carry more than sprites — a debug UI at M6, a 3D pass after
        /// that — and whoever opens the pass decides what shares it. Doing this in the
        /// renderer would be convenient now and would foreclose that.
        ///
        /// `recorder` is `anytype` rather than a `render2d.Renderer` deliberately: `app`
        /// owns the frame and should not care who records into it. It must provide:
        ///
        /// * `prepare(*CommandBuffer, rhi.FrameContext) !void` — sorting, uploads and
        ///   copies, before the pass opens, because copies cannot be recorded inside one.
        /// * optionally `plan() !void` — the ordering half of `prepare`, called just before
        ///   it. A recorder that has one is timed as `render.plan` and `render.write` inside
        ///   `render.prepare`, which still covers both.
        /// * `record(*RenderPass) !void` — the draw calls.
        ///
        /// Both are the types of the backend `G` comes from: `rhi.CommandBuffer` and
        /// `rhi.RenderPass` for `app.Engine`, the null backend's for an engine built on it.
        ///
        /// The game calls this and never sees either argument, which is what keeps the
        /// RHI out of the game-facing surface (CLAUDE.md §4.2).
        ///
        /// **A frame that fails is closed before this returns**, and the error is the one that
        /// stopped it. `frameSkippable` says whether the caller may carry on.
        pub fn renderFrame(self: *Self, options: FrameOptions, recorder: anytype) !void {
            // **`acquire` is where a windowed build waits**, and it is worth knowing which
            // end of the frame that is: the Metal backend's `beginFrame` both waits on the
            // command buffer that last used this ring slot and asks the layer for the next
            // drawable, which is what vsync blocks. `present` merely schedules and commits.
            // A frame that is mostly `acquire` is a frame waiting for the display or for
            // the GPU; a frame that is mostly the other three is one this program is
            // spending.
            //
            // Closed explicitly on the error path, unlike the three below: an unavailable
            // surface is the *routine* answer for a minimised or occluded window, so leaving this
            // span open on every one of those frames would report a nonsense span rather
            // than a fault. A genuine failure in the other three is rare enough to be worth
            // seeing as the unbalanced count `core.profile` keeps.
            self.openScope(span.render_acquire);
            const frame = self.gpu.beginFrame() catch |err| {
                self.closeScope();
                return err;
            };
            self.closeScope();

            // **From here the frame is open, and every way out closes it** (ADR-0035). Cleanup
            // runs in reverse order: a recording that never reached `submit` is discarded, then
            // the frame is finished — which leaves the slot's marker, so whatever was already
            // submitted is still waited for. The error returned is the one that stopped the
            // frame; a cleanup that fails as well is logged rather than put in its place.
            var finished = false;
            errdefer if (!finished) self.gpu.endFrame() catch |cleanup| {
                log.warn("closing a failed frame also failed: {t}", .{cleanup});
            };

            self.openScope(span.render_prepare);
            const cmd = try self.gpu.beginCommandBuffer();
            // `submit` consumes the command buffer whatever it returns, so only a recording
            // that never reached it is discarded.
            var consumed = false;
            errdefer if (!consumed) cmd.discard();
            if (comptime recorderPlans(@TypeOf(recorder))) {
                self.openScope(span.render_plan);
                try recorder.plan();
                self.closeScope();
                self.openScope(span.render_write);
                try recorder.prepare(cmd, frame);
                self.closeScope();
            } else {
                try recorder.prepare(cmd, frame);
            }
            self.closeScope();

            self.openScope(span.render_record);
            const pass = try cmd.beginRenderPass(.{
                .label = options.label,
                .color = &.{.{
                    .texture = frame.surface_texture,
                    .load = if (options.clear) |c| .{ .clear = .{ .color = c } } else .load,
                    .store = .store,
                    // `undefined` in because nothing from last frame's image is worth
                    // preserving, `present` out because the display takes it next.
                    .initial_state = .undefined,
                    .final_state = .present,
                }},
            });
            recorder.record(pass) catch |err| {
                // Ended before the recording is discarded, which needs its passes closed.
                pass.end();
                return err;
            };
            pass.end();
            self.closeScope();

            self.openScope(span.render_submit);
            consumed = true;
            try cmd.submit();
            self.closeScope();

            self.openScope(span.render_present);
            finished = true;
            try self.gpu.endFrame();
            self.closeScope();
        }

        /// What a scene frame names that its recorders do not.
        pub const SceneOptions = struct {
            /// The overlay's pass, in a GPU capture. The world recorder labels its own.
            overlay_label: []const u8 = "overlay",
        };

        /// Runs one frame of a 3D world with an optional 2D overlay over it
        /// (`docs/design/render3d.md` §7): one command buffer, renderer-owned world passes
        /// followed by the overlay. `renderFrame` stays as it was for a 2D host.
        ///
        /// `world` provides `prepare`, optionally `plan`, and either
        /// `recordFrame(cmd, frame, overlay)` or the legacy `passDesc`/`record` pair.
        /// The renderer owns its attachments and pass count. Its final pass must
        /// take the surface from `undefined` and leave it in `render_target` when `overlay`
        /// is true, or in `present` when it is false. `render3d.Renderer` is one; `app`
        /// names no renderer type.
        ///
        /// `overlay` is a `renderFrame`-shaped recorder, or `null`. Its pass loads the
        /// surface, single-sampled and depth-less, and leaves it in `present`. It is a pass
        /// of its own because a pipeline's attachment formats and sample count must match
        /// its pass (`rhi.md` rule 7), and a UI gains nothing from multisampling or depth.
        ///
        /// Both recorders plan and prepare before either pass opens, because copies cannot
        /// be recorded inside one. `render.record` becomes `render.world` and
        /// `render.overlay`; every other span is `renderFrame`'s. A frame that fails is
        /// closed before this returns, as `renderFrame`'s is.
        pub fn renderScene(self: *Self, options: SceneOptions, world: anytype, overlay: anytype) !void {
            const Overlay = OverlayOf(@TypeOf(overlay));
            const has_overlay = comptime Overlay != void;
            const maybe_overlay = overlayOf(overlay);
            const overlay_present = has_overlay and maybe_overlay != null;

            self.openScope(span.render_acquire);
            const frame = self.gpu.beginFrame() catch |err| {
                self.closeScope();
                return err;
            };
            self.closeScope();

            // Every way out of an open frame closes it; see `renderFrame`.
            var finished = false;
            errdefer if (!finished) self.gpu.endFrame() catch |cleanup| {
                log.warn("closing a failed frame also failed: {t}", .{cleanup});
            };

            self.openScope(span.render_prepare);
            const cmd = try self.gpu.beginCommandBuffer();
            var consumed = false;
            errdefer if (!consumed) cmd.discard();
            const plans = comptime recorderPlans(@TypeOf(world)) or
                (has_overlay and recorderPlans(Overlay));
            if (plans) {
                self.openScope(span.render_plan);
                if (comptime recorderPlans(@TypeOf(world))) try world.plan();
                if (comptime has_overlay and recorderPlans(Overlay)) {
                    if (maybe_overlay) |o| try o.plan();
                }
                self.closeScope();
                self.openScope(span.render_write);
            }
            const World = switch (@typeInfo(@TypeOf(world))) {
                .pointer => |p| p.child,
                else => @TypeOf(world),
            };
            if (comptime @hasDecl(World, "prepareSkin")) {
                const scope = self.beginScope(span.render_skin);
                defer scope.end();
                try world.prepareSkin(cmd, frame);
            }
            try world.prepare(cmd, frame);
            if (comptime has_overlay) {
                if (maybe_overlay) |o| try o.prepare(cmd, frame);
            }
            if (plans) self.closeScope();
            self.closeScope();

            self.openScope(span.render_world);
            if (comptime @hasDecl(World, "recordFrame")) {
                try world.recordFrame(cmd, frame, overlay_present);
            } else {
                const world_pass = try cmd.beginRenderPass(world.passDesc(frame, overlay_present));
                world.record(world_pass) catch |err| {
                    world_pass.end();
                    return err;
                };
                world_pass.end();
            }
            self.closeScope();

            if (comptime has_overlay) {
                if (maybe_overlay) |o| {
                    self.openScope(span.render_overlay);
                    const overlay_pass = try cmd.beginRenderPass(.{
                        .label = options.overlay_label,
                        .color = &.{.{
                            .texture = frame.surface_texture,
                            // The world's resolved image, which is the whole point.
                            .load = .load,
                            .store = .store,
                            .initial_state = .render_target,
                            .final_state = .present,
                        }},
                    });
                    o.record(overlay_pass) catch |err| {
                        overlay_pass.end();
                        return err;
                    };
                    overlay_pass.end();
                    self.closeScope();
                }
            }

            self.openScope(span.render_submit);
            consumed = true;
            try cmd.submit();
            self.closeScope();

            self.openScope(span.render_present);
            finished = true;
            try self.gpu.endFrame();
            self.closeScope();
        }
    };
}

/// The recorder type an overlay argument carries: `void` for a literal `null`, the child of
/// an optional, or the type itself.
fn OverlayOf(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .null => void,
        .optional => |o| o.child,
        else => T,
    };
}

fn overlayOf(overlay: anytype) ?OverlayOf(@TypeOf(overlay)) {
    return switch (@typeInfo(@TypeOf(overlay))) {
        .null => null,
        else => overlay,
    };
}

/// Whether a recorder handed to `renderFrame` plans as a step of its own.
fn recorderPlans(comptime Recorder: type) bool {
    const T = switch (@typeInfo(Recorder)) {
        .pointer => |p| p.child,
        else => Recorder,
    };
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(T, "plan"),
        else => false,
    };
}

/// The engine, with whichever backends the build selected.
pub const Engine = EngineOf(platform.Platform, rhi.Device);

/// The surface a window must provide for the selected graphics backend to present to it.
pub const window_surface: platform.SurfaceKind = rhi.window_surface;

/// The selected graphics backend's name, for a line a person reads: a log, an overlay, a bug
/// report. A name rather than `rhi`'s enum, so a game that prints it still names no RHI type.
pub const graphics_backend: []const u8 = @tagName(rhi.backend);

/// Marshals Zig's process environment into the form `platform.Os` takes.
///
/// **The one place a `std.process.Init` appears in Foundry.** Zig 0.16 removed ambient
/// environment access and hands the environment to the entry point instead; `app` owns
/// the entry point, so this is where the OS's idea of a process meets Foundry's. Caller
/// owns the returned slice; the names and values inside it are borrowed from `init` and
/// live as long as the process does.
/// Where content lives: `override`, or `<prefix>/content` beside the executable.
///
/// **Public because a host needs it before an engine exists.** Discovering what is
/// installed is `mod`'s job and happens before `Engine.init` is called
/// (`public-abi.md` §13, phase 1), so the directory to search has to be answerable without
/// one. The engine calls this with `Config.content_dir` and a host that discovers should
/// call it once and pass the result back as `content_dir`, so that both look in the same
/// place by construction rather than by both computing the same thing.
///
/// The caller owns the result.
pub fn contentDirOf(gpa: Allocator, os: *platform.Os, override: ?[]const u8) InitError![]u8 {
    if (override) |dir| return gpa.dupe(u8, dir);

    const exe_dir = os.executableDirAlloc(gpa) catch |err| {
        log.warn("cannot locate the executable to find content beside it: {t}", .{err});
        return error.ContentUnavailable;
    };
    defer gpa.free(exe_dir);

    // `<prefix>/bin/..` rather than a literal "..", so the path in a log line is one a
    // person can read back to us.
    const prefix = std.fs.path.dirname(exe_dir) orelse exe_dir;
    return platform.os.joinPath(gpa, &.{ prefix, "content" }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.ContentUnavailable,
    };
}

pub fn environment(gpa: Allocator, init: std.process.Init) Allocator.Error![]platform.os.EnvVar {
    var out: std.ArrayList(platform.os.EnvVar) = .empty;
    errdefer out.deinit(gpa);

    var it = init.environ_map.array_hash_map.iterator();
    while (it.next()) |entry| {
        try out.append(gpa, .{ .name = entry.key_ptr.*, .value = entry.value_ptr.* });
    }
    return out.toOwnedSlice(gpa);
}

/// Whether a package's own manifest names a native library. A package with no manifest,
/// as package zero and a sample's content may be, carries none.
fn namesNativeLibrary(reader: *const data.fpk.Reader) bool {
    const schema = reader.schemaFor(mod.schemas.manifest.id) orelse return false;
    const index = schema.fieldIndex(mod.schemas.native_field) orelse return false;
    var i: u32 = 0;
    while (i < reader.record_count) : (i += 1) {
        const view = reader.record(i) orelse return false;
        if (!view.schema_id.eql(mod.schemas.manifest.id) or !view.id.eql(reader.id)) continue;
        return reader.fieldsOf(view, schema.*).present(index);
    }
    return false;
}

// -- tests ---------------------------------------------------------------------------
//
// Always against the null backends, whatever the build selected: the loop must be tested
// against a clock that does not depend on how fast this machine is, and against a device
// that does not depend on this machine having a GPU.

const testing = std.testing;

const NullPlatform = platform.null_backend.Platform;
const NullDevice = rhi.null_backend.Device;
const TestEngine = EngineOf(NullPlatform, NullDevice);

fn testEngine(config: Config) !*TestEngine {
    var c = config;
    c.headless = true;
    // **Off, for the same class of reason `headless` is on**: a test measuring the loop
    // should measure the loop. `profiledEngine` is what the tests that want it use, and
    // one of them proves the profiler changes no frame's simulated time.
    c.profiler = false;
    return TestEngine.init(testing.allocator, c);
}

/// A headless engine with the profiler on, and a clock step a test can reason about.
fn profiledEngine(config: Config) !*TestEngine {
    var c = config;
    c.headless = true;
    c.profiler = true;
    return TestEngine.init(testing.allocator, c);
}

/// A content directory with one compiled package in it, laid out the way `zig build`
/// installs one.
///
/// Written to a real temporary directory rather than faked, because the thing under test is
/// precisely the part that reads a disk: everything below `app` is already hermetic.
const ContentFixture = struct {
    os: *platform.Os,
    tmp: std.testing.TmpDir,
    dir: []u8,

    fn init(source: []const u8) !ContentFixture {
        const gpa = testing.allocator;
        const os = try platform.Os.init(gpa, .{ .app_name = "foundry-app-test", .env = &.{} });
        errdefer os.deinit();

        // `std`'s temporary directory, not `Os.tempDirAlloc`: this `Os` is handed no
        // environment, and on Windows only the environment names a temporary directory.
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path_len = try tmp.dir.realPath(testing.io, &path_buf);
        const dir = try platform.os.joinPath(gpa, &.{ path_buf[0..path_len], "foundry-app-content" });
        errdefer gpa.free(dir);
        try os.createDirPath(dir);

        var registry: data.Registry = .init(gpa, .default);
        defer registry.deinit(gpa);
        // The engine's own asset kinds, as `readAll` registers them, so a fixture can name one.
        try asset.schemas.registerAll(gpa, &registry);
        try input.schemas.registerAll(gpa, &registry);
        try locale.schemas.registerAll(gpa, &registry);
        try mod.schemas.registerAll(gpa, &registry);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);

        var doc = try data.parser.parse(gpa, "test.fdt", source, .{ .namespace = "foundry" }, &diags);
        defer doc.deinit(gpa);
        var pkg = try data.check.Package.init(gpa, "foundry:core", 1, .default);
        defer pkg.deinit(gpa);
        try pkg.addDocument(gpa, &doc, &registry, &diags);

        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try data.fpk.write(gpa, &pkg, &registry, &bytes);

        const path = try platform.os.joinPath(gpa, &.{ dir, "core.fpk" });
        defer gpa.free(path);
        try os.writeFile(path, bytes.items);

        return .{ .os = os, .tmp = tmp, .dir = dir };
    }

    fn deinit(self: *ContentFixture) void {
        testing.allocator.free(self.dir);
        self.os.deinit();
        self.tmp.cleanup();
    }

    /// Recompiles the package with different content, the way `zig build` would after an
    /// edit.
    fn rewrite(self: *ContentFixture, source: []const u8) !void {
        const gpa = testing.allocator;

        var registry: data.Registry = .init(gpa, .default);
        defer registry.deinit(gpa);
        // The engine's own asset kinds, as `readAll` registers them, so a fixture can name one.
        try asset.schemas.registerAll(gpa, &registry);
        try input.schemas.registerAll(gpa, &registry);
        try locale.schemas.registerAll(gpa, &registry);
        try mod.schemas.registerAll(gpa, &registry);
        var diags: data.Diagnostics = .init(gpa, .default);
        defer diags.deinit(gpa);

        var doc = try data.parser.parse(gpa, "test.fdt", source, .{ .namespace = "foundry" }, &diags);
        defer doc.deinit(gpa);
        var pkg = try data.check.Package.init(gpa, "foundry:core", 1, .default);
        defer pkg.deinit(gpa);
        try pkg.addDocument(gpa, &doc, &registry, &diags);

        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try data.fpk.write(gpa, &pkg, &registry, &bytes);

        const path = try platform.os.joinPath(gpa, &.{ self.dir, "core.fpk" });
        defer gpa.free(path);
        try self.os.writeFile(path, bytes.items);
    }

    /// Writes bytes that are not a package at all.
    fn corrupt(self: *ContentFixture) !void {
        const gpa = testing.allocator;
        const path = try platform.os.joinPath(gpa, &.{ self.dir, "core.fpk" });
        defer gpa.free(path);
        try self.os.writeFile(path, "half a file, mid-save");
    }
};

const changed_source =
    \\@schema settings { sprites u32 (default 10) }
    \\settings foundry:settings.main { sprites 99 }
;

fn spriteSetting(engine: *TestEngine) ?i128 {
    const record = engine.store.lookup(core.ContentId.fromString("foundry:settings.main")) orelse return null;
    const index = record.schema.fieldIndex("sprites") orelse return null;
    return record.fields.intAt(index) catch null;
}

test "a saved profile is the profiler's frames, read back by core.profile" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();
    const engine = try profiledEngine(.{});
    defer engine.deinit();
    const quiet = try testEngine(.{});
    defer quiet.deinit();
    try testing.expectError(error.ProfilerOff, quiet.saveProfile(testing.allocator, fx.dir));
    for (0..3) |_| {
        engine.beginFrame();
        engine.endFrame();
    }
    const path = try engine.saveProfile(testing.allocator, fx.dir);
    defer testing.allocator.free(path);
    const bytes = try fx.os.readFile(testing.allocator, path, 1 << 20);
    defer testing.allocator.free(bytes);
    var profile = try core.profile.decode(testing.allocator, bytes);
    defer profile.deinit();
    try testing.expectEqual(@as(usize, engine.profiler().?.frameCount()), profile.frames.len);
    try testing.expect(std.mem.endsWith(u8, path, ".fprof"));
}

test "a user file round-trips by bare name, and a name that would leave its directory is refused" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const env = [_]platform.os.EnvVar{
        .{ .name = "HOME", .value = home },
        .{ .name = "XDG_DATA_HOME", .value = home },
        .{ .name = "APPDATA", .value = home },
    };
    const engine = try testEngine(.{ .env = &env, .app_name = "user-file-test" });
    defer engine.deinit();
    try testing.expectEqual(@as(?[]u8, null), engine.readUserFile(testing.allocator, "layout.txt", 64));
    engine.writeUserFile("layout.txt", "open log\n");
    const back = engine.readUserFile(testing.allocator, "layout.txt", 64).?;
    defer testing.allocator.free(back);
    try testing.expectEqualStrings("open log\n", back);
    for ([_][]const u8{ "", ".hidden", "../escape", "a/b", "a\\b", "c:d" }) |name| {
        engine.writeUserFile(name, "x");
        try testing.expectEqual(@as(?[]u8, null), engine.readUserFile(testing.allocator, name, 64));
    }
}

test "the package set is the load order, with each version and whether it is native" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();
    const engine = try testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
    });
    defer engine.deinit();

    const plain = try engine.packageSet(testing.allocator);
    defer testing.allocator.free(plain);
    try testing.expectEqual(@as(usize, 1), plain.len);
    try testing.expectEqualStrings("foundry:core", plain[0].name);
    try testing.expect(plain[0].id.eql(core.ContentId.fromString("foundry:core")));
    try testing.expectEqual(@as(u32, 1), plain[0].version);
    try testing.expect(!plain[0].native);
    try testing.expect(plain[0].loaded);

    // The same list is what a mod is told the application is; one not loaded is no answer.
    const info = engine.hostInfo(.fromString("foundry:core")).?;
    try testing.expectEqual(@as(u32, 1), info.application_version);
    try testing.expect(engine.hostInfo(.fromString("other:game")) == null);

    try fx.rewrite(content_source ++
        \\
        \\foundry:mod foundry:core { name "Core" version 1 license "Apache-2.0" native "orbit" }
    );
    engine.reloadContent();
    const native = try engine.packageSet(testing.allocator);
    defer testing.allocator.free(native);
    try testing.expect(native[0].native);
}

test "a changed package is picked up, and the generation says so" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();

    const engine = try testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
        .hot_reload = true,
    });
    defer engine.deinit();

    const before = engine.contentGeneration();
    try testing.expectEqual(@as(?i128, 42), spriteSetting(engine));

    try fx.rewrite(changed_source);
    engine.reloadContent();

    try testing.expectEqual(@as(?i128, 99), spriteSetting(engine));
    try testing.expect(engine.contentGeneration() != before);
    try testing.expectEqual(@as(u32, 1), engine.store.packageCount());

    // The package's files are mounted again against the *new* store's handles, which is
    // the part a swap would quietly get wrong.
    try testing.expect(engine.assets.rootOf(engine.store.loadOrder()[0]) != null);
}

test "a reload that cannot complete leaves the running program exactly as it was" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();

    const engine = try testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
    });
    defer engine.deinit();

    const before = engine.contentGeneration();
    try fx.corrupt();
    engine.reloadContent();

    // §6 rule 2: a package caught mid-save leaves the last thing that worked, and the
    // generation does not move — so nothing downstream re-derives from a state that
    // never happened.
    try testing.expectEqual(@as(?i128, 42), spriteSetting(engine));
    try testing.expectEqual(before, engine.contentGeneration());
    try testing.expectEqual(@as(u32, 1), engine.store.packageCount());

    // And it recovers when the file is whole again.
    try fx.rewrite(changed_source);
    engine.reloadContent();
    try testing.expectEqual(@as(?i128, 99), spriteSetting(engine));
    try testing.expect(engine.contentGeneration() != before);
}

test "the watcher runs at the start of a frame, and only when it is switched on" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();

    {
        const engine = try testEngine(.{
            .content_dir = fx.dir,
            .content = &.{.{ .file = "core.fpk", .root = "." }},
            .hot_reload = false,
        });
        defer engine.deinit();

        try fx.rewrite(changed_source);
        for (0..4) |_| {
            engine.beginFrame();
            engine.endFrame();
        }
        // A shipped build watches nothing (§6), so nothing changed under it.
        try testing.expectEqual(@as(?i128, 42), spriteSetting(engine));
    }

    try fx.rewrite(content_source);
    const engine = try testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
        .hot_reload = true,
        .hot_reload_frames = 2,
    });
    defer engine.deinit();
    try testing.expectEqual(@as(?i128, 42), spriteSetting(engine));

    try fx.rewrite(changed_source);
    for (0..4) |_| {
        engine.beginFrame();
        engine.endFrame();
    }
    try testing.expectEqual(@as(?i128, 99), spriteSetting(engine));
}

test "a watched package is reloaded on the system's word, long before the clock" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();
    const engine = try testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
        .hot_reload = true,
        // Far enough that only a notification can explain a reload inside this test.
        .hot_reload_frames = 100_000,
    });
    defer engine.deinit();
    if (!engine.watchingContent()) return error.SkipZigTest; // This system has no watch.
    for (0..3) |_| {
        engine.beginFrame();
        engine.endFrame();
    }
    try testing.expectEqual(@as(?i128, 42), spriteSetting(engine));
    try fx.rewrite(changed_source);
    var frames: usize = 0;
    while (spriteSetting(engine) != 99 and frames < 200) : (frames += 1) {
        engine.beginFrame();
        engine.endFrame();
        std.Io.sleep(testing.io, .fromNanoseconds(5_000_000), .awake) catch {};
    }
    try testing.expectEqual(@as(?i128, 99), spriteSetting(engine));
}

const content_source =
    \\@schema settings { sprites u32 (default 10) }
    \\settings foundry:settings.main { sprites 42 }
;

test "the engine loads package zero, and it is an ordinary package" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();

    const engine = try testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
    });
    defer engine.deinit();

    // I3: nothing about this is special. The store took it through the same call a mod's
    // package goes through, and the record is addressable by the name someone wrote.
    try testing.expectEqual(@as(u32, 1), engine.store.packageCount());
    const record = engine.store.lookup(core.ContentId.fromString("foundry:settings.main")).?;
    const index = record.schema.fieldIndex("sprites").?;
    try testing.expectEqual(@as(?i128, 42), try record.fields.intAt(index));

    // And the package's files are mounted, so an asset in it would be findable.
    try testing.expect(engine.assets.rootOf(engine.store.loadOrder()[0]) != null);
}

test "the engine's own asset schemas are registered before any package is" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    // Registered even with no content configured: a package that arrives later — through
    // hot reload, or a mod — is checked against them rather than defining them.
    try testing.expect(engine.schemas.lookup(asset.schemas.texture.id) != null);
    try testing.expectEqual(@as(u32, 0), engine.store.packageCount());
    // `input`'s two, which `author` registers as well, so a package `fpack` compiled with
    // actions is checked against the same declarations at load (ADR-0087).
    try testing.expect(engine.schemas.lookup(input.schemas.action.id) != null);
    try testing.expect(engine.schemas.lookup(input.schemas.context.id) != null);
    try testing.expect(engine.schemas.lookup(locale.schemas.schema.id) != null);
    try testing.expect(engine.schemas.lookup(locale.schemas.table_schema.id) != null);
}

test "a package that is not there stops startup and says which one" {
    var fx = try ContentFixture.init(content_source);
    defer fx.deinit();

    // Package zero missing is not a state a game carries on from, so it is an error at
    // `init` rather than a surprise at the first `acquire`.
    try testing.expectError(error.ContentUnavailable, testEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "absent.fpk", .root = "." }},
    }));

    // And a good package followed by a bad one fails the same way: half a load order is
    // not a state worth being able to describe.
    try testing.expectError(error.ContentUnavailable, testEngine(.{
        .content_dir = fx.dir,
        .content = &.{
            .{ .file = "core.fpk", .root = "." },
            .{ .file = "absent.fpk", .root = "." },
        },
    }));
}

test "an engine comes up and goes down without leaking" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    try testing.expect(!engine.shouldQuit());
    try testing.expectEqual(@as(u64, 0), engine.frame_index);
    try testing.expectEqual(@as(i64, 0), engine.elapsed().ns);
}

test "a windowed engine opens and closes its window" {
    const engine = try TestEngine.init(testing.allocator, .{
        .window = .{ .logical_width = 640, .logical_height = 480 },
    });
    defer engine.deinit();

    const info = engine.windowInfo().?;
    try testing.expect(info.logical_size.eql(.{ .width = 640, .height = 480 }));
}

test "a window takes the application's icon, and a headless engine only validates one" {
    var pixels: [4 * 4 * 4]u8 = @splat(0xff);
    const icon: platform.WindowIcon = .{ .width = 4, .height = 4, .stride = 16, .pixels = &pixels };
    var malformed = icon;
    malformed.pixels = pixels[0..63];

    const windowed = try TestEngine.init(testing.allocator, .{});
    defer windowed.deinit();
    try windowed.setWindowIcon(icon);
    try testing.expectEqual(platform.Size{ .width = 4, .height = 4 }, windowed.platform.windowIconSize(windowed.window).?);
    try testing.expectError(error.InvalidWindowIcon, windowed.setWindowIcon(malformed));

    const headless = try testEngine(.{});
    defer headless.deinit();
    try headless.setWindowIcon(icon);
    try testing.expectError(error.InvalidWindowIcon, headless.setWindowIcon(malformed));
}

test "a window takes a title from content, and refuses one no backend can show" {
    const windowed = try TestEngine.init(testing.allocator, .{});
    defer windowed.deinit();
    const headless = try testEngine(.{});
    defer headless.deinit();

    for ([_]*TestEngine{ windowed, headless }) |engine| {
        try engine.setWindowTitle("Sandbox 3D — Ünïcode");
        try engine.setWindowTitle("");
        try testing.expectError(error.InvalidWindowTitle, engine.setWindowTitle("a\x00b"));
        try testing.expectError(error.InvalidWindowTitle, engine.setWindowTitle("\xff\xfe"));
    }
}

test "a pointer capture is read back from the frame's input, and a headless engine has none" {
    const windowed = try TestEngine.init(testing.allocator, .{});
    defer windowed.deinit();
    try windowed.setPointerCapture(true);
    try testing.expectEqual(@as(?bool, true), windowed.platform.pointerCaptured(windowed.window));
    try windowed.setPointerCapture(false);
    try testing.expectEqual(@as(?bool, false), windowed.platform.pointerCaptured(windowed.window));

    const headless = try testEngine(.{});
    defer headless.deinit();
    try testing.expectError(error.Unsupported, headless.setPointerCapture(true));
}

test "a headless engine has no window, and says so rather than pretending" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    try testing.expect(engine.window.isNone());
    try testing.expectEqual(@as(?platform.WindowInfo, null), engine.windowInfo());
    try testing.expectEqual(@as(?platform.NativeSurfaceHandle, null), engine.nativeSurface());
}

test "a frame of real time produces the right number of simulation steps" {
    const engine = try testEngine(.{ .tick_rate_hz = 60, .max_steps_per_frame = 1000 });
    defer engine.deinit();

    // One millisecond per frame of the null clock. A thousand frames
    // is exactly one second, which at 60Hz is exactly 60 steps and nothing left over.
    engine.platform.setClockStep(.fromMillis(1));

    var steps: u32 = 0;
    for (0..1000) |_| {
        engine.beginFrame();
        while (engine.nextStep()) |_| steps += 1;
        engine.endFrame();
    }

    try testing.expectEqual(@as(u32, 60), steps);
    try testing.expectEqual(@as(u64, 60), engine.stepper.tick);
    try testing.expectEqual(@as(i64, std.time.ns_per_s), engine.elapsed().ns);
    try testing.expectEqual(@as(u64, 1000), engine.frame_index);
}

test "every step in one frame sees the same input" {
    // The reason input is a snapshot rather than a device query. Two steps inside one
    // frame must not disagree about what the player was doing.
    const engine = try testEngine(.{ .tick_rate_hz = 60 });
    defer engine.deinit();
    engine.platform.setClockStep(.fromMillis(100)); // ~6 steps per frame

    try engine.platform.pushEvent(.{ .key_down = .{ .key = .w } });
    engine.beginFrame();

    var steps: u32 = 0;
    while (engine.nextStep()) |step| {
        steps += 1;
        try testing.expect(step.input.isHeld(.w));
    }
    try testing.expect(steps > 1);
    engine.endFrame();
}

test "a quit request stops the loop even if the caller never reads events" {
    // Engine-level handling must not depend on the caller's diligence.
    const engine = try testEngine(.{});
    defer engine.deinit();

    try engine.platform.pushEvent(.quit_requested);
    engine.beginFrame();
    engine.endFrame();

    try testing.expect(engine.shouldQuit());
}

test "the quit event still reaches the caller" {
    // Because a game may want to ask "save first?" rather than exit immediately.
    const engine = try testEngine(.{});
    defer engine.deinit();

    try engine.platform.pushEvent(.quit_requested);
    engine.beginFrame();

    var saw_quit = false;
    while (engine.nextEvent()) |ev| {
        if (ev == .quit_requested) saw_quit = true;
    }
    try testing.expect(saw_quit);
}

test "closing the window quits, but closing a different window does not" {
    const engine = try TestEngine.init(testing.allocator, .{});
    defer engine.deinit();

    const other = try engine.platform.openWindow(.{});
    try engine.platform.pushEvent(.{ .window_closed = .{ .window = other } });
    engine.beginFrame();
    engine.endFrame();
    try testing.expect(!engine.shouldQuit());

    try engine.platform.pushEvent(.{ .window_closed = .{ .window = engine.window } });
    engine.beginFrame();
    engine.endFrame();
    try testing.expect(engine.shouldQuit());
}

test "requestQuit stops the loop" {
    const engine = try testEngine(.{});
    defer engine.deinit();
    try testing.expect(!engine.shouldQuit());
    engine.requestQuit();
    try testing.expect(engine.shouldQuit());
}

test "the frame arena is reusable and does not grow across frames" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    for (0..32) |i| {
        engine.beginFrame();
        const scratch = try engine.frameAllocator().alloc(u8, 1024 * (i + 1));
        @memset(scratch, 0xAB);
        try testing.expectEqual(@as(u8, 0xAB), scratch[scratch.len - 1]);
        engine.endFrame();
    }
    // testing.allocator fails on leak, which is the actual assertion: an arena that was
    // never reset would hold every one of those allocations at teardown.
}

test "a long hitch clamps instead of spiralling" {
    const engine = try testEngine(.{ .tick_rate_hz = 60, .max_steps_per_frame = 4 });
    defer engine.deinit();

    // The debugger was paused, or the machine slept.
    engine.platform.setClockStep(.fromSeconds(10));
    engine.beginFrame();

    var steps: u32 = 0;
    while (engine.nextStep()) |_| steps += 1;
    try testing.expectEqual(@as(u32, 4), steps);
}

test "alpha stays in range and is never fed back into simulation" {
    const engine = try testEngine(.{ .tick_rate_hz = 60 });
    defer engine.deinit();
    engine.platform.setClockStep(.fromNanos(@divTrunc(std.time.ns_per_s, 120)));

    for (0..8) |_| {
        engine.beginFrame();
        while (engine.nextStep()) |_| {}
        const a = engine.alpha();
        try testing.expect(a >= 0.0 and a <= 1.0);
        engine.endFrame();
    }
}

test "the same frame timings produce the same simulation, twice" {
    // I9 at the level a game depends on.
    const run = struct {
        fn go() !struct { ticks: u64, elapsed: i64 } {
            const engine = try TestEngine.init(testing.allocator, .{
                .headless = true,
                .tick_rate_hz = 60,
                .max_steps_per_frame = 1000,
            });
            defer engine.deinit();
            engine.platform.setClockStep(.fromNanos(7_777_777));

            for (0..333) |i| {
                engine.beginFrame();
                if (i % 50 == 0) try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
                while (engine.nextStep()) |_| {}
                engine.endFrame();
            }
            return .{ .ticks = engine.stepper.tick, .elapsed = engine.elapsed().ns };
        }
    }.go;

    const a = try run();
    const b = try run();
    try testing.expectEqual(a.ticks, b.ticks);
    try testing.expectEqual(a.elapsed, b.elapsed);
}

test "a log line carries its frame and the reading the frame already took" {
    // `hardening.md` §9: the stamp is an observation the engine made anyway, measured from its
    // creation, and publishing it costs the frame no clock reading of its own.
    const engine = try testEngine(.{});
    defer engine.deinit();
    defer log_sink.setStamp(.{});
    try testing.expectEqual(log_sink.Stamp{ .frame = 0, .elapsed = .zero }, log_sink.currentStamp());

    engine.platform.setClockStep(.fromMillis(4));
    for (0..3) |frame| {
        const before = engine.platform.clock_ns;
        engine.beginFrame();
        try testing.expectEqual(before + 4 * std.time.ns_per_ms, engine.platform.clock_ns);
        const stamp = log_sink.currentStamp();
        try testing.expectEqual(@as(u64, frame), stamp.frame);
        try testing.expectEqual(engine.platform.clock_ns - engine.started.ns, stamp.elapsed.?.ns);
        engine.endFrame();
    }
}

test "capturing and stamping log lines changes neither the clock readings nor the simulation" {
    // I9 with the sink in the loop: both captures on and every line stamped, against both off.
    // A capture that moved the clock would change the ticks, and one that fed anything back
    // would change the checksum.
    const Outcome = struct { ticks: u64, elapsed: i64, clock: i64, checksum: u64 };
    const run = struct {
        fn go(capture: bool, buffer: []u8) !Outcome {
            log_sink.clear();
            log_sink.resetSession();
            defer {
                log_sink.setCaptureLevel(null);
                log_sink.setSessionLevel(null);
                log_sink.clear();
                log_sink.resetSession();
            }

            // Through the config, because creating an engine applies its log levels: set
            // beforehand, they would be overwritten.
            const engine = try TestEngine.init(testing.allocator, .{
                .headless = true,
                .tick_rate_hz = 60,
                .max_steps_per_frame = 1000,
                .log_level = .err,
                .log_capture = if (capture) .trace else null,
            });
            defer engine.deinit();
            // The session capture is not the engine's; `app.diagnostics` turns it on.
            if (capture) log_sink.setSessionLevel(.trace);
            engine.platform.setClockStep(.fromNanos(7_777_777));

            var checksum: u64 = 0xcbf29ce484222325;
            for (0..333) |i| {
                engine.beginFrame();
                if (i % 50 == 0) try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
                while (engine.nextStep()) |step| {
                    log_sink.logFn(.debug, .engine_test, "tick {d}", .{step.tick});
                    const values = [_]u64{ step.tick, @intFromBool(step.input.isHeld(.space)), @bitCast(step.elapsed.ns) };
                    for (values) |value| checksum = (checksum ^ value) *% 0x100000001b3;
                }
                log_sink.logFn(.debug, .engine_test, "frame {d}", .{engine.frame_index});
                engine.endFrame();
                // Drained every frame, as a host does, so nothing is dropped on the way.
                _ = log_sink.drainSession(buffer);
            }

            if (capture) {
                var last: [1]log_sink.Record = undefined;
                var arena: std.heap.ArenaAllocator = .init(testing.allocator);
                defer arena.deinit();
                const view = try log_sink.readView(arena.allocator(), &last, .{}, log_sink.count() - 1);
                // The last line carries the reading the last frame's delta was made of, measured
                // from creation. Not the clock's latest: this config profiles, and the profiler
                // reads once more to end the frame, after the line was logged.
                try testing.expectEqual(@as(u64, 332), view.records[0].frame);
                try testing.expectEqual(engine.previous.ns - engine.started.ns, view.records[0].elapsed.?.ns);
            } else {
                try testing.expectEqual(@as(usize, 0), log_sink.count());
            }
            return .{
                .ticks = engine.stepper.tick,
                .elapsed = engine.elapsed().ns,
                .clock = engine.platform.clock_ns,
                .checksum = checksum,
            };
        }
    }.go;

    const terminal = log_sink.level();
    defer log_sink.setLevel(switch (terminal) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    });
    defer log_sink.setStamp(.{});
    const buffer = try testing.allocator.alloc(u8, log_sink.session_capacity);
    defer testing.allocator.free(buffer);

    const off = try run(false, buffer);
    const on = try run(true, buffer);
    try testing.expectEqual(off, on);
}

test "the profiler does not change how much simulated time a headless frame carries" {
    // A measurement must not change what it measures. The null clock once advanced per
    // reading, and a profiler reading it about eight times a frame made a headless game
    // simulate about eight steps a frame instead of one. Now a frame is one clock step,
    // whoever reads it: the same frames, profiled or not, produce the same ticks.
    const run = struct {
        fn go(engine: *TestEngine) !struct { ticks: u64, clock: i64 } {
            defer engine.deinit();
            engine.platform.setClockStep(.fromNanos(@divTrunc(std.time.ns_per_s, 60)));
            for (0..120) |_| {
                engine.beginFrame();
                while (engine.nextStep()) |_| {
                    var scope = engine.beginScope("simulate");
                    scope.end();
                }
                try engine.renderFrame(.{}, NothingRecorder{});
                engine.endFrame();
            }
            return .{ .ticks = engine.stepper.tick, .clock = engine.platform.clock_ns };
        }
    }.go;

    const off = try run(try testEngine(.{ .tick_rate_hz = 60, .hot_reload = false }));
    const on = try run(try profiledEngine(.{ .tick_rate_hz = 60, .hot_reload = false }));
    try testing.expectEqual(off, on);
    // 120 frames of a sixtieth of a second, less the rounding of a step to whole nanoseconds.
    try testing.expect(on.ticks >= 119 and on.ticks <= 120);
}

test "the profiler records the frame's own spans, nested and in order" {
    // Hot reload off, so the frame is only `input`: the watcher's span has a test of its
    // own below and would otherwise be the first thing in this one.
    const engine = try profiledEngine(.{ .hot_reload = false });
    defer engine.deinit();
    engine.platform.setClockStep(.fromMillis(1));

    engine.beginFrame();
    {
        var outer = engine.beginScope("simulate");
        defer outer.end();
        var inner = engine.beginScope("physics");
        inner.end();
    }
    engine.endFrame();

    const recorder = engine.profiler().?;
    const frame = recorder.latest().?;
    try testing.expectEqual(@as(u64, 0), frame.index);
    try testing.expectEqual(@as(u16, 0), frame.dropped);
    try testing.expectEqual(@as(u16, 0), frame.unbalanced);

    // `input`, with its pump and its actions inside it, and `assets.pump` are the engine's;
    // the other two are the game's, and they nest inside the frame without either side knowing
    // about the other.
    try testing.expectEqual(@as(usize, 6), frame.spans.len);
    const expected = [_]struct { []const u8, u16 }{
        .{ span.input, 0 },       .{ span.input_pump, 1 }, .{ span.input_actions, 1 },
        .{ span.assets_pump, 0 }, .{ "simulate", 0 },      .{ "physics", 1 },
    };
    for (expected, frame.spans) |want, got| {
        try testing.expectEqualStrings(want[0], recorder.nameOf(got.name));
        try testing.expectEqual(want[1], got.depth);
    }
    // The pump and the actions are the whole of `input`, end to end.
    try testing.expectEqual(frame.spans[0].begin_ns, frame.spans[1].begin_ns);
    try testing.expectEqual(frame.spans[1].end_ns, frame.spans[2].begin_ns);
    try testing.expectEqual(frame.spans[0].end_ns, frame.spans[2].end_ns);
}

test "the content watcher's pass is a span, and only on the frames it runs" {
    var fixture = try ContentFixture.init(content_source);
    defer fixture.deinit();

    const engine = try profiledEngine(.{
        .content_dir = fixture.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
        .hot_reload = true,
        .hot_reload_frames = 3,
    });
    defer engine.deinit();

    var with_content: u32 = 0;
    for (0..6) |_| {
        engine.beginFrame();
        engine.endFrame();
    }

    const recorder = engine.profiler().?;
    var it = recorder.frames();
    while (it.next()) |frame| {
        for (frame.spans) |s| {
            if (std.mem.eql(u8, recorder.nameOf(s.name), span.content)) with_content += 1;
        }
    }
    // On the clock: frames 0 and 3 of six, and no others. Watched, with nothing changing:
    // frame 0's backstop alone.
    try testing.expectEqual(@as(u32, if (engine.watchingContent()) 1 else 2), with_content);
}

test "a render frame is four named spans, and acquire is one of them" {
    const engine = try profiledEngine(.{ .hot_reload = false });
    defer engine.deinit();

    engine.beginFrame();
    try engine.renderFrame(.{}, NothingRecorder{});
    engine.endFrame();

    const recorder = engine.profiler().?;
    const frame = recorder.latest().?;

    var seen: [4]bool = @splat(false);
    for (frame.spans) |s| {
        const name = recorder.nameOf(s.name);
        if (std.mem.eql(u8, name, span.render_acquire)) seen[0] = true;
        if (std.mem.eql(u8, name, span.render_prepare)) seen[1] = true;
        if (std.mem.eql(u8, name, span.render_record)) seen[2] = true;
        if (std.mem.eql(u8, name, span.render_submit)) seen[3] = true;
    }
    for (seen) |ok| try testing.expect(ok);
    try testing.expectEqual(@as(u16, 0), frame.unbalanced);
}

/// A recorder that records nothing, which is all `renderFrame` requires of one. It exists
/// to prove `renderFrame` takes `anytype` for a reason (`render2d.md` §3).
///
/// Its types are the null backend's, not `rhi.CommandBuffer`: `TestEngine` is built on
/// `NullDevice` whatever the build selected, and `rhi.CommandBuffer` is Metal's under
/// `-Drhi=metal` (`hardening.md` §4).
const NothingRecorder = struct {
    pub fn prepare(_: NothingRecorder, _: *rhi.null_backend.CommandBuffer, _: rhi.FrameContext) !void {}
    pub fn record(_: NothingRecorder, _: *rhi.null_backend.RenderPass) !void {}
};

/// A recorder that fails where it is told to, for driving `renderFrame`'s cleanup.
const FailingRecorder = struct {
    at: enum { nowhere, prepare, record },

    pub fn prepare(self: FailingRecorder, _: *rhi.null_backend.CommandBuffer, _: rhi.FrameContext) !void {
        if (self.at == .prepare) return error.InjectedPrepareFailure;
    }
    pub fn record(self: FailingRecorder, _: *rhi.null_backend.RenderPass) !void {
        if (self.at == .record) return error.InjectedRecordFailure;
    }
};

test "only an unavailable surface is a frame the loop may skip" {
    try testing.expect(TestEngine.frameSkippable(error.SurfaceUnavailable));
    for ([_]anyerror{ error.SurfaceLost, error.DeviceLost, error.OutOfMemory, error.ValidationFailed }) |err| {
        try testing.expect(!TestEngine.frameSkippable(err));
    }
}

test "a failed acquisition is returned as it was, opens no frame, and the next frame draws" {
    const engine = try testEngine(.{ .hot_reload = false });
    defer engine.deinit();
    const gpu = engine.gpu;
    const before = gpu.frame_index;

    inline for (.{ error.SurfaceUnavailable, error.SurfaceLost, error.DeviceLost }) |outcome| {
        gpu.faults.begin_frame = outcome;
        engine.beginFrame();
        try testing.expectError(outcome, engine.renderFrame(.{}, NothingRecorder{}));
        engine.endFrame();
        try testing.expect(!gpu.in_frame);
        try testing.expectEqual(before, gpu.frame_index);
    }

    engine.beginFrame();
    try engine.renderFrame(.{}, NothingRecorder{});
    engine.endFrame();
    try testing.expectEqual(before + 1, gpu.frame_index);
    try testing.expectEqual(@as(usize, 0), gpu.violationCount());
}

test "a frame that fails after acquisition is closed, and returns the failure that stopped it" {
    const engine = try testEngine(.{ .hot_reload = false });
    defer engine.deinit();
    const gpu = engine.gpu;

    const Case = struct {
        recorder: FailingRecorder,
        submit: ?rhi.CommandError = null,
        end_frame: ?rhi.FrameError = null,
        expected: anyerror,
    };
    const cases = [_]Case{
        .{ .recorder = .{ .at = .prepare }, .expected = error.InjectedPrepareFailure },
        .{ .recorder = .{ .at = .record }, .expected = error.InjectedRecordFailure },
        .{ .recorder = .{ .at = .nowhere }, .submit = error.DeviceLost, .expected = error.DeviceLost },
        .{ .recorder = .{ .at = .nowhere }, .end_frame = error.DeviceLost, .expected = error.DeviceLost },
        // A cleanup that fails as well does not take the place of what stopped the frame.
        .{ .recorder = .{ .at = .record }, .end_frame = error.OutOfMemory, .expected = error.InjectedRecordFailure },
    };
    for (cases) |case| {
        const before = gpu.frame_index;
        gpu.faults.submit = case.submit;
        gpu.faults.end_frame = case.end_frame;
        engine.beginFrame();
        try testing.expectError(case.expected, engine.renderFrame(.{}, case.recorder));
        engine.endFrame();

        // Acquired, so it counts. Closed, with nothing left recording and every fault spent.
        try testing.expectEqual(before + 1, gpu.frame_index);
        try testing.expect(!gpu.in_frame);
        try testing.expectEqual(@as(usize, 0), gpu.timeline.open.items.len);
        try testing.expect(gpu.faults.submit == null and gpu.faults.end_frame == null);
    }

    engine.beginFrame();
    try engine.renderFrame(.{}, NothingRecorder{});
    engine.endFrame();
    try testing.expectEqual(@as(usize, 0), gpu.violationCount());
}

test "what a frame that failed to finish had submitted is still waited for before its resources go" {
    const engine = try testEngine(.{ .hot_reload = false });
    defer engine.deinit();
    const gpu = engine.gpu;

    const buffer = try gpu.createBuffer(.{ .size = 16, .usage = .{ .vertex = true } });
    const Binds = struct {
        buffer: rhi.BufferHandle,
        pub fn prepare(_: @This(), _: *rhi.null_backend.CommandBuffer, _: rhi.FrameContext) !void {}
        pub fn record(self: @This(), pass: *rhi.null_backend.RenderPass) !void {
            pass.setVertexBuffer(0, self.buffer, 0);
        }
    };

    gpu.faults.end_frame = error.DeviceLost;
    engine.beginFrame();
    try testing.expectError(error.DeviceLost, engine.renderFrame(.{}, Binds{ .buffer = buffer }));
    engine.endFrame();
    gpu.destroyBuffer(buffer);
    try testing.expectEqual(@as(usize, 1), gpu.retiredCount());

    // Round the ring to the failed frame's slot. Its wait, and only its wait, releases it.
    for ([_]usize{ 1, 0 }) |retained| {
        engine.beginFrame();
        try engine.renderFrame(.{}, NothingRecorder{});
        engine.endFrame();
        try testing.expectEqual(retained, gpu.retiredCount());
    }
}

test "a package location outside its base, or no memory to copy one, is refused with nothing left behind" {
    const good: ContentPackage = .{ .base_dir = "/somewhere", .file = "a.fpk", .root = "a" };
    for ([_]ContentPackage{ .{ .file = "../b.fpk", .root = "b" }, .{ .file = "b.fpk", .root = "" } }) |bad|
        try testing.expectError(error.ContentUnavailable, TestEngine.dupePackages(testing.allocator, &.{ good, bad }));
    const copy = struct {
        fn run(gpa: Allocator) !void {
            const out = try TestEngine.dupePackages(gpa, &.{ good, good });
            TestEngine.freePackages(gpa, out);
            gpa.free(out);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, copy.run, .{});
}

test "a requested asset finishes in a later beginFrame on the background pool, and survives a content reload in flight" {
    const source =
        \\foundry:tilegrid foundry:grids.one { source "one.fgrid" }
        \\foundry:tilegrid foundry:grids.two { source "two.fgrid" }
    ;
    var fx = try ContentFixture.init(source);
    defer fx.deinit();
    for ([_][]const u8{ "one.fgrid", "two.fgrid" }, [_]u32{ 3, 5 }) |name, width| {
        var tiles: [15]u16 = @splat(7);
        const bytes = try asset.tilegrid.write(testing.allocator, width, 3, tiles[0 .. width * 3]);
        defer testing.allocator.free(bytes);
        const path = try platform.os.joinPath(testing.allocator, &.{ fx.dir, name });
        defer testing.allocator.free(path);
        try fx.os.writeFile(path, bytes);
    }

    const engine = try profiledEngine(.{
        .content_dir = fx.dir,
        .content = &.{.{ .file = "core.fpk", .root = "." }},
        .background_workers = 2,
        .hot_reload = false,
    });
    defer engine.deinit();

    const one = try engine.assets.request(testing.allocator, .fromString("foundry:grids.one"));
    defer engine.assets.release(one);
    try testing.expect(engine.assets.get(one) == null);
    var frames: u32 = 0;
    while (engine.assets.state(one).? == .pending) : (frames += 1) {
        try testing.expect(frames < 10_000);
        engine.beginFrame();
        engine.endFrame();
        engine.os.sleep(.fromMillis(1));
    }
    try testing.expectEqual(asset.State.ready, engine.assets.state(one).?);
    const grid = engine.assets.payloadOf(one).?.pointer().?;
    try testing.expectEqual(@as(u32, 3), @as(*const asset.TileGrid, @ptrCast(@alignCast(grid))).width);
    // Its finish ran inside the pump's span, before any step could see it.
    try testing.expect(frames >= 1);

    // In flight when the packages are replaced: quiesced, then started again and finished.
    const two = try engine.assets.request(testing.allocator, .fromString("foundry:grids.two"));
    defer engine.assets.release(two);
    engine.beginFrame(); // starts its read
    engine.endFrame();
    engine.reloadContent();
    frames = 0;
    while (engine.assets.state(two).? == .pending) : (frames += 1) {
        try testing.expect(frames < 10_000);
        engine.beginFrame();
        engine.endFrame();
        engine.os.sleep(.fromMillis(1));
    }
    try testing.expectEqual(asset.State.ready, engine.assets.state(two).?);
    try testing.expect(!engine.assets.busy());
}

test "the engine's background tasks run on their own pool, and zero background workers runs them on the caller" {
    const Work = struct {
        allocator: Allocator,
        thread: std.Thread.Id = 0,
        bytes: ?[]u8 = null,

        fn call(erased: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(erased));
            self.thread = std.Thread.getCurrentId();
            self.bytes = self.allocator.alloc(u8, 1024) catch null;
        }
    };

    for ([_]u16{ 0, 2 }) |count| {
        const engine = try TestEngine.init(testing.allocator, .{ .background_workers = count });
        defer engine.deinit();
        try testing.expectEqual(count, engine.background.threadCount());

        var work: Work = .{ .allocator = engine.taskAllocator() };
        var done: core.tasks.Done = .{};
        try engine.tasks().start(.{ .context = &work, .call = Work.call }, &done);
        engine.tasks().wait();
        try testing.expect(done.isSet());
        if (count == 0) try testing.expectEqual(std.Thread.getCurrentId(), work.thread);

        // Made on a background thread, freed here, and counted across both.
        const handle = try engine.registerSharedMemory(engine.taskMemory());
        var it = engine.memory();
        const report = it.next().?;
        try testing.expectEqualStrings("background", report.name);
        try testing.expectEqual(@as(usize, 1024), report.live_bytes);
        engine.taskAllocator().free(work.bytes.?);
        var after = engine.memory();
        try testing.expectEqual(@as(usize, 0), after.next().?.live_bytes);
        engine.unregisterMemory(handle);
    }
}

test "the engine's jobs split over its configured workers, and zero workers is serial" {
    const len = 4_099;
    const Squares = struct {
        out: []u64,

        fn chunk(self: *const @This(), c: core.jobs.Chunk) void {
            for (c.begin..c.end) |i| self.out[i] = @as(u64, i) * i;
        }
    };

    var expected: [len]u64 = undefined;
    for (&expected, 0..) |*v, i| v.* = @as(u64, i) * i;

    for ([_]u16{ 0, 3 }) |count| {
        const engine = try TestEngine.init(testing.allocator, .{ .workers = count });
        defer engine.deinit();
        try testing.expectEqual(count, engine.workers.threadCount());

        var got: [len]u64 = @splat(0);
        const squares: Squares = .{ .out = &got };
        engine.jobs().forChunks(len, 256, &squares, Squares.chunk);
        try testing.expectEqualSlices(u64, &expected, &got);
    }
}

test "a recorder that plans is timed as render.plan and render.write, inside render.prepare" {
    const engine = try profiledEngine(.{ .hot_reload = false });
    defer engine.deinit();
    engine.platform.setClockStep(.fromMillis(1));

    const Planning = struct {
        planned: *bool,

        pub fn plan(self: @This()) !void {
            self.planned.* = true;
        }
        pub fn prepare(self: @This(), _: *rhi.null_backend.CommandBuffer, _: rhi.FrameContext) !void {
            try testing.expect(self.planned.*);
        }
        pub fn record(_: @This(), _: *rhi.null_backend.RenderPass) !void {}
    };

    const Expected = struct { name: []const u8, depth: u16 };
    const planning = [_]Expected{
        .{ .name = span.input, .depth = 0 },
        .{ .name = span.input_pump, .depth = 1 },
        .{ .name = span.input_actions, .depth = 1 },
        .{ .name = span.assets_pump, .depth = 0 },
        .{ .name = span.render_acquire, .depth = 0 },
        .{ .name = span.render_prepare, .depth = 0 },
        .{ .name = span.render_plan, .depth = 1 },
        .{ .name = span.render_write, .depth = 1 },
        .{ .name = span.render_record, .depth = 0 },
        .{ .name = span.render_submit, .depth = 0 },
        .{ .name = span.render_present, .depth = 0 },
    };
    // A recorder with no `plan` keeps the frame's shape from before M12.
    const plain = [_]Expected{
        .{ .name = span.input, .depth = 0 },
        .{ .name = span.input_pump, .depth = 1 },
        .{ .name = span.input_actions, .depth = 1 },
        .{ .name = span.assets_pump, .depth = 0 },
        .{ .name = span.render_acquire, .depth = 0 },
        .{ .name = span.render_prepare, .depth = 0 },
        .{ .name = span.render_record, .depth = 0 },
        .{ .name = span.render_submit, .depth = 0 },
        .{ .name = span.render_present, .depth = 0 },
    };

    var planned = false;
    engine.beginFrame();
    try engine.renderFrame(.{}, Planning{ .planned = &planned });
    engine.endFrame();
    try testing.expect(planned);

    const recorder = engine.profiler().?;
    var frame = recorder.latest().?;
    try testing.expectEqual(planning.len, frame.spans.len);
    for (planning, frame.spans) |e, s| {
        try testing.expectEqualStrings(e.name, recorder.nameOf(s.name));
        try testing.expectEqual(e.depth, s.depth);
    }

    engine.beginFrame();
    try engine.renderFrame(.{}, NothingRecorder{});
    engine.endFrame();
    frame = recorder.latest().?;
    try testing.expectEqual(plain.len, frame.spans.len);
    for (plain, frame.spans) |e, s| {
        try testing.expectEqualStrings(e.name, recorder.nameOf(s.name));
        try testing.expectEqual(e.depth, s.depth);
    }
}

/// A world recorder on the null backend's types: the surface as its only attachment, left
/// where `renderScene` says it must be unless the test tells it to lie.
const SceneWorld = struct {
    fail: enum { nowhere, prepare, record } = .nowhere,
    /// Leaves the surface `present` even when an overlay follows.
    lie: bool = false,
    planned: bool = false,
    color: [1]rhi.command.ColorAttachment = undefined,

    pub fn plan(self: *SceneWorld) !void {
        self.planned = true;
    }
    pub fn prepare(self: *SceneWorld, _: *rhi.null_backend.CommandBuffer, _: rhi.FrameContext) !void {
        if (self.fail == .prepare) return error.InjectedPrepareFailure;
    }
    pub fn passDesc(self: *SceneWorld, frame: rhi.FrameContext, overlay: bool) rhi.RenderPassDesc {
        self.color = .{.{
            .texture = frame.surface_texture,
            .load = .{ .clear = .{ .color = .{ 0, 0, 0, 1 } } },
            .initial_state = .undefined,
            .final_state = if (overlay and !self.lie) .render_target else .present,
        }};
        return .{ .label = "test world", .color = &self.color };
    }
    pub fn record(self: *SceneWorld, _: *rhi.null_backend.RenderPass) !void {
        if (self.fail == .record) return error.InjectedRecordFailure;
    }
};

const SpanAt = struct { []const u8, u16 };

test "renderScene prefers owned frame passes and closes a failed frame" {
    const Owned = struct {
        fail: bool = false,
        recorded: bool = false,
        overlay: bool = false,
        pub fn prepare(_: *@This(), _: *rhi.null_backend.CommandBuffer, _: rhi.FrameContext) !void {}
        pub fn passDesc(_: *@This(), _: rhi.FrameContext, _: bool) rhi.RenderPassDesc {
            @compileError("recordFrame must supersede passDesc");
        }
        pub fn record(_: *@This(), _: *rhi.null_backend.RenderPass) !void {
            @compileError("recordFrame must supersede record");
        }
        pub fn recordFrame(self: *@This(), cmd: *rhi.null_backend.CommandBuffer, frame: rhi.FrameContext, overlay: bool) !void {
            self.recorded = true;
            self.overlay = overlay;
            const first = try cmd.beginRenderPass(.{ .color = &.{.{ .texture = frame.surface_texture, .initial_state = .undefined, .final_state = .render_target }} });
            first.end();
            const second = try cmd.beginRenderPass(.{ .color = &.{.{ .texture = frame.surface_texture, .load = .load, .initial_state = .render_target, .final_state = if (overlay) .render_target else .present }} });
            defer second.end();
            if (self.fail) return error.InjectedRecordFailure;
        }
    };
    const engine = try testEngine(.{ .hot_reload = false });
    defer engine.deinit();
    var world: Owned = .{};
    try engine.renderScene(.{}, &world, NothingRecorder{});
    try testing.expect(world.recorded and world.overlay);
    try engine.renderScene(.{}, &world, null);
    try testing.expect(!world.overlay);
    world.fail = true;
    const before = engine.gpu.frame_index;
    try testing.expectError(error.InjectedRecordFailure, engine.renderScene(.{}, &world, null));
    try testing.expectEqual(before + 1, engine.gpu.frame_index);
    try testing.expect(!engine.gpu.in_frame);
    try testing.expectEqual(@as(usize, 0), engine.gpu.timeline.open.items.len);
    world.fail = false;
    try engine.renderScene(.{}, &world, @as(?NothingRecorder, null));
    try testing.expectEqual(@as(usize, 0), engine.gpu.violationCount());
}

fn expectSpans(engine: *TestEngine, expected: []const SpanAt) !void {
    const recorder = engine.profiler().?;
    const frame = recorder.latest().?;
    try testing.expectEqual(expected.len, frame.spans.len);
    for (expected, frame.spans) |e, s| {
        try testing.expectEqualStrings(e[0], recorder.nameOf(s.name));
        try testing.expectEqual(e[1], s.depth);
    }
    try testing.expectEqual(@as(u16, 0), frame.unbalanced);
}

test "M24 the host times the optional skin seam before ordinary preparation" {
    const engine = try profiledEngine(.{ .hot_reload = false });
    defer engine.deinit();
    const SkinWorld = struct {
        world: SceneWorld = .{},
        skinned: bool = false,
        pub fn plan(self: *@This()) !void {
            try self.world.plan();
        }
        pub fn prepareSkin(self: *@This(), _: anytype, _: rhi.FrameContext) !void {
            try testing.expect(self.world.planned);
            self.skinned = true;
        }
        pub fn prepare(self: *@This(), cmd: *rhi.null_backend.CommandBuffer, frame: rhi.FrameContext) !void {
            try testing.expect(self.skinned);
            try self.world.prepare(cmd, frame);
        }
        pub fn passDesc(self: *@This(), frame: rhi.FrameContext, overlay: bool) rhi.RenderPassDesc {
            return self.world.passDesc(frame, overlay);
        }
        pub fn record(self: *@This(), pass: *rhi.null_backend.RenderPass) !void {
            try self.world.record(pass);
        }
    };
    var world: SkinWorld = .{};
    engine.beginFrame();
    try engine.renderScene(.{}, &world, null);
    engine.endFrame();
    try expectSpans(engine, &.{
        .{ span.input, 0 },       .{ span.input_pump, 1 },   .{ span.input_actions, 1 }, .{ span.assets_pump, 0 },  .{ span.render_acquire, 0 }, .{ span.render_prepare, 0 },
        .{ span.render_plan, 1 }, .{ span.render_write, 1 }, .{ span.render_skin, 2 },   .{ span.render_world, 0 }, .{ span.render_submit, 0 },  .{ span.render_present, 0 },
    });
    try testing.expectEqual(@as(usize, 0), engine.gpu.violationCount());
}

test "a scene frame is the world's pass, then the overlay's, and the surface ends presentable" {
    const engine = try profiledEngine(.{ .hot_reload = false });
    defer engine.deinit();

    var world: SceneWorld = .{};
    engine.beginFrame();
    try engine.renderScene(.{}, &world, NothingRecorder{});
    engine.endFrame();
    try expectSpans(engine, &.{
        .{ span.input, 0 },       .{ span.input_pump, 1 },   .{ span.input_actions, 1 }, .{ span.assets_pump, 0 },    .{ span.render_acquire, 0 }, .{ span.render_prepare, 0 },
        .{ span.render_plan, 1 }, .{ span.render_write, 1 }, .{ span.render_world, 0 },  .{ span.render_overlay, 0 }, .{ span.render_submit, 0 },  .{ span.render_present, 0 },
    });
    try testing.expect(world.planned);

    // No overlay, by literal and by an empty optional: one pass, which presents itself.
    engine.beginFrame();
    try engine.renderScene(.{}, &world, null);
    engine.endFrame();
    const without = [_]SpanAt{
        .{ span.input, 0 },       .{ span.input_pump, 1 },   .{ span.input_actions, 1 }, .{ span.assets_pump, 0 },   .{ span.render_acquire, 0 }, .{ span.render_prepare, 0 },
        .{ span.render_plan, 1 }, .{ span.render_write, 1 }, .{ span.render_world, 0 },  .{ span.render_submit, 0 }, .{ span.render_present, 0 },
    };
    try expectSpans(engine, &without);
    engine.beginFrame();
    try engine.renderScene(.{}, &world, @as(?NothingRecorder, null));
    engine.endFrame();
    try expectSpans(engine, &without);

    try testing.expectEqual(@as(usize, 0), engine.gpu.violationCount());
}

test "a world pass that leaves the surface presentable before an overlay is caught" {
    const engine = try testEngine(.{ .hot_reload = false });
    defer engine.deinit();

    engine.gpu.log_violations = false;
    var world: SceneWorld = .{ .lie = true };
    engine.beginFrame();
    try testing.expectError(error.ValidationFailed, engine.renderScene(.{}, &world, NothingRecorder{}));
    engine.endFrame();
    try testing.expect(engine.gpu.hasViolation(.resource_state));
}

test "a scene frame that fails in either recorder is closed, and returns that failure" {
    const engine = try testEngine(.{ .hot_reload = false });
    defer engine.deinit();
    const gpu = engine.gpu;

    const Case = struct { world: SceneWorld, overlay: FailingRecorder, expected: anyerror };
    const cases = [_]Case{
        .{ .world = .{ .fail = .prepare }, .overlay = .{ .at = .nowhere }, .expected = error.InjectedPrepareFailure },
        .{ .world = .{ .fail = .record }, .overlay = .{ .at = .nowhere }, .expected = error.InjectedRecordFailure },
        .{ .world = .{}, .overlay = .{ .at = .prepare }, .expected = error.InjectedPrepareFailure },
        .{ .world = .{}, .overlay = .{ .at = .record }, .expected = error.InjectedRecordFailure },
    };
    for (cases) |case| {
        var world = case.world;
        const before = gpu.frame_index;
        engine.beginFrame();
        try testing.expectError(case.expected, engine.renderScene(.{}, &world, case.overlay));
        engine.endFrame();
        try testing.expectEqual(before + 1, gpu.frame_index);
        try testing.expect(!gpu.in_frame);
        try testing.expectEqual(@as(usize, 0), gpu.timeline.open.items.len);
    }

    var world: SceneWorld = .{};
    engine.beginFrame();
    try engine.renderScene(.{}, &world, NothingRecorder{});
    engine.endFrame();
    try testing.expectEqual(@as(usize, 0), gpu.violationCount());
}

test "a disabled profiler is not a null pointer the caller has to guard twice" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    // A scope opened against a disabled profiler is legal and does nothing, so a game
    // does not write `if (engine.profiler()) |_|` around its own instrumentation.
    var s = engine.beginScope("simulate");
    s.end();
    try testing.expect(engine.profiler() == null);
}

test "the memory report is what somebody registered, and nothing else" {
    var counter = core.mem.Counted.init("sample", testing.allocator);

    const engine = try testEngine(.{});
    defer engine.deinit();

    // Empty until asked. There is no global allocator, so there is nothing to discover —
    // an engine that reported allocators it found would be reporting a fiction.
    var empty = engine.memory();
    try testing.expect(empty.next() == null);

    const handle = try engine.registerMemory(&counter);
    const bytes = try counter.allocator().alloc(u8, 512);

    var it = engine.memory();
    const report = it.next().?;
    try testing.expectEqualStrings("sample", report.name);
    try testing.expectEqual(@as(usize, 512), report.live_bytes);
    try testing.expectEqual(@as(u64, 1), report.allocations);
    try testing.expect(it.next() == null);

    counter.allocator().free(bytes);
    var after = engine.memory();
    const freed = after.next().?;
    try testing.expectEqual(@as(usize, 0), freed.live_bytes);
    // The peak outlives the free, which is the whole reason a report has two numbers.
    try testing.expectEqual(@as(usize, 512), freed.peak_bytes);

    engine.unregisterMemory(handle);
    var gone = engine.memory();
    try testing.expect(gone.next() == null);
    // Removing a handle twice is a caller mistake that costs nothing to survive.
    engine.unregisterMemory(handle);
}

test "an engine handed a counted allocator counts all of itself" {
    // The composition `registerMemory`'s doc comment recommends, checked rather than
    // asserted: nothing the engine allocates escapes the counter, including the engine
    // struct, so `live_bytes` returns to zero only after `deinit`.
    var engine_memory = core.mem.Counted.init("engine", testing.allocator);

    const engine = try TestEngine.init(engine_memory.allocator(), .{ .headless = true, .profiler = false });
    try testing.expect(engine_memory.live_bytes > 0);
    try testing.expect(engine_memory.allocations > 0);
    try testing.expectEqual(@as(u64, 0), engine_memory.failures);

    engine.deinit();
    try testing.expectEqual(@as(usize, 0), engine_memory.live_bytes);
    try testing.expectEqual(engine_memory.allocations, engine_memory.frees);
}

test "the frame arena's high-water mark survives the reset that empties it" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    try testing.expectEqual(@as(usize, 0), engine.frameArenaHighWater());

    engine.beginFrame();
    _ = try engine.frameAllocator().alloc(u8, 8192);
    engine.endFrame();

    const peak = engine.frameArenaHighWater();
    try testing.expect(peak >= 8192);

    // A quiet frame does not lower it: the question is what per-frame garbage costs at its
    // worst, not what the last frame happened to want.
    engine.beginFrame();
    engine.endFrame();
    try testing.expectEqual(peak, engine.frameArenaHighWater());
}

test "the gpu device comes up and goes down with the engine" {
    const engine = try testEngine(.{});
    defer engine.deinit();

    const caps = engine.gpu.capabilities();
    try testing.expectEqual(rhi.max_bind_groups, caps.max_bind_groups);
    try testing.expectEqual(rhi.max_inline_constant_bytes, caps.max_inline_constant_bytes);
}

test "a window's surface crosses from platform to rhi" {
    // The seam M1 depends on. The null platform backend cannot produce a real surface, so
    // what is checked here is that the handle travels and the device accepts it — the
    // live CAMetalLayer case is exercised by the sandbox.
    const engine = try TestEngine.init(testing.allocator, .{
        .window = .{ .logical_width = 800, .logical_height = 600 },
    });
    defer engine.deinit();

    try testing.expect(!engine.window.isNone());
    const info = engine.windowInfo().?;
    try testing.expect(info.pixel_size.eql(.{ .width = 800, .height = 600 }));
}

test "a resize reaches the rhi surface" {
    const engine = try TestEngine.init(testing.allocator, .{});
    defer engine.deinit();

    try engine.platform.resizeWindow(engine.window, .{ .width = 640, .height = 480 }, 2.0);
    engine.beginFrame();
    engine.endFrame();

    try testing.expect(engine.gpu.surface_size.eql(.{ .width = 1280, .height = 960 }));
}

test "environment marshalling produces borrowed pairs" {
    // Cannot construct a `std.process.Init` in a test, so this checks the shape the
    // engine actually consumes: `Os` reads only what it was given, and nothing else.
    const env = [_]platform.os.EnvVar{
        .{ .name = "HOME", .value = "/home/tester" },
    };
    const engine = try testEngine(.{ .env = &env, .app_name = "engine-test" });
    defer engine.deinit();

    try testing.expectEqualStrings("/home/tester", engine.os.envVar("HOME").?);
    try testing.expectEqual(@as(?[]const u8, null), engine.os.envVar("PATH"));
}

// -- actions in the frame (`input.md` §9) -------------------------------------------

const input_source =
    \\foundry:input_context foundry:context.walk { priority 10 }
    \\foundry:input_action foundry:action.jump {
    \\    kind "button"
    \\    contexts [ foundry:context.walk ]
    \\    bindings [ { source "key.space" } ]
    \\}
    \\foundry:input_action foundry:action.look {
    \\    kind "delta"
    \\    contexts [ foundry:context.walk ]
    \\    bindings [ { source "mouse.motion" } ]
    \\}
;

/// `input_source` with an action added, one removed and the walk's priority moved, as an
/// edit would.
const input_source_edited =
    \\foundry:input_context foundry:context.walk { priority 5 }
    \\foundry:input_action foundry:action.jump {
    \\    kind "button"
    \\    contexts [ foundry:context.walk ]
    \\    bindings [ { source "key.space" } ]
    \\}
    \\foundry:input_action foundry:action.crouch {
    \\    kind "button"
    \\    contexts [ foundry:context.walk ]
    \\    bindings [ { source "key.c" } ]
    \\}
;

const walk_ctx = core.ContentId.fromString("foundry:context.walk");
const jump_action = core.ContentId.fromString("foundry:action.jump");
const look_action = core.ContentId.fromString("foundry:action.look");

fn inputEngine(fx: *const ContentFixture, extra: Config) !*TestEngine {
    var c = extra;
    c.content_dir = fx.dir;
    c.content = &.{.{ .file = "core.fpk", .root = "." }};
    const engine = try testEngine(c);
    errdefer engine.deinit();
    try engine.actions.enable(walk_ctx);
    return engine;
}

test "a headless engine's steps see the tick view: a press reaches exactly one step" {
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    const engine = try inputEngine(&fx, .{});
    defer engine.deinit();

    // Three steps in one frame: the first sees the press, the rest see it held.
    engine.platform.setClockStep(.fromMillis(50));
    try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
    engine.beginFrame();
    try testing.expect(engine.actionFrame().state(jump_action).pressed);
    var steps: u32 = 0;
    var presses: u32 = 0;
    var raw_presses: u32 = 0;
    while (engine.nextStep()) |step| {
        steps += 1;
        const s = step.actions.state(jump_action);
        try testing.expect(s.held);
        if (s.pressed) presses += 1;
        if (step.tick_input.wasPressed(.space)) raw_presses += 1;
        // `Step.input` is the frame's snapshot, unchanged: every step sees the edge there.
        try testing.expect(step.input.wasPressed(.space));
    }
    engine.endFrame();
    try testing.expect(steps >= 2);
    try testing.expectEqual(@as(u32, 1), presses);
    try testing.expectEqual(@as(u32, 1), raw_presses);

    // Frames with no step: a release and motion in each, summed into the next step.
    engine.platform.setClockStep(.fromMillis(1));
    try engine.platform.pushEvent(.{ .key_up = .{ .key = .space } });
    var seen = false;
    var motion: f32 = 0;
    for (0..40) |i| {
        if (i < 4) {
            try engine.platform.pushEvent(.{ .mouse_moved = .{ .delta = .{ .x = 2, .y = 0 } } });
            motion += 2;
        }
        engine.beginFrame();
        while (engine.nextStep()) |step| {
            const s = step.actions.state(jump_action);
            if (!seen) {
                try testing.expect(s.released and !s.held and !s.pressed);
                try testing.expect(step.tick_input.wasReleased(.space));
                try testing.expectEqual(motion, step.actions.state(look_action).value.x);
                try testing.expectEqual(motion, step.tick_input.mouse.motion.x);
                seen = true;
            } else {
                try testing.expect(!s.released);
                try testing.expect(!step.actions.state(look_action).held);
            }
        }
        engine.endFrame();
    }
    try testing.expect(seen);
}

test "the table's input sources follow the frame and the step being simulated" {
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    const engine = try inputEngine(&fx, .{});
    defer engine.deinit();
    // Taken once: the borrows keep their addresses for the engine's life.
    const sources = engine.inputSources();

    engine.platform.setClockStep(.fromMillis(50));
    try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
    engine.beginFrame();
    try testing.expect(sources.frame.actions.state(jump_action).pressed);
    try testing.expect(sources.frame.input.wasPressed(.space));
    var steps: u32 = 0;
    while (engine.nextStep()) |_| {
        // The step's view is the sources' tick view, and only the first sees the press.
        const first = steps == 0;
        try testing.expectEqual(first, sources.tick.actions.state(jump_action).pressed);
        try testing.expectEqual(first, sources.tick.input.wasPressed(.space));
        try testing.expect(sources.tick.actions.state(jump_action).held);
        steps += 1;
    }
    engine.endFrame();
    try testing.expect(steps >= 2);
    try testing.expect(sources.actions.isEnabled(walk_ctx));
    try testing.expect(sources.map.action(jump_action) != null);
    var buf: [platform.key.label_capacity]u8 = undefined;
    // The null platform labels a key by its own name.
    try testing.expectEqualStrings("space", sources.keyLabel(.space, &buf));
}

test "a reload keeps held state: no press invented, no release lost" {
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    const engine = try inputEngine(&fx, .{});
    defer engine.deinit();

    try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
    engine.beginFrame();
    try testing.expect(engine.actionFrame().state(jump_action).pressed);
    engine.endFrame();

    try fx.rewrite(input_source_edited);
    engine.reloadContent();
    try testing.expectEqual(@as(usize, 2), engine.inputMap().actions.len);
    try testing.expect(engine.actions.isEnabled(walk_ctx));
    // Until the next evaluation, the frame is the old one matched by ID.
    try testing.expect(engine.actionFrame().state(jump_action).held);

    engine.beginFrame();
    const after = engine.actionFrame().state(jump_action);
    try testing.expect(after.held and !after.pressed and !after.released);
    try testing.expect(!engine.actionFrame().state(core.ContentId.fromString("foundry:action.crouch")).held);
    engine.endFrame();

    try engine.platform.pushEvent(.{ .key_up = .{ .key = .space } });
    engine.beginFrame();
    try testing.expect(engine.actionFrame().state(jump_action).released);
    engine.endFrame();
}

test "an engine with no actions steps with an empty frame, and one with input off reads none" {
    const plain = try testEngine(.{});
    defer plain.deinit();
    plain.platform.setClockStep(.fromMillis(20));
    plain.beginFrame();
    const step = plain.nextStep().?;
    try testing.expectEqual(@as(u16, 0), step.actions.count);
    plain.endFrame();

    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    const off = try inputEngine(&fx, .{ .input = .{ .enabled = false } });
    defer off.deinit();
    try testing.expectEqual(@as(usize, 0), off.inputMap().actions.len);
    try off.platform.pushEvent(.{ .key_down = .{ .key = .space } });
    off.platform.setClockStep(.fromMillis(20));
    off.beginFrame();
    const s = off.nextStep().?;
    try testing.expectEqual(@as(u16, 0), s.actions.count);
    // The raw tick view is there either way.
    try testing.expect(s.tick_input.wasPressed(.space));
    off.endFrame();
}

test "the blocking a game sets is applied from the next evaluation" {
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    const engine = try inputEngine(&fx, .{});
    defer engine.deinit();

    engine.setInputBlocked(.{ .keyboard = true });
    try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
    engine.beginFrame();
    try testing.expect(!engine.actionFrame().state(jump_action).held);
    try testing.expect(engine.input.isHeld(.space));
    engine.endFrame();

    engine.setInputBlocked(.{});
    engine.beginFrame();
    try testing.expect(engine.actionFrame().state(jump_action).held);
    engine.endFrame();
}

test "the configured motion mode reaches the platform" {
    const raw = try testEngine(.{});
    defer raw.deinit();
    try testing.expectEqual(platform.MotionMode.raw, raw.platform.motion_mode);
    const system = try testEngine(.{ .captured_motion = .system });
    defer system.deinit();
    try testing.expectEqual(platform.MotionMode.system, system.platform.motion_mode);
}

test "an output added or lost reaches the game through nextEvent" {
    const engine = try testEngine(.{});
    defer engine.deinit();
    const Silence = struct {
        fn fill(_: ?*anyopaque, out: []f32) void {
            @memset(out, 0);
        }
    };
    const phones = (try engine.platform.addOutput("Headphones", false)).?;
    const device = try engine.platform.openAudio(.{ .callback = Silence.fill, .output = phones });
    defer engine.platform.closeAudio(device);

    engine.beginFrame();
    var changed: u32 = 0;
    while (engine.nextEvent()) |ev| {
        if (ev == .audio_outputs_changed) changed += 1;
    }
    try testing.expectEqual(@as(u32, 1), changed);
    engine.endFrame();

    try engine.platform.removeOutput(phones);
    engine.beginFrame();
    const lost = engine.nextEvent().?;
    try testing.expect(lost == .audio_output_lost);
    try testing.expect(lost.audio_output_lost.device.eql(device));
    try testing.expect(engine.nextEvent().? == .audio_outputs_changed);
    try testing.expect(engine.nextEvent() == null);
    engine.endFrame();
}

const strings_source =
    \\foundry:locale foundry:locale.en { tag "en" name "English" decimal "." group "," plural [ { category "one" rule "i = 1 and v = 0" } ] }
    \\foundry:locale foundry:locale.pl {
    \\    tag "pl" name "Polski" decimal "," group "\u{a0}" group_min 2
    \\    plural [ { category "one" rule "i = 1 and v = 0" } { category "few" rule "v = 0 and i % 10 = 2..4 and i % 100 != 12..14" } ]
    \\}
    \\foundry:string_table foundry:strings.en {
    \\    domain foundry:words locale "en" base true
    \\    messages [ { key "menu.play" text "Play" } { key "hud.lit" text "{n, plural, one {# beacon} other {# beacons}}" } ]
    \\}
    \\foundry:string_table foundry:strings.pl {
    \\    domain foundry:words locale "pl"
    \\    messages [ { key "menu.play" text "Graj" } { key "hud.lit" text "{n, plural, one {# latarnia} few {# latarnie} other {# latarni}}" } ]
    \\}
;

/// `strings_source` with a Georgian language added, as a mod would bring it.
const strings_with_georgian = strings_source ++
    \\
    \\foundry:locale foundry:locale.ka { tag "ka" name "ქართული" decimal "," group "\u{a0}" plural [ { category "one" rule "n = 1" } ] }
    \\foundry:string_table foundry:strings.ka { domain foundry:words locale "ka" messages [ { key "menu.play" text "თამაში" } ] }
;

const words: locale.Domain = .of("foundry:words");

fn word(engine: *TestEngine, buf: []u8, key: []const u8, args: []const locale.Arg) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    try engine.formatString(&w, words, key, args);
    return w.buffered();
}

test "with no preference the system's languages choose, and with neither every base" {
    var fx = try ContentFixture.init(strings_source);
    defer fx.deinit();
    const engine = try testEngine(.{ .content_dir = fx.dir, .content = &.{.{ .file = "core.fpk", .root = "." }} });
    defer engine.deinit();
    var buf: [64]u8 = undefined;

    // The null platform lists no language until a test scripts one.
    try testing.expect(engine.chosenLocale() == null);
    try testing.expectEqualStrings("Play", try word(engine, &buf, "menu.play", &.{}));
    try testing.expectEqual(@as(usize, 2), engine.strings().locales.len);

    // The OS's list changes: the engine reads it again on the frame it hears, and the words
    // are Polish in that frame, with no reload.
    const content = engine.contentGeneration();
    const before = engine.stringGeneration();
    try engine.platform.setPreferredLocales(&.{ "de-DE", "pl-PL", "en-US" });
    engine.beginFrame();
    try testing.expect(engine.nextEvent().? == .locales_changed);
    try testing.expectEqualStrings("pl", engine.chosenLocale().?.tag);
    try testing.expectEqualStrings("Graj", try word(engine, &buf, "menu.play", &.{}));
    try testing.expectEqualStrings("3 latarnie", try word(engine, &buf, "hud.lit", &.{.int("n", 3)}));
    engine.endFrame();
    try testing.expect(engine.stringGeneration() != before);
    try testing.expectEqual(content, engine.contentGeneration());
}

test "a chosen language overrides the system's, live, and empty returns to it" {
    var fx = try ContentFixture.init(strings_source);
    defer fx.deinit();
    const engine = try testEngine(.{ .content_dir = fx.dir, .content = &.{.{ .file = "core.fpk", .root = "." }}, .locale = "en" });
    defer engine.deinit();
    try engine.platform.setPreferredLocales(&.{"pl"});
    engine.beginFrame();
    engine.endFrame();
    var buf: [64]u8 = undefined;
    // The preference given at start wins over the system's list.
    try testing.expectEqualStrings("en", engine.chosenLocale().?.tag);
    try testing.expectEqualStrings("1 beacon", try word(engine, &buf, "hud.lit", &.{.int("n", 1)}));

    const content = engine.contentGeneration();
    const before = engine.stringGeneration();
    try engine.setLocale("");
    try testing.expectEqualStrings("", engine.localePreference());
    try testing.expectEqualStrings("Graj", try word(engine, &buf, "menu.play", &.{}));
    try testing.expect(engine.stringGeneration() != before);
    try testing.expectEqual(content, engine.contentGeneration());

    try engine.setLocale("EN");
    try testing.expectEqualStrings("en", engine.chosenLocale().?.tag);

    // Not a tag: refused, and nothing changes.
    try testing.expectError(error.InvalidLocale, engine.setLocale("English please"));
    try testing.expectEqualStrings("EN", engine.localePreference());

    try engine.setLocale("qps-ploc");
    try testing.expect(engine.chosenLocale() == null);
    try testing.expectEqualStrings("[PĺåýPĺ]", try word(engine, &buf, "menu.play", &.{}));
}

test "a language its mod took away is kept but skipped, and comes back with the mod" {
    var fx = try ContentFixture.init(strings_with_georgian);
    defer fx.deinit();
    const engine = try testEngine(.{ .content_dir = fx.dir, .content = &.{.{ .file = "core.fpk", .root = "." }}, .locale = "ka" });
    defer engine.deinit();
    try engine.platform.setPreferredLocales(&.{"pl"});
    engine.beginFrame();
    engine.endFrame();
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("თამაში", try word(engine, &buf, "menu.play", &.{}));

    // The mod goes: the preference stays as set, and the system's list decides.
    try fx.rewrite(strings_source);
    engine.reloadContent();
    try testing.expectEqualStrings("ka", engine.localePreference());
    try testing.expectEqualStrings("pl", engine.chosenLocale().?.tag);
    try testing.expectEqualStrings("Graj", try word(engine, &buf, "menu.play", &.{}));

    // It comes back: so does its language, with no word from the game.
    const before = engine.stringGeneration();
    try fx.rewrite(strings_with_georgian);
    engine.reloadContent();
    try testing.expectEqualStrings("ka", engine.chosenLocale().?.tag);
    try testing.expect(engine.stringGeneration() != before);
}

test "a configured locale that is not a tag is read as the system's" {
    var fx = try ContentFixture.init(strings_source);
    defer fx.deinit();
    const engine = try testEngine(.{ .content_dir = fx.dir, .content = &.{.{ .file = "core.fpk", .root = "." }}, .locale = "pl_PL!" });
    defer engine.deinit();
    try testing.expectEqualStrings("", engine.localePreference());
    try testing.expect(engine.chosenLocale() == null);
}

/// A user data directory of a test's own, for the bindings file.
const UserData = struct {
    tmp: testing.TmpDir,
    buf: [std.Io.Dir.max_path_bytes]u8 = undefined,
    env: [3]platform.os.EnvVar = undefined,

    fn init(self: *UserData) !void {
        self.tmp = testing.tmpDir(.{});
        const home = self.buf[0..try self.tmp.dir.realPath(testing.io, &self.buf)];
        self.env = .{
            .{ .name = "HOME", .value = home },
            .{ .name = "XDG_DATA_HOME", .value = home },
            .{ .name = "APPDATA", .value = home },
        };
    }

    fn deinit(self: *UserData) void {
        self.tmp.cleanup();
    }
};

test "saveBindings writes the file and applies it, and the next engine starts with it" {
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    var user: UserData = .{ .tmp = undefined };
    try user.init();
    defer user.deinit();

    const engine = try inputEngine(&fx, .{ .env = &user.env, .app_name = "bindings-test" });
    defer engine.deinit();
    try testing.expectEqual(@as(?input_bindings.Problem, null), engine.bindingsProblem());
    try testing.expectEqual(@as(usize, 0), engine.bindings().slice().len);

    // Jump moves to J while Space is held: held stays held through the change.
    try engine.platform.pushEvent(.{ .key_down = .{ .key = .space } });
    engine.beginFrame();
    engine.endFrame();
    var mine: input.Overrides = .empty;
    defer mine.deinit(testing.allocator);
    try mine.set(testing.allocator, jump_action, &.{.{ .source = .{ .key = .j } }});
    try testing.expectEqual(BindingsSaved.written, try engine.saveBindings(&mine));
    try testing.expect(engine.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .j }));
    try testing.expect(engine.defaultInputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .space }));
    try testing.expect(engine.actionFrame().state(jump_action).held);
    // The next frame's evaluation uses it: Space no longer holds Jump, and J presses it.
    engine.beginFrame();
    try testing.expect(engine.actionFrame().state(jump_action).released);
    engine.endFrame();
    try engine.platform.pushEvent(.{ .key_down = .{ .key = .j } });
    engine.beginFrame();
    try testing.expect(engine.actionFrame().state(jump_action).pressed);
    engine.endFrame();

    // A second engine on the same user data starts with it.
    const next = try inputEngine(&fx, .{ .env = &user.env, .app_name = "bindings-test" });
    defer next.deinit();
    try testing.expectEqual(@as(usize, 1), next.bindings().slice().len);
    try testing.expect(next.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .j }));

    // An override nobody can spell is refused, and nothing changes.
    var odd: input.Overrides = .empty;
    defer odd.deinit(testing.allocator);
    try odd.set(testing.allocator, core.ContentId.fromString("nowhere:action.x"), &.{});
    try testing.expectError(error.UnknownAction, engine.saveBindings(&odd));
    try testing.expectEqual(@as(usize, 1), engine.bindings().slice().len);

    // Reset: an empty set removes the override, and the defaults stand again.
    const none: input.Overrides = .empty;
    try testing.expectEqual(BindingsSaved.written, try engine.saveBindings(&none));
    try testing.expect(engine.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .space }));
    try testing.expectEqual(@as(usize, 0), engine.bindings().slice().len);
}

test "a rebinding is saved in the bindings file, applies, and its defaults go back" {
    const rebinding = @import("rebinding.zig");
    const gpa = testing.allocator;
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    var user: UserData = .{ .tmp = undefined };
    try user.init();
    defer user.deinit();
    const engine = try inputEngine(&fx, .{ .env = &user.env, .app_name = "rebinding-test" });
    defer engine.deinit();

    var r: rebinding.Rebinding = .{};
    try testing.expect(r.begin(engine.inputMap(), jump_action, .keyboard, &.{}));
    try engine.platform.pushEvent(.{ .key_down = .{ .key = .j } });
    engine.beginFrame();
    const change = r.feed(&engine.input, engine.inputMap()).change;
    engine.endFrame();
    try testing.expectEqual(BindingsSaved.written, try rebinding.save(gpa, engine, &change));
    try testing.expect(engine.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .j }));
    {
        const next = try inputEngine(&fx, .{ .env = &user.env, .app_name = "rebinding-test" });
        defer next.deinit();
        try testing.expect(next.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .j }));
    }
    try testing.expectEqual(BindingsSaved.written, try rebinding.save(gpa, engine, &rebinding.restore_defaults));
    try testing.expect(engine.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .space }));
    try testing.expectEqual(@as(usize, 0), engine.bindings().slice().len);
}

test "a read-only run applies its bindings and leaves the file, which keeps actions the content lacks" {
    var fx = try ContentFixture.init(input_source);
    defer fx.deinit();
    var user: UserData = .{ .tmp = undefined };
    try user.init();
    defer user.deinit();

    // A mod's action the content does not have, written by an earlier run.
    {
        const os = try platform.Os.init(testing.allocator, .{ .env = &user.env, .app_name = "bindings-test" });
        defer os.deinit();
        const root = try os.userDataDirAlloc(testing.allocator);
        defer testing.allocator.free(root);
        try os.createDirPath(root);
        var store = try input_bindings.Store.open(testing.allocator, os, root, true);
        defer store.deinit(testing.allocator);
        var written = try store.write(testing.allocator, &.{.{ .action = "mod:action.cast", .bindings = &.{.{ .source = "key.q" }} }}, &.{});
        written.deinit();
    }

    const quiet = try inputEngine(&fx, .{ .env = &user.env, .app_name = "bindings-test", .input = .{ .persist_bindings = false } });
    defer quiet.deinit();
    try testing.expectEqual(@as(usize, 1), quiet.bindings().slice().len);
    var mine: input.Overrides = .empty;
    defer mine.deinit(testing.allocator);
    try mine.set(testing.allocator, jump_action, &.{.{ .source = .{ .key = .j } }});
    try testing.expectEqual(BindingsSaved.read_only, try quiet.saveBindings(&mine));
    try testing.expect(quiet.inputMap().action(jump_action).?.bindings()[0].source.eql(.{ .key = .j }));
    // The mod's override was not mentioned, and that is not a reset.
    try testing.expectEqual(@as(usize, 2), quiet.bindings().slice().len);

    // The file is as it was: a new engine sees the mod's override alone.
    const loud = try inputEngine(&fx, .{ .env = &user.env, .app_name = "bindings-test" });
    defer loud.deinit();
    try testing.expectEqual(@as(usize, 1), loud.bindings().slice().len);
    try testing.expectEqual(BindingsSaved.written, try loud.saveBindings(&mine));
    // Written without mentioning it, the mod's action is kept on disk.
    const again = try inputEngine(&fx, .{ .env = &user.env, .app_name = "bindings-test" });
    defer again.deinit();
    try testing.expectEqual(@as(usize, 2), again.bindings().slice().len);
    try testing.expect(again.bindings().get(core.ContentId.fromString("mod:action.cast")) != null);
}
