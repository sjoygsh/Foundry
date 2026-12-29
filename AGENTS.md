# AGENTS.md — working on Foundry

For any coding agent working in this repository. It is an **entry point and an operating
manual**, not a second rulebook.

`CLAUDE.md` is the source of truth for what Foundry is, what it may never do, and how it is
architected. Everything in it binds you. This file exists because it does not tell you how to
build the thing, what breaks in this environment, or where the work currently stands — and an
agent that starts cold needs all three.

**If this file and `CLAUDE.md` ever disagree, `CLAUDE.md` wins, and the disagreement is a bug in
this file.** Fix it rather than following it.

---

## 1. Read these first, in this order

1. **`CLAUDE.md`** — the philosophy, the nine invariants (§3), the architecture (§4), the 16
   development rules (§2) and the non-negotiables (§10). Read all of it. It is not long and it
   is the whole point.
2. **`PROJECT_STATE.md`** — where the work actually stands. It changes every session; the top
   of the file is current. This is the only place that says what is done.
3. **`docs/ROADMAP.md`** — the milestones, if the current one is unclear.
4. **The design document for whatever you are about to build**, in `docs/design/`. Every
   subsystem has one and it was written *before* the code. If you are implementing something,
   its design doc is your specification, and its §-numbered sections are what commit messages
   and comments refer to.
5. **`docs/adr/`** — numbered decision records. Read the ones your work touches. §4.1 of
   `CLAUDE.md` is the index.

**Then inspect the actual code before assuming anything about it**, and summarize your
understanding back to the user before you start. That sequence is `CLAUDE.md` §0 and it is
there because agents reliably skip it.

## 2. Where the work stands

Read `PROJECT_STATE.md` for the real answer — this section goes stale and that one does not.

As of 2026-09-10: **M7 (modding) is complete, all seven steps.** `mod` discovers and
dependency-orders content packages; the installed C99/C++ header specifies the 135-call
`FoundryApi_v1`; `abi` validates and publishes the host's subsystems; and the native loader
runs package-local libraries through a refusal-safe lifecycle. `docs/modding/native-mods.md`
was written by building its C mod outside this repository and running its content, registered
component and system through an external proof host.

**M8 is complete, all eight steps (2026-09-12).** Read ADR-0028, ADR-0029 and
`docs/design/scripting.md`; §16 is the eight-step implementation order and every step is
marked done. Restricted Lua 5.5.1, ordinary package script assets, additive ABI v2 source
copying, binding 1's bounded content/world surface, the package lifecycle, candidate-VM
reload, the complete adversarial/determinism proof and the author guide are all in.
**A script package runs and can be edited while it runs**:
`samples/sandbox/content/scripts/encounter.lua` is registered as one system, driven by the
world's own fixed tick, and replaced in place when the file changes — its state and the
entities it owns carry across. `docs/modding/script-mods.md` was written by building a script
package outside this repository and was then rebuilt from its own listings to check it.

**M9 is complete, all eight steps (2026-09-13).** Read ADR-0031, ADR-0032 (which supersedes
ADR-0030) and `docs/design/distribution.md`; §14 is the implementation order and all eight
Resolutions record what implementation settled. Step 1: `engine/src/app/settings.zig` holds
the `settings.fset` envelope over `data`'s field-block layout, and `Os.replaceFileConfined` is
the confined temporary-then-rename write every later step goes through — a file this build does
not understand is preserved rather than replaced. Step 2: both samples resolve a window size
and a master volume from a built-in fallback, a `config` record in their own package, and the
player's file, in that order. **Two rules about when preferences are live, and both matter when
running the bar**: a headless run neither reads nor applies them, and a frame-budgeted run never
writes them — so `FOUNDRY_*_FRAMES` runs touch no settings file. Step 3: installed and user
package discoveries are combined before resolution, and the host-assigned base for each package
survives content/native/script loading and reload without entering either ABI. A headless sample
discovers ambient user mods only when an explicit `FOUNDRY_*_PACKAGES` selection asks for them.
Step 4: `zig build dist` stages a release of a sample from explicit inputs, through
`tools/distribution` — `release.zig` is the build-time description a game outside this
repository uses too, and `fstage` is the packager. **`dist` requires its configuration and will
not invent one**; the command is below. Step 5: a release carries `LICENSE`, `NOTICE` and a
`THIRD_PARTY_NOTICES.txt` generated from `THIRD_PARTY_LICENSES/`. **That directory's entries
are now parsed**, so their shape is load-bearing: a malformed one refuses the release rather
than shipping a gap. Step 6: `app.diagnostics` keeps a bounded session log under the
application's user-data `logs/`, with a marker saying whether the session closed. **A
frame-budgeted or headless run keeps nothing** — the same rule preferences follow — so
`FOUNDRY_*_DIAGNOSTICS=1` is how a scripted run exercises it at all. `zig build
diagnostics-stress` runs the unclean-exit cases in child processes. Step 7: `zig build dist`
now produces an ad-hoc-signed `.app`, matching dSYM and permission-preserving zip; the
separate `dist-developer-id` target is the only route that touches a private signing identity,
notarytool Keychain profile or network. Step 8: `docs/shipping/macos.md` and an outside build
prove exported-helper consumption, checksum-matched HTTP transfer, no-toolchain runtime,
cross-process preferences, relocated read-only user mods and failed-then-clean diagnostics.
Strict ad-hoc integrity passed and Gatekeeper rejection is expected. Actual Developer ID
signing, Apple notarization and a quarantine-preserving launch on a genuinely clean Mac remain
mandatory deferred work for the first public release; the current artifact does not claim it.

