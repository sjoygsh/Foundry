# CLAUDE.md — Foundry Engine

The persistent source of truth for Foundry's core ideas, architectural principles,
development rules and durable decisions.

**This file changes rarely.** It holds things that stay true across sessions. It is not an
implementation diary. Current status lives in `PROJECT_STATE.md`; individual decisions and
their reasoning live in `docs/adr/`.

---

## 0. How to use this file

**At the start of every session:**

1. Read this file.
2. Read `PROJECT_STATE.md`.
3. Read `docs/ROADMAP.md` if the current milestone is unclear.
4. Inspect the actual code before assuming anything about it.
5. Summarize your understanding of the current state back to the user.
6. Continue from the existing architecture. Do not restart or redesign completed systems.

**Use the workflow skills whenever they apply.** Foundry's recurring workflows exist as
user-level Claude Code skills, and they are the standard way to do this work, not optional
shortcuts (Codex has the same three; see `AGENTS.md` §6):

* `foundry-resume-after-agent` — first, whenever another agent, model or session changed the
  repository since the last trusted handoff: reconcile the history and verify it before new work.
* `foundry-milestone-design` — when planning a new milestone: the design document, ADRs, scoped
  steps and exit criteria, then a stop before Step 1.
* `foundry-milestone-step` — when beginning, continuing, finishing or closing a numbered
  milestone step: one bounded step, completed and persisted, then a stop.

When more than one applies, resume first, then exactly the workflow the request needs. The skills
supplement this file and the repository's documents; they never override them, relax
verification or widen the user's authorization. If one is unavailable, say so and follow its
workflow directly rather than silently skipping it.

**Before making a significant change**, check it against the Invariants (§3). If a change
would violate one, stop and discuss it with the user first.

**When an important architectural decision is made**, write an ADR (§8) and update this file
if the decision changes anything durable.

**If an old decision here conflicts with a newer deliberate one**, update this file. Never let
contradictory rules accumulate. Never silently remove or weaken a core principle — if a change
would alter Foundry's fundamental direction, raise it explicitly with the user.

---

## 1. What Foundry is

A modular game engine, 2D first, with a clean path to 3D, intended for building real games
rather than demonstrating programming. The long-term ambition is a general-purpose engine
comparable in scope to Creation Engine, Unity or Godot.

It is developed incrementally over a long period. Optimize for **actually finishing things**,
not for producing impressive-looking code quickly.

**The plan is 150 engine milestones, M0 to M149, then M150, the certified release, and it is
a gradual ascent, not a sprint** (ADR-0060). `docs/ROADMAP.md` lists them all. The count says how far there is to go, never how
fast: every milestone is still designed when its turn comes, accepted by the owner, built one
step at a time and left runnable. The total is fixed; a split is paid for by a merge.

---

## 2. Core philosophy

### Foundry owns its abstractions

This is the organizing principle. Everything below follows from it.

* **SDL3 is a current implementation choice for the platform layer, not Foundry's identity.**
* **Metal, Vulkan and Direct3D are renderer backends, not Foundry's public API.**
* **Zig is the implementation language, with C ABI interoperability as a future boundary.**

Foundry defines the interfaces the rest of the engine and the game layer see. Implementation
choices sit behind those interfaces and must be replaceable without rewriting the engine or
the game layer.

### The rest

* Modular and extensible; major subsystems can be replaced or upgraded without rewriting the
  engine.
* 2D first, with 3D designed for and not designed *around*.
* Cross-platform where reasonably practical.
* Suitable for real game development.
* Every milestone leaves behind something runnable.
* Minimal dependence on proprietary technology.
* Structured like a real software project: source control, documentation, testing, profiling,
  sensible architecture — from the beginning.
* **Modding is a fundamental feature, not a later addition.** Systems that may eventually be
  exposed to mods are designed with proper boundaries and stable interfaces rather than
  requiring access to arbitrary engine internals.

### Development rules

1. Design before implementation.
2. Prefer simple, understandable architecture over premature optimization.
3. Do not add a dependency merely because it saves a small amount of code.
4. When a subsystem becomes complex, explain the architectural choices before implementing.
5. Keep the engine modular.
6. Every major milestone produces a runnable result.
7. Avoid overengineering for hypothetical future requirements. The long roadmap schedules
   capabilities; it does not license building past what a milestone's own sample needs.
8. Always distinguish: what we need **now**, what we should **design for** now, and what should
   be **postponed**.
9. If the user proposes something architecturally problematic, say so directly and explain why.
10. Never make a major architectural decision silently on the user's behalf.
11. Maintain the running record of decisions in `docs/adr/`.
12. **Never sacrifice future moddability merely because implementing mod support early is
    inconvenient.** If a decision could make modding substantially harder, identify that risk
    before proceeding.
