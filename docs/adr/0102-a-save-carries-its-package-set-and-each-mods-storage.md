# ADR-0102: A save carries its package set and each mod's storage

**Status:** Accepted 2026-12-19, when the owner asked to begin (proposed 2026-12-18); implemented in M47 (2026-12-22, tag `m47`)
**Date:** 2026-12-18

## Context

`.fsav` version 1 (M4, `entity-storage.md` §9) is a world on disk: its schemas, its entity pool
exactly, and its components in dense order. It names component schemas, never packages. A save
loaded with a mod missing silently loses that mod's components, and nothing can say why. A mod
also has nowhere to keep state that is not on an entity, and a script's state table survives a
reload but not a restart (`scripting.md` §11). M47 (`saves.md` §3, §7, §8) needs all three
fixed without breaking a single version 1 file.

## Decision

1. **One file, `.fsav` version 2:** version 1's world, unchanged, plus two sections:
   - the package set, in load order: content ID, spelling, version, and whether it was native;
   - each package's own storage: a version, a schema carried with it, and a field block.
2. **`scene` encodes the set as values a host gives,** and knows no mods. `app` supplies them
   (`Engine.packageSet`).
3. **A load compares the sets** and reports what is missing, added, at a changed version, or
   reordered. The engine refuses nothing for a difference: the policy is the game's.
4. **An absent package's storage is kept** as bytes, version and schema, and written into the
   next save. Its components are not kept, and that loss is reported.
5. **Storage is one record per package,** at most 64 KiB of struct. A script's storage is its
   state table, in a canonical encoding (`foundry:script_state`).
6. **Version 1 still reads,** reporting an unknown package set. A future version is
   `SaveUnsupportedVersion`, as before.

## Consequences

**What gets easy:**
- A save can say why something is missing.
- A mod disabled for an evening keeps its progress.
- A script's state survives a restart.

**What it costs:**
- Every save carries a few hundred bytes of package list.
- `scene` gains an `Extras` value it encodes and does not interpret.
- Two save versions must be read for as long as version 1 files exist, which is indefinitely.
- `scripting.md` §11's "the snapshot is not a save format" is revised: the state's encoding
  becomes a compatibility surface.

**The package list holds only what a manifest publishes:** no paths, user names or origins. A
save is shared.

## Alternatives considered

- **A manifest file beside the save:** two files that must travel together get separated when
  a save is mailed or attached to a bug report.
- **Refusing a load when the set differs:** it takes a decision that belongs to the game. One
  game wants a warning, another refuses, and a third offers to switch profiles (M50).
- **Keeping an absent package's components too:** carrying components of a type nobody
  registered needs a remap of entities and types on every load. That is the merge M103 owns,
  not a side effect of a missing mod.
- **Mod storage as files in a mod-owned directory:** a second persistence path, beside the
  save, that a save and load would not keep in step, and a filesystem grant for every mod.

## Revisit if

- A game's saves grow past a megabyte with the package list a measurable share of it.
- A shipped game needs a missing package's components kept, not just its storage.
- 64 KiB proves too small for a real mod's storage, rather than a mod storing what belongs in
  content or on entities.

**Note, M50 (2026-12-29):** A save's package set is now offered back to the player as a profile, which is a new selection and never a consent (ADR-0114).
