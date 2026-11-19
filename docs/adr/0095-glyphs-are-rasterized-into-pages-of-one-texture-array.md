# ADR-0095: Glyphs are rasterized on demand into pages of one texture array

**Status:** Accepted 2026-11-18, when the owner requested M43 Step 1; implemented in M43 (2026-11-19)
**Date:** 2026-11-18
**Informed by:** ADR-0024, ADR-0041, ADR-0063, ADR-0084, ADR-0094, `docs/design/text.md` §6–§8

## Context

A scalable font is drawn at many sizes, and text changes every frame. Its glyphs have to be
rasterized somewhere and sampled from a texture. ADR-0084 gave the RHI texture arrays and left
their first renderer consumer to M43. The UI kernel measures text without seeing a renderer
(ADR-0024), and today it can only measure fixed cells. Where glyphs live, when they are made,
and how the kernel learns their widths constrain M44's game UI and M48's table.

## Decision

- **One glyph atlas per `render2d` renderer:** a `d2_array` of `r8_unorm` coverage, 1024 by
  1024 a page, `Config.glyph_pages` layers (default 4, at most 64), fixed at creation.
- **On demand.** A glyph keyed by font handle and reload revision, glyph index and whole pixel
  size (4 to 256) is rasterized on the CPU the first time a frame draws it, packed onto a shelf
  with one texel of padding, and uploaded as a dirty rectangle in `prepare`, outside the
  submission window (ADR-0063's rule).
- **Reuse by recency.** When the array is full, the page drawn from least recently, never one
  drawn from this frame, is cleared. A glyph that still finds no room is not drawn that frame
  and is counted (`Stats.glyphs_dropped`).
- **Its own pipeline.** Scalable text is drawn by a `glyph` pipeline that samples the array at a
  per-vertex layer; the batch key gains the pipeline; submission order stays the sort. Bitmap
  text keeps the sprite path.
- **The kernel measures through a measurer.** `ui.FontMetrics` gains an optional `Measurer`
  (a context, a measure function and a line height); `app/ui_draw.Font`, the one sanctioned
  source of metrics, supplies one for a face that calls the same walk drawing uses.
  `foundry:ui_theme` v2 names a `face` (font and size in points) as an alternative to v1's grid.

## Consequences

- A screen of scalable text in any number of faces and sizes binds one texture.
- The first frame to draw a new size pays its rasterization on the main thread.
- A sprite drawn between two runs of scalable text breaks the batch, as a texture change does.
- The kernel stays on `core` and `platform`; it gains a function pointer, not an import.

## Alternatives

- **A texture per font and size.** Rejected: unbounded textures, a batch break per face, and no
  use for the array the roadmap placed here.
- **Pre-baking every glyph at compile.** Rejected: sizes depend on the window's scale, which a
  compiler cannot know, and a font's full range at several sizes outgrows any page budget.
- **Packing glyphs into `render2d`'s existing `d2` atlases.** Rejected: an atlas never frees, so
  a changing set of sizes fills it; pages free whole.
- **Giving `ui` a font type.** Rejected by ADR-0024: the kernel would need `asset`.
- **Rasterizing on the background pool.** Rejected for now: a glyph costs microseconds, and a
  frame that waited for one would draw without it. Revisit by measurement below.

## Revisit if

- first-draw rasterization costs a sample over 2 ms in one frame (then: warm a theme's faces on
  the background pool at resolution);
- a sample drops a glyph at the default page count;
- a game needs more than 64 pages, or ADR-0084's per-array single format proves wrong for
  colour glyphs (M145).
