# ADR-0098: Text wraps in the one walk, and distance glyphs magnify it

**Status:** Accepted 2026-11-19, when the owner asked for M44 Step 1; implemented in M44 (2026-11-20, tag `m44`)
**Date:** 2026-11-19
**Informed by:** ADR-0094, ADR-0095, ADR-0024, `docs/design/text.md` §14, `docs/design/game-ui.md`
§3 and §11

## Context

M43 made measuring and drawing agree exactly by sharing one walk, and left three things to M44:
wrapping, alignment and signed-distance glyphs.

**Wrapping:** if it is computed in one place and drawn in another, the drift hazard ADR-0024's
seam created returns per line.

**Magnification:** coverage glyphs are rasterized per whole pixel size, up to 256 px. That
causes two problems:
- **Large text:** text far past that size cannot be drawn sharply.
- **Changing scale:** a label whose scale changes every frame rasterizes a new size each frame
  and churns the pages.

## Decision

1. **Wrapping and alignment are options of the one walk.** `TextOptions` gains `wrap_width` and
   `alignment` (left, center, right) in both the bitmap and face walks. The kernel's measurer
   and `FontMetrics` take the same options, and the text command carries them to the walker.
2. **The break rule is Latin's alone:**
   - a line breaks at a space or after a hyphen;
   - a word wider than the width breaks between glyphs;
   - `\n` always breaks;
   - no kerning applies across a break.

   Justification, bidirectional text, dictionary hyphenation and breaking without spaces are
   M145's.
3. **Distance glyphs are Foundry's.** A single-channel signed-distance glyph at a 48 px base and
   an 8 px spread is generated in `asset` from the same flattened contours, signed by the coverage
   rasterizer's winding. Thresholding it must reproduce coverage within a texel. No dependency
   is added.
4. **They share the array.** They live in pages of ADR-0095's `d2_array`, one kind a page, keyed
   at the base size alone, and are drawn by a `glyph_sdf` pipeline that reconstructs coverage from
   screen-space derivatives.
   - **When:** text takes them above 72 px, a `Config` default, or when its command is flagged
     `distance`.
   - **Small text:** below the threshold, text keeps coverage, so it is unchanged.

## Consequences

- **The kernel and the renderer cannot disagree about a line break,** because there is one
  implementation.
- **Text at any scale, and text that scales every frame, costs one raster per glyph.** World-
  anchored labels and magnified titles become cheap.
- **Small text keeps M43's exact coverage path,** and only large or animated text changes.
- **Cost:** a second fragment shader per backend, and a second glyph kind in the cache.
- **Cost:** single-channel fields round sharp corners at extreme magnification, which is M122's
  judgement (multi-channel fields).

## Alternatives considered

- **Wrapping in the kernel only,** emitting one text command per line. The renderer would never
  need to know, but then the kernel's line widths must match the renderer's kerning, which is the
  drift M43 removed. It also multiplies commands.
- **Multi-channel distance fields now.** They keep corners sharp, but generation is markedly more
  complex (edge colouring), and the samples' sizes do not need it.
- **Larger coverage sizes,** raising 256 px. That spends page area quadratically, and does
  nothing for scale that changes every frame.
- **An external generator** (msdfgen, built in scratch as a reference only). It is not needed:
  the exact distance to line segments is simple, and coverage is already the reference.
- **A separate texture array for distance glyphs.** That would be a second binding, and pages
  of one kind in the same array cost nothing extra.

## Revisit if

- Text visibly changes weight where it crosses the threshold, in a sample or a game, to its
  owner.
- Corners visibly round at a shipped game's largest text size before M122.
- A locale's line breaking is needed before M145.
