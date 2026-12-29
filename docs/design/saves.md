# Design: M47 — Saves II: saved mod components, versioned migration, a mod's own storage and the package set per save

**Status:** Accepted 2026-12-19, when the owner asked to begin (proposed 2026-12-18). All nine steps are done: M47 is complete (2026-12-22, tag `m47`).
**Date:** 2026-12-18
**Baseline:** `78a9d6c`, tag `m46` (pushed). M0–M46 are complete. M45's headphone unplug is
held for M48 and touches nothing here.
**Decisions:**
- **Constraining it:**
  - I1, I2, I6, I8 and I9; ADR-0005 (handles and content IDs) and ADR-0010 (type-erased
    components with runtime-registered types);
  - ADR-0004, ADR-0026 and ADR-0090 (one public table, published by version);
  - ADR-0027 and ADR-0040 (mods are packages; a player's selection is a profile applied at the
    next start);
  - ADR-0028 and ADR-0029 (restricted Lua, reached only through the table);
  - ADR-0031 (settings are not content), and `entity-storage.md` §9 (`.fsav`).
- **Proposed:**
  - [ADR-0102](../adr/0102-a-save-carries-its-package-set-and-each-mods-storage.md): a save
    is a world plus the package set it was written under and each mod's own storage, in `.fsav`
    version 2. A load reports how the set differs and loads what this build can.
  - [ADR-0103](../adr/0103-a-component-migrates-by-registered-converters.md): a component
    type whose schema changed in a non-additive way migrates through converters registered per
    old version, walked in order. Zig types convert values with the settings' converter shape,
    moved into `data`. A native mod converts into its own struct, and a script in Lua.
  - [ADR-0104](../adr/0104-mod-components-are-saved-by-layout.md): a native mod's component
    is saved through a field layout it registers, offsets into its raw C storage. A script's
    component is a **record component**, declared in content, whose layout the engine computes.
    Both are published in a new `FoundryApi_v9`, so M48's table becomes v10.

## 1. Purpose and boundary

The roadmap's row is the contract:

> M47 | Saves II | Saving component types registered by native mods; versioned migration; also
> script-defined components and saves, a mod's own storage, the package set and load order kept
> per save, settings migrations, and whether `f64` stays a field type

**What exists to save.** M4 built `.fsav`: a world on disk, its schemas carried with it, its
entity handles kept exactly, and a reader that trusts nothing (`entity-storage.md` §9). It has
four gaps, and each is a line of this row.
- **A mod's components are not saved.** A type a native mod registers is raw C storage, and the
  table says so: `world_component_type_savable` answers false, "raw C storage has no serialized
  form the engine could invent for it". A script cannot register a component at all.
- **A changed component cannot be read.** Appending a defaulted field works, since the reader
  lays the old block against the schema it was written with. Renaming, retyping or splitting a
  field makes the type "disagree with the save", and its components are skipped.
- **A mod keeps nothing.** A native mod has nowhere to put a counter that is not on an entity. A
  script's state table survives a reload but not a restart: "the snapshot is not a save format"
  (`scripting.md` §11).
- **A save does not know what it was written under.** It names component schemas, never the
  packages. A save loaded with a mod missing silently loses that mod's components, and nothing
  can say why.

**The runnable result:**
- **sandbox3d, F5 and F9:** the orbiter, the consented C99 mod, now on v9, saves its spinning
  body's component and a storage record of its own, and both come back after a restart.
- **The package set is kept with each save:** with the orbiter disabled, F9 says the save was
  written with `orbiter:content` 1, which is missing now *(2, as built: the orbiter's package
  went to version 2 with its component; Step 6)*. It loads the rest, keeps the
  orbiter's storage for a later save, and says what it dropped.
- **Migration, both ways:** an orbiter save written at the component's first version (a
  committed fixture) loads into its second, through the mod's own converter. The M34 pacer save,
  `.fsav` version 1, still loads.
- **The 2D sandbox, F5 and F9:** the scripted encounter keeps a record component on each beacon
  it lit, and its state table, across a restart.

**The exit:**
- the orbiter's component and storage round-trip on macOS/Metal and Windows/Vulkan;
- a save written on the Mac loads on Windows and re-saves byte for byte;
- the fixtures migrate;
- a save with a missing package reports the difference and loads;
- the encounter's component and state round-trip;
- every refusal of §12 is named and tested.

**In:**
- `.fsav` version 2: sections for the world, the package set and each package's storage;
  version 1 still read;
- component migrations, and `data.Migration` shared with settings;
- layout-described components: a native layout, and record components declared in content;
- a mod's own storage;
- the package set and load order per save, with the difference reported;
- script components, and a script's state saved;
- `FoundryApi_v9` and the Lua binding over it;
- the answers to "settings migrations" and "whether `f64` stays".

**Not in, each with its owner (rule 17):**
- **Merging a save into a live world** (`entity-storage.md` §13, question 5): M60, Streaming, since
  2026-12-22, when the owner moved it there. As written: M103, Prefabs,
  which instantiates nested scenes into a populated world. That is the same remap.
- **Applying a save's package set as a profile,** "load with this save's mods": M50, which
  brings the mod screen and profiles to a 3D sample. M47 reports the difference, and a profile is
  already the way a set changes (ADR-0040).
- **Save slots, thumbnails and a save screen:** M50's save game.
- **Cloud and platform saves:** M147, Services.
- **Saves through the network authority:** a server's world is the authority's, and a saved
  session is M55's question if it ever arises. Nothing here assumes a single player.

## 2. What exists

- **`scene/save.zig`, `.fsav` version 1** (986 lines):
  - a 72-byte header with nine sections: types, slots, free list, owners, fields and strings;
  - writes in a fixed order (types by handle index, components in dense order), so two saves
    of one world are byte-identical;
  - reads in two passes, everything validated before anything is applied;
  - a type the build lacks, has no deserializer for, or whose schema disagrees, is skipped and
    counted (`Summary.skipped_types`).
  - Version 1 is the only version: any other is `SaveUnsupportedVersion`.
- **`scene/component.zig`:** a `ComponentTypeInfo` with `size`, `alignment`, optional
  `construct`/`destruct`, and an optional `serialize`/`deserialize` pair. `savable` needs both.
  `derive.zig` generates the pair for a Zig struct, and `World.registerSchemaType` takes a
  schema's info.
- **The public table:**
  - `world_register_component` takes a `FoundryComponentDesc`: schema, name, size, alignment,
    construct and destruct;
  - `world_component_bytes` hands the registering mod its raw storage;
  - `world_read_component` reads a savable component as a record, and refuses a native one.
  - v8 has 275 calls and is frozen.
- **The orbiter** (`samples/sandbox3d/testdata/mods/orbiter/orbiter.c`) is a consented C99 v8
  mod: instances, a hierarchy, a light, a solid body and a spin action. It registers no
  component. sandbox3d's F5 and F9 save and load its world (`orrery.zig`), logging a hash.
- **The script host** (`engine/src/script/`) reaches the engine only through the table. A
  package's `state_version`, `init`, `update` and `migrate` carry a bounded value tree across a
  reload (`scripting.md` §11). The 2D sandbox's `encounter.lua` lights beacons, and keeps
  `next_tick`, `lit` and `owned` in its state.
