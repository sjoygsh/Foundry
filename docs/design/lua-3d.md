# Design: M49 — 3D in Lua: what v6 to v10 publish, for script mods

**Status:** Accepted 2026-12-24 as written (§18); **complete 2026-12-25, tag `m49`**. Where a Resolution below differs from §§1–18, the Resolution holds.
**Date:** 2026-12-24
**Baseline:** `781d190`, tag `m48`. M0–M48 are complete.
**Decisions:**
- **Constraining it:**
  - I1, I2, I4, I8 and I9;
  - ADR-0028 and ADR-0029 (restricted Lua; the script host is a consumer of `foundry.h` alone);
  - ADR-0104 (record components) and ADR-0105 to ADR-0108 (policy, jobs, the frame callback, what a mod learns).
- **Accepted with it:**
  - [ADR-0110](../adr/0110-luas-calls-are-described-and-checked.md): Lua's calls are described in one table,
    checked against the header, and every call left out says why.
  - [ADR-0111](../adr/0111-a-script-has-a-simulation-side-and-a-frame-side.md): a script has a simulation side
    and a frame side, which share nothing they can both write.
  - [ADR-0112](../adr/0112-what-a-script-makes-is-rebuilt-never-saved.md): what a script makes is rebuilt by
    `setup`, and never saved.
  - [ADR-0113](../adr/0113-script-modules-are-assets-imported-by-id.md): script modules are assets, imported by
    content ID into the importer's own VM.

## 1. Purpose and boundary

Most people who write code for a mod will write Lua (`CLAUDE.md` §5), and today Lua can read content, spawn
entities and set their fields. It cannot place a lamp, play a sound, read a key or draw a word. M48 put all of
that in the public table. This milestone gives it to scripts.

**The runnable result: `gardener`, a Lua mod in sandbox3d.** It has no native code. A gardener walks between a
water butt, a planting bed and a bench:
- they walk on a navigation mesh built from the mod's own recipe, by a state machine, with their feet on the
  ground, and look at the player who comes near;
- the plant in the bed is a mesh computed in Lua, on a background thread, from how far it has grown. How far is
  saved;
- watering throws particles and makes a sound from where it happens, and a lamp over the bed casts a shadow;
- a wheelbarrow on a moving body carries the player;
- a panel in English and Polish shows what the mod was granted, with a button for each granted thing;
- its plant shapes come from a second package, `plants`, a library that other mods could require.

**The exit:**
- `gardener` runs on Metal and on Windows/Vulkan, clean under validation, beside `tinker`, a native mod, in one
  host with a policy each;
- with no grants, and with limits below its needs, it still runs and its panel says so;
- its simulation gives the same result tick for tick at any frame rate and in any order background work ends;
- editing any of its files while it runs replaces it whole, or refuses and keeps the old one;
- a script that faults leaves its entities and nothing else;
- two processes, each running a Lua mod, exchange commands and state over a real session;
- bindings 1 and 2 behave exactly as they did, and `FoundryApi_v1` to `_v10` are untouched;
- every call of v10 is bound or has a written reason, checked by the build;
- the scripting guide describes all of it, and its examples run.

**In,** from the roadmap's row: the binding over v6 to v10; several modules with imports; input, UI, collision,
audio with music, and networking; string tables and formatted messages; a policy for scripts. §14 maps each item.

**Not in, each with its owner (rule 17):**
- **A Lua debugger and profiler:** M120. This milestone keeps today's diagnostics, with the module's name added.
- **The screen that asks the player to grant something:** M50. *(Done (2026-12-29, tag `m50`): [`second3d.md`](second3d.md) §9.)*
- **Shaders from a script:** M71.
- **Running a script in its own process:** M148.
- **A network grant for each mod:** M125 (§12).
- **Scripted systems ordered against each other:** M100, which owns `before` and `after`.

**No v11.** Nothing here needs a call the table does not have.

**It is one milestone.** It is as wide as M48, but ADR-0110 makes most of that width rows in a table. If a step
in §16 does not fit a session, the step is split, not the milestone.

## 2. What exists

- **The script host** (`engine/src/script/`): `bridge.c` (2,202 lines) owns the VM and its protected calls,
  `binding.c` (1,810) the 41 Lua functions, and `manager.zig` (1,140) a stable slot per package with its system,
  its ledger of entities, reload, and saved state.
- **What a script may do** is decided by phase: `PREPARE` reads, `UPDATE` changes. Budgets are 100,000
  instructions and 2,048 calls a tick, 1,000,000 instructions for preparation, and 8 MiB a VM.
- **Who is calling.** The host marks the package while its registered system and its component converters run.
  It does not while the manager loads, initialises, migrates or saves it. Every v10 call that takes `self`
  answers `REFUSED` then.
- **One system for each package,** and no frame callback. The 2D sandbox is the only sample that hosts scripts. It
  sets no policy and calls neither `Host.pump` nor `Host.frame`.
- **The environment** is built by allowlist: no metatables, no `next`, no trigonometry, and no way to turn a float
  into bytes. `math`, `string` and `foundry` are plain tables that a script can overwrite.
- **`mod.Entry` drops `requires`** after resolution, so nothing above `mod` can tell a dependency from any other
  package.
- **`core.trig`** has sine and cosine by exactly rounded operations, and no arctangent.
- **`tinker`**, the C mod this one follows, makes roughly 25 to 45 calls a tick and 45 to 70 a frame.

## 3. Describing the calls (`script`, ADR-0110)

`calls.zig` holds one row for each bound entry. An illustration:

```zig
.{ .entry = "render3d_light_create_ex", .when = .{ .setup, .update },
   .in = &.{ .self, .{ .desc = .Light3DDescEx } }, .out = .{ .made = .light } },
```

- **`.self` is filled in** and never comes from Lua, as in binding 1.
- **A comptime pass** compares each row with the entry's type and refuses to build a row that does not fit. It also
  builds the thunk that makes the call.
- **The reader, in C,** turns arguments into plain values under Lua's protection. The thunk then runs with no Lua
  error possible, and C pushes what came back.

**What a parameter may be:** a handle of a named kind, a content ID (value or `"ns:name"`), an integer or float
with its range, a boolean, a string, an enum by its lower-case name, a struct, an array, bytes, and an in-out
value, which Lua passes and receives back.

**Values in Lua:**
- a vector is `{ x =, y =, z = }` and a rotation has `w` too, in the header's names. A struct's other fields are
  the same, and `size` and `reserved` never appear;
- a handle is the tagged, immutable value of binding 1. It names its kind, and nothing builds one from a number;
- a large array of numbers may be a flat Lua array or a byte string (§9), so a mesh need not be a table of tables;
- **misuse raises and circumstance answers.** A wrong type or a call at the wrong time raises. `REFUSED`, `LIMIT`,
  `NOT_FOUND`, `END`, `UNAVAILABLE` and `UNSUPPORTED` give `nil, name`. So does `stale_handle` for a voice or a
  network peer, which end by themselves. For anything else a stale handle raises.

**The split of v10's 445 calls,** which the build then keeps true:

| | Calls | |
| --- | --- | --- |
| Reached by bindings 1 and 2 | 47 | unchanged |
| Bound in binding 3 | 268 | *265, corrected in Step 9* |
| Superseded by a later call that is bound | 11 | v6's shorter forms, and `audio_play` |
| Used by the manager or the bridge | 22 | jobs and the frame callback, which §§5 and 10 give another form; systems; type layout |
| Not for scripts | 97 | *100, corrected in Step 9 with three theme calls.* 50 authoring and 16 mod-management calls, which are a tool's; 12 that list registries; 7 of the host's own frame; 5 of raw memory; 4 clocks; 3 diagnostics |

These counts were made for this design by parsing the header. Step 1 fixes them, and moves a call only with a reason.

**About eleven keep a hand-written wrapper,** where one count is shared by several arrays or a union is chosen by
the Lua type: `runtime_mesh_create` and `_update`, `render3d_instances_set_worlds`, `string_format`,
`net_delivery_take`, `physics3d_body_move`, `nav_path`, `input_keyboard`, `asset_acquire_poll`,
`render3d_model_lights_create` and `world_add_component`.

