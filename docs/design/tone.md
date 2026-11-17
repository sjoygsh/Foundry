# Design: M42 — Tone and exposure: a second tone map, auto-exposure, bloom and colour grading

**Status:** Complete 2026-11-18, tag `m42`. Accepted 2026-11-17, when the owner asked for Step 1, with §13 as written; all nine steps are done, each step's Resolution following §14.
**Date:** 2026-11-17
**Baseline:** `1ddb888`, tag `m41`. M0–M41 are complete; M45 is parked after its Step 9
(ADR-0091).
**Decisions:**
- ADR-0048 (linear lighting, reversed-Z), ADR-0053 (assets are not the renderer), ADR-0056
  (photometric units, EV100 pre-exposure of lit output, one Neutral tone map), ADR-0083 (one
  environment a frame), ADR-0084 (texture kinds, no view objects) and ADR-0013
  (deterministic-friendly) constrain it.
- [ADR-0092](../adr/0092-exposure-is-measured-by-the-renderer-and-adapted-by-a-value.md)
  (accepted): the renderer measures each frame's luminance from a small level of the bloom
  chain, read back to the CPU a ring of frames later; adaptation is `render3d.Exposure`, a
  value the game owns and steps, which answers the next frame's EV100. Presentation only.
- [ADR-0093](../adr/0093-tone-is-a-record-a-frame-names.md) (accepted): the frame's camera
  response is a content record, `foundry:tone` — a curve (Neutral or AgX), exposure (fixed or
  automatic), bloom, and an optional `foundry:color_grade` with a display LUT from a `.cube`
  file. A frame naming none is M41's frame bit for bit. It amends ADR-0056's "one tone map".

---

## 1. Purpose and boundary

The roadmap's row for M42 reads: *"A second tone map, auto-exposure, bloom and colour grading;
also these against M41's bright skies."* M41's §15 adds why now: a sky makes bright pixels
common, and only a fixed EV100 and Neutral's roll-off stand between them and the screen.

**Runnable result.** `sandbox3d` walks from the day yard into the room and the picture adapts,
the sun's specular highlights and the lamp's spot bloom, and the `dusk` content mod turns the
same scene to AgX with a warm grade and a LUT, with no code. The court's night keeps its look,
its beacons glow, and its ending runs keep every simulation pin. Both run on macOS/Metal and
Windows/Vulkan.

**Exit condition.** Every new readback (each curve, the grade, the LUT, bloom, the measured
luminance) matches its CPU reference within ±2/255 on Metal and ±3/255 on Vulkan, as M22's do
(light.md §10); a frame naming no tone record reads back M41's bytes; adaptation from the yard
into the room settles within its record's time and never reads a NaN; every tour and court pin
holds; frame work stays within M41's pacing with nothing skipped.

**In:** the AgX curve beside Neutral; automatic exposure; bloom; a parametric grade and a
display LUT; the records that carry them; the overlay's lines; both samples on both backends.

**Not in, each with its owner (rule 17):**
- HDR displays and wide gamut, which need a display transform after the curve: M94.
- Lens effects — depth of field, motion blur, flares, dirt, vignetting: M84.
- Blending tone records by camera position (volumes): M87, beside blending environments.
- Compute-shader histograms: M75, which brings compute; §5 is shaped so its measurement can be
  swapped without the records or `Exposure` changing.