- **Settings migrate already.** M14 Step 3 gave `app.settings` a chain of
  `Migration { from: Schema, convert }` over field values, with old-file fixtures and the old
  file kept once (`distribution.md` §6's note). The court walks three of them, v1 to v4.
  `bindings.fset` and the profiles use the same envelope at version 1.
- **`f64`** is a field type in `data`, `FOUNDRY_FIELD_F64` in the header since v1, and a
  `derive.zig` mapping. No package in the repository uses it.

## 3. The save, version 2 (`scene`, ADR-0102)

**One file, three kinds of section.** Version 2 keeps version 1's world exactly: the same
header fields and sections, laid out and validated the same way. It adds two sections at the end
of the header, so a world inside a v2 file is a v1 world plus what surrounds it.
- **The package set:** a field block of the engine schema `foundry:save_packages`. It lists each
  package in load order, base first: its content ID, its spelling, its version, whether it was
  a native mod, and its storage, if any.
- **The storage:** each package's own storage (§7), in load order: a version, a schema ID and a
  field block laid against the schema carried with it.

**`scene` writes them, and knows no mods.** `scene` sits at L3 with no `mod` below it. So
`World.save` takes the package set as plain values, given by the host, which knows its packages
(`app`). An `Extras` value carries the list and the storage. `scene` encodes what it is given and
interprets none of it. On read, it hands the same values back with the world.

**Why one file, not a world beside a manifest.** A save is copied, mailed and attached to bug
reports. Two files that must travel together are a save that gets separated. The package set is
small, and a section costs nothing.

**Reading:**
- **Version 1** files (M4 to M46) read as before. They report an unknown package set, and no
  storage.
- **Version 2** files read their sections with the version 1 rules: bounded counts, offsets
  inside the file, UTF-8 strings, the package list's IDs matching their spellings, no package
  twice, and storage only for a listed package.
- **A future version** is `SaveUnsupportedVersion`, and `versionOf` still says which.

**Writing** is deterministic, as version 1 is: packages in the load order given, storage in the
same order, and the world as before. Two saves of the same world and extras are byte-identical,
on any machine, which Step 8 proves across the Mac and the PC.

## 4. Migration (`data`, `scene`, ADR-0103)

**What needs no migration stays that way.** The registry already allows a schema to grow
additively: new fields, each optional or defaulted. The reader lays an old block against the
schema the file carries, and a field it lacks takes its default. That covers most changes, and
it costs a mod nothing.

**What does need one:** a rename, a retype, a split, a unit change, or a field whose meaning
moved. The schema's `version` says so: a type registered at version 3 that finds version 1
components in a file asks for converters.

**A converter is registered per old version, and the chain is walked.** `data.Migration`, moved
from `app.settings`, keeps its shape: `{ from: Schema, convert }`, where `convert` turns the old
schema's values into the next schema's. A component type registers its list, oldest first. The
reader decodes each old block into values against the file's schema, walks the chain from the
file's version to the build's, and encodes the result against the build's schema before the
type's own deserializer sees it. Settings keep using the same type, so one migration shape
serves preferences and saves alike.

**Who converts:**
- **The engine's own types,** in Zig, over values. `foundry:animator` v1 to v2 already happened
  additively (M35), and nothing needs a converter today. The mechanism is tested with test types.
- **A native mod** registers a converter that receives the old component as a `FoundryRecord`,
  readable by the record calls it already has, and writes the new component's raw struct
  directly (§5). A mod knows its struct, and building a record through the table would be a
  second struct for no gain.
- **A script** converts in Lua: a `migrate` per component type receives the old fields as a table
  and returns the new ones (§6).

**What a missing converter means.** A type whose chain cannot reach the build's version from the
file's is skipped, as today, and counted apart as `unmigrated_types`. "Unknown" and "known but no
way across" are different reports, and a mod author needs to see the second.

**A converter cannot reach the world.** It receives one component and returns one. It cannot see
another entity, spawn, or read the clock, so migration stays a pure function of the file (I9). A
converter that fails, or returns a value that does not fit the schema, skips that type and is
counted. It never half-applies, because the reader's two passes validate first.

## 5. Native components, saved by layout (`scene`, `abi`, ADR-0104)

**The mod describes its struct.** A native component is raw C storage, and the engine cannot
guess which bytes mean what. So a mod that wants its type saved registers a **layout**: for each
field of the schema its package declares, the offset of that field in its struct.

```c
static const FoundryFieldLayout spin_layout[] = {
    { FOUNDRY_STR("speed"), offsetof(OrbiterSpin, speed) },
    { FOUNDRY_STR("turns"), offsetof(OrbiterSpin, turns) },
};
```

`world_register_saved_component` takes the v8 descriptor plus that array, and an optional
converter list (§4).

**Only fixed-size fields have an offset.** A C struct holds `BOOL` (one byte, 0 or 1), the
integer and float types, `ID` (a `u64` content ID), and `NESTED` blocks of those. `STRING` and
`LIST` need storage the struct does not own, so a layout naming one is refused. An entity is a
`U64` field holding `FoundryEntity`'s bits, and it stays correct across a load because handles
are kept exactly (`entity-storage.md` §9). This is a design limit, not a deferral: variable data
a mod keeps belongs in its storage (§7), or in content its component names by ID.

**Registration validates, because the mod is untrusted:**
- every field of the schema has exactly one entry, and no entry names a field the schema lacks;
- every offset plus its field's size fits in `size`, and is aligned to the field's alignment;
- no two fields overlap;
- the schema is the one the mod's package declared, which the v8 call already checks.

Each refusal is a named result (§12), and the type is not registered.

**The engine serializes it.** From a layout, `scene` builds the `serialize`/`deserialize` pair a
Zig type gets from `derive.zig`. It reads each field at its offset into a field block, and writes
it back the same way. The mod's code never runs during a save or a load. Its bytes are read
under the layout it declared and checked as any untrusted value is: a `BOOL` that is not 0 or 1,
or a non-finite float, refuses the save with `ComponentNotSerializable`. Its converter runs only
for a migration.

**What this gives the table for free.** `world_component_type_savable` now answers true for a
layout type, and `world_read_component` reads it as a record. A tool or another mod can inspect a
native mod's component without its header, as any savable type allows.

## 6. Script components and a script's saves (`scene`, `script`)

**A record component is declared in content.** A script cannot hand the engine a C struct, and
the restricted runtime should not have to. So a package declares a component type as a record:

```
@schema sandbox:lit { lit_at i64  colour id }
foundry:component_type sandbox:lit { schema sandbox:lit }
```

`scene` registers each `foundry:component_type` it finds in a world's store, with a layout it
computes: fields in schema order, each at its natural alignment, with the same fixed-size limit
as §5. Its storage is that packed struct, so it is iterated, queried and saved like any other
type. No code registers it, which makes it the first component type a package can add with no
code at all (I6).

**Reached through the table, by field.** v9 adds `world_component_get_*` and
`world_component_set_*` by field index for any layout type, so a script, a native mod or a tool
reads and writes one field without the struct. The record calls' index rules hold. The Lua
binding wraps them: `foundry.component_set(entity, type, "lit_at", tick)`. A script still owns
only the entities it created, which binding 1 already enforces.

**A script's state is saved as its storage.** At a save, the host asks the script manager for
each running package's state, the bounded value tree §11 already copies out for a reload. That
tree, written in a canonical encoding, becomes the package's storage (§7), under its
`state_version`.
- **At a load,** the manager hands each package its saved state. When the version differs, the
  package's own `migrate` runs, as at a reload. A package whose state was never saved starts
  from `init`.
- **The encoding** is §11's tree written depth-first, keys in §9's order, and it is versioned
  as a storage schema of its own, `foundry:script_state`. This revises §11's "the snapshot is not
  a save format", deliberately.

**A script's component migrations** are a `migrations` table in the script's returned module,
keyed by component type and old version. Each entry is a pure function from the old fields to
the new ones, run in the restricted environment with §9's quotas.

## 7. A mod's own storage (`scene`, `abi`)

**One record per package, of a schema the package declares.** A mod that wants state not tied to
an entity (a launch count, a quest log's flags, a seed) declares a storage schema in its package
and registers it, with a layout, as it registers a component. The engine keeps one instance per
package.
- `mod_storage_register(self, schema, layout, converters)` registers it;
- `mod_storage_bytes(self, …)` hands the mod its raw struct, as `world_component_bytes` does.

The save writes it in the package's section, and a load fills it before the mod's next update.
It migrates as a component does, and it is bounded: 64 KiB of struct per package, so a mod's
storage cannot bloat every save.

**Storage of a package that is absent is kept.** When a save written with the orbiter loads
without it, the orbiter's storage section is kept as bytes, schema and version, untouched, and
written into the next save. A player who disables a mod for an evening and saves does not lose
that mod's progress for good. Its *components* are not kept: they belong to entities, and an
entity whose type is unknown cannot be carried without a remap. That loss is reported (§8).

**A script's storage is its state** (§6). A script that wants more structure keeps it in its
state table, which is already versioned.

## 8. The package set and load order per save (`scene`, `app`)

**The host gives the set; the engine compares it.** `app` knows the loaded packages in load
order, with their versions and whether each was a native mod. `Engine.packageSet()` returns that
list, and a host passes it to `World.save`. At a load, `scene.save.compare(saved, current)`
returns a `PackageReport`:
- **missing:** in the save, not loaded now;
- **added:** loaded now, not in the save;
- **changed version:** present in both, at different versions;
- **reordered:** the common packages appear in a different order. Load order decides overrides,
  so a reorder can change content even when the set is the same.

**Loading goes ahead; the report says what that means.**
- A missing package's components are skipped, as today, and counted against that package by
  schema namespace. Its storage is kept (§7).
- Content a save names by ID that this set does not have resolves to nothing, as a stale ID
  always has.

The engine refuses nothing for a difference. Whether a game warns, asks or refuses is the game's
policy. sandbox3d logs the report and loads, and M50 brings the screen that offers to switch
profiles.

**What the report never contains:** paths, user names, or anything about where a package was
found. A save is shared, and its package list carries only what a manifest already publishes.

## 9. Settings migrations, and `f64`

**Settings migrations: answered by M14.** The row's item came from `distribution.md` §12's
deferred list, "settings migrations once a second schema exists". M14 Step 3 built them before
this milestone was numbered: a chain of converters over field values, old-file fixtures, and the
original kept once. The court has walked three of them since. M47's only change is to move
`Migration` from `app.settings` into `data`, so settings and saves share one converter shape
(§4). `app.settings` re-exports it, and no caller changes. The close records the item as
answered, with the dates.

**`f64` stays.** `content-schemas.md` §13's second question asked whether `f64` earns its place,
"cheap to remove now, impossible once a package uses it".
- **No package uses it, but it is published.** `FOUNDRY_FIELD_F64` has been in the header since
  v1. A compiled mod may switch on it, and removing a published constant breaks the one
  compatibility promise the table makes.
- **It has honest uses:** a tool's accumulated time, a large world's coordinate, a statistic
  that must not lose precision across a long save. I9 asks for no fast-math and no wall clock,
  not for `f32` alone.
- **It costs nothing:** the layout, the codec, `derive.zig` and the save already handle it, and
  §5's layouts accept it.

So the question closes as "kept", with this reasoning written into `content-schemas.md`.

## 10. The public table: `FoundryApi_v9`

**M47 publishes its calls itself, as M27 and M45 did.** Saving a native mod's component is
reachable only through the table, so the milestone that builds it must publish it. v9 is v8
unchanged followed by M47's calls, frozen at M47's close. The renumbering follows ADR-0090's
precedent: M48 becomes "Public API v10", and M49 binds "v6 to v10".

**The calls,** about fourteen, each validating as every call does *(eighteen as built, 293 in
all; Steps 4–5)*:
- `world_register_saved_component`: a v8 descriptor, a layout and converters;
- `world_component_get_bool/i64/u64/f64/id` and `world_component_set_*`, by field index, for any
  layout type. Integers are widened to 64 bits at the boundary, as the record calls do;
- `mod_storage_register` and `mod_storage_bytes`;
- `save_package_report`, the last load's report, as counts and a cursor over its entries.

**What does not enter:** writing or reading a save file. That is the host's act, with its own
user-data root and policy. A mod is told a load happened through its storage and its components,
not handed the file.

## 11. Platform assessment

- **Nothing here is platform code.** Saves are bytes written in a fixed order with
  little-endian integers. The only platform question is whether the bytes are the same
  everywhere, and that is what Step 8 proves.
- **Windows/Vulkan:** the orbiter is a DLL there, built by `zig cc`. A C struct's layout under
  MSVC's ABI and the Mac's could differ in padding, which is exactly why the layout is the mod's
  `offsetof`, never an assumption. Step 8 runs the orbiter's save on the PC and loads the Mac's.
- **Linux:** nothing differs from Windows (the same `zig cc` and C ABI rules), and 3d.md §10.2's
  triggers are not met. No Linux run is needed.

## 12. Verification

**Tests:**
- **The format:**
  - v2 round-trips byte for byte, and v1 fixtures (the M34 pacer save) still read;
  - every single-byte change to a v2 file is a test, as for v1;
  - each refusal is named: a package listed twice, an ID that does not match its spelling,
    storage for an unlisted package, a storage block past its bound, and a section outside the
    file.
- **Migration:**
  - a chain of two converters walks v1 to v3;
  - a gap in the chain counts `unmigrated_types`;
  - a converter's failure skips its type and leaves the world as the first pass found it;
  - settings still migrate through the moved type, and the court's fixtures still load.
- **Layouts:**
  - each refusal: a missing field, an extra entry, an offset past the size, misalignment, an
    overlap, and a `STRING` or `LIST` field;
  - a layout type serializes as a derived Zig type of the same shape does, byte for byte;
  - a `BOOL` that is not 0 or 1, or a non-finite float, refuses the save.
- **Record components:** registered from content, queried, saved and loaded; a
  `foundry:component_type` naming a schema with a string is refused at its line by `fpack`.
- **Storage:** round-trips; an absent package's storage is kept across a re-save; the bound
  refuses.
- **The package report:** each difference, alone and together; a v1 file reports "unknown".
- **The table:** each new call in `abi-test`, including untrusted input (bad indices, a type of
  another mod, a layout that lies), and a C99 consumer that sees only `foundry.h`.
- **The script binding:** a component set and read; state saved and restored; `migrate` run on a
  version change; quotas holding in a component migration.

**Determinism:** two saves of one world and extras are byte-identical; a save, load and save is
byte-identical; and the Mac's save re-saves on Windows unchanged.

**Guards, each broken once and seen to fail:** the layout's checks, the chain walk, the
storage keep, the package comparison, and the BOOL check.

**Runs:**
- sandbox3d's F5/F9, scripted with `FOUNDRY_SANDBOX3D_KEYS`, with the orbiter, without it, and
  from the fixture;
- the 2D sandbox's F5/F9 with the encounter;
- each on Metal, and the orbiter's on Windows/Vulkan.

**Budgets (ReleaseSafe):** saving and loading sandbox3d's world with the orbiter within 2 ms on
the M5, which is a few times today's world-only save. A save is not a frame's work, but a
quicksave that hitches is a bug a player sees.

## 13. Implementation order — nine steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit.
There is no automatic chaining.

### Step 1 — `data`, `scene`: `.fsav` v2 and migration
§3 and §4: the v2 sections (the package set and storage as values a host gives), v1 still read,
and `data.Migration`, moved and re-exported. The reader walks converter chains and counts
`unmigrated_types`.

**Exit:** v2 round-trips byte for byte, v1 fixtures read, a two-step chain migrates, and
settings tests pass unchanged.

### Step 2 — `scene`, `asset`: layouts and record components
§5's layout, its checks and the generated serializer; §6's `foundry:component_type`, its
computed layout, and `fpack`'s refusal of a variable-size field.

**Exit:** a layout type and a record component save and load, and each refusal is named.

### Step 3 — `scene`, `app`: storage and the package report
§7's per-package storage, kept when its package is absent; §8's `Engine.packageSet` and
`compare`.

**Exit:** storage round-trips and survives an absent package, and each package difference is
reported.

### Step 4 — `abi`: `FoundryApi_v9`
§10's calls, the header, `abi-test`, and a C99 consumer.

**Exit:** a native test mod registers a layout component, a storage record and a converter, and
all three round-trip through a save, the consumer seeing only `foundry.h`.

### Step 5 — `script`: script components and saved state
§6's binding over v9, state saved as storage in `foundry:script_state`, and component
migrations in Lua.

**Exit:** a script's component and state survive a save and load, and its `migrate` runs on a
version change.

### Step 6 — sandbox3d: the orbiter's save, on Metal
The orbiter on v9 with a component, a converter and storage; F5/F9 carrying the package set; the
report with the orbiter disabled; a committed v1-component fixture and the M34 pacer save.

**Exit:** §1's sandbox3d runs pass on Metal within the budget.

### Step 7 — the 2D sandbox: the encounter's save, on Metal
F5/F9 in the sandbox; `encounter.lua` with `sandbox:lit` on its beacons and its state saved.

**Exit:** a lit beacon's component and the encounter's state survive a restart, scripted, on
Metal.

### Step 8 — Windows/Vulkan
On the PC: the orbiter's DLL saving and loading under validation; the Mac's save loading and
re-saving byte for byte; the bar's Windows suites; `scripts/m47/` in M46's shape.

**Exit:** the save is the same bytes on both machines, and every windowed run is clean.

### Step 9 — Close M47
Resolve every discrepancy, each by a dated note:
- **`entity-storage.md`:** §9 (v2), §11 (native components saved), and §13's fifth question,
  now owned by M103;
- **`scripting.md` §11:** the snapshot is now a save format;
- **`content-schemas.md` §13:** the `f64` question, answered;
- **`distribution.md` §12:** settings migrations, answered by M14;
- **`public-abi.md`:** v9;
- **ADR-0090:** the renumbering, M48 as v10.

Then:
- **Records:** ADR-0102 to ADR-0104 to Accepted and into `CLAUDE.md` §4.1, and §9's row.
- **The roadmap:** M47 complete; M48 renamed "Public API v10"; M49 "v6 to v10"; M50, M55, M103
  and M147 gain their items from §1.
- **Indexes and state:** `AGENTS.md`'s runs, the design index and `PROJECT_STATE.md`.
- **Cleanup and tag:** clean the PC and the Mac's scratch, and tag `m47`. Push when asked.

**Exit:** every document names M47 complete, and nothing names a contract the code does not have.

## 14. What stays open, deliberately

- **Merging a save into a live world:** M60 (§1).
- **A save's package set applied as a profile, and a save screen:** M50. *(2026-12-25: done in M50 (2026-12-29, tag `m50`): [`second3d.md`](second3d.md) §§7–10, ADR-0114 and ADR-0115.)*
- **Cloud saves:** M147.
- **Variable-size fields in a layout component:** not planned (§5). A component holds what a
  struct holds. Its trigger would be a mod that cannot express its state as fixed fields plus
  storage plus content IDs, and that is a new ADR, not a quiet extension.
- **Compressing saves:** not planned until a save is measured past a megabyte. The format
  leaves a flag bit free for it.

## 15. Decisions acceptance fixes

| # | Choice | Where |
| --- | --- | --- |
| 1 | A save is one `.fsav` v2 file carrying the world, the package set and each package's storage; v1 still reads | §3, ADR-0102 |
| 2 | `scene` encodes the package set as values a host gives, and knows no mods | §3 |
| 3 | Non-additive schema changes migrate through converters registered per old version and walked in order; a gap is counted as `unmigrated_types` | §4, ADR-0103 |
| 4 | `Migration` moves from `app.settings` to `data`, so settings and saves share one shape | §4, §9 |
| 5 | A native converter reads the old record and writes its new raw struct; a script's converts tables in Lua | §4 |
| 6 | A native component is saved through a field layout of `offsetof`s; only fixed-size fields; validated at registration; the mod's code never runs in a save | §5, ADR-0104 |
| 7 | A record component is declared in content (`foundry:component_type`) with an engine-computed layout, the first code-free component type | §6, ADR-0104 |
| 8 | A script's state is saved as its package's storage, in a canonical `foundry:script_state` encoding, revising `scripting.md` §11 | §6 |
| 9 | A mod's storage is one record per package, at most 64 KiB, with a layout; an absent package's storage is kept across re-saves, its components are not | §7 |
| 10 | The engine reports missing, added, changed and reordered packages, and refuses nothing for a difference; policy is the game's | §8 |
| 11 | Settings migrations are recorded as answered by M14 | §9 |
| 12 | `f64` stays a field type | §9 |
| 13 | M47 publishes `FoundryApi_v9` (about fourteen calls, frozen at its close); M48 becomes v10 and M49 binds v6 to v10, correcting ADR-0090's numbering by its own precedent | §10 |
| 14 | Merging into a live world is M60's (M103's as accepted; moved 2026-12-22); a save's set as a profile and save screens are M50's; cloud saves are M147's | §1, §14 |
| 15 | The runnable result is sandbox3d's orbiter and the 2D sandbox's encounter, on Metal and Windows/Vulkan, with a save portable between them | §1, §13 |

Nothing blocks Step 1 once these are accepted.

## Resolution — Step 1: `.fsav` v2 and migration (2026-12-19)

The owner accepted §15 as written by asking to begin; ADR-0102 to ADR-0104 are Accepted and in
`CLAUDE.md` §4.1.

**What the step pinned:**
- **`data.Migration`** lives in `engine/src/data/migration.zig` with `chainFrom` and `walk`,
  re-exported as `data.Migration`. `app.settings.Migration` is now an alias for it, so the
  court, room and sandbox lists compile unchanged and every settings test passes untouched.
  `convert` keeps its `Allocator.Error!void` signature: a converter "fails" by leaving a
  required field empty or answering in the wrong type, which the encoding against the next
  schema refuses. A wider error set would have broken the samples' function pointers for
  nothing a converter needs.
- **The version 2 header** is version 1's 72 bytes plus `packages_offset/len` (72) and
  `storage_offset/len` (80), 88 bytes in all. The two sections sit between the owners and
  the fields. Their schemas go into the one declarations area after the type entries, and
  their blocks into the one fields section after the world's, so a v2 world is exactly a
  v1 world 16 bytes further on. A v1 file is still read (`header_size_v1`); a v2 header
  cut short is `SaveCorrupt`, and versions past 2 are `SaveUnsupportedVersion`.
- **The package set** is one block of `foundry:save_packages` v1, `packages: [{ id, name,
  version: u32, native: bool }]`, its schema carried like a component's. The section is
  `decl_offset, block_offset`, eight bytes; **empty means the writer gave no set**, which a
  reader reports as `packages == null`, as it does for v1. That keeps "unknown" separate from
  "no packages".
- **Storage** entries are 32 bytes: package ID, schema ID, version, decl and block offsets, a
  reserved zero. A host gives them as `Storage { package, schema, values }`, and the writer
  sorts them into the package set's order, so two hosts listing the same records write the
  same bytes. The 64 KiB bound is on the record's block (`max_storage_bytes`).
- **The API:** `save.writeWith(world, gpa, Extras, out)` and `save.readWith(..., ?*Saved)`,
  with `World.saveWith` and `World.loadWith`. `write` and `read` are those with no extras, so
  every existing caller is untouched. `Saved` owns an arena holding the package list, the
  storage values and a copy of the strings they borrow, so a host can keep an absent
  package's storage after the file's bytes are gone.
- **Named refusals,** shared by writer and reader as `ExtrasError`: `SavePackageListedTwice`,
  `SavePackageIdMismatch` (the spelling is not an ID, or does not hash to it),
  `SaveStorageUnlisted` (including storage with no set), `SaveStorageListedTwice` and
  `SaveStorageInvalid` (past the bound, or values that do not fit their schema). The writer
  checks before writing anything. A section outside the file, a ragged storage section or a
  package section that is not one reference is `SaveCorrupt`, as v1's structural faults are.
- **The chain walk** happens in pass one. A type registered at a later version than the
  file's, whose `migrations` (new on `ComponentTypeInfo`, `Registration`, and derived from
  `component_migrations`) chain from the file's version, is converted even when its shape
  still agrees, since a unit change keeps the shape and moves the meaning. The file's schema
  must agree with the chain's first `from`. Converted blocks are laid against this build's
  schema in a separate `BlockWriter`, and pass two reads them from there.