13. Prefer choices that let Foundry evolve without forcing major rewrites.
14. Do not add complexity solely because a larger engine does it that way.
15. When uncertain, investigate and present the tradeoffs. Do not guess.
16. Keep documentation proportional and useful to future sessions.
17. **Nothing a milestone takes on is deferred** (the owner's decision, 2026-10-17). The
    project now has a fixed, estimated size (ADR-0060), so there is no "later" outside it.
    Everything a milestone's design includes is finished in that milestone before it closes:
    each step, each exit criterion, and each limit found along the way. A design may leave
    something out only by naming the roadmap milestone that owns it. "Returns when a game
    asks", or a trigger with no milestone, is not an answer. A milestone that proves too
    large is split by ADR-0060's rule, and is never closed with its own work still open.

---

## 3. Invariants

**These must not be violated without explicit discussion with the user.** They are cheap to
maintain now and extremely expensive to retrofit. Each exists to keep modding, serialization,
hot reload, tooling or reproducibility possible.

**I1 — Generational handles, never raw pointers, across subsystem boundaries.**
Anything addressable (entity, asset, texture, buffer, component) is referred to by a
`{ index, generation }` handle. Raw pointers may exist inside a subsystem; they never cross
one, are never stored long-term, and are never serialized.

**I2 — Stable, namespaced string IDs for all content.**
Content is identified as `namespace:name` (e.g. `foundry:item.torch`), hashed to a stable
numeric ID at build time and resolved to a runtime handle at load. Content IDs are **never**
derived from load order, array position or file offset. *Bethesda's load-order-indexed FormIDs
are the specific anti-pattern being avoided; they are the root cause of a large fraction of
real-world mod fragility.*

**I3 — The base game is content package zero.**
Engine and first-party content loads through exactly the same content-package path mods use.
There is no privileged loading path. This is the strongest available guarantee that the mod
path works: we are always using it ourselves.

**I4 — There is exactly one public API surface.**
Native mods, the future scripting host, external tools and any future language bindings all go
through one versioned C ABI (§5). Internal engine code does not use it. Nothing gets a private
back door — including the editor.

**I5 — The engine hardcodes no game content.**
No item, entity type, rule table or gameplay constant lives in engine source. Content is data.
Engine code provides mechanisms; content provides specifics.

**I6 — Registries are runtime-populated.**
Component types, asset loaders, systems and content schemas are registered at runtime through
data structures, not fixed at compile time. Native code may use `comptime` helpers to *produce*
the registration data, but the registry itself must accept entries a mod could also supply.

**I7 — Module layering is enforced by the build graph, not by convention.**
A lower layer cannot import a higher one because the build does not give it access (§4.2).
Modularity that relies on discipline alone decays.

**I8 — Anything crossing a boundary is versioned.**
The public ABI, content schemas, compiled asset formats and save files all carry explicit
version information, and loading code handles an unrecognised version gracefully rather than
by undefined behaviour.

**I9 — Simulation is deterministic-friendly.**
The same binary, same inputs and same seed produce the same result. Fixed timestep; no global
RNG; stable and documented iteration order wherever order affects outcomes; no wall-clock reads
inside simulation; no behaviour dependent on pointer values; deterministic content merge; no
fast-math. Bit-exactness across machines is explicitly *not* guaranteed (ADR-0013).

---

## 4. Architecture

### 4.1 Decisions

| Area | Decision | ADR |
| --- | --- | --- |
| Language | Zig, pinned stable release, never master; C ABI only at the public boundary | [0001](docs/adr/0001-language-zig.md) |
| Platforms | macOS/Apple Silicon primary; Windows x64 runtime-proven on Vulkan in M13; Linux x64 headless/server runtime-proven in M16.5 and desktop (X11 and Wayland) in M18 | [0008](docs/adr/0008-target-platforms.md), with [0033](docs/adr/0033-vulkan-second-backend.md), [0039](docs/adr/0039-linux-after-the-first-game.md) and [0046](docs/adr/0046-linux-headless-servers-before-release.md) |
| Platform layer | SDL3 behind Foundry's own platform interface, via a Zig package | [0002](docs/adr/0002-platform-layer-sdl3.md) |
| Rendering | Foundry's own RHI with native backends; Metal first, null backend validates | [0003](docs/adr/0003-renderer-own-rhi-metal-first.md) |
| Second backend | Vulkan, covering Windows and Linux with one backend. Windows is proven in M13, Linux in M18. D3D12 was "not planned" and is now a later third backend (M135–M136) | [0033](docs/adr/0033-vulkan-second-backend.md), whose M13 Linux gate [0039](docs/adr/0039-linux-after-the-first-game.md) supersedes, and whose D3D12 line [0060](docs/adr/0060-a-150-milestone-roadmap.md) supersedes |
| Vulkan execution | Vulkan 1.3, one graphics/present queue, unextended WSI; submission and presentation-resource lifetime kept separate; platform-owned native window payloads | [0037](docs/adr/0037-vulkan-execution-and-presentation.md) |
| Vulkan shaders and tools | Hand-written GLSL variants compiled to SPIR-V by pinned Vulkan SDK tools; Khronos headers inside `rhi` only; the OS loader opened at runtime | [0038](docs/adr/0038-vulkan-shaders-and-toolchain.md) |
| RHI hardening | Completion-backed retirement, usage validation and distinct transient/fatal frame outcomes; implemented in M11 | [0035](docs/adr/0035-rhi-lifetime-and-validation.md) |
| Threading | Parallelism is an explicit `core.Jobs`; fork-join over data-determined chunks, combined in chunk order; systems keep their order; nothing in the ABI yet | [0036](docs/adr/0036-explicit-deterministic-jobs.md) |
| Background work | An explicit `core.Tasks` and a minimal graph of background and main-thread nodes on a second pool beside the frame's; arrival is presentation, never simulation; amends ADR-0036's decision 2; implemented in M27 (2026-10-18) | [0061](docs/adr/0061-background-tasks-beside-the-frame.md) |
| Asset loading | A loader may split into a pure `decode` off the main thread and a `finish` on it, and `load` is their composition; `acquire` and `asset_acquire` stay synchronous; a split may stage its upload on the pool (Step 10's revision note); implemented in M27 (2026-10-18) | [0062](docs/adr/0062-assets-load-in-two-phases.md) |
| Runtime geometry | Runtime meshes, textures and materials are `render3d` resources named by handle and owned by their creator, never content (no ID, no override, no save); they may refer to compiled content and never the reverse; they change in place outside a frame's submission window and keep their handles; a material keeps alive what it binds; destroys inside the window are deferred, writes refused; filled on the background pool by `render3d.Uploads` and finished at the game's pump; implemented in M28 (2026-10-23) | [0063](docs/adr/0063-runtime-geometry-is-owned-by-handle.md) |
| Particles | `particles` at L1 on `core` alone: emitter descriptions as validated values, a fixed-capacity store and a deterministic step from ticks, owning its trig so a pin does not depend on a linked libm; emitters are `foundry:particle_emitter` records naming an ordinary material; running emitters are `render3d.Particles` handles, never content; drawn as runtime meshes staged directly; `foundry:shading.particle` takes premultiplied vertex colour so additive and covering particles share one pipeline; implemented in M29 (2026-10-24) | [0064](docs/adr/0064-particles-are-a-simulation-drawn-through-runtime-meshes.md) |
| Compressed audio | Foundry decodes its own Ogg Vorbis in Zig, in `asset`, beside WAV: one logical stream, one or two channels, floor 1 only, everything else refused by name; tested against the reference libvorbis, built by `zig cc` in scratch by a developer script and never by the build; implemented in M30 (2026-10-27) | [0065](docs/adr/0065-foundry-decodes-its-own-ogg-vorbis.md) |
| Streamed audio and music | A streamed sound stays compressed and is decoded on the background pool into a ring per stream, an underrun keeping the timeline; the mixer gains a sample clock, frame-exact scheduled starts and two ramped gains per voice; `audio.Music` sequences `foundry:music_playlist` and `foundry:music_stinger` records over the mixer's public game-thread API; implemented in M30 (2026-10-27) | [0066](docs/adr/0066-streamed-voices-and-music-on-a-sample-clock.md) |
| Buses and effects | The mix is a tree of `foundry:audio_bus` records linked child to parent, each with up to eight effects from a fixed engine set (filter, delay, FDN reverb, compressor, lookahead limiter), each its own record; buffers and state allocated when the tree is built, a changed tree swapped by one command; mods configure effects and never supply DSP; arithmetic `exp2`/`log2` in `core`; accepted and implemented in M31 (2026-10-27) | [0067](docs/adr/0067-buses-and-effects-are-content-mixed-by-engine-nodes.md) |
| Spatial audio | One listener and a position per spatial voice, placed on the game thread in `Mixer.update` from `foundry:audio_attenuation` (distance, constant-power pan, game-supplied occlusion as gain and a one-pole low-pass), interpolated across the next buffer; output stays stereo; HRTF is M144's, Doppler M55's, surround not planned; accepted and implemented in M31 (2026-10-27) | [0068](docs/adr/0068-spatial-voices-are-placed-on-the-game-thread.md) |
| Navigation meshes | `nav` at L1 on `core` alone builds them from copied collision triangles by the published voxel method, reimplemented in Zig; `foundry:nav_mesh` is a recipe (sources, the controller's four agent quantities, resolution), and the mesh is built at load from the merged store on the background pool, owned by its creator, never content or saved; accepted 2026-10-28, implemented in M32 (2026-10-29) | [0069](docs/adr/0069-navigation-meshes-are-built-from-collision-at-load.md) |
| Agents | Search, `nav.Crowd` and ORCA avoidance live in `nav` as values a game owns and ticks: a crowd gives each agent a wish, the game moves the body and reports it; a running obstacle is a source in a whole rebuild, and a rebuilt mesh reaches a tick only as a recorded input (ADR-0061's decision 4); accepted 2026-10-30, implemented in M33 (2026-10-31) | [0070](docs/adr/0070-agents-are-values-a-game-ticks.md) |
| Animation playback | Playback is `anim.Player`, a fixed value on `core` alone, and a pose is never state; `foundry:animator` is that value under an engine name, so a world saves it; `foundry:animation_set` says what a clip means, and none of that enters a clip's bytes; `asset.Rigs` builds rigs below the renderer; root motion is a wish a game carries out, and events are IDs reported on the tick; accepted 2026-10-31, implemented in M34 (2026-11-06) | [0071](docs/adr/0071-playback-is-a-value-a-component-saves.md) |
| Animation logic | A state machine is a content record, `foundry:animation_machine`, named by the figure and not the set; it drives up to three layers of `anim.Player`, override or additive under per-joint masks, from up to eight named parameters saved with its place in `foundry:animator` v2; masks, additive clips and sync groups are `foundry:animation_set` v2's; it runs in `anim` on validated values; accepted 2026-11-06, implemented in M35 (2026-11-06) | [0072](docs/adr/0072-a-state-machine-is-content-that-drives-layers.md) |
| Inverse kinematics | Two closed-form solvers in `anim` correct an evaluated pose from model-space targets the game finds with its own queries; `anim.Feet` places legs with contacts read from clips and foot locking, `anim.Aim` turns a chain within a limit; presentation only, never saved, stepped once a tick; legs and aim chains are `foundry:animation_set` v3's; accepted 2026-11-07, implemented in M36 (2026-11-09) | [0073](docs/adr/0073-inverse-kinematics-corrects-a-pose.md) |
| Blend spaces | A blend is named like a clip and played by a channel in laps, re-anchored each tick, mixing up to four loops on a line or a full grid; its events are its heaviest clip's; set v3 defines it and `foundry:animation_machine` v2's `axes` place it from parameters; nothing saved changes; accepted 2026-11-07, implemented in M36 (2026-11-09) | [0074](docs/adr/0074-a-blend-space-is-played-like-a-clip.md) |
| Platforms and pushing | A kinematic body moved by `moveBody` records its motion, and a character standing on it is carried by that motion, swept, turned only about the world's up; a body moved into a character pushes it through its controller and reports `crushed`; pushing is a ratio on a body or a character, one level deep, in slide order; no dynamics; accepted 2026-11-09, implemented in M37 (2026-11-09) | [0075](docs/adr/0075-platforms-and-pushing-without-dynamics.md) |
| Collision geometry II | `.fcol` v2 carries a surface (a content ID `physics3d` reports and never interprets) and a one-sided flag per triangle; a body scales its mesh or hull, poses staying rigid; `foundry:collision_import` produces a proxy and `foundry:model` v3 names its collision; accepted 2026-11-09, implemented in M37 (2026-11-09) | [0076](docs/adr/0076-collision-geometry-gains-surfaces-scale-and-proxies.md) |
| Collision structures | A balanced bounding-volume tree over bodies and a mesh tree baked into `.fcol` v3 find candidates and never decide an answer: bodies found are sorted by handle and tested as a scan would; a tree from outside is validated in linear time and refused when wrong; `author` is granted `physics3d` and bakes at 1,024 triangles and above; accepted 2026-11-10, implemented in M38 (2026-11-11) | [0077](docs/adr/0077-collision-structures-never-decide-an-answer.md) |
| Hulls and triangle pairs | A hull has faces, found by `physics3d` from its points, and is compiled content, `foundry:collision_hull`; a ray, a sphere and a capsule meet a triangle by closed-form routines in place of GJK, the cast and depth unchanged, and the walking pins move once; accepted 2026-11-10, implemented in M38 (2026-11-11) | [0078](docs/adr/0078-hulls-have-faces-and-triangle-pairs-are-closed-form.md) |
| Cascaded shadows | The one directional caster's shadow is up to four cascades at the practical split, each M22's sphere fit over its slice snapped to its own texels, one cascade being M22's map bit for bit; they are tiles of one depth atlas, not a texture array, which M40's spot and point shadows will share; a receiver picks its cascade by view depth and blends at seams; the count, weight and band are the host's `Config`; accepted 2026-11-13, implemented in M39 (2026-11-14) | [0079](docs/adr/0079-directional-shadows-are-cascades-in-one-atlas.md) |
| Local shadows | Spot and point lights cast into tiles a buddy allocator grants each frame from the shadow atlas, now a row of square pages, the cascades its first grants on M39's tiles; lights nearest first, sized by screen coverage, dropped and counted when the atlas is full, at most 32 tiles; a point light is six widened face tiles, not a cubemap; depth bias is a per-pass RHI command; accepted 2026-11-14, implemented in M40 (2026-11-15) | [0080](docs/adr/0080-local-shadows-are-allocated-tiles-of-the-atlas.md) |
| Translucent shadows | Blended casters multiply the light's transmittance into an `rgba16_float` twin of the atlas whose alpha keeps the nearest translucent depth, so receivers in front of glass stay untinted; made on first need, a host switch; accepted 2026-11-14, implemented in M40 (2026-11-15) | [0081](docs/adr/0081-translucent-shadows-are-a-transmittance-atlas.md) |
| Environments | `foundry:environment` (six sRGB faces times a luminance, or a three-colour gradient) is prefiltered on the CPU at load on the background pool into a GGX specular cube and nine harmonics, bytes pinned by hash; one environment lights a frame and is drawn as its sky; HDR sources are M116's, GPU prefiltering M75's, probes M87's; accepted 2026-11-15, implemented in M41 (2026-11-17) | [0083](docs/adr/0083-environments-are-content-prefiltered-at-load.md) |
| Texture kinds | An RHI texture has a kind (`d2`, `d2_array`, `cube`) and layers fixed at creation; copies and attachments name a layer; a binding declares its dimension; no view objects; cube arrays are M87's; accepted 2026-11-15, implemented in M41 (2026-11-17) | [0084](docs/adr/0084-textures-have-layers-and-a-kind.md) |
| Light records | `foundry:light` carries `KHR_lights_punctual`'s fields with ADR-0056's units, plus `casts_shadow` and `source_radius`, and no position; `foundry:model` v4 places lights and glTF imports them field for field; lights stay values a game submits; accepted 2026-11-15, implemented in M41 (2026-11-17) | [0085](docs/adr/0085-lights-are-records-a-model-places.md) |
| Tangents | Generated by Foundry's own Zig port of MikkTSpace in `asset`, bit-equal to the reference built in scratch, never by the build; used by the mesh builder and glTF import; accepted 2026-11-15, implemented in M41 (2026-11-17) | [0086](docs/adr/0086-tangents-are-generated-by-a-mikktspace-port.md) |
| Exposure | The renderer measures a frame's luminance from a small bloom-chain level read back to the CPU a ring of frames later (no compute) into a log histogram; `render3d.Exposure`, a value the game steps with its own `dt`, adapts it into `FrameView.exposure_ev100`; presentation only; accepted 2026-11-17, implemented in M42 (2026-11-18) | [0092](docs/adr/0092-exposure-is-measured-by-the-renderer-and-adapted-by-a-value.md) |
| Tone | `foundry:tone` (Neutral or AgX, fixed or automatic exposure, bloom, a grade), `foundry:color_grade` (white balance, contrast, saturation, ASC CDL; scene-referred before the curve) and `foundry:color_lut` (from `.cube`, display-referred after it, a `d2` strip); a frame names one, and none is M41's frame bit for bit; amends ADR-0056's single tone map; accepted 2026-11-17, implemented in M42 (2026-11-18) | [0093](docs/adr/0093-tone-is-a-record-a-frame-names.md) |
| Fonts | `foundry:font` is compiled by `author` from a `.ttf` into Foundry's own versioned `.ffnt` (flattened composites, sorted map and kerning pairs); Foundry parses and rasterizes it in its own Zig in `asset`, against stb_truetype built in scratch only; TrueType outlines only, CFF and shaping M145's; no hinting; accepted 2026-11-18, implemented in M43 (2026-11-19) | [0094](docs/adr/0094-fonts-are-compiled-outlines-rasterized-by-foundry.md) |
| Glyph pages | `render2d` rasterizes a glyph on first draw at a whole pixel size into pages of one `r8_unorm` `d2_array`, reused by recency and never within a frame, drops counted; a `glyph` pipeline draws them; `ui` measures through a `Measurer`, and `foundry:ui_theme` v2 names a face; accepted 2026-11-18, implemented in M43 (2026-11-19) | [0095](docs/adr/0095-glyphs-are-rasterized-into-pages-of-one-texture-array.md) |
| Game UI layouts | `foundry:ui_layout` is a flat list of named nodes in `asset`, resolved by `app` into a plain `ui.Layout`, laid out in two passes and run each frame by `ui.Screen`, bound by node name; a content widget's id is derived from the layout's ID and its node's name, never equal to a content ID; code layouts stay; accepted 2026-11-19, implemented in M44 (2026-11-20) | [0096](docs/adr/0096-layouts-are-content-the-kernel-runs.md) |
| Focus, layers and motion | The kernel owns focus order and geometric navigation from `Nav` intents the host fills (never keys or actions), three layers with popups, modals and tooltips, double-click from the OS's click count, and transitions stepped by a caller-given `dt`; accepted 2026-11-19, implemented in M44 (2026-11-20) | [0097](docs/adr/0097-focus-layers-and-motion-are-kernel-state.md) |
| Wrapping and distance glyphs | Wrapping and alignment are options of the one text walk that measures and draws (Latin breaks only); single-channel signed-distance glyphs generated by Foundry from M43's contours share the glyph array, drawn by `glyph_sdf` above 72 px or when flagged, its edge a screen pixel wide from the geometry; accepted 2026-11-19, implemented in M44 (2026-11-20) | [0098](docs/adr/0098-text-wraps-in-one-walk-and-distance-glyphs-magnify-it.md) |
| Input actions | Actions and contexts are content (`foundry:input_action`, `foundry:input_context`) read by a new L2 `input` module and evaluated as a pure function of the frame's input snapshot, with a tick view; accepted 2026-11-15, implemented in M45 (2026-12-06) | [0087](docs/adr/0087-actions-are-content-evaluated-from-the-snapshot.md) |
| Rebinding | A player's rebinding is a preference file keyed by action content ID that replaces an action's bindings whole; never content; accepted 2026-11-15, implemented in M45 (2026-12-06) | [0088](docs/adr/0088-rebinding-is-a-preference-keyed-by-action.md) |
| Gamepads and motion | Gamepads are positional devices in four fixed slots, unfiltered, +y up; captured mouse motion is the device's counts on every platform, its unit named in the snapshot; accepted 2026-11-15, implemented in M45 (2026-12-06) | [0089](docs/adr/0089-gamepads-are-positional-devices-in-fixed-slots.md) |
| Public input | `FoundryApi_v8` publishes keyboard, mouse, gamepad and action state read-only, as the tick sees it; writes came by grant in M48's `FoundryApi_v10` (ADR-0105); accepted 2026-11-15, implemented in M45 (2026-12-06) | [0090](docs/adr/0090-the-table-publishes-input-as-the-tick-sees-it.md) |
| Strings | A string is a message in a `foundry:string_table` (one domain's messages in one locale, an ICU MessageFormat subset), found by domain and key and formatted for a locale whose CLDR plural rules, number symbols and fonts are a `foundry:locale` record; a new L2 `locale` module does both; presentation only, never simulation; the locale a preference applied live; accepted 2026-12-06, implemented in M46 (2026-12-18) | [0099](docs/adr/0099-strings-are-content-tables-formatted-by-locale.md) |
| Fallback fonts | A glyph the face lacks is drawn from the first font in the chain (the theme's face, then the locale's fonts) that has it; every font's glyphs share the pages; nothing is kerned across fonts; accepted 2026-12-06, implemented in M46 (2026-12-18) | [0100](docs/adr/0100-fallback-fonts-are-chosen-per-glyph.md) |
| Text blocks | `.fdt` gains a multi-line string, `"""` ending one line and `"""` starting the last, the closing delimiter's indentation stripped (Swift's and Java's rules); `.fpk` unchanged; accepted 2026-12-06, implemented in M46 (2026-12-18) | [0101](docs/adr/0101-fdt-text-blocks.md) |
| Saves and their package set | `.fsav` version 2 carries the package set a save was written under (content ID, spelling, version, native) and each package's own storage, as values a host gives `scene`; version 1 still read; a load reports how the set differs and refuses nothing for it; an absent package's storage kept; accepted 2026-12-19, implemented in M47 (2026-12-22) | [0102](docs/adr/0102-a-save-carries-its-package-set-and-each-mods-storage.md) |
| Component migration | A component whose schema changed in a non-additive way migrates through converters registered per old version and walked in order, `data.Migration` shared with settings; a converter is pure; a type with no way across is skipped and counted apart; accepted 2026-12-19, implemented in M47 (2026-12-22) | [0103](docs/adr/0103-a-component-migrates-by-registered-converters.md) |
| Mod components | A native mod's component is saved through an `offsetof` field layout it registers, fixed-size fields only; a script's is a record component declared in content with a computed layout; published in `FoundryApi_v9`; accepted 2026-12-19, implemented in M47 (2026-12-22) | [0104](docs/adr/0104-mod-components-are-saved-by-layout.md) |
| Mod policy | One table per version for every consumer; a host gives each mod a policy by content ID: grants (`REFUSED` without one), limits on what it owns now (`LIMIT`), and holds on the camera, pointer, look, music and mix, one consumer at a time; nothing granted by default; consent, not security; accepted 2026-12-22, implemented in M48 (2026-12-23) | [0105](docs/adr/0105-one-table-with-a-policy-per-mod.md) |
| Mod jobs | A native mod's background job is copied bytes in and sized bytes out, and no table call works on its thread; a simulation sees a result only on the tick chosen when it started; accepted 2026-12-22, implemented in M48 (2026-12-23) | [0106](docs/adr/0106-a-mods-job-is-bytes-in-and-bytes-out.md) |
| Mod frame callback | Mods draw 2D and UI in a frame callback that cannot change the world; 3D stays retained (ADR-0059); accepted 2026-12-22, implemented in M48 (2026-12-23) | [0107](docs/adr/0107-mods-draw-2d-in-a-frame-callback.md) |
| What a mod learns | The application, Foundry's version, OS and renderer kind, a window, the language and frame counts freely; audio output names by grant; device names, user names, paths and the OS's language list never; accepted 2026-12-22, implemented in M48 (2026-12-23) | [0108](docs/adr/0108-what-a-mod-may-learn-about-its-host.md) |
| ABI's modules | `abi` is granted `anim`, `nav` and `locale`, and `app` is granted `nav`, amending M25's "never `anim`"; still never `rhi`; accepted 2026-12-22, implemented in M48 (2026-12-23) | [0109](docs/adr/0109-abi-sees-anim-nav-and-locale.md) |
| Lua's calls | Each call Lua gets is a row in one table that the build checks against `foundry.h`; every entry of the newest table has a row or a written reason; bindings 1 and 2 unchanged; accepted 2026-12-24, implemented in M49 (2026-12-25) | [0110](docs/adr/0110-luas-calls-are-described-and-checked.md) |
| Script sides | A module with a `frame` is evaluated twice in its one VM; the frame side reads the simulation's state through read-only views and speaks to it only by messages the next tick receives; accepted 2026-12-24, implemented in M49 (2026-12-25) | [0111](docs/adr/0111-a-script-has-a-simulation-side-and-a-frame-side.md) |
| What a script makes | Kept in the slot's ledger, destroyed and rebuilt by `setup` after a start, a reload or a load, never saved; a script that stops keeps its entities alone; done only inside the package's own system or frame callback; accepted 2026-12-24, implemented in M49 (2026-12-25) | [0112](docs/adr/0112-what-a-script-makes-is-rebuilt-never-saved.md) |
| Script modules | `foundry:script` assets imported by content ID into the importer's own VM, from the package itself or one it requires, reloaded together; accepted 2026-12-24, implemented in M49 (2026-12-25) | [0113](docs/adr/0113-script-modules-are-assets-imported-by-id.md) |
| A player's grants | What a player allows a mod is kept in the profile beside native consent, by package and version, asked before any mod's code is opened; a profile made from a save's packages takes no consent or grant from the save; accepted 2026-12-25, implemented in M50 (2026-12-29) | [0114](docs/adr/0114-a-players-grants-live-in-the-profile.md) |
| Save slots | A slot is one `.fslot` file: a header for showing, a picture and an unchanged `.fsav` that `app` treats as opaque; listing reads only its front; a damaged slot is listed, never deleted; accepted 2026-12-25, implemented in M50 (2026-12-29) | [0115](docs/adr/0115-a-save-slot-is-one-file.md) |
| A character's up | A character has its own up, copied from its world and turned only by the game, about its lower sphere, refused when blocked; +Y unchanged bit for bit; accepted 2026-12-25, implemented in M50 (2026-12-29) | [0116](docs/adr/0116-a-character-has-its-own-up.md) |
| Hands | `foundry:animation_set` v4's `arms`, and `anim.Hands` holding world points the game finds, applied after feet and aims; presentation only; climbing is a game's; accepted 2026-12-25, implemented in M50 (2026-12-29) | [0117](docs/adr/0117-hands-hold-points-the-game-finds.md) |
| Metal bridge | Thin Objective-C shim exposing a C API | [0012](docs/adr/0012-metal-objc-shim.md) |
| Shaders | MSL now; shaders are assets with per-backend variants | [0015](docs/adr/0015-shader-strategy.md) |
| Shader ownership | Engine-owned shaders embedded; content-owned shaders are assets | [0019](docs/adr/0019-builtin-versus-content-shaders.md) |
| Public API | One versioned C ABI table shared by mods, scripts and tools | [0004](docs/adr/0004-public-c-abi.md) |
| ABI placement | `abi` is a peer of `debug` at L5; the host supplies its subsystems | [0026](docs/adr/0026-abi-module-and-host.md) |
| Scripting runtime | Restricted Lua 5.5.1, one VM per package, quotas inside a protected C boundary | [0028](docs/adr/0028-scripting-lua.md) |
| Script host | Header-only public ABI consumer; its Lua surface is validation over the shared table | [0029](docs/adr/0029-script-host-and-reload.md) |
| Distribution | Relocatable applications around ordinary packages; explicit staging for macOS and Windows; unsigned GitHub pre-releases until certification, which ADR-0047 tied to a fully playable 3D game (M26, done) and ADR-0060 places at M150 | [0030](docs/adr/0030-distribution-artifacts.md), with [0032](docs/adr/0032-defer-macos-release-certification.md) and [0047](docs/adr/0047-unsigned-github-preview-release.md) |
| Configuration | Host bootstrap, ordinary content defaults and bounded user preferences remain separate | [0031](docs/adr/0031-application-configuration-and-user-data.md) |
| Identity | Generational handles internally; stable namespaced string IDs for content | [0005](docs/adr/0005-handles-and-content-ids.md) |
| Content | Engine is a library; content is data; two representations (authoring / runtime) | [0006](docs/adr/0006-content-model.md) |
| Authoring format | Foundry's own `.fdt` text format; IDs are bare tokens, directives are `@`-prefixed | [0020](docs/adr/0020-authoring-text-format.md) |
| Asset identity | Assets are content records; a path derives an ID but never defines identity | [0021](docs/adr/0021-asset-identity.md) |
| Mods | A mod is a content package; its manifest is a record inside it; discovery and load order are `mod` at L2 | [0027](docs/adr/0027-mods-are-content-packages.md) |
| Mod selection | A player's selection is an ordered profile in its own file, applied at the next start; user duplicates are skipped; native consent is the host's alone; published in `FoundryApi_v3` | [0040](docs/adr/0040-ordered-profiles-applied-at-next-start.md) |
| Authoring | An optional `author` service at L4, beside `app`, owns the one package compiler and source workspaces; authoring is published in additive `FoundryApi_v4` before the ABI-only editor client uses it; roots are host grants; validate and build run as background jobs in additive `FoundryApi_v7` (M27, 264 calls) | [0042](docs/adr/0042-authoring-through-the-public-api.md) |
| Source edits | Source bytes are authoritative, and an edit splices only its construct; save is per file against a baseline; build takes a saved snapshot into an isolated candidate; reload is explicit | [0043](docs/adr/0043-source-preserving-authoring-and-explicit-builds.md) |
| Network authority | One operator-hosted authority; applications define bounded command/state channels and meaning; clients do not run a second authority or receive automatic ECS replication; commands admitted in participant-ordered tick batches, state replaceable (M16 Step 4); published in additive `FoundryApi_v5` over host-published grants (Step 5); the sandbox's connected mode is a header-only v5 consumer (Step 6), proved against hostile peers, by byte-exact replay and within the §10 envelope (Step 7), and over the public internet (Step 8) | [0044](docs/adr/0044-authoritative-network-sessions.md) |
| Network transport | TLS 1.3 over TCP with mandatory mutual certificates, bounded direct connection and no plaintext fallback; Mbed TLS 3.6.7 LTS qualified in M16 Step 1, native nonblocking streams in Step 2, grant and allowlist admission in Step 3 | [0045](docs/adr/0045-bounded-direct-connect-transport.md) |
| Images | Foundry decodes its own PNG; no third-party image library | [0018](docs/adr/0018-image-decoding.md) |
| Modularity | Layering enforced by the Zig build graph | [0007](docs/adr/0007-module-layering.md) |
| Entities | Type-erased component storage with runtime-registered types | [0010](docs/adr/0010-entity-component-constraints.md) |
| Collision | Foundry's own 2D collision, scoped to collision rather than dynamics | [0022](docs/adr/0022-2d-collision-own.md) |
| 3D conventions | Right-handed, +Y up, −Z forward, metres, radians; column vectors in column-major storage, `T·R·S`, `P·V·W`; unit quaternions `(x,y,z,w)` composing like matrices; local transforms authored, world derived; reversed-Z; linear lighting; import converts nothing silently | [0048](docs/adr/0048-3d-conventions.md) |
| 3D shading | Engine-owned shading models hand-written per backend, behind a runtime registry that materials name; no shared shader language until mods need one | [0049](docs/adr/0049-engine-shading-models-per-backend.md) |
| 3D hierarchy | Engine-declared `foundry:transform`, `foundry:parent` and derived `foundry:world_transform`, opted into per world; one propagation, parents first then by handle; destroying a parent takes its subtree; implemented in M21 | [0050](docs/adr/0050-engine-owned-transform-hierarchy.md) |
| 3D collision | `physics3d` at L1: shapes, queries and a character controller; no dynamics until a game needs them; one rounded-core GJK/EPA narrowphase for every pair (M23) | [0051](docs/adr/0051-3d-collision-without-dynamics.md) |
| Collision geometry | `foundry:collision_mesh`/`.fcol` in `asset`, derived opt-in by `foundry:model_import` v2's `collision` and name-checked `collision_exclude`; `physics3d` copies it and builds its own tree; rigid poses, scale baked at import; accepted 2026-09-30, implemented in M23 | [0057](docs/adr/0057-collision-geometry-is-compiled-content.md) |
| Skeletal animation | `anim` at L1 on `core` alone: skeletons, clips and poses as borrowed values, sampled at a caller's time, blended, and skinned by linear blend on the CPU; skeletons and clips are compiled assets; no skinned shader variant; playback state is the caller's; accepted 2026-10-01, implemented in M24 | [0058](docs/adr/0058-skeletal-animation-sampled-poses-cpu-skinning.md) |
| Public 3D | `FoundryApi_v6` publishes 3D by content ID through retained, mod-owned instances and lights the host submits in its own frame (`render3d.Instances`); a mod changes or destroys only what it created; no camera write, animation, runtime meshes or materials, or shaders; accepted 2026-10-01, implemented in M25 and frozen at 261 calls | [0059](docs/adr/0059-public-3d-retained-instances-owned-bodies.md) |
| 3D rendering | `render3d` starts forward and fixed-pass; it changes architecture only on measurement | [0052](docs/adr/0052-forward-renderer-first.md) |
| 3D lighting | Photometric lights (lux/candela), ambient/emission in cd/m²; EV100 pre-exposure of lit output only; one Neutral tone map before sRGB; implemented in M22; the single tone map amended by ADR-0093 (M42) | [0056](docs/adr/0056-photometric-light-units-and-pre-exposure.md) |
| 3D assets | Import, runtime mesh, textures and materials, model, scene, submission and GPU resources stay separate; no importer's shape reaches `render3d` | [0053](docs/adr/0053-assets-are-not-the-renderer.md) |
| Vertex semantics | Each semantic has one fixed slot, both vertex buffer and attribute location: position 0, normal 1, tangent 2, UV0 3, UV1 4, colour 5, joints 6, weights 7; one stream per buffer; layouts name their slot and may be sparse | [0054](docs/adr/0054-vertex-semantics-are-fixed-slots.md) |
| Imported models | An import record is a model's authoring form, compiled into `foundry:model` and never shipped; generated meshes, materials and textures take the model's ID plus `mesh<i>`, `material<i>`, `texture<i>`; output depends on the source bytes alone | [0055](docs/adr/0055-imported-models-compile-to-foundry-records.md) |
| Audio | Foundry's own mixer and WAV decoding; `platform` owns the device | [0023](docs/adr/0023-audio-own-mixer.md) |
| UI | Foundry's own immediate-mode UI; one kernel, a debug widget set now, a content-driven game one later | [0024](docs/adr/0024-ui-own-immediate-mode.md) |
| Game widget set | Themes are `foundry:ui_theme` content records; the kernel stays at L1 with opaque-image `image`/`nine_slice` commands; layout stays code | [0041](docs/adr/0041-game-widget-set-and-content-themes.md) |
| Debug overlay | A module `debug` above `app`, reaching only for calls the public ABI could expose | [0025](docs/adr/0025-debug-overlay-module.md) |
| Determinism | Deterministic-friendly, not bit-exact | [0013](docs/adr/0013-determinism.md) |
| Tooling | Tools are Foundry applications built on the public API | [0011](docs/adr/0011-tooling-architecture.md) |
| Toolchain | Zig only; no CMake, Ninja, Make or pkg-config | [0014](docs/adr/0014-toolchain.md) |
| Licensing | Apache-2.0; permissive-only third-party policy | [0016](docs/adr/0016-licensing.md) |
| Brand | The marks identify Foundry; an application supplies its own icon | [0034](docs/adr/0034-brand-and-trademark.md) |
| Repository | Engine is a standalone public repo; games are separate consumers | [0017](docs/adr/0017-repository-scope.md) |
| Process | CLAUDE.md + PROJECT_STATE.md + numbered ADRs | [0009](docs/adr/0009-documentation-process.md) |
| Roadmap | 150 numbered engine milestones, M0–M149, then M150, the certified release, in a fixed total and a gradual ascent; a line fixes intent and order, never a design; Android, web, VR/XR, D3D12, an opt-in replication layer and an optional voxel module are planned | [0060](docs/adr/0060-a-150-milestone-roadmap.md) |
| One milestone at a time | ADR-0082's pairs (M41 with M45) ended at M41's close: one milestone is worked at a time again; M45, Steps 1–9 done, was parked, resumed at its Step 10 after M44 and closed 2026-12-06; accepted 2026-11-17 | [0091](docs/adr/0091-milestones-return-to-one-at-a-time.md), superseding [0082](docs/adr/0082-milestones-advance-in-pairs.md) |

**Language note.** Zig is pre-1.0 and both the language and `std` break between releases. This
is an accepted, managed risk: pinned to a stable release, **never master or nightly**, upgraded
deliberately between milestones and never during one, with `std` usage concentrated behind
`core` so churn touches few files.

### 4.2 The two rendering boundaries

The intended architecture is `Game → Foundry APIs → Foundry Renderer → Graphics Backend`. That
is **two** abstraction boundaries, not one, and conflating them is the most likely way to get
this wrong:

| Boundary | Audience | Exposed to games and mods |
| --- | --- | --- |
| **Renderer API** (`render2d`, `render3d`) — sprites, meshes, cameras, materials, text | Games, tools, eventually mods | **Yes** |
| **RHI** (`rhi`) — devices, command buffers, pipeline state, GPU resources | Engine internals only | **No** |

Games never touch the RHI. Backends never appear above it.

### 4.3 Module layering

Dependencies point downward only. Each module is a separate Zig module declared in `build.zig`;
a module can only import what the build graph grants it, so a layering violation is a build
error rather than a code review finding (I7).

```
L0  core        std only. Math (with its own trig, M30, and arithmetic `exp2`/
                `log2`, M31, so no pin depends on a linked libm; ADR-0067),
                memory/allocators, containers, handles, IDs, hashing, logging,
                assertions, time primitives, RNG, the job interface and the task
                graph — which hold no thread (ADR-0036, ADR-0061).

L1  platform    -> core.        Window, input, events, filesystem, dynamic library
                                loading, high-resolution clock, audio device, the
                                worker pool behind `core.Jobs` (ADR-0036), the
                                separate background pool behind `core.Tasks`
                                (ADR-0061, M27),
                                mutually authenticated TLS streams (ADR-0045),
                                pointer capture and file watching (both M26),
                                the clipboard and the OS's click count (M44).
                                *** SDL3, sockets and the TLS provider are referenced
                                ONLY here. ***
L1  data        -> core.        Schemas, records, content packages, load order,
                                merge/override semantics, serialization.
L1  physics2d   -> core.        Shapes, tile grids, broadphase, queries, collision
                                response. No entities, no content, no I/O.
L1  physics3d   -> core.        3D shapes, rigid poses, bodies, queries and the
                                character controller (M23); no dynamics
                                (ADR-0051). Geometry arrives as values it copies
                                (ADR-0057). One up a world, a body's scale for
                                its mesh or hull, `shapeSweep`, surfaces and
                                one-sided triangles (ADR-0076), and platforms
                                that carry and bodies that push, by `moveBody`
                                (ADR-0075, M37). A broadphase over bodies and
                                mesh trees from outside, validated, that find
                                candidates and never decide an answer
                                (ADR-0077); hull faces, closed-form ray,
                                sphere and capsule against a triangle, and a
                                `Report` (ADR-0078, M38). No entities, no
                                content, no I/O.
L1  anim        -> core.        Skeletons, clips and poses as borrowed values:
                                sampling at a caller's time, blending and
                                linear-blend skinning on the CPU (ADR-0058, M24);
                                `Player`, playback as a fixed value, `Rig`,
                                events, root motion and a `Report` (ADR-0071,
                                M34); `Stack`, three layers with masks and
                                additive poses, and `Machine`, states and
                                transitions over named parameters (ADR-0072,
                                M35); `ik`'s two closed-form solvers, `Feet`
                                and `Aim`, which correct a pose from targets
                                the game finds (ADR-0073), and blend spaces
                                played like a clip (ADR-0074, M36). No clock,
                                no assets, no entities, no renderer.
L1  particles   -> core.        Emitter descriptions, the fixed-capacity store
                                and the deterministic step (ADR-0064, M29). No
                                assets, no entities, no renderer, no clock.
L1  nav         -> core.        Navigation meshes built from copied collision
                                triangles by the voxel method, `locate`, the build
                                as a task and a debug view as coloured triangles
                                (ADR-0069, M32); area costs, off-mesh links, path
                                search, `Crowd` with ORCA avoidance, `Meshes` and
                                a `Report` (ADR-0070, M33). No assets, no physics,
                                no entities, no renderer, no clock.
L1  ui          -> core, platform.  Immediate-mode UI kernel: widget identity, input
                                routing, layout, clipping. Emits a draw list; draws
                                nothing itself and never sees a renderer. Measures
                                a scalable face through an injected `Measurer`
                                (ADR-0095, M43). Focus and `Nav` intents, three
                                layers with popups, modals and tooltips, motion
                                stepped by a given `dt`, multi-line editing,
                                the box layout and `Screen`, which runs a plain
                                `Layout` by node name (ADR-0096, ADR-0097, M44).

L2  rhi         -> core, platform.  Render hardware interface + backends.
                                *** Metal/Vulkan/D3D are referenced ONLY here. ***
                                backends/null, backends/metal (+ its ObjC shim),
                                backends/vulkan. A per-pass depth bias command
                                (ADR-0080, M40). Textures with a kind (`d2`,
                                `d2_array`, `cube`) and layers, named by copies
                                and attachments (ADR-0084, M41).
L2  asset       -> core, data, platform, anim.  Asset registry, loading in two
                                phases (ADR-0062, M27), hot reload, the pure mesh
                                builder (M28), the Ogg Vorbis decoder and the
                                music records (ADR-0065, ADR-0066, M30);
                                `foundry:animation_set` and `Rigs`, which build
                                rigs below the renderer (ADR-0071, M34);
                                set v2's masks, sync groups, additive clips and
                                rises, and `foundry:animation_machine`, which
                                `Rigs` builds into machines (ADR-0072, M35);
                                set v3's legs, aims and blends, machine v2's
                                axes, and contacts read from clips when a rig
                                is built (M36); `.fcol` v2's surfaces and
                                one-sided faces, `foundry:model` v3's
                                `collision` and `foundry:collision_import`
                                (ADR-0076, M37); `.fcol` v3's baked tree,
                                `foundry:collision_hull` from `.fhul`, and
                                `collision_import` v2's `shape` (ADR-0077,
                                ADR-0078, M38); `foundry:environment` and its
                                CPU prefilter, `foundry:light`, model v4's
                                lights and a MikkTSpace port (ADR-0083,
                                ADR-0085, ADR-0086, M41); `foundry:tone`,
                                `foundry:color_grade` and `foundry:color_lut`
                                from `.cube` (ADR-0093, M42); `foundry:font`,
                                `.ffnt`, and Foundry's own TrueType parser and
                                rasterizer (ADR-0094, M43); `foundry:ui_layout`
                                and distance fields from a font's outlines
                                (ADR-0096, ADR-0098, M44).
L2  mod         -> core, data, platform.  Mod discovery, manifests, dependency
                                resolution, deterministic load order. Produces the
                                order `data` consumes, and names the grants a manifest may
                                want (ADR-0105, M48); opens no library and loads no
                                code, so a content-only host needs nothing above it.
L2  input       -> core, data, platform.  Actions and contexts as content
                                (`foundry:input_action`, `foundry:input_context`),
                                evaluated as a pure function of the frame's snapshot,
                                with a tick view that hands each edge to one step;
                                a player's rebinding as a preference keyed by action
                                (ADR-0087, ADR-0088, M45).
L2  locale      -> core, data.  Languages and their words as content (`foundry:locale`,
                                `foundry:string_table`): CLDR plural rules, an ICU
                                MessageFormat subset, numbers in a locale's symbols,
                                lookup chains with fallback to each domain's base, and
                                the pseudo-locale. Presentation only, never simulation
                                (ADR-0099, M46). No `platform`: the OS's preferred
                                languages are read by `app`, which chooses.
L2  net         -> core, platform.  M16's runtime channels, FNET wire codec and
                                sessions — grants, admission, negotiation, allowlist,
                                limits, deadlines, baselines, tick-admitted command
                                batches, replaceable state — over `platform`'s
                                authenticated streams. Bytes only; no gameplay schema.

L3  render2d    -> core, rhi, asset.      Sprite/tilemap/text batching, cameras; scalable
                                          faces, glyphs rasterized on first draw into pages
                                          of one `r8_unorm` `d2_array`, and the `glyph`
                                          pipeline (ADR-0095, M43); wrapping and alignment
                                          in the one text walk, and `glyph_sdf`, distance
                                          glyphs in the same array (ADR-0098, M44).
L3  render3d    -> core, rhi, asset, anim, particles.  Mesh residency, 3D cameras, materials,
                                          culling, CPU skinning in `prepare` (M24) and drawing;
                                          models by content ID; runtime meshes, textures and
                                          materials changed in place and uploaded from the pool
                                          (ADR-0063, M28); particle emitters run by handle and
                                          drawn as runtime meshes (ADR-0064, M29); the
                                          directional shadow as up to four cascades in
                                          tiles of one depth atlas (ADR-0079, M39); spot
                                          and point shadows in tiles an allocator grants
                                          from it each frame, translucent shadows in a
                                          transmittance twin, and penumbrae from a
                                          light's size (ADR-0080, ADR-0081, M40);
                                          one environment a frame, lighting it from
                                          harmonics and a prefiltered cube and drawn
                                          as its sky, and a model's placed lights
                                          (ADR-0083, ADR-0085, M41); a tone a frame
                                          names (AgX or Neutral, a grade and a display
                                          table), Jimenez bloom, a frame's luminance
                                          measured from a chain level read back, and
                                          `Exposure`, the value a game steps toward it
                                          (ADR-0092, ADR-0093, M42); retained instances that
                                          draw a runtime mesh or take a pose (ADR-0109, M48).
L3  scene       -> core, data, anim.      Entities, components, world, systems;
                                          `foundry:animator`, saved with a world, and
                                          `foundry:root_motion` (ADR-0071, M34); the
                                          animator's v2 layers, parameters and machine
                                          (ADR-0072, M35); `.fsav` v2 with the package
                                          set and each package's storage, migration by
                                          registered converters, layout and record
                                          components, and a load over a live world
                                          (ADR-0102 to ADR-0104, M47); `animation.Figure`, the
                                          one way from an animator to a palette (ADR-0109, M48). No
                                          `asset`: a game hands it rigs.
L3  audio       -> core, platform, asset. Mixer, voices, playback by content ID; a
                                          sample clock, scheduled starts, ramped gains,
                                          streamed voices decoded on the background pool
                                          and the `audio.Music` sequencer (ADR-0066, M30);
                                          a bus tree of engine effects, spatial voices
                                          placed from one listener, voice stealing by
                                          priority, seeking and loop regions (ADR-0067,
                                          ADR-0068, M31).

L4  app         -> all of the above.      Engine loop, subsystem lifecycle, config;
                                          the language chosen live from a preference,
                                          then the OS's list (ADR-0099, M46); `NavRecipe`, the one
                                          way from a `foundry:nav_mesh` to a build (ADR-0109, M48);
                                          save slots of one file each (ADR-0115), a player's grants
                                          in the profile (ADR-0114) and `Rebinding` (M50).
L4  author      -> core, data, platform, asset, mod, scene, physics3d, input, locale.
                The one content-package compiler, the dependency packages a host grants,
                and bounded source workspaces (ADR-0042). Since M37 it derives surfaces and
                one-sided faces from glTF materials and compiles collision proxies (ADR-0076). Since M38
                it is granted `physics3d`, to bake a mesh's tree at 1,024 triangles and above and
                to compile a hull import (ADR-0077, ADR-0078). Since M41 it imports glTF's lights and generates
                missing tangents (ADR-0085, ADR-0086). Since M42 it compiles `.cube` tables into `.flut`
                and refuses a bad tone or grade at its line (ADR-0093). Since M43 it compiles a `.ttf`
                into `.ffnt`, flattening composites and baking `kern` and `GPOS` pairs (ADR-0094). Since M46 it is granted
                `locale`, to refuse a malformed message, rule or locale at its line, and a layout key whose base message
                takes arguments (ADR-0099). Beside `app`, not inside it: a
                tool that authors content is not the engine that runs it, and a game that
                never opens a source file never builds it. No `rhi`, no `render2d`, no
                `ui`, no `audio` — it reads text and writes packages, so a workspace
                unit-tests with no device, no window and no frame.

L5  debug       -> core, data, ui, asset, anim, render2d, render3d, nav, physics3d, scene, audio, app.
                The in-process debug overlay: profiler, memory, log console, entity
                inspector, content browser. Nothing in the engine depends on it; a game
                opts in by importing it. No `platform`, no `rhi`, no `physics2d` — it
                reads the engine's answers, not the devices under them. `render3d`
                joined at M21 for its frame counts (hierarchy.md §7), `nav` at M33 for
                the navigation panel's report (agents.md §10), `anim` at M34 for the
                animation panel's (animation-logic.md §8), `physics3d` at M38 for the
                physics panel's `Report` alone (collision-scale.md §10).
L5  abi         -> core, data, physics2d, physics3d, platform, ui, asset, render2d,
                render3d, scene, audio, app, author, mod, net, input, anim, nav, locale.  The public C ABI, and
                the native mod loader. A peer of `debug`, not a layer over `app` (ADR-0026). No `rhi`,
                ever; `platform` for `Library` alone. Holds no engine state.
                `author` joined at M15 for ADR-0042's reason: authoring is published
                through the one table like everything else, and the editor gets no
                private path (I4). `net` joined at M16 for the same reason. This module
                still creates no service — a host hands it one, or authoring and
                networking answer `Unavailable`. `render3d` and `physics3d` joined at M25
                to publish 3D in `FoundryApi_v6` (ADR-0059); `anim`, `nav` and `locale`
                joined at M48 for `FoundryApi_v10` (ADR-0109), whose host gives each mod a
                policy of grants, limits and holds (ADR-0105).
```

Games, samples and tools depend on `app`. A host that loads mods also imports `abi`; a
native mod itself depends on the C header and never on a Zig module. `samples/sandbox3d` is
granted `abi`, `anim`, `app`, `asset`, `audio`, `core`, `data`, `debug`, `input`, `mod`, `nav`, `physics3d`,
`platform`, `render2d`, `render3d`, `scene` and `ui` (`render2d`, `scene`, `ui` and `debug` since
M21, `physics3d` since M23, `anim` since M24, `abi` and `mod` since M25, when it became the first
sample to load consented native code, `nav` since M32, `input` since M45, `audio` since M48), and never `rhi`, so a 3D game touching the RHI is a
build error there.

`samples/court`, M26's playable consumer, is granted `app`, `asset`, `audio`, `anim`,
`core`, `data`, `debug`, `input` (since M45), `locale` (since M46), `mod`, `nav` (since M32), `physics3d`, `platform`,
`render2d`, `render3d`, `scene` and `ui`, never `rhi` or `abi`. Its state and gameplay policy belong to the sample.

`samples/belfry`, M50's third-person game slice, is granted what `court` is and `abi`, since it asks the player before
loading a mod's code; its scripting is a module of its own, which a build without Lua replaces. Never `rhi`.

**`script` sits at L6, as a consumer of the public API rather than a layer of the engine.**
It depends on `core`, the pinned Lua library, and declarations from `foundry.h` — never an
engine implementation module. It reaches the engine only through the table its application hands
it (`FoundryApi_v10` for binding 3, since M49), exactly as a native mod does and under the same
policy, so the Lua surface can never be wider than what the public ABI already publishes. Nothing
below it depends on it, and a content-only host links no Lua at all. See ADR-0029, ADR-0110 to
ADR-0113, `docs/design/scripting.md` and `docs/design/lua-3d.md`.

**The overlay is not privileged.** `debug` is engine code and gets no private path (I4,
ADR-0025): every call it makes must be one the public ABI could expose, which means handle or
content-ID identity, a documented iteration order, read-only answers, frame-lifetime borrows,
and validation rather than assertion on anything a mod could have supplied. The introspection
itself lives in the subsystem being introspected, never in the overlay. This is I3's argument
applied to tooling — the overlay is package zero for the introspection API, and the editor
(§9, M15) is a re-host of it rather than a rewrite.

**The ABI is not a layer over the engine; it is a peer of the overlay** (ADR-0026). Two
facts force it. `app` cannot see `scene`, `audio` or `physics2d` — each absence deliberate —
and it *owns* no world, renderer, mixer or collision world, because the game does. So the
module that publishes those capabilities has to sit beside `debug` and be **handed** its
subsystems by the host, exactly as `debug.Sources` is. A capability whose subsystem is absent
answers `Unavailable`; the table's shape never varies within a version. And `abi` may only
translate — validate, call one subsystem, return a code — because a module that can see the
whole engine will otherwise accumulate the whole engine.

**The UI draw seam.** `ui` sits at L1 and below the renderer on purpose (ADR-0024). It reads
input, decides what is hot, lays out, clips — and then *describes* what should appear as a list
of rectangles, text runs and clip rectangles. It never calls a renderer, so it unit-tests with
no device, no window and no frame. Something above walks that list into `render2d` calls; the
walker is the only piece that knows both vocabularies, and it is the price of the seam.

**The native surface seam.** `platform` exposes an opaque `NativeSurfaceHandle` — a tagged
pointer whose tag names the surface kind — and `rhi` interprets it per backend. On macOS that
carries the `CAMetalLayer` obtained from SDL3; on Windows and Linux it points at a
platform-owned payload of the OS window handles (ADR-0037). `rhi` already depends on
`platform`, so this needs no sideways dependency, and no SDL or Metal type appears in any
interface.

**Rule:** if a new subsystem does not fit this layering, that is a signal to re-examine either
the subsystem or the layering — explicitly, with the user — not to add a sideways dependency.

### 4.4 Toolchain

**Installed deliberately:** Zig, a specific stable release from the official tarball at a
versioned path, with version and SHA256 recorded in-repo. Never via a package manager, so an
unrelated upgrade cannot silently move the compiler.

**Installed for Vulkan work only:** the LunarG Vulkan SDK at an exact release, for host shader
compilation, SPIR-V validation and development layers (ADR-0038). Null and Metal builds never
need it; `AGENTS.md` records the pin and its hashes. RenderDoc, Vulkan's frame-capture tool, is
used the same way: an exact release, unpacked rather than installed, run by hand on the Vulkan
target and never part of a build.

**Already present and sufficient:** Xcode 26 (SDK 26.5) for the Metal framework, Objective-C
compilation and GPU frame capture; the on-demand Metal toolchain for shader compilation —
always invoked as `xcrun metal` / `xcrun metallib`, **never a hardcoded path**, since it lives
on a versioned mount; git; Python for developer scripts only, never load-bearing in the build.

**Deliberately absent:** CMake, Ninja, Make, pkg-config. Zig's build system compiles C, C++ and
Objective-C, cross-compiles, fetches dependencies with pinned hashes, runs tests and hosts
custom build steps. Homebrew exists on the machine as an escape hatch; nothing in the build may
assume it.

**Adding a build tool requires an ADR.** Tools accumulate silently otherwise.

### 4.5 Repository structure

```
Foundry/
  CLAUDE.md              This file. Durable principles and architecture.
  AGENTS.md              How to build, verify and work here. Binds to this file,
                         never restates it. For any agent, not only Claude Code.
  PROJECT_STATE.md       Current state. Changes every session.
  README.md
  LICENSE  NOTICE        Apache-2.0.
  build.zig              Module graph, targets, test and tool steps.
  build.zig.zon          Dependencies (pinned hashes) and minimum Zig version.
  .zigversion            Exact pinned toolchain version.

  docs/
    ROADMAP.md           Staged milestones.
    adr/                 Numbered architecture decision records.
    design/              Per-subsystem design docs, written BEFORE implementation.
    modding/             Mod-author-facing documentation. Grows from M3 onward.

  engine/
    src/
      core/  platform/  data/  physics2d/  physics3d/  anim/  particles/  nav/  ui/  rhi/  asset/  mod/  input/  locale/  net/  render2d/  render3d/
      scene/  audio/  app/  author/  debug/  abi/  script/
      rhi/backends/      null/  metal/ (Zig backend + Objective-C shim)  vulkan/
    tests/               Integration tests. Unit tests are colocated with source.

  tools/
    fpack/               Content compiler: authoring text -> runtime binary.
    distribution/        Release staging: the build-time description a consuming game
                         imports, and the packager it drives. Not installed.
    (editor/)            Later. A Foundry application, not a special case.

  samples/
    sandbox/             Capabilities, demonstrated. The runnable app every milestone must
      content/           keep working. Its own content package, as a game has one.
    room/                A small game, built out of them. Playability is a capability too,
      content/           and it needs a sample whose HUD is not full of frame times.
    sandbox3d/           3D's capabilities, M19 to M25, as sandbox is 2D's. Not given `rhi`,
      content/           so a game touching the RHI is a build error there.
    court/               M26's playable 3D consumer, beside the capability demonstrator.
      content/           Its own level, lighting and rules; no RHI or ABI grant.
    belfry/              M50's third-person game slice: a bell tower in a rising tide, with save
      content/           slots, a mod screen and grants. Published as v0.50.0-preview.

  content/
    core/                Base content package. Package zero (I3). Engine content
                         only; a sample's or a game's belongs to it, not here.

  THIRD_PARTY_LICENSES/  One file per dependency. Entry lands in the same commit
                         as the dependency. See its README for the policy.
  brand/                 The marks that identify Foundry, the icon generated from them,
                         and what others may do with them (ADR-0034). An application
                         supplies its own icon; the engine never supplies one for it.
  scripts/
```

**What does not live here.** Foundry is the engine, and its repository contains the engine,
its tools, its samples and its documentation — nothing else. **Games live in their own
repositories** and consume Foundry as a dependency (ADR-0017). A game developed inside the
engine tree would leak its assumptions into the engine silently, which is precisely what I4
and I5 exist to prevent.

`samples/` holds the smallest thing that exercises a capability, and there may be more than
one of them: a sample that demonstrates and a sample that plays are different smallest
things, and asking one artifact to be both produces neither. A sample is still not a game.
When a sample starts wanting features rather than demonstrating them, it has outgrown this
repository. A sample does, however, ship its **own** content package, because that is the
shape a real consumer has and the sample is the reference for one.

---

## 5. Modding architecture

Three tiers, listed in order of how many people will use them — the inverse of how much power
they grant.

**Tier 1 — Content mods (most users).** Data only: items, entities, maps, rules, text, assets.
No code, no compiler, no sandbox concerns. This tier must work *early*, because it is where
most mod value actually lives and because its requirements (I2, I3, I5, I8) constrain
serialization and the content model in ways that are impossible to retrofit.

**Tier 2 — Script mods (most modders).** Sandboxed, hot-reloadable code against the public API.
Script faults must not crash the host. **Restricted Lua 5.5.1** is selected by ADR-0028 and
its boundary by ADR-0029. Since M49 a script reaches nearly everything a native mod does, 3D, UI,
sound and networking among it, under the same grants and limits. Its fault-containment contract,
limits and exclusions are in `docs/design/scripting.md` and `docs/design/lua-3d.md`.

**Tier 3 — Native mods (power users).** Dynamic libraries loaded through the C ABI. Full speed,
full power, no sandbox, version-fragile by nature. Explicitly a consenting-adults tier.

### The public ABI

One narrow, versioned C ABI (I4):

* A struct of function pointers — an **API table** — handed to the consumer at load
  (`FoundryApi_v1`, then `_v2`, added alongside rather than replacing).
* **Opaque handles only.** No engine struct layouts are exposed; changing an internal struct
  must never break a compiled mod.
* Explicit ownership and allocation rules on every call that transfers memory.
* Result codes, not Zig error unions.
* All input from the other side is **untrusted**: validated, never asserted.
* **The host supplies the subsystems** (ADR-0026). `abi` creates no world, renderer, mixer or
  collision world; a game hands it the ones it has, and a capability whose subsystem is absent
  answers `Unavailable` rather than being a null pointer.

**Consequence to remember:** if a capability is not reachable through the public API, mods
cannot use it. Therefore **adding a subsystem includes deciding what, if anything, it exposes**
— even if the answer is "nothing yet."

### What a mod is made of

**A mod is a content package** (ADR-0027), and its manifest — id, version, dependencies,
engine range, license (ADR-0016) — is a record inside it, of an engine-declared schema.
Every tier is that package with something optional attached: Tier 1 is the package alone, Tier 3
adds a native library the manifest names, Tier 2 adds scripts. So there is one identity (the
package's content ID, I2), one version, one file, and no second format that can disagree with
the package it describes.

Discovery, dependency resolution and load order are `mod` at L2, **below** the engine loop,
because a Tier 1 mod list has to be computable by a game that loads no code at all. `data` still
consumes an order and does not compute one. Order is a topological sort with a documented
tie-break — by content ID, ascending — so the same packages and the same enabled set produce the
same order on every machine (I9).

### Keeping mod compatibility ahead of the mod system

The *disciplines* that make modding possible were in force from day one, before any of the above
was built, and they are exactly Invariants I1–I9. That is why neither M7 nor M8 required a
retrofit below it, and M14's mod manager did not either. A player's selection is an ordered
profile, applied at the next start (ADR-0040). The screen that edits it is built from the public
table alone and drawn from a content theme (ADR-0041), so a game's own mod manager, or a mod's,
has the same reach as the reference one.

The Metal shim (ADR-0012) is a small, low-risk C ABI boundary inside the engine that exercised
the same discipline early.

Known future problem, recorded so it is not a surprise: **mod-authored shaders** will require
runtime shader compilation or a shipped compiler. Do not design the material system assuming
all shaders are known at build time. Metal's runtime MSL compilation makes this tractable on
the first backend (ADR-0015).

---

## 6. Content and data model

**Content is data, separable from engine implementation.** The engine defines mechanisms;
content defines specifics (I5).

**Schemas are canonical, not syntax.** A schema is a named record type with typed fields, owned
by whoever defines it — engine, game or mod. Content is instances of schemas.

**Two representations:**

* **Authoring format** — text. Human-editable, diffable, commentable, hand-writable and
  machine-generatable. What mod authors touch.
* **Runtime format** — compiled binary. Fast to load, ideally mappable, versioned. What shipped
  builds read. Shipped builds never parse the authoring format; development builds may, for hot
  reload.

**JSON is disqualified** as either format: no comments, ambiguous numeric handling, needless
parse cost at load. Tool interchange only. The authoring format is Foundry's own `.fdt`
([ADR-0020](docs/adr/0020-authoring-text-format.md)), drawn around the record shape and
specified in [`docs/design/content-schemas.md`](docs/design/content-schemas.md).

**Binary payloads are never embedded in content text.** Textures, meshes, audio and similar are
assets, referenced by ID and stored in their own formats. Shaders are assets too (ADR-0015).

**An asset is content, and its identity is its content ID** — never its path
([ADR-0021](docs/adr/0021-asset-identity.md)). A path may *derive* an ID at compile time, as a
default for a field an author may write instead; it is never what an ID *means*. No runtime
code resolves an asset by path, so directory layout stays private to each package and a mod
overriding an asset never has to mirror someone else's folders.

---

## 7. Conventions

**Zig style.** Follow `std` conventions: `TitleCase` types, `camelCase` functions, `snake_case`
variables and fields, `SCREAMING_SNAKE_CASE` constants. Files are `snake_case.zig`, except a
file that *is* a single struct, which is `TitleCase.zig`.

**Allocators are explicit.** Every allocating API takes an `Allocator`. There is no global
allocator. Per-frame garbage uses a frame arena that is reset, not freed piecewise. Subsystems
own pools for their own object types.

**RNG is explicit.** Same rule as allocators, for the same reason and also for I9: generators
are passed in, never global, never seeded from the clock at an arbitrary point.

**Errors.** Zig error unions internally, with error sets kept meaningful and narrow. Result
codes at the C ABI. Never swallow an error silently; a deliberately ignored error is commented.

**Logging and assertions** go through `core`, scoped by subsystem, never `std.debug.print` in
committed code. Assertions distinguish "programmer error" from "invalid external input" — mod
and content input is untrusted and is validated, not asserted.

**Testing.** Unit tests colocated in source; integration tests in `engine/tests/`. `zig build
test` must pass before a milestone is done. The null RHI backend exists partly so rendering-
adjacent code is testable headlessly, and it enforces the strict rules Metal would forgive.

**Naming things mods will see** — schemas, component types, API functions, content IDs — is a
compatibility decision, not a style decision. Renaming them later breaks mods and saves. Treat
these names with more care than internal ones.

**Dependencies.** A dependency and its `THIRD_PARTY_LICENSES/` entry land in the **same commit**.
Check the license before evaluating a library technically. Permissive licenses only; no GPL,
AGPL or LGPL (ADR-0016). **That entry's shape is load-bearing**: the release packager parses it
to generate the attribution a player receives, and an entry that drifts from the template in
`THIRD_PARTY_LICENSES/README.md` fails the build rather than being skipped.

**Commits.** Small, focused, present tense. A milestone ends with a tagged commit and an updated
`PROJECT_STATE.md`.

---

## 8. Architecture decision records

Decisions live in `docs/adr/NNNN-short-title.md`, using the template in `docs/adr/README.md`.

* An ADR is **append-only once code depends on it.** Before implementation exists against it, it
  may be revised in place with a dated revision note. After that, changing it means a new ADR
  that supersedes the old one.
* Every ADR records what would cause us to **revisit** it. A decision no one can falsify is not
  a decision, it is a habit.
* The index of accepted ADRs is the table in §4.1.

Write an ADR when a choice constrains future work, is expensive to reverse, or will look
arbitrary to a future session. Do not write one for routine implementation choices.

**M16 (complete 2026-09-23, tag `m16`):**
[networking.md](docs/design/networking.md),
[ADR-0044](docs/adr/0044-authoritative-network-sessions.md) and
[ADR-0045](docs/adr/0045-bounded-direct-connect-transport.md) select authoritative sessions,
an optional `net` module and eventually an additive public ABI. **The owner requires
public-internet multiplayer**; the LAN-only proposal is withdrawn. The owner's instruction to
begin Step 1 accepted operator-hosted TLS 1.3 mutual-certificate admission and the bounded
four-peer/no-prediction reference envelope. Step 1 qualified pinned Mbed TLS 3.6.7 LTS and
added L2 `net` with checked limits, runtime channels and frozen FNET wire v1. Step 2 added
`platform.Transport`: nonblocking OS sockets called from C, because Zig 0.16's `std.Io.net`
blocks, carrying TLS 1.3 that requires role-marked certificates and a pinned server key, plus a
deterministic memory carrier for `net`'s tests. Step 3 added `net.Service`: sessions only by
host grant, an allowlist mapping keys to principals, compatibility refused by category and first
difference, bounded pre-authentication work, deadlines, and events reserved so none is dropped.
Step 4 activated a peer only by an acknowledged baseline, admitted commands in tick batches
ordered by participant and command number, never arrival, and let state replace unsent state.
Step 5 published all of it as `FoundryApi_v5`: 22 additive calls, 233 in all, over the grants a
host chooses to publish, with no key, principal or address crossing. Step 6 connected the
sandbox: opt-in `--serve`/`--join` modes over an operator's credential file, and shared markers
in a separately compiled consumer that sees only `foundry.h`, as the editor's client does. The
server is authoritative, clients hold validated complete state, and the look, keys and words are
content. It is proven by separate headless processes on loopback and by windows on macOS/Metal.
Step 7 proved that consumer against forged commands, a lying server, revoked, rotated and
unknown keys, replayed and tampered records, stalls and floods, and replayed a session's
admitted inputs into a fresh authority byte for byte. Its ten-minute controlled envelope held
p95 command acknowledgement near 230 ms against a 500 ms budget. Step 8 played it over the
public internet, macOS and Windows clients on separate access networks against a cloud-hosted
authority (p95 68–118 ms), and wrote `docs/modding/networking.md` from an external C99
consumer. Step 9 closed it. **The durable result is that Foundry plays over the public
internet through its one public table**, with every peer authenticated and the server the
only authority.

**M15 (complete 2026-09-21):** ADR-0042 and ADR-0043 are in the §4.1 table, and
[editor.md](docs/design/editor.md) is the nine-step plan, all nine now walked. Its `author`
module is in §4.3's layer graph, since Step 2 added it to the build; Step 3 added its
revisioned typed commands and bounded exact-byte history; Step 4 added conflict-safe per-file
saves, stable validation/build snapshots and retained private candidates. Step 5 published all
of it as `FoundryApi_v4`, 47 additive calls beside v1–v3, and moved `fpack` onto that table.
Step 6 added the standalone host, ordinary `foundry:editor` content and a separately built
header-only inspection client; its source, dependency, preview, schema, asset and diagnostic
browsers use only v4. Step 7 completed the editing workflow — forms, list controls, overrides,
history, saves, builds and preview — over those same calls, adding none. Step 8 authored a
content mod outside the repository through the window, consumed it in a relocated sample and
ran an external C99 authoring client, on macOS/Metal and Windows/Vulkan with identical bytes.
Step 9 closed the milestone at tag `m15`. **The durable result is that Foundry's own editor
has no private path**: its client is compiled against `foundry.h` and imports no engine
module, which is I4 held to in the one place it is most tempting to bend.

---

## 9. Deliberately postponed decisions

Recorded so they are not made accidentally. Each notes when it comes due. **A postponed
decision becomes its own milestone rather than being squeezed into a current one**; the
milestone named below is where `docs/ROADMAP.md` now places it.

| Decision | Due | Notes |
| --- | --- | --- |
| Separate editor application | **Done in M15** (2026-09-21) | In-process debug overlay first; the editor re-hosts its introspection (ADR-0025). [editor.md](docs/design/editor.md)'s nine steps under ADR-0042/0043 are all done; its UI and UX follow Unreal Engine 5's editor. What it deliberately is *not* — a scene editor, a schema designer, a host that runs the game — has no date and needs its own milestone. |
| Second graphics backend | **Done in M13** (2026-09-19) | **Vulkan (ADR-0033)**, built to ADR-0037/0038 in [vulkan.md](docs/design/vulkan.md)'s ten steps. Windows x64 is a runtime claim on the tested machine, with its limits recorded there. Linux left M13 by ADR-0039 and was proven in M18 ([linux-desktop.md](docs/design/linux-desktop.md)). Device recovery stays an open `rhi.md` question. |
| Shader cross-compiler vs. hand-written variants | **Decided in M13** (ADR-0038, 2026-09-14) | Hand-written GLSL variants for the two existing shader pairs, compiled to SPIR-V with pinned SDK tools. ADR-0015's future material/mod shader constraint remains. |
| Job system / threading model | **Done in M12** (was dated post-M5) | **Decided by ADR-0036 and implemented, 2026-09-14** — explicit `core.Jobs`, fork-join over data-determined chunks, systems kept in order, nothing in the ABI. What it deliberately left out is scheduled: the task graph and background work were **done in M27** (2026-10-18, ADR-0061/0062, [background.md](docs/design/background.md)), a render thread and thread priority are M99's, and parallel system scheduling is M100's. |
| Bit-exact determinism for a subset | **Not due in accepted M16 authority** | ADR-0013 keeps this open; the selected authoritative server does not need cross-machine lockstep. Revisit only if a later game selects lockstep. |
| Networking | **Done in M16** (2026-09-23) | Owner requires internet multiplayer. [networking.md](docs/design/networking.md) and accepted ADR-0044/0045 fix the initial architecture. Mbed TLS and FNET wire v1 are qualified/frozen, authenticated streams exist, sessions admit peers, and active peers exchange tick-admitted commands and complete state, published as `FoundryApi_v5`; the sandbox connects through it alone (Step 6) and holds against hostile peers and the controlled envelope (Step 7); desktops, the public internet and the external consumer are proven (Step 8, [networking guide](docs/modding/networking.md)). What it deliberately left out — relays, NAT traversal, accounts, prediction, lockstep, IPv6 — is networking.md §11's, and each is its own decision. |
| Certified releases (Developer ID, notarization, Windows code signing) | **M150, the last milestone** (ADR-0060, re-dating ADR-0047) | M17 publishes unsigned, labelled GitHub pre-releases instead. When due, use the implemented Developer ID/notary path and verify the exact quarantined download on a genuinely clean recipient Mac; add Windows signing. No membership is bought before then. |
| Linux runtime support | **Done in M18** (2026-09-27) | Removed from M13 by ADR-0039; headless servers proven in M16.5 (ADR-0046). The desktop is a runtime claim on one Intel Arc/Mesa machine, under Xorg, sway and GNOME, with its limits in [linux-desktop.md](docs/design/linux-desktop.md). In M26 a person played the 3D court there under GNOME, on an Ubuntu 26.04 rebuilt from the kit. No Linux release artifact exists; that is M137's. |
| Everything the design documents deferred | **Scheduled** (2026-10-02, ADR-0060); **owned** (2026-10-17, rule 17); **M27 done** (2026-10-18, tag `m27`); **M28 done** (2026-10-23, tag `m28`); **M29 done** (2026-10-24, tag `m29`); **M30 done** (2026-10-27, tag `m30`); **M31 done** (2026-10-27, tag `m31`); **M32 done** (2026-10-29, tag `m32`); **M33 done** (2026-10-31, tag `m33`); **M34 done** (2026-11-06, tag `m34`); **M35 done** (2026-11-06, tag `m35`); **M36 done** (2026-11-09, tag `m36`); **M37 done** (2026-11-09, tag `m37`); **M38 done** (2026-11-11, tag `m38`); **M39 done** (2026-11-14, tag `m39`); **M40 done** (2026-11-15, tag `m40`); **M41 done** (2026-11-17, tag `m41`); **M42 done** (2026-11-18, tag `m42`); **M43 done** (2026-11-19, tag `m43`); **M44 done** (2026-11-20, tag `m44`); **M45 done** (2026-12-06, tag `m45`); **M46 done** (2026-12-18, tag `m46`); **M47 done** (2026-12-22, tag `m47`); **M48 done** (2026-12-23, tag `m48`); **M49 done** (2026-12-25, tag `m49`); **M50 done**, closing Phase 6 (2026-12-29, tag `m50`) | M27–M149 in `docs/ROADMAP.md`: the game toolkit, dynamics and worlds, the renderer's upper tier, tools, and reach. Each item names its milestone in the roadmap's intent column; what belonged to M0–M25's own work was finished in M26 (Steps 8–11). Each item's recorded trigger no longer decides whether it is built; it still decides its shape and budget. A milestone is designed only when its turn comes. |
| 3D | **Decided** (2026-09-27); **M19 done** (2026-09-27, tag `m19`); **M20 done** (2026-09-29, tag `m20`); **M21 done** (2026-09-29, tag `m21`); **M22 done** (2026-09-30, tag `m22`); **M23 done** (2026-10-01, tag `m23`); **M24 done** (2026-10-01, tag `m24`); **M25 done** (2026-10-02, tag `m25`); **M26 done** (2026-10-18, tag `m26`) | [3d.md](docs/design/3d.md) and ADR-0048 to ADR-0059: conventions, fixed vertex slots, engine shading models per backend, the engine-declared hierarchy, collision without dynamics, forward rendering, assets kept apart from the renderer, photometric lighting with pre-exposure and Neutral, compiled collision geometry copied into physics, and skeletal animation sampled in `anim` and skinned on the CPU. M22's lit room is changed by a content-only mod. M23's [collision design](docs/design/collision3d.md) is implemented: a character walks that room and a course on Metal and Windows/Vulkan. M24's [animation design](docs/design/animation3d.md) is implemented (ADR-0058): a glTF character, skinned on the CPU with no shader variant, patrols the room on both. M25's [public 3D design](docs/design/public3d.md) is implemented (ADR-0059): `FoundryApi_v6` is frozen, a content mod and a consented C99 mod add lit, solid objects to that room on both, and [the 3D modding guide](docs/modding/3d.md) is written from a mod built outside the repository. M26's [playable sample](docs/design/playable3d.md), `samples/court`, was played from a relocated install by a person on macOS/Metal, Windows/Vulkan and Linux/Vulkan (a freshly provisioned Ubuntu), adding only pointer capture to the engine for it; by rule 17 it also finished M19–M25's own leftovers. M27–M149 follow (ADR-0060). Linux is a reproducible target, not a kept machine: it runs when a milestone changes something Linux-specific (3d.md §10.2). What 3d.md §11, light.md §14, collision3d.md §15, animation3d.md §14, public3d.md §14 and playable3d.md §13 set aside each names its milestone. |

**Out of scope indefinitely, not constraining the initial architecture:** consoles, iOS,
x86-64 macOS. Android, the web and VR/XR were on this list until ADR-0060 planned them in
Phase 10 (M138–M144); none constrains the architecture before its milestone's design.

---

## 10. Non-negotiables for future implementations

A future session must not, without explicit discussion:

* Violate any Invariant in §3.
* Give the editor, tools or first-party content a private path the mod API does not have.
* Hardcode game content into engine source.
* Move a game into this repository, or let `samples/` grow into one (ADR-0017).
* Let SDL3 references escape `platform`, or graphics API references escape `rhi`.
* Expose the RHI to games or mods. The Renderer API is the game-facing boundary, not the RHI.
* Track Zig master or nightly, or upgrade the pinned toolchain during a milestone.
* Add a build tool without an ADR.
* Add a dependency without its `THIRD_PARTY_LICENSES/` entry in the same commit, or add one
  under GPL, AGPL or LGPL.
* Introduce a dependency that cannot be replaced, or a proprietary one.
* Skip a milestone's runnable result in order to move faster.
* Close a milestone with any of its own work deferred, or leave anything a design sets aside
  without naming the roadmap milestone that owns it (§2, rule 17).
* Expand `CLAUDE.md` into an implementation diary.
* Treat the 150-milestone roadmap as a schedule, design a milestone before its turn, or let
  the total grow without the owner's decision (ADR-0060).
