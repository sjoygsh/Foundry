const std = @import("std");

/// Describing a release, shared with any game that consumes Foundry (`distribution.md` §3).
/// Re-exported so a consumer's `build.zig` reaches it as `@import("foundry").release`.
pub const release = @import("tools/distribution/release.zig");

/// The module layering from ADR-0007, expressed as data.
///
/// This table *is* the enforcement mechanism for Invariant I7. A module can only
/// `@import` what is listed in its `deps`, because that is all the build graph grants
/// it — so a layering violation is a compile error naming the offending import, not a
/// code review finding. Zig additionally refuses to import a file outside a module's
/// own directory, which closes the obvious workaround.
///
/// One nuance, verified rather than assumed: the error fires at the point of *use*.
/// Zig analyses top-level declarations lazily, so an undeclared import that nothing
/// references is never resolved and compiles clean. That is harmless — a dead import
/// grants no access — but it means the guarantee is "you cannot use what you were not
/// given", not "you cannot type it".
///
/// Dependencies point downward only. Modules are declared in dependency order.
/// If a new subsystem does not fit here, that is a signal to re-examine the subsystem
/// or the layering explicitly — not to add a sideways dependency.
const Module = struct {
    name: []const u8,
    deps: []const []const u8 = &.{},
};

const layering = [_]Module{
    // L0 — std only.
    .{ .name = "core" },

    // L1 — SDL3 lives ONLY here (ADR-0002).
    .{ .name = "platform", .deps = &.{"core"} },

    // L1 — schemas, content, packages (docs/design/content-schemas.md). Note what it
    // does *not* get, and that this is the interesting part: `platform`. `data` cannot
    // open a file. The parser is handed bytes and resolves `@import` through a
    // caller-supplied callback, which makes the whole content pipeline a pure function —
    // hermetically testable, deterministic (I9), and safe on untrusted input without
    // wondering what it might read. That fell out of ADR-0007 rather than being designed.
    .{ .name = "data", .deps = &.{"core"} },

    // L1 — collision, not dynamics (ADR-0022, docs/design/tilemaps-and-collision.md).
    // `core` alone, and the shortness of that list is the design: no entities, because
    // `scene` is above it; no content, because a grid's arrays are borrowed from whoever
    // loaded them; no `platform`, so there is no clock to read (I9 rule 4) and nothing to
    // open. A collision module that needed any of the three would be announcing that it had
    // grown into a physics engine.
    .{ .name = "physics2d", .deps = &.{"core"} },

    // L1 — 3D collision and the character controller, no dynamics (ADR-0051,
    // docs/design/collision3d.md). `core` alone, for `physics2d`'s reasons: no `asset`, because
    // geometry arrives as values the world copies (ADR-0057); no `scene`, because a body carries
    // an opaque `u64`; no `platform`, so there is no clock to read (I9). It shares no code with
    // `physics2d`: the two solve different geometry.
    .{ .name = "physics3d", .deps = &.{"core"} },

    // L1 — skeletal animation as sampled poses (ADR-0058, docs/design/animation3d.md). `core`
    // alone, for `physics3d`'s reasons: no `asset`, because a skeleton and a clip arrive as
    // values the caller owns; no `scene`, because playback state is the caller's; no `rhi` or
    // `render3d`, because a pose is not a rendering concept; no `platform`, so there is no
    // clock to read (I9). It samples, blends and skins, and allocates nothing.
    .{ .name = "anim", .deps = &.{"core"} },

    // L1 — particles as a simulation below the renderers (ADR-0064, docs/design/particles.md).
    // `core` alone, for `anim`'s reasons: no `asset`, because a description arrives as a value
    // `render3d` converts from the record `asset` decodes; no `scene`, because a running emitter
    // is its owner's; no renderer, so `render2d` could draw it as well; no `platform`, so there
    // is no clock to read (I9).
    .{ .name = "particles", .deps = &.{"core"} },

    // L1 — navigation meshes built from collision triangles (ADR-0069,
    // docs/design/navigation.md). `core` alone, for `physics3d`'s reasons: no `asset`, because
    // geometry arrives as values the build copies; no `physics3d`, because collision and
    // navigation change for different reasons and share content, not code; no `scene`, no
    // renderer and no `platform`, so a build is a function of its inputs (I9).
    .{ .name = "nav", .deps = &.{"core"} },

    // L1 — the immediate-mode UI kernel (ADR-0024, docs/design/ui.md). `platform` for the
    // input snapshot it is handed; `core` for maths and logging. **No `render2d`**, which
    // is the decision rather than an omission: the kernel emits a draw list and something
    // above walks it, so the whole interaction model tests with no device, no window and
    // no frame. A `ui` that could see a renderer would be a `ui` nobody could test.
    .{ .name = "ui", .deps = &.{ "core", "platform" } },

    // L2 — Metal/Vulkan/D3D live ONLY here (ADR-0003).
    .{ .name = "rhi", .deps = &.{ "core", "platform" } },

    // L2 — assets. The module with both a filesystem and the content model, which makes
    // it the seam between them: `data` cannot open a file and `render2d` should not, so
    // opening files on content's behalf is this module's job (docs/design/assets.md).
    .{ .name = "asset", .deps = &.{ "core", "data", "platform", "anim" } },

    // L2 — what is installed, and in what order it loads (ADR-0027,
    // docs/design/public-abi.md §12). `data` to read a manifest out of a compiled package,
    // `platform` to list a directory and read a file — the same pair `asset` has, for the
    // same reason: `data` cannot open a file and the answer is in files.
    //
    // **Below `app`, not above it**, which is the decision rather than an accident: a Tier 1
    // mod list must be computable by a game that loads no code at all, and its output is
    // exactly the ordered list `app.Config.content` already takes. No `abi` and no library
    // loading — this module says which library a manifest names and never opens one.
    .{ .name = "mod", .deps = &.{ "core", "data", "platform" } },

    // L2 — actions and contexts as content (ADR-0087, docs/design/input.md §6). `platform` for
    // the snapshot actions are read from and the names a binding spells; `data` for the records,
    // whose meaning this module owns as `mod` owns `foundry:mod`. No device and no thread, so
    // every rule tests with no window. Not `platform`, which has no `data`; not `app`, because
    // `author` registers these records and cannot see `app`; not `asset`, because nothing here
    // is loaded.
    .{ .name = "input", .deps = &.{ "core", "data", "platform" } },

    // L2 — strings and the languages they are formatted for, as content (ADR-0099,
    // docs/design/localization.md §3.1). `data` for `foundry:locale` and, from Step 3,
    // `foundry:string_table`, whose meaning this module owns as `input` owns its actions'.
    // **No `platform`:** it draws nothing, reads no device and keeps no clock; the OS's
    // preferred languages are `app`'s to read and hand down (Step 4). Not `app`, because
    // `author` refuses a bad rule or message at its line and cannot see `app`.
    .{ .name = "locale", .deps = &.{ "core", "data" } },

    // L2 — authenticated network sessions (ADR-0044/0045,
    // docs/design/networking.md). `platform` is present for its authenticated
    // streams (`platform.Transport`, Step 2); the module owns checked limits,
    // runtime channel descriptors, the wire codec and, since Step 3, the
    // `Service` that admits peers over those streams. It cannot see a world,
    // content store, application or public ABI, so no codec can grow into a
    // private gameplay path.
    .{ .name = "net", .deps = &.{ "core", "platform" } },

    // L3 — the game-facing 2D renderer (docs/design/render2d.md). Note what it does
    // *not* get: `platform`. The renderer neither opens files nor reads input; `asset`
    // hands it decoded images and the game hands it draw calls.
    .{ .name = "render2d", .deps = &.{ "core", "rhi", "asset" } },

    // L3 — the game-facing 3D renderer (ADR-0054, docs/design/render3d.md). It owns GPU
    // mesh residency, camera projection and the depth/MSAA targets, while `asset` owns the
    // validated CPU mesh and `rhi` owns every backend object.
    .{ .name = "render3d", .deps = &.{ "core", "rhi", "asset", "anim", "particles" } },

    // L3 — entities, components, systems and world state (docs/design/entity-storage.md).
    // ADR-0007 allows `asset` as well; it is not taken, because nothing here acquires one
    // — a `sprite` component holds a texture's content id and the rendering system above
    // resolves it. A dependency a module does not use is a claim the build cannot check.
    //
    // What it does *not* get is the interesting part again: no `platform`, so a simulation
    // can read neither a clock nor an input device, and no filesystem to save a world
    // through. Both fall out of the layering, and both are what I9 would have asked for
    // anyway.
    .{ .name = "scene", .deps = &.{ "core", "data", "anim" } },

    // L3 — the mixer, its voices, and sounds as content (ADR-0023, docs/design/audio.md).
    // `platform` because the device is down there and the mixer is what opens it; `asset`
    // because a sound is decoded content. What it does *not* get is the point: no `scene`
    // and no `render2d`, both of which are L3 beside it, so a system cannot reach the
    // mixer even by accident — which is how audio's nondeterminism is kept out of the
    // simulation structurally rather than by a rule someone has to remember (I9).
    .{ .name = "audio", .deps = &.{ "core", "platform", "asset" } },

    // L4 — authoring: reading a package as text, and compiling one (ADR-0042,
    // docs/design/editor.md). Beside `app` rather than inside it, because a tool that
    // authors content is not the engine that runs it: `fpack` and the editor both consume
    // this module, and a game that never opens a source file never builds it.
    //
    // What it does *not* get is the decision, as it is for `ui`: no `rhi`, no `render2d`,
    // no `ui` and no `audio`. Authoring reads text and writes packages, so a workspace
    // unit-tests with no device, no window and no frame. `asset`, `mod` and `scene` are
    // here because the schemas a package's records are checked against are declared by
    // them, and `platform` because `data` cannot open a file and the content is in files.
    // `physics3d` joined at M38 Step 7 (ADR-0077): a mesh's tree is baked into its `.fcol`
    // by the builder that would otherwise build it at load, and a hull's corners found by the
    // routine that finds its faces, so there is one of each and the two cannot drift.
    // `input` joined at M45 Step 4 for its two record types (`input.md` §1): `fpack` must know
    // them to compile a package with actions, and refuses one as a load would.
    // `locale` joined at M46 Step 2 for the same reason (`localization.md` §3.1): `fpack`
    // compiles `foundry:locale` and refuses a bad plural rule, or a sample its rules do not
    // select, at its line.
    .{ .name = "author", .deps = &.{ "core", "data", "platform", "asset", "mod", "scene", "physics3d", "input", "locale" } },

    // L4 — the engine loop and subsystem lifecycle. Gains dependencies as the layers
    // between it and `platform` arrive; it is allowed to see all of them (ADR-0007).
    // `data` and `asset` joined at M3 step 9: the engine loads package zero and mounts it
    // (I3). `ui` and `render2d` joined at M6 step 4, and only for the walker: `ui` emits a
    // draw list and cannot see a renderer, so *something* has to be able to see both, and
    // this is the only layer that may (ADR-0024). It remains true that the game owns its
    // renderer — `app.Engine` still has no field for one and still registers no texture
    // loader — so what the engine gained is a function, not an opinion about what a
    // texture is.
    // `mod` joined at M14 step 1 for the mod set (`mod-management.md` §4): the object that
    // turns a host's roots, its required packages and a player's pending selection into a
    // load order, a preview and a conflict report. `mod` stays below and computes each
    // answer from files alone; `app` is where they meet the settings a selection is saved in.
    // `input` joined at M45 Step 4: the engine registers its record types before content
    // loads, and from Step 6 evaluates actions in the frame (`input.md` §9).
    // `locale` joined at M46 Step 2: the engine registers `foundry:locale` before package
    // zero, which ships `en` and `pl`, loads; from Step 4 it holds the chosen language's
    // strings (`localization.md` §3.5).
    // `nav` joined at M48 Step 1 (ADR-0109): turning a `foundry:nav_mesh` recipe into build
    // sources becomes shared code here, for a game and a mod alike (`public-api-v10.md` §7).
    .{ .name = "app", .deps = &.{ "core", "data", "platform", "ui", "rhi", "asset", "render2d", "render3d", "mod", "input", "locale", "nav" } },

    // L5 — the in-process debug overlay (ADR-0025, docs/design/debug-overlay.md). Above
    // `app` rather than inside it, because it needs `scene` and the engine loop does not:
    // an `app` that imported the ECS in order to inspect it would be making a false claim
    // about the architecture in the one place the layering is supposed to be
    // self-describing. **Nothing in the engine depends on this.** A game opts in by
    // importing it, exactly as it opts into `render2d` or `audio`.
    //
    // What it does *not* get is the interesting part, again. No `platform` and no `rhi`:
    // ADR-0025 listed both and the implementation needed neither, because the overlay reads
    // the engine's answers rather than the devices underneath them — `app.Engine` already
    // owns the window and the device, and a `Stats` is a value. No `physics2d` either,
    // until a panel wants body and broadphase counts. The rule above is the reason all
    // three are absent: a dependency a module does not use is a claim about the
    // architecture the build cannot check.
    //
    // `render3d` joined at M21 for one line of frame counts (`hierarchy.md` §7): the same
    // downward kind of dependency as `render2d`, and cheaper than routing a renderer's
    // statistics through the engine loop for one panel. `anim` joined at M34 for the same
    // reason `nav` did at M33: a panel prints a report, a value a game fills. `physics3d`
    // joined at M38 Step 8 for that reason alone, `physics3d.Report` (`collision-scale.md`
    // §10); `physics2d` stays out.
    .{ .name = "debug", .deps = &.{ "core", "data", "ui", "asset", "anim", "nav", "physics3d", "render2d", "render3d", "scene", "audio", "app" } },

    // L5 — the one public API surface (I4, ADR-0004, docs/design/public-abi.md). A **peer
    // of `debug`, not a layer over `app`** (ADR-0026), and the reason is visible one screen
    // up: `app` has no `scene`, no `audio` and no `physics2d`, and it owns no world, no
    // renderer, no mixer and no collision world, because the game does. A module publishing
    // those capabilities therefore cannot sit on top of `app` and reach down for them — it
    // sits beside `debug` and is *handed* its subsystems by the host, exactly as
    // `debug.Sources` is.
    //
    // `data`, `asset` and `app` join at step 3, which is what `app` and `data` already
    // answer: the log, the frame, the profiler, the memory report, content and assets.
    // `platform` joins with them and earlier than ADR-0026 expected — not for `Library`,
    // which is step 6, but because a test engine has to build a real `asset.Registry` and a
    // registry takes an `Os`. Being able to bind a fake engine is the whole reason `Host` is
    // generic, so the alternative was an asset surface with no unit tests at all.
    // `scene`, `render2d`, `ui`, `audio` and `physics2d` follow at steps 4 and 5.
    // `author` joins at M15 step 5, for ADR-0042's reason: authoring is published through
    // the one public table like everything else, and the editor gets no private path (I4).
    // It is a downward dependency on L4, the same shape `app` already is here, and this
    // module still creates no service — a host hands it one, or authoring is unavailable.
    // `net` joins at M16 step 5 for the same reason (`networking.md` §3): sessions are
    // published through the one table, and a host hands it the service or networking is
    // unavailable. `net` is L2, so this is an ordinary downward edge.
    // The one module it will **never** have is
    // `rhi` — §4.2's two boundaries, where the renderer API is game-facing and the RHI is
    // not, so this module does not merely decline to publish the RHI, it cannot see it.
    // `input` joined at M45 Step 4, granted ahead of Step 7's `FoundryApi_v8`, which publishes
    // actions (`input.md` §10).
    // `anim`, `nav` and `locale` joined at M48 Step 1 (ADR-0109, amending `public3d.md` §15's
    // ninth row): v10 publishes animation, navigation and strings from the engine's own types.
    .{ .name = "abi", .deps = &.{ "core", "data", "platform", "asset", "app", "author", "scene", "mod", "net", "render2d", "render3d", "ui", "audio", "physics2d", "physics3d", "input", "anim", "nav", "locale" } },
};

/// Which platform backend to build against.
///
/// A compile-time choice rather than a runtime one: nobody swaps platform backends
/// mid-run, and a vtable would cost an indirect call on every input poll and clock
/// read for no benefit. A backend is an engine port, and ports are compile-time
/// decisions — deliberately unlike component types and asset loaders, which I6 requires
/// be runtime-registered so that mods can add them.
const PlatformBackend = enum {
    /// Headless. No window, no real input, a synthetic clock. The default, because it
    /// needs no display server and no dependency, so `zig build test` works anywhere.
    null,
    /// SDL3. The backend that actually opens a window (ADR-0002).
    sdl3,
};

/// Which graphics backend to build against.
///
/// `metal` joined this list at M1 (ADR-0003); `vulkan` joins it in M13 (ADR-0033), and
/// D3D12 is not planned.
const RhiBackend = enum {
    /// Draws nothing and validates everything. Not scaffolding: it is the agreed
    /// mitigation for designing an abstraction against a single graphics API.
    null,
    /// Metal, through the Objective-C shim (ADR-0012). macOS only.
    metal,
    /// Vulkan, for Windows and Linux (ADR-0037, ADR-0038). The whole graph builds against it,
    /// the samples included; `vulkanGraph` adds its shader producers and its own test steps.
    vulkan,
};