**Four groups have no owner check in the ABI:** v1's voice controls, 2D bodies, 2D textures and network sessions. The
binding checks its own ledger (§6), as it does for `world_destroy_entity`.

## 4. The manifest and the module (`script`)

`script { entry … binding 3 }` asks for the new surface and needs `FoundryApi_v10`. Bindings 1 and 2 stay as they
are, with their own functions, errors and environment.

```lua
return {
    state_version = 1,
    init   = function() return { grown = 0 } end,
    setup  = function(state, own) … end,              -- optional (§6)
    update = function(state, step, own) … end,
    frame  = function(state, frame, own, view) … end, -- optional (§5)
    -- migrate and migrations as in binding 2
}
```

| Function | Runs | May |
| --- | --- | --- |
| the file itself, `init`, `migrate` | before the package has a tick | read content and the world |
| `setup` | first thing in a tick, after a start, a reload or a load | what `update` may |
| `update` | every tick | change the world, and make and move things |
| `frame` | every rendered frame | draw, describe UI, move its instances, play sounds |

What each call allows is in its row, and follows the host's own rule. Calling at the wrong time is a `contract` error
that says when the call may be made.

## 5. The frame side (`script`, ADR-0111)

- **A module with a `frame` is evaluated twice,** with separate globals, locals and library tables. Library tables
  become read-only in binding 3.
- **`state` and `own` reach `frame` as read-only views.** `pairs`, `ipairs`, `#` and `type` treat a view as the table
  it stands for. A generator read through one is a copy, so a frame cannot advance the simulation's.
- **`view`** is the frame's own table. It is emptied by a reload and a load, so a panel is opened with
  `view.panel = view.panel or foundry.ui_screen_open("gardener:panel")`.
- **`foundry.send(name, value)`** queues a plain value for the next tick, which finds it in `step.messages`. At most
  64 messages and 16 KiB wait at once, and one over that answers `nil, "limit"`. Messages wait through a pause. A
  reload or a load drops them.
- **The callback** is one C function for each package, registered from its first tick with the slot as context, so it
  survives every reload. It catches every Lua error. An error in `frame` stops the package, as one in `update` does.
- **Its own budgets:** 100,000 instructions and 2,048 calls a frame.

`frame` in a host that calls none is not an error: the package runs and is told once in the log.

## 6. What a script makes (`script`, ADR-0112)

- **The slot's second ledger** records kind and handle for up to 1,024 things. Rows that create or destroy fill it.
  A thing that ended by itself is dropped when a call finds it gone, and voices are swept when the ledger is full.
- **Destroying follows dependency:** agents and crowds before navigation meshes, instances before the meshes and
  materials they show, characters before bodies, holds last.
- **Destroying follows the host's rules about when.** Bodies, meshes for navigation and crowds go in the package's
  system, and screens in its frame callback. A stopped package's system and callback therefore still run once more to
  clean up, and then do nothing.
- **Things with no handle** are put back too: rumble is stopped, a context the script switched returns to what it was,
  and the frame's look and camera follow their holds.
- **`setup` spends the preparation budget** of 1,000,000 instructions, because it runs once and not every tick.
- **An animator is a component,** so it is saved with its entity and is not in the ledger. `setup` checks
  `animator_state` before adding one.

## 7. Policy (`script`, samples)

Everything that asks for a grant, takes a hold or makes something runs inside the package's own system or frame
callback, where the host already knows who is calling. That settles the duty M48 left: **the manager does not mark its
caller. It stops calling on a script's behalf outside those two places.**

So `mod_granted`, `mod_limits`, `mod_hold_acquire` and the rest work for a script as for a native mod. The manifest's
`wants` is read already. A host gives a script its policy by content ID through the same function, before it issues the
identity.

## 8. Modules (`mod`, `script`, ADR-0113)

- **`mod.Entry` keeps `requires`,** and the application copies the IDs into the script's descriptor.
- **`foundry.import(id)`** copies the module's source through `script_source_copy`, evaluates it under the same rules
  as the entry file, and keeps what it returned. Bounds: 32 modules, 256 KiB each, 1 MiB together, 8 deep.
- **Refusals, each naming the importing file and line:** a module that is missing, one from a package that is not
  required, a cycle (the whole chain is printed), and an import made while running.
- **Reload** watches each module the running package uses, and each that a refused candidate tried.
- **Diagnostics** name the module a line is in, not only the package's entry.

## 9. The language grows a little (`core`, `script`)

Only in binding 3, and only what 3D cannot do without:
- **`math.sin`, `cos`, `tan`, `atan(y, x)`, `asin`, `acos` and `pi`,** in radians, from `core.trig`, never from a libm.
  `core` gains `atan2`, built from exactly rounded operations like the sine beside it.
- **`string.pack`, `unpack` and `packsize`,** Foundry's own and small: little-endian always, with the fixed-width
  integers, `f`, `d` and counted strings, spelled as Lua spells them. Network messages, meshes and jobs need bytes.
- **`table.concat`,** bounded, because building bytes by `..` in a loop is quadratic.

**`x ^ y` still calls the C library's `pow`** unless the exponent is 2. That is within I9, which promises the same
result from the same binary. It can differ between machines, so the guide says to multiply where a save or a hash
crosses them. Changing it would change bindings 1 and 2.

## 10. Background work (`script`)

**Lua jobs.** ADR-0106 gives a mod's job bytes in and bytes out, and a script fits that with no exception:

```lua
own.job = foundry.job_start("plants:scripts.shape", string.pack("<f", grown), 30)
local status, bytes = foundry.job_poll(own.job)
```

- The named module is one file that returns a function from bytes to bytes. It runs in a VM of its own on the pool, with
  the language of §9 and no `foundry` table and no imports.
- That VM's heap is a 4 MiB block inside the job's own output, so nothing is allocated on the pool, and the memory
  counts against the mod's 16 MiB limit for jobs. The answer is at most 1 MiB, read from the front by its length.
- It has 10,000,000 instructions. Past that the job answers `failed`, with a reason the script can read.
- The last argument is `after_ticks`, with M48's meaning: a tick sees the answer on exactly that tick.

**Loading assets in the background:** `asset_acquire_start`, `_poll` and `_release`, bound as they are.

## 11. The groups

Each is rows, plus the wrappers of §3.

| Group | From | Worth knowing |
| --- | --- | --- |
| Input | v8, v10 | read in `update` as the tick sees it. Keys by name. Writes by grant |
| Things to see | v6, v10 | instances, runtime meshes, textures and materials, lights, particles, the look, the camera |
| 2D collision | v1 | only the script's own bodies can be moved |
| 3D collision | v6, v10 | bodies, characters, moving, casts, sweeps and contacts |
| Navigation | v10 | the crowd is the script's, stepped in `update`; the wish is carried out by its own character |
| Animation | v10 | the animator by entity, its events as a list each tick, following instances, feet and aims |
| Sound | v1, v10 | placed voices, music and the mix by hold |
| 2D drawing and text | v1, v10 | in `frame` |
| UI | v1, v3, v10 | the widgets and screens laid out in content; an in-out value is passed and returned: `on = foundry.ui_checkbox("Lamp", on)` |
| Words | v10 | `foundry.string_format("gardener", "grown", { percent = 40 })`; the argument's kind follows its Lua type |
| Packages, saves, the world | v1, v9 | packages and versions, the report of what a save lacked, queries, and scenes |

## 12. Networking

v5's 22 calls are bound, for `update` only. Payloads are byte strings up to the wire's own 64 KiB.

**Grants for networking belong to the host and not to a mod** (`net_grants`), and there is one event queue. That is how
v5 was frozen: two consumers would take each other's events. A host therefore gives a session to one consumer. The
sample does, and the guide says so. A grant for each mod, with a queue for each, needs a new table version. M125,
Networking II, gains it in its row.

**The proof is in the 2D sandbox,** which has the network host. A switch gives its session to a script in place of the
built-in markers. `courier`, a small Lua mod, sends commands from one process, and the authority's copy admits them in
order and publishes state. Two headless processes on loopback, driven by the harness that proves the markers now.

## 13. Platforms and verification

**Platforms.** Nothing here is platform code. **Windows/Vulkan is needed** for one step: Lua's VM runs on that
system's pool threads for the first time, the meshes and shadows go through Vulkan under validation, and saves cross.
**Linux is compile-only,** since none of `3d.md` §10.2's triggers is met.