**Where implementation sharpened §4:**
- **A converter at or after the file's version, with no chain from it, is a gap.** Without
  this rule, a v1 file whose shape agreed additively would be read straight into v3 past a
  v2-to-v3 converter, skipping a change of meaning. Such a type is unmigrated, not read
  additively.
- **`Summary`** gains `migrated_types` beside `unmigrated_types`, so a log can say what was
  converted as well as what was not.

**Guards broken and seen to fail:**
- the chain walk (two tests);
- the gap rule;
- the reader's duplicate-package check;
- the copy of the strings that storage keeps;
- the storage ordering.

**Tests (scene and data):**
- a v2 round trip, re-saved byte for byte, and in either storage order;
- a v1 file (the v2 bytes with the shorter header) reading, and re-saving as v2;
- every writer refusal and every reader refusal by name;
- every single-byte change to a v2 file with extras refused or loading cleanly, and re-saving;
- a two-step chain (rename, then a unit change into two fields);
- a gap, no chain, and a converter answering in the wrong type, each unmigrated with the rest
  of the world loaded;
- `data.migration`'s chain search.

sandbox3d's M34 pacer fixture, a real v1 file, still carries on in its thirty-frame run.

**Bar:** see `PROJECT_STATE.md`'s Step 1 paragraph for the counts.

