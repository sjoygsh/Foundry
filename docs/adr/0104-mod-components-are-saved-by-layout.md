# ADR-0104: Mod components are saved by layout

**Status:** Accepted 2026-12-19, when the owner asked to begin (proposed 2026-12-18); implemented in M47 (2026-12-22, tag `m47`)
**Date:** 2026-12-18

## Context

A native mod registers a component type as raw C storage (`FoundryComponentDesc`: size,
alignment, construct and destruct), and the table says it cannot be saved: "raw C storage has no
serialized form the engine could invent for it". A script cannot register a component at all.
The schema of each such type already lives in the mod's package. M47 (`saves.md` §5, §6, §10)
must save both kinds through the one public table (I4), without running mod code during an
ordinary save.

## Decision

1. **A native mod registers a layout:** each schema field with its `offsetof` in the mod's
   struct, through `world_register_saved_component`.
2. **Only fixed-size fields have an offset:** `BOOL`, the integers, the floats, `ID`, and
   `NESTED` blocks of them. A layout naming `STRING` or `LIST` is refused.
3. **Registration validates the layout:** every field exactly once, in bounds, aligned and not
   overlapping, against the schema the package declared.
4. **The engine serializes from the layout.** The mod's code never runs during a save or a load,
   except a converter during a migration (ADR-0103). Bytes that are not a valid value (a `BOOL`
   other than 0 or 1, a non-finite float) refuse the save by name.
5. **A record component** is declared in content, `foundry:component_type { schema … }`, with a
   layout the engine computes in schema order at natural alignment. It needs no code, and it is
   how a script gets a component.
6. **Layout types are read and written by field** through `world_component_get_*` and
   `world_component_set_*`. A layout type is savable, so `world_read_component` reads it too.
7. **All of it is published in `FoundryApi_v9`,** about fourteen calls, frozen at M47's close.
   *(2026-12-22: eighteen as built, 293 in all; `saves.md`'s Resolutions for Steps 4 and 5.)*
   M48's table becomes v10, following ADR-0090's precedent.

## Consequences

**What gets easy:**
- A native mod's state saves with a few lines of `offsetof`.
- A content-only package can add a saved component.
- Any tool can read a mod's component without its header.

**What it costs:**
- A component holds only what a C struct holds. Variable data goes in storage (ADR-0102) or in
  content named by ID.
- A mod whose layout lies is caught only where the lie breaks a check. A plausible wrong offset
  saves plausible wrong values. That is the mod's bug, and it stays inside its own type.
- Another table version. M48 and M49 are renumbered, and ADR-0090's numbering note is
  corrected at M47's close.

## Alternatives considered

- **Serialize and deserialize callbacks from the mod:** mod code runs in every save, can fail
  halfway, and can write anything. A layout makes the engine the only writer.
- **Saving the raw bytes as-is:** padding and ABI differences make the same struct different
  bytes on two compilers. Nothing could read it as a record, and migration would be impossible.
- **Variable-size fields through engine-owned side storage:** a second allocator and ownership
  model inside components, for a need no mod has shown.
- **Waiting for M48's table:** M48 publishes M46 and M47's work in one version, but saving a
  native component is this milestone's runnable result, and its proof is a mod on the table.

## Revisit if

- A real mod cannot express its state as fixed fields, storage and content IDs.
- Field-by-field access through the table measurably costs a script more than a frame's
  share, and a bulk call is warranted.
