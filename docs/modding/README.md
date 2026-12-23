# Modding Foundry

**Status:** Tier 1 (content mods) works as of M3, 2026-09-05. Tier 3's C ABI and native
library lifecycle work as of M7, 2026-09-09. Tier 2 (script mods) works as of M8,
2026-09-12. **All three tiers are built**, and 3D is moddable as of M25 ([`3d.md`](3d.md)). This directory documents what a mod author can
actually do today, and says plainly what is not built.

Modding is a fundamental feature of Foundry rather than something added later
(`CLAUDE.md` §5). That is a claim about *architecture*, not about features: the mod system
proper is M7, but the disciplines that make it possible are in force from the first commit,
because they are the ones that cannot be retrofitted.

---

## The three tiers

Listed in order of how many people will use them, which is the inverse of how much power
they grant.

| Tier | What it is | Status |
| --- | --- | --- |
| **1 — Content mods** | Data only: items, entities, rules, text, assets. No code, no compiler, no sandbox. | **Works.** See [`content-mods.md`](content-mods.md). |
| **2 — Script mods** | Sandboxed, hot-reloadable code against the public API; script faults are contained. | **Works.** One restricted Lua 5.5.1 VM per package, bounded memory, instructions and engine calls, a 40-call binding over `FoundryApi_v2`, and code you can replace while the game runs — the state and the entities carry across. See [`script-mods.md`](script-mods.md). |
| **3 — Native mods** | Dynamic libraries through the C ABI. Full speed, full power, no sandbox. | **ABI and loader work.** `foundry.h` is installed to `<prefix>/include/` and compiles as C99 and C++. `FoundryApi_v1` has 135 calls: content, records, packages, schemas, assets, world, rendering, UI, audio and collision. `FoundryApi_v3` (M14) adds reading and, with the host's grant, changing the player's mod selection and profiles, plus content themes and the game widget set, for 164 calls. `FoundryApi_v4` (M15) adds authoring — reading, editing, saving, compiling and previewing a content package — for 211, and Foundry's own editor is built on those and no others. `FoundryApi_v5` (M16) adds sessions over the host's network service — grants, channels, peers, the baseline, commands admitted by tick and complete state — for 233. `FoundryApi_v6` (M25) adds 3D — retained instances and lights the host draws, the camera read, the transform hierarchy, and 3D collision queries, bodies and characters — for 261. `FoundryApi_v8` (M45) adds input, read-only and as the tick sees it — keys, the mouse, gamepads and actions — for 275 ([`input.md`](input.md)). `FoundryApi_v9` (M47) adds saves — a component saved by its field layout, its converters, a package's own storage and the package report — for 293 ([`design/saves.md`](../design/saves.md)). `FoundryApi_v10` (M48, not yet frozen) adds 152, for 445: what the host lets a mod do ([`policy.md`](policy.md)), geometry, particles and lights ([`3d.md`](3d.md) §7), navigation and animation ([`figures.md`](figures.md)), sound and music ([`sound.md`](sound.md)), panels and words ([`interface.md`](interface.md)), and changing the controls ([`input.md`](input.md) §5). A native-capable host loads the library after content. See [`native-mods.md`](native-mods.md), [`3d.md`](3d.md), [`networking.md`](networking.md), [`authoring.md`](authoring.md) and [`design/public-abi.md`](../design/public-abi.md). |

Tier 1 is first on purpose. It is where most mod value actually lives, and its requirements
constrain the content model and the serialization format in ways that are impossible to add
afterwards.

## What makes a mod survive

Four decisions, made before there was anything to mod, that a mod author benefits from
without ever reading about them.

**Content is identified by a name, not a position.** `foundry:item.torch` is a string you
can read, grep for and type. It is hashed to a number at build time, and that number depends
on the string and nothing else — not on load order, not on where the record sits in a file,
not on which mods are installed. This is Invariant I2, and it exists specifically to avoid
the load-order-indexed identity that makes large mod lists fragile in other engines.

**An asset's identity is a content ID too, never its path** ([ADR-0021](../adr/0021-asset-identity.md)).
A mod replacing a texture says which texture, by ID. It does not have to reproduce the base
game's folder structure to be found, and the base game can reorganise its own directories
without breaking anything. Your files live wherever you like.

**The base game is package zero.** Foundry's own content is compiled by the same tool, into
the same format, and loaded by the same call yours is. There is no privileged path — no
faster route the engine takes for its own content and denies to you. That is Invariant I3,
and the reason for it is simple: a path we are always on ourselves is a path that works.