## Resolution — Step 2: layouts and record components (2026-12-19)

**What the step pinned:**
- **`scene/layout.zig`** holds `FieldLayout { name, offset }` and `build`, which validates a
  native layout against the schema and a size. It also holds `natural`, the layout a C
  compiler gives a struct of the schema's fields, and `componentType`, which makes any
  `ComponentTypeInfo` savable under a layout.
- **The refusals are named:** `LayoutMissingField`, `LayoutUnknownField`, `LayoutFieldTwice`,
  `LayoutOutOfBounds`, `LayoutMisaligned`, `LayoutOverlap` and `LayoutVariableSize`. The last
  covers a `string` or `list` anywhere, including inside a nested field.
- **A nested field's own fields take C's natural layout** inside the top-level offset the mod
  gives. §5 left this open; it is what C does for a struct of these types, so a mod writes an
  ordinary nested struct, and the layout stays one entry per top-level field.
- **The codec forwards the registration's own `ctx`, `construct` and `destruct`.** A layout
  type's `ctx` must point at its layout, but a native mod's hooks still need their own context,
  so the codec keeps both. A type with no `construct` is zero-filled, as before.
- **Reads are unaligned-safe** (`readInt` over bytes), so even a layout whose struct alignment
  is below a field's never makes a misaligned access.