**Tests:**
- **Every row, by its kinds:** each argument missing, of the wrong type, out of range, not finite, stale and another
  package's, and each call at each wrong time. The sweep is written once over the table.
- **Every struct:** an unknown key, a missing required field, and a round trip.
- **Allocation failure** at every point of the reader, the views, imports and jobs, as M8 did for the VM.
- **Two sides:** a local, a global and a library table changed on one side and unseen on the other; writes through a
  view at every depth; a generator copied. One recorded run hashed at three frame rates.
- **What it makes:** a fault in each function with everything made and held, after which the host's counts are zero; a
  hundred reloads with steady memory; a load while a job is in flight.
- **Modules:** a cycle, a missing one, one not required, an override, a fix to a file that never loaded, and bounds.
- **Jobs:** every completion order, out of memory, out of instructions, and two at once on the real pool.
- **Compatibility:** the tests for bindings 1 and 2 pass unedited.
- **Hostile scripts:** one for each group, doing on purpose what it should not. The host keeps running, and the next
  package's tick is unaffected.

**Guards, each broken once and seen to fail:** the type check of a row, the missing-reason check, the time check, the
read-only view, the ledger's release, the requirement check and the job's heap bound.

**Budgets,** at ReleaseSafe in the paced loop. They are `tinker`'s with room for an interpreter, to be measured:

| What | M5 | A750 machine |
| --- | --- | --- |
| `gardener`'s system, p95 | 0.50 ms | 1.00 ms |
| `gardener`'s frame callback, p95 | 0.50 ms | 1.00 ms |
| Starting a job, on the main thread, p95 | 0.50 ms | 1.00 ms |
| One replacement of its code, worst | 8 ms | 16 ms |

A host with no scripts must not get measurably slower.

## 14. Every item in the roadmap's row

