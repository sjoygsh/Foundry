# ADR-0092: Exposure is measured by the renderer and adapted by a value the game steps

**Status:** Accepted 2026-11-17, when the owner requested M42 Step 1; implemented in M42 (2026-11-18, tag `m42`)
**Date:** 2026-11-17
**Informed by:** ADR-0056, ADR-0013, ADR-0070, ADR-0071, `docs/design/tone.md` §5

## Context

Until M42 a 3D frame's exposure is a fixed EV100 that a sample writes into `FrameView`. M41's
skies made that fail in the obvious place: a camera walking from a 10,000 cd/m² yard into a
room lit at a few hundred needs about five stops more exposure, and no single number serves
both. Automatic exposure needs a measurement of the frame and a rule for following it. The RHI
has no compute until M75, so the usual GPU histogram is not available, and the pre-exposure that
ADR-0056 multiplies into lit output is a CPU number in the frame uniform.

## Decision

**The renderer measures; the game adapts.**
- When a frame's tone asks for it, the renderer copies one small level of the bloom down chain
  (the first no wider than 128 texels) into the frame slot's readback buffer. When the slot comes
  round again, `frames_in_flight` frames later, its bytes are complete; the renderer reads them,
  divides out the exposure that frame used, and builds a 64-bin histogram of log2 luminance and
  the mean between two percentiles. `Renderer.measurement()` answers it with its frame index.
- `render3d.Exposure` is a value the game owns and steps with its own `dt`, as `nav.Crowd` and
  `anim.Player` are. It turns a measurement into a target EV100 (K = 12.5, minus a compensation,
  clamped), approaches it exponentially in EV at separate up and down speeds, holds without a
  measurement, ignores a non-finite one, and resets on a cut. Its answer is written into
  `FrameView.exposure_ev100`, which stays the one exposure input.
- It is presentation only: nothing it computes reaches a simulation.

## Consequences

- No compute, no GPU-side reduction, no stall: the measurement rides on a level bloom already
  draws, and the CPU work is a histogram over about 2,300 texels.
- The lag is `frames_in_flight` frames, invisible against adaptation times of a second.
- Adaptation is testable on null with fixed steps, and two cameras can adapt independently.
- The game must step it; a sample that forgets gets a fixed exposure, not a wrong one.

## Alternatives

- **A GPU reduction to 1×1 read in the tone pass:** keeps exposure on the GPU, but then the lit
  shaders' pre-exposure must read a texture too, and adaptation needs time on the GPU. Rejected:
  more passes, and the lit model would change.
- **Adaptation inside the renderer:** hides a clock in `render3d`, and makes readback tests depend
  on frame timing. Rejected for the same reason `anim.Player` is a value.
- **Average log luminance without a histogram:** cheaper, but one blazing sky texel or a dark half
  of the screen swings it. Rejected; the histogram costs nothing at this size.

## Revisit if

- The measurement copy and read cost over 0.1 ms of GPU or CPU time at 4K on the Windows PC
  (M75's compute histogram then replaces the copy, leaving `Exposure` unchanged).
- A game needs exposure decided before the frame it lights (a lag of zero frames).