- **Save-time checks:** a `bool` byte other than 0 or 1, or a non-finite `f32` or `f64`,
  refuses the save as `ComponentNotSerializable`, through the existing `ValueTypeMismatch`
  mapping.
- **`foundry:component_type`** (v1, `schema: id`) lives in `scene/record_component.zig`, not
  `asset`. `asset` sits below `scene` and cannot register a component, while `author` sees
  `scene`. It is in `scene.schemas.all`, which `fpack` registers. `app` needs nothing, since
  a package carries its schemas.
- **The record's ID must be its schema's** (`SchemaNotOwnId`). A component type is identified
  by its schema (ADR-0010), and `registerComponent` requires the name to spell it. The field
  stays, so the rule is checked rather than assumed.
- **`registerFromStore(world, store, schemas)`** registers one type per record, in merge
  order. It is checked against the content registry the store was loaded with, so a schema
  from a dependency is found. A record that cannot become a type is logged and skipped. The
  schema is first registered into the world's own registry, whose copy the codec borrows for
  the world's life.
- **`fpack` refuses at the record's line,** in `checkMeanings`, which now receives the
  registry. Three refusals: a variable-size field, a schema that is not the record's own ID,
  and an unknown schema.

**Guards broken and seen to fail:**
- overlap, alignment and bounds;
- the `bool` check and the finite check;
- the own-ID rule and the variable-size rule.

**Tests:**
- each layout refusal;
- the natural layout against a C `extern struct` (offsets, size, alignment);
- a layout type saving byte for byte as a derived Zig type of the same schema, and loading
  back into the C struct;
- `bool` 2, NaN and infinity each refusing the save;
- a record component registered from content, saved, loaded, and its save equal to a derived
  type's;
- each record refusal by name;
- `fpack` refusing a string field and a foreign schema at the line.

**Bar:** see `PROJECT_STATE.md`'s Step 2 paragraph.

## Resolution — Step 3: storage and the package report (2026-12-22)

**What the step pinned:**
- **`data.package_set.Package`** is the package type, re-exported as `scene.save.Package`.
  `app` produces the list and cannot see `scene`, so the type sits in `data` for the reason
  `data.Migration` does.
- **`Engine.packageSet(gpa)`** returns the store's load order with each package's ID,
  spelling, version and `native`. `native` is true when the package's own `foundry:mod`
  manifest names a native library; package zero and a sample's content have no manifest
  and are not native. The spellings borrow package bytes, so the list is good until the
  next content reload.
- **`scene.storage.Storages`** is a value a host owns beside its world, not a field of
  `World`. A world is entities, and the host already gives a save its package set. Its API:
  - `register(Registration{ package, schema, layout, size, migrations })` validates the
    layout with Step 2's `layout.build`. It refuses `StorageRegisteredTwice`, and
    `StorageTooLarge` past 64 KiB of struct or of block.
  - `bytes(package)` hands back the struct, aligned to eight bytes.
  - `extras(arena, loaded)` builds the next save's `Extras`.
  - `restore(&saved)` fills from a load.

  Step 4's `mod_storage_register`/`mod_storage_bytes` will be a host handing `abi` its
  `Storages` (ADR-0026).
