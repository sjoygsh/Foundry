# ADR-0096: A screen's layout is content, and the kernel runs it

**Status:** Accepted 2026-11-19, when the owner asked for M44 Step 1; implemented in M44 (2026-11-20, tag `m44`)
**Date:** 2026-11-19
**Informed by:** ADR-0024, ADR-0041, ADR-0020, ADR-0021, `docs/design/game-ui.md` §9–§10,
`docs/design/ui.md` §3 and §14

## Context

ADR-0041 made a game's look content and kept its layout in code. It said that might not scale:
"it may not be at fifty" screens. A mod could re-skin a screen but not rearrange it. M44's row
asks for content-described layouts.

Three constraints shape the answer:
- **The kernel:** it sits at L1 with no `data`, so it cannot read a record.
- **Identity:** a content-authored widget needs an id that survives a mod reordering it. `ui.md`
  §3 forbids a UI id from *being* a content ID, and §14 left open whether one may be *derived*
  from one.
- **Immediate mode:** the kernel's model stays immediate. ADR-0024 rejected a retained widget
  tree on I1 grounds, and nothing here changes that argument.

## Decision

1. **`foundry:ui_layout` is an engine record in `asset`.** It is a flat list of named nodes,
   each naming its parent. A parent must appear earlier, so the list cannot hold a cycle, and
   sibling order is list order.
   - **Its parts:** containers (`stack`, `grid`, `overlay`, `scroll`, `repeat`), §7's widgets,
     and optional box fields (`fit`, points or `fill` by weight; align, justify, anchor).
   - **Refusals:** `fpack` and the loader each refuse a malformed layout by name.
   - **At load:** a layout that fails warns, and its screen draws nothing.
2. **`app` resolves it into `ui.Layout`,** a plain kernel value, as a theme becomes `ui.Style`.
   A new content generation resolves it again.
3. **The kernel lays it out in two passes,** measure then place, in `ui/box.zig`, and
   **`ui.Screen` runs it each frame** through the ordinary widgets' explicit-bounds forms.
   - **No state of its own:** no widget object persists. A frame's layout is recomputed, and
     state lives where it always has, keyed by id.
   - **Mixing:** code layouts are unchanged and may share a frame with a screen.
4. **A content widget's id is derived, never equal:** `Id.child(Id.ofContent(layout), node
   name)`, and `childIndex` below a `repeat`.
   - **Why the name:** a reorder or re-parent keeps state, and a rename resets it.
   - **Never stored:** the result is never persisted and never compared with a content ID.
5. **A game binds by node name for one frame:** values in and results out (`clicked`, `changed`).
   - **Not checked against each other:** a binding no node uses is ignored, and a node with no
     binding draws a neutral default.
   - **Reported:** both are counted for the game's tests.
   - **Policy stays code:** what a click means is still the game's.
6. **Words are literals or `@bindings`.** M46 adds string-table keys to the same field.
7. **Nothing in the table yet.** M48 publishes layouts and the runner.

## Consequences

- **A mod can rearrange a game's screen,** not only skin it, by overriding one record, and the
  game needs no code for it.
- **Node names become a contract between a game and its layouts.** They are the game's names,
  not the engine's, but renaming one breaks a mod's layout that still uses it.
- **The kernel gains a real measuring layout** for content, while the cursor regions stay for
  code. That is two layout styles, a cost stated plainly. Code may call the box layout too.
- **Placement and focus order leave game code.** The court's `menus.zig` loses its row
  arithmetic.
- **Cost:** a schema to keep compatible, its kinds and field names fixed at acceptance
  (`CLAUDE.md` §7).

## Alternatives considered

- **A nested tree format.** It reads more naturally, but `data` has no recursive struct. The
  flat list says the same and cannot hold a cycle.
- **A retained widget tree built from the layout.** It is the conventional shape, but ADR-0024
  rejected retained widgets on I1 grounds. Running the layout through the immediate kernel each
  frame keeps one model.
- **Ids from node position.** It is simpler, but a mod reordering rows would reset their state,
  and that is exactly the case this exists for.
- **Ids equal to a content ID per node.** That would mean a content ID per widget, persisted
  identity for runtime-only state, and `ui.md` §3's trap.
- **A layout language with expressions or scripts.** It is more powerful, but it is a second
  scripting surface beside Lua (ADR-0028). Logic stays in the game or its scripts.
- **The kernel reads records itself.** That needs `data` at L1, and breaks ADR-0024's placement
  for no gain over a resolved value.

## Revisit if

- A game's screen needs a constraint the two passes cannot express: one size depending on a
  sibling's, or a layout needing a third pass.
- The per-frame layout pass exceeds `game-ui.md` §13.2's budget on a real screen.
- Mods break on node renames often enough that a game wants node names versioned.
