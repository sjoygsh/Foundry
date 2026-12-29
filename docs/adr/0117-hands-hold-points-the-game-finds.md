# ADR-0117: A figure's hands hold points the game finds

**Status:** Accepted 2026-12-25, when the owner accepted M50's design (proposed the same day); implemented in M50 (2026-12-29, tag `m50`)
**Date:** 2026-12-25
**Builds on:** [ADR-0073](0073-inverse-kinematics-corrects-a-pose.md)

## Context

A keeper on a ladder, a ledge or a rope looks wrong unless their hands are on it. `animation-ik.md` left that to the first
body that climbs. The two-bone solver serves an arm as it is. `Feet` does not: it looks for the ground, lowers the pelvis
and tilts the foot.

## Decision

1. **`foundry:animation_set` version 4 has `arms`:** a shoulder, an elbow, a wrist, and where the palm is from the wrist.
2. **`anim.Hands` holds a world point for each arm, or none,** with a weight that eases, a wrist rotation if one is given,
   and letting go when the point is out of reach.
3. **The game finds the points.** The engine has no ladder, ledge or handle.
4. **Hands are applied last,** after feet and aims, since both move the shoulders.
5. **It is presentation,** never saved and never read by the simulation.

## Consequences

- One call serves a rung, a ledge, a rope, a carried thing and a door handle.
- The hand is one joint. Fingers stay as the clip has them.
- A clip still has to bring the hands near the point. The solver corrects centimetres, and does not invent a climb.

## Alternatives considered

- **Reuse `legs`.** Rejected: a leg's rules are about ground, and every one would need switching off.
- **An engine climbing system.** Rejected: what can be climbed, and how, is a game's (I5).
- **Clips alone.** Rejected: they fit one rung spacing and one ledge height.

## Revisit if

- A solver over more than two bones (M54) replaces the two-bone one.
- Games need fingers that close on a shape.

## Implementation note — M50 (2026-12-29)

- **Hands go on after feet and aims,** and a rope's drop is worked out once, from the hands' own path.