- **`restore` takes the `Saved` over** (its arena moves in, and the caller's is left empty).
  Kept records must outlive the read, and a schema's fields cannot be copied without a
  deep clone `data` does not have. A host compares the package set first, or reads it
  afterwards from `lastRestored()`.
- **Storage registered after a restore is filled from it at once,** so a mod may register
  before or after the host loads.
- **Fill rules:**
  - A record is filled under Step 1's rules: the same chain walk, the gap rule, and
    agreement for an additive read.
  - A record under another schema ID, or with no way across, leaves the struct zeroed and
    counts in `Restored.unmigrated`. A registered package owns its storage, so that record
    is not written again.
  - Registered storage the save has no record for is zeroed (`reset`).
  - A value that does not fit is read into a copy first, so the struct is never left half
    filled.
- **`Summary`'s counts gained a list:** `Saved.skipped` holds each component type the load
  left out (spelling, version, component count, and whether it was unmigrated).
  `compare(arena, &saved, current)`, also exported as `scene.save.compare`, sets each
  `Missing` package's `types` and `components` from the skipped types whose namespace is
  exactly the package ID's namespace.

**Where implementation corrected §7 and Step 1:**
- **An absent package's storage would have been refused by Step 1's own writer**, which
  refuses storage for a package the set does not list (`SaveStorageUnlisted`). Listing the
  absent package as if loaded would misreport the set the save was written under. The
  answer: `Package` gains `loaded: bool = true`, and `foundry:save_packages` v1 gains a fifth
  field, `loaded`.

  The v1 schema changed in place because no v2 file exists outside this milestone's tests
  (nothing is pushed). `extras` appends each carried package after the loaded ones, with
  `loaded = false` and its saved version.
- **The report treats carried packages apart.** A carried package is not part of the set
  the save was written under, so it is never `missing`. If it is still absent it is listed
  in `carried`; if it is loaded again it is `added`, and its storage is restored. `same()`
  is false while anything is carried, since the save holds state for a package the player
  does not have.
- **`reordered`** is whether the packages in both sets, walked in today's order, appear in
  increasing order in the save. `missing` is in the save's order, and `added` and `changed`
  in today's. A save with no set (version 1, or a writer that gave none) reports
  `known = false`, and its lists mean nothing.

**Guards broken and seen to fail:**
- the kept record being written again;
- the carried flag;
- the storage gap rule;
- the reorder check;
- the exact-namespace match;
- the version comparison;
- the second registration;
- the bound.

The gap and namespace mutations first passed. Their tests were sharpened, with an agreeing
shape across a gap and a namespace that has the package's as a prefix, and then failed.

**Tests:**
- storage round-trips through a save;
- storage registered after the restore is filled;
- an absent package's storage is kept across a re-save, reported as carried, and back when
  the package returns;
- unrecorded storage is zeroed;
- the refusals: registered twice, too large, a bad layout;
- a `bool` past 1 is not serializable;
- a two-version migration;
- a gap, and a foreign schema, are unmigrated;
- two saves in either registration order are byte-identical;
- the report: each difference alone, all of them together, carried packages, unknown sets,
  and a real load's skipped types counted against the missing package;
- `Engine.packageSet` gives the load order, with `native` from a manifest.

**Bar:** see `PROJECT_STATE.md`'s Step 3 paragraph.

## Resolution — Step 4: `FoundryApi_v9` (2026-12-22)

**What the step pinned:**
- **v9 is v8 unchanged, then fifteen calls**, 290 in all. v8 is now frozen beside v1–v7: its
  declaration's hash is pinned in `agreement.zig`, and `FOUNDRY_API_VERSION` names v9. The
  native loader offers v9 and refuses 10.
- **The calls:**
  - `world_register_saved_component(self, desc, layout, count, converters, count, out)`;
  - `world_component_get_{bool,i64,u64,f64,id}` and `world_component_set_*`, by field index;
  - `mod_storage_register(self, schema, layout, count, size, converters, count)` and
    `mod_storage_bytes(self, out, size)`;
  - `save_package_report(out)` and `save_package_report_entry(list, index, out)`.
- **The values** are `FoundryFieldLayout` (a name and an offset), `FoundryConverter` (a
  version, a context and a function), `FoundryPackageReport` (`known`, `reordered` and four
  counts) and `FoundryPackageEntry`. `FoundryPackageList` names the four lists: missing,
  added, changed and carried.
- **The host owns the storage and the report,** as it owns the world (ADR-0026): `Host`
  gained `storages: ?*scene.Storages` and `package_report: ?*const scene.PackageReport`.
  Without them the calls answer `UNAVAILABLE`. A mod's storage is keyed by its own package
  ID, so a mod reaches only its own.
- **Limits:** 256 layout entries, 16 converters a type, and 64 converter slots a host, freed
  when the host unbinds.

**Where implementation sharpened §5, §7 and §10:**
- **A native converter goes from one old version straight to today's struct**, rather than
  walking a chain of records. A C mod cannot describe the intermediate schemas across the
  table, so a chain had nothing to walk. `scene.component.Upgrade` and
  `Storages.Registration.upgrades` carry it. The old block reaches the converter as a
  `FoundryRecord`, read with the ordinary `record_*` calls, and the converter fills the
  struct. The type's own codec then writes the result, so a converter that leaves a NaN or a
  `bool` past 1 makes the type unmigrated, not saved. The gap rule counts upgrades: an old
  version that is neither a chain's start nor an upgrade's is refused as before. This
  sharpens ADR-0103's "walked in order" for native mods. Content and script components keep
  the chain.
- **Getters work on any savable type** through its codec; **setters only on the caller's own
  layout types**. A value written through a setter must stay valid for the codec. So a setter
  checks the integer range, finiteness, and that an `f64` narrowed to `f32` stays finite, and
  any other type is `REFUSED`. A layout that does not match its schema is
  `INVALID_ARGUMENT`, with the reason logged.
- **The report is read by index within each list** (`save_package_report_entry(list,
  index)`), not by a cursor. The lists are fixed for one load, and an index needs no state
  in the host.

**Guards broken and seen to fail:**
- a converter given twice;
- a converter from the current version;
- a `u32` set out of range;
- an `f64` that narrows to infinity;
- a set on a type with no layout;
- a report index past its list;
- the gap rule counting upgrades;
- an upgrade's output being checked;
- a storage upgrade's output being checked.

**Tests:**
- in `scene`: an upgrade, a declining converter and a NaN all handled in a load, and the same
  for storage;
- in `abi`: the sweeps over v9, the header and Zig tails agreeing with every earlier offset
  unchanged, the save values' shapes, and v8's pin;
- **in `engine/tests/abi_saves.zig`**, `fixtures/saves_client.c`, a C99 library compiled
  against `foundry.h` alone:
  - at init, it calls every refusal: lying layouts six ways, a string schema, bad converters
    five ways, an unknown schema, storage before it exists, and no report yet;
  - it registers `t:spin` by layout with a converter from version 1, and its storage the
    same way;
  - its host loads a version 1 save, written in Zig under a set holding `gone:content`. Both
    converters run, the report says one package is missing and the client changed, and the
    client writes through the setters;
  - a second session loads the re-save with nothing to convert or report, and a re-save of
    that is byte for byte the file it loaded.

**Bar:** see `PROJECT_STATE.md`'s Step 4 paragraph.

## Resolution — Step 5: script components and saved state (2026-12-22)

**What the step pinned:**
- **Binding 2** is binding 1 unchanged, plus three things:
  - `foundry.component_get(entity, type, "field")` and `foundry.component_set(entity, type,
    "field", value)`, by field name;
  - a module field, `migrations`;
  - the need for v9: a package that asks for binding 2 on a host without v9 is `UNSUPPORTED`.
- **The binding under binding 1:** the binding 2 calls are absent, and a module that names
  `migrations` is refused like any field §11 does not list. A descriptor's binding is 1 or 2,
  and 0 still means 1.
- **What a field name accepts:** it must be a field of the type's schema, as the registry
  holds it now.
  - Values are checked before they cross. Integers must fit their field. Floats must be
    finite. An `id` field takes a content ID or its spelling.
  - Anything else is refused as `invalid_argument`, naming the field.
- **Writing is limited.** It needs an update, and the entity must be in the package's ledger,
  as `world_destroy` requires; breaking either is a contract fault.
  - `component_set` answers true when it writes, and nothing when the entity lacks the
    component. Reading needs neither rule.
- **`migrations`** has the shape `{ ["ns:type"] = { [old_version] = function(old) return new
  end } }`.
  - Its keys must be spellings that resolve to a world type, and versions positive integers;
    the values must be functions.
  - Activation collects the table, sorted by spelling then version, so the same module
    registers the same way everywhere. At most 16 types and 64 functions.
  - The functions are registered once per type, through v9, before the package's system
    exists. A world that refuses them faults the package before it runs.
- **A migration runs as a converter.** Its input is the old record's fields that are present,
  by name, with `f64` read at full width. Its output must be a table of the new schema's
  field names, written at the offsets the type's layout publishes, each checked as
  `component_set` checks it. A function that raises, returns a non-table, names an unknown
  field or gives a value its field cannot hold returns `REFUSED`. The load then counts the type
  unmigrated, as Step 1's rules say; the package keeps running.
- **A script's state is storage.** `scene.storage.Storages` gains a second kind, registered
  with `registerState(package)`, filled with `setState(package, version, bytes)` and read with
  `state(package)`. A package holds a struct or a state, never both, and the state is at most
  256 KiB.
  - Its record is `foundry:script_state` v1: `state_version u32` and `bytes`, in lower-case
    hexadecimal.
  - A record of another schema or version, a zero or non-`u32` version, an odd length or a
    character outside `0-9a-f` is refused whole and counted as the struct kind's are.
- **The saved bytes** are the ledger then §11's snapshot. The ledger is a little-endian `u32`
  count followed by each owned entity's handle bits, and the snapshot is the same bytes a
  reload copies.
  - `Manager.saveState(slot)` makes them: from the running VM when it is ready, or the
    snapshot a fault retained.
  - `Manager.loadState(slot, version, bytes)` takes them after the world has loaded. With no
    bytes, the ledger empties and `init` runs (`initialised`).
  - With bytes, the ledger is replaced, since handles survive a load exactly. The state is
    then restored when the version matches (`restored`), or migrated by the module's
    `migrate` (`migrated`).
  - A ledger past 256 entries, bytes too short for it, or a failed restore or migration
    faults the package (`failed`). A faulted package is `skipped`.

**Where implementation sharpened §6 and §10:**
- **v9 grows by three calls to eighteen, 293 in all**, before it freezes at M47's close:
  - `world_component_type_field_offset(type, field, out)` gives a layout type's field offsets,
    so a converter, which writes a struct it was never given, writes in the right places. Any
    other type is `UNSUPPORTED`.
  - `world_component_converters(self, type, converters, count)` attaches converters to a type
    declared in content. Only the package that supplied the winning `foundry:component_type`
    record may do it, and only once (`ALREADY_EXISTS`): a type's way across is fixed for the
    world's life, so two packages cannot race to define it (`World.setUpgrades`).
  - `record_get_f64(record, field, out)`, because `record_get_f32` narrows silently and a
    migration must not lose what an `f64` field held.
- **Step 4's setter rule widens by one case.** The setters write the caller's own layout
  types, and now also a type its own package declares in content, the record's package
  compared with the caller's. A script's components are exactly that case.
- **Converters stay with the slot, not the VM.** Each registered converter names its slot and
  type, and runs whichever VM the slot holds when the load happens. A reload therefore cannot
  add a type to the table: if the new VM's table lacks the entry, that conversion is refused.
- **The order at a load is the host's:** activate, then `loadWith`, `Storages.restore`, then
  each package's `loadState`. Converters must exist before the world loads, so the package is
  running before its state arrives.

**Guards broken and seen to fail:**
- the declarer check, on converters and on setters;
- converters attached twice;
- a struct and a state sharing a package;
- upper-case hexadecimal accepted;
- the ledger bound on a load;
- the ledger check in `component_set`;
- a refused `migrations` table not faulting the package.

The first runs missed two of these: the forged ledger was too short to reach the bound, and
nothing set a type's converters twice. Both tests were sharpened, and both mutations then
failed.

**Tests:**
- **in `scene`:** a state round-trips as bytes, a struct and a state cannot share a package,
  forged state records are refused whole, and converters attach once.
- **in `script`'s manager tests,** over a fake v9:
  - binding 1 refuses `migrations`;
  - binding 2 registers one set per type, sorted, before its system exists;
  - a refused set and five malformed tables each fault the package;
  - a state saves with its ledger and loads as restored, initialised or (from a version
    with no `migrate`) failed, then skipped;
  - forged ledgers fault the package.
- **in `engine/tests/script_saves.zig`**, against the real table, world and compiled content:
  - **Session one:** a package declares `demo:lit` in content, and its binding 2 script lights
    a lamp through `component_set` and saves.
  - **Session two:** the package at version 2 renames the field. Its Lua migration converts
    the lamp as the save loads, its `migrate` carries the state, and on the next tick the
    script turns the lamp up through the handle its state kept.
  - **Session three:** the same version loads as restored, and its re-save is byte for byte
    the file it loaded.
  - A save without the package's state starts it from `init`, owning nothing. Binding 1 has
    no component calls. Binding 2 refuses four bad values, a lamp the game spawned and a write
    outside an update. The table refuses another package's writes and converters, a code
    type's converters, and a converter from the current version.
  - A migration whose output cannot be held leaves the type out of the load, with the package
    still running. Migrations for a type the package does not declare fault it at activation.
- **`fixtures/saves_client.c`** also checks the new field offsets and converter refusals, and
  its converter reads its field again through `record_get_f64`.

**Bar:** see `PROJECT_STATE.md`'s Step 5 paragraph.

## Resolution — Step 6: the orbiter's save, on Metal (2026-12-22)

**What the step pinned:**
- **The orbiter is a v9 mod.** Its package is `orbiter:content` version 2, asking for v9 alone.
  - **Its turn is a component.** `orbiter:spin` v2 has `turns i64` (ticks of the ordinary
    rate) and `spun u32` (ticks spin was held, in all). It is registered by `offsetof` layout
    with one converter, from version 1.
  - **Its storage** is `orbiter:memory`: the pair's two handles as `u64`s, and `made`, how many
    pairs it has made.
  - Both schemas are declared in its own `orbiter.fdt`.
- **The orbiter makes its pair on its first tick, not at its init**, and puts the handles in
  its storage. It makes a pair whenever its storage holds none that is alive. That covers a
  fresh start, and a save with no orbiter in it, whose load zeroes the storage. Instances,
  lights and bodies are still made at init, since they are not world entities and no save
  holds them.
- **F5** writes the world with `Native.extras`: this run's `Engine.packageSet`, then each
  package's storage, with an absent package's carried storage after it.
- **F9** loads over the live world. Then `Native.loaded` fills storage from the save,
  compares the package sets and publishes the report to the table. The sample logs:
  - each difference;
  - the storage counts;
  - the component types migrated, skipped or with no way across;
  - the time taken.
- **`testdata/saves/orbiter_v1.fsav`** is the committed version 1 fixture. The sample wrote it
  with F5, from a temporary build of the orbiter at package version 1. That build's
  `orbiter:spin` held only `turn u32`, the place within one revolution of 720 ticks. Its pair
  had turned 35 ticks. That build is not kept, as the pacer's M34 code was not.

**Where implementation sharpened the design:**
- **A load over a live world** (`World.loadOver`, `save.readOver`). A native mod registers its
  types and systems once, at startup. So F9 cannot rebuild the world, as the orrery's load did
  before. That rebuild is why M25 refused F9 with native code loaded.
  - `readOver` validates the whole file exactly as `readWith` does, so a refused save changes
    nothing.
  - Only then does it destroy every entity through the ordinary path (so each `destruct` runs)
    and put the save's slots in place of the pool. Types and systems stay.
  - A handle held from before the load means what the save says it means, which is what a save
    promises.
  - The orrery's `load` now uses it. A save it cannot read leaves the world as it was, where
    the old load repopulated a fresh orrery.
- **Native mods load before the orrery is populated.** A component type is registered before
  the world's first entity (`entity-storage.md` §6), and that includes a mod's. So `main` calls
  `Sample.populate` after `native.load`. The orbiter then makes its entities on its first tick,
  so the orrery's entities keep the same handles they had at M46. The pacer's M34 save and its
  pins therefore still hold.
- **A mod's schema is its package's.** The v9 registrations and v1's
  `world_register_component` find a schema in the world's registry, or else in the engine's,
  which holds every package's schemas (`calls_scene.packageSchema`). Registering then copies
  the schema into the world's registry. The orrery's world keeps a registry of its own, so
  before this the orbiter's schemas were invisible to it.
- **The orbiter recovers what a save made without it loses.** That save keeps the pair's
  entities and storage but drops `orbiter:spin`, whose package was not loaded. When the
  orbiter comes back, its kept handles find a parent with no turn. It adds the component at
  zero and turns from the start, saying so, rather than faulting.
- **The report treats a carried package as added.** A save written with the orbiter absent
  lists it with `loaded = false`. Loaded with the orbiter back, the report counts it as added,
  and its storage fills. That is §8's rule unchanged, and the sample's log says both.

**Runs, on Metal (Apple M5, ReleaseSafe, `-Drhi=metal`, windowed):**
1. **With the orbiter, one run:** F5 and F9, then again. The poses match each save, the report
   says "exactly this run's packages", and the orbiter carries on from turn 245, then 275.
2. **A restart with the orbiter, F9 only.** The turn comes back as 275 and the poses are the
   saved poses.
3. **Without the orbiter.** F9 says the save was written with `orbiter:content` 2, which is
   missing now, and that one component type (one component) was left out. The orbiter's storage
   is kept, and the next F5 carries it (three packages, one storage record).
4. **From the version 1 fixture.** One type migrated through the orbiter's converter, and the
   report says version 1 in the save, 2 now. The orbiter carries on from turn 35.

**Budget:** each save took 0.10–0.29 ms and each load 0.30–0.39 ms, storage included, against
the 2 ms budget for a save and a load together.

**Tests:**
- **in `scene`:** a load over a live world refuses a non-save and a corrupt save, leaving both
  entities as they were. The good save then puts back exactly the save's handles, and re-saves
  byte for byte.
- **in `abi_saves`:** the C client loads, converts and restores in a world with a registry of
  its own.
- **in `sandbox3d`'s native tests,** with the real C99 orbiter in a `Session` built as `main`
  builds one:
  - its turn and storage survive a fresh session and re-save byte for byte, and it goes on
    through the kept handles;
  - without it, the save reports it missing with its type and component counts, keeps its
    storage, and re-saves it. With the orbiter back, the storage fills and the turn restarts;
  - the fixture migrates to turn 35, `spun` 0, and turns on;
  - the M25 proof now finds the pair made on the first tick, not at init.

**Guards broken and seen to fail:**
- `readOver` clearing before it validates: the refused-file test.
- No package-schema fallback: the own-registry test and every orbiter test.
- The host not filling storage on F9: all three orbiter save tests.

**Bar:** see `PROJECT_STATE.md`'s Step 6 paragraph.

## Resolution — Step 7: the encounter's save, on Metal (2026-12-22)

**What the step pinned:**
- **`sandbox:lit`** is declared in the sandbox's content: `order u32` (the beacon's place in the
  ring, from 1) and `at u64` (the encounter's clock when it was lit). It is a
  `foundry:component_type`, the first one a sample ships. Each beacon template carries
  `sandbox:unlit`, all zeros, so a spawned beacon has the component for the script to write.
  The field registers the content-declared types with `registerFromStore` after its own types
  and before any entity.
- **The encounter is binding 2.** Its manifest now declares `abi { min 9 max 9 }` and
  `binding 2`.
  - It stamps each beacon it lights with `component_set`.
  - It keeps its own clock in its state, at `state_version` 2. The engine's tick starts
    again at every launch, and a save outlives a launch, so a state counting the engine's tick
    would stall for as long as the last session ran.
  - Its `migrate` from version 1 keeps the lit beacons and starts the clock. Version 1 state
    reaches it only across a hot reload.
- **The field owns the save's storage and report**, not the script host. So a build without Lua
  still carries a save's script state: `Storages` keeps what nothing claims.
- **The script host:**
  - registers each package's state at activation;
  - puts the running state into storage before F5 (`stateIntoStorage`);
  - gives it back after a load (`stateFromStorage`);
  - publishes the report to the table.
- **F5 and the save on exit** write the package set and storage. **F9 and the startup load**
  go over the live world (`loadOver`).
  - Then each lit beacon's stamp is logged, followed by the package report, the storage
    counts and each package's state outcome.
  - A refused save now leaves the field as it was, where the old rebuild left an empty world
    to repopulate.
- **`FOUNDRY_SANDBOX_LOAD`'s save loads after the scripts start** (`SpriteField.resumeSave`),
  over the field `load` built. A script's converters and system must exist before the world it
  loads, and its state is taken after.

**Where implementation sharpened the design:**
- **The manifest accepted only binding 1.** Step 5's tests built their script descriptors
  directly, so nothing read a manifest naming binding 2, and fpack refused the sandbox's
  manifest without a message.
  - `mod.manifest` now accepts bindings 1 and 2.
  - Binding 1 still needs a range that holds v2. Binding 2 needs one that holds v9, else
    the new `ScriptRequiresAbiV9`.
- **The loss of scripts on a load is gone.** The sandbox's old F9 rebuilt the world, so the
  script host stopped for good with "they belong to the world they were activated in"
  (`worldReplaced`). A load over the live world keeps the manager, its systems and its
  converters, so `worldReplaced` and `rebuildWorld` are removed. `scripting.md` §3's "a
  manager belongs to one world's lifetime" still holds: it is the same world.

**Runs, on Metal (Apple M5, ReleaseSafe, `-Drhi=metal`, windowed):**
1. **The first session** lit the ring twice and saved on exit, with beacon 1 lit at 330.
2. **A restart loading that save** reports:
   - "beacon 1 came back lit at 330";
   - "exactly this run's packages";
   - the storage filled, and the state restored, owning one entity.

   The encounter then lit beacon 2 at 360, and so on round the ring. It put all four out at
   450, the one from the save among them.

Headless (null), the same pair of runs brought back beacons 1–3 at 180, 210 and 240, and
carried on from 270.

**Tests:**
- **in `mod`:** a binding 2 manifest at v9 reads; one whose range stops at v8 is
  `ScriptRequiresAbiV9`; binding 3 is refused.
- The script mechanism itself was tested in Step 5. The sandbox has no test module of its own,
  so its host wiring is proved by the runs above.

**Guard broken and seen to fail:** binding 2 accepting a v2 range, in the manifest test.

**Bar:** see `PROJECT_STATE.md`'s Step 7 paragraph.

## Resolution — Step 8: Windows/Vulkan (2026-12-22)

**What the step pinned:**
- **A save is the same bytes on both machines, both ways.** The Mac's save loads on Windows and
  re-saves byte for byte, and the PC's save loads on the Mac and re-saves byte for byte. Both
  saves were written by the same commit's sandbox3d with the orbiter, at ReleaseSafe: the Mac's
  on Metal, the PC's on Vulkan with the orbiter as a DLL.
  - The Mac's save (10,037 bytes, `c98014e0…`) re-saved on the PC as `c98014e0…` with and
    without validation.
  - The PC's save (10,037 bytes, `8f083a78…`) re-saved on the Mac as `8f083a78…`.
- **F9 comes before F5 within a frame** in sandbox3d, so `FOUNDRY_SANDBOX3D_KEYS=f9@n,f5@n`
  re-saves exactly what it loaded. In the old order the same keys saved and then loaded. Loading
  one frame earlier is no substitute, since a fixed tick may run between and turn the orbiter.
  No run, test or script relied on the old order.
- **`scripts/m47/`** is M46's shape: `m47-setup.ps1` (clone, bundle, overlay with hashes),
  `windows.ps1 -Mode build|desktop` and `m47-launch.ps1`, which also hands the desktop runs the
  Mac's save.

**Where implementation sharpened the design:**
- **Two windowed runs of the same keys do not write the same save.** On either machine, a
  windowed run's frame and its tick are not locked together: frame 300 lands on a different
  tick from run to run, so the orbiter's turn and the poses differ (the PC's two save runs wrote
  turn 306 and 322, poses `757e8d2d…` and `051d3926…`). That is pacing, not the format. The
  portable claim is §12's: a save re-saves unchanged wherever it is loaded. The design asked for
  exactly that, and this step does not claim a fresh run reproduces another machine's save.
