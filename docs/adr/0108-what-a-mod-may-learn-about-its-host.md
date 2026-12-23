# ADR-0108: A mod may learn which game it is in, and nothing about whose machine

**Status:** Accepted 2026-12-22, when the owner accepted M48's design (proposed the same day); implemented in M48 (2026-12-23, tag `m48`)
**Date:** 2026-12-22

## Context

`public-abi.md` §18's fifth question asked what a mod may learn about its host. A mod that supports
two games needs to know which one it is in. A mod that scales its own detail needs to know what a
frame costs.

M45 then found the other side of the question. An audio output is often called "<name>'s headphones",
so publishing output names would hand a person's name to every mod. A display, a GPU, a user directory
and a locale list identify a person or a machine in the same way, each to its own degree.

## Decision

1. **Freely told:** the application's package ID and version, Foundry's version, the operating system's
   and the renderer's kind as a number, whether a window exists, the chosen language, and the renderer's
   counts for the last frame.
2. **Told by grant:** the names of audio outputs, with the right to choose one.
3. **Never told:** device and display names, user names, paths, network addresses, and the operating
   system's list of preferred languages.
4. **Counts are not times.** `render3d_stats` answers draws, triangles and the like. Timings stay in the
   profiler's calls, which v1 already publishes.

## Consequences

- A mod can adapt to a game and to its load without an engine-specific trick.
- A new capability has a rule to be tested against: does it say something about the game, or about the
  person?
- **Cost:** a native mod can call the operating system itself and learn all of this. As with ADR-0105,
  the table declines to be the source. It cannot prevent it.
- **Cost:** a mod that wants to work around one GPU's bug cannot find out which GPU it is on.

## Alternatives considered

- **Nothing, leaving identity to content.** Rejected: a game can declare a record that names itself, but
  each would do it differently, and a mod would need every game's schema.
- **Everything, since native code can find out anyway.** Rejected: script mods cannot, and M49 binds the
  same table.
- **GPU name by grant.** Rejected for now: no mod needs it, and a workaround for a device belongs in the
  engine.

## Revisit if

- A mod needs a fact on the "never" list for something a player would agree to.
- M147's crash reports need to include what mods were told.

## Implementation note — M48 (2026-12-23)

Built as decided, as `host_info`, `render3d_stats`, `locale_current` and the `audio_output_*` calls. Foundry's
version is `build.zig.zon`'s, which says 0.0.0 until a release sets it.
