# ADR-0093: The camera's response is a record a frame names

**Status:** Accepted 2026-11-17, when the owner requested M42 Step 1; implemented in M42 (2026-11-18, tag `m42`)
**Date:** 2026-11-17
**Amends:** ADR-0056's "one Neutral tone map before sRGB"
**Informed by:** ADR-0056, ADR-0083, ADR-0084, ADR-0053, `docs/design/tone.md` §3, §4, §6–§8

## Context

ADR-0056 fixed one tone map, Khronos PBR Neutral, and `light.md` §3 said "one tone map, not an
enum". M42 brings a second curve, automatic exposure, bloom and colour grading. Each is a choice
an artist makes per scene and a mod would want to change, so where they live, and what a frame
that chooses none looks like, constrains every later post-process milestone (M84's lens effects,
M87's blending, M94's HDR output).

## Decision

- **`foundry:tone`** is an engine record: a curve (`neutral`, the default, or `agx`), exposure
  (`fixed` with an EV100, or `auto` with its range, compensation, speeds and percentiles), bloom
  (strength and radius; 0 is off) and an optional grade.
- **`foundry:color_grade`** is white balance (temperature, tint), contrast, saturation and ASC
  CDL's slope, offset and power, applied scene-referred before the curve, and an optional
  **`foundry:color_lut`**, compiled from a `.cube` file into `.flut` and applied display-referred
  (to the sRGB-encoded value) after the curve. The LUT is a `d2` strip of slices; the RHI gains
  no 3D texture for it.
- **The frame names one tone** (`FrameView.tone: ?ToneHandle`), as it names one environment.
  A frame naming none draws exactly M41's frame: Neutral, no bloom, no grade, no measurement.
- **AgX** is the second curve, implemented in Foundry from its published construction (inset
  matrix, log2 encoding, a closed-form sigmoid, outset matrix); no code is copied.
- One tone pipeline serves both curves by a uniform.

## Consequences

- Every readback since M22 stays valid, and a game that wants nothing new pays nothing.
- A content mod changes a scene's look by overriding a tone or grade by ID.
- Later post-process work adds fields or records beside these rather than reshaping them; M94
  adds a display transform after the curve, which is why the LUT's input is defined as sRGB.

## Alternatives

- **A `Config` field instead of records:** simpler, but not moddable and not per scene. Rejected (I5).
- **ACES as the second curve:** its fits skew hue in bright saturated light, which is exactly the
  case M42 is for, and its full reference transform is far more than a second curve. Rejected.
- **A 3D texture kind for the LUT:** cleaner sampling, but a new RHI kind for one 32-slice table.
  Rejected until volumes need one.
- **Baking grade and curve into one HDR LUT:** one lookup at runtime, but the curves' readbacks
  would move by the LUT's precision and Neutral's pins with them. Rejected.

## Revisit if

- A third curve is asked for by a game, or AgX's readbacks cannot be held within ±2/255 of its
  reference.
- M94's display transform cannot sit after the curve without changing the records.
