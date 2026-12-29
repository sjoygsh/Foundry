# ADR-0115: A save slot is one file, holding its label, its picture and the save

**Status:** Accepted 2026-12-25, when the owner accepted M50's design (proposed the same day); implemented in M50 (2026-12-29, tag `m50`)
**Date:** 2026-12-25
**Builds on:** [ADR-0102](0102-a-save-carries-its-package-set-and-each-mods-storage.md)

## Context

A save screen shows a picture, a name, the time played and the mods for every save, without reading every world. An
`.fsav` has no room for these: its header has no spare field, and an unknown flag is refused. Its package set also
cannot be read without the whole file. Players copy saves and send them to each other.

## Decision

1. **A slot is one `.fslot` file:** a versioned header, the picture, then an unchanged `.fsav`.
2. **`app.Slots` reads and writes it, and treats the save as opaque bytes.** `app` cannot see `scene`, and does not need to.
3. **Listing reads only the front of the file.** The header repeats the package list so that a row can show it.
4. **The header is for showing.** What a load does is decided by the `.fsav`. If the two disagree, only a label was wrong.
5. **Files are numbered.** A label is data and never a path.
6. **A damaged slot is listed with its reason, and never deleted by the engine.**

## Consequences

- A slot is replaced whole, so its picture is always its own.
- `.fsav` stays at version 2, and tools that read it need only skip the front.
- The package list exists twice in a slot.
- An uncompressed picture adds about 230 KB to each slot.

## Alternatives considered

- **`.fsav` version 3 with a label and a picture.** Rejected: a world's format would then carry a screen's needs, and a
  server or a tool that saves a world has no picture.
- **A picture and a label in files beside the save.** Rejected: they get separated, and two files cannot be replaced at once.
- **One index file for all slots.** Rejected: it disagrees with the folder as soon as a player copies a save in.

## Revisit if

- Slots are measured past a few megabytes, or a platform's cloud save (M147) limits their size.
- A game needs the engine to understand something between the header and the save.

## Implementation note — M50 (2026-12-29)

- **The belfry has eight slots and an autosave.** A picture is asked of the renderer and arrives some frames later, so a save
  waits a few frames to be written, and one whose picture never comes is written without it.
- **Taking a save rebuilds the running game's derived state,** so that a saver and a loader go on as the same run. It is why
  a run that saves ends on other ticks than one that does not.