**M10 and M11 are complete (2026-09-13).** M10 added Foundry's marks and an
application-supplied release icon (ADR-0034). M11 fixed the carried correctness defects and
made the remaining entries explicit limitations; read ADR-0035 and
`docs/design/hardening.md`, whose nine steps and Resolutions are complete. The Metal-selected
test graph is part of the bar below. Both RHI backends now use completion-backed retirement;
rule 9 rejects use through dead handles and rule 11 enforces declared usage. `render2d`
replaces textures safely with frames in flight and shares the font texture for UI fills.
Only `SurfaceUnavailable` is skippable, and every opened frame is closed on failure. Captured
logs carry the engine's observed elapsed time, and ordinary file reads report the kind of the
same object they read. M11's final gate passed at **1,344 declared / 1,334 headless tests**,
ten Metal-only. **M12 is complete (2026-09-14).** Parallel work goes through an explicit
`core.Jobs` (ADR-0036, `docs/design/jobs-and-threading.md`): a chunk writes only its own data and
never allocates or calls the RHI, and every call site that splits work is tested under `serial`,
`reversed` and a real pool. `FOUNDRY_SANDBOX_WORKERS` and `FOUNDRY_ROOM_WORKERS` set a sample's
pool, `0` for none. M12 closed at **1,370 declared / 1,360 headless tests**.
**M13 is complete (2026-09-19), tagged `m13`.** ADR-0037/0038 are accepted; read
`docs/design/vulkan.md`. A Windows x64 Vulkan target is qualified and reached over SSH. Linux
x64 left M13 by ADR-0039, and M18 proved its desktop under X11 and Wayland (`docs/design/linux-desktop.md`).
Its headless and server use was proven in M16.5 (ADR-0046): on an x86_64 Ubuntu VM,
`./scripts/install-zig.sh` then `zig build test -Dplatform=null -Drhi=null` gives the Mac's
exact headless result. Rerun that there when `platform`'s transport, `net` or the headless loop
changes, and at each milestone close before M18. A 2 GB VM needs about 4 GB of swap to build. The Vulkan tools are pinned in §3 below, and `platform`
hands out native window payloads and opens system libraries safely. `rhi/backends/vulkan/`
creates a validated device, tracks submissions and allocates, copies and retires resources. It
creates checked SPIR-V shader modules, persistent descriptor sets, layouts and graphics
pipelines. It draws offscreen and presents to a real window through a FIFO swapchain, under
validation. Both samples run on it on Windows, each wearing a window icon it supplies, and
Windows is a runtime claim for the tested machine, with its limits in `vulkan.md`. The four
GLSL stages pass `glslangValidator`, `spirv-val` and Foundry's layout agreement tool before their
bytes can enter a target. The backend implements the whole RHI interface, so `-Drhi=vulkan`
builds the ordinary test and check graph and installs and runs the samples (§3). The native
Windows `zig build test` passes on the target, and native builds there use at most two jobs.
Mac cross-compilation never substitutes for runtime proof. **M14 is complete**: read
`docs/design/mod-management.md` and ADR-0040/0041. All nine steps are done. `app.ModSet` owns
discovery, resolution and record-level conflicts for both samples, and a player's duplicate
package is skipped rather than fatal. `app.profiles` keeps ordered profiles on disk, which the
mod set starts from, edits and applies. Step 3 added settings migrations and merged writes, and
both samples are on settings version 2 and profiles; their M9-era files, in `samples/*/testdata`,
convert. The samples have tests of their own now. Step 4 gave the UI kernel `image` and
`nine_slice` commands, naming images by opaque numbers the walker resolves, and a disabled
scope. Step 5 made themes content: `foundry:ui_theme`, resolved by `app.resolveUiTheme`, and
the room's card drawn from `room:ui.theme`. Step 6 made existing widgets skin-aware and added
tabs, selectable rows, reorder controls, icons and placed images without moving `ui` above L1.
Step 7 published it all as `FoundryApi_v3`: 28 calls after v2's, with changes refused unless
the host grants writes, and v1 and v2 unchanged. Step 8 built the room's mod screen (M) from
that table alone, in `samples/room/mods_screen.zig`. Step 9's exit proof passed in ReleaseSafe
builds driven by real input, on macOS and on Windows through Vulkan, and **M14 is complete**,
tagged `m14`. **M15 is complete**, tagged `m15`: read `docs/design/editor.md` and
ADR-0042/0043. Its nine steps cover public authoring and a standalone content-record editor
whose UI follows Unreal Engine 5's. Step 1 gave the parser opt-in source spans, with
`data/emit.zig` and `data/splice.zig` to write values back in place. Step 2 added
`engine/src/author/` — the one compiler `fpack` and the editor share, the dependency packages a
host grants, and bounded workspaces — and moved `fpack` onto it. Step 3 added revisioned typed
record commands, exact dependency overrides, incomplete drafts and bounded Undo/Redo. Step 4
added confined conflict-safe saves and explicit discard/refresh, stable bounded snapshots, and
fresh private build candidates retained behind generational handles; no ABI or preview was added.
Step 5 published the additive 47-call `FoundryApi_v4` authoring tail and moved `fpack` onto the
same service. Step 6 added `tools/editor`: an explicit-root host, ordinary editor content and
icon, a separately built header-only client that browses workspace/dependency/preview/schema/
asset/diagnostic state only through the public table, plus real-window, null-smoke and negative
import proofs. Step 7 turned that inspector into the editor: manifest and typed record forms,
list controls, the override action, commands with undo and redo, save reporting, in-window
confirmation and a revision indicator — over Step 5's calls, **adding none**. Step 8 authored a
content mod outside the repository through the window, consumed it in a relocated room, ran a
real C99 authoring client, and added Export to the editor over the call v4 already had; it
found four defects doing so, including a native loader that still offered only v1–v3. Its
Windows/Vulkan run followed on 2026-09-21: the same twenty workflow tests, the same
twenty-five-action null smoke frame for frame, and the same 489-action authoring plan on an
Intel Arc A750 through Vulkan 1.4, with the two saved `.fdt` files and the exported `.fpk`
byte-identical to the macOS/Metal run's. Step 9 closed the milestone. **M16 is complete
(2026-09-23, tag `m16`).** Read `docs/design/networking.md` and accepted ADR-0044/0045.
The owner requires public-internet multiplayer; the LAN-only proposal is withdrawn. The
accepted first architecture is one operator-hosted authority over TLS 1.3 mutual certificates,
up to four reference peers and no prediction. Step 1 pins and qualifies Mbed TLS 3.6.7 LTS,
adds L2 `net`, validates its limits and runtime channels, and freezes the pure bounded FNET
wire-v1 codec. `zig build tls-qualification` is its focused native provider proof; the ordinary
`test` and `check` graphs also carry it, including both cross targets. Step 2 adds
`platform.Transport` (`engine/src/platform/transport.zig`): nonblocking listeners and
connections carrying mutually authenticated TLS 1.3, over the OS's sockets — called from
`transport/socket.c`, because Zig 0.16's `std.Io.net` blocks — or a deterministic `.memory`
carrier that fragments, stalls, resets and corrupts on command. A peer certificate must name its
role in extendedKeyUsage and a client pins the server's key. `zig build transport-test` is its
focused proof, real loopback included, and is part of `zig build test`. Step 3 adds
`net.Service` (`engine/src/net/service.zig`): sessions only by host grant, an allowlist mapping
client keys to principals, compatibility refused by category and first difference, bounded
pre-authentication work, four deadlines, per-peer pump budgets and reserved events. A live
stream now fails when its peer's certificate expires. `zig build net-session-test` is its
focused proof and is part of `zig build test`. Step 4 adds delivery to the same service: one
baseline per peer, activation only by acknowledging it, commands admitted by `admitBatch` in
participant and command-number order, and complete state that replaces unsent state; its proofs
are in the same file and step. Step 5 publishes all of it as `FoundryApi_v5`, 22 additive calls
in `engine/src/abi/calls_net.zig` over a service and a list of published grants the host binds to
its `abi.Host`. `zig build abi-net-test` drives a real service through the table alone. Step 6
connects the sandbox: `samples/sandbox/connected.zig` is the host (launch modes, the operator's
credential file, the service, pumping, pacing), and `samples/sandbox/markers/` is the consumer,
granted only the header like the editor's client. `zig build markers-boundary` is in `test`.
`zig build sandbox-net-proof -Dplatform=null -Drhi=null` runs separate headless processes over
loopback, first the markers and then M49's Lua `courier` (`--script`). It is not in `test`: run
it when networking, the sandbox or its content changes.
`-- --provision <dir>` writes disposable test credentials for a windowed run by hand. Step 7 adds
`zig build sandbox-net-matrix` (in `test`): the consumer against hostile, broken and slow peers,
and a byte-exact replay of a session's admitted inputs. `zig build sandbox-net-proof
-Dplatform=null -Drhi=null -- --envelope 600` runs §10's controlled envelope for ten minutes
through a shaping relay. Run it when networking's timing could have changed, not every commit.
Step 8 ran it over the public internet from a cloud VM. `docs/modding/networking.md` is how an
operator provisions credentials and deploys a server, and holds an external C99 consumer's
whole source. A public listener, a firewall change, real credentials and any infrastructure
still need the owner's explicit yes at the time. The Vulkan checks need the SDK's `bin` on
`PATH`. The bar below is current. M13's Step 9 added the checks Vulkan and release work need,
and M14 added an optimized Windows check to them.

**M17 (ADR-0047)** publishes unsigned GitHub pre-releases. `zig build dist` stages Windows
natively there with `-Drhi=vulkan` (`docs/shipping/windows.md`). Before each release, the
Windows zip is run on a machine with no Foundry, Zig or Vulkan SDK present, and the macOS zip in
a fresh macOS VM (UTM, from Apple's restore image); the owner's PC was
wiped for exactly that on 2026-09-23. **Windows development there now needs the pinned Zig and
SDK reinstalled** (§3's hashes; the Zig 0.16.0 Windows zip is SHA-256
`68659eb5f1e4eb1437a722f1dd889c5a322c9954607f5edcf337bc3684a75a7e`). No signing membership
is bought before a fully playable 3D game.

## 3. Building and verifying

The pinned toolchain is **Zig 0.16.0**, and it is not on `PATH`:

```sh
export PATH="$HOME/.local/zig/0.16.0:$PATH"
```

`.toolchain/bin/zig` is a repo-local convenience copy of the same thing. It is gitignored and
must stay that way — it is about 400 MB. The canonical install is the versioned path above
(ADR-0014).

**Never track Zig master or nightly, and never upgrade the pinned toolchain during a
milestone.** (`CLAUDE.md` §10.)

### The bar, before anything is committed

Every one of these, every time. Not a subset.

```sh
zig fmt --check engine tools samples build.zig
zig build test
zig build check
zig build check -Drhi=metal
zig build check -Dtarget=x86_64-linux-gnu   -Dplatform=null -Drhi=null
zig build check -Dtarget=x86_64-windows-gnu -Dplatform=null -Drhi=null
FOUNDRY_SANDBOX_FRAMES=30 zig build run  -Dplatform=null -Drhi=null
FOUNDRY_ROOM_FRAMES=30    zig build room -Dplatform=null -Drhi=null
FOUNDRY_SANDBOX3D_FRAMES=30 zig build sandbox3d -Dplatform=null -Drhi=null
FOUNDRY_COURT_FRAMES=30 zig build court -Dplatform=null -Drhi=null
FOUNDRY_BELFRY_FRAMES=30 zig build belfry -Dplatform=null -Drhi=null
python3 scripts/m50/make_tower.py --check
zig build fdt-check
```

`fdt-check` (M26) keeps every `.fdt` in `data.format`'s canonical layout; `zig build fpack -- fmt
<path>` puts a file there. It changes whitespace only, and refuses a file it cannot keep exactly.

`check` compiles everything without running it, including the cross-compiled targets where
padding and ABI assumptions differ from macOS. `-Drhi=metal` is the macOS configuration's whole
graph, test binaries included — the Metal executables building is not the same evidence: a test
binary under that flag stayed uncompilable for several milestones while every executable built
(`hardening.md` §4). The two samples are the milestone's runnable
result (`CLAUDE.md` §2) — a change that builds and leaves the sandbox broken is not done.

When the ABI surface changed, also compile a C mod against the *installed* header, because the
Zig tests cannot see what a C author cannot express. `engine/tests/fixtures/author_client.c`
is one such consumer, kept for this: it calls every v4 authoring entry point and nothing else.
`engine/tests/fixtures/net_client.c` does the same for the 22 v5 networking entry points.
`engine/tests/fixtures/render3d_client.c` constructs the v6 values and calls all 28 public 3D
entries and, since M25 Step 3, runs as a native mod in the integration graph. That in-tree
proof is not the later out-of-repository guide consumer. `engine/tests/fixtures/author_job_mod.c`
calls the three v7 background-job entries and runs as a native mod in the integration graph
(M27 Step 7). `engine/tests/fixtures/saves_client.c` calls the eighteen v9 save entries and every
refusal, and its converters run inside real loads in the integration graph (M47 Steps 4–5).
`engine/tests/fixtures/policy_client.c` calls the v10 policy and host entries and their refusals
(M48 Step 1), `job_client.c` its jobs and asset requests (Step 2), `frame_client.c` its frame callback (Step 3), `geometry_client.c` its runtime geometry (Step 4), `effects_client.c` its lights, look and particles (Step 5), `bodies_client.c` its bodies (Step 6), `nav_client.c` its navigation (Step 7), `animator_client.c` its animation (Step 8), `sound_client.c` its sound (Step 9), `words_client.c` its words and panels (Step 10), `controls_client.c` its controls and outputs (Step 11), and `hostile_v10_mod.c` everything a mod must not do, against a host that lends everything (Step 12). When the header or a page in `docs/modding/` changes, install to a scratch prefix and run `python3 scripts/m49/guides.py --prefix <prefix> --out <empty directory>`: it compiles every C example there and every package, and runs every Lua example in a real VM (`zig build script-guides`). A Lua example that is not a named file says where it belongs in a comment above it. `zig build abi-v10-test` runs v10's behaviour tests on their own; **run it with `-Drhi=metal` too**, since its readbacks check nothing on the null device.
Compile the affected consumer as both C99 and C++17 on all three targets. `zig build abi-public3d-proof` runs the two native fixtures
and the three 10,000-call sweeps on their own (also covered by `zig build test`).

```sh
zig build                                    # installs zig-out/include/foundry.h
C=engine/tests/fixtures/author_client.c      # or net_client.c, render3d_client.c, author_job_mod.c, your mod.c
zig cc  -std=c99 -pedantic -Wall -Wextra -Werror -Izig-out/include -c $C -o /dev/null
zig cc  --target=x86_64-linux-gnu   -std=c99 -pedantic -Werror -Izig-out/include -c $C -o /dev/null
zig cc  --target=x86_64-windows-gnu -std=c99 -pedantic -Werror -Izig-out/include -c $C -o /dev/null
zig c++ -x c++ -std=c++17 -Wall -Wextra -Werror -Izig-out/include -c $C -o /dev/null
zig c++ --target=x86_64-linux-gnu -x c++ -std=c++17 -Wall -Wextra -Werror -Izig-out/include -c $C -o /dev/null
zig c++ --target=x86_64-windows-gnu -x c++ -std=c++17 -Wall -Wextra -Werror -Izig-out/include -c $C -o /dev/null
```

This is not ceremony. M7's step 4 found three defects this way and none of them by any other
route: a type a C mod had no way to construct, a header that did not compile as C++ at all,
and an agreement that stopped firing.

When the editor's client, host or content changed, also drive it. The workflow tests are in
`zig build test`; the other two are application proofs and are not, and the windowed one is
the only thing that shows text entry, DPI and clipping actually working (`editor.md` §12):

```sh
zig build editor-workflow                              # deterministic input, no window
zig build editor-smoke -Dplatform=null -Drhi=null      # the scripted walk, headless
zig build editor -Drhi=metal -- --source <pkg> --output <work> --script --frames 240
```

**Point `--source` at a throwaway package outside the repository.** The walk writes nothing,
but the editor is granted edit, save and build authority over whatever it is given.

`--script` replays the generic walk, which names no schema, record or field. `--plan <file>`
replays an action list instead, which is how an *authoring* run is driven — one action a line,
`click`/`enter`/`write`/`key`/`idle`, described in `docs/modding/editor.md`. Keep a plan beside
the package it edits: the names in it are that package's, and the editor knows none of them.
`--export <file.fpk>` is what hands the build to a directory; without it the Export button has
no destination and stays disabled.

When a sample's content, a package's asset kinds or a release description changed, also stage
both releases (*Staging a release*, below). M13 Step 8 gave the samples an asset kind of their
own, and `dist` refused it until the release declared the file; nothing in the bar noticed.

When Vulkan code, shaders or the platform's native window changed, also run the Vulkan checks
on a host with the SDK tools on `PATH`, and the native commands on the Windows target
(*Vulkan work*, below):

```sh
zig build vulkan-check -Drhi=vulkan -Dtarget=x86_64-windows-gnu
zig build vulkan-check -Drhi=vulkan -Dtarget=x86_64-linux-gnu
zig build check        -Drhi=vulkan -Dtarget=x86_64-windows-gnu
zig build check        -Drhi=vulkan -Dtarget=x86_64-linux-gnu
zig build check        -Drhi=vulkan -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSafe
```

The last line is there because a Windows release is optimized, and until M14 no optimized
Windows build had been compiled. The first one failed in translated MinGW headers, which a Debug
check cannot see (`vulkan.md`, the M14 note at its end). Run it also when an `@cImport` changes.

### Vulkan work (M13)

Null and Metal builds need none of this; install it only on a host doing Vulkan work
(ADR-0038). **LunarG Vulkan SDK 1.4.357.0**, core component only, at a versioned root, from
`https://sdk.lunarg.com/sdk/download/1.4.357.0/<windows|mac|linux>/<archive>`. Verify the
archive against its recorded SHA-256 before installing:

| Host | Archive | SHA-256 |
| --- | --- | --- |
| Windows x64 | `vulkansdk-windows-X64-1.4.357.0.exe` | `81f474711e9042f4cd22b31b2f7a8870db2e428b21586fb43dd80150be97310d` |
| macOS, host tools only | `vulkansdk-macos-1.4.357.0.zip` | `539433589c83522e6f31b1c7b418a4167e21597a4a361ab119e1dc0760cf3865` |
| Linux x64 (qualified in M18) | `vulkansdk-linux-x86_64-1.4.357.0.tar.xz` | `0f09bf6a0625e346bf004be70b92907e934a4c76606b323441b2baf3a5a0e66d` |

```sh
# macOS, from the unzipped archive; nothing is placed in /usr/local
vulkansdk-macOS-1.4.357.0.app/Contents/MacOS/vulkansdk-macOS-1.4.357.0 \
  --root "$HOME/VulkanSDK/1.4.357.0" --accept-licenses --default-answer \
  --confirm-command install com.lunarg.vulkan.core
export PATH="$HOME/VulkanSDK/1.4.357.0/macOS/bin:$PATH"
```

```powershell
# Windows, elevated. It also registers the SDK's explicit layers, adds its Bin to the system
# PATH and updates the system Vulkan runtime.
.\vulkansdk-windows-X64-1.4.357.0.exe --root C:\VulkanSDK\1.4.357.0 --accept-licenses `
  --default-answer --confirm-command install com.lunarg.vulkan.core
```

Both hosts then have `glslangValidator` 16.4.0 and `spirv-val` from SPIRV-Tools v2026.3, and
they produce byte-identical SPIR-V from the same source. Always name the target environment:

```sh
glslangValidator -V --target-env vulkan1.3 -S frag -o stage.frag.spv stage.frag
spirv-val --target-env vulkan1.3 stage.frag.spv
```

On Windows the SDK's `vulkaninfo` is `vulkaninfoSDK.exe`. Implicit layers other software
installs — overlays, capture hooks — are not part of the evidence: set
`VK_LOADER_LAYERS_DISABLE=~implicit~` for a qualifying run. **An elevated process ignores it.**
An administrator's SSH session on Windows runs at high integrity. There the loader ignores
`VK_LOADER_LAYERS_DISABLE` and every layer-path variable (`VK_ADD_LAYER_PATH` among them), and
says so only under `VK_LOADER_DEBUG=all`. So over SSH, also set each installed implicit layer's
own `disable_environment` variable from its manifest, and confirm with `VK_LOADER_DEBUG=layer`
that no implicit layer is inserted. A desktop-session run started by a scheduled task runs at
normal integrity and honours the filter. Vulkan-Headers come only from the
lazy `build.zig.zon` pin, never from a system or SDK include directory.

**Zig on Windows** has no install script; `install-zig.sh` is POSIX-only. Use the official
archive with the same versioned layout, never a package manager (ADR-0014):
`https://ziglang.org/download/0.16.0/zig-x86_64-windows-0.16.0.zip`, SHA-256
`68659eb5f1e4eb1437a722f1dd889c5a322c9954607f5edcf337bc3684a75a7e`, extracted to
`%USERPROFILE%\.local\zig\0.16.0`.

**RenderDoc 1.46** inspects a captured frame. Use the portable
`https://renderdoc.org/stable/1.46/RenderDoc_1.46_64.zip`, SHA-256
`9ca4d09ecaba2cc791168660d6fc2a7e3d70fe67146e87ec05c5f8dea70772f7`, unpacked to
`%USERPROFILE%\tools\RenderDoc_1.46_64`. Do not register its layer. For a normal-integrity process,
name the folder with `VK_ADD_LAYER_PATH` and enable `VK_LAYER_RENDERDOC_Capture` with
`VK_INSTANCE_LAYERS`; elevated, neither variable is honoured. For an unattended capture,
`qrenderdoc.exe --python <script>` runs the script before the UI opens. The script can launch the
sample with `ExecuteAndInject`, capture through target control, replay, and exit with
`os._exit`. With a fresh configuration, qrenderdoc first opens an "Analytics" question and waits
on it, invisibly over SSH, so close that window when it appears.

