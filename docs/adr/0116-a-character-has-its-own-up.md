# ADR-0116: A character has its own up, which only the game turns

**Status:** Accepted 2026-12-25, when the owner accepted M50's design (proposed the same day); implemented in M50 (2026-12-29, tag `m50`)
**Date:** 2026-12-25
**Builds on:** [ADR-0051](0051-3d-collision-without-dynamics.md) and [ADR-0075](0075-platforms-and-pushing-without-dynamics.md)

## Context

A world has one up, set before any character exists. `collision-extras.md` §3 said that walking on walls needs an up that
changes with each step, "a different controller, not a field", and left it to M50. The controller has since been read
again. Each move already works along one local up, for walking, steps, snapping, ceilings and being carried, and a test
shows that a tilted world gives the same answers.

## Decision

1. **`Character` holds its own up,** copied from the world when it is added.
2. **`setCharacterUp` turns it,** about the centre of the capsule's lower sphere. It answers `Blocked`, and changes nothing,
   if the turned capsule would overlap something. It asks for the ground again at once.
3. **The engine never turns a character by itself.** The game picks the up, from the ground's normal or from anything else.
4. **At +Y nothing changes,** bit for bit.

## Consequences

- Walking on walls, inside a ring or round a small planet uses the one controller.
- Two characters in one world may disagree about up, and pushing between them follows each one's own.
- An outside corner needs the game's own query round the edge, because snapping looks only straight down.
- A figure's facing cannot be taken from the capsule's rotation, which jumps near straight down.

## Alternatives considered

- **A second controller.** Rejected: it would be the same code with one variable renamed, and two sets of faults.
- **Turn automatically to the ground's normal.** Rejected: which surfaces hold is a game's rule (I5), and every slope would
  tilt every character.
- **Turn the world and move everything else.** Rejected: every body would move so that one character need not.

## Revisit if

- Dynamics (M51) give a character a body with a rotation of its own.
- Games keep writing the same outside-corner query.

## Implementation note — M50 (2026-12-29)

- **One controller was enough.** Every pin of a +Y character stayed bit for bit.
- **Which surfaces hold, and the turn at a corner, are the belfry's,** in its content and its own code.
