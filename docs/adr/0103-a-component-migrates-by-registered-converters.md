# ADR-0103: A component migrates by registered converters

**Status:** Accepted 2026-12-19, when the owner asked to begin (proposed 2026-12-18); implemented in M47 (2026-12-22, tag `m47`)
**Date:** 2026-12-18

## Context

`.fsav` carries each component type's schema, and the reader lays an old block against it, so a
field appended with a default loads (`entity-storage.md` §9). Anything else (a rename, a retype,
a split, a unit change) makes a type "disagree with the save", and its components are skipped.
Settings solved the same problem in M14: a chain of `Migration { from: Schema, convert }` over
field values, walked from the file's version (`app/settings.zig`). The court walks three of
them. M47 (`saves.md` §4) must give components the same power, for engine, native and script
types alike.

## Decision

1. **Additive changes still need nothing.** A converter is for what the registry's additive rule
   does not cover, and a schema's `version` says when one is needed.
2. **A type registers converters per old version, oldest first,** and the reader walks the chain
   from the file's version to the build's.
3. **`Migration` moves from `app.settings` into `data`.** `app.settings` re-exports it, so
   settings and saves share one shape.
4. **Who converts:**
   - Zig types convert values;
   - a native mod reads the old component as a `FoundryRecord` and writes its new raw struct;
   - a script converts a table in Lua, in the restricted environment and under its quotas.
5. **A converter sees one component and returns one.** It cannot reach the world, spawn, or read
   a clock, so a migration is a pure function of the file (I9).
6. **A gap in the chain skips the type,** counted as `unmigrated_types` apart from unknown types.
   A converter's failure skips its type before anything is applied.

## Consequences

**What gets easy:**
- A mod can change a component's shape without orphaning its players' saves.
- One converter shape across preferences and saves.

**What it costs:**
- A type keeps every old schema it can migrate from, in code or in its package.
- A native converter runs mod code during a load, the one place mod code does. It sees one
  component, and its output is validated against the new schema before it is applied.
- Old versions accumulate. Dropping one leaves older saves skipping that type, which is the
  author's choice, and the report names it.

## Alternatives considered

- **Declarative renames and defaults in the schema:** they cover the easy half and still leave
  a split or a unit change needing code. Two mechanisms where one suffices.
- **Migrating the whole save with one game-supplied function:** it gives a mod's types to the
  game, and a mod could not migrate its own.
- **Converters that see the world:** they would make the order of migration matter, and a load
  would no longer be a pure function of the file.
- **A second migration type for saves:** two converter shapes that drift, for one problem.

## Revisit if

- A real migration needs to see more than one component, for example splitting a type across two
  entities. That is a world migration, and it is a new decision.
- Converter chains measurably slow a load, rather than a load being slow for another reason.