`zig build native-window-test` opens real native windows through SDL3 and is not part of the
bar, because it needs a desktop session. On a Windows target reached over SSH, start it inside
the logged-in session — a scheduled task with an interactive logon — never an RDP session.

Two more SDL3 desktop tests sit beside it, outside the bar and compiled by `check` (M45). Run
them when the SDL3 backend's input or audio changes. `zig build gamepad-test` drives SDL's
virtual pads and skips if a physical pad is attached. `zig build audio-output-test` moves a
silent device to each listed output and back to the default. It checks the handle, `AudioInfo`
and the callback's count across every move, and prints counts but never an output's name. A loss
needs a person to unplug something, so the null backend's script proves that headless.

**The Vulkan backend's tests** need a Vulkan driver and the SDK's validation layer, so they run on
the target and not in the bar. `-Drhi=vulkan` builds the ordinary test and check graph against the
Vulkan backend, plus three steps of its own, and since M13 Step 8 it installs and runs both
samples. It needs the SDL3 platform; `-Dplatform=null` is refused at configure time:

```sh
zig build vulkan-test        -Drhi=vulkan                             # on Windows (Linux: M18)
zig build vulkan-window-test -Drhi=vulkan                             # in a desktop session
zig build test               -Drhi=vulkan                             # the whole graph, on the target
zig build install            -Drhi=vulkan --prefix <dir>              # the samples, on the target
zig build vulkan-check       -Drhi=vulkan -Dtarget=x86_64-windows-gnu # any host; compile only
zig build check              -Drhi=vulkan -Dtarget=x86_64-linux-gnu   # any host; compile only
```

Content compiles only for a native install, so build the samples on the target itself. A sample
run is evidence when it starts from a copy of that prefix moved elsewhere, with Zig and the SDK off
`PATH` and `APPDATA` (or `HOME`) pointed at a scratch root. Enable validation for it through the
loader (`VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation`, with the layer's `LOG_FILENAME`,
`REPORT_FLAGS=error,warn,info` and `VALIDATE_SYNC=true` settings), because the samples do not
require it themselves; and once with `VK_LOADER_LAYERS_DISABLE=~all~`, to show nothing from the
SDK is needed. On Windows, run them in the desktop session like `vulkan-window-test`. Find a
sample's window by its title as well as its process, since the process can own other visible
windows. A minimised window's frames are skipped, paced only by the samples' one-step sleep, so
bound a run that minimises by closing the window, not by a frame count.

The backend tests require validation and fail, never skip, without it. Since M20 Step 7 so does
every `-Drhi=vulkan` test binary: `Device.init` requires validation when `builtin.is_test`, so a
renderer test that provokes a message fails like a backend test. Set
`VK_LOADER_LAYERS_DISABLE=~implicit~` for them as for any qualifying run. Their surface test opens
an SDL window; started over SSH on Windows, that window stays in the SSH session and never reaches
the desktop. `vulkan-window-test` presents to real windows, minimises and restores them, so on a
Windows target start it like `native-window-test`: a scheduled task with an interactive logon.

**On a Linux target** (M18, `scripts/m18/RUNBOOK.md`): the same commands, natively. The SDK is
the tarball above, unpacked to `~/VulkanSDK/1.4.357.0`, with `x86_64/bin` on `PATH` and its
`share/vulkan/explicit_layer.d` named by `VK_ADD_LAYER_PATH`. Uninstall the distribution's
`vulkan-validationlayers`, so that the loader cannot pick up a second copy. Four things there are
not obvious:
- **SDL tries Wayland first.** It connects to `wayland-0` unless `XDG_SESSION_TYPE` names another
  kind of session. So an X11 run gives the variable a real X11 login has
  (`XDG_SESSION_TYPE=x11`), or it lands on the desktop's compositor even with `DISPLAY` set.
- **A Wayland compositor that is not on screen sends no frame callbacks.** Swapchains presenting to
  it then wait. Run Wayland window tests on the desktop that holds the display, or on a headless
  sway.
- **The window tests there ask for Wayland's icon refusal.** GNOME and sway refuse
  `setWindowIcon` (`WindowIconRefused`), and `native-window-test` accepts that only under Wayland.
- **RenderDoc's shipped layer manifest names the directory it was built in.** Point a scratch copy
  at the unpacked `lib/librenderdoc.so` and name that copy's directory with `VK_ADD_LAYER_PATH`
  (`scripts/m18/capture.sh`).

### The Vorbis reference (M30)

`asset`'s Vorbis fixtures and the samples' music are written by the reference libvorbis
(ADR-0065, `docs/design/music.md` §3.5). It is a developer tool, never part of the build, and
nothing of it ships or links. `scripts/m30/reference.py` fetches the two release tarballs
into a scratch directory, checks them against these hashes, and builds
`scripts/m30/reference/vorbis_ref.c` against them with `zig cc`:

| Tarball | SHA-256 |
| --- | --- |
| `https://downloads.xiph.org/releases/ogg/libogg-1.3.5.tar.gz` | `0eb4b4b9420a0f51db142ba3f9c64b333f826532dc0f48c6410ae51f4799b664` |
| `https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.gz` | `0e982409a9c3fc82ee06e08205b1355e5c6aa4c36bca58146ef399621b0ce5ab` |

```sh
python3 -I scripts/m30/make_fixtures.py <scratch-dir>     # rewrites engine/src/asset/testdata/vorbis/
python3 -I scripts/m30/make_court_music.py <scratch-dir>  # rewrites the court's and nocturne's music
```

The same inputs give the same bytes, so a rerun that changes a fixture means the tool or the
script changed.

Three of M30's measurements and one of M31's mean something only optimized, so the Debug bar
skips three and shrinks the fourth. Run them when the decoder, the mixer, its buses and
effects, or the background pool changes:
- `zig build asset-test -Doptimize=ReleaseSafe` prints the decoder's speed and runs all
  2,000 flips;
- `zig build integration-test -Doptimize=ReleaseSafe` prints the stream margin, the mixing
  speed of the court-shaped load (at least 20× real time on the Arc PC's i3; 39× there and
  about 100× on the M5 at M31), and, with a real audio backend, command delivery. It passes
  on the Mac too since 2026-10-28, when `render2d`'s sRGB curve became a compile-time table.

M32's build times also mean something only optimized, and the Debug bar skips both real-level
tests. Run them when `nav`, either sample's navigation glue or its level changes:
- `zig build nav-test sandbox3d-test court-test -Doptimize=ReleaseSafe` prints the stand-in
  scenes' build times and each sample's real level, single-threaded: the court's warden mesh
  in at most 50 ms on the M5 and 150 ms on the Arc PC's i3 (5.66 ms and 14.36 ms at M32), and
  `sandbox3d`'s in no more. `nav-test` also asserts the course pin in every mode.

M33's costs mean something only optimized too, and the same command prints them. `nav-test` gives
a path and `locate` over `yard`, and a 32-agent crowd step; `court-test` gives a path over the
court and a whole chase tick. The tests assert the M5's budgets, 50 µs for a path and 1 ms for the
crowd step, and the i3's are three times those (3.4–5.2 µs and 0.026 ms there at M33). `nav-test`
also asserts the crowd pin in every mode.

M34's to M38's costs are read inside the paced frame loop of a ReleaseSafe install, not in a test.
Run them when `anim`, `scene.animation`, `asset.Rigs`, a machine or either sample's figures change:
- `zig build sandbox3d-tinker-test` runs M48's `tinker` alone: its replay under every order its
  background work may end in, its save, and its runs without grants, under low limits and beside the
  orbiter. To run it: `FOUNDRY_SANDBOX3D_PACKAGES=tinker:content FOUNDRY_SANDBOX3D_NATIVE=tinker:content
  FOUNDRY_SANDBOX3D_GRANTS=tinker:content=all bin/sandbox3d`. `_LIMITS=tinker:content=instances:2` lowers
  a limit, and the report prints its spans against `public-api-v10.md` §14.3's budgets.
  `FOUNDRY_SANDBOX3D_OVERLAY=0` switches off the 2D pass, and with it every mod's turn in the frame.
- `zig build sandbox3d-gardener-test` runs M49's `gardener`, a mod in Lua, the same way, and edits its files as
  it runs. `python3 scripts/m49/runs.py --install <prefix> --output <empty directory> --window` makes its ten
  runs from a ReleaseSafe Metal install and fails one over `lua-3d.md` §13's budgets; without `--window` the install is a null one.