| The row's item | Section |
| --- | --- |
| The binding over v6 to v10 | §§3 to 6, 10, 11 |
| Several script modules with imports | §8 |
| Input, UI, collision; audio and music (M30) | §11 |
| Networking | §12 |
| String tables and formatted messages (M46) | §11 |
| The script host marking its caller, for a policy (M48) | §7 |
| Runtime geometry, particles, navigation, animation, mixing (M28 to M36's documents) | §11 |

## 15. Samples and guides

- **sandbox3d** hosts scripts beside native mods in its one `abi.Host`, in a file of its own with a second for builds
  without Lua, as the 2D sandbox has. A script needs no native consent. `FOUNDRY_SANDBOX3D_GRANTS` and `_LIMITS`
  already name packages, so they serve scripts too.
- **`docs/modding/script-mods.md`** is rewritten around binding 3, and gains modules, `setup`, the two sides and jobs.
  The guides for 3D, figures, sound, interface, input, networking and policy each gain a Lua form of their examples.
- **`scripts/m49/guides.py`** extends M48's check: every Lua example is loaded and run in a real VM.

## 16. Implementation order — 15 bounded steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit. There is no automatic
chaining.

### Step 1 — `script`: described calls, and binding 3's skeleton
§3 and §4: the rows, their check, the reader, the split with its reasons, and the first groups: policy, `host_info` and
input's reads.

**Exit:** a script reads a key and its own grants through rows, a row that does not fit does not build, and all 445
calls are accounted for.

### Step 2 — `script`: the frame side
§5.

**Exit:** a panel's button changes the game through a message, and one recorded run hashes the same at three frame rates.

### Step 3 — `script`: `setup`, the ledger and cleaning up
§6 and §7, with v6's and v10's instances and lights as the first things made.

**Exit:** a script that faults holding the camera leaves the host's counts at zero, and one that reloads or loads a save
is rebuilt by `setup` alone.

### Step 4 — `mod`, `script`: modules
§8.

**Exit:** a package runs from three files and a library, and editing any one of them replaces it whole or not at all.

### Step 5 — `core`, `script`: the language
§9.

**Exit:** `atan2` is pinned by hash on every target the bar runs, and bytes packed in Lua are read by a C test and back.

### Step 6 — `script`: things to see
Runtime geometry, materials, particles, the look, the camera and the pointer.

**Exit:** a mesh computed in Lua draws with its painted texture, pinned by a readback.

### Step 7 — `script`: bodies and finding a way
2D and 3D collision, and navigation.

**Exit:** a script's agent crosses a mesh built from its own recipe, and its platform carries the player.

### Step 8 — `script`: animation and sound
**Exit:** a script's figure walks by its machine and survives a save, and its scheduled sound starts on its exact frame.

### Step 9 — `script`: drawing, panels, words and input's writes
**Exit:** a script's layout runs in two languages, and a rebinding is saved only with the grant.

### Step 10 — `script`, sandbox: networking
§12 and `courier`.

**Exit:** two processes exchange commands and state through Lua mods, and a forged or oversized payload harms neither.

### Step 11 — `script`: background work
§10.

**Exit:** a tick sees a Lua job's answer on exactly its chosen tick, in every completion order.

### Step 12 — hostile scripts and the guides
§13's hostile scripts and allocation failures over everything, and §15's guides.

**Exit:** every Lua example in the guides runs, and no hostile script stops the host or its neighbour.

### Step 13 — sandbox3d: `gardener`, on Metal
§1's mod and its library, and the runs: every grant, none, low limits, beside `tinker`, saved and loaded, and edited live.

**Exit:** §1's Metal runs pass within budget, and the owner has seen it.

### Step 14 — Windows/Vulkan
The same runs on the PC with M48's scripts, `courier` there, and saves crossing between the machines.

**Exit:** every run is clean under validation, and the tick hashes equal a second run's on that machine.

### Step 15 — Close M49
Resolve each discrepancy by a dated note: `scripting.md` §§7, 8, 11, 12 and 15 (its second and third questions);
ADR-0029's fifth decision; ADR-0105's note on the caller; `public-api-v10.md` §16; `public3d.md` §14's Lua row; and the
lines that left Lua to M49 in the documents on input, localization, music, mixing, animation, particles, navigation,
agents, collision and runtime geometry. Then ADR-0110 to ADR-0113 to implemented and into `CLAUDE.md` §4.1; §4.3's
`script` paragraph, which still names `FoundryApi_v2`; §5; §9's row; the roadmap, with M125's item; `AGENTS.md`; the
README; the design index and `PROJECT_STATE.md`. Clean the PC and the Mac's scratch, and tag `m49`. Push when asked.

**Exit:** every document names M49 complete, and nothing names a contract the code does not have.

## 17. What stays open, deliberately

- **A network grant and event queue for each mod:** M125.
- **A debugger, a profiler and a navigation view for script authors:** M120.
- **Isolation in a process:** M148.
- **Several systems in one package, or an order between packages' systems:** M100.
- **Coroutines, metatables and `pcall`:** not planned. `scripting.md` §8 gives the reasons, and binding 3 needs none of
  them. Their trigger is a script that cannot be written without one.

## 18. Decisions acceptance fixes

Every choice is recommended as written.

| # | Choice | Where |
| --- | --- | --- |
| 1 | M49 is one milestone in 15 steps; a step that is too big is split, not the milestone | §1, §16 |
| 2 | No new table version: everything is built on v10 | §1 |
| 3 | Binding 3 is new, and bindings 1 and 2 do not change | §4 |
| 4 | Calls are described in a table the build checks, and each of the 445 is bound or has a reason | §3, ADR-0110 |
| 5 | Lua keeps the C names, and vectors are tables with `x`, `y`, `z` | §3 |
| 6 | Misuse stops a script; a refusal, a limit or an absence is an answer it can handle | §3 |
| 7 | A script's `frame` can read its game state and not write it, and speaks to `update` only by messages | §5, ADR-0111 |
| 8 | Its two sides do not share locals or globals | §5, ADR-0111 |
| 9 | `setup` rebuilds what a script made after a start, a reload or a load; those things are never saved | §6, ADR-0112 |
| 10 | A script that stops keeps its entities and loses everything else, holds included | §6, ADR-0112 |
| 11 | Modules are imported by content ID, from the package itself or one it requires, and reload together | §8, ADR-0113 |
| 12 | Lua gains deterministic trigonometry, byte packing and `table.concat`, and nothing else | §9 |
| 13 | Scripts get background jobs, each in a separate small VM with no access to the engine | §10 |
| 14 | Networking is bound as v5 froze it, one consumer to a host; a grant for each mod goes to M125 | §12 |
| 15 | Authoring, mod management and raw memory are not given to scripts | §3 |
| 16 | The results are `gardener` with its library `plants` in sandbox3d, and `courier` in the 2D sandbox | §1, §12 |
| 17 | The Windows PC is needed for Step 14; Linux is compile-only | §13 |

Nothing blocks Step 1 once these are accepted.

## Resolution — Step 1: described calls, and binding 3's skeleton (2026-12-24)

A package that asks for `binding 3` gets everything binding 2 has and sixteen described calls: its grants, limits and
holds, `host_info`, and input's eleven reads.

**Where it is.** `calls.zig` has the rows, the check, the thunks and the account of all 445 entries. `described.h` is
what a row compiles to, and `described.c` the one C function that reads arguments, calls and pushes. The hand-written
wrappers of bindings 1 and 2 are untouched.

**The account.** The split is §3's exactly: 47, 268, 11, 22 and 97. Of the 268, sixteen have rows, and the other 252 are
listed under the step that binds them, a list that is empty when M49 closes. An entry that is in no list, or in two, does not
compile, and the error names it.

**What the step settled:**
- **A row lists its parameters in the entry's own order,** each `self`, `in` or `out`, in place of §3's separate lists. A
  row then reads beside the header, and a wrong order cannot be written.
- **The header's bare integers have to be explained.** C gives a flag, a count and a name the same type, so a row, or the
  rule for a struct's field, says which one it is. A `u8` or an `i32` that nobody has explained does not build. Names come from
  the header's own constants, so they cannot drift from it.
- **`input_keyboard` needs no hand-written wrapper.** A set of keys is a kind the reader has, so ten wrappers are left on
  §3's list, not eleven. A set, and a mask such as `buttons_held`, is a table of the names that are set:
  `keys.held.w`.
- **A struct that begins with `size`** may be given in part, and what is left out is zero, as in C. A struct without one is
  a value, and every field must be there. A key that the struct lacks is an error in both.
- **A number this build has no name for** is answered as `"unknown"`: the header lets a later host answer one.
- **`ALREADY_EXISTS` raises,** because §3's list of answers does not have it. Step 9 binds `input_binding_set`, for which it is
  an ordinary answer that carries a value, and says then how Lua gets it.
- **The policy and input reads belong to `update`.** The host knows which package is asking only inside that package's
  system, and only there is there a tick to have an input. `host_info` may also be read while the package is prepared.
- **`setup`, `frame` and `own` do not exist yet.** Binding 3 refuses a module that has the first two, and never ignores
  them. Steps 2 and 3 add them.

**Kinds the reader does not have yet.** Arrays, bytes, cursors and in-out values are in §3's list, and none of this step's
calls has one. The header passes them in about ten different ways, by count, capacity, total or length, so each arrives with
the first step whose calls use it: 3 (arrays and cursors), 6 (bytes), 9 (in-out values and text buffers). Until
then a row that needs one does not build.

**The manifest.** `binding 3` needs an ABI range that includes 10, and the new `ScriptRequiresAbiV10` says so. Binding 4 is
refused.

**Tests.** A fake table proves the shapes, twenty-four refusals, both kinds of failure, the budget, and memory refused at
every allocation of a call. The real one runs a package through the manager: its script reads a key, an action, the mouse and a pad
as the tick sees them, and its own grants. Bindings 1 and 2 pass their tests as they were, but for the one that asked for a
binding that did not exist, which now asks for 4.

**Thirteen guards** were broken and all are caught, four of them by the compiler.

**Bar (Mac):** `zig build test` 3,745/3,755 (ten skips), null 3,727/3,737, and `-Drhi=metal` 3,760/3,781 (21 skips). These also
pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 2: the frame side (2026-12-24)

A binding 3 module may have a `frame`, and its panel's button changes the game by a message.

**Where it is.** `views.c` has the read-only views, `foundry.send` and the queue. `bridge.c` evaluates the file a second time
and calls `frame`. `manager.zig` asks the host for the turn. Six UI calls moved forward from Step 9's list, because a
panel with a button needs them: `ui_push_id`, `ui_pop_id`, `ui_begin_panel`, `ui_end_panel`, `ui_label` and `ui_button`. 246
calls are left to bind.

**What the step settled:**
- **The frame side is told its frame:** `frame` has `delta`, `alpha`, `extent` (`x`, `y`) and `index`.
- **A message is `{ name =, value = }`** in `step.messages`, which is always there and is empty when nothing was sent. It
  is a copy made when it is sent, of up to 16 nested tables. A name has 1 to 64 bytes. An entity or a content ID may be
  sent, and a value that dies with the frame, such as a record, may not. Each table counts 16 bytes against the 16 KiB and each
  value 8, so empty tables are not free.
- **A function in `state` or `own` cannot be reached from `frame`.** It would run with the simulation's own locals, which is
  the one way round the split that a view would otherwise leave open. Reading one raises.
- **The same table gives the same view** for as long as either is held, so `state.at == state.at`, and a frame that reads
  the same state each time makes nothing new.
- **Library tables are one set of views for both sides,** not two sets of tables. Nothing can write to either, so there is nothing to
  keep apart. Each side's globals are its own.
- **`update` cannot change a library either.** Under bindings 1 and 2 it still can.
- **The policy and input reads work in `frame` too,** where the host also knows who is asking, and input is then the
  frame's. `log_write` works there. What changes the world does not, and the binding says so before the host would refuse.
- **A widget is named by a string,** hashed, since a `FoundryUiId` is a number an author has no use for. A button is named by
  its own text, and `ui_push_id` tells two with the same text apart.
- **A wrong time names the right ones:** "may be called only in update or frame".
- **`setup` is still refused,** until Step 3.

**Tests.** The exit runs a real host with a real UI at 30, 60 and 180 frames a second with one recorded click. The script's
state after each of thirty ticks, and the saved world at the end, hash the same in all three, while its frame draws from the
state's generator and counts in a local that shares its name with the simulation's. Without the click the run is the same up to the
tick after the release, and another from there. Beside it: what each side may read, thirteen ways to write to what a
frame may only read, messages and their limits, a load emptying `own`, `view` and the queue, both budgets, memory refused at
every allocation from the first load to the second tick, and the manager's part through a reload, a fault and a host that calls
no frames.

**Eighteen guards** were broken and all are caught. One was not at first: nothing had sent a value that dies with its frame.

**Bar (Mac):** `zig build test` 3,763/3,773 (10 skips), null 3,745/3,755 (10), and `-Drhi=metal` 3,778/3,799 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 3: `setup`, the ledger and cleaning up (2026-12-24)

A script that stops leaves the host holding nothing of its, and one that reloads or loads a save is rebuilt by `setup`.

**Where it is.** The reader in `described.c` learnt lists in and out, cursors, matrices, values that may be nil, and which
parameter a row makes, ends or needs to own. `made.zig` ends each kind of thing. `manager.zig` decides when. 21 calls have
rows, for instances, lights, the hierarchy, components, queries and scenes; `world_create_entity` is written by hand,
since its entity goes in the ledger a save keeps. 224 calls are left to bind.

**What the step settled:**
- **A package's things go in its own next turns.** The host lets some end only in a tick and some only in a frame, so the
  ledger is emptied in up to two parts. What may end anywhere goes in whichever turn is first. A fault ends what it can at once.
- **`setup` runs in the first tick after a start, a reload or a load,** before `update`. Until then `frame` is not called, because `own`
  is still empty. A module with no `setup` has its frames at once. While the game is paused, the old things stay in view.
- **What the new script makes is never taken for the old one's.** The first version of the clearing did that to a frame
  that made something between a reload and the next tick. A review found it, and a test holds it.
- **A thing is in the ledger before Lua sees its handle.** Pushing the handle can run out of memory, and the thing is there either way.
- **A full ledger answers `nil, "limit"`** before the host is asked. A list is asked for only as many as there is room for.
- **A hold is a thing like any other,** kept by its grant.
- **A placement is sixteen numbers or `{ translation, rotation, scale }`,** any of which may be left out. A rotation is brought to
  length one, and one of no length is refused. Transforms the script gives start from the identity too.
- **A material is named by its content ID or by a runtime material's handle,** in the same place, and nil puts the model's own back.
- **A cursor belongs to one walk and one invocation.** One whose world changed under it says so and asks to start again.
- **Structural changes are for entities the package spawned,** as binding 2 has it. `world_spawn_scene` counts as a spawn, and
  what it makes is the world's.
- **A row that ends something must say so,** by the entry's name, or the build fails. So does a kind with nothing to end it.
- **Where a call may be made is named by the functions an author knows:** "may be called only in setup, update or frame".

**Tests.** `script-engine-test` is new: a script run by the manager in the host that M48 built to lend every subsystem. A
script with a row of lamps, a light each and the camera faults in a tick, in a frame and in its own `setup`, and afterwards every
count the host keeps for it is zero and no hold is taken. The entity it spawned stays. It is edited, and saved and loaded, and
has exactly the lamps its state says. Beside it, a fake table for what each kind refuses, and memory refused at every allocation
while things are made.

**Twenty-five guards** were broken and all are caught. Two were not at first: the only rotation tested was about one axis, and
nothing had kept a cursor past its invocation.

**Bar (Mac):** `zig build test` 3,781/3,791 (10 skips), null 3,763/3,773 (10), and `-Drhi=metal` 3,796/3,817 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 4: modules (2026-12-24)

A package may be several files and import a library's.

**Where it is.** `modules.c` has `foundry.import`. `manager.zig` watches the files and rebuilds the package. `mod.Entry.requires`
names what a manifest requires, and the sandbox hands it on in the script's descriptor.

**What the step settled:**
- **An import is written as a string.** An ID already made from one has lost its namespace, and that is what is compared.
- **The namespace is compared whole,** so `de:` and `demolition:` are not `demo:`.
- **Requirements are kept by name,** not only by ID, for the same reason.
- **A module returns something.** One that returns nothing is a mistake, and says so.
- **The 1 MiB counts the entry file too,** and eight deep counts modules, not the entry.
- **The text is read into the VM's own memory,** so it is paid for by the package's heap. Running it is paid for by the preparation budget
  all the files share.
- **What is watched** is each module the running package uses, and each that the last refused attempt asked for. Every one
  has the revision that attempt saw, so broken text is tried once and not once a tick. A module that was not there is looked for
  again only when content changes, because the asset registry reports each miss.
- **A package that never started holds no file,** as `scripting.md` §10 has it, and is still tried again when any file it
  asked for changes.
- **A diagnostic names the module and its line.** Repeats are told apart by file too. A name past 59 bytes, which Lua cuts short, is
  recognised now; before, its line was lost.

**Tests.** The exit compiles and resolves a package of three files and a library, and edits them on disk. The world's
entity count says which version of which file ran: a change to the library, to a module or to the entry replaces the package, and a good
edit beside a broken one changes nothing until the broken one is mended. Beside it: every refusal at its line, the three bounds on
both sides, each side's own copy of a module, and memory refused at every allocation with no file left held.

**Eighteen guards** were broken and all are caught.

**Bar (Mac):** `zig build test` 3,791/3,801 (10 skips), null 3,773/3,783 (10), and `-Drhi=metal` 3,806/3,827 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 5: the language (2026-12-24)

Binding 3 has trigonometry, packed bytes and `table.concat`. Bindings 1 and 2 have what they had.

**Where it is.** `core/trig.zig` gains `sinCos` in radians and `atan2`. `language.c` has the Lua functions, and reaches those two
through a pair of function pointers that `root.zig` hands it, so no C library's trigonometry is linked for a script.

**What the step settled:**
- **`math` has `sin`, `cos`, `tan`, `atan` (of one or two), `asin`, `acos` and `pi`.** `asin` and `acos` come from `atan2` and a square root,
  which IEEE rounds one way everywhere. `asin(2)` and `sin(1/0)` are NaN, as in Lua.
- **Work done in C is spent from the instruction budget:** one instruction for each 64 bytes moved and each value joined. One call could
  otherwise do a tick's work for the price of one instruction.
- **`string.unpack` answers `nil, "short"`** when the bytes end too soon, where Lua raises. The bytes are often a peer's, a script has no
  `pcall`, and a short message must not stop it. A mistake in the format still raises.
- **The format** is `b B h H iN IN j J f d sN cN x`, spaces, and `<`, which changes nothing. `>`, `=`, `!`, `l`, `T`, `n` and `z` are refused by name: they
  are what differs between machines, or has no length. A bare `i` is 4 bytes and a bare `s` counts in 8.
- **A value that does not fit is refused, never cut.** So is a value the format has no place for.
- **Bounds:** 1 MiB for one result, 256 values from one `unpack`, 65,536 in one `concat`.
- **`table.concat` reads the read-only views too,** and writes a number as `tostring` does.

**Tests.** Three thousand angles and points are pinned by one hash, the same in Debug, ReleaseSafe and ReleaseFast. A C99 file reads a struct a
script packed and writes one a script unpacks. Every format is read back, short data is tried at every length, and each refusal and bound has
its case.

**Seventeen guards** were broken. Sixteen were caught at once. The last found a fault: `table.concat` measured a separator after the last
value too, where none is written, and so refused a join that fits. It is mended, tested, and that guard is now caught.

**Bar (Mac):** `zig build test` 3,802/3,812 (10 skips), null 3,784/3,794 (10), and `-Drhi=metal` 3,817/3,838 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 6: things to see (2026-12-24)

Binding 3 has runtime meshes, textures and materials, particles, the environment, tone and exposure, the camera and the pointer:
27 more rows.

**How Lua gives many values.** An array is a flat table of numbers, `{ x, y, z, x, y, z }`, or a string of their bytes from `string.pack`.
- **Indices start at zero,** as in the header. A triangle's numbers are data for the GPU, not places in a Lua table.
- **Counts are filled in** and are not fields a script sees. Arrays that share a count must agree, and a wrong one is named.
- **An empty array is refused.** Leaving the field out is how to say none.
- **A table costs one instruction for each number,** spent before any memory is taken. A string costs one for each 64 bytes, so a large mesh
  is made of strings.
- **Memory for a call's arrays belongs to the VM,** within its heap limit, and is held until the call returns.

**What else the step settled:**
- **Flags are a table of names,** `{ double_sided = true }`, for reading as for writing.
- **A material or texture may be content or a script's own.** One field takes either, and a refusal says so.
- **What a script leaves out begins as the header's `foundry_runtime_material()` has it,** which a test holds to the header.
- **Emitters are the tick's.** Meshes, textures and materials may be made on either side. Asking how an upload stands, and for the
  frame's exposure, is the frame's alone, since those answers follow the machine.

**The exit holds:** a mesh computed in Lua, painted by a texture computed in Lua, reads back the texture's colours at their places on Metal. The null
device runs the same test without the colours.

**Fourteen guards** were broken. Nine were caught at once and four after a sharper test. The fourteenth, a copy for bytes that are not
aligned, changes nothing today, because Lua places every string on an 8-byte boundary. It stays, since Lua does not promise that.

**Bar (Mac):** `zig build test` 3,810/3,820 (10 skips), null 3,792/3,802 (10), and `-Drhi=metal` 3,825/3,846 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 7: bodies and finding a way (2026-12-24)

Binding 3 has 2D and 3D collision and navigation: 46 more rows, with 151 calls left to bind.

**What the step settled:**
- **A question with no answer is `nil`.** `physics3d_raycast_ex` that meets nothing answers `nil`, and not a flag beside an empty hit.
- **A list and what goes with it are two answers.** `physics3d_body_move` answers whom it crushed, and then where it came to. `nav_path` answers the
  corners, and then the path.
- **What a script leaves out begins as the header's own** `foundry_body3d()`, `foundry_nav_crowd()` and `foundry_nav_agent()` have it. A test
  holds each to the header. A filter left out meets every layer.
- **A 2D body is checked against the script's own ledger,** since the ABI keeps no owner for one (§3). Moving or destroying another's is a
  `contract` error.
- **`nav_mesh_build` with `after_ticks` 0 is a mesh to look at.** Only `frame` may build one, and it is ended in a frame. One to walk on is the
  tick's, both ways. The host already refuses the rest.
- **They end in this order:** crowds with their agents, meshes, characters, bodies.

**The exit holds:**
- Two of a script's people change ends of a yard on a mesh built from the package's own recipe, each with a body of its own. The whole run twice gives
  one hash.
- A script's platform carries the game's own character, turn and all, and reports it crushed against a wall.

**Eleven guards** were broken and all are caught.

**Bar (Mac):** `zig build test` 3,815/3,825 (10 skips), null 3,797/3,807 (10), and `-Drhi=metal` 3,830/3,851 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 8: animation and sound (2026-12-24)

Binding 3 has animators, foot and aim correction, sounds, voices, the listener, the mix and music: 33 more rows, with 118 calls left to bind.

**What the step settled:**
- **An animator changes only in a tick, and only by its entity's owner.** Its events are one table, with no separate count.
- **A voice that has ended is an answer,** `nil, "stale_handle"`, and not a fault. A voice ends by itself, so a script cannot know. Every other stale
  handle still stops the script.
- **`already_exists` is an answer too,** `nil, "already_exists"`.
- **A full ledger drops the voices that have ended** before it refuses a new one. Without this, a script with a long life would run out of room by
  playing short sounds.
- **The first voice controls are checked against the ledger,** since v1 published them without an owner.
- **The clock, the report, a sound's facts, a voice's state and the current music are the frame's to ask.** They follow the machine's audio device.
- **`audio_play` is not in binding 3.** `audio_play_ex` does all it did.
- **`audio_listener_set(nil)` gives the listener back to the game.** The binding tells a struct left out from one that is there.

**The exit holds:**
- A script's figure walks by its machine, stops on a step and survives a save.
- A sound starts on its exact frame.

**Nine guards** were broken. Eight were caught at once. The ninth, a listener that is given but passed on as none, needed a test of its own, and is now
caught. One of the eight first failed only to compile, and was broken again another way.

**Bar (Mac):** `zig build test` 3,821/3,831 (10 skips), null 3,803/3,813 (10), and `-Drhi=metal` 3,836/3,857 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 9: drawing, panels, words and input's writes (2026-12-24)

Binding 3 has 2D drawing, the widgets, screens laid out in content, words and languages, what is loaded, what a save lacked, input's
writes and the audio outputs: 90 more rows. 25 calls are left to bind, networking's 22 and the three asset requests.

**What the step settled:**
- **A value a widget may change is given and answered back,** as §11 says, and whether it changed follows it: `on, changed = foundry.ui_checkbox("Lamp", on)`.
- **A text to edit is given with its room in bytes,** `foundry.ui_text_field("name", text, 32)`. A text already longer than its room stops the script.
- **Words are asked for in 512 bytes, and once more when they are longer.** No string crosses above 16 KiB, which every binding holds to. Longer
  words are `nil, "limit"`, and a row that promises more does not build. The draft promised 64 KiB, and a test found it.
- **A message has at most 16 arguments,** each an integer, a number or a string, as Lua has it.
- **An integer whose largest value means "none" is `nil`:** a screen node's item, the chosen audio output, and now a hit's, an overlap's, a contact's
  and a character's ground triangle. Step 7 had left the triangle a number.
- **A rebinding that is in another's way answers three values:** `nil, "already_exists"`, and what it conflicts with.
- **The ledger learned what has no handle.** A context a script switched, and a pad it set rumbling, go back when it stops. A context that was already
  as asked is not the script's to undo.
- **An asset is acquired as often as it is asked for,** and the ledger counts, so that each reference is given back once.
- **What the player chose stays.** A rebinding, the language and the audio output are theirs, and a script that stops leaves them.

**A correction to §3's account: 265 calls for binding 3 and 100 withheld,** not 268 and 97. `ui_theme_resolve`, `ui_theme_push` and `ui_theme_pop` are
withheld. A pushed style stays for every later frame, the game's own too, and nobody would pop it when a script stops. A script's screen is dressed by
its layout and the game's theme.

**The exit holds:**
- A script's layout runs in English and in Georgian, and a language chosen by the script changes its words.
- A rebinding is written to the player's file with the `bindings` grant. Without it the answer is `refused`, and there is no file.

**What breaking the guards found:** a 16-bit integer was written and read as eight bytes, so a layer wrote over the fields beside it, and a signed
16-bit value past its range was let through. Step 8's calls had no 16-bit field, and nothing here had tested one. Every width now has its own read and
write, and one range check serves them all. A layer of -32768 or 32767 is taken, and one past either is refused.

**Twenty-seven guards** were broken, and a test now catches each. Some first slipped through or failed only to compile. They needed new tests: a
layer at the ends of its range, a pad the script stilled, a context the game already had on, and a check that every drawing and language row is the
frame's alone.

**Bar (Mac):** `zig build test` 3,832/3,842 (10 skips), null 3,814/3,824 (10), and `-Drhi=metal` 3,847/3,868 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 10: networking (2026-12-24)

v5's 22 calls are bound, for `update` only. Three calls are left to bind, the asset requests.

**What the step settled:**
- **A payload is not a string of words.** It has its own two kinds of parameter, up to 64 KiB each way, charged one instruction for 64 bytes. The
  16 KiB bound on every other string stays. The wire's 40-byte header comes out of the 64 KiB.
- **A session is in the ledger,** and is closed when its script stops, reloads or loads. A server that reloads drops its players, and its next tick
  makes another session.
- **A script may use its own sessions and their peers, and nobody else's.** The ABI keeps no owner, so the binding asks a peer's session and looks for
  that in the ledger. Another's raises `contract`.
- **A peer that has gone is an answer,** `nil, "stale_handle"`, and one that is going answers `nil, "refused"`. Neither is a fault.
- **A script with no session is told `end`,** and the host's one event queue is not touched, so it takes nobody's events. Two consumers that both hold
  sessions still take each other's, which is M125's.
- **An ending's `code` is a name,** and its `kind` says from which list. `index` is there only for a refusal, and `listen_endpoint` only while listening.
- **More than a channel carries stops the script that sent it,** since it is that script's mistake.

**The switch is `--script <package>`,** with `--serve` or `--join`. A package with no script running is refused at the start. What the two sides compare
names the package, so a markers sandbox and a courier's are not each other's peers.

**The comparison does not cover a script's bytes.** A compiled package names its `.lua` files, which lie beside it. A comment in the sandbox said
otherwise and is corrected. A hash would find an honest mismatch and stop nobody who lies, so a networked script checks all it receives, as `courier`
does. The guide has to say so (Step 12).

**Review found one hole, in `courier` itself.** It greeted a peer as soon as it read that it was admitted, and asserted that this worked. A client that
left at that moment, or was thrown out, was already going, so the assert stopped the script and ended the session for everybody. It now reads the
queue to its end first and greets whoever is still there. A test runs the real `courier.lua` against such clients, and failed before the change.

**The exit holds,** in `zig build sandbox-net-proof`, over loopback between separate processes:
- An honest courier plays its whole round beside one that sends eight forgeries, all refused, and then 60,000 bytes on a 1,024-byte channel.
- A client that promises larger parcels is refused before it is a peer.
- A lying authority is believed in none of its seven lies, and the honest courier finishes.

**Forty-four guards** were broken, in the binding, the ledger, the switch and `courier`, and all are caught.

**Bar (Mac):** `zig build test` 3,843/3,853 (10 skips), null 3,825/3,835 (10), and `-Drhi=metal` 3,858/3,879 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.
`sandbox-net-proof`, `sandbox-net-matrix` and `markers-boundary` pass too.

## Resolution — Step 11: background work (2026-12-24)

A script starts a job written in Lua, polls it and ends it, and asks for an asset ahead of need. Every entry of v10 now has a row or a
written reason, so the list of calls to come is gone from `calls.zig`.

**What the step settled:**
- **`job_start` takes exactly three arguments.** Bytes in are at most 1 MiB, as the answer is.
- **`job_poll` answers `"pending"`, `"succeeded", bytes` or `"failed", reason`.** The reason names the module, the line where Lua gives one, and the
  limit that was met. `limit`, `refused` and `unavailable` are `nil` and the name, as for every call.
- **Everything a job needs goes in as one block:** its module's name and text, and its bytes. Its answer and its VM's whole heap are the output. So the
  threads share no memory.
- **The heap (`job_heap.c`) takes and gives back a piece in the same few steps however broken up it is,** since a job cannot be stopped. Which piece it
  picks follows from sizes alone.
- **A module's text is read once for each VM.** An edit reaches jobs when the package reloads, and a job's module that does not compile refuses the
  reload, as any other file does.
- **An asset that arrives is the script's reference once,** whichever of the request and the asset it lets go first.

**A job's memory did not repeat, and now does (I9).** Lua hashes a key that is a table or a function by its address, which decides when a table is made
again and how long. The least heap for one job ran from 201,440 to 230,192 bytes with where the system had put it. A job near its limit could pass one
time and fail the next, and a tick would see it. `lua_ltable.c` and `lua_lstring.c` compile Lua's own two files unchanged, with pointers counted
from the start of the heap. **A script's main VM still hashes by address.** Step 12, which is about scripts at their limits, measures that and settles it.

**One thing Lua shared between threads** was `localeconv`, for the decimal point. It is fixed at the point, which is what Foundry's locale has.

**`abi/work.zig` changed, and the table did not.** Zeroing a job's output now happens on the job's thread. On the main thread, 4 MiB of it took more than
the whole budget for a start.

**What a start costs,** ReleaseSafe on the M5, paced, the whole script system at p95: 17 µs with no job, 43 µs with 4 bytes, 154 µs with 64 KiB and
1,742 µs with 1 MiB. The 500 µs budget therefore holds for what a tick would hand over, and **not for the largest input allowed**. The bytes are copied
twice, and the ABI's copy is part of its promise. The limit stays, because a mod may start one such job at a quiet moment, and the guide gives these numbers.

**Three consequences for the guide (Step 12):**
- 16 MiB, a mod's default for jobs, is room for three.
- A job let go before its tick keeps its place until that tick, so that no thread's timing decides a `limit`.
- Jobs of the frame side count against the same limit, and how many are in flight depends on the frame rate. A mod that starts jobs on both sides leaves
  room for its ticks.

**The exit holds:** four jobs are wanted on the four ticks after one, two of them failing. In all 24 orders of finishing, with none to four finished
before each tick, with a queue of no room and of one, and in 20 rounds on real threads, the state's hash is the same. Two jobs run at once on the pool, each
in its own VM. Outside the build, Apple clang's thread, address and undefined-behaviour checkers found nothing in the job's function on eight threads.

**Fifty-one guards** were broken. A test catches fifty of them, one after a new test: a piece that cannot grow must leave the free one after it alone. The
last, a row that ends a request without saying so, does not build.

**Bar (Mac):** `zig build test` 3,870/3,880 (10 skips), null 3,852/3,862 (10), and `-Drhi=metal` 3,885/3,906 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 12: hostile scripts and the guides (2026-12-24)

**A script that leaves something open in its frame now stops, and is told what.** The sweep found this. A host closes what a mod leaves open and, after
three such frames in a row, never calls its frame again. For a script, that lasted beyond the edit that mended it, with one warning. Now each row says
what it opens or closes, a row whose name says so and does not is refused by the build, and a frame that returns with a panel, row, scroll, popup, pushed ID,
disabled part or unrun screen is a `contract` fault that names the missing call.

**A frame had no `table` library,** though an update did. It has it now.

**Every VM's memory now repeats (I9),** which settles what Step 11 left. `job_heap.c` is `heap.c`, and a script's main VM has a heap of its own too, so where
the system puts its memory decides neither when it collects nor when it meets its limit. Three consequences:
- **The heap is twice the script's limit,** 16 MiB at the default, since pieces have heads and gaps. The limit still counts what Lua asked for. Pages are
  used only when touched. Windows counts all of it against what it has promised, but uses no memory for the rest.
- **A script's limit can be at most 256 MiB,** and more is refused when the VM is made.
- **A VM inside another's call counts from its own heap,** and the outer one's is put back after. A pool with no threads runs a job so.

**The sweep** (`engine/tests/script_hostile.zig`, `zig build script-hostile-test`) writes its scripts from `calls.zig`'s table, so a new call is attacked
without anybody adding it. An honest script runs beside them all.
- **Every call of the table, in every phase it has and every one it has not:** 1,842 scripts. 242 of the 264 calls are first shown to work with right values, or the test
  fails. The other 22 need a session, which that host has no network for, and `script_net.zig` has their hostile peers.
- **The 47 calls written by hand,** given anything. The test counts the library's functions, so one in neither list fails it.
- **Thirty-two scripts that do on purpose what they should not,** one or more for each group: another's entity, body and job, every limit filled, every
  hold taken, loops and memory without end on either side and in jobs, floods of messages, the player's controls and language.
- **After each,** the host runs on and nothing of the attacker's is left. At the end the neighbour's state is, by its hash, what it is after as many ticks alone.

Allocation failure at each point of the reader, the views, the imports and the jobs was already tested, in the steps that made them.

**A state that holds one table twice, or itself, cannot be carried over an edit,** as `scripting.md` §11 has it. The old code runs on, and the guide says so.

**The guides.** `script-mods.md` is rewritten for binding 3. `3d`, `figures`, `sound`, `interface`, `input`, `policy` and `networking` each have a Lua form.
`scripts/m49/guides.py` runs every Lua example in a real VM against the real table (`zig build script-guides`):
- **A package runs twice,** granted everything and then nothing, and is reloaded, saved and loaded. One that uses the network runs as a server and a client.
- **A fragment says in a comment where it belongs,** and one that does not fails. Every `foundry.<name>` on a page has to exist.
- **`step.tick` starts again at each launch, and `state` does not.** The first example compared them and waited hours after a load. The guide warns of it.

**Thirty-one guards** were broken: thirteen of the engine's and eighteen of the guides'. All are caught, three of them after a new test or a stricter one.

**The exit holds:** every Lua example in the guides runs, and no hostile script stops the host or its neighbour.

**Bar (Mac):** `zig build test` 3,878/3,888 (10 skips), null 3,860/3,870 (10), and `-Drhi=metal` 3,893/3,914 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 13: `gardener`, on Metal (2026-12-24)

**`sandbox3d` runs scripts, up to eight, in the `abi.Host` its native mods have.** `scripting.zig` is the one file that names `script`, and `scripting_absent.zig`
answers the same calls in a build with no Lua. A script needs no consent, and `FOUNDRY_SANDBOX3D_GRANTS` and `_LIMITS` name it as they name a native mod. A changed
script is taken before a tick, where none is running. F5 keeps each script's state as its storage, and F9 gives it back.

**`gardener` and its library `plants`** are §1's, with these decisions:
- **The garden brings its own floor,** south of M37's corner, since the room is full. **L** goes to the corner, and it is a walk south from there.
- **The panel shows a button only for what was granted,** where `tinker` shows all eleven and is refused. It starts with nothing in focus, so it takes no key from another mod.
- **The plant's shape is a job,** asked for one at a time and seen twenty ticks later. With no room for one, it asks again every twenty ticks and says so once.
- **The look at whoever is near uses the camera,** and moves only the picture, never the state.

**One engine fault was found and fixed.** `Rigs.contentChanged` stopped at the first rig that memory ran out for, and left the later ones pointing into assets the reload
had freed. Now it rebuilds or drops every rig and then returns the error. A half-built rig also gave back handles it never had, which is mended.

**The tests** (`zig build sandbox3d-gardener-test`, thirteen) run the staged scripts in `tinker`'s room: a replay to the bit at four frame rates and four orders of background work,
the round and the plant picked, a save loaded into a fresh run and saved again to the same bytes, no grants, every button, low limits, no room for a job, beside `tinker`
with neither changing the other, each of the seven files edited and half-written, a reload of every asset, a fault that leaves only entities, and the barrow carrying the player.

**The first timed runs in a window were over budget,** at up to 0.69 ms a tick and 0.62 ms a frame, though headless ones were not. Two things were done:
- **The engine:** every described call took its arguments' memory from Lua and left it to be collected, about a quarter of a frame's cost. What fits now goes in 4 KiB of the script's
  own record, for every script.
- **`gardener`:** who is near, each foot and the eyes take turns over four ticks, feet are left alone from more than 12 m away, and the animator is told only what changed. The
  run from nearby is new, so that the far view hides nothing.

**One test of Step 7's assumed a thread is done within three frames.** A busy computer failed it, 17 times in 36 under load. It now waits, and failed none of 36.

**Twenty-four guards** were broken, nineteen in the sample and `gardener` and five in the new memory. All are caught, three of the five only after stricter tests.

**In a build with no Lua,** the sample says once that the code does not run, holds no Lua symbol, and its other tests pass.

**The guides' nine Lua packages ran in this sandbox too,** headless, granted everything and then nothing. Their records say so.

**The Metal runs,** ten in a window from a ReleaseSafe install (`scripts/m49/runs.py`), all pass on the M5: no mods, every grant with every button pressed, the same from nearby, no
grants, low limits, beside `tinker`, `orbiter` and `plinth`, saved, restarted and loaded to the same bytes, edited live, and the tour.

| What | Budget | Measured |
| --- | --- | --- |
| The world's systems, `gardener`'s among them, p95 | 0.50 ms | 0.38 ms, and 0.42 from nearby |
| Its frame callback, p95 | 0.50 ms | 0.41 ms |
| The tick that starts a job, p95 (headless, before the savings above) | 0.50 ms | 0.29 ms |
| One replacement of its code, worst | 8 ms | 1.8 ms |

The first moves with the Mac's clock: from nearby, four earlier runs of the same code gave 0.32 to 0.50 ms. It holds every system in the world, so it is an upper bound.

**The owner saw it on 2026-12-24,** pressed every button and called the gardener over, and found it good. They asked about the lamp's two shadows: the hard one is the
sun's and stays, and the soft one is the lamp's own light, which the button switches. **The exit holds.**

`zig build test` 3,893/3,903 (10 skips), null 3,875/3,885 (10), and `-Drhi=metal` 3,908/3,929 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 14: Windows/Vulkan (2026-12-25)

**`gardener` runs on the PC as it does on the Mac.** `scripts/m49/windows.ps1` made Step 13's ten runs, and one that loads the Mac's save, from a relocated read-only install
on the Arc A750, each with and without validation. All 22 pass, and validation has nothing to say in any of them.

**The exit's hashes hold.** `gardener`'s replay gives 2025167613940211483 in each of four processes on the PC (ReleaseSafe twice, Debug with Vulkan and with null), and on the Mac. The tour's
four hashes are the same in both its runs. Beside `tinker`, the replay repeats on the PC with a value that is not the Mac's, which ADR-0013 allows.

**Saves cross both ways.** The Mac's save re-saves on the PC as the same bytes, and the PC's does on the Mac.

| What | Budget | Measured on the A750 |
| --- | --- | --- |
| The world's systems, `gardener`'s among them, p95 | 1.00 ms | 0.25 ms, and 0.46 from nearby |
| Its frame callback, p95 | 1.00 ms | 0.29 ms, and 0.54 from nearby |
| The tick that starts a job, p95 (headless) | 1.00 ms | 0.39 to 0.56 ms |
| One replacement of its code, worst | 16 ms | 3.6 ms, and 5.0 under validation |

The worst single tick that started a job took 30 to 42 ms, against 7.8 ms on the Mac. *(Step 15 found why: it is the game's first tick.)*

**A host with no scripts is not measurably slower than M48's.** A first comparison said 0.15 ms slower, so a second gave eight turns to each of four installs: M48's, an exact copy of it, this
program among M48's files, and this one. Their middle medians are 1.76, 1.84, 1.68 and 1.84 ms. The copy differs from M48 as much as this build does, and the 7 ms worst frame is in M48's runs too.

**Every windowed run ends in a crash that is not Foundry's.** Intel's driver 32.0.101.9261, installed on the PC after M48's runs, faults inside `vkDestroyDevice` in a process that has presented a
frame. It comes after the sample has stopped and saved, and only the exit code shows it.
- All four samples do it, and so does M48's build, which ended cleanly on the driver before.
- A C program of about a hundred lines with no Foundry code does it too, and validation finds nothing wrong with it.
- Leaving out that one call ends cleanly; leaving out any other part of the teardown does not.

The script accepts exactly this crash, only when asked (`-KnownDriverCrash`), and counts it.

**Foundry works around it, as the owner decided the same day.** On Windows, with Intel's driver of exactly that version, a device that has presented is emptied as before but not destroyed. Its
instance and the Vulkan library stay with it, since the driver's threads may be running in them, and the system takes all three back when the process ends. Any other driver is treated as before.
The match is plain data in `selection.zig`, tested on every machine, and five ways of getting it wrong all fail that test. A process that opens and closes several windows leaves one
empty device behind for each. When Intel mends it, nothing has to change here; a later version that still faults has to be added by name.

**With it, no run ends in the crash.** All 22 windowed runs pass again without `-KnownDriverCrash`, on a virtual display this time, with the same hashes, the Mac's save as the same bytes and every
budget held. `sandbox`, `room` and `court` exit cleanly, with nothing from validation. The Vulkan suite passes, 4,170/4,200 (30 skips). The ReleaseSafe suite was not run again.

**The window tests failed first, for another reason.** RivaTuner Statistics Server hooks presenting programs on that PC, and asks for swapchain settings Foundry never does. Three tests failed on its
validation messages and three crashed inside its hook. With window hooks kept out of the test's own process, ten pass and one, which needs a person, skips, three times of three.
The driver's crash is not that hook's: the C program still crashes with it kept out. A Windhawk mod was still loaded there, and was not ruled out.

**Two test faults, neither the engine's:**
- `sandbox-net-proof` wanted the forger to leave by an ordinary close. Its script is stopped with input unread, and Windows reports that as a reset, as `networking.md`'s Step 3 says a system may.
  The check takes either now, and still wants all eight forgeries refused and nothing moved.
- The null suite failed once, when two test programs were silent for over a minute while the PC ran other work at high priority. Each passed alone, and then the whole suite passed.

**Suites on the PC:** ReleaseSafe with the real DLLs 890/896 (6 skips), Debug with Vulkan 4,169/4,199 (30, before the workaround), Debug with null 3,867/3,886 (19), and `courier` as separate processes.

`zig build test` 3,894/3,904 (10 skips), null 3,876/3,886 (10), and `-Drhi=metal` 3,909/3,930 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, and `abi-v10-test` on Metal.

## Resolution — Step 15: M49 closed (2026-12-25)

**Every document this milestone touches says so.** `scripting.md` has dated notes in §§7, 8, 11, 12 and 15; ADR-0029's fifth decision and ADR-0105's note on the caller are answered;
and each design that left Lua to M49 names it done. ADR-0110 to ADR-0113 are implemented, each with what the building showed. `CLAUDE.md` §§4.1, 4.3, 5 and 9, the
roadmap, the README and the design index follow. The README still counted six versions of the table and 261 calls; there are ten, and 445.

**Step 14's slow tick is the game's first.** Measured again on the Mac, flat out and then at sixty ticks a second, the longest tick that starts a job is tick 0 both times, at about 6.8 ms,
when `gardener` makes everything it has. The next longest is 0.25 ms flat out, and 1.7 ms at real pace, where the processor rests between ticks and runs slower. So it is part of starting and not a
hitch in play. The PC was not measured again: that its 30 to 42 ms are the same tick is inferred.

**M49's exit, item by item:** `gardener` on both machines beside `tinker` (Steps 13 and 14); without grants and under low limits (13); the same at any frame rate and in any order of background work (11, 13);
an edit replaces it whole or not at all (4, 13); a fault leaves only entities (3, 13); two processes over a session (10); bindings 1 and 2 and every table untouched (their own tests and pins); every call bound
or explained (11); and the guides' examples run (12).

`zig build test` 3,894/3,904 (10 skips), null 3,876/3,886 (10), and `-Drhi=metal` 3,909/3,930 (21).
These also pass: `zig fmt`, all four `check` variants, the four samples' thirty-frame runs, `fdt-check`, `abi-v10-test` on Metal, and the guides' 151 checks and 19 Lua examples.