**Everything that crosses a boundary is versioned** (I8). Schemas carry a version, the
package format carries a version, and a schema can grow fields without invalidating content
written against the older one.

## What is *not* built yet

Being honest about this is more useful than a feature list.

* **A mod takes effect at the next start, not while the game runs.** Discovery, manifests,
  load order and the manager itself all work as of M14: every package carries a `foundry:mod`
  record naming itself ([ADR-0027](../adr/0027-mods-are-content-packages.md)), a host reads
  every package in its content directory, the order is a stable topological sort that keeps
  your ordering wherever the dependencies permit, and the room sample has a screen (**M**)
  that lists your mods, reorders them, shows record-level conflicts and saves an ordered
  profile. What that screen does *not* do is apply the change immediately: a selection is
  written to a profile and read at the next launch, deliberately
  ([ADR-0040](../adr/0040-ordered-profiles-applied-at-next-start.md)), because loading and
  unloading content underneath a running world is a different problem from choosing it. The
  sandbox has no such screen and reads an environment variable of content IDs instead.
* **`@patch` and `@remove` parse and are then refused.** Their syntax is frozen, deliberately
  and early, so that content written later does not have to change. Their semantics are not
  implemented, and a mod using one is told so rather than having it quietly ignored —
  because a mod that appears to load and does not work is the worst outcome available.
  Overriding a whole record works today.
* **Script state does not survive the process, and a script's binding is deliberately small.**
  State crosses a reload; it is not a save format. Binding 1 reads content and the world and
  spawns or removes what the package owns — no component writes, input, rendering, UI, audio or
  collision, because a capability becomes public before it becomes script-callable. One file
  per package, no imports, and no enabling or disabling a package without a restart.
  [`script-mods.md` §12](script-mods.md) is the full list. *Since M47 (2026-12-22), binding 2
  saves a script's state with the world and reads and writes record components declared in
  content; see [`design/saves.md`](../design/saves.md) §6.*
* **Instances of a component type a mod registers are not saved or built from content — yet.**
  The engine reads a component through the type's own serializer rather than by casting its bytes,
  which is what lets it show a type it was never compiled against. A native type registered
  through the ABI supplies no serializer, so it holds runtime state and behaviour, and
  `world_component_type_savable` says false before you find out the hard way. The additive fix
  is a later descriptor with serializer slots; nothing about today's shape blocks it. *Since M47
  (2026-12-22) it exists: `FoundryApi_v9`'s `world_register_saved_component` saves a native
  type by its field layout, and a script's is a record component declared in content
  ([`native-mods.md`](native-mods.md) §1).*
* **No signing and no trust model.** A content package is data and is validated as untrusted
  input. A script runs in a sandbox, but that sandbox is a **fault** boundary — it contains a
  script's own mistakes, not an unknown defect in the runtime underneath it. Native code is
  neither sandboxed nor contained. M48's grants are a host's consent, not containment. Nothing here
  is a security boundary yet.

## Where to go next

* [`content-mods.md`](content-mods.md) — write one, compile it, load it.
* [`script-mods.md`](script-mods.md) — write one Lua file, run it on the world's tick, and
  edit it while the game is running.
* [`native-mods.md`](native-mods.md) — build a C99 library against `foundry.h`, register a
  component and system, and load it through a native-capable host.
* [`policy.md`](policy.md) — what a native mod may do: grants, limits, holds and jobs. Read it
  before any of the next five.
* [`3d.md`](3d.md) — 3D objects, lights and bodies, from content and from C.
* [`figures.md`](figures.md) — somebody who finds a way, walks it, and is animated.
* [`interface.md`](interface.md) — a mod's own panels, in the player's language.
* [`sound.md`](sound.md) — sounds on an exact frame, sounds in the world, and the music.
* [`input.md`](input.md) — an action of a mod's own, and changing what the player's keys do.
* [`networking.md`](networking.md) — sessions between machines.
* [`editor.md`](editor.md) — Foundry's own content editor: the roots it is granted, the
  workflow from an empty directory to an installable `.fpk`, and what it cannot do.
* [`authoring.md`](authoring.md) — read, edit, save and compile a content package through
  `FoundryApi_v4`, which is what Foundry's own editor is built on and nothing else.
* [`../design/content-schemas.md`](../design/content-schemas.md) — the `.fdt` format and the
  content model, in full.
* [`../design/assets.md`](../design/assets.md) — how assets are identified and loaded.
* [`../adr/`](../adr/) — why each of these decisions was made, and what would make us
  revisit it.