- **The orbiter's C layout is the same under the PC's ABI.** The DLL is built by `zig cc` for
  `x86_64-windows`, and its `offsetof` layout gave the same component bytes as the Mac's. §11
  predicted the layout would protect against padding differences; none appeared, and the byte
  comparisons would have shown one.

**Runs, on Windows/Vulkan (Intel Arc A750, ReleaseSafe, a relocated read-only install,
windowed, from a scheduled task in the desktop session), each with and without synchronization
validation, all ten passing:**
1. **Save:** the orbiter makes its pair on its first tick; F5 at frame 300 writes 10 entities,
   3 packages and 1 storage record.
2. **Restart:** F9 says "exactly this run's packages", fills the storage, and the orbiter
   carries on from turn 306 (322 under validation).
3. **Without the orbiter:** that save reports `orbiter:content` 2 missing, one component type
   (one component) left out, its storage kept. The F5 on the same frame carries it: 3 packages,
   1 storage record.
4. **The version 1 fixture:** version 1 in the save, 2 now, and the orbiter carries on from
   turn 35.
5. **The Mac's save:** loaded and re-saved on one frame, it is the Mac's bytes.

Every validation log is empty of errors, warnings and hazards. The install's hashes were
unchanged after the runs.

**Timing on the PC:** saves took 0.11–0.20 ms. Loads took 0.40–0.99 ms, except three of
4.8–5.5 ms. Each of those was a run's first file read, at frame 60, while the gallery's textures
were still loading in the background; that cause is likely but was not traced. §12's 2 ms budget is the M5's, where every load in Steps 6–8
was 0.26–0.42 ms; the PC has no budget of its own here.