/// Which sample `zig build dist` stages.
///
/// A sample rather than a game: Foundry ships no game (ADR-0017), and the release helpers
/// have to be exercised by something in this repository or nothing here checks them.
const DistApp = enum { room, sandbox, editor, court, belfry };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const platform_backend = b.option(
        PlatformBackend,
        "platform",
        "Platform backend to build against (default: null, headless)",
    ) orelse .sdl3;

    // Which sample `zig build dist` stages, and what revision the release records. Both are
    // read here so that they appear in `zig build --help` beside everything else; neither
    // affects any other step.
    const dist_app = b.option(DistApp, "app", "Which application `zig build dist` stages: room (default), sandbox, editor, court or belfry") orelse .room;
    const revision = b.option([]const u8, "revision", "Source revision recorded in a staged release");
    const signing_identity = b.option([]const u8, "signing-identity", "Developer ID Application identity");
    const notary_profile = b.option([]const u8, "notary-profile", "notarytool Keychain profile name");

    // Passed as a string rather than as the enum: `addOption` would emit its own
    // definition of the enum type, which would not be the same type as the one
    // `platform` declares. The name is converted back at comptime there, so an
    // unrecognised value is still a compile error naming the offender.
    const rhi_backend = b.option(
        RhiBackend,
        "rhi",
        "Graphics backend to build against (default: null, which validates and draws nothing)",
    ) orelse .null;

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "platform_backend", @tagName(platform_backend));
    build_options.addOption([]const u8, "rhi_backend", @tagName(rhi_backend));
    // The normal samples use the loose `<prefix>/bin` + `<prefix>/content` layout. A
    // separately compiled release entry point sets this true and therefore asks for the
    // fixed `.app/Contents/Resources/content` bootstrap path explicitly (§7, §11).
    build_options.addOption(bool, "bundle_layout", false);
    // The source revision, for a release's log header. `local` when nobody said: the build
    // runs no `git` (ADR-0014), so a revision is stated by an operator or it is not known.
    build_options.addOption([]const u8, "revision", revision orelse "local");
    const build_options_module = build_options.createModule();

    // Foundry's own version, which a mod may ask for (ADR-0108).
    const version_options = b.addOptions();
    version_options.addOption([]const u8, "version", @import("build.zig.zon").version);

    var modules: std.StringHashMapUnmanaged(*std.Build.Module) = .empty;

    for (layering) |spec| {
        const mod = b.addModule(spec.name, .{
            .root_source_file = b.path(b.fmt("engine/src/{s}/root.zig", .{spec.name})),
            .target = target,
            .optimize = optimize,
        });

        for (spec.deps) |dep_name| {
            const dep = modules.get(dep_name) orelse std.debug.panic(
                "module '{s}' depends on '{s}', which is not declared earlier in `layering`",
                .{ spec.name, dep_name },
            );
            mod.addImport(dep_name, dep);
        }

        modules.put(b.allocator, spec.name, mod) catch @panic("OOM");
    }

    // Build configuration reaches exactly the module that needs it. This is not a
    // layering exception: `build_options` carries no engine code, and granting it
    // broadly would let build-time configuration leak into modules whose behaviour is
    // supposed to be decided by their inputs alone.
    const platform_module = modules.get("platform").?;
    platform_module.addImport("build_options", build_options_module);

    // **The only place the TLS provider and native sockets enter the build graph**
    // (ADR-0045, networking.md Step 2). One static library holds the qualified Mbed TLS
    // sources and `platform`'s two C translation units — `socket.c` over each OS's own
    // socket API and `tls.c` over the provider — and is linked into `platform` and
    // nothing else, so no module above L1 can name a provider type or a socket. An
    // archive rather than loose objects: a program that never opens a transport pulls
    // none of it in.
    const mbedtls = b.dependency("mbedtls", .{});
    const transport_library = transportLibrary(b, mbedtls, target, optimize);
    platform_module.linkLibrary(transport_library);
    platform_module.addIncludePath(b.path("engine/src/platform/transport"));
    platform_module.link_libc = true;
    if (target.result.os.tag == .windows) {
        platform_module.linkSystemLibrary("ws2_32", .{});
        platform_module.linkSystemLibrary("bcrypt", .{});
    }

    const rhi_module = modules.get("rhi").?;
    rhi_module.addImport("build_options", build_options_module);

    // **The only place Metal enters the build graph**, mirroring how SDL enters it below:
    // the Objective-C shim, its header's include path, and the three frameworks are attached
    // to `rhi` and to nothing else, so no module above L2 can name a Metal type even by
    // accident (I7, ADR-0003).
    //
    // ARC is not optional here. It is the reason the bridge is Objective-C rather than
    // `objc_msgSend` calls from Zig (ADR-0012): object lifetime stays in the language that
    // handles it correctly.
    if (rhi_backend == .metal) {
        if (target.result.os.tag != .macos) {
            std.debug.panic(
                "-Drhi=metal is macOS only; target is '{s}'. Use -Drhi=null to cross-compile.",
                .{@tagName(target.result.os.tag)},
            );
        }
        const metal_dir = "engine/src/rhi/backends/metal";
        rhi_module.addIncludePath(b.path(metal_dir));
        rhi_module.addCSourceFile(.{
            .file = b.path(metal_dir ++ "/metal_shim.m"),
            .flags = &.{ "-fobjc-arc", "-Wall", "-Wextra" },
        });
        rhi_module.link_libc = true;
        rhi_module.linkSystemLibrary("objc", .{});
        rhi_module.linkFramework("Metal", .{});
        rhi_module.linkFramework("QuartzCore", .{});
        rhi_module.linkFramework("Foundation", .{});
    }

    // **The header and the engine, checked against each other** (public-abi.md §16).
    // `foundry.h` is hand-written, because it is the specification a mod author reads rather
    // than a description of whatever the engine currently does — and a hand-written header is
    // a header somebody has to keep true. `agreement.c` includes it and asserts every size and
    // every offset at compile time; `agreement.zig` asserts the same numbers from the Zig
    // side and pushes four values through the boundary to prove the layouts are not merely
    // the same shape. Attaching the C file to the module rather than to the test binary is
    // what puts the check on `zig build check` too, so a header edited here fails on every
    // target the engine claims to support rather than only on this machine.
    //
    // `-std=c99 -pedantic` is not decoration: the header claims C99 with no dependencies, and
    // this translation unit contains nothing else, so compiling it is what makes that claim
    // checked. Nothing here is referenced outside the test suite, so a linked game drops it.
    modules.get("abi").?.addCSourceFile(.{
        .file = b.path("engine/src/abi/agreement.c"),
        .flags = &.{ "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Werror" },
    });

    modules.get("app").?.addImport("version_options", version_options.createModule());

    // **The only place SDL enters the build graph.** I7 is enforced here as much as by
    // the layering table above: no other module is linked against it, so no other
    // module can name an SDL type even by accident (ADR-0002).
    //
    // `lazyDependency` rather than `dependency` because the manifest marks it lazy, so
    // a null-backend build must not require it. It returns an optional; null means the
    // package still needs fetching and the build will re-run itself.
    if (platform_backend == .sdl3) {
        if (b.lazyDependency("sdl", .{ .target = target, .optimize = optimize })) |sdl| {
            platform_module.linkLibrary(sdl.artifact("SDL3"));
        }
    }

    // Vulkan's headers, checked shaders and backend test steps. The ordinary graph follows: the
    // backend implements the whole interface, so every test and check builds against it.
    if (rhi_backend == .vulkan) {
        vulkanGraph(
            b,
            target,
            platform_backend,
            rhi_module,
            platform_module,
            modules.get("render2d").?,
            modules.get("render3d").?,
        );
    }

    // The renderer's own shader, compiled by the build and embedded in the module
    // (ADR-0019). This is an *engine-owned* shader — one whose absence means the renderer
    // cannot draw — so it is machinery rather than content, and it does not wait for the
    // content system. Mod-authored and content-owned shaders remain assets per ADR-0015.
    //
    // Metal only, for the same reason as the sandbox's: `xcrun` is a macOS toolchain and a
    // null build must not require Xcode to exist.
    // The second distance-glyph corpus (`game-ui.md` §11.1): the sandbox's Roboto Slab, its one
    // copy in the tree, read by `asset`'s tests and embedded in nothing else.
    modules.get("asset").?.addAnonymousImport("roboto_slab_ttf", .{ .root_source_file = b.path("samples/sandbox/content/fonts/slab.ttf") });

    if (rhi_backend == .metal) {
        modules.get("render2d").?.addAnonymousImport("sprite_metallib", .{
            .root_source_file = metalLibrary(b, "sprite", &.{"engine/src/render2d/shaders/sprite.metal"}),
        });
        modules.get("render2d").?.addAnonymousImport("glyph_metallib", .{
            .root_source_file = metalLibrary(b, "glyph", &.{"engine/src/render2d/shaders/glyph.metal"}),
        });
        modules.get("render2d").?.addAnonymousImport("glyph_sdf_metallib", .{
            .root_source_file = metalLibrary(b, "glyph_sdf", &.{"engine/src/render2d/shaders/glyph_sdf.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("unlit_metallib", .{
            .root_source_file = metalLibrary(b, "unlit", &.{"engine/src/render3d/shaders/unlit.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("lit_metallib", .{
            .root_source_file = metalLibrary(b, "lit", &.{"engine/src/render3d/shaders/lit.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("shadow_metallib", .{
            .root_source_file = metalLibrary(b, "shadow", &.{"engine/src/render3d/shaders/shadow.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("particle_metallib", .{
            .root_source_file = metalLibrary(b, "particle", &.{"engine/src/render3d/shaders/particle.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("tone_metallib", .{
            .root_source_file = metalLibrary(b, "tone", &.{"engine/src/render3d/shaders/tone.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("bloom_metallib", .{
            .root_source_file = metalLibrary(b, "bloom", &.{"engine/src/render3d/shaders/bloom.metal"}),
        });
        modules.get("render3d").?.addAnonymousImport("sky_metallib", .{
            .root_source_file = metalLibrary(b, "sky", &.{"engine/src/render3d/shaders/sky.metal"}),
        });
    }

    // M8 step 1 deliberately keeps the scripting host outside the engine layering table.
    // It is an optional L6 consumer: it may name `core`, and its private C bridge is
    // compiled beside the pinned Lua sources, but no existing engine module can depend on
    // it and it has no gameplay or ABI surface yet.
    const script_mod = if (b.lazyDependency("lua", .{})) |lua| blk: {
        const mod = b.createModule(.{
            .root_source_file = b.path("engine/src/script/root.zig"),
            .target = target,
            .optimize = optimize,
        });
        mod.addImport("core", modules.get("core").?);
        mod.addIncludePath(b.path("engine/src/script"));
        // The public header, as a **header**: declarations, never an engine module
        // (ADR-0029). This is the same file a native mod includes from the install tree.
        mod.addIncludePath(b.path("engine/src/abi"));
        mod.addIncludePath(lua.path("src"));
        mod.link_libc = true;

        const lua_sources = .{
            "lapi.c",    "lcode.c",  "lctype.c", "ldebug.c",  "ldo.c",     "ldump.c",
            "lfunc.c",   "lgc.c",    "llex.c",   "lmem.c",    "lobject.c", "lopcodes.c",
            "lparser.c", "lstate.c", "ltm.c",    "lundump.c", "lvm.c",     "lzio.c",
            "lauxlib.c",
        };
        inline for (lua_sources) |name| {
            mod.addCSourceFile(.{
                .file = lua.path(b.fmt("src/{s}", .{name})),
                // `localeconv` answers from memory every thread shares, and a job's VM is on
                // another (`lua-3d.md` §10). Foundry leaves the locale at C's, whose point is this.
                .flags = &.{ "-std=c99", "-fno-fast-math", "-Dlua_getlocaledecpoint()='.'" },
            });
        }
        // Lua's other two, each inside a file of ours that says how a pointer is hashed.
        inline for (.{ "lua_ltable.c", "lua_lstring.c" }) |name| {
            mod.addCSourceFile(.{ .file = b.path("engine/src/script/" ++ name), .flags = &.{ "-std=c99", "-fno-fast-math" } });
        }
        inline for (.{ "bridge.c", "binding.c", "described.c", "views.c", "modules.c", "language.c", "jobs.c", "heap.c" }) |name| {
            mod.addCSourceFile(.{
                .file = b.path("engine/src/script/" ++ name),
                .flags = &.{ "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Werror", "-fno-fast-math" },
            });
        }
        break :blk mod;
    } else null;

    // M16 Step 1's provider qualification, kept beside the transport rather than inside
    // it: it runs mutually authenticated TLS 1.3 over bounded in-memory BIOs against the
    // provider's own C API, on the native host, and remains in `check` for both cross
    // targets. It links the same library `platform` does, so the qualified sources are the
    // shipped ones; its scaffolding and upstream test identities stay in its test binary.
    const tls_qualification_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/tls_qualification.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    configureMbedTlsQualification(b, tls_qualification_mod, mbedtls, transport_library);

    // Samples are consumers of the engine, exactly as a game in its own repository
    // would be (ADR-0017): they depend on `app` and reach nothing that `app` does not
    // hand them. `samples/` holds the smallest thing that exercises a capability — when
    // one starts wanting features rather than demonstrating them, it has outgrown this
    // repository.
    // The sandbox's connected demonstration is two consumers with a hard seam between them,
    // as the editor is (`networking.md` §9). `connected.zig` is host code inside the sample
    // and composes engine modules; `markers` — sessions, channels, authority, state and
    // presentation — gets only a translation of the installed public header, so an engine
    // import there is a build error rather than a review finding.
    const markers_header_mod = b.createModule(.{
        .root_source_file = b.path("samples/sandbox/markers/header.zig"),
        .target = target,
        .optimize = optimize,
    });
    markers_header_mod.addIncludePath(b.path("engine/src/abi"));
    markers_header_mod.link_libc = true;
    const markers_mod = b.createModule(.{
        .root_source_file = b.path("samples/sandbox/markers/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    markers_mod.addImport("foundry_api", markers_header_mod);

    const sandbox_mod = b.createModule(.{
        .root_source_file = b.path("samples/sandbox/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    sandbox_mod.addImport("app", modules.get("app").?);
    sandbox_mod.addImport("asset", modules.get("asset").?);
    // The mixer is the game's, exactly as the renderer is: `app` owns the frame and the
    // device, and what a frame *plays* is the game's. `app` has no `audio` at all.
    sandbox_mod.addImport("audio", modules.get("audio").?);
    sandbox_mod.addImport("core", modules.get("core").?);
    // A game reads its own content, which means naming `data`'s types. It gets the module
    // the same way it gets every other one: as a consumer of the engine, not as a member
    // of the layering.
    sandbox_mod.addImport("data", modules.get("data").?);
    sandbox_mod.addImport("platform", platform_module);
    // Collision is the game's to run, not the engine's: `app` owns the frame, and when to
    // move a body and what to do about what it hit is gameplay. So the sample names
    // `physics2d` for itself, exactly as it names `scene`.
    sandbox_mod.addImport("physics2d", modules.get("physics2d").?);
    sandbox_mod.addImport("render2d", modules.get("render2d").?);
    sandbox_mod.addImport("rhi", modules.get("rhi").?);
    // A game owns its world and defines its own component types, so it names `scene`
    // directly rather than reaching it through `app` — which does not have it. `app` drives
    // the frame; what the frame simulates is the game's.
    sandbox_mod.addImport("scene", modules.get("scene").?);
    // And its overlay, for the same reason: `app` supplies the walker that turns a
    // described frame into draw calls, and the widgets are the game's to call (ADR-0024).
    sandbox_mod.addImport("ui", modules.get("ui").?);
    // The debug overlay, which a game opts into by importing it and by nothing else
    // (ADR-0025). The sandbox is its first consumer and registers a panel of its own
    // through the same call a mod will use at M7.
    sandbox_mod.addImport("mod", modules.get("mod").?);
    sandbox_mod.addImport("debug", modules.get("debug").?);
    // **A sample, not an engine module.** The rule above — build configuration reaches
    // exactly the module that needs it — is about engine modules, whose behaviour must be
    // decided by their inputs. A game's build identity is genuinely the game's, and a log
    // header that could not name the revision it came from is a log header worth less.
    sandbox_mod.addImport("build_options", build_options_module);
    // Networking is opt-in at launch, not at build: the host half publishes one grant to
    // the one table and pumps the service, and the markers half is handed that table.
    sandbox_mod.addImport("abi", modules.get("abi").?);
    sandbox_mod.addImport("net", modules.get("net").?);
    sandbox_mod.addImport("markers", markers_mod);

    // **Tier 2, and the shape of opting into it.** A game that wants scripts registers the
    // source loader, binds an `abi.Host` over its own subsystems, issues an identity per
    // package and holds a `script.Manager`; that is `samples/sandbox/scripting.zig`, and it
    // is the only place in the sample that names `abi` or `script`. A build without the
    // pinned Lua dependency gets the other file, which answers the same calls and does
    // nothing — so the sample builds, loads and runs either way (ADR-0029).
    const scripting_mod = b.createModule(.{
        .root_source_file = b.path(if (script_mod == null)
            "samples/sandbox/scripting_absent.zig"
        else
            "samples/sandbox/scripting.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "app", "core", "mod", "scene" }) |name| {
        scripting_mod.addImport(name, modules.get(name).?);
    }
    if (script_mod) |lua_host| {
        scripting_mod.addImport("asset", modules.get("asset").?);
        scripting_mod.addImport("abi", modules.get("abi").?);
        scripting_mod.addImport("script", lua_host);
    }
    sandbox_mod.addImport("scripting", scripting_mod);

    // The shader the sandbox draws with, compiled by the build and embedded in the
    // executable. Only under Metal: `xcrun` is a macOS toolchain, and a null build must not
    // require Xcode to be installed at all.
    //
    // Embedding is deliberately the *simple* answer, not the final one. Loading a shader by
    // content ID needs the asset system, which is M3, and inventing half of one here to
    // avoid an `@embedFile` would prejudge the package-zero question that milestone owes an
    // answer to. What M1 is obliged to prove is that `createShaderModule` has a producer.
    if (rhi_backend == .metal) {
        sandbox_mod.addAnonymousImport("quad_metallib", .{
            .root_source_file = metalLibrary(b, "quad", &.{"samples/sandbox/shaders/quad.metal"}),
        });
    }

    const sandbox = b.addExecutable(.{ .name = "sandbox", .root_module = sandbox_mod });
    b.installArtifact(sandbox);

    // `samples/room` — the second sample, and a different kind of thing from the first.
    //
    // The sandbox demonstrates capabilities; this one is a small game built out of them,
    // which is what M5's exit criterion asks for and what a sample full of frame statistics
    // structurally cannot be. Two samples is also the first time anything has checked that
    // the engine is usable by a consumer that is not the one it grew up next to.
    //
    // Its imports are the sandbox's minus `rhi`: the room never touches a device directly,
    // which is the arrangement `CLAUDE.md` §4.2 says a game should have. It is here as
    // evidence that the arrangement holds, not as a rule the build enforces — `render2d`
    // needs `rhi` to exist, and hiding it from a sample would only hide it.
    const room_mod = b.createModule(.{
        .root_source_file = b.path("samples/room/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    room_mod.addImport("app", modules.get("app").?);
    room_mod.addImport("asset", modules.get("asset").?);
    room_mod.addImport("audio", modules.get("audio").?);
    room_mod.addImport("core", modules.get("core").?);
    room_mod.addImport("data", modules.get("data").?);
    room_mod.addImport("platform", platform_module);
    room_mod.addImport("physics2d", modules.get("physics2d").?);
    room_mod.addImport("render2d", modules.get("render2d").?);
    room_mod.addImport("rhi", modules.get("rhi").?);
    room_mod.addImport("scene", modules.get("scene").?);
    room_mod.addImport("ui", modules.get("ui").?);
    // The public table, for the mod screen (`mod-management.md` §11). The room builds that
    // screen only from what `FoundryApi_v3` publishes, and lends the host behind it the mod
    // set it started from: a host with a mod screen is a host that imports `abi` (I4).
    room_mod.addImport("abi", modules.get("abi").?);
    // The overlay, on the same terms the sandbox gets it. **This is the whole of what the
    // second consumer needed**: one import and a key, with no engine change between them —
    // which is the claim ADR-0025 makes about a game getting an overlay by importing a
    // module, checked by a game that is not the one the overlay grew up next to.
    room_mod.addImport("debug", modules.get("debug").?);
    room_mod.addImport("build_options", build_options_module);

    const room = b.addExecutable(.{ .name = "room", .root_module = room_mod });
    b.installArtifact(room);

    // `samples/sandbox3d` — the sample that gains each 3D capability from M19 to M25
    // (`docs/design/render3d.md` §8). **Not given `rhi`.** The room keeps it because it
    // predates the rule; this sample is where CLAUDE.md §4.2's "games never touch the RHI"
    // becomes a build error rather than a habit. It reaches the GPU only through `render3d`,
    // `render2d` and `app.Engine.renderScene`.
    const sandbox3d_mod = b.createModule(.{
        .root_source_file = b.path("samples/sandbox3d/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    // `scene`, `debug` and `ui` since M21 (`hierarchy.md` §8): a world of nested objects, and
    // the overlay that inspects it, hosted as the room hosts it. `physics3d` since M23
    // (`collision3d.md` §3): the first-person walk. The overlay itself is not granted it (§12).
    // `anim` since M24 Step 6: the sample owns patrol/playback, not an engine component.
    // `nav` since M32 Step 6 (`navigation.md` §9.1): the walker's navigation mesh. `input` since
    // M45 Step 7 (`input.md` §11): the walk reads its actions' frame.
    // `audio` since M48 Step 13: the mixer and the music it lends its mods.
    for ([_][]const u8{ "abi", "anim", "app", "asset", "audio", "core", "data", "debug", "input", "mod", "nav", "physics3d", "render2d", "render3d", "scene", "ui" }) |name| {
        sandbox3d_mod.addImport(name, modules.get(name).?);
    }
    sandbox3d_mod.addImport("platform", platform_module);
    // Tier 2 beside Tier 3 (`lua-3d.md` §7, M49), as the 2D sandbox has it: the one place in this sample
    // that names `script`, and another file for a build without Lua. It runs in the sample's own
    // `abi.Host`, so both are given `abi`.
    const sandbox3d_scripting = b.createModule(.{
        .root_source_file = b.path(if (script_mod == null) "samples/sandbox3d/scripting_absent.zig" else "samples/sandbox3d/scripting.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "abi", "app", "core", "mod" }) |name| sandbox3d_scripting.addImport(name, modules.get(name).?);
    if (script_mod) |lua_host| {
        sandbox3d_scripting.addImport("asset", modules.get("asset").?);
        sandbox3d_scripting.addImport("script", lua_host);
    }
    sandbox3d_mod.addImport("scripting", sandbox3d_scripting);

    const sandbox3d = b.addExecutable(.{ .name = "sandbox3d", .root_module = sandbox3d_mod });
    b.installArtifact(sandbox3d);

    // M26: the playable 3D consumer, with no RHI or ABI import (playable3d.md §12).
    const court_mod = b.createModule(.{ .root_source_file = b.path("samples/court/main.zig"), .target = target, .optimize = optimize });
    // `nav` since M32 Step 7 (`navigation.md` §9.2): the warden's navigation mesh.
    // `input` since M45 Step 8, for the action frame's type (`input.md` §11).
    for ([_][]const u8{ "app", "asset", "audio", "anim", "core", "data", "debug", "input", "locale", "mod", "nav", "physics3d", "render2d", "render3d", "scene", "ui" }) |name| court_mod.addImport(name, modules.get(name).?);
    court_mod.addImport("platform", platform_module);
    court_mod.addImport("build_options", build_options_module);
    const court = b.addExecutable(.{ .name = "court", .root_module = court_mod });
    b.installArtifact(court);

    // M50: the third-person sample, the first to give a mod's code a policy its player chose
    // (`second3d.md` §9). It hosts native mods and scripts, so it is granted `abi`, and never `rhi`.
    const belfry_mod = b.createModule(.{ .root_source_file = b.path("samples/belfry/main.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "abi", "app", "asset", "audio", "anim", "core", "data", "debug", "input", "locale", "mod", "nav", "physics3d", "render2d", "render3d", "scene", "ui" }) |name| belfry_mod.addImport(name, modules.get(name).?);
    belfry_mod.addImport("platform", platform_module);
    belfry_mod.addImport("build_options", build_options_module);
    // Tier 2 as `sandbox3d` has it: the one place that names `script`, and another file without Lua.
    const belfry_scripting = b.createModule(.{
        .root_source_file = b.path(if (script_mod == null) "samples/belfry/scripting_absent.zig" else "samples/belfry/scripting.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "abi", "app", "core", "mod" }) |name| belfry_scripting.addImport(name, modules.get(name).?);
    if (script_mod) |lua_host| {
        belfry_scripting.addImport("asset", modules.get("asset").?);
        belfry_scripting.addImport("script", lua_host);
    }
    belfry_mod.addImport("scripting", belfry_scripting);
    const belfry = b.addExecutable(.{ .name = "belfry", .root_module = belfry_mod });
    b.installArtifact(belfry);

    // `tools/editor` is two consumers with a hard seam between them (`editor.md` §3).
    // The host gets the engine modules it must compose. The client gets only a translation
    // of the installed public header, in a separate module, so an implementation import is
    // a build error rather than a convention code review has to remember.
    const editor_header_mod = b.createModule(.{
        .root_source_file = b.path("tools/editor/client/header.zig"),
        .target = target,
        .optimize = optimize,
    });
    editor_header_mod.addIncludePath(b.path("engine/src/abi"));
    editor_header_mod.link_libc = true;

    const editor_client_mod = b.createModule(.{
        .root_source_file = b.path("tools/editor/client/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    editor_client_mod.addImport("foundry_api", editor_header_mod);

    const editor_mod = b.createModule(.{
        .root_source_file = b.path("tools/editor/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{
        "abi", "app", "asset", "author", "core", "data", "mod", "platform", "render2d", "rhi", "ui",
    }) |name| editor_mod.addImport(name, modules.get(name).?);
    editor_mod.addImport("editor_client", editor_client_mod);

    const editor = b.addExecutable(.{ .name = "foundry-editor", .root_module = editor_mod });
    b.installArtifact(editor);

    // `tools/fpack` — the content compiler (ADR-0011). A consumer of the engine's modules
    // like a sample is, not a privileged member of the layering: it gets `author` because
    // that is the compiler, `platform` because the compiler needs a filesystem to read,
    // and `data` because that is where a diagnostic is rendered and a registry built. It
    // does not get `rhi` or `render2d`, and a content compiler that needed a GPU would be a
    // design mistake announcing itself.
    //
    // **`author` and not a compiler of its own** (ADR-0042): a tool and an editor that each
    // had their own would be two compilers that must agree, and the one place they must
    // agree is the output bytes.
    const fpack_mod = b.createModule(.{
        .root_source_file = b.path("tools/fpack/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    // Nothing else: the `asset`, `mod` and `scene` schemas a package is checked against are
    // `author`'s to register now, so they reach this program through it.
    fpack_mod.addImport("author", modules.get("author").?);
    fpack_mod.addImport("data", modules.get("data").?);
    fpack_mod.addImport("platform", platform_module);

    const fpack = b.addExecutable(.{ .name = "fpack", .root_module = fpack_mod });
    b.installArtifact(fpack);

    // `tools/distribution` — the release packager. A consumer of the engine's modules on the
    // same terms `fpack` is, and deliberately the same *shape* of program: it reads packages
    // through `data`, files through `platform`, and reaches nothing a game could not
    // (`distribution.md` §3). It gets `asset` because a release is decided by which records
    // are asset kinds, and `mod` because a manifest says what a package requires and what
    // native library it names. It does not get `abi`, `render2d` or `rhi`: packaging machinery
    // that could open a library or a device would be one.
    //
    // **Not installed.** `fpack` is installed because content authors run it; this runs from
    // the build graph, and shipping the packager inside the artifact it packages is exactly
    // the build residue §8 refuses.
    const fstage_mod = b.createModule(.{
        .root_source_file = b.path("tools/distribution/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "asset", "core", "data", "mod" }) |name| {
        fstage_mod.addImport(name, modules.get(name).?);
    }
    fstage_mod.addImport("platform", platform_module);

    const fstage = b.addExecutable(.{ .name = "fstage", .root_module = fstage_mod });
    b.addNamedLazyPath("fstage", fstage.getEmittedBin());

    // The macOS gate checker consumes `otool`/`dwarfdump` text and nothing from the engine.
    // Kept as a second tiny program so the platform tools stay the authorities and their
    // answers become executable gates rather than output an operator must remember to read.
    const fmacos_verify_mod = b.createModule(.{
        .root_source_file = b.path("tools/distribution/macos_verify_main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const fmacos_verify = b.addExecutable(.{ .name = "fmacos-verify", .root_module = fmacos_verify_mod });
    b.addNamedLazyPath("fmacos-verify", fmacos_verify.getEmittedBin());

    // Content packages, compiled by `fpack` and installed beside the executable.
    //
    // **The base game is package zero and there is no privileged path** (I3): the engine's
    // own content is compiled by the same tool, in the same format, and loaded by the same
    // call a mod's would be. `content/core` is the engine's; the sample keeps its own,
    // because a game has its own package and `samples/sandbox` is the reference for what a
    // game looks like (ADR-0017).
    //
    // The order here is only the order they are *compiled* in, which is nothing: what a
    // game loads and in what order is `mod`'s answer now, computed from the manifests
    // these packages carry (ADR-0027). `data` still consumes a load order and does not
    // compute one.
    //
    // **There is no `id` here any more.** A package's identity is in its own `mod.fdt`
    // (ADR-0027), and the build used to state it a second time — two places to keep in
    // agreement, for a fact only one of them owns.
    // **The samples are compiled against `core.fpk`, because they say they need it.** Both
    // manifests `requires foundry:core`, and since M15 step 5 a build's last act is to load
    // its candidate the way a game will — which refuses a package whose declared
    // requirement was never granted (ADR-0042). Compiling the base package first and naming
    // it is what makes that load succeed, and it is the honest arrangement anyway: a
    // dependency is named, never searched for.
    const core_package: release.Package = .{ .dir = "content/core", .stem = "core" };
    const core_compiled: ?release.Compiled =
        if (target.query.isNative()) release.compilePackage(b, fpack, core_package) else null;
    const on_core: []const std.Build.LazyPath = if (core_compiled) |compiled| blk: {
        const one = b.allocator.alloc(std.Build.LazyPath, 1) catch @panic("OOM");
        one[0] = compiled.fpk;
        break :blk one;
    } else &.{};

    const content_packages = [_]release.Package{
        core_package,
        .{ .dir = "samples/sandbox/content", .stem = "sandbox", .dependencies = on_core },
        .{ .dir = "samples/room/content", .stem = "room", .dependencies = on_core },
        .{ .dir = "samples/sandbox3d/content", .stem = "sandbox3d", .dependencies = on_core },
        .{ .dir = "samples/court/content", .stem = "court", .dependencies = on_core },
        .{ .dir = "samples/belfry/content", .stem = "belfry", .dependencies = on_core },
        .{ .dir = "tools/editor/content", .stem = "editor", .dependencies = on_core },
    };

    // The tour's test consumes the very same compiled package and generated asset tree as
    // an install. Cross checks compile it but cannot execute a target-built fpack here.
    const walk_test_options = b.addOptions();
    // The fixtures consume the installed public header, not a private engine import: M25's
    // `orbiter`, held at v9, M48's `tinker` (`public-api-v10.md` §1) and M50's `gull` (`second3d.md` §11).
    const native_header = b.addInstallFileWithDir(b.path("engine/src/abi/foundry.h"), .header, "foundry.h");
    var native_libraries: [3]*std.Build.Step.Compile = undefined;
    for ([_][2][]const u8{ .{ "sandbox3d", "orbiter" }, .{ "sandbox3d", "tinker" }, .{ "belfry", "gull" } }, &native_libraries) |of, *library| {
        const name = of[1];
        const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
        module.addIncludePath(.{ .cwd_relative = b.getInstallPath(.header, "") });
        module.addCMacro("FOUNDRY_HEADER_REVISION", b.fmt("0x{x}ULL", .{std.hash.Wyhash.hash(0, @embedFile("engine/src/abi/foundry.h"))}));
        module.addCSourceFile(.{ .file = b.path(b.fmt("samples/{s}/testdata/mods/{s}/{s}.c", .{ of[0], name, name })), .flags = &.{ "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Werror" } });
        if (target.result.os.tag == .linux) module.linkSystemLibrary("m", .{});
        library.* = b.addLibrary(.{ .name = name, .linkage = .dynamic, .root_module = module });
        library.*.step.dependOn(&native_header.step);
        if (std.mem.eql(u8, of[0], "sandbox3d")) walk_test_options.addOptionPath(b.fmt("{s}_library", .{name}), library.*.getEmittedBin());
    }
    walk_test_options.addOption(bool, "available", target.query.isNative());
    if (core_compiled) |compiled| walk_test_options.addOptionPath("core_package", compiled.fpk);
    sandbox3d_mod.addOptions("walk_test_options", walk_test_options);
    const court_test_options = b.addOptions();
    court_test_options.addOption(bool, "available", target.query.isNative());
    if (core_compiled) |compiled| court_test_options.addOptionPath("core_package", compiled.fpk);
    court_mod.addOptions("court_test_options", court_test_options);
    const belfry_test_options = b.addOptions();
    belfry_test_options.addOption(bool, "available", target.query.isNative());
    if (core_compiled) |compiled| belfry_test_options.addOptionPath("core_package", compiled.fpk);
    belfry_mod.addOptions("belfry_test_options", belfry_test_options);

    // **Only when the build target can run here.** `fpack` is built for the target like
    // everything else, so a cross build produces a compiler this machine cannot execute.
    // `zig build check` — the portability obligation from ADR-0008 — does not install and
    // so does not reach this; cross-*installing* is not a workflow Foundry has yet. When it
    // is one, the answer is a host-targeted `fpack`, not a weaker check here.
    if (target.query.isNative()) {
        for (content_packages) |pkg| {
            // The same call `release.stage` makes, so the development install and a staged
            // release cannot compile content differently (`distribution.md` §8). The base
            // package is the one already compiled above, because the samples are compiled
            // against its output and compiling it twice would be two answers to one
            // question.
            const compiled = if (std.mem.eql(u8, pkg.stem, core_package.stem)) core_compiled.? else release.compilePackage(b, fpack, pkg);
            // M49's networking mod (`lua-3d.md` §12), installed and never selected.
            if (std.mem.eql(u8, pkg.stem, "sandbox")) {
                const courier = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox/testdata/mods/courier",
                    .stem = "courier",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(courier.fpk, .prefix, "content/courier.fpk").step);
                for ([_]std.Build.LazyPath{ b.path("samples/sandbox/testdata/mods/courier"), courier.generated }) |tree| {
                    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = tree, .install_dir = .prefix, .install_subdir = "content/courier" }).step);
                }
            }
            if (std.mem.eql(u8, pkg.stem, "belfry")) {
                belfry_test_options.addOptionPath("package", compiled.fpk);
                belfry_test_options.addOptionPath("generated", compiled.generated);
                belfry_test_options.addOptionPath("sources", b.path(pkg.dir));
                // An installation as a player has it, in two folders: the belfry, and its three mods with
                // the C99 library beside its package (`second3d.md` §11). For the tests alone.
                const player = b.addWriteFiles();
                _ = player.addCopyFile(core_compiled.?.fpk, "content/core.fpk");
                _ = player.addCopyFile(compiled.fpk, "content/belfry.fpk");
                _ = player.addCopyDirectory(b.path(pkg.dir), "content/belfry", .{});
                _ = player.addCopyDirectory(compiled.generated, "content/belfry", .{});
                for ([_][]const u8{ "neap", "wisp", "gull" }) |stem| {
                    const made = release.compilePackage(b, fpack, .{
                        .dir = b.fmt("samples/belfry/testdata/mods/{s}", .{stem}),
                        .stem = stem,
                        .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                    });
                    _ = player.addCopyFile(made.fpk, b.fmt("mods/{s}.fpk", .{stem}));
                    _ = player.addCopyDirectory(made.generated, b.fmt("mods/{s}", .{stem}), .{});
                }
                _ = player.addCopyDirectory(b.path("samples/belfry/testdata/mods/wisp/scripts"), "mods/wisp/scripts", .{});
                _ = player.addCopyFile(native_libraries[2].getEmittedBin(), b.fmt("mods/gull/{s}", .{native_libraries[2].out_filename}));
                belfry_test_options.addOptionPath("player", player.getDirectory());
                // The same, with the belfry beside it, for `scripts/m50/play_mods.py`. Never part of an install.
                const with_mods = b.step("belfry-mods", "Stage the belfry with its three test mods in zig-out/belfry-mods");
                with_mods.dependOn(&b.addInstallDirectory(.{ .source_dir = player.getDirectory(), .install_dir = .prefix, .install_subdir = "belfry-mods" }).step);
                with_mods.dependOn(&b.addInstallArtifact(belfry, .{ .dest_dir = .{ .override = .{ .custom = "belfry-mods/bin" } } }).step);
            }
            if (std.mem.eql(u8, pkg.stem, "court")) {
                court_test_options.addOptionPath("package", compiled.fpk);
                court_test_options.addOptionPath("generated", compiled.generated);
                const noon = release.compilePackage(b, fpack, .{
                    .dir = "samples/court/testdata/mods/noon",
                    .stem = "noon",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                court_test_options.addOptionPath("noon_package", noon.fpk);
                // M30's content-only music mod (`music.md` §9). Its tracks are sources, so
                // the sources go beside its package as the court's do.
                const nocturne = release.compilePackage(b, fpack, .{
                    .dir = "samples/court/testdata/mods/nocturne",
                    .stem = "nocturne",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                court_test_options.addOptionPath("nocturne_package", nocturne.fpk);
                // M45's content-only controls mod (`input.md` §11): walking on the right hand.
                const southpaw = release.compilePackage(b, fpack, .{
                    .dir = "samples/court/testdata/mods/southpaw",
                    .stem = "southpaw",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                court_test_options.addOptionPath("southpaw_package", southpaw.fpk);
                // Optional in the installation, never automatically selected, as nocturne is.
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(southpaw.fpk, .prefix, "content/southpaw.fpk").step);
                // M43's content-only font mod (`text.md` §10): `court:fonts.body` in a serif.
                // Its compiled font goes beside its package, as the court's assets do.
                const serif = release.compilePackage(b, fpack, .{
                    .dir = "samples/court/testdata/mods/serif",
                    .stem = "serif",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                court_test_options.addOptionPath("serif_package", serif.fpk);
                court_test_options.addOptionPath("serif_generated", serif.generated);
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(serif.fpk, .prefix, "content/serif.fpk").step);
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = serif.generated, .install_dir = .prefix, .install_subdir = "content/serif" }).step);
                // M44's content-only layout mod (`game-ui.md` §12): the options in two columns.
                const compact = release.compilePackage(b, fpack, .{
                    .dir = "samples/court/testdata/mods/compact",
                    .stem = "compact",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                court_test_options.addOptionPath("compact_package", compact.fpk);
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(compact.fpk, .prefix, "content/compact.fpk").step);
                // M46's content-only language mod (`localization.md` §6.4): the court in Georgian,
                // its font compiled beside its package as serif's is.
                const kartuli = release.compilePackage(b, fpack, .{
                    .dir = "samples/court/testdata/mods/kartuli",
                    .stem = "kartuli",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                court_test_options.addOptionPath("kartuli_package", kartuli.fpk);
                court_test_options.addOptionPath("kartuli_generated", kartuli.generated);
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(kartuli.fpk, .prefix, "content/kartuli.fpk").step);
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = kartuli.generated, .install_dir = .prefix, .install_subdir = "content/kartuli" }).step);
                court_test_options.addOptionPath("nocturne_sources", b.path("samples/court/testdata/mods/nocturne"));
                court_test_options.addOptionPath("sources", b.path(pkg.dir));
                // Optional in the installation, never automatically selected.
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(nocturne.fpk, .prefix, "content/nocturne.fpk").step);
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = b.path("samples/court/testdata/mods/nocturne"), .install_dir = .prefix, .install_subdir = "content/nocturne" }).step);
            }
            if (std.mem.eql(u8, pkg.stem, "sandbox3d")) {
                // Staged as the install stages it: the sources and the compiled assets in the
                // one tree the registry mounts, beside the package. Since M27 Step 6, whose
                // gallery's textures are sources the tests load.
                const staged = b.addWriteFiles();
                _ = staged.addCopyFile(compiled.fpk, "sandbox3d.fpk");
                _ = staged.addCopyDirectory(b.path(pkg.dir), "sandbox3d-assets", .{});
                _ = staged.addCopyDirectory(compiled.generated, "sandbox3d-assets", .{});
                walk_test_options.addOptionPath("package", staged.getDirectory().path(b, "sandbox3d.fpk"));
                walk_test_options.addOptionPath("generated", staged.getDirectory().path(b, "sandbox3d-assets"));
                const plinth = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/plinth",
                    .stem = "plinth",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("plinth_package", plinth.fpk);
                walk_test_options.addOptionPath("plinth_generated", plinth.generated);
                const orbiter = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/orbiter",
                    .stem = "orbiter",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("orbiter_package", orbiter.fpk);
                walk_test_options.addOptionPath("orbiter_generated", orbiter.generated);
                // M48's consumer of everything v10 has. Its sounds are sources, so they are staged
                // beside what the compiler generates.
                const tinker = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/tinker",
                    .stem = "tinker",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                const tinker_tree = b.addWriteFiles();
                _ = tinker_tree.addCopyDirectory(b.path("samples/sandbox3d/testdata/mods/tinker/sounds"), "sounds", .{});
                _ = tinker_tree.addCopyDirectory(tinker.generated, "", .{});
                walk_test_options.addOptionPath("tinker_package", tinker.fpk);
                walk_test_options.addOptionPath("tinker_generated", tinker_tree.getDirectory());
                // M49's Lua mod and the library it requires (`lua-3d.md` §1). Scripts and sounds are
                // sources, staged as tinker's are, and the tests edit a copy of them as they run.
                const plants = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/plants",
                    .stem = "plants",
                    .dependencies = &.{core_compiled.?.fpk},
                });
                const gardener = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/gardener",
                    .stem = "gardener",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk, plants.fpk },
                });
                const plants_tree = b.addWriteFiles();
                _ = plants_tree.addCopyDirectory(b.path("samples/sandbox3d/testdata/mods/plants/scripts"), "scripts", .{});
                _ = plants_tree.addCopyDirectory(plants.generated, "", .{});
                const gardener_tree = b.addWriteFiles();
                _ = gardener_tree.addCopyDirectory(b.path("samples/sandbox3d/testdata/mods/gardener/scripts"), "scripts", .{});
                _ = gardener_tree.addCopyDirectory(b.path("samples/sandbox3d/testdata/mods/gardener/sounds"), "sounds", .{});
                _ = gardener_tree.addCopyDirectory(gardener.generated, "", .{});
                walk_test_options.addOptionPath("plants_package", plants.fpk);
                walk_test_options.addOptionPath("plants_generated", plants_tree.getDirectory());
                walk_test_options.addOptionPath("gardener_package", gardener.fpk);
                walk_test_options.addOptionPath("gardener_generated", gardener_tree.getDirectory());
                // M41's and M42's content-only evening (`tone.md` §10): its tone, grade and table.
                const dusk = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/dusk",
                    .stem = "dusk",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("dusk_package", dusk.fpk);
                walk_test_options.addOptionPath("dusk_generated", dusk.generated);
                // M29's content-only effects mod (`particles.md` §8).
                const embers = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/embers",
                    .stem = "embers",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("embers_package", embers.fpk);
                // M32's content-only navigation mod (`navigation.md` §9.1).
                const stout = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/stout",
                    .stem = "stout",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("stout_package", stout.fpk);
                // M33's content-only crowd mod (`agents.md` §11.1).
                const marsh = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/marsh",
                    .stem = "marsh",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("marsh_package", marsh.fpk);
                // M34's content-only animation mod (`animation-logic.md` §10).
                const pacer_quick = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/pacer_quick",
                    .stem = "pacer_quick",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("pacer_quick_package", pacer_quick.fpk);
                // M35's content-only machine mod (`animation-states.md` §13).
                const pacer_back = release.compilePackage(b, fpack, .{
                    .dir = "samples/sandbox3d/testdata/mods/pacer_back",
                    .stem = "pacer_back",
                    .dependencies = &.{ core_compiled.?.fpk, compiled.fpk },
                });
                walk_test_options.addOptionPath("pacer_back_package", pacer_back.fpk);
                // Optional packages in the installation, never automatically selected.
                for ([_]struct { stem: []const u8, compiled: @TypeOf(plinth) }{
                    .{ .stem = "plinth", .compiled = plinth }, .{ .stem = "orbiter", .compiled = orbiter }, .{ .stem = "embers", .compiled = embers }, .{ .stem = "stout", .compiled = stout }, .{ .stem = "marsh", .compiled = marsh }, .{ .stem = "pacer_quick", .compiled = pacer_quick }, .{ .stem = "pacer_back", .compiled = pacer_back },
                }) |fixture| {
                    b.getInstallStep().dependOn(&b.addInstallFileWithDir(fixture.compiled.fpk, .prefix, b.fmt("content/{s}.fpk", .{fixture.stem})).step);
                    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = fixture.compiled.generated, .install_dir = .prefix, .install_subdir = b.fmt("content/{s}", .{fixture.stem}) }).step);
                }
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(plants.fpk, .prefix, "content/plants.fpk").step);
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = plants_tree.getDirectory(), .install_dir = .prefix, .install_subdir = "content/plants" }).step);
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(gardener.fpk, .prefix, "content/gardener.fpk").step);
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = gardener_tree.getDirectory(), .install_dir = .prefix, .install_subdir = "content/gardener" }).step);
                b.getInstallStep().dependOn(&b.addInstallFileWithDir(tinker.fpk, .prefix, "content/tinker.fpk").step);
                b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = tinker_tree.getDirectory(), .install_dir = .prefix, .install_subdir = "content/tinker" }).step);
                for (native_libraries[0..2]) |library| {
                    b.getInstallStep().dependOn(&b.addInstallFileWithDir(library.getEmittedBin(), .prefix, b.fmt("content/{s}/{s}", .{ library.name, library.out_filename })).step);
                }
            }

            b.getInstallStep().dependOn(&b.addInstallFileWithDir(
                compiled.fpk,
                .prefix,
                b.fmt("content/{s}.fpk", .{pkg.stem}),
            ).step);

            // The sources go beside it, because an asset record names where its bytes are
            // and the registry reads them at load (`assets.md` §4). It is also what step
            // 10's hot reload will watch.
            b.getInstallStep().dependOn(&b.addInstallDirectory(.{
                .source_dir = b.path(pkg.dir),
                .install_dir = .prefix,
                .install_subdir = b.fmt("content/{s}", .{pkg.stem}),
            }).step);

            // And the compiled assets over the top of them, into the one tree the registry
            // mounts. They are disjoint from the sources — a `.grid` stays a source and the
            // `.fgrid` beside it is what an asset record names — so the two installs never
            // write the same file.
            b.getInstallStep().dependOn(&b.addInstallDirectory(.{
                .source_dir = compiled.generated,
                .install_dir = .prefix,
                .install_subdir = b.fmt("content/{s}", .{pkg.stem}),
            }).step);
        }
    }

    // The public header, installed as an artifact of the build rather than copied by hand.
    // A native mod compiles against exactly the header the engine it will be loaded by was
    // built from, which is the only version of that sentence worth having.
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(
        b.path("engine/src/abi/foundry.h"),
        .header,
        "foundry.h",
    ).step);

    const run_sandbox = b.addRunArtifact(sandbox);
    run_sandbox.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_sandbox.addArgs(args);
    b.step("run", "Build and run samples/sandbox").dependOn(&run_sandbox.step);

    const run_room = b.addRunArtifact(room);
    run_room.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_room.addArgs(args);
    b.step("room", "Build and run samples/room").dependOn(&run_room.step);

    const run_sandbox3d = b.addRunArtifact(sandbox3d);
    run_sandbox3d.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_sandbox3d.addArgs(args);
    b.step("sandbox3d", "Build and run samples/sandbox3d (pass --msaa=1|4 after --)").dependOn(&run_sandbox3d.step);
    const run_court = b.addRunArtifact(court);
    run_court.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_court.addArgs(args);
    b.step("court", "Build and run the M26 court").dependOn(&run_court.step);
    const run_belfry = b.addRunArtifact(belfry);
    run_belfry.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_belfry.addArgs(args);
    b.step("belfry", "Build and run the M50 bell tower").dependOn(&run_belfry.step);

    const run_fpack = b.addRunArtifact(fpack);
    run_fpack.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_fpack.addArgs(args);
    b.step("fpack", "Build and run tools/fpack (pass arguments after --)").dependOn(&run_fpack.step);

    // Every `.fdt` in the repository in `data.format`'s canonical layout (M26 Step 10). It
    // writes nothing; `fpack fmt <path>` is how a file is put into that layout.
    const fdt_check = b.addRunArtifact(fpack);
    fdt_check.addArgs(&.{ "fmt", "--check" });
    for ([_][]const u8{ "content", "samples", "scripts", "tools" }) |dir| fdt_check.addDirectoryArg(b.path(dir));
    fdt_check.has_side_effects = true;
    b.step("fdt-check", "Check every .fdt in the repository is in canonical layout").dependOn(&fdt_check.step);
    // The editor grammar for `.fdt`, for authors (content-schemas.md §10, question 5).
    b.installFile("engine/src/data/fdt.tmLanguage.json", "share/foundry/fdt.tmLanguage.json");

    const run_editor = b.addRunArtifact(editor);
    run_editor.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_editor.addArgs(args);
    b.step("editor", "Build and run the content editor (pass explicit roots after --)")
        .dependOn(&run_editor.step);

    // A named bounded null run, separate from `test`: it is an application exit proof, not
    // a unit test, and its selected backend is part of what it proves. The ordinary check
    // graph still compiles this same executable for every configured target below.
    const editor_smoke_step = b.step("editor-smoke", "Replay the editor walkthrough over editor content in a bounded null run");
    if (platform_backend != .null or rhi_backend != .null) {
        editor_smoke_step.dependOn(&b.addFail("`editor-smoke` requires -Dplatform=null -Drhi=null").step);
    } else if (core_compiled) |compiled| {
        const smoke = b.addRunArtifact(editor);
        smoke.step.dependOn(b.getInstallStep());
        smoke.addArg("--source");
        smoke.addDirectoryArg(b.path("tools/editor/content"));
        smoke.addArg("--output");
        smoke.addArg(".zig-cache/editor-smoke");
        smoke.addArg("--dependency");
        smoke.addFileArg(compiled.fpk);
        // `--script` replays the deterministic walkthrough instead of reading a device, so
        // the null proof exercises clicks, tab changes and text entry rather than three
        // static frames. The walk selects and filters; it issues no command that writes.
        smoke.addArgs(&.{ "--preview", "--script" });
        smoke.expectExitCode(0);
        editor_smoke_step.dependOn(&smoke.step);
    } else {
        editor_smoke_step.dependOn(&b.addFail("`editor-smoke` runs only for a native target").step);
    }

    // **`dist` — a release, from explicit inputs** (`distribution.md` §8).
    //
    // It builds exactly one configuration per system: ReleaseSafe and SDL3, with Metal on
    // aarch64-macOS or Vulkan on x86_64-Windows (M17, ADR-0047). It
    // does not *impose* that configuration, it **requires** it, and the difference is worth
    // the sentence. A `build.zig` is not told which step was asked for, so a `dist` that
    // configured its own module graph would have to configure a macOS/SDL/Metal graph on
    // every build — including `zig build check -Dtarget=x86_64-linux-gnu -Dplatform=null`,
    // which exists precisely to need none of it. So the step states what it needs and
    // refuses anything else, which is what §8 asks for in the same breath: never silently
    // produce a headless or unsafe release.
    const dist_step = b.step("dist", "Stage a release of a sample (see -Dapp)");
    const distribution_step = b.step(
        "dist-developer-id",
        "Sign, notarize and staple a macOS release (explicit credentials required)",
    );
    if (distComplaint(b, target, optimize, platform_backend, rhi_backend)) |complaint| {
        dist_step.dependOn(&b.addFail(complaint).step);
        distribution_step.dependOn(&b.addFail(complaint).step);
    } else {
        // A bundle is an explicit bootstrap choice in the application, not a search the
        // engine performs. Compile the release entry point separately with that one fact;
        // the normal `run`/`room` artifacts retain the loose layout and all engine modules
        // are shared unchanged.
        const bundle_options = b.addOptions();
        bundle_options.addOption([]const u8, "platform_backend", @tagName(platform_backend));
        bundle_options.addOption([]const u8, "rhi_backend", @tagName(rhi_backend));
        bundle_options.addOption([]const u8, "revision", revision orelse "local");
        // Only a macOS release is a bundle. Windows keeps the loose `bin/` + `content/` layout,
        // and a Windows build told otherwise refuses to start: M17's clean-machine check
        // caught exactly that before anything was published.
        bundle_options.addOption(bool, "bundle_layout", target.result.os.tag == .macos);

        const release_mod = b.createModule(.{
            .root_source_file = b.path(switch (dist_app) {
                .room => "samples/room/main.zig",
                .sandbox => "samples/sandbox/main.zig",
                .editor => "tools/editor/main.zig",
                .court => "samples/court/main.zig",
                .belfry => "samples/belfry/main.zig",
            }),
            .target = target,
            .optimize = optimize,
        });
        const release_imports: []const []const u8 = if (dist_app == .court or dist_app == .belfry) &.{
            "app",    "asset", "audio", "anim",      "core",     "data",     "debug", "input",
            "locale", "mod",   "nav",   "physics3d", "render2d", "render3d", "scene", "ui",
        } else &.{
            "app",      "asset", "audio", "core", "data", "debug", "mod", "physics2d",
            "render2d", "rhi",   "scene", "ui",
        };
        for (release_imports) |name| release_mod.addImport(name, modules.get(name).?);
        release_mod.addImport("platform", platform_module);
        release_mod.addImport("build_options", bundle_options.createModule());
        // The room's mod screen is built through the public table, as the room's own module is.
        if (dist_app == .room or dist_app == .editor or dist_app == .belfry) release_mod.addImport("abi", modules.get("abi").?);
        if (dist_app == .belfry) release_mod.addImport("scripting", belfry_scripting);
        // The editor's client is the same header-only module the development build uses,
        // and `author` is its host's service; its bootstrap needs no bundle option.
        if (dist_app == .editor) {
            release_mod.addImport("author", modules.get("author").?);
            release_mod.addImport("editor_client", editor_client_mod);
        }
        if (dist_app == .sandbox) {
            release_mod.addImport("scripting", scripting_mod);
            release_mod.addImport("abi", modules.get("abi").?);
            release_mod.addImport("net", modules.get("net").?);
            release_mod.addImport("markers", markers_mod);
            if (rhi_backend == .metal) release_mod.addAnonymousImport("quad_metallib", .{
                .root_source_file = metalLibrary(b, "quad-release", &.{"samples/sandbox/shaders/quad.metal"}),
            });
        }
        const release_executable = b.addExecutable(.{
            .name = if (dist_app == .editor) "foundry-editor" else @tagName(dist_app),
            .root_module = release_mod,
        });

        const description = distDescription(b, dist_app, &content_packages, release_executable, revision);
        const tools: release.Tools = .{
            .fpack = fpack,
            .fstage = fstage.getEmittedBin(),
            .fmacos_verify = fmacos_verify.getEmittedBin(),
        };
        if (dist_app == .editor) {
            // The editor keeps its console on Windows: it is started from one as often as not,
            // and its usage and its log are where it says what it granted.
            const system = if (target.result.os.tag == .windows) "windows-x64" else "macos-arm64";
            var loose = description;
            if (target.result.os.tag == .windows) loose.executable_name = "foundry-editor.exe";
            const staged = release.stage(b, tools, loose);
            const install_stage = b.addInstallDirectory(.{
                .source_dir = staged,
                .install_dir = .prefix,
                .install_subdir = b.fmt("dist/editor/{s}", .{description.product_name}),
            });
            const zip = if (target.result.os.tag == .windows)
                b.addSystemCommand(&.{ "tar", "-a", "-c", "-f" })
            else
                b.addSystemCommand(&.{ "/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent" });
            const archive_name = b.fmt("Foundry-Editor-{s}.zip", .{system});
            if (target.result.os.tag == .windows) {
                const archive = zip.addOutputFileArg(archive_name);
                zip.addArg("-C");
                zip.addDirectoryArg(staged.dirname());
                zip.addArg(description.product_name);
                dist_step.dependOn(&b.addInstallFile(archive, b.fmt("dist/editor/{s}", .{archive_name})).step);
            } else {
                zip.addDirectoryArg(staged);
                const archive = zip.addOutputFileArg(archive_name);
                dist_step.dependOn(&b.addInstallFile(archive, b.fmt("dist/editor/{s}", .{archive_name})).step);
            }
            dist_step.dependOn(&install_stage.step);
            distribution_step.dependOn(&b.addFail("`dist-developer-id` signs the samples; the editor ships unsigned (ADR-0047)").step);
        } else if (target.result.os.tag == .windows) {
            // **Windows (M17, ADR-0047): the loose layout, zipped by the system's own tool.**
            // `bin/<name>.exe` beside `content/` is the layout `app.contentDirOf` already
            // resolves. It is unsigned: SmartScreen warns, and the release notes say how to
            // run it anyway. `tar.exe` ships with Windows 10 and later and writes zip with
            // `-a`, the way `ditto` does on macOS; no archiver is added to the build.
            // A player's program, not a tool: no console window beside the game. Logs still
            // reach the session log under the application's data directory.
            release_executable.subsystem = .windows;
            var windows = description;
            windows.executable_name = b.fmt("{s}.exe", .{release_executable.name});
            const staged = release.stage(b, tools, windows);
            const install_stage = b.addInstallDirectory(.{
                .source_dir = staged,
                .install_dir = .prefix,
                .install_subdir = b.fmt("dist/{s}/{s}", .{ @tagName(dist_app), description.product_name }),
            });
            const zip = b.addSystemCommand(&.{ "tar", "-a", "-c", "-f" });
            const archive = zip.addOutputFileArg(b.fmt("{s}-windows-x64.zip", .{description.product_name}));
            zip.addArg("-C");
            zip.addDirectoryArg(staged.dirname());
            zip.addArg(description.product_name);
            const install_zip = b.addInstallFile(archive, b.fmt("dist/{s}/{s}-windows-x64.zip", .{ @tagName(dist_app), description.product_name }));
            dist_step.dependOn(&install_stage.step);
            dist_step.dependOn(&install_zip.step);
            distribution_step.dependOn(&b.addFail("`dist-developer-id` signs a macOS release; Windows releases are unsigned (ADR-0047)").step);
        } else {
            const artifacts = release.macosApplication(b, tools, description, .local);
            const install_app = b.addInstallDirectory(.{
                .source_dir = artifacts.app,
                .install_dir = .prefix,
                .install_subdir = b.fmt("dist/{s}/{s}.app", .{ @tagName(dist_app), description.product_name }),
            });
            install_app.step.dependOn(artifacts.ready);
            const install_symbols = b.addInstallDirectory(.{
                .source_dir = artifacts.symbols,
                .install_dir = .prefix,
                .install_subdir = b.fmt("dist/{s}/{s}.app.dSYM", .{ @tagName(dist_app), description.product_name }),
            });
            install_symbols.step.dependOn(artifacts.ready);
            const install_zip = b.addInstallFile(
                artifacts.zip,
                b.fmt("dist/{s}/{s}-local.zip", .{ @tagName(dist_app), description.product_name }),
            );
            install_zip.step.dependOn(artifacts.ready);
            dist_step.dependOn(&install_app.step);
            dist_step.dependOn(&install_symbols.step);
            dist_step.dependOn(&install_zip.step);

            // Public signing/notarization is a separate, explicitly credentialed action. Merely
            // staging `dist` never touches a Developer ID identity, Keychain profile or network.
            if (signing_identity == null or notary_profile == null or revision == null) {
                distribution_step.dependOn(&b.addFail(
                    "`dist-developer-id` requires -Dsigning-identity, -Dnotary-profile and -Drevision; credentials stay in the named notarytool Keychain profile",
                ).step);
            } else {
                const signed = release.macosApplication(b, tools, description, .{ .developer_id = signing_identity.? });
                const notarized = release.notarizeMacos(b, description, signed, notary_profile.?);
                const install_notarized_app = b.addInstallDirectory(.{
                    .source_dir = notarized.app,
                    .install_dir = .prefix,
                    .install_subdir = b.fmt("dist/{s}-developer-id/{s}.app", .{ @tagName(dist_app), description.product_name }),
                });
                install_notarized_app.step.dependOn(notarized.ready);
                const install_notarized_symbols = b.addInstallDirectory(.{
                    .source_dir = notarized.symbols,
                    .install_dir = .prefix,
                    .install_subdir = b.fmt("dist/{s}-developer-id/{s}.app.dSYM", .{ @tagName(dist_app), description.product_name }),
                });
                install_notarized_symbols.step.dependOn(notarized.ready);
                const install_notarized_zip = b.addInstallFile(
                    notarized.zip,
                    b.fmt("dist/{s}-developer-id/{s}.zip", .{ @tagName(dist_app), description.product_name }),
                );
                install_notarized_zip.step.dependOn(notarized.ready);
                distribution_step.dependOn(&install_notarized_app.step);
                distribution_step.dependOn(&install_notarized_symbols.step);
                distribution_step.dependOn(&install_notarized_zip.step);
            }
        }
    }

    // Unit tests are colocated in source (project convention). One test binary per
    // module, all hung off `zig build test`.
    const test_step = b.step("test", "Run all unit tests");

    // Compiling without running is what makes the cross-compilation obligation
    // checkable: ADR-0008 requires the non-rendering modules to build for Windows and
    // Linux every milestone, with no obligation to *run* them there until a backend
    // exists. `zig build check -Dtarget=...` is that check.
    const check_step = b.step("check", "Compile everything without running it");

    const tls_qualification_tests = b.addTest(.{
        .name = "tls-qualification",
        .root_module = tls_qualification_mod,
    });
    check_step.dependOn(&tls_qualification_tests.step);
    const run_tls_qualification = b.addRunArtifact(tls_qualification_tests);
    test_step.dependOn(&run_tls_qualification.step);
    b.step("tls-qualification", "Run the qualified TLS provider's in-memory mTLS proof")
        .dependOn(&run_tls_qualification.step);

    // M16 Step 2's authenticated streams, end to end: real loopback sockets on this
    // machine and the deterministic memory carrier. Its identities are generated for the
    // run by a test-only C fixture that no other artifact links, so nothing that can issue
    // a certificate reaches `platform` and no key is ever committed (networking.md §4.1).
    const transport_streams_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/transport_streams.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    transport_streams_mod.addImport("platform", platform_module);
    transport_streams_mod.addImport("net", modules.get("net").?);
    transport_streams_mod.addIncludePath(b.path("engine/src/platform"));
    transport_streams_mod.addIncludePath(mbedtls.path("include"));
    transport_streams_mod.addCSourceFile(.{
        .file = b.path("engine/tests/fixtures/tls_identities.c"),
        .flags = mbedtls_c_flags,
    });
    const transport_streams_tests = b.addTest(.{
        .name = "transport-streams",
        .root_module = transport_streams_mod,
    });
    check_step.dependOn(&transport_streams_tests.step);
    const run_transport_streams = b.addRunArtifact(transport_streams_tests);
    test_step.dependOn(&run_transport_streams.step);
    b.step("transport-test", "Run M16's authenticated stream proofs: loopback, faults and refusals")
        .dependOn(&run_transport_streams.step);

    // M16 Step 3's sessions, over the same streams: admission, compatibility, the
    // allowlist, pre-authentication limits, deadlines and budgets. The same test-only
    // identity fixture supplies its certificates.
    const net_sessions_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/net_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    net_sessions_mod.addImport("core", modules.get("core").?);
    net_sessions_mod.addImport("platform", platform_module);
    net_sessions_mod.addImport("net", modules.get("net").?);
    net_sessions_mod.addIncludePath(mbedtls.path("include"));
    net_sessions_mod.addIncludePath(b.path("engine/src/platform"));
    net_sessions_mod.addCSourceFile(.{
        .file = b.path("engine/tests/fixtures/tls_identities.c"),
        .flags = mbedtls_c_flags,
    });
    const net_sessions_tests = b.addTest(.{
        .name = "net-sessions",
        .root_module = net_sessions_mod,
    });
    check_step.dependOn(&net_sessions_tests.step);
    const run_net_sessions = b.addRunArtifact(net_sessions_tests);
    test_step.dependOn(&run_net_sessions.step);
    b.step("net-session-test", "Run M16's session proofs: admission, refusal, limits, deadlines and teardown")
        .dependOn(&run_net_sessions.step);

    // M16 Step 5: the same sessions through `FoundryApi_v5` and nothing else — a real
    // service over the memory carrier, driven only by table calls, plus every refusal the
    // boundary owes a caller it cannot trust.
    const abi_networking_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/abi_networking.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    for ([_][]const u8{ "core", "net", "abi" }) |name| abi_networking_mod.addImport(name, modules.get(name).?);
    abi_networking_mod.addImport("platform", platform_module);
    abi_networking_mod.addIncludePath(mbedtls.path("include"));
    abi_networking_mod.addIncludePath(b.path("engine/src/platform"));
    abi_networking_mod.addCSourceFile(.{
        .file = b.path("engine/tests/fixtures/tls_identities.c"),
        .flags = mbedtls_c_flags,
    });
    const abi_networking_tests = b.addTest(.{
        .name = "abi-networking",
        .root_module = abi_networking_mod,
    });
    check_step.dependOn(&abi_networking_tests.step);
    const run_abi_networking = b.addRunArtifact(abi_networking_tests);
    test_step.dependOn(&run_abi_networking.step);
    b.step("abi-net-test", "Run M16's public networking proofs: FoundryApi_v5 over a real service")
        .dependOn(&run_abi_networking.step);

    // M16 Step 6: the connected sandbox across real processes on real loopback — a server,
    // two clients, a late join, a refused mismatch and a reconnect — each reaching the
    // network only as a windowed run does. Headless by requirement, because the proof reads
    // the installed null build's logs; identities are generated per run by the same
    // test-only fixture, linked into the driver and never into the sandbox.
    // The test-only identity fixture as a module, for the two sandbox networking proofs.
    const identities_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/fixtures/identities.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    identities_mod.addImport("platform", platform_module);
    identities_mod.addIncludePath(mbedtls.path("include"));
    identities_mod.addIncludePath(b.path("engine/src/platform"));
    identities_mod.addCSourceFile(.{
        .file = b.path("engine/tests/fixtures/tls_identities.c"),
        .flags = mbedtls_c_flags,
    });

    // M16 Step 7: refusal, authority and replay through the sandbox's own consumer, over the
    // deterministic memory carrier, so it is an ordinary test in every configuration.
    const net_matrix_mod = b.createModule(.{
        .root_source_file = b.path("samples/sandbox/net_matrix.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "core", "net", "abi" }) |name| net_matrix_mod.addImport(name, modules.get(name).?);
    net_matrix_mod.addImport("platform", platform_module);
    net_matrix_mod.addImport("identities", identities_mod);
    net_matrix_mod.addImport("markers", markers_mod);
    net_matrix_mod.addImport("foundry_api", markers_header_mod);
    const net_matrix_tests = b.addTest(.{ .name = "sandbox-net-matrix", .root_module = net_matrix_mod });
    check_step.dependOn(&net_matrix_tests.step);
    const run_net_matrix = b.addRunArtifact(net_matrix_tests);
    test_step.dependOn(&run_net_matrix.step);
    b.step("sandbox-net-matrix", "Run the shared markers against hostile, broken and slow peers, and replay a session")
        .dependOn(&run_net_matrix.step);

    const net_proof_step = b.step("sandbox-net-proof", "Run the connected sandbox as separate headless processes over loopback");
    if (platform_backend != .null or rhi_backend != .null) {
        net_proof_step.dependOn(&b.addFail("`sandbox-net-proof` requires -Dplatform=null -Drhi=null").step);
    } else if (!target.query.isNative()) {
        net_proof_step.dependOn(&b.addFail("`sandbox-net-proof` runs only for a native target").step);
    } else {
        const net_proof_mod = b.createModule(.{
            .root_source_file = b.path("samples/sandbox/net_proof.zig"),
            .target = target,
            .optimize = optimize,
        });
        net_proof_mod.addImport("platform", platform_module);
        net_proof_mod.addImport("identities", identities_mod);
        const net_proof = b.addExecutable(.{ .name = "sandbox-net-proof", .root_module = net_proof_mod });
        const run_net_proof = b.addRunArtifact(net_proof);
        run_net_proof.addArg(b.getInstallPath(.bin, sandbox.out_filename));
        if (b.args) |args| run_net_proof.addArgs(args);
        run_net_proof.step.dependOn(b.getInstallStep());
        run_net_proof.has_side_effects = true;
        net_proof_step.dependOn(&run_net_proof.step);
    }

    // Samples are part of the per-milestone portability obligation too: a sample that
    // stopped cross-compiling would be a milestone rule broken (ROADMAP), and finding
    // that out at release time is the expensive way.
    check_step.dependOn(&sandbox.step);
    check_step.dependOn(&room.step);
    check_step.dependOn(&sandbox3d.step);
    check_step.dependOn(&court.step);
    check_step.dependOn(&belfry.step);
    check_step.dependOn(&editor.step);

    // The samples' own tests, since M14: what each keeps on disk, read the way it reads it —
    // above all, a file an earlier build wrote (`mod-management.md` §6).
    for ([_]*std.Build.Module{ sandbox_mod, room_mod, sandbox3d_mod, court_mod, belfry_mod }) |sample_mod| {
        const sample_tests = b.addTest(.{ .root_module = sample_mod });
        const run_sample_tests = b.addRunArtifact(sample_tests);
        test_step.dependOn(&run_sample_tests.step);
        if (sample_mod == sandbox_mod) b.step("sandbox-test", "Run the sandbox's own tests").dependOn(&run_sample_tests.step);
        if (sample_mod == court_mod) b.step("court-test", "Run the court's package and movement tests").dependOn(&run_sample_tests.step);
        if (sample_mod == belfry_mod) b.step("belfry-test", "Run the bell tower's tests").dependOn(&run_sample_tests.step);
        if (sample_mod == sandbox3d_mod) {
            b.step("sandbox3d-test", "Run the 3D sample's content and workflow tests").dependOn(&run_sample_tests.step);
            const props_tests = b.addTest(.{ .root_module = sample_mod, .filters = &.{"props:"} });
            b.step("sandbox3d-props-test", "Run M25's content-prop validation, collision, ordering and reload proofs").dependOn(&b.addRunArtifact(props_tests).step);
            const native_tests = b.addTest(.{ .root_module = sample_mod, .filters = &.{"native3d:"} });
            b.step("sandbox3d-native-test", "Run M25's real-loader consent, movement, submission and cleanup proofs").dependOn(&b.addRunArtifact(native_tests).step);
            const tinker_tests = b.addTest(.{ .root_module = sample_mod, .filters = &.{ "tinker:", "grants:" } });
            b.step("sandbox3d-tinker-test", "Run M48's tinker: its replay, its save, its grants and its limits").dependOn(&b.addRunArtifact(tinker_tests).step);
            const gardener_tests = b.addTest(.{ .root_module = sample_mod, .filters = &.{"gardener:"} });
            b.step("sandbox3d-gardener-test", "Run M49's gardener: its replay, its save, its grants, its limits and its edits").dependOn(&b.addRunArtifact(gardener_tests).step);
            const yard_tests = b.addTest(.{ .root_module = sample_mod, .filters = &.{"yard:"} });
            b.step("sandbox3d-yard-test", "Run M38's yard: the baked hillside, the hull, the stage, its replay and the tilted stage").dependOn(&b.addRunArtifact(yard_tests).step);
        }
        check_step.dependOn(&sample_tests.step);
    }
    // The shared markers' codec, and the two halves of their boundary: a source scan for
    // routes that need no import, and a forbidden import compiled inside the markers' own
    // module graph — `foundry_api` and nothing else — which must keep failing.
    const markers_tests = b.addTest(.{ .root_module = markers_mod });
    check_step.dependOn(&markers_tests.step);
    const run_markers_tests = b.addRunArtifact(markers_tests);
    test_step.dependOn(&run_markers_tests.step);
    const markers_boundary_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("samples/sandbox/markers/boundary_test.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    check_step.dependOn(&markers_boundary_tests.step);
    const run_markers_boundary = b.addRunArtifact(markers_boundary_tests);
    test_step.dependOn(&run_markers_boundary.step);
    const forbidden_markers_import = b.addSystemCommand(&.{ b.graph.zig_exe, "build-obj", "-fno-emit-bin", "-lc" });
    forbidden_markers_import.addArgs(&.{ "--dep", "foundry_api" });
    forbidden_markers_import.addPrefixedFileArg("-Mprobe=", b.path("samples/sandbox/markers/forbidden_import.zig"));
    forbidden_markers_import.addPrefixedDirectoryArg("-I", b.path("engine/src/abi"));
    forbidden_markers_import.addPrefixedFileArg("-Mfoundry_api=", b.path("samples/sandbox/markers/header.zig"));
    forbidden_markers_import.expectExitCode(1);
    forbidden_markers_import.expectStdErrMatch("no module named 'net' available");
    test_step.dependOn(&forbidden_markers_import.step);
    const markers_boundary_step = b.step("markers-boundary", "Prove the shared markers cannot import implementation modules");
    markers_boundary_step.dependOn(&run_markers_tests.step);
    markers_boundary_step.dependOn(&run_markers_boundary.step);
    markers_boundary_step.dependOn(&forbidden_markers_import.step);

    const editor_tests = b.addTest(.{ .root_module = editor_mod });
    check_step.dependOn(&editor_tests.step);
    test_step.dependOn(&b.addRunArtifact(editor_tests).step);

    const editor_client_tests = b.addTest(.{ .root_module = editor_client_mod });
    check_step.dependOn(&editor_client_tests.step);
    test_step.dependOn(&b.addRunArtifact(editor_client_tests).step);

    // The authoring workflow, driven by deterministic input through the real table.  A
    // module of its own so the fixture's schema names — which production editor code may
    // not know (`editor.md` §11) — never reach the shipped application.
    const editor_workflow_mod = b.createModule(.{
        .root_source_file = b.path("tools/editor/workflow_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "abi", "author", "core", "data", "mod", "platform", "ui" }) |name| {
        editor_workflow_mod.addImport(name, modules.get(name).?);
    }
    editor_workflow_mod.addImport("editor_client", editor_client_mod);
    const editor_workflow_tests = b.addTest(.{ .root_module = editor_workflow_mod });
    check_step.dependOn(&editor_workflow_tests.step);
    const run_editor_workflow = b.addRunArtifact(editor_workflow_tests);
    test_step.dependOn(&run_editor_workflow.step);
    b.step("editor-workflow", "Drive the editor's authoring workflow with deterministic input")
        .dependOn(&run_editor_workflow.step);

    const editor_boundary_mod = b.createModule(.{
        .root_source_file = b.path("tools/editor/client/boundary_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    const editor_boundary_tests = b.addTest(.{ .root_module = editor_boundary_mod });
    check_step.dependOn(&editor_boundary_tests.step);
    const run_editor_boundary = b.addRunArtifact(editor_boundary_tests);
    test_step.dependOn(&run_editor_boundary.step);

    // A live negative probe complements the source scan: if the client graph is ever
    // accidentally granted `abi`, this command stops failing and the expectation fails.
    const forbidden_editor_import = b.addSystemCommand(&.{ b.graph.zig_exe, "build-obj", "-fno-emit-bin" });
    forbidden_editor_import.addFileArg(b.path("tools/editor/client/forbidden_import.zig"));
    forbidden_editor_import.expectExitCode(1);
    forbidden_editor_import.expectStdErrMatch("no module named 'abi' available");
    test_step.dependOn(&forbidden_editor_import.step);
    const editor_boundary_step = b.step("editor-boundary", "Prove the editor client cannot import implementation modules");
    editor_boundary_step.dependOn(&run_editor_boundary.step);
    editor_boundary_step.dependOn(&forbidden_editor_import.step);
    check_step.dependOn(&fpack.step);
    check_step.dependOn(&fstage.step);
    check_step.dependOn(&fmacos_verify.step);

    for (layering) |spec| {
        const unit_tests = b.addTest(.{ .root_module = modules.get(spec.name).? });
        check_step.dependOn(&unit_tests.step);

        const run = b.addRunArtifact(unit_tests);
        test_step.dependOn(&run.step);
        if (std.mem.eql(u8, spec.name, "render3d")) {
            b.step("render3d-test", "Run the 3D renderer and lighting reference tests").dependOn(&run.step);
        }
        if (std.mem.eql(u8, spec.name, "rhi")) {
            b.step("rhi-test", "Run the RHI contract and selected backend tests").dependOn(&run.step);
        }
        if (std.mem.eql(u8, spec.name, "abi")) {
            b.step("abi-test", "Run the public ABI agreement, refusal and caller-context tests").dependOn(&run.step);
        }
        if (std.mem.eql(u8, spec.name, "asset") or std.mem.eql(u8, spec.name, "audio") or std.mem.eql(u8, spec.name, "author") or std.mem.eql(u8, spec.name, "physics3d") or std.mem.eql(u8, spec.name, "anim") or std.mem.eql(u8, spec.name, "particles") or std.mem.eql(u8, spec.name, "nav") or std.mem.eql(u8, spec.name, "scene") or std.mem.eql(u8, spec.name, "debug") or std.mem.eql(u8, spec.name, "ui") or std.mem.eql(u8, spec.name, "render2d")) {
            b.step(b.fmt("{s}-test", .{spec.name}), b.fmt("Run the {s} unit tests", .{spec.name})).dependOn(&run.step);
        }
        if (std.mem.eql(u8, spec.name, "input")) {
            b.step("input-test", "Run the input action, context and source tests").dependOn(&run.step);
        }
        if (std.mem.eql(u8, spec.name, "locale")) {
            b.step("locale-test", "Run the locale record, tag and plural rule tests").dependOn(&run.step);
        }
        if (std.mem.eql(u8, spec.name, "app")) {
            b.step("app-test", "Run the engine loop, settings, profiles and bindings file tests").dependOn(&run.step);
        }
    }

    // The importer consumes asset values, not anim. This separate cross-layer proof joins
    // its compiled products to the kernel without granting author an implementation edge.
    const animation_import_mod = b.createModule(.{
        .root_source_file = b.path("engine/src/author/gltf/skin_proof.zig"),
        .target = target,
        .optimize = optimize,
    });
    // `physics3d` since M38 Step 7, because the translator this proof compiles bakes trees.
    for ([_][]const u8{ "core", "data", "asset", "anim", "physics3d" }) |name| animation_import_mod.addImport(name, modules.get(name).?);
    const animation_import_tests = b.addTest(.{ .root_module = animation_import_mod });
    check_step.dependOn(&animation_import_tests.step);
    const animation_import_run = b.addRunArtifact(animation_import_tests);
    test_step.dependOn(&animation_import_run.step);
    b.step("animation-import-test", "Sample and skin an imported glTF against a known pose").dependOn(&animation_import_run.step);

    const skin_jobs_mod = b.createModule(.{ .root_source_file = b.path("engine/tests/render_skin_jobs.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "core", "asset", "platform", "render3d", "rhi" }) |name| skin_jobs_mod.addImport(name, modules.get(name).?);
    const skin_jobs_tests = b.addTest(.{ .root_module = skin_jobs_mod });
    check_step.dependOn(&skin_jobs_tests.step);
    const skin_jobs_run = b.addRunArtifact(skin_jobs_tests);
    test_step.dependOn(&skin_jobs_run.step);
    b.step("render3d-jobs-test", "Compare renderer skin output under serial, reversed and real jobs").dependOn(&skin_jobs_run.step);

    // A rig from a compiled package, with no renderer in the import list: that is its point.
    const rigs_mod = b.createModule(.{ .root_source_file = b.path("engine/tests/animation_rigs.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "core", "data", "platform", "asset", "author", "anim", "scene" }) |name| rigs_mod.addImport(name, modules.get(name).?);
    const rigs_tests = b.addTest(.{ .root_module = rigs_mod });
    check_step.dependOn(&rigs_tests.step);
    const rigs_run = b.addRunArtifact(rigs_tests);
    test_step.dependOn(&rigs_run.step);
    b.step("rigs-test", "Build animation rigs from compiled content with no renderer").dependOn(&rigs_run.step);

    const model_content_mod = b.createModule(.{ .root_source_file = b.path("engine/tests/model_content.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "core", "data", "platform", "rhi", "asset", "author", "render3d", "render2d", "ui", "app" }) |name| model_content_mod.addImport(name, modules.get(name).?);
    const model_content_tests = b.addTest(.{ .root_module = model_content_mod, .filters = &.{"M24"} });
    b.step("model-content-test", "Run M24 model animation residency, reload and pairing proofs").dependOn(&b.addRunArtifact(model_content_tests).step);
    // The same model tests already belong to integration-test and its check binary.

    // Given the pipeline's options once they exist, below.
    var script_hosts: [3]?*std.Build.Module = @splat(null);
    if (script_mod) |mod| {
        const script_tests = b.addTest(.{ .root_module = mod });
        check_step.dependOn(&script_tests.step);
        const run_script_tests = b.addRunArtifact(script_tests);
        test_step.dependOn(&run_script_tests.step);
        // A separate headless entry point runs the runaway, recursion and heap fixtures
        // in child processes under a host-side wall-clock deadline. The runtime's own
        // deterministic guards decide the result; the deadline prevents a broken guard
        // from hanging the test runner (scripting.md §14).
        b.step("script-test", "Run headless scripting bridge tests").dependOn(&run_script_tests.step);

        const script_stress_mod = b.createModule(.{
            .root_source_file = b.path("engine/tests/script_stress.zig"),
            .target = target,
            .optimize = optimize,
        });
        script_stress_mod.addImport("script", mod);
        const script_stress = b.addExecutable(.{
            .name = "foundry-script-stress",
            .root_module = script_stress_mod,
        });
        check_step.dependOn(&script_stress.step);
        const run_script_stress = b.addRunArtifact(script_stress);
        test_step.dependOn(&run_script_stress.step);
        b.step("script-stress", "Run scripting stress cases under a host deadline").dependOn(&run_script_stress.step);

        // The bindings against the real table, a real world and real merged content. It is
        // its own binary because `script` is an optional consumer: the ordinary integration
        // suite must still build for a host that never fetched Lua.
        const script_integration = b.createModule(.{
            .root_source_file = b.path("engine/tests/script_bindings.zig"),
            .target = target,
            .optimize = optimize,
        });
        for ([_][]const u8{ "core", "asset", "data", "platform", "rhi", "scene", "app", "mod", "abi", "input", "ui" }) |name| {
            script_integration.addImport(name, modules.get(name).?);
        }
        script_integration.addImport("script", mod);
        // What `string.pack` makes, read by C (`lua-3d.md` §9).
        script_integration.link_libc = true;
        script_integration.addCSourceFile(.{ .file = b.path("engine/tests/script_bytes.c"), .flags = &.{"-std=c99"} });
        const script_integration_tests = b.addTest(.{ .root_module = script_integration });
        check_step.dependOn(&script_integration_tests.step);
        // The same over a host that lends everything it can (`lua-3d.md` §13). The fixture's own
        // tests belong to the ordinary suite, so only the scripts' run here.
        // Two binaries, so that the hostile ones run beside the others and not after them.
        const engine_tests = [_]struct { []const u8, []const u8, []const u8 }{
            .{ "script-engine-test", "engine/tests/script_engine.zig", "Run scripts against a host that lends every subsystem" },
            .{ "script-hostile-test", "engine/tests/script_hostile.zig", "Run hostile scripts beside an honest one" },
        };
        for (engine_tests, script_hosts[0..2]) |suite, *kept| {
            const script_engine = b.createModule(.{ .root_source_file = b.path(suite[1]), .target = target, .optimize = optimize });
            for ([_][]const u8{ "core", "data", "platform", "physics2d", "physics3d", "particles", "nav", "anim", "ui", "rhi", "asset", "mod", "render2d", "render3d", "scene", "audio", "app", "author", "debug", "abi", "input", "locale", "net" }) |name| {
                script_engine.addImport(name, modules.get(name).?);
            }
            script_engine.addImport("script", mod);
            // Certificates made for a run, for scripts that serve and join (`lua-3d.md` §12).
            script_engine.addImport("identities", identities_mod);
            script_engine.addAnonymousImport("courier.lua", .{ .root_source_file = b.path("samples/sandbox/testdata/mods/courier/scripts/courier.lua") });
            const script_engine_tests = b.addTest(.{ .name = suite[0], .root_module = script_engine, .filters = &.{"script_"} });
            kept.* = script_engine;
            check_step.dependOn(&script_engine_tests.step);
            const run_script_engine_tests = b.addRunArtifact(script_engine_tests);
            test_step.dependOn(&run_script_engine_tests.step);
            b.step(suite[0], suite[2]).dependOn(&run_script_engine_tests.step);
        }
        // The Lua in `docs/modding`, which `scripts/m49/guides.py` writes out as packages (§15).
        const script_guides = b.createModule(.{ .root_source_file = b.path("engine/tests/script_guides.zig"), .target = target, .optimize = optimize });
        for ([_][]const u8{ "core", "data", "platform", "physics3d", "anim", "ui", "rhi", "asset", "mod", "render2d", "render3d", "scene", "audio", "app", "author", "abi", "input", "net" }) |name| {
            script_guides.addImport(name, modules.get(name).?);
        }
        script_guides.addImport("script", mod);
        script_guides.addImport("identities", identities_mod);
        script_hosts[2] = script_guides;
        const script_guides_tests = b.addTest(.{ .name = "script-guides", .root_module = script_guides, .filters = &.{"script_guides"} });
        check_step.dependOn(&script_guides_tests.step);
        const run_script_guides = b.addRunArtifact(script_guides_tests);
        run_script_guides.has_side_effects = true;
        if (b.args) |args| if (args.len != 0) run_script_guides.setEnvironmentVariable("FOUNDRY_GUIDES", args[0]);
        b.step("script-guides", "Run a folder of the guides' Lua examples (scripts/m49/guides.py)").dependOn(&run_script_guides.step);
        const run_script_integration_tests = b.addRunArtifact(script_integration_tests);
        test_step.dependOn(&run_script_integration_tests.step);
        b.step("script-integration-test", "Run scripting tests against the real ABI and world").dependOn(&run_script_integration_tests.step);
    }

    // Tools are tested like modules are. `fpack`'s tests reach a real filesystem, which is
    // the point of them: everything below it is already hermetic, and what is left to prove
    // is exactly the part that touches a disk.
    // What a session leaves behind when a process does not come back. Its own binary, and
    // it re-invokes itself: the only honest way to exercise an unclean exit is for something
    // to actually exit uncleanly, and a test runner cannot (`distribution.md` §10).
    const diagnostics_stress_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/diagnostics_stress.zig"),
        .target = target,
        .optimize = optimize,
    });
    diagnostics_stress_mod.addImport("app", modules.get("app").?);
    diagnostics_stress_mod.addImport("platform", platform_module);
    const diagnostics_stress = b.addExecutable(.{
        .name = "foundry-diagnostics-stress",
        .root_module = diagnostics_stress_mod,
    });
    check_step.dependOn(&diagnostics_stress.step);
    test_step.dependOn(&b.addRunArtifact(diagnostics_stress).step);
    b.step("diagnostics-stress", "Run session lifecycle cases in child processes")
        .dependOn(&b.addRunArtifact(diagnostics_stress).step);

    const fpack_tests = b.addTest(.{ .root_module = fpack_mod });
    check_step.dependOn(&fpack_tests.step);
    test_step.dependOn(&b.addRunArtifact(fpack_tests).step);

    const fstage_tests = b.addTest(.{ .root_module = fstage_mod });
    check_step.dependOn(&fstage_tests.step);
    const run_fstage_tests = b.addRunArtifact(fstage_tests);
    test_step.dependOn(&run_fstage_tests.step);
    const distribution_test_step = b.step("distribution-test", "Run release staging and macOS artifact policy tests");
    distribution_test_step.dependOn(&run_fstage_tests.step);

    // Which packages each application's release holds, read from the descriptions themselves
    // rather than from what they were built from (`second3d.md` §12). `fpack` stands in for the
    // executable, which this does not look at.
    const dist_apps = b.addOptions();
    dist_apps.addOption([]const []const u8, "names", std.meta.fieldNames(DistApp));
    const dist_packages = b.allocator.alloc([]const u8, std.enums.values(DistApp).len) catch @panic("OOM");
    for (std.enums.values(DistApp), dist_packages) |app, *line| {
        line.* = "";
        for (distDescription(b, app, &content_packages, fpack, revision).packages) |package| {
            line.* = b.fmt("{s}{s}={s};", .{ line.*, package.stem, package.dir });
        }
    }
    dist_apps.addOption([]const []const u8, "packages", dist_packages);
    const dist_apps_mod = b.createModule(.{
        .root_source_file = b.path("tools/distribution/apps_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    dist_apps_mod.addOptions("dist_apps", dist_apps);
    const dist_apps_tests = b.addTest(.{ .name = "dist-apps", .root_module = dist_apps_mod });
    check_step.dependOn(&dist_apps_tests.step);
    const run_dist_apps_tests = b.addRunArtifact(dist_apps_tests);
    test_step.dependOn(&run_dist_apps_tests.step);
    distribution_test_step.dependOn(&run_dist_apps_tests.step);

    // Integration tests (CLAUDE.md §4.5): what no single module can test alone, because
    // testing it means standing above two of them. `render2d` registering a texture loader
    // into `asset` is the first: the modules deliberately cannot see each other — `asset`
    // is below and `render2d` has no `data` — so the seam between them is only reachable
    // from a consumer that has both, which is what `app` and a game are.
    // A real C99 native mod for the lifecycle integration test. It is a separately linked
    // dynamic library and sees only the public header, exactly like an external mod does.
    const c_mod_flags = &[_][]const u8{ "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Werror" };
    const pipeline_mod = testNativeLibrary(b, target, optimize, "pipeline_mod", "engine/tests/fixtures/native_mod.c", c_mod_flags);
    const shutdown_mod = testNativeLibrary(b, target, optimize, "shutdown_mod", "engine/tests/fixtures/shutdown_mod.c", c_mod_flags);
    const no_init_mod = testNativeLibrary(b, target, optimize, "no_init_mod", "engine/tests/fixtures/no_init_mod.c", c_mod_flags);
    const refused_mod = testNativeLibrary(b, target, optimize, "refused_mod", "engine/tests/fixtures/result_mod.c", c_mod_flags ++ [_][]const u8{"-DRESULT_CODE=-8"});
    const unknown_mod = testNativeLibrary(b, target, optimize, "unknown_mod", "engine/tests/fixtures/result_mod.c", c_mod_flags ++ [_][]const u8{"-DRESULT_CODE=2147483647"});
    const no_shutdown_mod = testNativeLibrary(b, target, optimize, "no_shutdown_mod", "engine/tests/fixtures/result_mod.c", c_mod_flags ++ [_][]const u8{"-DOMIT_SHUTDOWN"});
    const callback_refused_mod = testNativeLibrary(b, target, optimize, "callback_refused_mod", "engine/tests/fixtures/callback_refused_mod.c", c_mod_flags);
    // An external authoring client that runs, not merely one that compiles (`editor.md` §11).
    const author_mod = testNativeLibrary(b, target, optimize, "author_mod", "engine/tests/fixtures/author_mod.c", c_mod_flags);
    // And one that builds through v7's background job (`background.md` §9.3).
    const author_job_mod = testNativeLibrary(b, target, optimize, "author_job_mod", "engine/tests/fixtures/author_job_mod.c", c_mod_flags);
    const hostile3d_mod = testNativeLibrary(b, target, optimize, "hostile3d_mod", "engine/tests/fixtures/hostile3d_mod.c", c_mod_flags);
    const render3d_client = testNativeLibrary(b, target, optimize, "render3d_client", "engine/tests/fixtures/render3d_client.c", c_mod_flags);
    // Every v8 input call and refusal, from C (`input.md` §10).
    const input_client = testNativeLibrary(b, target, optimize, "input_client", "engine/tests/fixtures/input_client.c", c_mod_flags);
    // Every v9 save call and refusal, from C, round-tripped through saves (`saves.md` §10).
    const saves_client = testNativeLibrary(b, target, optimize, "saves_client", "engine/tests/fixtures/saves_client.c", c_mod_flags);
    // Every v10 policy and host call and refusal, from C (`public-api-v10.md` §3).
    const policy_client = testNativeLibrary(b, target, optimize, "policy_client", "engine/tests/fixtures/policy_client.c", c_mod_flags);
    // v10's jobs and asynchronous acquisition, from C (`public-api-v10.md` §4).
    const job_client = testNativeLibrary(b, target, optimize, "job_client", "engine/tests/fixtures/job_client.c", c_mod_flags);
    // v10's frame callback, from C (`public-api-v10.md` §4.3).
    const frame_client = testNativeLibrary(b, target, optimize, "frame_client", "engine/tests/fixtures/frame_client.c", c_mod_flags);
    // v10's runtime geometry, from C (`public-api-v10.md` §5).
    const geometry_client = testNativeLibrary(b, target, optimize, "geometry_client", "engine/tests/fixtures/geometry_client.c", c_mod_flags);
    // v10's particles, lights and look, from C (`public-api-v10.md` §6).
    const effects_client = testNativeLibrary(b, target, optimize, "effects_client", "engine/tests/fixtures/effects_client.c", c_mod_flags);
    // v10's bodies, from C (`public-api-v10.md` §7).
    const bodies_client = testNativeLibrary(b, target, optimize, "bodies_client", "engine/tests/fixtures/bodies_client.c", c_mod_flags);
    // v10's navigation, from C (`public-api-v10.md` §7).
    const nav_client = testNativeLibrary(b, target, optimize, "nav_client", "engine/tests/fixtures/nav_client.c", c_mod_flags);
    // v10's animation, from C (`public-api-v10.md` §8).
    const animator_client = testNativeLibrary(b, target, optimize, "animator_client", "engine/tests/fixtures/animator_client.c", c_mod_flags);
    // v10's sound, mix and music, from C (`public-api-v10.md` §9).
    const sound_client = testNativeLibrary(b, target, optimize, "sound_client", "engine/tests/fixtures/sound_client.c", c_mod_flags);
    // v10's text, strings and panels, from C (`public-api-v10.md` §10).
    const words_client = testNativeLibrary(b, target, optimize, "words_client", "engine/tests/fixtures/words_client.c", c_mod_flags);
    // v10's input writes, rumble and outputs, from C (`public-api-v10.md` §11).
    const controls_client = testNativeLibrary(b, target, optimize, "controls_client", "engine/tests/fixtures/controls_client.c", c_mod_flags);
    // Every forbidden thing v10 can be asked for, on purpose, from C (`public-api-v10.md` §14.2).
    const hostile_v10_mod = testNativeLibrary(b, target, optimize, "hostile_v10_mod", "engine/tests/fixtures/hostile_v10_mod.c", c_mod_flags);
    for ([_]*std.Build.Step.Compile{ pipeline_mod, shutdown_mod, no_init_mod, refused_mod, unknown_mod, no_shutdown_mod, callback_refused_mod, author_mod, author_job_mod, hostile3d_mod, render3d_client, input_client, saves_client, policy_client, job_client, frame_client, geometry_client, effects_client, bodies_client, nav_client, animator_client, sound_client, words_client, controls_client, hostile_v10_mod }) |library| {
        check_step.dependOn(&library.step);
    }

    const pipeline_options = b.addOptions();
    pipeline_options.addOptionPath("native_mod_path", pipeline_mod.getEmittedBin());
    pipeline_options.addOptionPath("shutdown_mod_path", shutdown_mod.getEmittedBin());
    pipeline_options.addOptionPath("no_init_mod_path", no_init_mod.getEmittedBin());
    pipeline_options.addOptionPath("refused_mod_path", refused_mod.getEmittedBin());
    pipeline_options.addOptionPath("unknown_mod_path", unknown_mod.getEmittedBin());
    pipeline_options.addOptionPath("no_shutdown_mod_path", no_shutdown_mod.getEmittedBin());
    pipeline_options.addOptionPath("callback_refused_mod_path", callback_refused_mod.getEmittedBin());
    pipeline_options.addOptionPath("author_mod_path", author_mod.getEmittedBin());
    pipeline_options.addOptionPath("author_job_mod_path", author_job_mod.getEmittedBin());
    pipeline_options.addOptionPath("hostile3d_mod_path", hostile3d_mod.getEmittedBin());
    pipeline_options.addOptionPath("render3d_client_path", render3d_client.getEmittedBin());
    pipeline_options.addOptionPath("input_client_path", input_client.getEmittedBin());
    pipeline_options.addOptionPath("saves_client_path", saves_client.getEmittedBin());
    pipeline_options.addOptionPath("policy_client_path", policy_client.getEmittedBin());
    pipeline_options.addOptionPath("job_client_path", job_client.getEmittedBin());
    pipeline_options.addOptionPath("frame_client_path", frame_client.getEmittedBin());
    pipeline_options.addOptionPath("geometry_client_path", geometry_client.getEmittedBin());
    pipeline_options.addOptionPath("effects_client_path", effects_client.getEmittedBin());
    pipeline_options.addOptionPath("bodies_client_path", bodies_client.getEmittedBin());
    pipeline_options.addOptionPath("nav_client_path", nav_client.getEmittedBin());
    pipeline_options.addOptionPath("animator_client_path", animator_client.getEmittedBin());
    pipeline_options.addOptionPath("sound_client_path", sound_client.getEmittedBin());
    pipeline_options.addOptionPath("words_client_path", words_client.getEmittedBin());
    pipeline_options.addOptionPath("controls_client_path", controls_client.getEmittedBin());
    pipeline_options.addOptionPath("hostile_v10_mod_path", hostile_v10_mod.getEmittedBin());
    // M30 Step 5 measures a stream's margin against the gallery's decodes (`music.md` §6.2).
    pipeline_options.addOptionPath("gallery_dir", b.path("samples/sandbox3d/content/models"));
    // M41 Step 4 pins the bytes the shipped environments prefilter to (`environment.md` §7.2).
    pipeline_options.addOptionPath("sandbox3d_content_dir", b.path("samples/sandbox3d/content"));
    pipeline_options.addOptionPath("court_content_dir", b.path("samples/court/content"));
    // M46 Step 2 reads the shipped languages from their source (`localization.md` §4).
    pipeline_options.addOptionPath("core_content_dir", b.path("content/core"));

    const integration_mod = b.createModule(.{
        .root_source_file = b.path("engine/tests/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "core", "data", "platform", "physics2d", "physics3d", "particles", "nav", "ui", "rhi", "asset", "mod", "render2d", "render3d", "scene", "audio", "app", "author", "debug", "abi", "input", "locale" }) |name| {
        integration_mod.addImport(name, modules.get(name).?);
    }
    integration_mod.addImport("mod_pipeline_options", pipeline_options.createModule());
    for (script_hosts) |found| if (found) |host| host.addImport("mod_pipeline_options", pipeline_options.createModule());

    const integration_tests = b.addTest(.{ .root_module = integration_mod });
    check_step.dependOn(&integration_tests.step);
    const run_integration_tests = b.addRunArtifact(integration_tests);
    test_step.dependOn(&run_integration_tests.step);
    b.step("integration-test", "Run package and subsystem integration tests").dependOn(&run_integration_tests.step);
    const public3d_mod = b.createModule(.{ .root_source_file = b.path("engine/tests/public3d.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "core", "data", "platform", "rhi", "asset", "author", "render3d", "render2d", "ui", "app", "abi", "scene", "physics3d" }) |name| public3d_mod.addImport(name, modules.get(name).?);
    public3d_mod.addImport("mod", modules.get("mod").?);
    public3d_mod.addImport("mod_pipeline_options", pipeline_options.createModule());
    const public3d_tests = b.addTest(.{ .root_module = public3d_mod, .filters = &.{"M25 v6"} });
    check_step.dependOn(&public3d_tests.step);
    b.step("abi-public3d-test", "Run M25 v6 ownership and per-call refusal proofs").dependOn(&b.addRunArtifact(public3d_tests).step);
    const public3d_proof = b.addTest(.{ .root_module = public3d_mod, .filters = &.{ "M25 v6 C99", "M25 v6 hostile native", "M25 v6 seeded" } });
    b.step("abi-public3d-proof", "Run M25 native conformance, hostile init and three 10,000-call sweeps").dependOn(&b.addRunArtifact(public3d_proof).step);
    // v10's behaviour tests on their own (also in `zig build test`), for M48's steps.
    const abi_v10_mod = b.createModule(.{ .root_source_file = b.path("engine/tests/abi_v10.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "core", "data", "platform", "rhi", "asset", "author", "render3d", "render2d", "ui", "app", "abi", "scene", "physics3d", "nav", "anim", "audio", "mod", "locale", "input" }) |name| abi_v10_mod.addImport(name, modules.get(name).?);
    abi_v10_mod.addImport("mod_pipeline_options", pipeline_options.createModule());
    const abi_v10_tests = b.addTest(.{ .root_module = abi_v10_mod, .filters = &.{ "abi_policy", "abi_frame", "abi_geometry", "abi_effects", "abi_bodies", "abi_nav", "abi_animation", "abi_sound", "abi_words", "abi_controls", "abi_hostile", "M48 a posed" } });
    b.step("abi-v10-test", "Run FoundryApi_v10's behaviour tests").dependOn(&b.addRunArtifact(abi_v10_tests).step);

    // Real native windows on this machine's own window system (`vulkan.md` §4, M13 Step 2).
    // Its own step rather than part of `test`: it opens windows, so it needs a desktop
    // session, and the headless bar has none. `check` still compiles it, so it cannot rot
    // between the runs that need it.
    if (platform_backend == .sdl3) {
        const native_window_mod = b.createModule(.{
            .root_source_file = b.path("engine/tests/native_window.zig"),
            .target = target,
            .optimize = optimize,
        });
        native_window_mod.addImport("platform", platform_module);
        const native_window_tests = b.addTest(.{ .root_module = native_window_mod });
        check_step.dependOn(&native_window_tests.step);
        b.step("native-window-test", "Open real native windows through SDL3 (needs a desktop session)")
            .dependOn(&b.addRunArtifact(native_window_tests).step);

        // Gamepads through SDL3's virtual joysticks (`input.md` §4.3, M45 Step 2), apart from
        // `test` for the same reason: SDL's real gamepad subsystem and its HID drivers start, which
        // a headless build machine may refuse. No window opens, so it needs no focus.
        const gamepad_mod = b.createModule(.{
            .root_source_file = b.path("engine/tests/gamepad.zig"),
            .target = target,
            .optimize = optimize,
        });
        gamepad_mod.addImport("platform", platform_module);
        const gamepad_tests = b.addTest(.{ .root_module = gamepad_mod });
        check_step.dependOn(&gamepad_tests.step);
        b.step("gamepad-test", "Drive SDL3's virtual gamepads through the platform (needs a desktop machine)")
            .dependOn(&b.addRunArtifact(gamepad_tests).step);

        // Audio outputs through SDL3 (`input.md` §5, M45 Step 3), apart from `test` because it
        // opens the machine's real outputs, which a headless build machine may not have. The
        // device plays silence, so nothing is heard.
        const audio_output_mod = b.createModule(.{
            .root_source_file = b.path("engine/tests/audio_output.zig"),
            .target = target,
            .optimize = optimize,
        });
        audio_output_mod.addImport("platform", platform_module);
        const audio_output_tests = b.addTest(.{ .root_module = audio_output_mod });
        check_step.dependOn(&audio_output_tests.step);
        b.step("audio-output-test", "Move a silent device across this machine's audio outputs through SDL3 (needs a desktop machine)")
            .dependOn(&b.addRunArtifact(audio_output_tests).step);
    }

    // Presentation to real windows through Vulkan (`vulkan.md` §8, M13 Step 7), apart from `test`
    // for the same reason: a swapchain presents only in a desktop session.
    if (rhi_backend == .vulkan) {
        const vulkan_window_mod = b.createModule(.{
            .root_source_file = b.path("engine/tests/vulkan_window.zig"),
            .target = target,
            .optimize = optimize,
        });
        vulkan_window_mod.addImport("platform", platform_module);
        vulkan_window_mod.addImport("rhi", rhi_module);
        const vulkan_window_tests = b.addTest(.{ .name = "vulkan-window", .root_module = vulkan_window_mod });
        check_step.dependOn(&vulkan_window_tests.step);
        b.step("vulkan-window-test", "Present to real windows through Vulkan, validation required (needs a desktop session)")
            .dependOn(&b.addRunArtifact(vulkan_window_tests).step);
    }
}

/// What `-Drhi=vulkan` adds to the ordinary graph (`docs/design/vulkan.md` §3): the headers, the
/// checked SPIR-V the backend and renderer embed, and two steps of the backend's own. `vulkan-test`
/// runs the backend's tests against this machine's driver with validation required, and
/// `vulkan-check` compiles them for a target this host cannot run.
fn vulkanGraph(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    platform_backend: PlatformBackend,
    rhi_module: *std.Build.Module,
    platform_module: *std.Build.Module,
    render2d_module: *std.Build.Module,
    render3d_module: *std.Build.Module,
) void {
    switch (target.result.os.tag) {
        .windows, .linux => {},
        else => std.debug.panic(
            "-Drhi=vulkan targets Windows and Linux; target is '{s}'. Use -Drhi=metal on macOS, " ++
                "or -Dtarget=x86_64-windows-gnu or -Dtarget=x86_64-linux-gnu to cross-compile.",
            .{@tagName(target.result.os.tag)},
        ),
    }
    if (platform_backend != .sdl3) {
        std.debug.panic("-Drhi=vulkan needs -Dplatform=sdl3: its tests create a surface for a real window", .{});
    }

    // **The only place the Vulkan headers enter the build graph**, attached to `rhi` and to
    // nothing else (ADR-0038). Lazy, so no other configuration ever fetches them.
    const headers = b.lazyDependency("vulkan_headers", .{}) orelse return;
    rhi_module.addIncludePath(headers.path("include"));
    // `xlib_opaque.h`, so a Linux build needs no system X11 headers.
    rhi_module.addIncludePath(b.path("engine/src/rhi/backends/vulkan"));
    // Linux opens the system loader with the C runtime's `dlopen` (`Library.openSystem`).
    rhi_module.link_libc = true;
    platform_module.link_libc = true;

    // ADR-0038's producer runs on the build host, never the target. `glslangValidator`
    // emits one Vulkan 1.3 SPIR-V module per GLSL stage; `spirv-val` checks the binary,
    // then Foundry's small agreement tool checks the exact locations, sets, bindings and
    // block offsets that the CPU producers rely on. Its copied output is the only byte
    // path the runtime can embed, so neither validation gate is advisory.
    const spirv_module = b.createModule(.{
        .root_source_file = b.path("engine/src/rhi/backends/vulkan/spirv.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const checker_module = b.createModule(.{
        .root_source_file = b.path("tools/shadercheck/main.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    checker_module.addImport("spirv", spirv_module);
    const checker = b.addExecutable(.{ .name = "fshadercheck", .root_module = checker_module });

    const sprite_vertex = vulkanShaderStage(b, checker, "sprite-vertex", "engine/src/render2d/shaders/sprite.vert.glsl", "vert", "sprite_vertex");
    const sprite_fragment = vulkanShaderStage(b, checker, "sprite-fragment", "engine/src/render2d/shaders/sprite.frag.glsl", "frag", "sprite_fragment");
    const glyph_fragment = vulkanShaderStage(b, checker, "glyph-fragment", "engine/src/render2d/shaders/glyph.frag.glsl", "frag", "glyph_fragment");
    const glyph_sdf_fragment = vulkanShaderStage(b, checker, "glyph-sdf-fragment", "engine/src/render2d/shaders/glyph_sdf.frag.glsl", "frag", "glyph_sdf_fragment");
    const quad_vertex = vulkanShaderStage(b, checker, "quad-vertex", "samples/sandbox/shaders/quad.vert.glsl", "vert", "quad_vertex");
    const quad_fragment = vulkanShaderStage(b, checker, "quad-fragment", "samples/sandbox/shaders/quad.frag.glsl", "frag", "quad_fragment");
    const unlit_vertex = vulkanShaderStage(b, checker, "unlit-vertex", "engine/src/render3d/shaders/unlit.vert.glsl", "vert", "unlit_vertex");
    const unlit_color_vertex = vulkanShaderStage(b, checker, "unlit-color-vertex", "engine/src/render3d/shaders/unlit_color.vert.glsl", "vert", "unlit_color_vertex");
    const unlit_uv_vertex = vulkanShaderStage(b, checker, "unlit-uv-vertex", "engine/src/render3d/shaders/unlit_uv.vert.glsl", "vert", "unlit_uv_vertex");
    const unlit_uv_color_vertex = vulkanShaderStage(b, checker, "unlit-uv-color-vertex", "engine/src/render3d/shaders/unlit_uv_color.vert.glsl", "vert", "unlit_uv_color_vertex");
    const unlit_fragment = vulkanShaderStage(b, checker, "unlit-fragment", "engine/src/render3d/shaders/unlit.frag.glsl", "frag", "unlit_fragment");
    const unlit_mask_fragment = vulkanShaderStage(b, checker, "unlit-mask-fragment", "engine/src/render3d/shaders/unlit_mask.frag.glsl", "frag", "unlit_mask_fragment");
    const tone_vertex = vulkanShaderStage(b, checker, "tone-vertex", "engine/src/render3d/shaders/tone.vert.glsl", "vert", "tone_vertex");
    const tone_fragment = vulkanShaderStage(b, checker, "tone-fragment", "engine/src/render3d/shaders/tone.frag.glsl", "frag", "tone_fragment");
    const bloom_down = vulkanShaderStage(b, checker, "bloom-down", "engine/src/render3d/shaders/bloom_down.frag.glsl", "frag", "bloom_down");
    const bloom_up = vulkanShaderStage(b, checker, "bloom-up", "engine/src/render3d/shaders/bloom_up.frag.glsl", "frag", "bloom_up");
    const sky_vertex = vulkanShaderStage(b, checker, "sky-vertex", "engine/src/render3d/shaders/sky.vert.glsl", "vert", "sky_vertex");
    const sky_fragment = vulkanShaderStage(b, checker, "sky-fragment", "engine/src/render3d/shaders/sky.frag.glsl", "frag", "sky_fragment");
    const layered_vertex = vulkanShaderStage(b, checker, "layered-vertex", "engine/src/rhi/backends/vulkan/shaders/layered.vert.glsl", "vert", "layered_vertex");
    const cube_fragment = vulkanShaderStage(b, checker, "cube-fragment", "engine/src/rhi/backends/vulkan/shaders/cube.frag.glsl", "frag", "cube_fragment");
    const array_fragment = vulkanShaderStage(b, checker, "array-fragment", "engine/src/rhi/backends/vulkan/shaders/array.frag.glsl", "frag", "array_fragment");

    for ([_]struct { name: []const u8, bytes: std.Build.LazyPath }{
        .{ .name = "sprite_vertex_spirv", .bytes = sprite_vertex },
        .{ .name = "sprite_fragment_spirv", .bytes = sprite_fragment },
        .{ .name = "quad_vertex_spirv", .bytes = quad_vertex },
        .{ .name = "quad_fragment_spirv", .bytes = quad_fragment },
        .{ .name = "layered_vertex_spirv", .bytes = layered_vertex },
        .{ .name = "cube_fragment_spirv", .bytes = cube_fragment },
        .{ .name = "array_fragment_spirv", .bytes = array_fragment },
    }) |stage| rhi_module.addAnonymousImport(stage.name, .{ .root_source_file = stage.bytes });
    render2d_module.addAnonymousImport("sprite_vertex_spirv", .{ .root_source_file = sprite_vertex });
    render2d_module.addAnonymousImport("sprite_fragment_spirv", .{ .root_source_file = sprite_fragment });
    render2d_module.addAnonymousImport("glyph_fragment_spirv", .{ .root_source_file = glyph_fragment });
    render2d_module.addAnonymousImport("glyph_sdf_fragment_spirv", .{ .root_source_file = glyph_sdf_fragment });
    render3d_module.addAnonymousImport("unlit_vertex_spirv", .{ .root_source_file = unlit_vertex });
    render3d_module.addAnonymousImport("unlit_color_vertex_spirv", .{ .root_source_file = unlit_color_vertex });
    render3d_module.addAnonymousImport("unlit_uv_vertex_spirv", .{ .root_source_file = unlit_uv_vertex });
    render3d_module.addAnonymousImport("unlit_uv_color_vertex_spirv", .{ .root_source_file = unlit_uv_color_vertex });
    render3d_module.addAnonymousImport("unlit_fragment_spirv", .{ .root_source_file = unlit_fragment });
    render3d_module.addAnonymousImport("unlit_mask_fragment_spirv", .{ .root_source_file = unlit_mask_fragment });
    inline for (0..8) |i| {
        const stage = vulkanShaderStageDefines(b, checker, b.fmt("lit-vertex-{d}", .{i}), "engine/src/render3d/shaders/lit.vert.glsl", "vert", b.fmt("lit_vertex_{d}", .{i}), &.{
            if (i & 1 != 0) "-DCOLOR=1" else "-DNO_COLOR=1",
            if (i & 2 != 0) "-DUV=1" else "-DNO_UV=1",
            if (i & 4 != 0) "-DTANGENT=1" else "-DNO_TANGENT=1",
        });
        render3d_module.addAnonymousImport(b.fmt("lit_vertex_{d}_spirv", .{i}), .{ .root_source_file = stage });
    }
    inline for (0..4) |i| {
        const stage = vulkanShaderStageDefines(b, checker, b.fmt("lit-fragment-{d}", .{i}), "engine/src/render3d/shaders/lit.frag.glsl", "frag", b.fmt("lit_fragment_{d}", .{i}), &.{
            if (i & 1 != 0) "-DMASK=1" else "-DNO_MASK=1",
            if (i & 2 != 0) "-DNORMAL_MAP=1" else "-DNO_NORMAL_MAP=1",
        });
        render3d_module.addAnonymousImport(b.fmt("lit_fragment_{d}_spirv", .{i}), .{ .root_source_file = stage });
    }
    render3d_module.addAnonymousImport("tone_vertex_spirv", .{ .root_source_file = tone_vertex });
    for (0..4) |i| {
        const stage = vulkanShaderStageDefines(b, checker, b.fmt("shadow-vertex-{d}", .{i}), "engine/src/render3d/shaders/shadow.vert.glsl", "vert", b.fmt("shadow_vertex_{d}", .{i}), &.{ if (i & 1 != 0) "-DCOLOR=1" else "-DNO_COLOR=1", if (i & 2 != 0) "-DUV=1" else "-DNO_UV=1" });
        render3d_module.addAnonymousImport(b.fmt("shadow_vertex_{d}_spirv", .{i}), .{ .root_source_file = stage });
    }
    for (0..3) |i| {
        const stage = vulkanShaderStageDefines(b, checker, b.fmt("shadow-fragment-{d}", .{i}), "engine/src/render3d/shaders/shadow.frag.glsl", "frag", b.fmt("shadow_fragment_{d}", .{i}), &.{ if (i == 1) "-DMASK=1" else "-DNO_MASK=1", if (i == 2) "-DTRANSLUCENT=1" else "-DNO_TRANSLUCENT=1" });
        render3d_module.addAnonymousImport(b.fmt("shadow_fragment_{d}_spirv", .{i}), .{ .root_source_file = stage });
    }
    render3d_module.addAnonymousImport("tone_fragment_spirv", .{ .root_source_file = tone_fragment });
    render3d_module.addAnonymousImport("bloom_down_spirv", .{ .root_source_file = bloom_down });
    render3d_module.addAnonymousImport("bloom_up_spirv", .{ .root_source_file = bloom_up });
    render3d_module.addAnonymousImport("sky_vertex_spirv", .{ .root_source_file = sky_vertex });
    render3d_module.addAnonymousImport("sky_fragment_spirv", .{ .root_source_file = sky_fragment });
    for (0..2) |i| {
        const stage = vulkanShaderStageDefines(b, checker, b.fmt("particle-fragment-{d}", .{i}), "engine/src/render3d/shaders/particle.frag.glsl", "frag", if (i == 1) "particle_mask_fragment" else "particle_fragment", &.{if (i == 1) "-DMASK=1" else "-DNO_MASK=1"});
        render3d_module.addAnonymousImport(b.fmt("particle_fragment_{d}_spirv", .{i}), .{ .root_source_file = stage });
    }

    const tests = b.addTest(.{ .name = "rhi-vulkan", .root_module = rhi_module });
    b.step("vulkan-check", "Compile the Vulkan backend's tests without running them").dependOn(&tests.step);
    b.step("vulkan-test", "Run the Vulkan backend's tests on this machine's driver, validation required")
        .dependOn(&b.addRunArtifact(tests).step);
}

/// One declared GLSL input to one checked SPIR-V output. Tool names intentionally resolve
/// through the operator's PATH, like `xcrun` for Metal: AGENTS.md pins their versions and
/// installation roots, while no workstation path enters the build description.
fn vulkanShaderStage(
    b: *std.Build,
    checker: *std.Build.Step.Compile,
    name: []const u8,
    source: []const u8,
    stage: []const u8,
    profile: []const u8,
) std.Build.LazyPath {
    return vulkanShaderStageDefines(b, checker, name, source, stage, profile, &.{});
}

fn vulkanShaderStageDefines(
    b: *std.Build,
    checker: *std.Build.Step.Compile,
    name: []const u8,
    source: []const u8,
    stage: []const u8,
    profile: []const u8,
    defines: []const []const u8,
) std.Build.LazyPath {
    const compile = b.addSystemCommand(&.{ "glslangValidator", "-V", "--target-env", "vulkan1.3", "-S", stage, "-o" });
    const compiled = compile.addOutputFileArg(b.fmt("{s}.unchecked.spv", .{name}));
    compile.addArgs(defines);
    compile.addFileArg(b.path(source));

    const validate = b.addSystemCommand(&.{ "spirv-val", "--target-env", "vulkan1.3" });
    validate.addFileArg(compiled);

    const agreement = b.addRunArtifact(checker);
    agreement.step.dependOn(&validate.step);
    agreement.addFileArg(compiled);
    agreement.addArg(profile);
    return agreement.addOutputFileArg(b.fmt("{s}.spv", .{name}));
}

/// What `dist` stages for `app`: its name, its identity and its files.
///
/// **Its packages are `core` and the one its own name spells**, looked up by stem. They were indices
/// into the list until M50, and the editor staged `sandbox3d`'s content once that was added before it.
/// Built for every `DistApp` on every configuration, so `tools/distribution/apps_test.zig` can check
/// each one, whatever `-Dapp` says.
fn distDescription(
    b: *std.Build,
    app: DistApp,
    content_packages: []const release.Package,
    executable: *std.Build.Step.Compile,
    revision: ?[]const u8,
) release.Description {
    const packages = b.allocator.alloc(release.Package, 2) catch @panic("OOM");
    for ([_][]const u8{ "core", @tagName(app) }, packages) |stem, *package| {
        package.* = release.packageNamed(content_packages, stem) orelse
            std.debug.panic("no content package is called '{s}'", .{stem});
    }
    return switch (app) {
        .court => .{
            .product_name = "Foundry Court",
            .bundle_id = "dev.foundry.court",
            .product_version = "0.26.0",
            .executable = executable,
            .packages = packages,
            .license_id = "Apache-2.0",
            .license_file = b.path("LICENSE"),
            .notice_file = b.path("NOTICE"),
            .licenses_dir = "THIRD_PARTY_LICENSES",
            .icon = b.path("brand/foundry.icns"),
            .revision = revision,
        },
        .belfry => .{
            .product_name = "Foundry Belfry",
            .bundle_id = "dev.foundry.belfry",
            .product_version = "0.50.0",
            .executable = executable,
            .packages = packages,
            .license_id = "Apache-2.0",
            .license_file = b.path("LICENSE"),
            .notice_file = b.path("NOTICE"),
            .licenses_dir = "THIRD_PARTY_LICENSES",
            .icon = b.path("brand/foundry.icns"),
            .revision = revision,
        },
        // The room is the default because it is the sample M9's exit criterion names: a
        // small game rather than a page of frame statistics (`distribution.md` §1).
        .room => .{
            .product_name = "Foundry Room",
            .bundle_id = "dev.foundry.room",
            .product_version = "0.17.1",
            .executable = executable,
            .packages = packages,
            .license_id = "Apache-2.0",
            .license_file = b.path("LICENSE"),
            .notice_file = b.path("NOTICE"),
            .licenses_dir = "THIRD_PARTY_LICENSES",
            // The samples are Foundry's own artifacts, so they wear Foundry's mark. A
            // game supplies its own here; the engine never supplies one for it.
            .icon = b.path("brand/foundry.icns"),
            // The window icon is an asset of the sample's own kind, which the stager
            // cannot resolve by itself and requires by name (`distribution.md` §8).
            .extra_files = extraFiles(b, &.{.{ .staged = "content/room/icon.png", .source = b.path("samples/room/content/icon.png") }}),
            .revision = revision,
        },
        // The second artifact, and not for symmetry: it is the one that carries scripts,
        // so it is what proves a release retains runtime `.lua` and that the room's does
        // not accidentally ship any (§2, §8).
        .sandbox => .{
            .product_name = "Foundry Sandbox",
            .bundle_id = "dev.foundry.sandbox",
            .product_version = "0.17.1",
            .executable = executable,
            .packages = packages,
            // The samples are Foundry's, so Foundry's license is the application's and
            // its packages declare the same one. A game states its own here, and records
            // Foundry as an entry in its own licenses directory (ADR-0017).
            .license_id = "Apache-2.0",
            .license_file = b.path("LICENSE"),
            .notice_file = b.path("NOTICE"),
            .licenses_dir = "THIRD_PARTY_LICENSES",
            .icon = b.path("brand/foundry.icns"),
            .extra_files = extraFiles(b, &.{.{ .staged = "content/sandbox/icon.png", .source = b.path("samples/sandbox/content/icon.png") }}),
            .revision = revision,
        },
        // **A tool, not a player's program** (`docs/modding/editor.md`). Loose on every
        // system — `bin/` beside `content/` — because it is run from a terminal or by
        // double-clicking the executable, and its default workspace sits beside both.
        .editor => .{
            .product_name = "Foundry Editor",
            .bundle_id = "dev.foundry.editor",
            .product_version = "0.17.2",
            .executable = executable,
            .packages = packages,
            .license_id = "Apache-2.0",
            .license_file = b.path("LICENSE"),
            .notice_file = b.path("NOTICE"),
            .licenses_dir = "THIRD_PARTY_LICENSES",
            // The header a native mod or an outside authoring client compiles against,
            // from the same build as the editor beside it.
            .extra_files = extraFiles(b, &.{
                .{ .staged = "include/foundry.h", .source = b.path("engine/src/abi/foundry.h") },
                .{ .staged = "README.txt", .source = b.path("tools/editor/RELEASE_README.txt") },
            }),
            .revision = revision,
        },
    };
}

/// `files` where the build keeps them: a description outlives the function that made it.
fn extraFiles(b: *std.Build, files: []const release.ExtraFile) []const release.ExtraFile {
    return b.allocator.dupe(release.ExtraFile, files) catch @panic("OOM");
}

/// Why this build cannot stage a release, or null if it can.
///
/// Every reason at once rather than the first one: an operator who has to run the command
/// four times to learn four things is an operator who will stop reading the message.
fn distComplaint(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    platform_backend: PlatformBackend,
    rhi_backend: RhiBackend,
) ?[]const u8 {
    var wrong: std.ArrayList([]const u8) = .empty;

    const windows = target.result.os.tag == .windows;
    if (!(target.result.os.tag == .macos and target.result.cpu.arch == .aarch64) and
        !(windows and target.result.cpu.arch == .x86_64))
    {
        wrong.append(b.allocator, b.fmt("the target is {t}-{t}, and a release is aarch64-macos or x86_64-windows", .{
            target.result.cpu.arch, target.result.os.tag,
        })) catch @panic("OOM");
    } else if (!target.query.isNative()) {
        // Content is compiled by *running* the content compiler, and a program built for
        // another system is a program this one cannot run (`distribution.md` §8). So the
        // release target is the machine, and is left unstated rather than restated: naming
        // it explicitly also produces a target Zig no longer calls native, which is enough
        // to stop SDL building against this machine's SDK.
        wrong.append(
            b.allocator,
            "the target was stated explicitly, and a release is staged natively: leave -Dtarget off",
        ) catch @panic("OOM");
    }
    if (optimize != .ReleaseSafe) {
        wrong.append(b.allocator, b.fmt("the optimization mode is {t}, and a release is ReleaseSafe", .{optimize})) catch @panic("OOM");
    }
    if (platform_backend != .sdl3) {
        wrong.append(b.allocator, "the platform backend is null, and a release opens a window") catch @panic("OOM");
    }
    const wanted: RhiBackend = if (windows) .vulkan else .metal;
    if (rhi_backend != wanted) {
        wrong.append(b.allocator, b.fmt("the graphics backend is {t}, and this release draws with {t}", .{ rhi_backend, wanted })) catch @panic("OOM");
    }
    if (wrong.items.len == 0) return null;

    var message: std.Io.Writer.Allocating = .init(b.allocator);
    const out = &message.writer;
    out.writeAll("`dist` stages one configuration and this build is not it:\n") catch @panic("OOM");
    for (wrong.items) |reason| out.print("  - {s}\n", .{reason}) catch @panic("OOM");
    out.writeAll(
        \\
        \\Stage a release with:
        \\  zig build dist -Dapp=room -Dplatform=sdl3 -Drhi=metal -Doptimize=ReleaseSafe    (macOS)
        \\  zig build dist -Dapp=room -Dplatform=sdl3 -Drhi=vulkan -Doptimize=ReleaseSafe   (Windows)
        \\
    ) catch @panic("OOM");
    return message.written();
}

/// The qualified provider and `platform`'s C transport seam, as one static library
/// (ADR-0045, `networking.md` Step 2). Its C flags and configuration header are the ones
/// Step 1 qualified; `socket.c` and `tls.c` are compiled with the same flags so the
/// provider's structure layouts agree across the seam.
fn transportLibrary(
    b: *std.Build,
    dependency: *std.Build.Dependency,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    module.addIncludePath(b.path("engine/src/platform"));
    module.addIncludePath(b.path("engine/src/platform/transport"));
    module.addIncludePath(dependency.path("include"));
    module.addIncludePath(dependency.path("library"));
    inline for (mbedtls_sources) |name| {
        module.addCSourceFile(.{ .file = dependency.path("library/" ++ name), .flags = mbedtls_c_flags });
    }
    inline for (.{ "socket.c", "tls.c" }) |name| {
        module.addCSourceFile(.{ .file = b.path("engine/src/platform/transport/" ++ name), .flags = mbedtls_c_flags });
    }
    // Windows alone links OS facilities: `ws2_32` for Winsock (and for the platform
    // `inet_pton` Mbed TLS's X.509 IP-SAN parser selects under MinGW,
    // `_WIN32_WINNT >= 0x0600`), and `bcrypt` for entropy.
    if (target.result.os.tag == .windows) {
        module.linkSystemLibrary("ws2_32", .{});
        module.linkSystemLibrary("bcrypt", .{});
    }
    return b.addLibrary(.{ .name = "foundry-transport", .linkage = .static, .root_module = module });
}

/// Step 1's qualification harness over the same provider library `platform` links.
fn configureMbedTlsQualification(
    b: *std.Build,
    module: *std.Build.Module,
    dependency: *std.Build.Dependency,
    transport_library: *std.Build.Step.Compile,
) void {
    module.addIncludePath(b.path("engine/src/platform"));
    module.addIncludePath(dependency.path("include"));
    module.addIncludePath(dependency.path("library"));
    module.addIncludePath(dependency.path("tests/include"));
    module.addCSourceFile(.{
        .file = b.path("engine/tests/tls_qualification.c"),
        .flags = mbedtls_c_flags,
    });
    module.addCSourceFile(.{
        .file = dependency.path("tests/src/certs.c"),
        .flags = mbedtls_c_flags,
    });
    module.linkLibrary(transport_library);
}

const mbedtls_c_flags = &.{
    "-std=c99",
    "-Wall",
    "-Wextra",
    "-Werror",
    "-Wno-unused-function",
    "-fno-fast-math",
    "-D_FILE_OFFSET_BITS=64",
    "-DMBEDTLS_CONFIG_FILE=\"foundry_mbedtls_config.h\"",
};

// The release's generated sources are named explicitly so the build cannot
// silently start compiling a new upstream file after a pin change. Mbed TLS's own
// socket and timing helpers are intentionally absent: `platform` supplies the
// transport (`socket.c`) and the certificate clock (`tls.c`) itself.
const mbedtls_sources = .{
    "aes.c",                "aesce.c",             "aesni.c",                                "aria.c",              "asn1parse.c",           "asn1write.c",
    "base64.c",             "bignum.c",            "bignum_core.c",                          "bignum_mod.c",        "bignum_mod_raw.c",      "block_cipher.c",
    "camellia.c",           "ccm.c",               "chacha20.c",                             "chachapoly.c",        "cipher.c",              "cipher_wrap.c",
    "cmac.c",               "constant_time.c",     "ctr_drbg.c",                             "debug.c",             "des.c",                 "dhm.c",
    "ecdh.c",               "ecdsa.c",             "ecjpake.c",                              "ecp.c",               "ecp_curves.c",          "ecp_curves_new.c",
    "entropy.c",            "entropy_poll.c",      "error.c",                                "gcm.c",               "hkdf.c",                "hmac_drbg.c",
    "lmots.c",              "lms.c",               "md.c",                                   "md5.c",               "memory_buffer_alloc.c", "mps_reader.c",
    "mps_trace.c",          "nist_kw.c",           "oid.c",                                  "padlock.c",           "pem.c",                 "pk.c",
    "pk_ecc.c",             "pk_wrap.c",           "pkcs12.c",                               "pkcs5.c",             "pkcs7.c",               "pkparse.c",
    "pkwrite.c",            "platform.c",          "platform_util.c",                        "poly1305.c",          "psa_crypto.c",          "psa_crypto_aead.c",
    "psa_crypto_cipher.c",  "psa_crypto_client.c", "psa_crypto_driver_wrappers_no_static.c", "psa_crypto_ecp.c",    "psa_crypto_ffdh.c",     "psa_crypto_hash.c",
    "psa_crypto_mac.c",     "psa_crypto_pake.c",   "psa_crypto_random.c",                    "psa_crypto_rsa.c",    "psa_crypto_se.c",       "psa_crypto_slot_management.c",
    "psa_crypto_storage.c", "psa_its_file.c",      "psa_util.c",                             "ripemd160.c",         "rsa.c",                 "rsa_alt_helpers.c",
    "sha1.c",               "sha256.c",            "sha3.c",                                 "sha512.c",            "ssl_cache.c",           "ssl_ciphersuites.c",
    "ssl_client.c",         "ssl_cookie.c",        "ssl_debug_helpers_generated.c",          "ssl_msg.c",           "ssl_ticket.c",          "ssl_tls.c",
    "ssl_tls12_client.c",   "ssl_tls12_server.c",  "ssl_tls13_client.c",                     "ssl_tls13_generic.c", "ssl_tls13_keys.c",      "ssl_tls13_server.c",
    "threading.c",          "version.c",           "version_features.c",                     "x509.c",              "x509_create.c",         "x509_crl.c",
    "x509_crt.c",           "x509_csr.c",          "x509write.c",                            "x509write_crt.c",     "x509write_csr.c",
};

fn testNativeLibrary(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    name: []const u8,
    source: []const u8,
    flags: []const []const u8,
) *std.Build.Step.Compile {
    const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    // Zig's C object cache can miss a header-only edit (AGENTS.md §4). Make each native
    // fixture's command depend on the exact header it claims to consume as well.
    module.addCMacro("FOUNDRY_TEST_HEADER_REVISION", b.fmt("0x{x}ULL", .{std.hash.Wyhash.hash(0, @embedFile("engine/src/abi/foundry.h"))}));
    module.addIncludePath(b.path("engine/src/abi"));
    module.addCSourceFile(.{ .file = b.path(source), .flags = flags });
    return b.addLibrary(.{ .name = name, .linkage = .dynamic, .root_module = module });
}

/// Compiles MSL into a `.metallib`, per ADR-0015: `xcrun metal` turns each source into an
/// `.air`, then `xcrun metallib` links them together.
///
/// **Always through `xcrun`, never a hardcoded path** (ADR-0014). The Metal toolchain is an
/// on-demand component living on a versioned mount that moves between Xcode updates, so a
/// path recorded today is wrong after the next one.
///
/// This is also the concrete answer to ADR-0014's claim that Foundry needs no separate build
/// tool: a shader compiler is an ordinary build step with declared inputs and outputs, so
/// Zig caches it and rebuilds it exactly when a source changes. No Make, no Ninja, no script.
///
/// Returns the linked library as a `LazyPath`, which the consumer decides what to do with.
/// Today the sandbox embeds it; from M3 shaders are assets loaded through the content system
/// (ADR-0015), and this step becomes what `tools/fpack` invokes rather than what a sample does.
fn metalLibrary(b: *std.Build, name: []const u8, sources: []const []const u8) std.Build.LazyPath {
    const link = b.addSystemCommand(&.{ "xcrun", "metallib" });

    for (sources) |source| {
        const compile = b.addSystemCommand(&.{ "xcrun", "metal", "-c" });
        compile.addFileArg(b.path(source));
        // Line tables and embedded source, so an Xcode frame capture shows the shader that
        // actually ran rather than disassembly. Confirming frame capture works is part of
        // M1, and it is much less useful without these (ADR-0012).
        compile.addArgs(&.{ "-gline-tables-only", "-frecord-sources" });
        compile.addArg("-o");
        link.addFileArg(compile.addOutputFileArg(b.fmt("{s}.air", .{std.fs.path.stem(source)})));
    }

    link.addArg("-o");
    return link.addOutputFileArg(b.fmt("{s}.metallib", .{name}));
}
