# ADR-0109: `abi` sees `anim`, `nav` and `locale`

**Status:** Accepted 2026-12-22, when the owner accepted M48's design (proposed the same day); implemented in M48 (2026-12-23, tag `m48`)
**Date:** 2026-12-22

## Context

`abi` may import only what `build.zig` grants it, and it may only translate (ADR-0026). M25 granted it
`render3d` and `physics3d` and said "never `anim`", because v6 published no animation.

M48 publishes animation, navigation and strings. Their types live in `anim`, `nav` and `locale`. None of
the three is reachable through a module `abi` already has, except by re-exporting it, which would hide the
dependency rather than avoid it.

Three pieces also have no shared home. Both 3D samples carry their own copy of the code that turns a
`foundry:nav_mesh` recipe into build sources, and each evaluates its own characters' poses. A mod's
navigation mesh and animated instance need both, and `abi` must not grow a third copy.

## Decision

1. **`abi` is granted `anim`, `nav` and `locale`.** All three sit below it, so these are ordinary downward
   edges. This amends `public3d.md` §15's ninth row and `CLAUDE.md` §4.3's "never `anim`". `rhi` remains
   the module it never sees.
2. **Turning a recipe into sources becomes shared engine code in `app`,** which is granted `nav`. The two
   samples use it and lose their copies.
3. **Evaluating an animator entity into a skinning palette becomes shared code in `scene`,** beside
   `foundry:animator`. `render3d.Instances` gains a palette for an instance. It never learns what an entity
   is.
4. **`abi` keeps slots, not systems.** A mod's meshes, crowds, screens and jobs are owned by host slots,
   as v6's bodies are. The subsystem does the work, and the host decides when.

## Consequences

- Animation, navigation and strings are published from the same types the engine uses.
- The samples get smaller, and a mod's mesh is built by the code the game's is.
- **Cost:** `abi` now sees 19 modules. The rule that it only translates carries more weight, and each step
  has to be read against it.
- **Cost:** a host that publishes everything links everything. Zig drops what is not referenced, but the
  table references all of it.

## Alternatives considered

- **Re-exporting the types** through `scene`, `app` and `asset`. Rejected: the dependency would exist and
  the build graph would not show it, which defeats I7.
- **Handing `abi` function pointers for each operation.** Rejected: it writes the interface twice, and the
  second copy has no type checking against the first.
- **An engine service in `app` that owns crowds and animators.** Rejected: `app` owns no world
  (ADR-0026), and `agents.md` §6.1 already declined it for games.

## Revisit if

- `abi` needs a module above L4, or `rhi`.
- A host that publishes only a few groups measurably pays for the rest.

## Implementation note — M48 (2026-12-23)

Built as decided. The shared recipe code is `app.NavRecipe`, and the shared pose code `scene.animation.Figure`,
which both samples' figures use with every pinned hash unchanged. `render3d.Instances` takes a palette by
`setPose`.
