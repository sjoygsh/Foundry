# Foundry Roadmap

Staged milestones from a minimal engine toward 2D, then 3D, then an industry-grade
general-purpose engine: **150 engine milestones, M0 to M149, and M150, the certified release** (ADR-0060). M0–M50 are
done; M26 closed Phase 5, and M50 closed Phase 6. The plan
beyond M26 is [the long roadmap](#the-long-roadmap--m27-to-m150) at the end of this file. It is
a gradual ascent, not a sprint.

**One milestone at a time** (ADR-0091, 2026-11-17). ADR-0082's pairs ran from M41 to M41's
close (M41 with M45) and then ended. M45, parked after its Steps 1–9, resumed after M44 and
closed 2026-12-06, before M46's design.

**Milestones are units of work, not units of time.** No dates. Sessions are bounded by
available context, so each milestone is sized to be resumable from `PROJECT_STATE.md` alone,
and each leaves behind something that runs.

**Rules for every milestone:**

* It produces a runnable result — `samples/sandbox` must still start and do something on
  macOS.
* `zig build test` passes.
* Non-rendering modules still **cross-compile** for `x86_64-windows` and `x86_64-linux`
  (ADR-0008). No obligation to *run* them there until a backend for those platforms exists.
* Any new dependency arrived with its `THIRD_PARTY_LICENSES/` entry in the same commit.
* `PROJECT_STATE.md` is updated. A milestone is not done until it is.
* Design docs for anything non-trivial are written **before** implementation, in
  `docs/design/` (see that directory's README for what is owed and when).

---

## Phase 1 — Foundation

### M0 — Skeleton: "it runs" — **complete (2026-09-03)**

The smallest useful version of Foundry. Deliberately excludes the GPU.

*Exit criteria met: `zig build run` opens a window on macOS that responds to input, and
both platform backends cross-compile for Windows and Linux. 222 tests.*

**Setup, before code:**

* Install the pinned stable Zig release from the official tarball at a versioned path; record
  version and SHA256 in `.zigversion` and `build.zig.zon` (ADR-0001, ADR-0014).
* **Verify the SDL3 Zig package builds against that release, for macOS first.** This is the
  main risk in M0; fallbacks are documented in ADR-0002. Record SDL3's zlib license entry in
  `THIRD_PARTY_LICENSES/` in the same commit.
* Confirm cross-compilation to `x86_64-windows` and `x86_64-linux` actually works before
  relying on it.

**Then:**

* `build.zig` with the module graph from ADR-0007, so layering is enforced from the first line
  of code.
* `core`: allocators (general, arena, pool), generational handle table, string IDs and hashing,
  logging with subsystem scopes, assertions, math basics, time, explicit RNG.
* `platform`: window creation, event pump, keyboard/mouse input, high-resolution clock,
  filesystem basics, opaque `NativeSurfaceHandle`. SDL3 confined here.
* `app`: fixed-timestep loop with interpolated render step (I9), subsystem lifecycle
  ordering, clean exit.
* `rhi`: interface definition plus the **null backend** only.
* `samples/sandbox`: opens a window, logs input, runs the loop, exits cleanly.
* Test harness running; a script that builds all three targets.

**Exit criteria:** a window opens and responds to input on macOS; Windows and Linux
cross-compiles succeed for the non-rendering modules.

**Not in this milestone:** anything drawn.

### M1 — First pixels: "it draws" — **complete (2026-09-04)**

*Exit criteria met: `zig build run -Drhi=metal` draws a rotating, nearest-filtered textured
quad that survives being resized, with Metal API and shader validation clean and the null
validation backend raising no complaints about the same command stream. 227 tests under
`-Drhi=null`, 235 under `-Drhi=metal`. Xcode GPU frame capture is confirmed by its
prerequisites — the sandbox runs clean under `MTL_CAPTURE_ENABLED=1` and shaders carry
`-frecord-sources` — but no trace has been opened in Xcode yet.*

Preceded by `docs/design/rhi.md` — **the highest-leverage document in the project.** It must
include the concept mapping table across Metal, Vulkan and D3D12 (ADR-0003). Designing the RHI
against Metal alone is the single most likely way to force a renderer rewrite later.

* Metal backend via the Objective-C shim (ADR-0012): device, command queue, `CAMetalLayer`
  from SDL3, pipeline state objects, buffers, textures, draw submission, resize handling.
* Metal shader build step: `xcrun metal` → `.air` → `xcrun metallib`, wired into `build.zig`
  (ADR-0015).
* Runtime MSL compilation path for development builds, giving shader hot reload.
* Null backend upgraded to a **validation backend** — enforcing the strict, Vulkan-shaped rules
  Metal silently forgives. This is what partially substitutes for not having a second backend.
* Metal API validation enabled in debug builds; Xcode GPU frame capture confirmed working.

**Exit criteria:** a textured quad on screen, surviving window resize, with Metal validation
clean and the null backend raising no complaints about the same command stream.

**Not in this milestone:** batching, materials, anything 3D-specific.

---

## Phase 2 — A real 2D engine

### M2 — Sprites: "it draws a lot" — **complete (2026-09-04)**

* Sprite batching; texture atlas support; texture loading from disk (PNG decode).
* 2D camera with pan/zoom; screen and world coordinate spaces.
* Bitmap text rendering.
* Frame statistics: frame time, draw calls, batch count.

**Exit criteria:** thousands of sprites at a stable frame rate, with a camera and on-screen text.

*Exit criteria met: `zig build run -Drhi=metal` draws 4,185 sprites at vsync under a camera
driven by keyboard and mouse, with the batcher's own statistics on screen in a screen-space
view that does not move when the camera does — 4 batches and 4 draw calls, because the sheet,
the font and the selection outline share one atlas. Metal API and GPU validation clean over
2,400 frames; the null validation backend raises no complaints about the same command
stream. 346 tests under `-Drhi=null`, 354 under `-Drhi=metal`, all eight target/backend
combinations compiling.*

*Read the batch count as M2's. At M3 step 9 the sample's images became assets, which arrive
as standalone textures, so it draws 5 batches now. `render2d`'s atlas is unchanged and still
covered by its own tests; the sample stopped using it, and making it an atlas again is a
decision about what an asset is (`docs/design/assets.md` §9).*

*Two things arrived that the entry does not name. `render2d` gained **views** — a per-frame
table of spaces rather than a screen/world flag — because the statistics readout needed a
second space and a boolean would have answered M2 and nothing after it. `rhi` gained
`dst_origin` on a buffer-to-texture copy, without which packing one sprite into an atlas
means re-uploading the whole thing; rule 10 in `rhi.md` §11 grew to match, before the code.*

### M3 — Content: "it has data" — **complete (2026-09-05)** — *first modding-relevant milestone*

* ~~Schema system: record types with typed fields, versioned.~~
* ~~Content packages, ordered load, override-by-ID (replace semantics first).~~
* ~~Authoring text format~~ — **syntax decided here** (`CLAUDE.md` §9). *Decided 2026-09-04:
  Foundry's own `.fdt` (ADR-0020), specified in `docs/design/content-schemas.md` §4.*
* ~~Runtime binary format and `tools/fpack` to compile one to the other.~~
* ~~`asset`: registry, loading by content ID, reference counting.~~ *Asset identity decided
  2026-09-04: assets are content records, and a path derives an ID but never defines it
  (ADR-0021), specified in `docs/design/assets.md`.*
  * **Shaders did not become assets, deliberately.** Engine-owned shaders stay embedded
    (ADR-0019) and the sprite shader is one; the only remaining case is a *content-owned*
    shader, which needs something to reference it. Building an asset kind with per-backend
    variant selection (ADR-0015) for no consumer would be exactly the hypothetical
    requirement rule 7 warns about. **Due with the material system**, which is Phase 5 or
    whenever a sample needs its own shader — and the asset kind is a schema and a loader
    registered at runtime, so nothing has to be reshaped to add it.
* ~~Hot reload of content and assets in development builds.~~
* ~~Base game content moved into `content/core` as package zero (I3).~~
* ~~`docs/modding/` begins.~~

**Exit criteria — all three met and seen, not inferred:**

1. *The sandbox's content lives entirely in data.* Its sprite sheet, its font, its sheet
   grid, its banner and its sprite count are records in packages; it embeds nothing and
   names no path. What remains in Zig is the sample's own behaviour — camera speeds, zoom
   limits, HUD margins — which is code, not content.
2. *A second package placed after it overrides a value and the change is visible.* A package
   compiled with `fpack` into `zig-out/content/` and named in `FOUNDRY_SANDBOX_PACKAGES`
   changed the sprite count from 4000 to 250 and replaced `foundry:fonts.debug` with an
   image at `whatever/i/like/glyphs.png` — a path mirroring nothing.
3. *Editing a content file live-updates the running program.* Under Metal, windowed: editing
   `sandbox.fdt` and recompiling the package changed the field from 4000 sprites to 300 and
   changed the banner text, mid-run, with a clean exit. Replacing a `.png` alone reloads the
   texture behind its handle with no package recompile at all.

**At this point Tier 1 content modding effectively works**, long before the mod system
exists — and `docs/modding/content-mods.md` is written by doing it, then verified by
following it verbatim.

### M4 — World: "it has entities" — **complete (2026-09-05)**

* Entity storage: generational handles, sparse set with dense per-component arrays.
* Type-erased component storage with runtime-registered `ComponentTypeInfo` (ADR-0010).
* `comptime` wrapper for ergonomic native component registration.
* Queries and iteration that do not leak storage layout, with **stable documented iteration
  order** (I9).
* System registration and ordered update.
* Save/load of world state in its own versioned format, sharing the field-block layout and
  schema encoding with the package format. **Not** through the record system: giving every
  entity a content ID would derive identity from position, which is what I2 forbids
  (`docs/design/entity-storage.md` §9).

**Exit criteria:** a scene of entities defined in content data, updated by systems, saved and
reloaded correctly across a restart. A fixed scenario run twice produces identical state.

### M5 — Playable: "it's a game" — **complete (2026-09-06)**

*Exit criteria met: `samples/room` was played and judged, and the mixer was listened to. Both
were things no amount of building could establish — the first is whether a hall reads as a
place rather than as a demonstration, the second is whether an envelope clicks — and both were
answered by a person, which is the only way either of them can be. 796 tests under `-Drhi=null`,
804 under `-Drhi=metal`.*

*The engine gained nothing for the playable sample. Not one line under `engine/`, and
`tools/fpack` did not change either, which is the strongest form this milestone's evidence can
take: the claim is that Foundry can carry a game, and a second consumer that needed no engine
change is the proof of it.*

*Both `CLAUDE.md` §9 decisions that came due here were made before any code: physics is
Foundry's own, scoped to collision rather than dynamics (ADR-0022), and audio is Foundry's own
mixer and WAV decoding over the device `platform` was already chartered to provide
(ADR-0023). The sample is **top-down tile movement**, which is what decides that gravity and
slopes are out of M5's collision scope.*

* ~~Tilemaps with efficient rendering and collision~~ — `docs/design/tilemaps-and-collision.md`.
  *Done 2026-09-06.*
* ~~2D collision detection and response; spatial partitioning~~ — the new **`physics2d`**
  module, L1 on `core` alone. *Done 2026-09-06.*
* ~~Sprite animation: clips, state, timing~~ — `docs/design/sprite-animation.md`.
  *Done 2026-09-06.*
* ~~Audio: device output, sound loading, mixing, playback by content ID~~ — the new **`audio`**
  module at L3, plus an audio device in `platform` and WAV decoding in `asset`;
  `docs/design/audio.md`. *Done 2026-09-06.*
* ~~A small but genuinely playable sample~~ — the new **`samples/room`**, a second sample
  that *is* a small game rather than a demonstration of one. *Done 2026-09-06.*

*All three design documents are written (2026-09-05). Each carries its own implementation
order — §15, §13 and §10 respectively — and the three are independent sequences that share
only the frame that calls them. **The collision sequence is complete** (steps 1-7, finished
2026-09-06): `physics2d` is complete as a module — shapes, tile grids, the broadphase,
`moveAndSlide`, `resolveOverlaps` and the four queries — a map is content, from a hand-written
text grid through `fpack` to a body that cannot walk through a wall; the sandbox draws the
room it ships, culled to the camera; and a player walks that room and is stopped by it. The
last step added nothing to the engine: a collision world, a `sandbox:collider` and the wiring,
all of it in the sample, which is what §11 said would happen. **The sprite-animation sequence
is complete too** (steps 1-3, finished 2026-09-06): `frameAt`, `frameAtVarying` and
`Region.cell` are the engine's whole contribution, the clip schema and the animation component
are the sample's, and an animated sprite saved mid-clip reloads onto the frame it was drawing
— compared as the UVs a draw call would carry, because an epsilon there would pass for the
float accumulator §4 refuses. A package placed after the sample retimed and reskinned the
player's walk with no rebuild, which is §7's Tier 1 claim paid. **The audio sequence is
complete** as well (steps 1-6, finished 2026-09-06), and it is the one that brought a second
thread into the project: the device calls Foundry on a thread it owns and under a deadline, so
the mixer's state is split by which thread owns it, two single-producer/single-consumer rings
carry commands out and retirements back, and no lock appears anywhere. A `.wav` in a package
becomes a `foundry:sound` from its path with no code at all; the sandbox walks, and the
footsteps, the thud against a wall and the ambience panned by where the player stands all come
from the package it ships. A mod replaced a sound the sample never wrote a record for, from a
file under its own directory layout, with nothing rebuilt but the mod.*

**Exit criteria:** something a person can play for five minutes without knowing it is a tech
demo.

*A note on the number, because it was not met literally and should not be quietly rounded up.*
The autopilot finishes the hall in 1,542 ticks — about twenty-six seconds of simulated time —
and it knows where every lamp is. A person exploring takes longer, but not five minutes, and
`samples/room` was deliberately not grown until it did: a sample that keeps adding rooms to hit
a number has started wanting features rather than being the smallest thing that is a game, and
ADR-0017 says what happens next to a sample like that. **The half of the criterion that was
actually load-bearing is "without knowing it is a tech demo"**, and that half was met.

*On that last bullet and ADR-0017.* This entry used to ask for a playable
`samples/sandbox` in one line and insist a paragraph later that the sandbox stay a
demonstration, which is two requirements that cannot both be met by one artifact — by M5 the
sandbox carried four thousand orbiting sprites, a frame-statistics readout, entity picking,
world save and load and a resize key, every one of them evidence for an earlier milestone and
all of them exactly what "without knowing it is a tech demo" rules out. **The answer is that
`samples/` was always plural.** `CLAUDE.md` §4.5 says a sample is the smallest thing that
exercises a capability; being playable is a capability like any other, and it gets its own
smallest thing. `samples/sandbox` keeps demonstrating M0–M5 and `samples/room` is the game.

The line ADR-0017 draws is unmoved and is what keeps `samples/room` honest: it is the
smallest thing that can be called a game — a hall, a walker, six lamps, a door and a way out
— and the moment it starts wanting features rather than being one, it has outgrown this
repository and the answer is a game in its own repository, not a bigger sample. The exit
criterion is evidence that **Foundry can carry a game**, and the strongest form that evidence
takes is what the engine had to gain for the room to run, which is **nothing**: not one line
under `engine/` changed, and `tools/fpack` did not either.

### M6 — Tools: "it's inspectable" — **complete (2026-09-06 to 2026-09-07)**

* ~~In-process immediate-mode debug overlay — UI toolkit decision made here.~~ **Decision made,
  [ADR-0024](adr/0024-ui-own-immediate-mode.md): Foundry writes its own immediate-mode UI, one
  kernel with two widget sets. Designed in [`design/ui.md`](design/ui.md); §16 is the step list.
  **Implemented in full, steps 1-6, 2026-09-06/07** — the kernel, the debug widget set, the
  walker in `app`, the overlay in `samples/sandbox` and the card `samples/room` opens over its
  live hall, which is where §4's capture rules are proven by a game rather than by a test.**
* ~~Entity inspector, content browser, log console.~~ **Done** — three of `debug`'s five panels.
* ~~Frame profiler with per-subsystem timing; memory reporting per allocator.~~ **Done** —
  `core.profile` and `Engine.beginScope` with seven engine spans; `core.mem.Counted` and the
  engine's counter registry. The clock stays above the subsystems, which is what keeps I9's
  ADR-0007 property intact.
* ~~Introspection APIs designed with the future public ABI in mind (ADR-0004, ADR-0011).~~
  **Done** — `World.liveEntities`, `World.componentTypes`, `World.describeComponent`,
  `data.Registry.all`, `Store.definitions`, `asset.Registry.assets`, and the rule
  ([ADR-0025](adr/0025-debug-overlay-module.md)) that the overlay may use no call the ABI could
  not expose.

**Exit criteria:** a performance problem can be diagnosed from inside the running game. **Met,
and on the overlay itself.** `ui.md` had recorded the overlay's batch count three times — six,
ten, fifteen — with a suspected cause and no measurement; with five panels open it is 32. The
overlay reported the number, toggling its own panels moved it, and
`engine/tests/overlay_batches.zig` attributed every break: **29 of 31 involve a texture change**
(the blank patch and the font atlas are two textures, and the batcher preserves submission order
rather than sorting by texture), and 2 are a clip change alone — a second cause nobody had
written down. One texture behind both would leave **12**. The model is asserted to reproduce
`frameStats().batches` exactly, so the split is arithmetic rather than inference, and the fix is
left to `render2d` with its value measured first (rule 2).

The last three bullets have their **own** design document, [`design/debug-overlay.md`](design/debug-overlay.md),
**written 2026-09-07** after `ui.md` was implemented rather than beside it — which is what let §11
answer `ui.md`'s open culling question with a convention the finished widget set already supports.
§17 is the step list. [ADR-0025](adr/0025-debug-overlay-module.md) carries the structural decision
it rests on: the overlay is a module above `app`, and it may use **no call the public ABI could
not expose**, so that the editor at M15 is a re-host rather than a rewrite and a mod gets tooling
at M7 through the same calls. The fourth bullet is where this milestone's lasting value is — the
widgets are replaceable, the introspection APIs reach the ABI at M7.

---

## Phase 3 — Modding and shipping

### M7 — Moddable: "others can extend it" — **complete (2026-09-07 to 2026-09-09)**

* The public C ABI: `FoundryApi_v1` table, opaque handles, versioning (ADR-0004).
* Mod manifests: ID, version, dependencies, compatibility range, **license field** (ADR-0016).
* Mod discovery, dependency resolution, deterministic load order.
* Native mod loading through dynamic libraries (Tier 3).
* Untrusted-input validation across the whole boundary.
* Mod-facing API documentation in `docs/modding/`.

**Exit criterion met:** a C99 mod built outside the engine tree against only the installed
`foundry.h` was discovered as a package, loaded its own content, registered a component type
and system, and changed its content-supplied value from 41 to 42 on the first update — without
an engine source change. The author guide in `docs/modding/native-mods.md` was followed
verbatim to build the package and library, then the result was run through an external host.

**At opening, it followed the last five milestones: it began at the decisions, before the design
document.** The two ADRs were both `Proposed`; the first is a correction rather than a new
question.

[**ADR-0026**](adr/0026-abi-module-and-host.md) — **`abi -> app` is wrong and the build graph
says so.** ADR-0007 wrote that line on the project's second day and ADR-0025 copied it forward;
`app` depends on `core`, `data`, `platform`, `ui`, `rhi`, `asset` and `render2d`, and **not** on
`scene`, `audio` or `physics2d`, each absence deliberate and each with a comment saying why. Six
design documents have meanwhile committed, in the "what this exposes to mods" sections
`CLAUDE.md` §5 requires, to publishing entities, systems, queries, voices, bodies and contacts —
three of those modules. `app` does not *own* the subsystems either: no world, no renderer, no
mixer, no collision world, because the game owns them. So `abi` becomes a peer of `debug` at L5
and the **host supplies its subsystems**, which is `debug.Sources` one milestone later and for
the same reason. A capability whose subsystem is absent answers `Unavailable`; the table's shape
never changes, because that is most of what a version means.

[**ADR-0027**](adr/0027-mods-are-content-packages.md) — **a mod is a content package**, and its
manifest is a `foundry:mod` record inside it, using an engine-declared schema; `content/core`
carries its own record like every other package. Every tier is a package with something optional
attached, so identity, version, dependencies and the license field ADR-0016 asks for are a
record like any other — no second format, no sidecar to keep in sync, no identity derived from a
folder name. `fpack` reads the name and version from the manifest instead of the command line.
Discovery, resolution and load order become a new L2 module `mod`, **below `app`**, because a
Tier 1 mod list has to be computable by a game that loads no code at all, and because its output
is exactly the ordered list `app.Config.content` already takes — so `data` still consumes an
order and does not compute one.

**Both accepted 2026-09-07, and [`design/public-abi.md`](design/public-abi.md) is written
against them the same day** — the table and the mod lifecycle together, because a manifest naming
a library the table could not receive would be two designs that only look like one. §19 is the
implementation order, seven steps. At that point nothing was implemented against it yet.

The document settles three things worth knowing without reading it. **The only signature frozen
forever is `foundry_mod_init(get_api, self)`** — a *query function* rather than the table itself,
which is what makes ADR-0004's "added alongside, never replacing" implementable at all rather
than a matrix of entry points. **Every pointer the API hands out is borrowed until the mod returns
control**, so no call in `_v1` transfers ownership in either direction and there is nothing to
explain per call. And **the one engine change the boundary forces** is `scene`'s mutation guard,
which asserts on a premise `entity-storage.md` §5 stated explicitly — "a programmer error in
engine or game code, not untrusted input" — that the ABI falsifies. That is the instance ADR-0025
predicted and named as its own falsification test, and the reasoning being written down is what
made checking it one paragraph instead of an audit.

**Step 1 of §19 is done (2026-09-07): the `mod` module.** `engine/src/mod/` is a new L2 module —
manifests, discovery, dependency resolution, a stable topological sort — and every package in the
repository, the engine's own included, now carries a `foundry:mod` record naming itself. `fpack`
reads a package's name and version from that record and lost `--name` and `--version`;
`build.zig`'s content table lost its `id` column, so a package's identity is stated in exactly one
place. **Both samples compute their load order rather than writing it**, naming only the package
they cannot run without and the package they are, and `FOUNDRY_SANDBOX_PACKAGES` now takes
**content ids** instead of filenames — which is the visible half of ADR-0027. `docs/modding/content-mods.md`
was updated and then followed verbatim. **1005 tests**, up from 981. Tier 1 modding, which has
worked since M3, stopped needing a hand-written list.

**All seven steps are done (2026-09-09).** The installed hand-written header and its
cross-language agreement freeze the boundary; `FoundryApi_v1` publishes 135 validated calls
over a host-supplied engine, world, renderer, UI, mixer and collision world; and native images
load from their package-local directories, initialise in resolved order and shut down once in
reverse order. Refused native code is neutralised without discarding its content, and images
that have run remain mapped for process lifetime. The full in-tree pipeline and every refusal
path are covered by `engine/tests/mod_pipeline.zig`; the final outside-tree proof exercises
the same lifecycle as an independent consumer. **1117 headless tests.** M8's current
implementation status is recorded below.

### M8 — Scriptable: "modders can extend it" — **complete (2026-09-12)**

**All eight implementation steps.**
[ADR-0028](adr/0028-scripting-lua.md) selects restricted Lua 5.5.1;
[ADR-0029](adr/0029-script-host-and-reload.md) fixes the public boundary and reload lifetime.
[`design/scripting.md`](design/scripting.md) specifies the architecture; §16 is the order:
runtime containment, script assets/manifests, ABI v2 source access, bounded bindings,
package lifecycle, hot reload, adversarial/determinism proof, and the outside-tree author guide.
Step 1, completed 2026-09-10, pins/builds Lua and proves its private protected boundary,
quotas and minimal allowlisted fixture on every supported build target. Step 2, completed the
same day, makes bounded/revisioned script source an ordinary confined package asset, derives
`.lua` records through fpack, and carries manifest-v2 metadata through resolution. Step 3,
completed 2026-09-10, publishes typed source copying through a separate additive
`FoundryApi_v2` while retaining v1 unchanged. Step 4, completed 2026-09-12, binds the
bounded content and gameplay surface a script may call, with per-invocation budgets and
script-owned entities. Step 5, completed the same day, wires the package lifecycle: one stable
manager slot and one registered system per package, activation, fault, teardown and structured
diagnostics — and the sandbox's own package now ships a script the world's fixed tick drives.
Step 6, completed the same day, replaces a package's code without replacing the world: a
candidate VM is built beside the running one, the old state crosses as a bounded value tree
or through the module's own `migrate`, and the commit allocates nothing and runs no script
code — so editing a `.lua` beside the executable changes what a package does on the next tick
while its world, its state and the entities it owns stay. Step 7, completed the same day,
proves isolation, bounded failure and reproducibility end to end, including exhaustive
snapshot/migration allocation refusal, child-process stress deadlines, two-package isolation,
fresh-run determinism, confined-source recovery and a live windowed bad-edit/recovery run.
Step 8, completed the same day, executes the author exit criterion: a script package built in a
directory outside this repository, compiled by the installed `fpack`, loaded by the shipped
sandbox beside the sandbox's own script package, then edited, migrated, broken and repaired
while it ran — and [`modding/script-mods.md`](modding/script-mods.md), written from that and
then rebuilt from its own listings in a fresh directory, which reproduced the run line for line.
**1199 headless tests.** M9's design is recorded below.

* Scripting language decision — **made in ADR-0028; runtime boundary implemented**.
* Scripting host over the same public ABI; no separate surface.
* Sandboxing, resource limits, script hot reload.
* Error reporting good enough for a non-programmer mod author.

**Exit criteria: met.** Gameplay written in script, hot-reloaded, and unable to crash the
host — a runaway loop, an exhausted heap, a bad handle or a script error is contained, named
and survived.

`scripting.md` §1 makes the runnable proof concrete: script-controlled encounter timing and
entity spawning through ordinary content templates. Its §§8 and 14 define operational fault
containment and the required failure tests; this is not a proof against unknown native defects.

### M9 — Shippable: "it distributes" — **complete (2026-09-13)**

[ADR-0030](adr/0030-distribution-artifacts.md) fixes release artifacts and the macOS tooling
boundary; [ADR-0031](adr/0031-application-configuration-and-user-data.md) separates bootstrap,
ordinary content defaults and user state. [`design/distribution.md`](design/distribution.md)
is the specification; §14 orders eight steps: bounded preferences, sample configuration,
user package roots, release staging, generated attribution, diagnostics, macOS application,
and the recipient guide/exit proof. Step 1, completed 2026-09-12, adds bounded versioned
preferences: a `settings.fset` envelope over `data`'s existing field-block layout, and a
confined replacement in `platform` that writes an exclusively created temporary sibling, syncs
it and renames it over the destination as a leaf — so nothing is ever truncated, a symlinked
destination is overwritten rather than followed, and a file from a newer build or a different
schema version is preserved instead of replaced. Step 2, completed the same day, applies §4's
startup order in both samples: a `config` record in each sample's own package supplies the
window size and master volume as ordinary content, a saved preference overrides it, only what
the player chose is written back, and a content reload moves a default without moving a choice.
Step 3, completed the same day, combines installed and user package discovery without losing
host-assigned roots: content, assets, scripts, native libraries and reload all use the resolved
package's own confined base, while neither ABI gains a path. An outside-tree user script package
runs from Application Support beside a read-only installation. Step 4, completed the same day,
adds `zig build dist` and `tools/distribution`: a release is staged from explicit inputs into a
build-owned directory, holding the program, the packages an application named, and exactly the
files those packages' records refer to. Nothing is excluded by name — a file is present because
a record asked for it — so authoring text, uncompiled grids, the public header and the content
compiler are all absent, and an asset for a loader the engine does not define must be declared
rather than guessed at. Every staged path, size and SHA-256 is inventoried in path order, and
two stages of one release compare byte-for-byte. The staged room runs from outside the
checkout. Step 5, completed the same day, generates the attribution: `THIRD_PARTY_NOTICES.txt`
is built from the entries in `THIRD_PARTY_LICENSES/` in filename order, each distributed entry
reproduced whole — SDL's license election included, since it is part of the attribution and not
commentary on it — with the application's own `LICENSE` and `NOTICE` staged separately beside
it. The aggregate is a documented superset rather than a claim of linkage. A malformed entry,
an unreadable directory or a staged package whose declared license needs a notice it did not
supply all refuse the release. Step 6, completed the same day, adds `app.diagnostics`: an
opt-in session opened before settings, discovery and the engine, draining a bounded capture of
its own — separate from the overlay's ring, so a closed console cannot empty a release log —
into one of five slots under the application's `logs/`, with a marker recording the stage
reached and whether the session closed. A slot is claimed by exclusive creation, which is both
the concurrency mechanism and the symlink refusal; a slot written in the last minute is never
retired. Nothing about the filesystem is fatal: no directory, no free slot, a read-only
`logs/` or a failing write each leave a working session and an unaffected terminal. There is
no crash recovery and no signal handler — an abandoned marker means a session never said it
finished, never that a crash was proven. Step 7, completed 2026-09-13, maps the same validated
release plan into a generated and `plutil`-checked macOS application, keeps its dSYM outside
the player zip and requires the executable/symbol UUIDs to agree, rejects Mach-O load paths
outside system libraries or explicitly declared bundle-relative dependencies, signs the local
profile ad hoc and archives it with `ditto`. The room bundle was moved outside the checkout,
made read-only, run with SDL3/Metal/audio, and opened through LaunchServices; the sandbox
bundle separately carries and runs its script. A second, explicit `dist-developer-id` target
contains the hardened-runtime/timestamp/notary/staple/Gatekeeper sequence and refuses missing
operator inputs, but no credential was supplied or authorized, so no public signing or
notarization is claimed. Step 8, completed 2026-09-13, consumed Foundry's exported release
helpers from an outside build and reproduced the credential-independent recipient path: an
HTTP-transferred zip matched its published SHA-256; the app ran with no Zig or Xcode on
`PATH`; preferences survived a fresh process; a relocated read-only app loaded a precompiled
user mod; and a failed startup plus the next healthy launch left the intended diagnostic
markers. Ad-hoc signature integrity passed and Gatekeeper rejection was expected. ADR-0032
defers actual Developer ID signing, Apple notarization and a quarantined stranger-download
launch on a genuinely clean Mac to the first public release, without weakening that release
gate. **1278 headless tests.** All eight steps are complete.

* Asset and content bundling; release build configuration.
* Game configuration and user settings.
* Generated `THIRD_PARTY_NOTICES.txt` from `THIRD_PARTY_LICENSES/` (ADR-0016).
* Distributable macOS build. Crash handling and diagnostics.

**Exit criteria met:** the reusable release/distribution path is implemented and proved through
an external consumer as far as possible without private Apple release credentials.

The reference artifact is the existing room sample, ReleaseSafe/SDL3/Metal on Apple Silicon
macOS, with the sandbox proving packaged scripting separately. Ordinary packages remain the
runtime format. A local ad-hoc zip proves staging and integrity, not notarization. A real public
macOS release still requires Developer ID signing, Apple notarization and verification of the
exact quarantined stranger download on a genuinely clean recipient Mac. ADR-0032 carries that
credential-dependent proof into deferred release work; no current artifact claims it.

---

## Phase 4 — Hardening and reach

**This phase gathers what the project already deferred; it does not invent work.** Every
milestone below is drawn from `CLAUDE.md` §9's postponed table, `distribution.md` §13,
ADR-0032, the carried items and the known-bugs section of `PROJECT_STATE.md`, or a capability
`CLAUDE.md` §5 records as unbuilt — with one addition, M10, which is new work the engine has
never had.

**The order is a proposal, not a commitment.** Milestones are units of work, and three of
these are started by a *trigger* rather than by the roadmap reaching them: M13 needs a reason
to want a second API, M16 needs a decision that a game is networked (confirmed for public
internet on 2026-09-21), and M17 needs operator credentials and a machine. The rest can be
reordered freely. What is not negotiable is that
each still owes a design document before implementation, an ADR for anything that constrains
the future, and a runnable result.

### M10 — Identity: "it knows its own name" — **complete (2026-09-13)**

Foundry had no face. There was no logo, no wordmark, no icon; a staged `.app` carried no
`CFBundleIconFile` and therefore wore the generic Finder document icon, and nothing anywhere
stated what a third party may do with the name. This milestone gave the engine a visual
identity and, more importantly, drew the line between the engine's identity and the game's.

**No design document was written and none was owed.** What M10 decided is a boundary, not a
subsystem: [ADR-0034](adr/0034-brand-and-trademark.md) is the whole of it, and
[`brand/README.md`](../brand/README.md) says the same thing where the files are.

* The marks live in `brand/`: the glyph and the wordmark as masters, with `foundry.icns` and
  the 1280×640 social card generated from them and reproducible — `sips`/`iconutil` for the
  icon, [`scripts/brand_card.py`](../scripts/brand_card.py) for the card, which composites
  through stdlib `zlib` because this machine has neither ImageMagick nor Pillow and `sips`
  cannot put a transparent mark on an opaque ground.
* The icon reaches the bundle through the ordinary paths: `release.Description.icon` is staged
  as `Contents/Resources/AppIcon.icns`, hashed into the inventory like every other file, and
  named by `CFBundleIconFile` in the generated plist. **The application supplies it**, exactly
  as it supplies its product name and bundle ID, and the helpers supply no default.
* A release whose plist names an icon that nothing stages is **refused**. That mistake survives
  every build step and appears as a generic icon on someone else's machine.
* The engine's own mark on the engine's own artifacts: the README, and both samples' bundles.
* A usage and trademark note, because Apache-2.0 §6 deliberately grants no trademark rights
  (ADR-0016), so mod and game authors had nothing to read. Reference is permitted; identity is
  not. `NOTICE` carries the same sentence for anyone redistributing.
* **The GitHub repository brought up to date with M9** — description, topics and the social
  preview the mark makes possible. Presentation only: no CI, no release automation, no
  contribution infrastructure; those stay deferred (ADR-0032).

**The boundary is the point.** A game that shipped wearing Foundry's icon would be a defect,
not a feature (I5, ADR-0017). Branding is a consumer-supplied input with an engine default
used by engine artifacts, never an engine assumption baked into a product.

**One thing was deliberately not done.** A window icon through `platform` was in the plan and
is not here: on macOS the Dock and the title bar read the bundle's icon, and `SDL_SetWindowIcon`
changes nothing a person can see. Writing it now would be code whose only proof is that it
compiles. It belongs to M13, where a second platform makes it visible. *Built in M13 Step 8
and read back from a Windows window.*

**Exit criteria — met.** `Foundry Room.app` and `Foundry Sandbox.app` carry the mark in Finder
and the Dock; the README shows the wordmark; and [`brand/README.md`](../brand/README.md) tells a
stranger what they may call their own work, with [ADR-0034](adr/0034-brand-and-trademark.md)
behind it.

### M11 — Solid: "its known faults are fixed" — **complete (2026-09-13)**

The known-bugs section of `PROJECT_STATE.md` has entries that have been carried for several
milestones. Individually each is small. Together they are the reason a future session cannot
tell the list's deliberate limitations from its unfinished work, which is the real cost.

[`design/hardening.md`](design/hardening.md) is the specification; §12 orders nine bounded
steps. [ADR-0035](adr/0035-rhi-lifetime-and-validation.md) retains the RHI's promised deferred
destruction, reconciles rule 9 with it, settles usage validation for M11 and distinguishes
temporary drawable unavailability from fatal surface/device failure. The steps are Metal
test compilation, RHI retirement, renderer reload integration, usage validation, frame
outcomes, UI atlas batching, log timestamps, file-kind errors and the debt exit proof.
All nine steps are complete.

The carried defects are closed: texture staging and every other RHI resource retire after
completion; the Metal-selected test graph compiles; UI fills share the font atlas; logs carry
observed elapsed time; file reads classify the opened handle; frame outcomes are distinct;
declared resource usage is validation rule 11. `PROJECT_STATE.md`'s existing debt section now
keeps only explicit limitations and measured revisit triggers, alongside a dated completion
record.

**Exit criteria — met.** No entry in that section is a known correctness defect; everything
left is a deliberate limitation with its reason written next to it; and the bar compiles what
it previously could not. The final gate passed at **1,344 declared / 1,334 headless tests**,
ten Metal-only, with repeated in-flight texture replacement, both real Metal sample windows,
an external font override, persisted diagnostics and the local ad-hoc shipped layout checked.
Xcode GPU-frame-capture usability and an automated Metal minimise/restore remain honestly
unverified rather than being represented as defects or completed evidence.

### M12 — Parallel: "it uses more than one core" — **complete (2026-09-14)**

`CLAUDE.md` §9 dates the job system and threading model to post-M5. Four milestones have
passed. The decision is overdue and has never been made, which is the only reason it is still
cheap.

**I9 constrains this harder than anything else in the phase.** A job system that lets
iteration order float changes results, and determinism is not a property that can be restored
afterwards. Design document and ADR first; the model itself — what may run concurrently, where
a frame splits, what a system may assume — stays open until that document decides it.
[`design/jobs-and-threading.md`](design/jobs-and-threading.md) now proposes it, and
[ADR-0036](adr/0036-explicit-deterministic-jobs.md) records the decision — **accepted 2026-09-13**: explicit `core.Jobs`, fork-join over data-determined chunks, systems kept in order,
nothing in the ABI.

All six steps are complete: `core.Jobs` and its reversed executor, the `platform` worker pool,
per-stage span medians, chunked queries, the batch sort replaced by linear stable bucketing with
vertex writes split, and the measured exit. Any worker count computes the same bytes, and the
default stays one fewer than the logical CPUs.

**Exit criteria — met.** A measured improvement on a real workload in a sample, with every
existing determinism test unchanged and still passing. On the windowed sandbox with a
50,000-sprite user package, every run at the default nine workers beat every serial run on
vertex writing (0.34–0.36 against 0.75–1.72 ms) and on simulation steps (0.49–0.70 against
0.88–2.06 ms); at the sandbox's own content, steps improved as well. §10's determinism tests
are unchanged since `m11`. Frame time is the display's and is not claimed, and a pool was
measured slowing the calling thread's unsplit work, which is recorded as debt with a revisit
trigger.

### M13 — Portable: "the RHI was real" — **complete (2026-09-19); Windows only**

**The backend is Vulkan** ([ADR-0033](adr/0033-vulkan-second-backend.md)), which covers Windows
and Linux with one backend. D3D12 is not planned, and Metal stays macOS's — nothing is routed
through MoltenVK. *When* remains trigger-started: a decision to ship either platform, or a
decision to validate the RHI against a second API, not the roadmap reaching this line.

**Linux left this milestone on 2026-09-18** ([ADR-0039](adr/0039-linux-after-the-first-game.md)).
The first game built on Foundry targets macOS and Windows. M13 therefore proves Windows x64,
and Linux x64 runtime support is M18, after that game and before any 3D. The Linux payloads
and surface paths already written stay, build-checked and unproven.

**Trigger activated 2026-09-14:** the owner requested M13's design to validate the RHI after
M12. [`design/vulkan.md`](design/vulkan.md) specifies ten steps.
Accepted [ADR-0037](adr/0037-vulkan-execution-and-presentation.md) covers Vulkan 1.3,
one unextended presentation path — maintenance1 left the floor when the first Windows target
lacked it — persistent descriptor lifetime and native surface payloads.
Accepted [ADR-0038](adr/0038-vulkan-shaders-and-toolchain.md) covers hand-written
GLSL variants compiled to SPIR-V with pinned tools and an OS loader opened at runtime.
Step 1 qualified a Windows x64 Intel Arc target, recorded a same-machine Linux route and
pinned the SDK, headers and tools. Step 2 added native window payloads and the safe
system-library open, and the native Windows test suite was then repaired. Step 3 created a
validated Vulkan device with its submission timeline on the target. Step 4 added memory-backed
resources, copies, barriers, cache handling and completion-backed retirement under synchronization
validation. Step 5 added the pinned four-stage GLSL-to-SPIR-V producer and exact layout agreement,
then native shader modules, persistent descriptor sets, pipeline layouts and monolithic graphics
pipelines under validation. Step 6 drew the sprite contract correctly offscreen, proved by pixel
probes. Step 7 completed the RHI interface: frames, a FIFO swapchain presenting to a real window,
resize, minimise and restore, held undrawn images and every failed-frame outcome §8 names, with the
whole test graph passing with Vulkan selected on the target. Step 8 ran both samples on it on
Windows. They ran from a relocated install with no SDK or compiler, under validation, reloading
textures with frames in flight. Each wears a window icon it supplies through `platform`, which M10
deferred here.

The ten steps are qualification/tools, native surfaces/loader, device/submission timeline,
resources/copies/retirement, shaders/bindings, offscreen drawing, presentation/resize/failure
closure, samples/window icon, Windows proof, and the milestone exit. Step 9 was also to prove
Linux X11 and Wayland; that work is M18's now.

Expect this milestone to surface RHI design errors. That is its second purpose, and budgeting
for it is more honest than being surprised by it — and Vulkan is where they will surface,
because the RHI's strict rules were copied from Vulkan's guaranteed minimums in the first
place. It also brings: real hardware testing on Windows, the Vulkan SDK and
RenderDoc, Vulkan's own shader-visible binding convention written into `rhi.md` §9 the way
Metal's was, and the shader cross-compiler decision (ADR-0015), which comes due here because
Vulkan consumes SPIR-V only. Its native `win32_hwnd`, X11 and Wayland payloads are implemented.
Both samples present through the first on Windows, and the other two stay build-checked until
M18. Step 9 proved Windows: an inspected RenderDoc capture, measured frame pacing — a minimised
sample no longer spins a core — and real keyboard and mouse input, with the claim's limits
recorded.

**It is the largest milestone in this phase.** ADR-0003 recorded that a Vulkan-first plan would
have made M1 a months-long wall; that wall was moved here, not removed.

**Exit criteria:** a sample runs on Vulkan on a second platform, Windows x64, and the RHI's
written rules either survived the encounter or changed by ADR. Cross-compilation, a Mac SDK or a
software-only offscreen test cannot replace that presentation proof. ADR-0033 promised Linux at
the same time; ADR-0039 moved that promise to M18.

**Met 2026-09-19, and tagged `m13`.** Both samples run on Vulkan on Windows x64. The RHI's
written rules survived, and none was relaxed. Three were tightened before Step 4, each written
into `rhi.md` under ADR-0037's decision 7 before its code:
- every resource declares a usage;
- copy sources are bounded;
- binding alignment and range are capabilities.

The one extension, rebuilding an out-of-date swapchain without a resize event, is ADR-0037's.
The faults the milestone found were the backend's own, such as Step 5's inverted front face, or
Windows faults that predated it, which the native test repair fixed. Device recovery stays an
open question.

### M14 — Managed: "players choose their mods" — **complete, 2026-09-19**

**Designed 2026-09-19:** [`design/mod-management.md`](design/mod-management.md) specifies nine
steps, with accepted [ADR-0040](adr/0040-ordered-profiles-applied-at-next-start.md) (ordered
profiles, applied at the next start) and
[ADR-0041](adr/0041-game-widget-set-and-content-themes.md) (the game widget set and content
themes). The room gains a mod screen modelled on Mod Organizer 2.

**Step 1, 2026-09-19:** `app.ModSet` finds, resolves and reports conflicts for both samples,
with the player's duplicate packages skipped rather than fatal. **Step 2, the same day:**
profiles on disk, one file each, kept in the player's order, with consent per version.
**Step 3:** settings migrations with a one-time backup, and writes merged by field. Both samples
are on settings version 2 and profiles, and their M9-era files convert. **Step 4:** the UI
kernel's `image` and `nine_slice` commands, by opaque image numbers, and a disabled scope.
**Step 5:** themes as content: `foundry:ui_theme`, resolved into a style, a skin and the
walker's table, with the room's card drawn from `room:ui.theme`. **Step 6:** the existing
widgets draw from that skin, and `tabs`, `selectable`, reorder, `icon` and `image` complete the
game widget set. **Step 7:** `FoundryApi_v3` publishes all of it: reading the mod set, and
changing it with the host's grant, plus themes and the game widgets. v1 and v2 are unchanged.
**Step 8:** the room's mod screen, opened with M, built only from that table, with its words
and look as content. **Step 9:** the exit proof passed on macOS in a ReleaseSafe release
driven by real input. An M13-era settings file migrated, and a click turned a mod on that the
next start loaded. A theme mod re-skinned the screen, and two instances kept each other's
changes. The same proof then passed on Windows through Vulkan, in a ReleaseSafe install moved
from where it was built. Every file it wrote matched the Mac's byte for byte, apart from the
volume a slider click chose. That run found that an optimized Windows build had never compiled.
Zig 0.16.0 cannot translate MinGW's fortified string wrappers, so the SDL3 and Vulkan imports now
leave them out. M14 is tagged `m14`.

`CLAUDE.md` §5 recorded it plainly until M14: a mod manager UI was unbuilt. Every mechanism under it
existed — discovery, dependency resolution, deterministic order, user package roots — and
nothing exposed them to the person actually playing.

* Enabling, disabling, ordering and conflict reporting, through the same public API a mod
  could use (I4) and with the order still deterministic (I2, I9).
* The content-driven game widget set ADR-0024 deferred, which is what such a screen is made of.
* The deferred preference work that belongs with it: profiles and concurrent merging, and
  settings migrations once a second schema version exists.

**The engine owes the capability, not the screen.** A game's mod UI is the game's, and its skin
is not Foundry's business.

**Exit criteria:** a packaged sample where a player — not an environment variable — turns a mod
on, and preferences survive a schema change without losing what the player chose.

### M15 — Editor: "content is authored in Foundry" — **COMPLETE 2026-09-21 (all nine steps)**

`CLAUDE.md` §9's oldest deferred item, dated M6+. Its shape is already decided: tools are
Foundry applications (ADR-0011), and the editor is a **re-host of the debug overlay's
introspection, not a rewrite of it** (ADR-0025). The overlay was built as package zero for that
API precisely so this milestone would not need a private path.

**Exit criteria:** a content package authored, saved and reloaded without hand-editing `.fdt`,
using only calls published in the public ABI before the editor consumes them — an editor with
a back door has failed I4 regardless of what it can do. V3 supplies introspection, not source
editing or saving; an additive authoring capability must precede the editor consumer.

**Design written 2026-09-19, accepted 2026-09-20:** [editor.md](design/editor.md), with
[ADR-0042](adr/0042-authoring-through-the-public-api.md) and
[ADR-0043](adr/0043-source-preserving-authoring-and-explicit-builds.md). Nine steps: source
ranges/emission; reusable compiler and workspaces; typed edits and history; saves and isolated
builds; public ABI v4; standalone host and inspection client; authoring workflow; external
author/consumer proof; closure. Steps 1–7 were done on 2026-09-20: the parser's opt-in source spans
with `data/emit.zig` and `data/splice.zig`; `engine/src/author/` — the one compiler `fpack`
and the editor share, the granted dependency set, and bounded workspaces; and revisioned typed
record commands with exact dependency overrides and bounded Undo/Redo; plus confined per-file
saves, explicit conflict recovery, stable source/asset/dependency snapshots and retained private
build candidates byte-identical to `fpack`; the additive `FoundryApi_v4`; and the standalone
host with ordinary editor content, a separately built public-header-only inspection client, and
real-window/null-smoke proofs; and the complete editing workflow — manifest and typed record
forms, list controls, overrides, history, saves, builds and preview — over those same v4 calls,
adding none; and the proof outside the tree — a content mod authored by clicking in a directory
outside the repository, compiled, exported, and loaded by a relocated room through its ordinary
user `mods/` path, with a real C99 authoring client beside it. Step 8's Windows/Vulkan run
followed on 2026-09-21 — twenty workflow tests, the null smoke frame for frame, and the same
489-action authoring plan on an Intel Arc A750 through Vulkan 1.4 — and every file it wrote
matched the macOS/Metal run's bytes. **Step 9 closed the milestone on 2026-09-21.** The exit
criterion is met in the strong form it was written in: nothing in the editor is a private
path, because its client compiles against `foundry.h` and imports no engine module, and every
authoring call it uses was published in v4 one step before the editor consumed it. The first
editor authors records using existing schemas, preserves source text, and proves its output
through the sample's normal mod path. A scene editor, schema designer and executing
game/plugin host are outside this scope, and remain so.
The editor's UI and UX follow Unreal Engine 5's editor, within M15's fixed regions (§10).

### M16 — Connected: "it plays with others" — **COMPLETE 2026-09-23 (all nine steps)**

Networking was recorded as indefinite, and I1, I2, I8 and I9 kept it possible without paying
for it. **The owner confirmed the trigger on 2026-09-21: the first networked game requires
public-internet multiplayer.** The later instruction to begin Step 1 accepted the bounded
architecture; later steps still require their own instruction.

It brought ADR-0013's deferred question with it, but only conditionally: bit-exact determinism
for a subset is owed to *lockstep*, and the accepted authoritative-server model does not need
it. ADR-0044 recorded that choice before Step 1 code.

**Exit criteria:** two processes share a world convincingly over the public internet, with
authenticated encrypted transport, validated authority and bounded hostile-input handling,
and the model was decided in writing first. LAN/loopback evidence alone cannot close M16.

**Design accepted 2026-09-21:** [networking.md](design/networking.md), with accepted
[ADR-0044](adr/0044-authoritative-network-sessions.md) and
[ADR-0045](adr/0045-bounded-direct-connect-transport.md), revised the same day following the
owner's internet requirement. Nine steps: security qualification and wire/channel contract;
authenticated streams; compatible admitted sessions; tick-admitted commands and complete state;
public ABI v5; connected sandbox; security/adversarial/replay/WAN-budget proofs; real internet,
both desktops and an external consumer; closure. **Step 1 is complete.** It qualified pinned
Mbed TLS 3.6.7 LTS, added L2 `net`, checked reference limits and runtime channel descriptors,
and froze the bounded incremental FNET wire-v1 codec with golden fixtures. **Step 2 is
complete.** `platform.Transport` supplies nonblocking listeners and connections carrying TLS 1.3
with mandatory mutual authentication, a required role in each certificate and a pinned server
key, over the OS's sockets — called from C, because Zig 0.16's `std.Io.net` blocks — or a
deterministic memory carrier for `net`'s tests. Real authenticated loopback passed on macOS and
Windows. **Step 3 is complete.** `net.Service` admits peers: sessions only by host grant, an
allowlist mapping client keys to principals, compatibility refused by category and first
difference, bounded pre-authentication work, deadlines, per-peer budgets and reserved events, with
a live stream ended when its peer's certificate expires. **Step 4 is complete.** A peer is
activated only by acknowledging the baseline it was sent; commands wait in bounded per-peer
inboxes until the host admits a tick's batch, ordered by participant and command number and
replayable; complete state replaces unsent state, so a slow peer gets the newest. **Step 5 is
complete.** `FoundryApi_v5` publishes it as 22 additive calls, 233 in all. Rights are the
grants a host publishes, and no key, principal or address crosses. **Step 6 is complete.** The
sandbox has opt-in `--serve`/`--join` modes over an operator's credential file, and shared
markers in a consumer that sees only the public header. It is proved by separate headless
processes over loopback, including a late join, a refusal for mismatched content and a
reconnect, and by windows on macOS/Metal. **Step 7 is complete.**
- The consumer withstands forged commands, a lying server, key revocation, rotation and
  strangers, replayed and tampered records, stalls and floods.
- A session's admitted inputs replay into a fresh authority byte for byte.
- Ten minutes through a relay shaped to §10's envelope held p95 acknowledgement at 200–234 ms
  against a 500 ms budget.

**Step 8 is complete.**
- **Both desktops:** the relocated macOS and Windows applications each served the other, with
  real keys.
- **The public internet:** a cloud-hosted authority served a Windows client on broadband and
  a macOS client on a mobile network, at p95 68 ms and 118 ms, with refusals holding.
- **An external consumer:** a C99 program outside the repository ran on both desktops.
  [`docs/modding/networking.md`](modding/networking.md) is written from it.

**Step 9 closed the milestone at tag `m16`.** The exit criterion is met. The deployment limit
is one operator-hosted authority at a reachable IPv4 address, four peers per session and
provisioned certificates. The accepted model is one
operator-hosted authority with mutual certificates, up to four reference peers and no
prediction. ADR-0013's bit-exact subset question stays conditional on lockstep.

### M16.5 — Served: "its servers run on Linux" — **COMPLETE 2026-09-23 (all three steps)**

The first game's clients ship on macOS and Windows, but its servers will very likely run on
Linux VMs. [ADR-0046](adr/0046-linux-headless-servers-before-release.md) splits Linux in two:
the **headless** half is proven here, and the **desktop** half stays M18's. The number is 16.5
so that M17 and M18 keep their meanings.

**Exit criteria:** on an owner-provided x86_64 Linux cloud VM:
- the native headless test graph and the null samples pass, built there with the pinned Zig;
- the headless sandbox authority serves the relocated macOS and Windows clients over the
  public internet, with joins, refusals and a measured run as in M16 Step 8.

No window, GPU or Vulkan driver is involved, and none is claimed.

Three steps, each on the owner's instruction:
1. **Qualify.** Install the pinned Zig with `scripts/install-zig.sh`, clone the pushed tree,
   and run the headless bar natively. That means `zig build test`, the null samples,
   `sandbox-net-proof`, and the transport, session and TLS qualification proofs. Anything
   that fails is fixed and rerun on the Mac bar. **Complete 2026-09-23:** on Ubuntu 24.04 x86_64
   (2 vCPU, 2 GB plus 4 GB swap, none used), with the tree at `m16`. The result was 87/87
   steps and 1,668 of 1,669 tests, identical to the Mac's headless graph and with the same
   skip. The null samples, `sandbox-net-proof`, `transport-test`, `net-session-test`,
   `tls-qualification` and `abi-net-test` all passed. Nothing needed a fix.
2. **Serve.** The Linux-built headless sandbox serves the Mac and the PC over the internet:
   join, leave and rejoin; the stranger, outsider and mismatch refusals; and a ten-minute
   measured run. The external relay host from `docs/modding/networking.md` is built and run
   there too. **Complete 2026-09-23:**
   - **Clients:** the Windows PC joined from home broadband and the Mac from a phone hotspot.
   - **Real keys:** the owner pressed keys on the Mac and watched the PC, and saw no lag.
   - **Joins and refusals:** join, leave and rejoin ×3 gave p95 84–102 ms. The stranger was
     refused by policy, the outsider in the handshake, and the mismatch by catalogue.
   - **Measured run:** ten minutes, 1,200 commands, p50 66 ms and p95 133 ms, worst 683 ms,
     longest state gap 716 ms, and no disconnect.
   - **Server cost:** 17 MB of memory and about 10% of one vCPU.
   - **Linux artifacts:** the Linux-compiled packages were byte-identical to the Mac's, and the
     C99 relay passed natively.
3. **Close.** Record it, and make every platform statement say "headless and server runtime
   proven" for Linux, never "supported". Then tag `m16.5`. **Complete 2026-09-23.** The
   README, AGENTS, CLAUDE, the guide and ADR-0046 now say exactly that, and the milestone is
   tagged `m16.5`.

### M17 — Published: "a stranger can download it and be told how to open it" — **COMPLETE 2026-09-23**

[ADR-0047](adr/0047-unsigned-github-preview-release.md) redefined this milestone on the owner's
decision: **no paid signing membership until a fully playable 3D game exists.** M17 publishes
the samples as an unsigned GitHub **pre-release** for macOS on Apple Silicon and Windows x64.
Linux is excluded, because its desktop has never run.

* **Windows gains `zig build dist`.** It stages natively on Windows with Vulkan, in the loose
  `bin/` + `content/` layout, with the inventory and generated attribution, and is zipped by
  Windows' own `tar.exe`. macOS keeps its ad-hoc-signed application zip.
* **The release notes carry both "open anyway" procedures,** the GPU requirement and the
  SHA-256 of every file. The release is marked as a pre-release, never as verified.
* **Clean-machine checks.**
  - **Windows:** the owner's PC after removing every Foundry remnant, Zig and the Vulkan SDK.
  - **macOS:** a fresh macOS virtual machine. It is not ADR-0032's "genuinely clean recipient
    Mac", and it is not called one.
* **The repository's public page.** The README leads with the download and what Foundry does,
  and milestone status moves below. The AI systems that helped build it are named.

**Exit criteria:** both platforms' downloads, taken from the published release on the clean
machines, open by the documented steps and run.

**Result, 2026-09-23.**
- **0.17.0 was published, then replaced.** `v0.17.0-preview` went out and was marked
  superseded by `v0.17.1-preview`, built from `c37c01d`.
- **The checks caught two Windows defects,** both fixed in 0.17.1:
  - **before publishing,** a release compiled with the macOS bundle flag, which refused to
    start with "requires the macOS application layout";
  - **after publishing,** a console window opening beside the game.
- **Windows passes from the published download.** On the owner's PC, wiped of Foundry, Zig and
  the Vulkan SDK, the 0.17.1 zip:
  - matched its published checksum;
  - carried the Mark of the Web onto `room.exe`;
  - was held back by SmartScreen's "Windows protected your PC" when launched through Explorer;
  - ran once allowed, on Vulkan on the Arc A750, with no console window.

  The owner also approved the warning by hand on 0.17.0.
- **macOS passes from the published download.** In a fresh macOS 26.6.2 virtual machine
  under UTM, installed from Apple's restore image (checksum verified) with no Apple ID, Safari
  downloaded the 0.17.1 Room zip:
  - Gatekeeper refused to open it, as an unnotarized download;
  - **Privacy & Security → Open Anyway** allowed it;
  - the room opened and played on Metal.

  The VM is not ADR-0032's clean recipient Mac, and is not claimed as one.
- **Closed at tag `m17`.**

### Postponed: certified releases — **M150, the last milestone** (ADR-0060, 2026-10-02)

This was M17's original content, and it was moved by ADR-0047:
- Developer ID signing, notarization and stapling through the implemented
  `dist-developer-id` path;
- a quarantined launch on a genuinely clean recipient Mac;
- Windows Authenticode or a signing service;
- the full review-and-polish pass over `main` that was to precede them.

The release questions it carries stay open with it:
- **How far back macOS support reaches:** the release asserts `LSMinimumSystemVersion` 26.0.
- **Crash collection** beyond what the OS reports.

It stays deliberately last. A signature buys trust, and it is bought once there is a game
worth trusting.

---

## Phase 5 — Linux, then 3D — **CLOSED 2026-10-18 (M26, tag `m26`)**

**Nothing in this phase starts before the first game built on Foundry is complete.** That game
lives in its own repository (ADR-0017) and targets macOS and Windows, the two platforms Phases
1 to 4 prove. Linux comes next, and 3D after it
([ADR-0039](adr/0039-linux-after-the-first-game.md)).

### M18 — Native: "it runs on Linux" — **COMPLETE 2026-09-27 (tag `m18`)**

The Vulkan backend already serves Linux on paper. The following were written in M13 and have
never run:
- the X11 and Wayland window payloads;
- the automatic choice of window system;
- the loader opened through `dlopen`;
- Xlib and Wayland surface creation.

Every milestone compiles them for `x86_64-linux-gnu`. This milestone makes them a runtime claim.
It owes exactly what M13 owed Linux before ADR-0039 moved it here:

* A qualified Linux x64 machine with a hardware Vulkan driver, recorded with its distribution,
  kernel, driver, window systems and tool versions. The route M13 recorded was a Linux
  installation on a second drive of the Windows target's PC, with Mesa's ANV driver and both X11
  and Wayland sessions; any qualified machine will do. The SDK pin in AGENTS.md is re-qualified
  first, and any upgrade happens deliberately.
* The whole test graph with Vulkan selected and validation required, natively.
* X11 and Wayland as separate runs, each with both samples from a relocated install, a user
  package, input, resize, minimise and restore, and texture reload with frames in flight.
* The window icon, visibly on X11. Wayland may leave the icon to the compositor, and that is
  documented honestly rather than worked around.
* One RenderDoc capture opened and inspected, and frame pacing measured.

**It comes before 3D on purpose.** Phase 5's 3D work widens `rhi` with depth, MSAA, cubemaps,
mipmapping and compute. A Linux fault found against the 2D surface first is a platform fault,
not one entangled with new capability.

**Exit criteria:** both samples run on Vulkan on Linux, under X11 and under Wayland, with a
hardware driver and no validation error. ADR-0008's Linux build-check becomes a runtime claim,
and the RHI's rules survived or changed by ADR.

**Result, 2026-09-27.** Met on the route M13 recorded: Ubuntu 26.04 on a second drive of the
Windows target's PC, with an Intel Arc A750 on Mesa ANV. The record is
[`linux-desktop.md`](design/linux-desktop.md).
- **The whole graph** passed natively with validation required: 104/104 steps and 1,721 of
  1,727 tests. The window tests passed under X11 and under GNOME's Wayland.
- **Both samples ran** from a relocated install under Xorg, sway and GNOME. Every validation log
  was clean, with the pinned SDK re-qualified.
- **Input, reload and the icon:** real input on X11, and keys on sway. Texture reload with frames
  in flight gave 29 reloads. The icon is visible on X11; Wayland's compositors refuse it, which
  is recorded.
- **RenderDoc and pacing:** one RenderDoc capture was inspected, with values matching Windows'.
  FIFO held 60 Hz on X11 and sway.
- **What changed:** Wayland found one real fault, fixed. A second `Platform`'s shutdown closed
  the first's connection. No RHI rule changed.

### 3D — **decided 2026-09-27; M19 complete 2026-09-27 (tag `m19`)**

[`3d.md`](design/3d.md) is the architecture and the order. The owner accepted all six of its
decisions as recommended, and added that assets are not the renderer. They are ADR-0048 to
ADR-0053. It reuses `core`, `platform`, `rhi`, `data`, `asset` and `scene` unchanged, which is
the entire point of the earlier architecture. It adds:
- 3D math and the world axes in `core`;
- the RHI capabilities `rhi.md` §12 deferred, each when a pass first uses it;
- the runtime mesh, model and material representations in `asset`;
- `render3d` beside `render2d`, forward first;
- `physics3d` beside `physics2d`, with collision and a character but no dynamics;
- an engine-declared transform hierarchy in `scene`;
- glTF import in `author`'s package compiler, which `fpack` and the editor host.

Each milestone ends runnable on macOS/Metal and Windows/Vulkan, with the concrete exit condition
and regression coverage in `3d.md` §10:
- **M19 Depth:** math and conventions, depth and MSAA, the in-memory mesh, and a `render3d`
  skeleton with an unlit model.
- **M20 Meshes:** runtime formats, glTF import, textures with mips, `foundry:material`, and
  culling.
- **M21 Hierarchy:** the transform components and propagation, with 3D in the overlay.
- **M22 Light:** the lit model, lights, a shadow, HDR, and a content mod that changes the room.
  Design accepted 2026-09-29: [`light.md`](design/light.md), with ADR-0056.
- **M23 Collision** (done 2026-10-01, tag `m23`): `physics3d` and a first-person walk.
  [`collision3d.md`](design/collision3d.md), with ADR-0057.
- **M24 Animation** (done 2026-10-01, tag `m24`): skins and clips from glTF, sampled at the
  fixed step and skinned on the CPU, with a generated character walking the room.
  [`animation3d.md`](design/animation3d.md), with ADR-0058. The owner watched
  the walker on 2026-10-02 and called it very good.
- **M25 Public 3D** (done 2026-10-02, tag `m25`): `FoundryApi_v6`, frozen at 261 calls, with a
  content mod and a consented native one in `sandbox3d` on Metal and Windows/Vulkan, and a
  guide written from a mod built outside the repository.
  [`public3d.md`](design/public3d.md), with ADR-0059.
- **M26 A playable 3D sample** (done 2026-10-18, tag `m26`): `samples/court`, played from a
  relocated install by its owner on macOS/Metal, Windows/Vulkan and a freshly provisioned
  Ubuntu 26.04, each claimed only by that report. Pointer capture in `platform` was its one
  engine addition. By rule 17 it also finished M19–M25's own leftovers (Steps 8–11), and
  re-qualified them on Windows and Linux (Step 12).
  [`playable3d.md`](design/playable3d.md), no ADR. (Certification never waited on it after
  ADR-0060, which placed that at M150. No pre-release of the court was published, by the
  owner's choice at the close; M50 publishes the second 3D sample's.)

The order is the proposal's. `3d.md` §10.1 records three corrections to what M19, M20 and M22
contain, each made for a dependency.

**Linux is a reproducible target, not a kept machine** (`3d.md` §10.2).
- `scripts/m18/` provisions and verifies a fresh Ubuntu GPU machine.
- M19–M25 keep Linux's compile coverage.
- A milestone that materially changes something Linux/Vulkan-specific also runs on a freshly
  provisioned machine, and its design says whether it does.
- M26 rebuilds the environment from the kit and plays there, which is part of the proof.
- Machines are disposable, and their evidence leaves before they do.

**M19 Depth is complete (2026-09-27, tag `m19`)** — [`render3d.md`](design/render3d.md), with
ADR-0054 accepted. Exit condition met: draw order no longer decides what is visible.
- A crossing-mesh readback is byte-identical in either draw order, pure at 1× and resolved at 4×,
  through the RHI and again through `render3d`, on Metal and on Windows/Vulkan with validation.
- `samples/sandbox3d`, which cannot import `rhi`, spins intersecting meshes under a `render2d`
  overlay in `app.Engine.renderScene`'s two-pass frame. It ran from relocated installs on macOS
  and Windows: 1× and 4×, a resize, a minimise and restore, a clean exit, and 240-frame pacing.
- The overlay pass measured about 0.03 ms of GPU time, so the two-pass frame stays.
- Linux was compile-only by design, and no trigger fired. At the owner's request the Vulkan graph
  and a windowed run were also confirmed on the M18 Ubuntu machine.

**M20 Meshes is complete (2026-09-29, tag `m20`)** —
[`meshes.md`](design/meshes.md), with ADR-0055 accepted. Step 1 pins the canonical `.fmesh`,
the widened mesh table, the material/model/import records, texture schema v3 compatibility and
exact TRS decomposition. Step 2 adds deterministic CPU mip chains and a consumer's own loader
(`acquireWith`). Step 3 proves mip selection and colour-space interpretation on Metal and
Vulkan, and makes `render2d` honour the texture record. Step 4 adds the private, bounded glTF
2.0 importer to `author`'s one compiler; its import record is compiled away and its generated
records return through the ordinary checker. Step 5 gives `render3d` its shading-model
registry, materials, private texture and mesh loaders, alpha modes and mirrored draws, proved by
readbacks on Metal. Step 6 adds frustum culling and `render3d.Content`, which draws a compiled
package's models by content ID and follows their reloads; an imported quad draws byte-identically
to the same quad built in code. Step 7 reruns those readbacks on Windows/Vulkan with validation
required for every test, which found and fixed an unenabled core feature. Step 8 gives `sandbox3d`
its glTF scene, drawn by content ID and followed live through reloads. Its package compiles
identically on macOS and Windows, and it runs relocated on both. Step 9 closed it. Exit condition
met: a glTF file is imported into Foundry's representations, nothing downstream of the compiler
knows it was glTF, and a malformed file is refused with a diagnostic. Linux stayed compile-only,
and none of its triggers fired.

**M21 Hierarchy is complete (2026-09-29, tag `m21`)** — [`hierarchy.md`](design/hierarchy.md),
no new ADR (ADR-0050 decides it). Step 1 registers the engine's three transform components in
a world that opts in, lets content author a transform and never a parent, and fixed a `derive`
defect in nested defaults. Step 2 propagates world transforms, parents first, bit-identically
whatever the spawn order, and repairs saves and raw writes nobody validated. Step 3 re-parents
keeping the local pose or, exactly or not at all, the world pose; a refusal writes nothing;
`World.destroy` takes an entity's descendants with it; and a saved hierarchy loads back to the
same world poses. Step 4 shows the hierarchy in the overlay: a tree, each
selection's world pose (or that it is sheared), propagation's counts, and `render3d`'s frame
counts.
Step 5 makes it `sandbox3d`'s orrery, nested moving objects inspected live in the overlay on
macOS/Metal and Windows/Vulkan: F5 and F9 give back the same poses, F6 re-parents without a
jump, and F7's sheared crate is refused. Step 6 closed it. Exit condition met: §7's rules hold,
and a saved hierarchy loads back to the same world poses. Linux stayed compile-only, and none of
its triggers fired. M22, Light, is complete (2026-09-30, tag `m22`). Its design, [`light.md`](design/light.md) with
accepted ADR-0056, has eight bounded steps; Steps 1–5 completed the RHI primitives,
material version 2, tangents, lit glTF import, submitted lights, HDR and the Neutral tone map
through `render3d.recordFrame`, then the registered lit model, five-texture material resolution
and CPU-matched Metal lighting readbacks, then one texel-snapped directional shadow with
opaque/masked casters, configurable bias and filtered lookup. Shadow readbacks match the
CPU oracle and `sandbox3d --shadow-proof` shows the shadow under its orbiting camera.
Step 6 qualifies those passes on Windows/Vulkan: 56/56 renderer/reference tests at 1×/4×
within ±3/255, the complete Vulkan graph (1,926 of 1,945, nineteen expected skips), no
validation warnings or errors, and byte-identical full lit import output on both hosts.
Step 7 makes the room, crates and orrery lit, submits content-owned lights/exposure, discovers
selected user mods and adds `--shadows=off` and profiler light/shadow counts. The content-only
`dusk` package changes the same room from relocated Metal and Vulkan installs: eight captured
cases per platform pass, synchronization validation is clean, and compiled-mod pixel readbacks
match the CPU oracle at 1×/4×. Sample pacing holds the 60-Hz budget. Step 8 closes the milestone
and reconciles its parent documents and ADR index. The exit condition is met: a content-only
mod changes the lit room, with no code, backed by material validation, lit-reference readbacks
and a compiled-mod pixel proof. Linux stays compile-only; no Linux-specific runtime trigger
arose. The close bar passes 1,896 of 1,897 headless tests (one expected skip). The M22 Windows
proof folders are packed up without disturbing pre-existing work. M23, Collision, is in progress;
its design, [`collision3d.md`](design/collision3d.md) with ADR-0057, is accepted. Steps 1–2 provide
convex queries and copied static triangle meshes with a deterministic BVH, two-sided normals
and allocation-free handle/triangle-ordered queries. Step 3 adds the host-registered
`foundry:collision_mesh`/`.fcol` asset and model-import v2's default-off collision derivation,
checked subtree exclusions, canonical output and package loading. The bar passes 1,950 of
1,951 tests (one expected skip); both ad-hoc releases stage, and default-off visual outputs
are unchanged. Step 4 adds validated generational capsule characters, depenetration, continuous
slide, walkable-only step, snap-down and ground/ceiling reporting, with no pushing or allocation
in a move. Step 5 walks `sandbox3d` on Metal, through the room and a compiled course, with a scripted tour and replay passing headless and windowed. All character scenarios and the 1,200-tick same-process replay pass; the 60-test
physics suite passes Debug and ReleaseSafe. Ten guards fail deliberate mutations and are
restored. The final bar passes 1,967 of 1,968 tests (one expected skip). Step 5's Metal sample
walk is next; nothing enters the ABI. Windows runtime proof remains Step 6, Linux compile-only.

**M23, Collision, is complete (2026-10-01, tag `m23`).** Steps 5 to 7 finished it: `sandbox3d`
walks the lit room and a compiled course, and its scripted tour (floor, steps, ramp, steep
slope, wall slide) passes headless on null, windowed on Metal and windowed on Windows/Vulkan
under clean validation, with a byte-identical replay on each machine. A move's paced p95 is
0.10–0.13 ms on the PC and at the 0.25 ms budget line on the Mac; the reading of that budget
is left to the owner. A hand-driven walk by a person has not been done. Nothing enters the
ABI; Linux is compile-only.

**M24, Animation, is complete (2026-10-01, tag `m24`)**, all eight steps
([`animation3d.md`](design/animation3d.md), ADR-0058; Step 1 by Claude, Steps 2–7 by Codex,
Step 8's close by Claude).
Canonical skeleton/clip assets, skinned `.fmesh` v2 and model-v2 metadata now come from glTF
with hierarchy closure, remapping and diagnostics; v1 compatibility remains. The bar passes
2,035 of 2,036 tests (one skip). Step 3's unchanged room/course output
proofs remain accepted. Step 4 adds bounded per-slot staged vertex updates, null misuse and
allocation-failure tests, and Metal's twelve-frame pixel proof; all five Vulkan compile checks
pass. Step 5 retains CPU bind data and copied palettes, skins camera/shadow survivors over
explicit jobs into bounded per-frame streams, culls posed bounds, counts budget drops, and
validates current model/rig/clip pairing. Metal lit/shadow readbacks match the CPU reference at
1×/4×; serial/reversed/real-worker bytes agree. Step 6 adds the generated 19-joint walker,
patrol, idle/walk cross-fade, current-asset reload and 2,100-tick fresh-world replay. Metal's
relocated base/dusk tours pass, the player hash is unchanged, and paced one-walker costs pass
both budgets; sixteen-walker scaling is recorded. Both ad-hoc releases stage. Step 7 qualifies
native Windows suites, synchronization-validated Vulkan skin readbacks, eighteen byte-identical
compiled model assets and relocated base/dusk tours. PC replay is byte-exact; ordinary layers-off
one-walker costs pass both budgets, while validation-on base skin p95 exceeds 0.25 ms and is
recorded separately. The PC is packed up. Linux remains compile-only. Step 8 reconciled
`3d.md` (no skinned shader variant while skinning is on the CPU; skeleton and clip rows),
CLAUDE.md's layer table and ADR-0049/0055 by dated notes, and tagged `m24`. A person's
animation watch remains unclaimed. M25, Public 3D, is accepted
([`public3d.md`](design/public3d.md), ADR-0059): v6 publishes retained, mod-owned instances,
lights, transforms and primitive bodies by content ID. All eight steps are done: the retained set in
`render3d` and the 28-call v6 tail, with host-scoped caller identity and owned-object cleanup.
Step 3 proves native hostile input, all 28 calls from C99 and three 10,000-call sweeps.
Step 4 adds bounded, hash-ordered `prop` records and the reproducibly generated content-only
plinth: lit drawing, copied static collision and player blocking pass from a relocated,
read-only Metal install; base replay hashes remain pinned. Step 5 hosts the consented C99
orbiter: retained model/material/light, hierarchy and kinematic collision, with actual player
blocking, identical 69,120-byte fresh-process traces and paced Metal submission p95 0.0020 ms.
Unconsented packages load content only. ABI linking selects the existing Zig-math walker pin;
both recorded math variants and exact same-binary replay remain protected. Step 6 qualifies
it natively on Windows/Vulkan: suites, a relocated read-only install, validated and layers-off
tours and a byte-identical three-process replay. Step 7 builds a C99 mod
outside the repository from the installed header and writes
[`modding/3d.md`](modding/3d.md) from it. Step 8 reconciled `3d.md`, `public-abi.md`,
`hierarchy.md`, `collision3d.md` and CLAUDE.md, froze v6 and tagged `m25`. The owner watched
the walker and reported it very good. **M26, the playable 3D sample, is complete (2026-10-18, tag `m26`)** ([`playable3d.md`](design/playable3d.md)). Steps 1–6 (2026-10-03 to 10-04) built pointer capture, the court's lit, collidable level, the game, its HUD, menus, sound and preferences, the content mod, both release artifacts, and relocated read-only Metal and Windows/Vulkan proofs. On 2026-10-17 M26 grew to thirteen steps under rule 17. Step 7 played the court on a fresh Ubuntu 26.04 under Xorg, GNOME and sway. Steps 8–11 finished the controller's walk off an edge, anisotropic filtering, per-submesh bounds, a fragment-less depth pipeline, `fdt fmt`, an editor grammar, saved profiles and panel state, and file watching. Step 12 re-qualified all of it on Windows and Linux, and fixed what that found. Step 13 closed it. The owner played the court on all three systems: "All go", "All green works", "All green".

---

## The long roadmap — M27 to M150

**Decided 2026-10-02 ([ADR-0060](adr/0060-a-150-milestone-roadmap.md)).** Foundry is planned as
**150 numbered engine milestones, M0 to M149, followed by M150, the certified release**. M0–M26 are done (with M16.5, which was inserted
between two of them), and the 124 below follow them, beginning with M27's design. M27 is done
(2026-10-18, tag `m27`), and so are M28 (2026-10-23, tag `m28`), M29 (2026-10-24, tag `m29`) and M30 (2026-10-27, tag `m30`).

**This is a gradual ascent, not a sprint.** The number says how far there is to go, not how
fast. Milestones are still units of work, not time; each still begins with a design document
the owner accepts, still ends in something that runs, and still stops between steps. Nothing
here is designed in advance: a line below is a title and an intent, and its design is written
when its turn comes, from the code as it then is.

**What the list is, and is not:**
- It is the order of intent. The owner may reorder it, by a dated note here.
- The total stays as it is: 150 engine milestones and M150. A milestone that proves too large is split, and the split is paid for
  by merging two small ones elsewhere, so the plan cannot grow quietly.
- It replaces "returns when a game asks" as the *schedule* for the items the design documents
  deferred (`3d.md` §11, `light.md` §14, `collision3d.md` §15, `animation3d.md` §14,
  `public3d.md` §14, `jobs-and-threading.md` §9, `networking.md` §11). Their triggers still
  decide the *shape*: each milestone names the sample that needs the feature and measures
  against the budget its trigger named.
- **Certified releases are the last line, M150** (the owner's decision, 2026-10-02). Signing
  and notarization are M150's, re-dated from ADR-0047's playable-3D gate by ADR-0060; no
  membership is bought earlier.
- **Not planned at all:** consoles, iOS, x86-64 macOS.

> **2026-10-17 — nothing a milestone takes on is deferred (CLAUDE.md §2, rule 17).** Every item
> the design documents set aside now names the milestone above that owns it: the "also" clauses
> in the intent column carry each one that was not already named. Items that belong to what
> M0–M26 already built are finished in M26 instead (`playable3d.md` §12, Steps 7–12): the
> controller's edge, anisotropic filtering, per-submesh bounds, a depth-only pipeline with no
> fragment shader, `fdt fmt` and an editor grammar, saved profiles and overlay panel state, file
> watching, GNOME's pacing and a Wayland pointer driven from outside. No milestone was added,
> so the total is unchanged.

### Phase 6 — A complete game toolkit (M27–M50)

> **2026-10-18, at M27's close:** M27 published the editor's background compile as
> `FoundryApi_v7` (`background.md` §14, item 1, accepted with the design). M48's table is
> therefore `FoundryApi_v8`, and M49's binding covers v6 to v8. M48's intent is otherwise
> unchanged.
>
> **2026-11-21, M45:** M45 published input, read-only, as `FoundryApi_v8` (ADR-0090). M48's
> table is therefore `FoundryApi_v9`, and M49's binding covers v6 to v9. M48 also gains M45's
> writes, each by grant. Earlier documents that call M48's table v8 mean this one.
>
> **2026-12-22, at M47's close:** M47 published saves as `FoundryApi_v9` (ADR-0104). M48's table
> is therefore `FoundryApi_v10`, and M49's binding covers v6 to v10. Earlier documents that call
> M48's table v8 or v9 mean this one.
>
> **2026-12-23, at M48's close:** `FoundryApi_v10` is frozen at 445 calls. Two things older designs had
> expected of it were never in its line, and now have owners: a mod registering an asset loader is M115's
> (`background.md` §6.1), and a mod's navigation mesh drawn for its author is M120's (`navigation.md` §10). Each
> comes with its milestone's own table.

What a real 3D game reaches for first. Ends in a second 3D sample that uses all of it.

| # | Milestone | Intent |
| --- | --- | --- |
| M27 | Background work | A task graph and background jobs over `core.Jobs`; assets load without stalling a frame; also the editor's background compile. **Done 2026-10-18, tag `m27`: [`background.md`](design/background.md), ADR-0061/0062.** A gallery of large textures loads on Metal and Windows/Vulkan with no frame over 16.67 ms; the editor draws and takes edits while it builds; `FoundryApi_v7` adds three job calls (264) |
| M28 | Runtime geometry | Meshes, materials and textures created at run time in `render3d`, beside compiled content. **Done 2026-10-23, tag `m28`: [`runtime-geometry.md`](design/runtime-geometry.md), ADR-0063.** `sandbox3d`'s generated corner — a walked patch, water rewritten every frame, a painted canvas, a 1M-vertex landmark built on the pool, a recoloured crate — holds its budgets on Metal and Windows/Vulkan, validation-clean; no ABI change, M48 publishes it |
| M29 | Particles I | A CPU particle system with content-defined emitters. **Done 2026-10-24, tag `m29`: [`particles.md`](design/particles.md), ADR-0064.** `sandbox3d`'s effects corner — a flipbook torch over lit smoke, bursting sparks, a 10,400-particle sorted fountain and a world-space trail — holds 2.0 ms at about 11,000 particles with one pinned state on Metal and Windows/Vulkan, validation-clean, and the `embers` content mod changes it; no ABI change, M48 publishes it |
| M30 | Audio II | Compressed audio and streamed music; the decoder is an ADR; also music sequencing: playlists, crossfades and stingers. **Done 2026-10-27, tag `m30`: [`music.md`](design/music.md), ADR-0065/0066.** Foundry's own Ogg Vorbis decoder, streamed voices decoded on the background pool, a sample clock with frame-exact scheduled starts and ramps, and `audio.Music` over playlist and stinger records. The court's soundtrack plays ten minutes with every start on its frame and no underrun on Metal and Windows/Vulkan, and the `nocturne` content mod changes it; no ABI change, M48 publishes it |
| M31 | Audio III | 3D spatialisation, mixer buses and effects; also a limiter and compressor, voice stealing by priority, loop points within a file, and seeking a sound by granule (a playlist resumed where it was left). **Done 2026-10-27, tag `m31`: [`mixing.md`](design/mixing.md), ADR-0067/0068.** Spatial voices placed on the game thread from one listener with attenuation records and game-supplied occlusion; a content-described bus tree with five engine effects, the lookahead limiter among them; voice stealing by priority; seeking by granule and loop regions; a playlist resumed where it was left. The court mixes through buses with spatial, occluded sounds and three sliders, clean for ten minutes on Metal and Windows/Vulkan, and `nocturne` changes its reverb and echo; no ABI change, M48 publishes it |
| M32 | Navigation I | Navigation meshes built from collision geometry. **Done 2026-10-29, tag `m32`: [`navigation.md`](design/navigation.md), ADR-0069.** A new L1 module `nav` on `core` alone builds meshes from copied collision triangles by the voxel method, reimplemented in Zig: rasterised, filtered, eroded by the agent, cut into watershed regions, traced, made convex polygons with links and a detail surface, and `locate`. `foundry:nav_mesh` is a recipe built at load from the merged store on the background pool. `sandbox3d` draws its mesh, cut by `plinth` and narrowed by `stout`, and the court builds the warden's and proves its islands; the pin and every mesh agree on Metal and Windows/Vulkan; no ABI change, M48 publishes it |
| M33 | Navigation II | Pathfinding, agents and avoidance; also off-mesh links (jumps, drops, ladders) and area types with their costs, as `foundry:nav_mesh` version 2, obstacles that cut a running mesh (the court's gate), and a navigation panel in the overlay. **Done 2026-10-31, tag `m33`: [`agents.md`](design/agents.md), ADR-0070.** `nav` gains A* over polygons with the funnel, and `nav.Crowd`, whose agents wish while the game moves the bodies, with ORCA and no RNG; a running obstacle is a source in a whole rebuild, and a rebuilt mesh reaches a tick only as a recorded input. `sandbox3d` runs a sixteen-pawn crowd round a crate that moves, and `marsh` changes its route with no code; the court's warden sees, chases over jump links and gives up, and the owner played it. Run on Metal and on Windows/Vulkan on the Arc A750 |
| M34 | Animation logic I | An engine animation component saved with a world, root motion and events; also an animation panel in the overlay; also the clip an agent plays on a link (M33). **Complete 2026-11-06, tag `m34`: [`animation-logic.md`](design/animation-logic.md), ADR-0071** |
| M35 | Animation logic II | State machines, layers, masks and additive poses; also clips of different lengths kept in step, a clip played backward, and a ladder's climb fitted to its height (M34). **Complete 2026-11-06, tag `m35`: [`animation-states.md`](design/animation-states.md), ADR-0072** |
| M36 | Animation logic III | Inverse kinematics: foot placement and look-at; also blend spaces, many clips mixed continuously by one or two parameters, on M35's sync groups (M35). **Complete 2026-11-09, tag `m36`: [`animation-ik.md`](design/animation-ik.md), ADR-0073/0074.** |
| M37 | Character and collision extras | Moving platforms, pushing, surface types, one-sided triangles, rotational sweeps, runtime scale, collision proxies; also a configurable up axis, and a model record that names its collision. **Complete 2026-11-09, tag `m37`: [`collision-extras.md`](design/collision-extras.md), ADR-0075/0076.** |
| M38 | Collision at scale | A broadphase, the tree baked into `.fcol`, hull assets, and a physics panel in the overlay; also specialised pair routines such as analytic capsule–triangle. **Complete 2026-11-11, tag `m38`: [`collision-scale.md`](design/collision-scale.md), ADR-0077/0078.** A balanced bounding-volume tree over bodies and mesh trees baked into `.fcol` v3 that find candidates and never decide an answer; hull faces and `foundry:collision_hull`; ray, sphere and capsule against a triangle in closed form; `physics3d.Report` and the overlay's physics panel; `sandbox3d`'s yard of 2,126 bodies on a baked 32,258-triangle hillside, on macOS/Metal and Windows/Vulkan with every pin and byte equal. |
| M39 | Shadows II | Cascaded shadow maps. **Complete 2026-11-14, tag `m39`: [`shadows-cascaded.md`](design/shadows-cascaded.md), ADR-0079.** |
| M40 | Shadows III | Point and spot shadows; translucent shadows; also a tile allocator for M39's shadow atlas, per-tile depth bias and contact-hardening penumbrae (`shadows-cascaded.md` §13). **Complete 2026-11-15, tag `m40`: [`shadows-local.md`](design/shadows-local.md), ADR-0080/0081.** Spot and point lights cast into tiles a per-frame buddy allocator grants from M39's atlas, a point as six widened face tiles; glass tints the light through a transmittance atlas; penumbrae harden at contact; `sandbox3d`'s room with every light casting and the court's beacons, on macOS/Metal and Windows/Vulkan with every pin and byte equal. |
| M41 | Environment | Sky, cubemaps and image-based lighting; an engine light record, glTF light import and tangent generation; also cubemaps and texture arrays in the RHI. **Done 2026-11-17, tag `m41`: [`environment.md`](design/environment.md), ADR-0083–0086.** |
| M42 | Tone and exposure | A second tone map, auto-exposure, bloom and colour grading; also these against M41's bright skies. **Done 2026-11-18, tag `m42`: [`tone.md`](design/tone.md), ADR-0092/0093.** |
| M43 | Text I | Scalable fonts loaded as content; also glyph pages as the renderer's first texture array (M41). **Done 2026-11-19, tag `m43`: [`text.md`](design/text.md), ADR-0094/0095.** |
| M44 | Game UI | Content-described layouts and a fuller game widget set over the existing kernel; also keyboard navigation and tab order, popups, tooltips, an overlay layer, multi-line editing, animation and transitions, and double-click; also M43's wrapping, alignment and signed-distance glyphs. **Done 2026-11-20, tag `m44`: [`game-ui.md`](design/game-ui.md), ADR-0096–0098.** |
| M45 | Input | Action maps, rebinding and gamepads; also raw input and normalised mouse motion, keyboard state published to the table, and audio device change and enumeration. **Done 2026-12-06, tag `m45`: [`input.md`](design/input.md), ADR-0087–0090.** Designed as M41's partner (ADR-0082) and finished alone (ADR-0091). A real-pad play on Linux and a headphone unplug mid-music wait for the owner's hardware and belong to M48. |
| M46 | Localization | String tables as content, plural rules and locale selection; also multi-line strings in `.fdt`; also fallback fonts, for a locale the base font cannot draw (M43); also string tables in layouts, a third form of a layout's `text` (M44). **Complete 2026-12-18 (tag `m46`): [`localization.md`](design/localization.md), ADR-0099–0101.** |
| M47 | Saves II | Saving component types registered by native mods; versioned migration; also script-defined components and saves, a mod's own storage, the package set and load order kept per save, settings migrations, and whether `f64` stays a field type. **Complete 2026-12-22 (tag `m47`): [`saves.md`](design/saves.md), ADR-0102–0104.** `.fsav` v2 carries the package set and each package's storage; components migrate by registered converters; a native mod's component is saved by its `offsetof` layout and a script's is a record component declared in content, published in `FoundryApi_v9` (293 calls); `f64` stays. sandbox3d's orbiter and the 2D sandbox's encounter survive a restart, and a save re-saves byte for byte on Metal and Windows/Vulkan |
| M48 | Public API v10 | **Complete 2026-12-23 (tag `m48`): [`public-api-v10.md`](design/public-api-v10.md), ADR-0105–0109.** 152 calls, 445 in all, under a policy of grants, limits and holds per mod; `tinker`, one C99 mod in sandbox3d, uses every group with every grant and with none, on Metal and Windows/Vulkan, and its save crosses between them byte for byte. Published what M27–M47 built, with a granted camera write, per-mod quotas and jobs for native mods; also pointer capture by grant, frame-callback drawing, `render3d_stats`, hull and mesh shapes and contacts for mod bodies, the zero-cone light relaxation, per-mod tables and policy, what a mod may learn about its host, and M30's music: the mixer's clock, scheduled starts, fades and `audio.Music`; also M31's mix: the listener, positions and occlusion, buses and their effects, priorities and start offsets; also M32's navigation: a mesh built from a recipe, and `locate`; also M33's paths, crowds, areas and `nav.Report`; also M34's animation: `foundry:animator` on mod entities, event subscription and skinned instances; also M35's machines, parameters and layers; also M36's blend spaces, feet and aim chains, placed on what the host's world answers through M25's queries; also M37's moving bodies and pushing, surfaces and one-sided faces in hits, shape sweeps, body scale and the world's up; also M38's hulls by content ID and `physics3d.Report`; also mod lights that cast shadows, and a light's source radius (`shadows-local.md` §15); also choosing the frame's environment and placing a model's lights through the table (M41); also choosing the frame's tone and reading its exposure through the table (M42); also scalable text by content ID (M43); also M44's layouts, navigation, layers, the new widgets, editing, wrapping, distance text and motion; also M45's writes, each by grant: enabling input contexts, writing bindings, pointer capture, rumble, and audio outputs and their names; also M45's hardware check, a chosen output unplugged mid-music (**dropped by the owner, 2026-12-22**); also M46's string tables, locales and the language choice through the table |
| M49 | 3D in Lua | **Complete 2026-12-25 (tag `m49`): [`lua-3d.md`](design/lua-3d.md), ADR-0110–0113.** Script binding 3 reaches 265 calls more, and every call of v10 is bound or has its reason; `gardener`, a mod in Lua alone, runs in sandbox3d on Metal and Windows/Vulkan, and `courier` plays over the network. The script host's binding over v6 to v10; also several script modules with imports, and Lua bindings for input, UI, collision, audio (M30's music among it) and networking; also string tables and formatted messages in Lua (M46); also the script host marking its caller, so that a script has a policy as a native mod does (M48) |
| M50 | The second 3D sample | **Complete 2026-12-29 (tag `m50`), closing Phase 6: [`second3d.md`](design/second3d.md), ADR-0114–0117.** `samples/belfry`, published as `v0.50.0-preview`. A game slice built only from the above, played by someone who did not build it; also a third-person body, a save game, the mod screen and profiles, and the sample published as a labelled pre-release; also a save's package set applied as a profile, and save slots, thumbnails and a save screen (M47); also the screen that asks the player for what a mod `wants` (M48) |

### Phase 7 — Dynamics and worlds (M51–M68)

Things that move by themselves, and worlds larger than a room. Ends in an open-world sample.

| # | Milestone | Intent |
| --- | --- | --- |
| M51 | Dynamics I | Rigid bodies and contacts; own solver or a library is an ADR (ADR-0051's trigger); also pair finding between bodies over M38's broadphase, and compounds of several shapes (M38); also whether the PC's tests are built on the Mac, from M50's times (`second3d.md` §15) |
| M52 | Dynamics II | Stacking, sleeping and continuous collision |
| M53 | Dynamics III | Joints and constraints |
| M54 | Dynamics IV | Ragdolls, joining `anim` and physics |
| M55 | Vehicles | Wheeled vehicles over the constraint solver; also Doppler shift from a source's velocity relative to the listener (M31); also deciding whether and how a session through the network authority is saved (M47) |
| M56 | 2D dynamics | Rigid bodies for `physics2d`, which is collision only today; also rotated colliders, one-way platforms and slopes, and whether trigger enter/exit stays in `physics2d` |
| M57 | Cloth and soft bodies | Simulated cloth and deformables |
| M58 | Destruction | Fracture and debris |
| M59 | Level of detail | Mesh LOD generation at import and selection at draw |
| M60 | Streaming | Scenes and assets loaded and unloaded around a point; also merging a save into a live world, and audio streamed from disk rather than from resident compressed bytes; also occlusion the engine computes from the world (portals and a ray budget) rather than the game's own ray (M31); also tiled navigation meshes, a baked mesh shipped as an asset, and tiles rebuilt around a point (M32); also rebuilding only the tiles around an obstacle and a spatial index for `locate` (M33), and uploads kept inside a frame's budget; also collision loaded in pieces, for a level past a quarter-million triangles (M38) |
| M61 | Large worlds | World partition, and coordinates beyond single precision's metre range |
| M62 | Terrain I | Heightfield rendering |
| M63 | Terrain II | Heightfield collision and layered terrain materials; also navigation meshes over heightfields (M32) |
| M64 | Foliage and instancing | A GPU-instanced draw path and scattering |
| M65 | Voxels I | An optional `voxel` module: chunk storage and meshing. Nothing else depends on it |
| M66 | Voxels II | A grid collision shape, chunk streaming and saving; also navigation meshes over voxel chunks (M32) |
| M67 | Voxels III | Voxel LOD, editing and a smooth-surface option |
| M68 | The open-world sample | Terrain, streaming, dynamics and voxels in one runnable world; also procedural world construction |

### Phase 8 — The renderer's upper tier (M69–M102)

Each step is measured against the forward renderer it changes (ADR-0052). Ends in a showcase with a performance baseline on every platform.

| # | Milestone | Intent |
| --- | --- | --- |
| M69 | Shading language I | One shading language for every backend; the choice is an ADR (ADR-0015 and ADR-0049's trigger) |
| M70 | Shading language II | The engine's shading models ported, with per-backend parity readbacks |
| M71 | Mod shaders | Mod-authored shaders and shading models, compiled at run time |
| M72 | Material graphs | Materials as a node graph in content; the editor for it is M109 |
| M73 | Render graph | Declared passes replace the fixed pass order; also bindless binding and GPU timestamps in the profiler, which time M39's and M40's shadow passes and explain the paced-interval spread on the Arc (`shadows-cascaded.md` Step 6, `shadows-local.md` §15) |
| M74 | Many lights | Clustered or forward+ shading; more than 16 lights |
| M75 | GPU compute | Compute in the RHI on every backend; also async compute and transfer queues, GPU mipmap generation and 3D textures, and M41's environment prefilter on the GPU (its trigger: a 512 cube over two seconds to load), and M42's luminance histogram in compute (its trigger: the measurement copy over 0.1 ms of GPU time at 4K on the PC) |
| M76 | GPU skinning | Skinning on the GPU, clip compression, and the M24 limits lifted; also more than one skin, four influences or 256 joints, and inverse-transpose normals |
| M77 | Animation formats | Morph targets, cubic-spline keys and animated rigid nodes |
| M78 | Particles II | GPU particles |
| M79 | Particles III | Ribbons, mesh particles and particle collision; also sub-emitters and events on death, and particles lit by the frame's lights, casting and receiving shadows (`shadows-local.md` §15) |
| M80 | Decals | Projected decals |
| M81 | Ambient occlusion | A depth prepass and screen-space ambient occlusion; also soft particles, faded against that depth, and screen-space contact shadows (`shadows-cascaded.md` §13), and M41's horizon and specular occlusion |
| M82 | Temporal anti-aliasing | Motion vectors and TAA; also MSAA beyond 1× and 4×, depth resolve and alpha-to-coverage; also a per-pixel rotation of the shadow penumbra's disc, whose noise the resolve hides (`shadows-local.md` §15) |
| M83 | Upscaling | Dynamic resolution and a permissively licensed upscaler |
| M84 | Lens effects | Depth of field and motion blur; also the lens effects M42's tone pass left out |
| M85 | Atmosphere | Volumetric fog and sky scattering; also a sun disc (M41), local exposure (M42), and a 3D texture kind for its fog, by its own ADR (M42) |
| M86 | Water | Water surfaces |
| M87 | Reflections | Reflection probes and screen-space reflections; also M41's cube arrays, parallax correction, multiple-scattering compensation and blended environments, and M42's tones blended by camera position with them |
| M88 | Baked lighting I | A lightmap baker |
| M89 | Baked lighting II | Light probes for moving objects (M41's environments light the static scene) |
| M90 | Global illumination I | Real-time diffuse global illumination |
| M91 | Global illumination II | Real-time specular, and its limits measured |
| M92 | Occlusion culling | Culling beyond the frustum |
| M93 | Texture compression | Block-compressed formats and texture streaming; also texture sharing between the 2D and 3D renderers, a repacking atlas, and memory suballocation |
| M94 | HDR output | HDR displays and wide colour; also a display transform after M42's curve, and a display table naming a space other than sRGB |
| M95 | Virtual geometry I | Meshlets and cluster culling |
| M96 | Virtual geometry II | Continuous detail over them |
| M97 | Ray tracing I | Acceleration structures in the RHI |
| M98 | Ray tracing II | Ray-traced shadows and reflections |
| M99 | Render thread | A pipelined frame and multi-threaded recording; also chunked draw submission, transient bind groups, adaptive frames in flight and thread QoS; also shadow caster caching, cascades updated on alternate frames, and one caster drawn into several tiles at once (`shadows-cascaded.md` §13); also local shadow tiles kept across frames and a wide spot's unseen faces skipped (`shadows-local.md` §15); also the OS's event pump moved off the game thread if a frame budget needs it, about 1 ms at p95 on the PC in a person's play (`input.md` §13, M45) |
| M100 | Parallel systems | Systems scheduled in parallel from declared access; also `before`/`after` constraints, per-system and worker timing, archetype storage and the destroy mask, log-sink contention, and hierarchy propagation over jobs with dirty tracking; also crowds over 256 agents on `core.Jobs` (M33); also `moveBody` finding the characters it touches through the broadphase rather than asking every one (M38) |
| M101 | Device recovery | Surviving a lost GPU device; also surface loss |
| M102 | The rendering showcase | Every feature above in one scene, with budgets recorded per platform |

### Phase 9 — Tools (M103–M124)

Every tool stays a client of the public API (I4). Ends with the whole product redesigned to look like one thing.

| # | Milestone | Intent |
| --- | --- | --- |
| M103 | Prefabs | Nested, overridable scenes as content; also a hierarchy authored in content, `@patch`/`@remove` and per-instance overrides, and an engine "draws this model" component, and one that carries a particle emitter on an entity; also changing one message of another package's string table by `@patch`, instead of replacing the table whole (M46) |
| M104 | Scene editor I | A 3D viewport, selection and gizmos; also docking, multiple windows, tables, a colour picker, plots and drag-and-drop; also editor-wide undo (M44) |
| M105 | Scene editor II | Placement, hierarchy editing and saving scenes; also a child index, and editing poses |
| M106 | Scene editor III | 2D scenes and tile maps; also the tile grid out of `render2d` into its own module, the 2D layer's depth type, and particles drawn by `render2d` |
| M107 | Play in editor | A host that runs the game from the editor; also pause and single-step, a world that owns its registry, and remote editor and debug transport |
| M108 | Schema designer | Schemas authored in the editor; also global ID rename, multi-file refactors, autosave and crash restoration, asset creation, and a person driving the editor through a whole package |
| M109 | Material editor | Editing M72's graphs |
| M110 | Particle editor | Editing emitters live; also a music and sound editor with preview, and editing buses, effects and attenuation with preview (M31) |
| M111 | Animation editor | Clip preview and state-machine editing |
| M112 | Sequencer | Timelines and cinematics |
| M113 | World tools | Terrain, foliage and voxel editing |
| M114 | UI editor | Laying out M44's game UI; also the editor's own words in string tables (M46) |
| M115 | Import breadth I | More model formats; each is a license and dependency decision; also stable names for generated meshes and textures; also asset loaders registered by native mods, through the table (M27, M48); also save slots, pictures, hands and a character's own up in the table and in Lua, unless a version before it has them (M50) |
| M116 | Import breadth II | More image formats, including HDR, and `foundry:environment`'s HDR `image` source (M41) |
| M117 | Video | Video playback |
| M118 | Visual scripting I | A node graph that compiles to the script host |
| M119 | Visual scripting II | Its editor and debugger |
| M120 | Script tooling | A Lua debugger and profiler; also a mod's navigation mesh drawn for its author, through the table (M32, M48) |
| M121 | Native reload | Unloading and hot-reloading native mods; also a changed mod selection applied live |
| M122 | The redesign | **The look of everything changes and no function does**: the editor, the overlay, the mod manager and the samples get one visual language, as themes and layout only; also text gamma, stem darkening and LCD antialiasing (M43); also multi-channel distance fields (M44); also a plain fill behind a layout's container, in place of a backing image (M48) |
| M123 | Package distribution | A package repository format, dependency fetching and an in-game mod browser; also a version solver, installing and updating mods from anywhere, automatic content download, and a runtime container if measured |
| M124 | Reference and gallery | Generated API reference and a gallery of runnable samples |

### Phase 10 — Reach (M125–M149)

More players, more languages, more machines. Ends in 1.0.

| # | Milestone | Intent |
| --- | --- | --- |
| M125 | Networking II | IPv6 and relays; also a network grant and an event queue for each mod, in a new table version (M49) |
| M126 | NAT traversal | Direct connections between players behind routers |
| M127 | Lobbies and accounts | Matchmaking and operator-hosted identity |
| M128 | Replication | An opt-in replication layer over channels; ADR-0044's authority is unchanged and the layer gets its own ADR |
| M129 | Prediction | Client prediction and rollback |
| M130 | Lockstep | Lockstep sessions over a bit-exact subset (ADR-0013's open question) |
| M131 | Large sessions | Interest management, resuming a participant and host migration |
| M132 | Voice | Voice chat; also audio capture |
| M133 | Second language I | A mainstream scripting language beside Lua; the choice is an ADR |
| M134 | Second language II | Its binding over the one public table, and its tooling |
| M135 | Direct3D 12 I | A third backend (this roadmap supersedes ADR-0033's "not planned") |
| M136 | Direct3D 12 II | Parity readbacks and every sample |
| M137 | Linux releases | A Linux release artifact; also NVIDIA, AMD, HiDPI, multi-monitor and KWin runs |
| M138 | Android I | Build, packaging and the app lifecycle; the build tooling is an ADR |
| M139 | Android II | Vulkan and touch input on a device; also a press that arrives already inside a UI control (M44) |
| M140 | Android III | A mobile rendering tier, measured on a device |
| M141 | Android IV | A sideloadable build with its assets |
| M142 | Web I | A WebGPU backend |
| M143 | Web II | The browser runtime: storage, audio and input |
| M144 | VR and XR | Head-mounted displays through OpenXR; also HRTF and binaural rendering with front–back cues, for a tracked head (M31); also UI depth-tested in the 3D world (M44) |
| M145 | Text II | Complex shaping, right-to-left text and input methods; also IME preedit; also CFF/CFF2, variable and colour fonts and ligatures (M43); also the samples' Polish read by somebody who speaks it (M50); also justified and bidirectional text, dictionary hyphenation and breaking without spaces (M44); also shaping, right-to-left and lines without spaces for string tables' languages (M46) |
| M146 | Accessibility | Screen-reader hooks, subtitles, colour-blind modes and full remapping; also reading the UI's focus list aloud (M44); also hold-or-toggle per action, chords, remapping unknown joysticks with mapping strings, wheels and flight sticks, gyro aiming, touchpads and light bars (M45); also speech, subtitle timing and audio per language (M46) |
| M147 | Services | Crash reporting, opt-in telemetry and store integration behind a host interface; also a crash dump of the log ring, and storefront signing; also date, time and currency formatting, compact numbers, secondary grouping and a locale's own percent pattern (M46); also cloud and platform saves (M47); also the date a save was made, as a player reads it (M50) |
| M148 | Hardening II | Fuzzing every format, performance regression gates, long soaks and a security review; also process isolation for scripts and native code, and anti-cheat claims |
| M149 | Foundry 1.0 | A complete game shipped by someone else on every supported platform, and the stability promise written down |

### The last milestone — M150

| | Milestone | Intent |
| --- | --- | --- |
| M150 | Certified releases | Developer ID signing and notarization verified on a genuinely clean recipient Mac, and Windows code signing: the first Foundry release published as verified. A Mac program built for the oldest macOS its bundle names, and run there (M50 Step 15: the bundle says 26.0, the program is built for the Mac it was built on) |