- `FOUNDRY_SANDBOX3D_ANIMATORS=32 FOUNDRY_SANDBOX3D_FRAMES=900 bin/sandbox3d` prints the pacer's
  `animation`, its `render.skin`, and `animation.animators`, 32 animators each on the pacer's
  two-layer machine, advanced with no pose. Their budgets are 0.10, 0.25 and 0.10 ms p95. At M35
  they read 0.016–0.020, 0.102–0.123 and 0.17–0.23 ms on the M5, the last over its budget and
  M100's (ADR-0071), and 0.003–0.005, 0.060–0.067 and 0.039–0.065 ms on the i3. Since M36 the
  same run prints `animation.strafer`, the strafer's advance, evaluate, two rays, feet, gaze and
  skin matrices, against 0.10 ms: 0.062–0.066 ms on the M5 and 0.045–0.075 ms on the i3, where the
  32 animators then read 0.047–0.087 ms.
- `FOUNDRY_COURT_PLAY=win bin/court` prints the court's `character`, its whole tick, and the
  warden's `render.skin`, each against 0.25 ms. At M35 `win` reads 0.131 and 0.071–0.083 ms on the
  M5, and 0.140–0.195 and 0.053–0.181 ms on the i3. The i3's short `caught` and `fell` runs read
  0.154–0.321 ms for the tick, over the line in two runs of five. At M36, with the warden's blend,
  two rays, feet and gaze, the staged court reads 0.193–0.233 ms on the M5, and 0.094–0.132 ms on
  the i3 but 0.287 ms for its short `caught`. That is M100's, as M35's was.