**Tests on the PC:** with `-j2` at below-normal priority:
- `zig build test` (null): 3,543 of 3,562 passed, 19 skipped;
- `zig build test vulkan-test -Drhi=vulkan`, under validation: 3,845 of 3,875 passed, 30
  skipped;
- `sandbox3d-test abi-test integration-test` at ReleaseSafe on Vulkan: 423 of 428 passed, 5
  skipped. These include Step 6's orbiter save, migration and missing-package tests against the
  real DLL.

**Guards:** this step adds no check, so none was broken. Its proof is the byte comparison, which
fails on any one-byte difference.

**Bar:** see `PROJECT_STATE.md`'s Step 8 paragraph.

## Resolution — Step 9: Close M47 (2026-12-22)

**Each discrepancy, resolved by a dated note:**
- **`entity-storage.md`:**
  - §9: `.fsav` v2 and a load over a live world, which replaces the world's entities and is not a merge;
  - §11: a mod's components are now saved;
  - §13's fifth question: owned by M103.
- **`scripting.md`:**
  - §11's note: dated, and `migrate` runs when a save's version differs;
  - §15's first limit: answered.
- **`content-schemas.md` §10's second question** (the design called it §13): `f64` stays, with its
  reason.
- **`distribution.md`'s deferred list** (§13, which the design called §12): settings migrations,
  answered by M14 Step 3.
- **`public-abi.md`:** an "M47 closed" note gives v9's eighteen calls and 293 in all, and M48 as
  v10.
- **ADR-0090:** a dated note on the renumbering, with M48 as v10 and M49 as v6 to v10.

**Found at the close and corrected the same way:**
- **The modding guides** still said a mod's components and a script's state are not saved:
  `native-mods.md` §1, the README's tier table and its two limits, and `script-mods.md` §12. Each
  gains a dated note naming v9's calls, binding 2 and the samples that use them. A guide is the
  contract a mod author reads, so leaving these stale would have broken this step's exit.
- **This document:**
  - §1 named `orbiter:content` 1 where the built orbiter is 2;
  - §10 and ADR-0104 said "about fourteen" calls where there are eighteen.

  Each gains an inline dated correction.

**v9 is frozen.** `agreement.zig` pins its declaration's Wyhash (`0xea767853081d6abf`) beside v1–v8,
and its test is now "v1 to v9 are byte-identical to the tables they were frozen as".
- A placeholder pin failed that test with the real hash, and that was the guard's mutation.
- Then the pin was set, and `abi-test` passed 149 of 149.

**Records:**
- **ADRs:** ADR-0102 to ADR-0104 are implemented in M47. Their status lines and `CLAUDE.md`
  §4.1's three rows say so.
- **`CLAUDE.md`:** §9's row gains M47, and §4.3's `scene` entry gains `.fsav` v2, converters,
  layout and record components and the load over a live world.
- **The roadmap:** M47 complete; M48 "Public API v10"; M49 "v6 to v10", with a dated Phase 6 note.
  Four rows gain their items from §1:
  - M50: a save's package set as a profile, and save slots, thumbnails and a screen;
  - M55: whether and how a session through the network authority is saved;
  - M103: merging into a live world;
  - M147: cloud and platform saves.
- **`AGENTS.md`** gains M47's runs. The design index marks M47 complete.

**Cleanup:**
- On the PC: Step 8's checkout and evidence, removed by explicit path.
- On the Mac: its scratch, removed the same way.

**Bar:** see `PROJECT_STATE.md`'s close paragraph.