- Publishing the frame's tone record and reading its exposure through the table: M48.
- Local exposure (per-region, as Unreal's): M85, beside the sky's scattering, which is what
  first needs it.

## 2. What exists

- **The tone pass** (`engine/src/render3d/renderer.zig`, `shaders/tone.metal`,
  `tone.vert.glsl`, `tone.frag.glsl`): one full-screen triangle reads the single-sampled
  `rgba16_float` HDR target (the world pass's resolve at 4×) and writes Khronos PBR Neutral to
  the sRGB surface, whose hardware encode finishes it. It has one bind group (the HDR texture and
  a sampler) and no uniform.
- **Exposure** (`lighting.zig`): `FrameView.exposure_ev100: ?f32`, packed into the frame uniform
  as `exposureScale(ev) = 2^-ev / 1.2`, multiplied into lit output and the sky; unlit output is
  never exposed (ADR-0056). Null scales by 1. Both samples' configs carry a fixed
  `exposure_ev100` (`light_settings.zig`).
- **The CPU reference** `lighting.toneMap` (Neutral) and its tests, which every M22-era readback
  is expressed through.
- **Frame slots:** `frames_in_flight` (default 2) slots; `beginFrame` waits for a slot's previous
  use, so anything that slot's last frame wrote is complete when it comes round again.
- **RHI:** `copyTextureToBuffer` from one level of a single-sampled colour texture into a
  `readback` buffer; render targets have one mip level and no views (ADR-0084); `rgba16_float`,
  `r16_float`, `r32_float`; additive blending (M29's particles). No compute (M75).
- **Records:** `foundry:environment` and `foundry:light` (`asset`), the pattern this follows:
  a schema in `asset`, a handle in `render3d`, the frame names one.
- **The overlay's** renderer lines (`debug/profiler_panel.zig`) already name the environment.

## 3. The tone pass, in order (`render3d`)

After the world pass, with bloom or automatic exposure on, the renderer records:

1. **The bloom chain down** (§6): the HDR target into level 1 (half size), and so on.
2. **The chain up**, back to level 1.
3. **The measurement copy** (§5): one small level of the down chain into this slot's readback
   buffer.
4. **The tone pass**, per pixel:
   1. HDR (already pre-exposed) mixed with bloom: `mix(hdr, bloom, strength)`;
   2. the grade's scene-referred part (§7): white balance, contrast about mid grey, saturation,
      slope, offset and power;
   3. the curve: Neutral or AgX (§4);
   4. the grade's LUT, display-referred (§7), if it has one;
   5. the surface's sRGB encode, as now.

Without a tone record the pass is today's exactly: Neutral, no bloom, no grade, no copy. That
keeps every readback since M22 and every pin unmoved, and a game that wants nothing new pays
nothing new.

The tone pipeline gains a uniform (curve, strength, the grade's 3×3 white-balance matrix and its
other parameters, LUT size) and two bindings (bloom level 1, the LUT). One pipeline handles both
curves by a uniform branch; a fragment branch on a uniform costs nothing measurable here and
halves the variants.

## 4. The second curve: AgX

**Why AgX.** Neutral keeps a material's hue and saturation up to a bright threshold, which is
what product shots want; under a bright sky or a saturated beacon it keeps saturated colours
saturated far into the highlights, so a blue sky stays a hard cyan. AgX desaturates towards
white as light grows, the way film and eyes do, and its hues do not skew as the fitted ACES
curves' do (a bright blue going purple, a red going orange). It is the default in Blender since
4.0, and Godot and three.js ship it. ACES's reference transforms were the alternative; their
fits skew hue, and the full RRT/ODT is far more than a second curve needs.

**What it is.** AgX's published construction, implemented in Foundry from that description:
1. an inset matrix from linear Rec.709 into AgX's working primaries;
2. log2 encoding between −12.47 and +4.026 EV about mid grey 0.18, normalised to 0..1;
3. AgX's sigmoid, evaluated in closed form from its published parameters (not a polynomial fit
   copied from anywhere);
4. the outset matrix back, and the curve's display gamma undone into linear, so the surface's
   sRGB encode finishes it as it finishes Neutral.

No code is copied; the constants are derived in a developer script in scratch from the
published description, written into `lighting.zig` with their derivation in a comment, and
pinned by the CPU reference's tests at known inputs (mid grey, a stop above and below, the
clip points, pure primaries at 16× white).

**"Looks"** (AgX's punchy or golden variants) are a grade, not a curve: §7 carries them.

## 5. Automatic exposure (`render3d`, ADR-0092)

### 5.1 Measuring

The renderer copies one level of the bloom down chain to the CPU: the first level no wider
than 128 texels (64×36 at 1080p, 8 bytes a texel, 18 KB). The chain's Karis-weighted 13-tap
downsample (§6) is a good box filter, so the level is a fair average of its footprint, and the
measurement costs no pass of its own. With bloom off and automatic exposure on, the down chain
is still recorded as far as that level, and the up chain not at all.

The copy goes into the slot's readback buffer. When that slot comes round again,
`frames_in_flight` frames later, its bytes are complete; the renderer reads them before
recording over them and builds the **measurement**:
- each texel's luminance (Rec.709 weights), divided by the exposure scale that frame used, so
  it is absolute cd/m² again;
- a histogram of log2 luminance, 64 bins from −10 to +22 EV100;
- the mean log luminance between two percentiles (defaults 50% and 95%, so a dark half and a
  few blazing texels do not swing it), optionally centre-weighted;
- the frame index it came from.

`Renderer.measurement()` answers the latest one, or none before the first arrives. Nothing in
this is simulation: it is read once a frame and changes only what is drawn.

### 5.2 Adapting

`render3d.Exposure` is a value, owned and stepped by the game (as `nav.Crowd` and `anim.Player`
are), not state hidden in the renderer:

```zig
var exposure = render3d.Exposure.init(tone_record.exposure);
// each frame:
exposure.step(renderer.measurement(), dt);
view.exposure_ev100 = exposure.ev100();
```

- The target is `log2(L × 100 / 12.5) − compensation`, clamped to the record's `min_ev100` and
  `max_ev100` (the standard calibration constant K = 12.5).
- It approaches the target exponentially in EV, faster brightening than darkening (the record's
  `speed_up` and `speed_down`, per second): `ev += (target − ev)(1 − e^(−speed·dt))`.
- `reset(ev)` jumps, for a cut or a load; a fixed record never adapts and answers its EV.
- A missing measurement holds; a non-finite one is ignored.

So a readback test steps it with fixed `dt` and gets the same EV every time; the game owns the
timing, and two windows with two cameras have two adaptations.

**The lag is two frames.** Against adaptation times of a second it cannot be seen, and it buys
no stall and no compute. The pre-exposure stays a CPU number in the frame uniform, as ADR-0056
has it, so the lit model and the sky change nothing.

## 6. Bloom (`render3d`)

The method of Jimenez (Call of Duty: Advanced Warfare, 2014), physically based and with no
threshold:
- **Down:** up to six levels, each half the last, stopping before a side falls below 8. Each is
  a separate `rgba16_float` render target (render targets have one level and there are no views,
  ADR-0084). The 13-tap filter; the first level weights its four groups by `1 / (1 + luma)`
  (Karis's average), so a single blazing texel cannot flicker into a large glow.
- **Up:** from the smallest, a 3×3 tent added into the next larger level by additive blending,
  its radius in texels of that level, ending at level 1.
- **Mix:** in the tone pass, `mix(hdr, bloom, strength)` — energy is moved, not added, so bloom
  never brightens the frame's average, and automatic exposure is not chasing its own glow.

The chain is made with the HDR target and remade with it; it costs nothing when no frame turns
bloom on. At 1080p the chain is about a third of the HDR target's memory.

## 7. Colour grading (`asset`, `render3d`)

### 7.1 `foundry:color_grade`

```
foundry:color_grade sandbox3d:grades.dusk {
    temperature 5200        // kelvin, 1667 to 25000; 6500 is none
    tint 0.0                // −1 green to +1 magenta
    contrast 1.1            // about mid grey, in log2
    saturation 0.9
    slope { r 1.05 g 1.0 b 0.95 }
    offset { r 0 g 0 b 0 }
    power { r 1 g 1 b 1 }
    lut sandbox3d:luts.dusk // optional
}
```

The scene-referred part runs on linear, exposed values before the curve, in this order:
1. **White balance** as a von Kries adaptation in the CAT02 space, from the D65 white to the
   white of `temperature` and `tint` (Kang et al.'s fit of the Planckian locus), folded into one
   3×3 matrix on the CPU when the record loads;
2. **contrast** about 0.18 in log2;
3. **saturation** about Rec.709 luminance;
4. **slope, offset and power**, ASC CDL's three, on values clamped at zero.

These are what a colourist exchanges (a `.cdl` carries the last three and saturation), and every
default is the identity.

### 7.2 The LUT, display-referred

A `.cube` file (Adobe's format, as Resolve, Photoshop and most graders write it): `LUT_3D_SIZE`
from 2 to 64, `DOMAIN_MIN`/`DOMAIN_MAX` at their defaults, `TITLE` ignored; a 1D LUT, another
domain, a size past 64 or a short table is refused by name. It applies after the curve, to the
sRGB-encoded value, which is what a LUT made on a display image expects; the shader encodes,
looks up, and decodes back to linear for the surface's hardware encode.

`foundry:color_lut` is the compiled asset, its source the `.cube` file, compiled by `author`
like an image, into `.flut`: a versioned header (I8), the size, and `size³` `rgba16_float`
texels. It is uploaded as one `d2` texture `size²` wide and `size` high, slices side by side, and
the shader interpolates between the two nearest slices itself. That needs no 3D texture in the
RHI; a third texture kind is a decision for whichever milestone first needs volumes (M85's fog),
not for a 32-slice table.

## 8. `foundry:tone` and the frame (`asset`, `render3d`, ADR-0093)

```
foundry:tone sandbox3d:tones.day {
    curve neutral                  // neutral (default) | agx
    exposure {
        mode auto                  // fixed (default) | auto
        ev100 12                   // fixed's value, and auto's start
        min_ev100 3  max_ev100 15
        compensation 0
        speed_up 3  speed_down 1
        low_percent 50  high_percent 95
        centre_weight 0
    }
    bloom { strength 0.04  radius 1 }    // strength 0 is off
    grade sandbox3d:grades.day           // optional
}
```

- `render3d` holds a tone as a `ToneHandle` (the record, its grade folded into a uniform, the
  LUT's texture); `FrameView.tone: ?ToneHandle` names one, and null is M41's frame. A tone whose
  LUT is not yet resident draws without it, as a pending environment lights nothing.
- `FrameView.exposure_ev100` stays the one exposure input; with an automatic record the game
  writes `Exposure`'s answer there. A fixed record's EV is the one a game would have written, so
  both samples' `exposure_ev100` moves into their tone records and their configs name a tone.
- A mod overrides a tone or grade by ID, as any record (I3).

## 9. Statistics and the overlay

`Stats` gains the tone's content ID, the curve, the exposure EV100 used, the latest measured
mean luminance and its age in frames, and the bloom levels drawn. The overlay's renderer lines
name them beside the environment.

## 10. The samples

- **`sandbox3d`:** `sandbox3d:tones.day` (Neutral, automatic, bloom 0.04) for the yard and
  `sandbox3d:tones.room` (the same, a lower `min_ev100`) inside, chosen with the environment by
  the camera; `--tone=off` names none, which is M41's frame. Stepping into the room adapts
  smoothly; the sun's specular on the spheres and the lamp's spot bloom. The `dusk` mod overrides
  the day's tone with AgX, a warm grade and a small `.cube` LUT made by a script in
  `scripts/m42/`, with no code.
- **`court`:** `court:tones.night`, Neutral as now, automatic within a narrow range about the
  night's EV, bloom on the beacons; the menu's state and the endings unchanged. `noon` gains its
  own tone.
- **Tours and endings** gain a check that their frames drew with the tone they name (on) or none
  (off), as M41's tours check skies, since no tone setting can move a simulation pin.

## 11. The public table, platforms and verification

### The public table

Nothing in M42. Choosing the frame's tone and reading its exposure join M48's row with M41's
environment.

### Platform assessment

- **Metal and Vulkan** each get the new shaders by hand (ADR-0049): `bloom.metal` and
  `bloom_down.frag.glsl`/`bloom_up.frag.glsl` (the tone pass's vertex shader reused), and the
  tone shaders extended; SPIR-V profiles for each.
- **Readbacks** on Vulkan copy from a single-sampled `rgba16_float` level, which `rhi` already
  proves; the slot-ring read is backend-agnostic.
- **Windows/Vulkan** needs the PC for validated readbacks and windowed runs (Step 8). **Linux**
  needs no run: nothing Linux-specific changes (3d.md §10.2).

### Verification

- **CPU references:** AgX at its pinned points; the grade's matrix against published CAT02
  values at 2856 K and 6500 K; contrast, saturation and the CDL at identity and known values;
  `.cube` parsing and every refusal; the LUT's interpolation against a direct trilinear lookup;
  the histogram's mean over known texels; `Exposure.step` over a fixed sequence pinned by hash,
  its clamps, its reset and its refusal of NaN.
- **Records:** every field's range refused by name; a tone naming a missing grade, a grade
  naming a missing LUT; `.flut`'s version and size refused by name; compiled bytes pinned.
- **Readbacks (Metal, then Vulkan):** each curve over a ramp of HDR values; the grade and the
  LUT over the same ramp; bloom from a single bright texel (its spread, its total energy kept
  within 1%, and Karis's average bounding a firefly); the measurement of a uniform frame at
  three luminances to within 1%; none-named frames equal to M41's bytes, at 1× and 4×.
- **Guards broken:** each refusal and each order (grade before curve, LUT after; luminance
  divided by the frame's own exposure) is broken once and must fail a test.
- **Windowed:** the yard→room walk's EV trace reaches 90% of its step within the record's time;
  frame work p95 against M41's figures at 16.67 ms pacing, nothing skipped.

## 12. Implementation order — nine steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit.
There is no automatic chaining.

### Step 1 — `asset`, `author`: the records and the LUT
§7.1, §7.2's `.cube` and `.flut`, §8's record. `foundry:tone`, `foundry:color_grade`,
`foundry:color_lut`; the parser, the compiler, every refusal; bytes pinned.
**Exit:** a tone naming a grade naming a LUT compiles and loads, and each malformed record or
`.cube` is refused by name.

### Step 2 — `render3d`: the CPU references and `Exposure`
§4's AgX in `lighting.zig`, §7.1's grade, §7.2's lookup, §5.1's histogram and §5.2's
`Exposure`, all pure, on null.
**Exit:** each reference holds its pinned values, and `Exposure` over a fixed sequence folds to
one pinned hash.

### Step 3 — `render3d`: tones, the curve, the grade and the LUT
§3's pass order without bloom, §8's `ToneHandle` and `FrameView.tone`, the tone uniform and LUT
binding, on Metal and in GLSL.
**Exit:** Metal readbacks of each curve, the grade and the LUT match the references, and a
frame naming no tone reads back M41's bytes at 1× and 4×.

### Step 4 — `render3d`: bloom
§6's chain, its rebuild with the HDR target, and the mix, on Metal and in GLSL.
**Exit:** a bright texel's bloom spreads, keeps its energy within 1%, and a lone firefly is
bounded, on Metal.

### Step 5 — `render3d`, `debug`: the measurement and the overlay
§5.1's copy and slot-ring read, `measurement()`, §9's statistics and lines.
**Exit:** a uniform frame at three luminances is measured within 1%, two frames after it is
drawn, and the overlay names the tone and its EV.

### Step 6 — `sandbox3d`, on Metal
§10's tones, `--tone=off`, the `dusk` mod's grade and LUT (`scripts/m42/`), the tour's check.
**Exit:** the yard→room walk adapts within its time, every tour pin holds on and off, and
windowed frame work holds M41's pacing.

### Step 7 — the court
§10's night and noon tones, the endings' check; the owner plays it.
**Exit:** every ending and digest holds, the beacons bloom, and the owner has played it.

### Step 8 — Windows/Vulkan
The bar's Vulkan suites with validation on the PC, the ReleaseSafe pins, the install's bytes
against the Mac's, and windowed runs of both samples, from `scripts/m42/windows.ps1`.
**Exit:** every readback within ±3/255, every pin and byte equal, every windowed run clean.

### Step 9 — Close M42
Resolve the contract discrepancies in their documents: `light.md` §3's "one tone map, not an
enum" and §7.4's single pass (dated notes pointing at ADR-0093); ADR-0056's tone-map line
(superseded in part by ADR-0093); `environment.md` §15's M42 line; `render3d.md`'s pass list.
ADR-0092 and ADR-0093 to Accepted and into CLAUDE.md §4.1; §4.3's `asset` and `render3d` lines;
§9's row; `AGENTS.md`'s runs; §14's owners into their roadmap rows; the design index and
`PROJECT_STATE.md`. Tag `m42`; push when asked; then M45 resumes at its Step 10 (ADR-0091).

## 13. Decisions acceptance fixes

| # | Choice | Where |
| --- | --- | --- |
| 1 | AgX is the second curve, implemented from its published construction; Neutral stays the default | §4 |
| 2 | One tone pipeline with a uniform branch, not a variant per curve | §3 |
| 3 | Exposure is measured from a bloom-chain level read back a ring of frames later; no compute, two frames' lag | §5.1, ADR-0092 |
| 4 | Adaptation is `render3d.Exposure`, a value the game steps with its own `dt`; the renderer holds no time | §5.2, ADR-0092 |
| 5 | Metering: a 64-bin log histogram, mean between 50% and 95%, K = 12.5, faster up than down | §5 |
| 6 | Bloom is Jimenez's chain with Karis's first level and no threshold, mixed energy-conserving | §6 |
| 7 | The grade is white balance, contrast, saturation and ASC CDL, scene-referred before the curve | §7.1 |
| 8 | LUTs come from `.cube`, apply display-referred after the curve, and are a `d2` strip, not a 3D texture | §7.2 |
| 9 | `foundry:tone`, `foundry:color_grade`, `foundry:color_lut` are the names; a frame naming no tone is M41's frame bit for bit | §8, ADR-0093 |
| 10 | Both samples' fixed `exposure_ev100` moves into tone records | §8, §10 |
| 11 | Correcting light.md §3 ("one tone map, not an enum") and ADR-0056's tone-map line at the close | §12 Step 9 |
| 12 | HDR output M94, lens effects M84, tone volumes M87, compute histograms M75, publishing M48, local exposure M85 | §1, §14 |
| 13 | Windows/Vulkan on the PC; no Linux run | §11 |

Once these are accepted nothing blocks Step 1.

## 14. What stays open, deliberately

Each names its owner (rule 17):
- **HDR displays and wide gamut:** M94. The curve is the last scene-to-display step; M94 adds a
  display transform after it, and the LUT's display-referred input is defined as sRGB so M94 can
  name another.
- **Lens effects:** M84.
- **Blending tones by camera position:** M87, with blending environments.
- **A compute histogram:** M75. Its trigger: the measurement copy costing over 0.1 ms of GPU
  time at 4K on the PC.
- **Local exposure:** M85.
- **Publishing tones and exposure:** M48.
- **A 3D texture kind:** whichever milestone first needs volumes (M85's fog), by its own ADR.

## Resolution — Step 1: the records and the LUT (2026-11-17)

**Added.**
- `asset/tone.zig`: `foundry:tone` and `foundry:color_grade` v1, their decoded values (`Tone`,
  `Exposure`, `Bloom`, `Grade`), `decodeTone`, `decodeGrade` and a `describe` naming each
  refusal's field. Both are engine records in `schemas.records`.
- `asset/color_lut.zig`: the `.cube` parser, the `.flut` format (`FLUT`, version 1, size, a
  reserved zero word, `size³` `rgba16_float` texels, red fastest, alpha 1), its reader and writer,
  `ColorLut.entry` and a split loader, `colorLutLoader`. `foundry:color_lut` is an asset kind whose
  record is a `source` alone, derived from a `.flut` path.
- `author`: `.cube` files compile into `.flut` beside `.grid` → `.fgrid` (`compileLuts`), and
  `checkMeanings` refuses a bad tone or grade at its declaration, as fpack, the editor and a load
  alike. The three names join `engine_schema_names`.

**What the design had not settled, and the answers.**
- **A tone's `exposure` block is optional, and absent leaves the frame's own `exposure_ev100`.**
  Inside it `ev100` is required; every EV is within −10 to +22, the histogram's range (§5.1); an
  automatic tone must start inside its own `min_ev100`..`max_ev100`.
- **Ranges:** compensation ±10 EV; speeds above 0 and at most 100 per second; percentiles
  `0 ≤ low < high ≤ 100`; centre weight 0..1; bloom strength 0..1 and radius 0.25..4 texels;
  temperature 1667..25000 K (Kang et al.'s range); tint ±1; contrast and saturation 0..4; slope
  0..16, offset ±1, power above 0 and at most 16. Every default is the identity, and an empty tone
  is M41's frame.
- **References are checked where IDs resolve, at load in Step 3**, not here: a grade or a table
  may be in another package, as an environment's faces may. §11's "a tone naming a missing grade,
  a grade naming a missing LUT" moves to Step 3's readbacks.
- **`.cube`:** `TITLE` once and ignored; `DOMAIN_MIN 0 0 0`, `DOMAIN_MAX 1 1 1` and
  `LUT_3D_INPUT_RANGE 0 1` are accepted and anything else is `UnsupportedDomain`; keywords before
  the data; any other keyword is `UnknownKeyword`, so a Resolve extension is named rather than
  misread. A diagnostic points at `file:line`.
- **Found and fixed beside it:** `compileGrids` reported a malformed `.grid` at a whole-file
  location with its line number as the caret's length and its token as the source line, so
  rendering that diagnostic overflowed in Debug. Both compilers now report at `file:line:1` with
  the token in the message, and a test renders one.

**Pinned:** the 3³ identity table's `.flut` bytes hash to `0x032124e2a1d79f55`; a compiled package
with a `.cube`, a grade and a tone is byte-identical across two compiles, and its table loads
through the registry.

**Guards broken, each failing a test (7):** the row count, `read`'s finite-texel check, keywords
after data, an automatic start outside its range, `low < high`, `checkMeanings`' tone branch, and
the grid diagnostic's location.

**Bar:** null 3,216/3,226 (ten skips), Metal 3,249/3,270 (21 skips), `zig fmt`, every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, and `dist` for the court and the room.

## Resolution — Step 2: the CPU references and `Exposure` (2026-11-17)

**Added.** `render3d/tone.zig`: `agx` and its sigmoid, `curve`; `whiteBalance`, `fold`
(`Folded`, what Step 3's uniform carries) and `applyGrade`; `lutTrilinear`, `lutStrip` (the GPU's
read of the `d2` strip), `applyLut` and `tonePixel`, the whole pass after the bloom mix;
`measure`, `Metering` and `Measurement`. `render3d/exposure.zig`: `Exposure`. Both are exported
from `render3d`. All are pure, on null.

**What the design had not settled, and the answers.**
- **AgX's matrices are AgX's published constants, cited, not derived** (§4 said a script would
  derive them). The procedure that produced them is described only by code, and re-deriving
  would mean guessing it. They are numbers, and no code is copied. A test holds them inverse to
  each other.
- **AgX's log range is absolute**, −12.47393 to +4.026069 stops, so mid grey (log2 0.18 =
  −2.47) sits at 10/16.5. §4's "about mid grey" read as relative was wrong, and the first pinned
  test caught it.
- **The sigmoid's parameters**: pivot (10/16.5, 0.498), slope 2, toe power 2.9, shoulder
  power 3. They were fitted in a scratch script to the widely published sixth-order fit of AgX's
  base curve. They stay within 0.0042 of that fit on [0, 1] (about one 8-bit step), and a test
  holds that at 201 points.
- **AgX's output is clamped at display white before its 2.2 gamma is undone**, since the
  outset can push a channel past 1 and the surface shows nothing beyond. Pinned:
  - grey 0.18 → 0.2157;
  - a stop down → 0.1172, a stop up → 0.3478;
  - red at 16 → (1, 0.4709, 0.4712): bright saturated light goes toward white, which Neutral
    does not do.
- **White balance: 6500 K is exactly the identity.** The target white is D65 moved by the
  Planckian locus's own move away from 6500 K, because the locus at 6500 K is not D65. Tint
  lowers `y` by 0.05 a unit (magenta). §11's "published CAT02 values at 2856 K" became
  properties the tests hold:
  - the identity at 6500 K;
  - white keeping luminance 1 and landing on its target chromaticity at 2856, 5200 and
    10,000 K and with a tint;
  - warm at low kelvin, cool at high;
  - Kang's fit near Illuminant A's published chromaticity.
- **The order of the grade is fixed as §7.1 says**: white balance, contrast (`0.18 ·
  (v/0.18)^c`), saturation about Rec.709 luminance, then slope, offset and power on values
  clamped at zero. A test holds the pass's order: grade, curve, then the table.
- **The strip's lookup**: blue slices side by side; in each of the two nearest slices, a
  bilinear read at texel centres; then a mix by blue's fraction. It equals trilinear to 2e-6
  over 500 random points, which is what Step 3's shader is held to.
- **Metering**:
  - 64 bins over −10..22 EV100 (half an EV each);
  - black, and anything below the range, goes in the first bin;
  - a non-finite texel is skipped;
  - centre weighting is `1 − w·d²/2`, with `d²/2` reaching 1 at a corner;
  - the result is the mean of bin centres over the mass between the two percentiles;
  - a uniform frame meters within a quarter EV of its true luminance at three luminances and
    three exposures.

  The design's "within 1%" is the readback's in Step 5; the histogram alone can only promise
  half a bin.
- **`Exposure`**:
  - `target` = metered minus compensation, clamped to the record's range;
  - `step` follows `1 − e^(−speed·dt)` (with `core`'s `exp2`), using `speed_up` when the
    target is lower (the picture brightens);
  - a fixed record, no measurement, a non-finite one, or a `dt` that is not positive and
    finite all hold;
  - `reset` clamps.

  A 600-step walk (yard, room, back, with dropped measurements and uneven `dt`) folds to
  `0x7de02878d7dc7f92`.

**Guards broken, each failing a test (8):**
- AgX's relative log;
- the table before the curve;
- the measurement ignoring the frame's exposure;
- the white balance without the 6500 K offset;
- the strip's slice stride;
- the percentile cut;
- the two speeds swapped;
- the compensation's sign.

**Bar:** null 3,230/3,240 (ten skips), Metal 3,263/3,284 (21 skips), `zig fmt`, every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81 and `court-test` 97/99. No shader, content or asset kind changed, so no Vulkan check or `dist`.

## Resolution — Step 3: tones, the curve, the grade and the LUT (2026-11-17)

**Added.**
- **`render3d.Renderer`:**
  - `ToneHandle` and `ToneDesc`: a name, a curve, an optional folded grade and an optional
    table, all copied;
  - `createTone`, `writeTone` (in place, keeping the handle), `destroyTone` (deferred inside a
    frame's window, as an environment's is), `toneLive` and `toneName`;
  - `FrameView.tone`, refused by `begin` when stale, with the new `Error.InvalidTone`.
- **The tone pass:**
  - gains a second group, the table and a linear sampler, with a one-texel fallback when the
    tone has no table;
  - gains 112 bytes of inline constants, `ToneConstants`: the white balance's rows carrying
    contrast and saturation, slope, offset, power, and a `mode` holding the curve, whether to
    grade, and the table's size.
- **`lutStripBytes`** lays a table out as the `d2` strip, `size²` by `size`.
- **The shaders:** `tone.metal` and `tone.frag.glsl` gain AgX, the grade, sRGB encode and decode,
  and the strip's lookup, line for line with `render3d/tone.zig`.
- **`render3d.Content`:**
  - `acquireTone` resolves the tone, its grade and the grade's table by ID, uploads the table and
    releases the asset; `releaseTone` gives it back;
  - `contentChanged` re-reads every tone behind its handle;
  - the new errors are `ToneNotFound`, `NotATone` and `InvalidToneRecord`;
  - `engine/tests/tone_residency.zig` runs it over the real compiler, store and registry.

**What the design had not settled, and the answers.**
- **"A frame naming no tone is M41's frame bit for bit" is now a test.** Before the shader
  changed, the tone-map readback's scene was hashed on Metal from tag `m41`'s pass: 1× at
  `0xe1059dc091493fb9` and 4× at `0x2f12d08685906bbe`. Afterwards both hashes hold with no tone,
  and also with a tone that has no grade and no table. With every constant zero the shader runs
  M22's Neutral expression unchanged.
- **One pipeline, a uniform branch**, as §13 #2 accepted: Neutral or AgX by `mode.x`, the grade
  by `mode.y`, the table by `mode.z`.
- **References are resolved and refused here, as Step 1 moved them.** These are refused by name,
  holding nothing:
  - a tone naming a grade that is missing, or is not a `foundry:color_grade`;
  - a grade naming a table that is missing, or is not a loadable `foundry:color_lut`.
- **A tone is acquired whole, on the calling thread.** The table is at most 64³ texels and is
  uploaded at once, so there is no requested state, and §8's "a LUT not yet resident draws
  without it" does not arise.
- **A reload re-reads a tone behind its handle** (`writeTone`). A record that no longer resolves
  keeps drawing as it did, said once, as an environment does.
- **Not here yet:** bloom's two fields wait for Step 4, and `Stats`' tone lines for Step 5.

**Readbacks (Metal, 1× and 4×), each against `tone.tonePixel` within ±2/255:**
- four tones: AgX alone; Neutral with a grade (3200 K, tint 0.2, contrast 1.2, saturation 0.8,
  and slope, offset and power); AgX with the grade and a 17³ table; Neutral with the table;
- six colours each, from 0.01 grey to (100, 10, 1).

All passed first time.

**Guards broken, each failing a test (8):**
- the strip's slice stride in `tone.metal`;
- the curve's branch inverted, which failed 24 tests, the no-tone hash among them;
- the grade skipped;
- the tone's table group not bound;
- `begin`'s stale-tone check;
- `mode`'s table size unset;
- `Content`'s grade-kind check;
- the reload's re-read.

**Bar:** null 3,238/3,248 (ten skips), Metal 3,271/3,292 (21 skips), `zig fmt`, every check, the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `integration-test` on Metal 172/180 (eight skips), the five Vulkan checks (both `vulkan-check` targets and the three `check -Drhi=vulkan`), and `dist -Dapp=court`.

## Resolution — Step 4: bloom (2026-11-17)

**Added.**
- **`render3d/tone.zig`, the CPU reference:**
  - `bloomLevels` and `bloomSize`: level 1 is half the target, at most six levels, stopping
    before a side would fall below 8, so a target under 16 texels a side has none;
  - `Image`, with its clamped bilinear read;
  - `bloomDownTexel` (the 13-tap filter) and `bloomUpTexel` (the 3×3 tent);
  - `bloomChain`, the whole chain, and `bloomMix`.
- **Shaders:** `bloom.metal`, `bloom_down.frag.glsl` and `bloom_up.frag.glsl`, the vertex
  stage on Vulkan being the tone pass's. Each GLSL stage has a SPIR-V profile, and the tone
  fragment's profile now checks its table and bloom groups and the bloom lane's offset.
- **`Renderer`:**
  - `BloomChain`: the levels, a group for each, and a group for its source. It is made on the
    first frame whose tone blooms, for the HDR target's size, and dropped when the target is
    remade, so a game that never blooms never makes one;
  - two pipelines, the down pass replacing and the up pass adding by additive blend, and a
    linear, clamped sampler;
  - the tone pass gains a third group (level 1, or the empty texel) and a fourth constant,
    `bloom`, holding the strength and one over the level count. `ToneConstants` is now 128
    bytes, the most every backend guarantees.
- **`ToneDesc.bloom`:** refused outside the record's ranges; `Content` passes the record's
  bloom through.

**What the design had not settled, and the answers.**
- **Karis's average is per read, not per group.** §6 weighted Jimenez's five groups by
  `1 / (1 + luma)`. Done that way, it bounds nothing: all five groups read a lone texel, so
  their weights fall together and normalising restores it. A firefly of 10,000 still glowed at
  162. Instead, within each group the four reads are weighted by `1 / (1 + luma)` and
  normalised, which is Karis's original form. A group's reads cover four separate 2×2 blocks,
  so a lone texel sits in one read, and three dark ones outweigh it. The glow's peak is now
  about 0.1, whether the texel is 100 or 10,000.
- **"Keeps its energy within 1%" holds without Karis's average, which is every level after the
  first.** The average removes energy by design: it is how a firefly is bounded. So the test
  runs the chain with it off. A texel and a 4×4 block both keep 99.99% of their energy at
  radius 1. A uniform frame blooms to itself with it on or off, to 1e-5.
- **The chain sums its levels, so the mix divides by their count.** Each level holds the
  frame's mean, so level 1 after the up chain holds `count` times it. The tone pass multiplies
  by `1 / count` before the mix, so a uniform frame mixed at any strength is itself.
- **The tent's radius is in the texels of the level it reads**, the smaller one. At radii above
  about 2, the smallest levels lose a little energy at their edges on small targets: 2% at
  128×128 with radius 2.5.
- **A target too small for one level draws its tone without bloom**: the strength is zeroed
  when no chain exists.

**Readbacks (Metal):**
- **The chain against `tone.bloomChain`,** over a 128×128 source (four levels), within 0.2% of
  the peak plus 1% of the texel. Four cases:
  - a texel and a 4×4 block, without the average, keeping energy within 1%;
  - a block at radius 2.5, with it;
  - a firefly of 10,000, with it, bounded below 0.25.
- **The frame, at 1× and 4×:** a uniform frame with strength 0.5 reads as the plain tone.
- **The triangle scene with bloom** differs from the scene without it.
- **A remade target** drops the chain, and the next frame remakes it.
- **A bloom of strength 0** draws the pinned no-tone hashes and makes no chain.
- **A 12×12 target** draws without bloom.

All passed first time.

**Guards broken, each failing a test (9):**
- Karis's average switched off;
- Karis's average applied to every level;
- the up pass not additive;
- the tent's weights;
- the level-count division in `tone.metal`;
- the chain kept across a remade target;
- the radius's range check;
- the strength kept with no chain;
- `Content` dropping the record's bloom.

**Fixed during the bar:** the new tone-fragment SPIR-V profile counted `white_balance`'s three
rows as three members. Vulkan's `check` refused the stage until the member indices were
corrected.

**Bar:** null 3,247/3,257 (ten skips), Metal 3,280/3,301 (21 skips), `zig fmt`, every check,
the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `integration-test`
on Metal 172/180 (eight skips), the five Vulkan checks, and `dist -Dapp=court`.

## Resolution — Step 5: the measurement and the overlay (2026-11-17)

**Added.**
- **`ToneDesc.metering`:** an automatic exposure's percentiles and centre weight, refused outside
  the record's ranges. `Content` sets it from a record whose exposure is `auto`.
- **The measurement:**
  - **Where:** a tone that measures has the chain made for it even with bloom off. The chain is
    then drawn down only as far as the measured level, and not up. `tone.measureLevel` picks that
    level: the first no wider than 128 texels.
  - **The copy:** after the down chain and before the up chain (which would add into the level),
    the level is copied into its frame slot's readback buffer. The buffer is grown to fit, and the
    slot records the frame index, the size and the exposure scale the frame used.
  - **The read:** `prepare` reads the slot's last copy when the slot comes round again, which is
    when `beginFrame` has waited for it. It meters the copy with `tone.measure`.
  - **The answer:** `Renderer.measurement()` gives the latest result.
- **`Stats`:** the tone's ID and curve, `exposure_ev100`, `measured_luminance`,
  `measurement_age` and `bloom_levels`.
- **The overlay:** two renderer lines, `3D: tone <id>  <curve>  EV100 <ev>  <n> bloom levels`
  and `3D: measured <L> cd/m2  <age> frames ago`, or `3D: no tone` and `3D: not measured`.

**What the design had not settled, and the answers.**
- **Each bin answers its texels' own mean EV, not its centre.** Step 2's reference was only
  good to a quarter EV (19%) for a uniform frame, so §11's "within 1%" could not be met. Binning
  now decides only what the percentiles leave out. Step 2's uniform-frame test is tightened to
  1%, and passes at three luminances under three exposures.
- **The measured level at 1080p is 120×67, 64 KB**, not §5.1's "64×36, 18 KB": the first level
  no wider than 128 is the fourth.
- **A copy that meters nothing** (no finite texel) leaves the last measurement standing, as a
  missing one holds `Exposure`.
- **`bloom_levels` counts the down levels drawn:** all of them with bloom, only as far as the
  measured level when just measuring.

**Readbacks (Metal, 1× and 4×):**
- **The frame:** a sky the same in every direction, at 1, 100 and 10,000 times its radiance, drawn
  at EV100 0, 6 and 12. Each is measured within 1% of its absolute luminance, and its
  measurement arrives exactly two frames after it is drawn (two frames in flight).
- **The stats** name the tone, its curve, the EV, one level drawn and an age of 2.
- **A frame with no tone, or a tone that does not measure,** leaves the measurement as it was
  and makes no chain.

All passed first time.

**Guards broken, each failing a test (8):**
- the division by the frame's exposure scale;
- bin centres in place of bin means;
- the measured level off by one;
- the slot's copy never collected;
- the copy's exposure scale taken as 1;
- `Content` dropping an automatic record's metering;
- the centre weight's range check;
- the whole chain drawn when only measuring.

**Bar:** null 3,251/3,261 (ten skips), Metal 3,284/3,305 (21 skips), `zig fmt`, every check,
the four samples, `fdt-check`, `sandbox3d-test` 80/81, `court-test` 97/99, `integration-test`
on Metal 172/180 (eight skips), and the five Vulkan checks.

## Resolution — Step 6: sandbox3d, on Metal (2026-11-17)

**Added.**
- **Content:**
  - `content/tones.fdt`: `sandbox3d:tones.day` and `sandbox3d:tones.room`, both Neutral, with
    automatic exposure (start 6; day 3 to 15, room 1 to 12) and bloom at 0.04.
  - The scenery record gains `outdoors_tone` and `indoors_tone`.
- **`scenery.zig`:**
  - it chooses a tone with the environment, by where the camera is, and acquires both whole;
  - it owns one `render3d.Exposure`, stepped by simulation time (`advance` on each tick, I9);
  - at a cut between the tones it keeps its EV, clamped into the new range, and adapts from
    there;
  - it counts the frames each tone drew, and times each cut's adaptation.
- **`main.zig`:**
  - `--tone=off`;
  - the frame's `tone`, and `exposure_ev100` from the scenery;
  - the tour's tone check: with tones on, frames drew with both; off, with neither;
  - the exit's lines: the frames per tone, the EV range, and each cut's time to 90%.
- **The `dusk` mod:** `tones.fdt` overrides the day's tone whole by its ID: AgX, bloom 0.05,
  automatic from EV 4, and `dusk:grades.evening` (4300 K, contrast 1.08, saturation 1.1, a warm
  slope). The grade names `dusk:luts.dusk`, which `author` compiles from `luts/dusk.cube`, a 17³
  evening look written by `scripts/m42/make_dusk_lut.py`. The build now compiles `dusk` for the
  sample's tests.
- **`tone_tests.zig`:**
  - the shipped tones as the scenery acquires them;
  - the exposure across a yard→room cut, against the exponential at the records' speeds;
  - `--tone=off`;
  - `dusk` loaded from its compiled package, re-read behind the same handle as AgX, graded,
    with its 17³ table.

**Fixed, from Step 1.** `author`'s build snapshot, the path `fpack` takes, copied a package's
`.grid` inputs but never its `.cube` ones, so a package built by `fpack` had no table. Step 1's
test called the compiler directly and missed it. The snapshot and its verification now carry
`.cube` files as they carry grids, and the service's background-build test now holds the
`.flut` equal on all three paths: direct, synchronous and background.

**What the design had not settled, and the answers.**
- **The config's `exposure_ev100` stays, as the `--tone=off` value**, rather than moving into
  the tone records as §8 had it. Off has to be M41's frame exactly, and that frame's EV is the
  config's. The tones carry their own starting EV.
- **The tones are named by the scenery record, beside the environments**, since §10 chooses
  them "with the environment by the camera". The config names none.
- **The exposure adapts by simulation time**, so a headless tour's EV trace is the same every
  run, and rendering never reads the clock.

**The tour, headless on null:** every pin held with tones on and off. On, 1,604 frames drew with
the yard's tone and 496 with the room's; off, none did. On null the measurement reads zeros, so
the EV falls to the room's floor. That proves the plumbing, not the picture.

**Windowed on the M5,** from a relocated, read-only ReleaseSafe install, as M41's runs were made.
Each run was 900 frames, with saves redirected to scratch. The last 240 frames of each:

| Run | Tone | Frame work, median / p95 (max) | Pacing p95 | Skipped |
| --- | --- | --- | --- | --- |
| The room, walking | room's, 899 frames, EV 5.94 to 8.55 | 4.701 / 4.920 ms (5.065) | 17.39 ms | 0 |
| The room, `--tone=off` | none | 4.081 / 4.262 ms (4.414) | 17.09 ms | 0 |
| The orbit | day's, 848 frames, EV 6.00 to 8.72 | 4.807 / 4.992 ms (5.135) | 17.06 ms | 0 |
| The orbit, `--tone=off` | none | 4.190 / 4.481 ms (4.762) | 17.27 ms | 0 |
| The yard | day's, 898 frames, EV 5.99 to 9.05 | 2.913 / 3.159 ms (3.268) | 17.39 ms | 0 |
| The yard, `--tone=off` | none | 2.025 / 2.401 ms (2.564) | 17.41 ms | 0 |

- **Pacing holds M41's:** median 16.66 ms in every run, p95 17.06 to 17.41 ms against M41's 16.67
  to 17.21 ms, and nothing skipped. A tone costs 0.6 to 0.9 ms of CPU frame work, mostly
  recording the chain's passes. No run measured more than 5.14 ms of the frame's 16.67.
- **The adaptation:**
  - the cut from the room into the yard darkened from EV 6.00 to 8.98 and reached 90% in 2.17 s.
    At `speed_down` 1, an exponential takes `ln 10` = 2.30 s, so the yard is within its time;
  - the orbit, whose scene moves while it adapts, took 2.47 s to 8.61;
  - inside the room the measured EV is about 8.5, close to the yard's, so the tour's walks
    between them step by under half a stop and are not timed. That is the room's lighting, not
    a limit of the exposure.
- **The windowed tour** passed its tone check. Its frames are not paced, as no tour's are.

**Guards broken, each failing (5):**
- the snapshot dropping `.cube` inputs, which failed `dusk`'s compile;
- the EV not kept across a cut;
- the tone choice swapped;
- the exposure ignoring time;
- tone frames never counted, which failed the headless tour's tone check.

**Bar:** null 3,254/3,264 (ten skips), Metal 3,287/3,308 (21 skips), `zig fmt`, every check,
the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 97/99, `integration-test` on
Metal 172/180, the Vulkan `check`s for Windows and Linux, and `dist -Dapp=court`. The headless
tour passes on and off with M41's player `b85b52c97d259db4` and walker `655e865f98779129`.

## Resolution — Step 7: the court (2026-11-18)

**Added.**
- **Content:**
  - `content/tones.fdt` holds `court:tones.night`: Neutral, automatic from the config's EV100 of 4
    within 3 to 5, and bloom at 0.06 with radius 1.5 for the beacons.
  - The config schema gains an optional `tone`, and the config names the night's.
- **`noon`:** `tones.fdt` adds `noon:tones.noon`, automatic about its EV100 of 12 within 11 to 13,
  with bloom at 0.02. Its config, which already overrides the court's whole, names it.
- **`settings.zig`** reads `tone`; a config without one draws at its `exposure_ev100`, as M41's did.
- **`main.zig`:**
  - **`Tone`:** the config's tone acquired whole, and a fixed record's EV or an automatic one's
    `render3d.Exposure`, stepped by simulation time accumulated across each frame's ticks;
  - **per frame:** the frame names the tone at that EV, and counts the frames drawn with it;
  - **the play scripts:** each fails if a config naming a tone drew no frame with it, or one
    naming none drew any;
  - **the exit:** a line gives the frames, the EV range and the bloom levels.
- **Tests:** `light_tests` holds the night's tone to its record, and `mod_tests` holds noon's.

**What the design had not settled, and the answers.**
- **The court has no `--tone=off`.** Its "off" is a config that names no tone, as for the
  environment, and the plays check both ways.
- **The night's range is a stop either way of M41's EV.** Walking from the dark into a beacon's
  light opens and closes the picture a little, and never turns night into day.

**The endings, headless on null:** win, caught, fell and soundtrack each passed with its replay
matching a fresh simulation tick by tick: 2,441, 92, 185 and 42,023 ticks. Every frame drew with
the night's tone, at EV100 3.00 to 4.00, with six bloom levels. On null the measurement reads
zeros, so the EV sits at its floor.

**The owner's play (2026-11-18), on the M5,** from a relocated, read-only ReleaseSafe install,
with saves in scratch:
- **The game:** caught once, then won, over 3,569 frames with none skipped.
- **The tone:** every frame drew with it. The exposure moved between EV100 3.89 and 4.86 as the
  beacons were lit.
- **Frame work:** median 1.66 ms, p95 2.83 ms.
- **The owner's verdict:** "All good".

The input span read p95 1.32 ms against its 0.05 ms budget. That is M45's known span split
(`input.md`'s 2026-11-17 note), not the tone's.

**Guards broken, each failing (2):**
- the tone never acquired, which failed the play's tone check;
- the config's `tone` never read, which failed `light_tests` and `mod_tests`.

**Bar:** null 3,255/3,265 (ten skips), Metal 3,288/3,309 (21 skips), `zig fmt`, every check,
the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` on
Metal 172/180, Vulkan `check` for Windows, and `dist -Dapp=court`.

## Resolution — Step 8: Windows/Vulkan (2026-11-18)

**Run on the Intel Arc PC**, from a clone at `462ea25` with the fix below overlaid and
hash-checked. Everything ran at `-j2` and below-normal priority, by `scripts/m42/windows.ps1` and
its setup and launch scripts. The scripts are M41's with tones in place of environments.

**Found and fixed: the up chain read wrong on Vulkan.** On the first run, the bloom chain's
readback failed on the Arc: the glow above and to the left of the bright texel was up to 12
times too dim, and below and to the right it was exact. Diagnosed:
- every down level matched, read back level by level;
- the up chain matched when it ran in its own command buffer;
- it went wrong only when it followed the down chain in the same one.

Step 4's up passes loaded and blended into the down levels, which earlier passes in that buffer
had sampled. The barriers in between (attachment to sampled, then sampled to attachment with
`LOAD_OP_LOAD`) are what the backend declares, and validation reported nothing. So this is an
Intel driver behaviour or a hazard the layers do not see; it is not settled which.

The fix avoids the pattern rather than chasing it:
- each up level is now its own texture, written once from undefined;
- each is its down level, read at its own texel centre, plus the tent of the next smaller up
  level, in one shader with no blend and no load;
- every level now only ever goes from attachment to sampled.

This is the sum `tone.bloomChain` computes, so the CPU reference is unchanged. It costs one
texture per level except the smallest, about a sixth of the HDR target at 1080p. It also leaves
the down levels intact, so the measurement could equally be copied after the up chain. The
up shader's SPIR-V profile now checks its second texture.

**Native suites (Vulkan, validation with synchronization on):**
- null: 3,247/3,257;
- Vulkan: 261/261 steps, 3,548/3,578 (30 skips), every tone, bloom and measurement readback
  among them, within ±3/255.
- The first Vulkan run also failed `os.zig`'s "sleeping advances real time". That is the PC's
  timer anomaly, recorded in M14 and M20; the rerun passed.

**The ReleaseSafe pins on x86_64:** 188/188 steps, 961/966 (five skips): physics3d, nav, anim,
rigs, scene, both samples and `integration-test`.

**The install's bytes:** 229 of its 230 content files equal the Mac's ReleaseSafe install byte
for byte. The odd one is the orbiter mod's native library, a `.dll` here and a `.dylib` there,
as in every milestone.

**Desktop, from the relocated, read-only install,** in the desktop session from a scheduled
task. All 21 runs passed, and the install's hashes were unchanged after them:
- **The tour:** with tones on and off, under validation, tilted, and twice more, every pin
  holding. It drew 1,604 frames with the yard's tone and 488 with the room's.
- **The budget** (900 frames each, the last 240):

| Run | Tone | Frame work median / p95 | Pacing p95 | Skipped |
| --- | --- | --- | --- | --- |
| The room | room's, EV 5.85 to 8.55 | 1.555 / 2.071 ms | 16.665 ms | 0 |
| The room, `--tone=off` | none | 1.760 / 1.921 ms | 16.665 ms | 0 |
| The orbit | day's, EV 5.98 to 8.71 | 1.898 / 2.223 ms | 16.665 ms | 0 |
| The orbit, `--tone=off` | none | 1.569 / 1.955 ms | 16.666 ms | 0 |
| The yard | day's, EV 5.98 to 9.05 | 1.239 / 1.395 ms | 16.665 ms | 0 |
| The yard, `--tone=off` | none | 0.957 / 1.130 ms | 16.665 ms | 0 |

  The room and the yard also passed under validation, and a second time each.
- **The adaptation:** the cut into the yard reached 90% in 2.20 s, against `ln 10` = 2.30 s,
  settling at EV 8.97. The orbit took 2.43 s to 8.62.
- **The measurement agrees across machines:** the M5 read the room's EV at 5.94 to 8.55 and the
  yard's settled at 8.98; the Arc read 5.85 to 8.55 and 8.97.
- **The court:** win, caught and fell, each under validation and without, with replay and its
  night's tone on every frame, EV 4.00 to 5.00. The win's frame work was p95 0.574 ms.

**The Mac's bar after the fix:** null 3,255/3,265 (ten skips), Metal 3,288/3,309 (21 skips),
`zig fmt`, every check, the four samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test`
98/100, `integration-test` on Metal 172/180, the five Vulkan checks, and `dist -Dapp=court`.

## Resolution — Step 9: Close M42 (2026-11-18)

- **Contract discrepancies resolved by dated notes:** `light.md` (§3's single tone map, §7.4's
  single pass), ADR-0056 (the tone-map line, amended by ADR-0093), `environment.md` §15's M42
  line, and `render3d.md`'s pass list.
- **ADR-0092 and ADR-0093** are marked implemented, with CLAUDE.md §4.1's rows. §4.3 names M42's
  additions to `asset`, `author` and `render3d`, and §9 adds M42.
- **`AGENTS.md`** gains M42's runs and `scripts/m42/windows.ps1`.
- **§14's owners are in their roadmap rows:** M48, M75, M84, M85, M87 and M94.
- **The PC** holds no M42 clone or scratch; the Mac's scratch is clean.
- No code changed, so the bar is Step 8's.