- `FOUNDRY_SANDBOX3D_WALK=tour` replays the player, the walker and the pacer across three saves
  (mid-stride, mid-turn and M34's version 1 save), and prints their pins. A windowed tour needs
  `FOUNDRY_SANDBOX3D_FRAMES` of at least 2,400, since the walker's proof is 2,100 ticks.
  `FOUNDRY_SANDBOX3D_KEYS=k@60` drops the crate on the pacer's square, and the log says where it
  is blocked and turns. `anim-test`, `rigs-test`,
  `scene-test` and `court-test`, whose four script digests leave out the warden's pose, hold the
  rest.
- **M37's collision costs.** Run them when `physics3d`'s controller, sweeps or collision loading
  change.
  - The tour now ends with the corner's six stages and their replay, `e2992f93e5323345` since
    M38 Step 5 (`832fe43a3a82db13` before it). It
    prints `character:`, the player's move carried and pushing, and `door:`, one `shapeSweep` a
    tick, against 0.25 and 0.05 ms. They read 0.231 and 0.014 ms on the M5, and 0.090–0.114 and
    0.008 ms on the i3.
  - `FOUNDRY_SANDBOX3D_WALK=tilted` reruns both tours in a world turned 0.7 rad. Every tick must
    match upright within 5 mm, and the worst was 0.1 mm.
  - The court prints `collision: addMesh of the level` at load, against 5 ms: 0.05–0.06 ms on the
    M5 and 0.15–0.17 ms on the i3.
  - The court also prints `footsteps:`, its footsteps by surface and by the sound set. Its tick read
    0.153–0.176 ms on the M5, 0.125–0.215 ms on the i3, and 0.250–0.273 ms for the i3's short
    `caught`. That last reading is M100's.
- **M38's collision at scale.** Run them when the broadphase, a mesh's tree, hulls, the
  closed-form pairs or `.fcol`/`.fhul` change.
  - The tour ends with the yard's stage at (70, 0, 0) and its replay, `1052a9ae891b0d27`. Since
    M38 Step 5 the player's pin is `b85b52c97d259db4` (`cb99ccfcf2b6d6c3` before it). The run
    prints `yard:`, the player's move among 2,126 bodies and the 64 posts' `moveBody` together,
    against 0.25 and 0.10 ms, and `collision: addMesh of the hillside`, its 32,258 triangles with
    the baked tree, against 5 ms. On the M5 they read 0.215, 0.154 (over, M100's) and 1.03 ms
    (63 ms built); on the i3 0.111–0.150, 0.070–0.082 and 2.1–2.6 ms (172–183 ms built).
  - `tilted` also turns the yard, and holds it to 15 mm a tick and 2 mm at the end, since a
    snap or fall on a slope can split by a tick. Both machines read 0.01017 and 0.00106 m.
  - `zig build sandbox3d-yard-test` runs the yard's three tests alone. `physics3d-test` takes
    about 20 s in Debug, for the broadphase's equivalence rounds.
  - `scripts/m38/make_yard.py` writes the hillside and the boulder; it writes the same bytes on
    every run. The court's four digests since Step 5 are `win` `4cea12a2d26686ba`, `caught`
    `448a83a95a46f1af`, `fell` `489ec244f5946487` and the soundtrack `38ee55e6ad5b65da`; its tick
    read 0.127–0.168 ms on the M5 and 0.080–0.189 ms on the i3.
- **M39's cascaded shadows.** Run them when the shadow pass, the atlas, the lit lookup or the
  frame uniform changes.
  - The shadow readbacks run only under `zig build test -Drhi=metal` (and `-Drhi=vulkan` on the
    PC). The null backend skips them, so a renderer change runs Metal's suite as well.
  - `sandbox3d --shadow-cascades=1|2|3|4` and `--shadow-tint`, with H toggling the tint. The exit
    report prints each cascade's range, texel and draws. At the default 16:9 window the texels are
    0.58, 1.29, 2.80 and 8.52 cm.
  - The yard's budget is the frame's work over the last 240 frames, from 900 frames with
    `FOUNDRY_SANDBOX3D_KEYS=y@120`. At four cascades, p95 2.17 ms on the M5 and 1.12 ms on the
    i3, against 16.67 ms. `render.world` costs about 0.1 ms more than with one map. The paced
    interval's p95 sits near 17.1–17.4 ms from vsync jitter, which is M73's to time.
  - The court shadows to 40 m. Its digests did not move.
- **M40's local shadows.** Run them when the allocator, a local tile, the translucent pass, the
  penumbra or the frame uniform changes. The readbacks run under Metal and Vulkan only, as M39's.
  - `sandbox3d --local-shadows=off` and `--penumbra=off`, with J toggling local shadows. The exit
    report prints each local tile and `local shadows: 3 lights, 17 tiles, …, 8 translucent, 0
    unseen, 0 dropped`; off, it is 4 tiles and M39's draws.
  - The room's budget is frame work over the last 240 of 900 frames. With every light casting,
    p95 4.10 ms on the M5 (3.45 off) and 7.62–7.87 ms on the i3 beside a running game (3.64–6.97
    off), against 16.67 ms.
  - The court's `win` peaks at three beacons casting into 22 tiles, 1.330 → 1.350 ms p95 on the
    M5. Its digests did not move.
  - Under contention the ReleaseSafe pins take over 40 minutes at `-j2` on the PC; M40's script
    gives them 120.
- **M41's environments.** Run them when the RHI's texture kinds, the prefilter, the fourth
  uniform, the sky pass, a light record or tangents change. The readbacks run under Metal and
  Vulkan only. `integration-test` pins every shipped environment's prefiltered bytes and
  harmonics, so it belongs among the ReleaseSafe pins on another architecture.
  - `sandbox3d --environment=off` and the court's own option submit no environment. The exit
    reports print `environment: on; N frames under the yard's sky, M under the room's` and the
    court's `environment: N of M frames drew …'s sky`. A scripted court play that draws no sky
    fails.
  - The budget is frame work over the last 240 of 900 frames: the room walking, the orbit by
    `FOUNDRY_SANDBOX3D_KEYS=f3@1`, the yard by `y@1`. With environments, p95 4.27/4.45/0.59 ms on
    the M5 and 1.82/1.97/1.21 ms on the i3, against 16.67 ms.

- **M42's tones.** Run them when the tone pass, the bloom chain, the measurement, `Exposure`, a
  tone, grade or table record, or either sample's tone changes. The readbacks (each curve, the
  grade and the table, the chain against `tone.bloomChain`, a uniform frame metered within 1%)
  run under Metal and Vulkan only. A frame naming no tone is pinned on Metal by hash to M41's.
  - `sandbox3d --tone=off` names no tone and draws at the config's EV, which is M41's frame. A
    court config without `tone` is its off. The exits print `tone: on; N frames with the yard's
    tone, M with the room's; EV100 a to b` with each cut's time to 90%, and the court prints
    `tone: N of M frames drew with …`. A tour or scripted play that drew no frame with the tone
    its content names fails.
  - On null the measurement reads zeros, so the EV sits at its floor. That proves the plumbing,
    not the picture.
  - The budget runs are M41's, on and off: with tones, frame work p95 4.92/4.99/3.16 ms on the M5
    and 2.07/2.22/1.40 ms on the i3, against 16.67 ms.
  - `sandbox3d-test` loads the `dusk` mod's compiled package, its `.cube` table included, which
    `scripts/m42/make_dusk_lut.py` writes.

- **M43's text.** Run them when the font compiler, `.ffnt`, the rasterizer, the glyph pages,
  the `glyph` pipeline, `ui`'s `Measurer`, a theme's face or either sample's font changes.
  - A page read back is its CPU shadow byte for byte on every device backend. The glyph frame
    is within 3/255 a channel of Metal's (`render2d/testdata/glyph_frame.gray`), and pinned by
    hash on Metal and Vulkan.
  - stb_truetype is a reference built in scratch, never in the build: `scripts/m43/stb_dump.c`
    and `compare.py` check a compiled `.ffnt`, and `raster_reference.c` writes the coverage
    corpus that `asset/raster.zig`'s test compares against.
  - The court prints `the screens are drawn from court:ui.theme, in court:fonts.body from …`
    and, at exit, `text: N frames in the theme's face, … 0 dropped`. The sandbox prints
    `text: N frames of the text panel, …`. A run that drops a glyph, or whose theme names a face
    it never drew in, fails. `FOUNDRY_COURT_PACKAGES=serif:content` draws the same ID in Roboto
    Slab.
  - Frame work on the court's win: p95 1.99 ms on the M5 at 28 px, and 0.66 ms on the i3/Arc at
    14 px, against 16.67 ms.

- **M44's game UI.** Run them when `ui`'s focus, layers, motion, editing, box layout or `Screen`,
  `foundry:ui_layout`, the text walk's wrapping, the distance generator, `glyph_sdf`, or either
  sample's screens change.
  - `zig build ui-test` and `zig build render2d-test` run those modules alone.
  - **The distance frame,** a magnified "AV", is within 3/255 a channel of Metal's
    (`render2d/testdata/distance_frame.gray`) and pinned on Metal and Vulkan. So is the
    wrapped paragraph's frame.
  - **The court's `menus` script** (`FOUNDRY_COURT_PLAY=menus`) goes through every screen and
    both questions by presses. It prints `layout court:layouts.<name>: N missing, N unused` for
    each, and fails on any missing binding. `FOUNDRY_COURT_PACKAGES=compact:content` lays the
    options out in two columns with no code change.
  - **The options screen's timing line,** `cost ui.options`, is read paced. Its budget is
    0.25 ms on the M5 and 0.5 ms on the A750, revised in Step 10 because the paced loop's
    clock-down reads 11 µs of work as 0.10 to 0.15 ms.
  - **The sandbox's text panel** fails a frame-budgeted run that rasterizes a glyph after its
    first 60 frames. `cost distance glyph`, timed on the panel's first frame, has a budget of
    0.5 ms on the M5.

- **M45's input.** Run them when `input`, the snapshot, gamepads, captured motion, rebinding,
  audio outputs or v8's input calls change.
  - `zig build input-test` pins the input sequence at `0x003888cb676c2786`, and `app-test` the
    bindings file.
  - `gamepad-test` and `audio-output-test` are desktop tests (above). `native-window-test` sweeps
    §3's motion only when `FOUNDRY_MOTION_MINUTES` is set, and `vulkan-window-test` does too, in a
    window that draws: under Wayland only the second can be seen (M45 Step 10).
  - `scripts/m45/linux.sh` runs them on the PC's Ubuntu: `build`, `desktop` and `motion` for
    `x11` or `gnome`, and `person` for a played court on GNOME.
  - **The court's timing lines** split the engine's `input` span in two:
    `cost input.pump …; no budget`, the OS's events, and `cost input.actions …; budget 0.05ms`,
    Foundry's own work.
  - `FOUNDRY_COURT_PAD` seats a virtual pad, and a catch rumbles it. `southpaw` is the
    content-only rebinding mod.

- **M46's localization.** Run them when `locale`, string tables, `foundry:locale`, fallback fonts,
  `foundry:ui_layout` v2's keys, `.fdt` text blocks, or the court's words change.
  - `zig build locale-test` runs the module alone, with CLDR's samples for each shipped locale.
  - **The court in each language:** `FOUNDRY_COURT_LOCALE=en|pl|qps-ploc` with
    `FOUNDRY_COURT_PLAY=menus`, and `ka` with `FOUNDRY_COURT_PACKAGES=kartuli:content`. Each prints
    `layout court:layouts.<name>: N missing, N unused, N overflowing` and
    `strings: in <tag>, N missing, N fallen back …`. A run fails on a missing word or argument, or
    on a node whose words are wider than its box. `ka` falls back on 106 keys and says so;
    `en`, `pl` and `qps-ploc` on none. The script switches language on the Options screen and
    back, so every run also re-words its screens live.
  - **The HUD's lines,** `cost hud.lines …; budget 0.03ms`, are read paced. The
    budget was §11.2's 0.02 ms, raised by the owner in Step 7: the work is 0.9 µs warm, and the
    paced loop's cold cache reads it as 21–23 µs at p95 in Polish.
  - `kartuli` is the content-only Georgian mod, with DejaVu Sans as its font; `noon` carries a
    whole English table, which is what overriding one string costs until M103's `@patch`.
  - **The engine's `language:` line names the system's list too,** as `platform` read it
    (`(the system's: en-US, pl)`), so each platform's reading is seen in any run.
  - `scripts/m46/windows.ps1` runs them on the PC. `pins` reads the Georgian fallback frame's
    Vulkan hash, and `build` runs the suites under validation, the frame within 3/255 of Metal's.
    `desktop`, through `m46-launch.ps1`, plays `menus` from a relocated read-only install in
    `en`, `pl`, `ka` with `kartuli`, `qps-ploc`, and `pl` with `compact`, each with and without
    validation.

- **M47's saves.** Run them when `.fsav`, migration, layouts, record components, mod storage,
  the package report, v9's saves calls, script binding 2 or either sample's F5/F9 change.
  - **sandbox3d with the orbiter:** `FOUNDRY_SANDBOX3D_PACKAGES=orbiter:content`,
    `FOUNDRY_SANDBOX3D_NATIVE=orbiter:content`, `FOUNDRY_SANDBOX3D_SAVE_DIR=<scratch>` and
    `FOUNDRY_SANDBOX3D_KEYS`. Run a save (`f5@300`), a restart that loads it (`f9@60`), the
    same save without the orbiter (it reports `orbiter:content 2 … missing now` and keeps its
    storage), and `testdata/saves/orbiter_v1.fsav` (version 1 to 2, turn 35). F9 runs before
    F5 within a frame, so `f9@60,f5@60` re-saves what it loaded; that file must be the loaded
    one, byte for byte.
  - **The budget** is a save and a load together within 2 ms on the M5, read from the
    `f5: saved … made in` and `f9: loaded in` lines.
  - **The 2D sandbox:** a session saved on exit, then `FOUNDRY_SANDBOX_LOAD`, brings its lit
    beacons back (`beacon N came back lit at T`) and restores the encounter's state.
  - **Across machines:** a save written on one machine re-saves byte for byte on the other. Two
    windowed runs of the same keys do not write the same save, because frame and tick are not
    locked.
  - `scripts/m47/windows.ps1` runs them on the PC. `build` runs the suites under validation,
    and sandbox3d's, the ABI's and the integration tests at ReleaseSafe with the real
    `orbiter.dll`. `desktop`, through `m47-launch.ps1`, runs the five sandbox3d runs above from
    a relocated read-only install, each with and without validation. The last one loads the
    Mac's save and must re-save it as the same bytes.

- **M48's `tinker`.** Run it when `FoundryApi_v10`, a mod's policy, the frame callback or what
  sandbox3d lends its mods changes. `zig build sandbox3d-tinker-test` is the part without a window.
  - `scripts/m48/windows.ps1` runs it on the PC. `install` stages a relocated read-only install.
    `desktop`, through `m48-launch.ps1`, runs the nine cases of `public-api-v10.md` §14.3 from it, each
    with and without validation, reads the A750's budgets, and re-saves the Mac's save as the same
    bytes. With `-Baseline`, it compares the sample with no mods against another commit's install.
    `suites` runs the native suites, and the tests that load real DLLs at ReleaseSafe.

- **M49's `gardener`.** Run it when the script host, a described call or what sandbox3d lends its
  scripts changes. `zig build sandbox3d-gardener-test` is the part without a window.
  - `scripts/m49/windows.ps1` runs it on the PC, in M48's three modes. `desktop`, through
    `m49-launch.ps1`, makes the ten runs of `scripts/m49/runs.py` and one that loads the Mac's save,
    each with and without validation. `suites` adds `courier` as separate processes.
  - `-KnownDriverCrash` accepts one crash only: inside Intel's driver, in `vkDestroyDevice`, after the
    sample has stopped as asked (`lua-3d.md`, Step 14). It counts them. Only a build from before the
    workaround needs it, such as M48's as a `-Baseline`.
  - `vulkan-window-test` fails where RivaTuner Statistics Server runs, since it hooks the test. Close it,
    or start the test with `PROCESS_CREATION_MITIGATION_POLICY_EXTENSION_POINT_DISABLE_ALWAYS_ON`.

**What a PC step runs since M50** (`second3d.md` §15): `scripts/m50/windows.ps1 -Mode suites`.
- `release`: the suites that load real DLLs, at ReleaseSafe.
- `vulkan-debug`: the whole of `zig build test`, and `vulkan-test`, under validation.
- `courier`: `sandbox-net-proof`. `sandbox-net-matrix` is already part of `zig build test`.
- **Not the null suite.** The Mac runs it on every commit, and all but eleven of its tests also run in
  `vulkan-debug`. `-PhaseEnd` adds it as `null-debug`, once, at each phase's last milestone; M50's
  Step 14 is the first. The Windows null `check` in the bar still compiles it.
- Each part, in every mode, adds its seconds to `times.tsv` in the evidence directory. Step 14 keeps
  that file for M51's design.
- A new sample's desktop runs are added to the script's `$runs`, one line each.

The scripts below are each milestone's own, kept as they were run. M49's `suites` still runs all four.

On the Windows target, `scripts/m31/windows.ps1` runs M30's and M31's, with M31's court runs,
`scripts/m32/windows.ps1` runs M32's, with both samples' navigation runs,
`scripts/m33/windows.ps1` runs M33's, with the crowd, `marsh` and the warden's endings, and
`scripts/m34/windows.ps1` runs M34's, with the tour, `pacer_quick`, the cost runs and the endings,
`scripts/m35/windows.ps1` runs M35's, adding the three saves, `pacer_back`'s mirrored square
and the warden's machine, `scripts/m36/windows.ps1` runs M36's, adding the crate, the strafer's
cost and the walks' pins, `scripts/m37/windows.ps1` runs M37's: the corner, the tilted tour
and the court's footsteps and `addMesh`, and `scripts/m38/windows.ps1` runs M38's: the yard, its
replay and tilted stage, the moved pins and `sandbox3d-yard-test`, and `scripts/m39/windows.ps1`
runs M39's: the tour at four cascades and at one, the yard's five budget runs and the court at
40 m, and `scripts/m40/windows.ps1` runs M40's: the tour with local shadows on and off, the
room's six runs and the court's endings with every beacon casting, and
`scripts/m41/windows.ps1` runs M41's: the tour with environments on and off, the room's, the
orbit's and the yard's budget runs, and the court's endings under its night, and
`scripts/m42/windows.ps1` runs M42's: the same with tones in place of environments, and `scripts/m43/windows.ps1` runs M43's: the suites with the glyph readbacks, the court's endings in its font and with `serif`, and the sandbox's text panel, and `scripts/m44/windows.ps1` runs M44's: the suites with the distance and paragraph readbacks, the court's `menus` with and without `compact`, the sandbox's 900 frames, and its notes driven by real keys and clicks through the Windows clipboard. M44's `-setup.ps1` also lays a tar of uncommitted files over the checkout and prints each file's hash. `scripts/m45/windows.ps1` runs M45's: the suites with the input pins, the desktop tests, the court with a virtual pad and without, and a `person` mode for a played run with a real pad and a second output. The Mac compares the install's
content hashes with its own. Each milestone's `-setup.ps1` clones and checks out
unpushed commits from a bundle, and its `-launch.ps1` runs the desktop half from the scheduled
task.
Run it from a scheduled task, not over SSH alone: a dropped session ends what it started.

### The MikkTSpace reference (M41)

`asset/tangents.zig` is a Zig port of MikkTSpace, and its corpus test holds every tangent to
the reference's bits (ADR-0086, `docs/design/environment.md` §5.1). The reference is a
developer tool, never part of the build, and nothing of it ships or links.
`scripts/m41/reference.py` fetches the two files at commit
`3e895b49d05ea07e4c2133156cfa94369e19e409` of `https://github.com/mmikk/MikkTSpace` into a
scratch directory, checks them against these hashes, and builds
`scripts/m41/reference/mikktspace_ref.c` against them with `zig cc -O2 -ffp-contract=off`:

| File | SHA-256 |
| --- | --- |
| `mikktspace.c` | `de87e74107df766ce68108801262bd8d53899414236b59810509a8fc2a51e288` |
| `mikktspace.h` | `17fc433894f24c73753d548086cc4d8c5c0379f4a6edfb98b5da243e4f0bc3d0` |

```sh
python3 -I scripts/m41/make_tangent_corpus.py <scratch-dir>   # rewrites engine/src/asset/testdata/tangents/
```

`-ffp-contract=off` is load-bearing: without it clang fuses multiplies and adds into FMAs on
arm64, and the reference stops being plain IEEE `float` arithmetic, which is what the port
evaluates. The same inputs give the same bytes, so a rerun that changes a file means the tool,
the flags or the script changed.

### Staging a release

`dist` builds exactly one configuration and refuses every other, naming each wrong thing at
once. There is no shorter form; `-Dtarget` is deliberately absent, because stating it produces
a target Zig no longer calls native and the content compiler has to run here:

```sh
zig build dist -Dapp=room -Dplatform=sdl3 -Drhi=metal -Doptimize=ReleaseSafe \
  -Drevision=<commit>
```

`zig build diagnostics-stress` is part of `zig build test` and also runs on its own. It spawns
children that die without closing their session, so **expect stderr noise from a passing
run** — a child that exits 3 on purpose is the test working.

`-Dapp` is `room` (default), `sandbox`, `editor`, `court` or `belfry`. Each stages `core` and the content
package of its own name, found by name; `zig build test` checks all five descriptions. `court`'s macOS staging is
proven in M26 Step 5, as is its native Windows staging. Step 6 qualifies its Windows runtime.
`-Drevision=<sha>` is recorded in the release's
inventory and is `local` when unstated — the build runs no `git`. The staged tree is
build-owned and fresh. Local output lands in `zig-out/dist/<app>/` as `<Product>.app`, its
separate `<Product>.app.dSYM`, and `<Product>-local.zip`. The application is ad-hoc signed
without a timestamp; this proves the local bundle and relocation, not public notarization.
It is a real artifact, so it takes a real SDL and Metal build: expect minutes on a cold cache,
and expect it to be the slowest thing here. `zig build distribution-test` runs the focused
staging/plist/dependency/symbol policy tests without building the windowed artifacts.

Public signing is an explicit operator action. First store credentials in the operator's
Keychain profile, following `notarytool`'s prompts; do not put passwords, API keys or private
key material in a command, environment variable or repository file. Then state all three
public-release inputs:

```sh
xcrun notarytool store-credentials "<profile>"
zig build dist-developer-id -Dapp=room -Dplatform=sdl3 -Drhi=metal \
  -Doptimize=ReleaseSafe -Drevision=<commit> \
  -Dsigning-identity="Developer ID Application: … (TEAMID)" \
  -Dnotary-profile="<profile>"
```

**Build what will be published outside any home folder,** from a clean clone such as `/Users/Shared/foundry-release` or
`C:\Users\Public\foundry-release`. Compilers put source paths in the program, and a clone in a home folder publishes its
owner's user name (M50 Step 15). On macOS the compiler and its cache leave their own folders too, so copy the pinned Zig
beside the clone and build with that copy, `ZIG_GLOBAL_CACHE_DIR` and `--cache-dir` all outside a home folder. Look for
`Users` in the unpacked program before publishing.

`dist-developer-id` signs with hardened runtime and Apple's timestamp, submits and waits,
staples and validates the accepted ticket, verifies codesign and Gatekeeper assessment, and
then creates the final zip under `zig-out/dist/<app>-developer-id/`. Never run it without the
owner's authorization to use that identity, Keychain profile and network service.

### Counting tests

`PROJECT_STATE.md` quotes the bar's `zig build test` summary line: the headless graph,
passed of declared. The grep below counts every test declaration, including the ones only the
Metal, Vulkan and desktop-window graphs run, so it is larger. It is useful for the size of a
change, not as the quoted number. Since M14 the samples carry tests too:

```sh
{ grep -rhc '^test "' --include='*.zig' engine/src engine/tests tools samples;
  grep -rhc '^test {' --include='*.zig' engine/src engine/tests tools samples; } | paste -sd+ - | bc
```

## 4. Environment gotchas

Each of these cost real time to discover.

* **An Xcode update can drop the on-demand Metal toolchain.** `zig build check -Drhi=metal` then fails with "missing Metal Toolchain". Run `xcodebuild -downloadComponent MetalToolchain` (about 840 MB) and check with `xcrun metal --version`. It happened at Xcode 27.2 (2026-10-30).
* **`failed command:` lines appear in a *passing* build.** A Zig run step prints one for any
  stderr, and the tests that exercise warning paths write some. Read the exit code, not the
  output. `fpack` and `fstage` log at `warn` in every mode so a game's Debug build of its
  content stays silent; keep them that way.
* **`zig build test` prints nothing when everything is cached.** `--summary all` shows the
  steps. A silent run is a passing run.
* **`zig build run` and `zig build room` block forever** without `-Dplatform=null -Drhi=null`
  and a frame budget (`FOUNDRY_SANDBOX_FRAMES` / `FOUNDRY_ROOM_FRAMES`).
* **`/tmp` is not writable.** Use the agent scratchpad, and do not assume it survives between
  sessions — it does not.
* **`timeout` is not installed.** `grep` is `ugrep`.
* **Never `rm -rf .zig-cache/o` on its own** — it deletes the build runner and you get
  *"failed to spawn build runner … FileNotFound"*. Remove the whole `.zig-cache`.
* **Zig's test runner fails any test that logs at `err` level.** That rule is correct and is
  not worth opting out of; split the logging from the pure part and test the pure part.
* **In a test binary the root is the test runner**, so `std.log` never reaches `app.log_sink`.
  Seed the ring by calling `app.log_sink.logFn(...)` directly.
* **An `Os` handed no environment has no temporary directory on Windows.** `tempDirAlloc`
  falls back to `/tmp` only on POSIX. A test needing scratch space uses `std.testing.tmpDir`;
  a program's `main` hands its environment on through `app.environment`.
* **Zig 0.16.0 labels a no-follow file handle on Windows as blocking when it is not**, and its
  first read reaches `unreachable`. `Os.openFileConfined` corrects the label; after a toolchain
  upgrade, delete that line if the confined-file tests pass on Windows without it.
* **`zig build test` opens loopback sockets.** The transport proofs listen on `127.0.0.1`
  with an OS-chosen port and connect to it; they never bind a public address. On Windows a
  refused loopback connect takes a second or two to report, so that proof waits on a deadline
  rather than a pump count.
* **Mbed TLS's allocation and clock hooks are process-wide.** `Transport` installs them and
  counts every provider allocation against its cap. Test code that calls the provider directly
  (`engine/tests/fixtures/tls_identities.c`) must free everything before it returns, or the
  accounting goes wrong for the next `Transport`.
* **A TLS refusal may reach the refused side as `protocol`.** Under TLS 1.3 an early client
  alert is unprotected and a server's late one uses keys the client has left, so only the side
  that refused names the certificate problem (`networking.md`, Step 2 Resolution).
* **A `net.Service` that nobody reads events from stops admitting.** Every authorized connection
  reserves its admission, activation and ending events up front, so the queue can never overflow; the price
  is that a host or proof that never calls `nextEvent` reaches `queued_events` and new peers are
  refused `capacity`. Its pump reads no clock either: it is handed monotonic nanoseconds, so a
  proof reaches a deadline by advancing the time it passes, not by sleeping.
* **A C file's object is cached against the C file, not its headers.** Editing a `.h` alone can
  leave the build green. `engine/src/abi/agreement.zig` `@embedFile`s `foundry.h` specifically
  to defeat this; if you add another C translation unit that a header must keep honest, it
  needs the same treatment.

## 5. How to work here

**Design before implementation.** (`CLAUDE.md` §2 rule 1.) A subsystem gets a document in
`docs/design/` before it gets code, and that document is what the code is checked against. If
implementation contradicts the design, the design was wrong and says so in a dated Resolution
section appended to it — that is how every step of M7 has been recorded.

**Never commit code you have not compiled.** Step 4 arrived in this tree with three compile
errors and five more behind them, a resolution section describing behaviour that did not exist,
and three tests where eleven were needed. Run the bar in §3.

**Verify a guard by breaking it.** A test that has never failed is a test you do not know
works. Every agreement check in `engine/src/abi/` has been confirmed by making the mistake it
exists to catch and watching it fail — narrow a struct member, reorder a table entry in each
direction, change a hash constant, use a C++ keyword. Do the same for anything new that claims
to protect something.

**Never `git checkout <file>` on a file with uncommitted work.** It discards it silently.
This ate work three times in one session. Copy first, or use `git stash push -- <paths>`.

**Untrusted input is validated, never asserted.** Anything from a mod, a content package, a
save or a tool. `core.assert` is for programmer error only. When you add an entry point that a
mod can reach, walk the call chain under it and confirm no assertion is reachable with input
the caller controls.

**Finish a unit, persist it, hand back.** Do not chain into the next step because the current
one went well. A step ends with the bar in §3 green, `PROJECT_STATE.md` updated, and a commit.

**When something is genuinely undecided, say so and stop.** Do not resolve a recorded open
question opportunistically while implementing something else. If implementation forces a
decision, document it architecturally — an ADR, or a Resolution section — *before* proceeding.

## 6. Agent execution and bounded verification

### Codex workflow skills

When working in Codex and these user-level skills are available, use them whenever the task
matches. They are the standard Foundry workflows, not optional prompt shortcuts:

* Use `$resume-after-agent` first when another agent, model or development session changed the
  repository since the last trusted handoff. Reconcile the intervening history and establish a
  clean baseline before beginning new work.
* Use `$milestone-design-writer` when planning or architecting a new milestone. It produces the
  design document, ADRs, scoped steps and exit criteria, then stops before Step 1.
* Use `$milestone-step-runner` when beginning, continuing, finishing or closing a numbered
  milestone step. It completes and persists one bounded step, then stops before the next one.

When more than one applies, run `$resume-after-agent` first, followed by exactly the workflow
the requested work needs. A newly designed milestone still stops before Step 1; begin Step 1 in
a later invocation of `$milestone-step-runner`. These skills supplement this file and the
repository's authoritative documents; they do not override them, relax verification or expand
the user's authorization. If a named skill is unavailable, say so and follow its equivalent
workflow directly rather than silently omitting it.

The primary agent performs implementation, reasoning, testing, debugging, documentation
updates and review itself by default. Delegation is exceptional, not routine. Use a subagent
only for a concrete technical reason that materially benefits the task, such as genuinely
independent parallel work or a clearly separable investigation.

**Paired milestones are the standing exception (ADR-0082).** Each stop moves the lead milestone
and its partner. The primary agent does one of them. One spawned Opus agent does the other, in
its own git worktree and branch, with its own full bar, Resolution and commit. The primary agent
merges that branch into `main` and does not re-verify it. The pair's joint close does the
cleanup and runs one compile check of the merged tree. Only one of the two uses the Windows PC
at a time.

Do not spawn agents merely to repeat completed work, review work the primary agent can
reasonably review itself, reconfirm successful tests, duplicate architecture or documentation
audits, or provide reassurance after adequate verification has succeeded. Never spawn several
agents that substantially inspect the same work or answer the same verification question.

Foundry still requires rigorous verification. This policy eliminates redundant verification;
it does not lower correctness, security, portability, testing or architectural standards. For
a normal implementation step:

1. Implement the planned work.
2. Run the tests and checks directly relevant to the changed systems.
3. If a check exposes a concrete problem, fix it and rerun the affected checks.
4. Once targeted verification is clean, perform one appropriate final integration/regression
   verification.
5. Perform one documentation consistency pass and make all required documentation updates.
6. Stop when these are clean.

A successful verification remains accepted unless subsequent changes could reasonably have
invalidated what it established. Do not:

* re-audit already-clean work without new evidence;
* verify a verification pass merely for additional reassurance;
* repeatedly perform whole-repository audits answering substantially the same question;
* repeatedly reread or revalidate documentation after it has been confirmed;
* perform chains of "final check", "last check", "sanity check", "one more pass", or
  equivalent checks over unchanged work;
* spawn reviewers simply to reconfirm successful verification; or
* restart the entire verification sequence after a localized fix unless that fix materially
  affects the wider system.

When verification exposes a problem, use the bounded sequence
`problem -> fix -> rerun affected verification -> continue`; do not restart every previous
audit unless the fix materially affects the wider system. Focused executable evidence is
preferable to repeated speculative inspection.

Repository-wide tests, cross-compilation, security tests, integration tests, sample runs,
architecture checks, documentation checks and other expensive verification remain appropriate
when the affected subsystem or established Foundry process requires them. Run them when they
provide distinct evidence, but do not rerun them over unchanged work merely for reassurance.
Additional verification is justified when new changes could invalidate an earlier result; a
failure reveals possible wider consequences; an applicable ADR or design requires it; an
affected security, ABI, determinism, portability, memory-safety or similar boundary requires
distinct evidence; or the final integration check discovers a new concrete concern. Otherwise,
once sufficient evidence is clean, stop.

Treat this repository as authoritative. Follow this file, `CLAUDE.md`, the ADRs, design
documents, `PROJECT_STATE.md`, the roadmap, build-layer rules, tests and established
conventions. Do not redesign established architecture merely because another design appears
preferable. If a milestone exposes a contradiction that prevents correct implementation,
resolve it through Foundry's ADR/design process. Stay strictly within the current milestone
step and do not implement future-step functionality merely because it is convenient.

## 7. Commits

Small, focused, present tense (`CLAUDE.md` §7). The subject line says what the change lets
somebody do, or what it stops being possible; the body says what the design had not settled and
why the answer is what it is. Look at `git log` — the existing messages are the standard.

Commit as the repository's owner:

```sh
git -c user.name="Shrunjoy Ghosh" -c user.email="sjoy.gsh@gmail.com" commit -F <message-file>
```

Do not add a `Co-Authored-By` trailer naming a model you are not. A milestone ends with a
tagged commit and an updated `PROJECT_STATE.md`.

## 8. Standing constraints from the user

These are in force regardless of what any task appears to ask for.

* **No game-specific code, assets or assumptions in this repository.** The game being built on
  Foundry lives in its own repository and always will (ADR-0017). `samples/` demonstrates
  capabilities; when a sample starts wanting features rather than demonstrating them, it has
  outgrown this repo.
* **No secrets, credentials, API keys, personal files or machine-specific configuration**, in
  the tree or in a commit.
* **No CI, release automation, contribution infrastructure or elaborate GitHub configuration**
  unless the current milestone actually requires it.
* **Keep recorded open questions open.** `CLAUDE.md` §9 and each design doc's "open questions"
  section are deliberate. Closing one is a decision that gets discussed and written down, not a
  side effect.
* **Never make a major architectural decision silently.** If a change would violate an
  invariant in `CLAUDE.md` §3, or make modding harder, stop and raise it.
