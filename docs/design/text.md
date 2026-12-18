# Design: M43 — Text I: scalable fonts as content, and glyph pages in a texture array

**Status:** Complete 2026-11-19, tag `m43`. Accepted 2026-11-18, when the owner asked for Step 1, with §13 as written (row 12: the Go fonts, no OFL; the kerned font Step 6 needed is Roboto Slab, Apache-2.0). Each step's Resolution follows §14.
**Date:** 2026-11-18
**Baseline:** `c6befde`, tag `m42`. M0–M42 are complete; M45 is parked after its Step 9
(ADR-0091), resuming at its Step 10 after M44.
**Decisions:**
- ADR-0006 (content is data, two representations), ADR-0016 (permissive licences, content
  licences count), ADR-0018 (Foundry decodes its own PNG), ADR-0021 (a path derives an ID),
  ADR-0024 (the UI kernel never sees a renderer), ADR-0041 (themes are content), ADR-0063
  (in-place changes outside the submission window), ADR-0084 (texture kinds and layers) and
  ADR-0013 (deterministic-friendly) constrain it.
- [ADR-0094](../adr/0094-fonts-are-compiled-outlines-rasterized-by-foundry.md) (accepted):
  a font is content, `foundry:font`, compiled by `author` from a TrueType file into Foundry's
  own outline format, `.ffnt`; Foundry parses and rasterizes it with its own Zig code in
  `asset`, tested against stb_truetype built in scratch and never by the build. TrueType
  outlines only, no hinting, kerning baked into pairs.
- [ADR-0095](../adr/0095-glyphs-are-rasterized-into-pages-of-one-texture-array.md)
  (accepted): `render2d` rasterizes a glyph the first time a frame draws it at a pixel size,
  into a page of one `d2_array` coverage texture it owns, reusing the page least recently
  drawn from when the array is full; scalable text has its own pipeline, and the UI kernel
  measures it through a measurer the walker supplies.

---

## 1. Purpose and boundary

The roadmap's row for M43 reads: *"Scalable fonts loaded as content; also glyph pages as the
renderer's first texture array (M41)."* `environment.md` §3.4 and ADR-0084 left the arrays'
first renderer consumer to this milestone, and `render2d.md` §10 has promised variable-width
fonts and kerning since M2.

**Runnable result.** The court's HUD, menus and mod screen are drawn in a proportional,
kerned typeface at the window's own pixel size, sharp on a Retina display and on the PC's
1080p one, from a `.ttf` in its content package. `sandbox` shows one font at five sizes and a
paragraph of mixed text beside the bitmap banner. A content-only mod, `serif`, replaces the
court's font with no code. Both run on macOS/Metal and Windows/Vulkan.

**Exit condition.** Every glyph Foundry rasterizes matches stb_truetype's coverage for the same
outline and size within the bound §11 fixes, across a corpus of every printable ASCII and
Latin-1 glyph at eight sizes; the pages read back their pinned hashes on Metal and Vulkan;
the kernel's measurement of a corpus equals the drawing's placement to the texel; every
malformed font is refused by name at compile and at load; the court's pins (its replays and
endings) hold, since text is presentation; frame work stays within M42's pacing with nothing
skipped and no glyph dropped.

**In the milestone:**
- `foundry:font` and `.ffnt`, compiled from `.ttf` (TrueType outlines, simple and composite
  glyphs), with `cmap`, metrics and kerning (§3, §4);
- Foundry's own rasterizer, coverage by exact signed area (§5);
- glyph pages: one `r8_unorm` `d2_array`, packed on demand, reused by recency (§6);
- scalable text in `render2d`: faces, layout with kerning and line metrics, its pipeline on
  Metal and Vulkan (§7);
- the UI kernel measuring proportional text, `foundry:ui_theme` v2 naming a face (§8);
- the court, `sandbox` and the `serif` mod (§10).

**Not in it**, each with its owner (rule 17):
- CFF and CFF2 outlines (`.otf` with PostScript curves), variable fonts, colour glyphs
  (`COLR`, `sbix`, `CBDT`), ligatures and every other `GSUB`/`GPOS` feature beyond pair
  kerning: **M145, Text II**, with the shaping that needs them.
- Fallback fonts, so a string mixes scripts one font lacks: **M46, Localization**, where a
  locale first needs glyphs the base font does not have.
- Wrapping to a width, alignment within a box, and multi-line editing: **M44, Game UI**, whose
  layouts and editing own them.
- Signed-distance glyphs for text in the 3D world and magnified far past its raster: **M44**,
  whose overlay layer and world-anchored widgets are their first consumer.
- Text gamma, stem darkening and subpixel (LCD) antialiasing: **M122**, the look-only
  redesign, since each is a judgement about appearance.
- Publishing scalable text through the table: **M48** (§9).
- Hinting is **not planned**, by ADR-0094's decision, not deferred: see §5.

## 2. What exists

- **Bitmap text.** `render2d/text.zig` has `BitmapFont` — a fixed grid in a `Region`,
  `first_codepoint`, `glyph_count`, `substitute` — and `Layout`, the one walk that both
  `drawText` and `measure` use. Invalid UTF-8 draws the substitute and advances one byte;
  `\r` is skipped; a trailing `\n` counts a line. A glyph is a sprite: `Renderer.drawText`
  (`render2d/renderer.zig`) feeds the sprite batcher, so text and sprites from one atlas share
  a draw call. `Stats.glyphs` counts them.
- **The font is content already, as a texture.** `foundry:fonts.debug` (`content/core/fonts/
  debug.png`, generated by `scripts/gen-debug-font.py`) is package zero's 8×8 grid.
- **The kernel measures cells.** `ui.FontMetrics` (`ui/style.zig`) is `cell`, `letter_spacing`
  and `line_spacing`, and its `measure` mirrors `Layout` rule for rule. `app/ui_draw.zig`'s
  `Font` is the only sanctioned way to build one, from a `BitmapFont`, so measuring and drawing
  agree by construction.
- **Themes name the grid.** `foundry:ui_theme` v1 (`asset/ui_theme.zig`, read by
  `app/ui_theme.zig`) has a nested `font { texture cell_w cell_h columns count first
  letter_spacing line_spacing }`. The court, room and sandbox themes all name the debug font.
- **The public table** draws bitmap text (`calls_render.zig`, `foundry.h`'s `FoundryFont`), by
  texture and grid.
- **Texture arrays.** ADR-0084 gave RHI textures a kind (`d2`, `d2_array`, `cube`) and layers
  fixed at creation (at most 256), copies that name a layer, and bindings that declare a
  dimension. Only `render3d`'s shadow atlas and environment cube use non-`d2` kinds; nothing in
  `render2d` does. `r8_unorm` exists (`rhi/format.zig`).
- **Compiled assets from text sources.** `.cube` → `.flut` (`asset/color_lut.zig`) is the
  pattern: `author` compiles a source file in a package into a runtime format whose ID its path
  derives, refusing a malformed source at its line; the loader validates the runtime form again,
  because a package is untrusted.
- **Reference-tested ports.** Ogg Vorbis (ADR-0065) and MikkTSpace (ADR-0086) are Foundry's own
  Zig, compared to a reference built by `zig cc` in scratch by a developer script.
- **The window's scale.** `platform.window` reports a scale between points and pixels.

## 3. `foundry:font` (`asset`, ADR-0094)

A font is an asset like a texture: a `.ttf` in a package compiles to a `foundry:font` whose ID
its path derives (`court/content/fonts/body.ttf` → `court:fonts.body`), and a record may name
it in another package to override it. There is no hand-written record to author: the font
file is the authoring form, exactly as a `.png` or a `.cube` is.

**Why compile, and not ship the `.ttf`.** A TrueType file is a container of a dozen tables
with offsets into each other, composite glyphs referring to other glyphs, and two kerning
formats. Parsing that at runtime from an untrusted mod means the runtime carries the whole
attack surface. Compiling it once, in `author`, into a flat format of Foundry's own whose every
offset is checked in linear time, keeps the runtime parser small and the format versioned
(I8). It also means a game ships what it needs and nothing else: no hinting bytecode, no
naming table, no tables Foundry never reads.

**What the compiler reads:** `head` (units per em, `indexToLocFormat`), `maxp`, `hhea` and
`hmtx` (advances and left side bearings), `OS/2` (typographic metrics when its
`USE_TYPO_METRICS` bit is set, and the licence's embedding bits, reported and not enforced),
`cmap` (formats 4 and 12, the Unicode encodings), `loca` and `glyf` (simple glyphs and
composites, flattened at compile with their transforms), `kern` (format 0) and `GPOS` pair
adjustment (lookup type 2, formats 1 and 2, under the `kern` feature of the `DFLT` and `latn`
scripts' default language system). Every other table is skipped.

**What it refuses, by name**: a file that is not an sfnt, a `CFF ` or `CFF2` table in place of
`glyf` (`error.CffOutlines`, naming M145), a table whose range runs past the file or overlaps
the header, a `loca` that is not monotonic, a glyph whose point count disagrees with its flags,
a composite that refers to itself or nests deeper than eight, a `cmap` with no Unicode
subtable, more than 65,535 glyphs, units per em outside 16 to 16,384, and a kerning table
whose pairs, expanded, would exceed 1,048,576. A font is untrusted input (CLAUDE.md §5).

## 4. `.ffnt`, the runtime form (`asset`)

```
0   magic             [4]u8  "FFNT"
4   format_version    u32    1
8   units_per_em      u16
10  glyph_count       u16
12  ascender          i16    font units, up positive
14  descender         i16    negative below the baseline
16  line_gap          i16
18  flags             u16    zero
20  map_count         u32    cmap entries
24  pair_count        u32    kerning pairs
28  point_count       u32    across every glyph
32  contour_count     u32
36  map               [map_count]{ codepoint u32, glyph u16, pad u16 }   sorted by codepoint
    glyphs            [glyph_count]{ advance u16, lsb i16, x_min i16, y_min i16, x_max i16,
                                     y_max i16, first_contour u32, contours u16, pad u16 }
    contours          [contour_count]{ first_point u32, points u32 }
    points            [point_count]{ x i16, y i16 }  with a parallel bitset of on-curve flags
    pairs             [pair_count]{ left u16, right u16, adjust i16, pad u16 }  sorted by (left, right)
```

Composites are flattened, so the runtime never follows a glyph to another; implied on-curve
midpoints stay implied (the rasterizer inserts them), so a point list is the file's. The loader
checks every count against the payload's length, every `first_*` and range, sortedness of the
map and the pairs, and each glyph's points against its box, in one pass, and refuses with
`error.MalformedFont` and a reason. Lookups are binary searches. Glyph zero is `.notdef` and is
the substitute a codepoint without a mapping draws, as the bitmap font draws `?` — the font's
own answer to "missing".

`asset.Font` is the loaded value: the payload borrowed, with `glyphFor(codepoint)`,
`metrics(glyph)`, `kerning(left, right)` and `outline(glyph)`, all at font units. It holds no
size: sizes belong to faces (§7).

## 5. The rasterizer (`asset`, ADR-0094)

`asset.font.rasterize(outline, pixel_size, origin_offset, out)` writes 8-bit coverage. It is
the signed-area accumulation that `font-rs` and stb_truetype's second rasterizer use, written
for Foundry: each line segment adds its exact signed area and cover into an accumulation
buffer, and a prefix sum over each row turns that into coverage; quadratic curves are
flattened adaptively to a tolerance of 1/8 pixel first. Winding is non-zero, which TrueType
specifies. It allocates nothing of its own beyond a caller-supplied scratch.

It lives in `asset`, beside the PNG and Vorbis decoders, because it is a pure function of an
outline and a size: `fpack` and tests can run it with no device, and `render2d` calls it.

**No hinting.** TrueType hinting is a bytecode interpreter with a long tail of rendering
differences; modern platforms (macOS since 10.14, and most game engines) draw unhinted
outlines with grayscale antialiasing and pixel-aligned baselines instead. Foundry does the
same: it snaps each glyph's origin and the baseline to whole pixels at the drawn size, and
nothing else. This is a decision with a trigger, not a deferral (ADR-0094's Revisit).

**The reference.** `scripts/m43/raster_reference.zig`, built by `zig cc` in the scratchpad
against stb_truetype 1.26 (public domain or MIT), rasterizes the same `.ffnt`-equivalent
outlines through `stbtt_MakeGlyphBitmapSubpixel` with hinting off and the same origin offsets.
The script and stb never enter the build; their output is compared in Step 2 and the bound
recorded.

## 6. Glyph pages (`render2d`, ADR-0095)

`render2d` owns one glyph atlas: a single `d2_array` texture of `r8_unorm` coverage, 1024 by
1024 texels a page, with `Config.glyph_pages` layers (default 4, at most 64), made when the
renderer is created. It is the renderer's first texture array.

- **A glyph is keyed** by the font's asset handle and its reload revision, the glyph index and
  the pixel size (whole pixels, 4 to 256). A larger size is refused by `drawText`, since a
  glyph bigger than a quarter page is what signed distances are for (M44).
- **Packing** is shelves within a page, one texel of padding around each glyph so bilinear
  sampling never reads a neighbour.
- **A miss** rasterizes on the CPU immediately, into the page's CPU shadow, and records a dirty
  rectangle; `prepare` uploads the dirty rectangles before the frame's pass. The upload is a
  copy into a layer outside the submission window, ordered after earlier frames' reads by
  queue order, the rule ADR-0063 already relies on for runtime textures.
- **Reuse.** Each page remembers the last frame that drew from it. When no page has room, the
  page drawn from least recently, and not in this frame, is cleared and its glyphs forgotten;
  they are rasterized again when next drawn. If every page has been drawn from this frame and
  none has room, the glyph is not drawn this frame and is counted in `Stats.glyphs_dropped`.
  A frame that drops a glyph is a configuration too small for its text; the samples' runs fail
  on one.
- **Reload.** A reloaded font bumps its revision, so its old glyphs are never matched again and
  age out of their pages.

Coverage is linear and is used as the glyph's alpha times the tint's, premultiplied, so text
blends exactly as an alpha sprite does. One texture means a whole screen of scalable text, in
every face and size, is one texture binding.

## 7. Scalable text in `render2d`

- **`render2d.Face`** is `{ font: asset.Handle, pixel_size: u16 }`, a value, not a resource:
  drawing at a size needs no creation call.
- **Layout.** `text.FaceLayout` walks a string as `Layout` does — the same UTF-8, `\r` and `\n`
  rules — advancing by each glyph's advance plus the kerning with the previous glyph, scaled
  from font units to the face's pixels. The pen stays fractional; each glyph's origin is
  rounded to a whole pixel when placed. A line's height is `ascender − descender + line_gap`
  at the face's size, rounded up; the baseline sits `ascender` (rounded) below the line's top.
  `TextOptions.position` stays the top-left of the first line, so bitmap and scalable text are
  placed alike. `letter_spacing`, `line_spacing`, `scale` (world units per face pixel), tint,
  layer and blend mean what they mean today.
- **Drawing.** `Renderer.drawFaceText(face, string, options)` beside `drawText`, and
  `text.measureFace(font, face, string, options)` sharing its walk, as `measure` does. A glyph
  with no outline (a space) advances and draws nothing.
- **The pipeline.** A second sprite pipeline, `glyph`, samples the array at a per-vertex layer
  and reads coverage from the red channel. It is the sprite vertex plus one `u32` layer, shaders
  in MSL and GLSL beside `sprite`'s. The batcher's key gains the pipeline, so a run of scalable
  text is one batch and a sprite between two runs breaks it, as a texture change does today;
  submission order is still the sort, never the pipeline (render2d.md §6). Bitmap text keeps the
  sprite path, and its one-draw-call property with sprites from its atlas.
- **Statistics.** `Stats` gains `glyph_pages_used`, `glyphs_rasterized`, `glyph_evictions` and
  `glyphs_dropped`; the profiler panel shows them.

## 8. The UI kernel and themes (`ui`, `app`, `asset`)

The kernel is L1 and may never see a font file or a renderer (ADR-0024), so it cannot measure
proportional text itself. `ui.FontMetrics` gains an optional measurer:

```zig
pub const Measurer = struct {
    context: *const anyopaque,
    measure: *const fn (context: *const anyopaque, text: []const u8, scale: f32) Vec2,
    line_height: f32, // pixels before scale
};
```

With one set, `FontMetrics.measure` delegates and the kernel's row heights use `line_height`;
without one it is the cell arithmetic it is today, so every existing caller and test is
unchanged. `app/ui_draw.Font` becomes a union of the bitmap font and a face, still the only way
to build metrics, and for a face it supplies a measurer that calls `render2d.text.measureFace`,
so measuring and drawing still share one walk. The walker draws a text command with
`drawFaceText` when the style's font is a face.

**`foundry:ui_theme` v2** adds `face { font <font id> size <points> }` as an alternative to
`font { … }`; exactly one of the two must be present, and v1 records read as before. The size is
in points, multiplied by the window's scale at resolution and rounded to whole pixels, so a
theme names one size and is sharp on both displays. A resolved theme holds its font asset as it
holds its textures, and resolves again when the scale changes.

The debug overlay keeps package zero's bitmap font: it is the engine's own, and needs no font
file to start.

## 9. The public table

Nothing in M43. `FoundryApi_v8`'s bitmap text is unchanged; drawing in a scalable font by
content ID and size, and measuring it, is written into **M48**'s row, with the rest of what
M27–M47 built. `foundry:font` is content, so a content mod already reaches it (the `serif` mod
proves it).

## 10. The samples

- **The court.** Its package gains `fonts/body.ttf`; its theme moves to v2 and names
  `court:fonts.body` at 14 points for body text and its HUD at 20. Its menus, HUD, rebinding and
  mod screens draw through the theme, so they all change with no per-screen code beyond the
  theme. Its `noon` mod is unchanged.
- **`serif`**, a content-only mod beside `noon`, overrides `court:fonts.body` with a serif
  `.ttf`, proving a font is overridden like any asset.
- **`sandbox`** adds a text panel: one font at 12, 16, 24, 36 and 64 pixels, kerned pairs
  (`AV`, `To`, `Wa`), Latin-1 accents, and a missing codepoint drawing `.notdef`.
- **The fonts.** Go Regular and Go Mono (BSD-3-Clause, the Go project's licence) for the court
  and the sandbox, and for `serif` a TrueType face under a licence on ADR-0016's list, chosen in
  Step 6 with its entry. Each lands with a `THIRD_PARTY_LICENSES/` entry in its commit.
  **Most good fonts are under the SIL Open Font License, which ADR-0016's list does not name**;
  adopting the OFL for content is a licence decision for the owner, and this design does not
  take it (§13, row 12).

## 11. Platforms and verification

### Platform assessment

The parser, rasterizer and layout are pure CPU and identical everywhere. What differs is the
glyph pipeline (MSL and GLSL, the array binding's dimension on each backend) and the layer
copies, so **Step 7 runs on the Windows PC** (Vulkan, Arc): its suites under validation, the
page readbacks and the court windowed. Nothing is Linux-specific, so 3d.md §10.2's trigger for a
Linux run is not met; the Linux cross-checks cover it.

### Verification

- **Parser:** fixtures built in memory by a test helper (a small sfnt writer in
  `asset/testdata`), covering every table read and **every refusal of §3** by name; a composite
  and its flattened form; `cmap` 4 and 12; `kern` and both `GPOS` pair formats agreeing on the
  same pairs; `.ffnt` round-tripped and its every malformation refused at load.
- **Rasterizer:** squares, triangles and a circle against analytic coverage (within 1/255); the
  corpus — every glyph of Go Regular mapped from U+0020–U+007E and U+00A0–U+00FF at 8, 11, 12,
  16, 24, 36, 64 and 128 pixels, at two subpixel offsets — against the stb reference, **each
  texel within 4/255 and the mean within 0.5/255**, Step 2 tightening that if it can; the
  corpus's bytes pinned by hash.
- **Pages:** packing, padding, reuse by recency, a page drawn this frame never cleared, a drop
  counted, reload revisions, all on the null backend; the array's layers read back and pinned
  on Metal and Vulkan.
- **Layout:** kerning applied, origins whole pixels, line height and baseline, `\r`, `\n`,
  invalid UTF-8 and `.notdef`; the kernel's measurement of the UI corpus equal to the drawing's
  placement exactly, for a face as it is for a grid today.
- **Themes:** v2 resolved; both `font` and `face`, or neither, refused; v1 unchanged.
- **The samples:** the court's replays and endings keep their pins; its headless runs check the
  theme's face drew glyphs and dropped none; the windowed runs report pages used and frame work.
- **Guards by mutation**, each step: break a check, watch its test fail.

## 12. Implementation order — eight steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit.
There is no automatic chaining.

### Step 1 — `asset`, `author`: `foundry:font` and `.ffnt`
§3 and §4: the sfnt reader, the compile from `.ttf` to `.ffnt` in `author` (its build snapshot
copying `.ttf` inputs, which M42 found it had to for `.cube`), the `.ffnt` loader and
`asset.Font`'s lookups; the in-memory sfnt writer for fixtures; every refusal.
**Exit:** `fpack` compiles Go Regular into a `.ffnt` whose maps, metrics and pairs match the
source's, and every malformation of §3 and §4 is refused by name at compile and at load.

### Step 2 — `asset`: the rasterizer and its reference
§5: flattening, signed-area accumulation and coverage; the analytic shapes; the stb reference in
`scripts/m43/`, run in the scratchpad; the corpus compared and pinned.
**Exit:** the corpus is within §11's bound of stb_truetype's coverage, and its hash is pinned.

### Step 3 — `rhi`, `render2d`: glyph pages
§6: the array, the CPU shadows, shelves, dirty-rectangle uploads in `prepare`, reuse and drops,
reload revisions, the statistics; on the null backend and Metal.
**Exit:** a page's layer reads back its pinned bytes on Metal, and every reuse and drop rule is
proved headlessly.

### Step 4 — `render2d`: faces, layout and the glyph pipeline
§7: `Face`, `FaceLayout`, `drawFaceText` and `measureFace`, the `glyph` pipeline in MSL and
GLSL with its SPIR-V profile, the batch key, the profiler panel's lines.
**Exit:** a kerned, two-line string reads back its pinned frame on Metal, and its measurement
equals its placement.

### Step 5 — `ui`, `app`, `asset`: measuring and themes
§8: `Measurer`, `ui_draw.Font` as a union, the walker, `foundry:ui_theme` v2, resolution at the
window's scale.
**Exit:** a v2 theme draws the kernel's widgets in a face, the corpus measures equal to its
drawing, and every v1 theme and test is unchanged.

### Step 6 — the samples, on Metal
§10: the court's fonts and theme, the `serif` mod, `sandbox`'s panel, the font licences'
entries; headless runs and pins; windowed runs on the M5 from a relocated ReleaseSafe install;
the owner's play of the court.
**Exit:** the court plays in its face at the window's pixel size with every pin held, no glyph
dropped, and `serif` changing it with no code.

### Step 7 — Windows/Vulkan
The PC, by a `scripts/m43/windows.ps1` in M42's shape: the suites under validation, the page and
frame readbacks, the install's files against the Mac's, the court and sandbox windowed.
**Exit:** every readback passes within ±3/255 on Vulkan and the court runs windowed with nothing
skipped or dropped.

### Step 8 — Close M43
Resolve `render2d.md` §10's promise of variable-width fonts and kerning "in M3" with a dated
note, `ui.md`'s and ADR-0024's fixed-cell metrics with the measurer, ADR-0041's v1 theme, and
ADR-0084's and `environment.md`'s "M43's glyph pages" with what they found; move ADR-0094 and
ADR-0095 into CLAUDE.md §4.1 and name M43 in §4.3 (`asset`, `render2d`, `author`, `ui`) and §9;
write §14's owners into the roadmap rows (M44, M46, M48, M122, M145); `AGENTS.md`'s runs; the
design index and `PROJECT_STATE.md`; clean the PC; tag `m43`; push when asked; stop before M44's
design.

## 13. Decisions acceptance fixes

| # | Choice | Where |
| --- | --- | --- |
| 1 | A font is content: a `.ttf` in a package compiles to `foundry:font`, its ID derived from its path, overridable like any asset | §3, ADR-0094 |
| 2 | `author` compiles TrueType into Foundry's own versioned `.ffnt` (flattened composites, sorted maps and pairs); the runtime never parses an sfnt | §3, §4, ADR-0094 |
| 3 | Foundry writes its own parser and rasterizer in Zig, in `asset`; no FreeType or stb in the build; stb_truetype is a scratch reference only | §5, ADR-0094 |
| 4 | TrueType (`glyf`) outlines only; CFF, CFF2, variable and colour fonts and shaping features are M145's | §1, §3 |
| 5 | No hinting, ever, unless ADR-0094's trigger fires; glyph origins and the baseline snap to whole pixels | §5 |
| 6 | Kerning is `kern` format 0 and `GPOS` pair adjustment, baked into one sorted pair table, capped at 1,048,576 pairs | §3, §4 |
| 7 | Missing glyphs draw the font's `.notdef` (glyph zero) | §4 |
| 8 | Glyph pages: one `r8_unorm` `d2_array` in `render2d`, 1024² a page, `Config.glyph_pages` layers (default 4, at most 64), rasterized on first draw, reused by recency, drops counted and failing the samples | §6, ADR-0095 |
| 9 | Scalable text has its own `glyph` pipeline; the batch key gains the pipeline; bitmap text keeps the sprite path | §7, ADR-0095 |
| 10 | `ui.FontMetrics` gains an optional `Measurer`; `ui_draw.Font` becomes a union; `foundry:ui_theme` v2 names a `face` in points, resolved at the window's scale | §8, ADR-0095 |
| 11 | Nothing enters the table; scalable text by content ID is M48's | §9 |
| 12 | The samples use Go Regular and Go Mono (BSD-3-Clause); OFL fonts are **not** adopted unless the owner extends ADR-0016's list for content | §10 |
| 13 | Fallback fonts are M46's; wrapping, alignment, editing and signed-distance glyphs M44's; text gamma and LCD antialiasing M122's | §1 |
| 14 | Eight steps, Windows/Vulkan at Step 7, no Linux run | §11, §12 |

Once these are accepted nothing blocks Step 1.

## 14. What stays open, deliberately

- **CFF/CFF2, variable and colour fonts, ligatures and shaping** — M145, Text II, where complex
  scripts need them.
- **Fallback fonts** — M46, Localization: its trigger is a locale whose strings the base font
  cannot draw. *(2026-11-21: designed in [`localization.md`](localization.md) §7, proposed.)*
  *Done 2026-12-18 (ADR-0100): a glyph the face lacks is drawn from the first font in the chain
  (the theme's face, then the chosen language's fonts) that has it. Each font keeps its own em,
  the face's line height and baseline hold, and nothing kerns across fonts.*
- **Wrapping, alignment, multi-line editing and signed-distance glyphs** — M44, Game UI ([`game-ui.md`](game-ui.md)). *Done 2026-11-20 (ADR-0098): wrapping and alignment are options of the one walk that measures and draws; `textArea` edits many lines; and single-channel distance glyphs, generated by Foundry from these outlines, share the glyph array and draw through `glyph_sdf` above 72 px or when marked.*
- **Text gamma, stem darkening and LCD antialiasing** — M122.
- **Scalable text in the table** — M48.
- **Hinting** — not planned. Revisit if a shipped game's text at 9–12 pixels is judged
  unreadable on a 96-DPI display by its owner against the same font hinted.
- **The page count and size** — revisit if a sample drops a glyph at the default, or if a
  game's text needs more than 64 layers (ADR-0084's 256 is the hard limit).

## Resolution — Step 1: `foundry:font` and `.ffnt` (2026-11-18)

**Accepted.** The owner's "Begin" accepted §13 as written. Row 12 stands: the samples use the Go
fonts (BSD-3-Clause), and the OFL is not admitted.

**What exists now:**
- **`asset/font.zig`:** `.ffnt` v1, `write`, `read`, `check`, `Font` with `glyphFor`, `glyph`,
  `kerning` and `outline`, and `fontLoader`, a split loader like `.flut`'s. `foundry:font` is
  an asset kind with extension `ffnt` and a `source` field.
- **`asset/sfnt.zig`:** the TrueType reader that `author` compiles with.
- **`asset/sfnt_fixture.zig`:** writes small TrueType files in memory for tests here and in
  `author`, with short vectors, `same` flags and repeats, so the reader's compact paths are
  exercised.
- **`author`:** `Walk.fonts`, `compileFonts` (`fonts/body.ttf` → `fonts/body.ffnt`, ID
  `<ns>:fonts.body`), the build snapshot carrying `.ttf` inputs and verifying them, and
  `foundry:font` in `engine_schema_names`.

**§4's layout, sharpened.** The design's table holds, with these rules made exact:
- every reserved word is zero, and so are the on-curve bitset's padding bits; the bitset is
  `ceil(points / 8)` bytes padded to 4;
- glyphs own consecutive contours and contours consecutive points, so even an empty glyph's
  `first_contour` is the running count;
- an empty glyph's box is all zero, and a glyph's box contains every one of its points, on and
  off the curve;
- the file's length is exact, and checked before anything is allocated.

`check` is shared by the writer and the reader, so `fpack` cannot write a font a game refuses.

**§3, corrected and settled:**
- **No glyph-count refusal.** "More than 65,535 glyphs" cannot happen, since `maxp` counts in 16
  bits. Its place is taken by `NoGlyphs`, for zero glyphs.
- **Four refusals added:**
  - `InvalidComponent`: a composite names a glyph the font lacks;
  - `OutlineTooLarge`: more than 2²⁴ points flattened, or 65,535 contours in one glyph, which
    bounds a composite tree's blow-up;
  - `InvalidCmap`: format 12 groups that overlap or exceed Unicode;
  - `CompositePointMatching`: a composite placed by point numbers.
- **Every refusal is reported with its table, and its glyph when one is to blame,** for
  example `has a composite glyph that refers to itself or nests deeper than 8 (in its glyf
  table, glyph 4)`.
- **Checksums are not verified.** A checksum proves a copy, not safety, and every read is
  bounds-checked anyway.
- **Kerning:**
  - `GPOS` is read when it has a `kern` feature for `DFLT` or `latn`, and then `kern` is not
    read, which is stb_truetype's and HarfBuzz's precedence;
  - from `kern`, the first horizontal format 0 subtable of a version 0 table, as stb reads it;
    Apple's version 1 is skipped;
  - within `GPOS`, the first lookup and subtable to define a pair wins, and only the first
    glyph's x advance is kept;
  - extension lookups (type 9) are followed.
- **Composites:** `SCALED_COMPONENT_OFFSET` is honoured, and `USE_MY_METRICS` is not; the
  composite's own `hmtx` entry is its metrics, as stb reads it.
- **Boxes are computed from points,** never taken from the glyph header.

**The reference (§11).** `scripts/m43/stb_dump.c` and `compare.py`, run in the scratchpad
against stb_truetype 1.26, compared `fpack`'s `.ffnt` with stb's reading of Go Regular and Go
Mono:
- both fonts: 712 glyphs, 709 map entries, units per em 2048, metrics 1,935 / −432 / 0;
- every glyph's map entry, advance, side bearing, contour count and box matched;
- **no differences**, composites and Go Mono's long `loca` included.

Go Regular (148,672 bytes) compiles to a 101,020-byte `.ffnt`. It is now test data,
`engine/src/asset/testdata/fonts/Go-Regular.ttf`, recorded in `THIRD_PARTY_LICENSES/go-fonts.md`
as build-time only. Step 6 makes it distributed. Its compiled facts and bytes are pinned.

**Found for Step 6: the Go fonts have no kerning.** Neither has a `kern` or `GPOS` table, so
kerning is proved here by fixtures alone: `kern`, `GPOS` pairs, classes and extension lookups
give the same pairs. §10's kerned pairs in `sandbox`, and the `serif` mod, need a kerned
TrueType font under a licence ADR-0016 lists. Step 6 chooses it.

**Guards broken, each failing its test:**
- the `.ffnt` point-box rule (the writer and reader tests);
- the composite depth limit (the nesting test);
- `loca` monotonicity (the malformation test). It crashed rather than failing, so the glyph
  slice now checks its range as well;
- format 12 overlap;
- `GPOS` over `kern`;
- the pair cap;
- `author`'s font walk (three tests);
- the snapshot carrying `.ttf` inputs (three service tests).

**Bar:**
- **Suites:** null 3,269/3,279 (ten skips), Metal 3,302/3,323 (21 skips).
- **Checks:** all four.
- **Samples:** the four thirty-frame headless runs.
- **Other runs:**
  - `fdt-check`;
  - `sandbox3d-test` 83/84 and `court-test` 98/100;
  - `integration-test` 172/180;
  - `editor-workflow` and `editor-smoke`, since `author` changed.
- **Not run:** no shader, Vulkan or sample content changed, so the Vulkan checks and `dist`.

## Resolution — Step 2: the rasterizer and its reference (2026-11-18)

**What exists now:**
- **`asset/raster.zig`:** `place(glyph, scale, shift_x, shift_y)` gives a glyph's pixel box,
  computed exactly as stb_truetype computes its bitmap box; `rasterize(scratch, outline, scale,
  shift_x, shift_y, placement, out)` writes 8-bit coverage, rows top first.
- **The method:** each flattened edge adds its exact trapezoid area to the accumulation cells
  it crosses, and a prefix sum per row gives coverage. Coverage is `min(|sum|, 1)`, which is
  non-zero winding as it shows in coverage: overlapping contours of one winding saturate and
  opposed ones cancel.
- **Location:** the rasterizer is its own file rather than a function in `font.zig`, as §5
  named it, because it is a pure function of an outline and needs nothing of the format.
- **Size guard:** a box over `max_side` (2,048 pixels) on a side places nothing.

**§5, corrected: curves are held to 1/64 pixel, not 1/8.**
- At 1/8, chords lost 1.1% of a ten-pixel circle's area, 3.5 px² against the 314.25 its eight
  quadratics enclose.
- At 1/64 the loss is 0.53 px², and flattening stays cheap: about four times the square root
  of a curve's second difference in segments, capped at 256.

**The reference, and what it showed.** `scripts/m43/raster_reference.c` (a C file, where §5
said `.zig`, since it links stb) renders the corpus with stb_truetype 1.26. The corpus is
Go Regular's 189 inked printable ASCII and Latin-1 glyphs, at 8, 11, 12, 16, 24, 36, 64 and
128 pixels and shifts (0, 0) and (0.25, 0.5), 3,024 renders in all. stb is called through
`stbtt_Rasterize` with flatness 1/64, so both sides flatten alike. The output is run-length
encoded into `engine/src/asset/testdata/fonts/go-regular.coverage` (1.16 MB, beside Vorbis's
1.1 MB reference). Measured:
- **Every placement equals stb's.**
- **The scan conversion agrees with stb's within the bound.** Rasterized with stb's rounding
  of implied midpoints, every texel is within **3/255** and the mean difference is
  **0.038/255**, against §11's 4/255 and 0.5/255. Flattening both at 1/1024 changed little,
  which ruled flattening out as the cause of the difference below.
- **Foundry keeps exact midpoints, and that is the one real difference.** stb computes
  TrueType's implied on-curve point between two off-curve points as `(a + b) >> 1` in whole
  font units, half a unit off. At 128 pixels on a 2,048-unit em that moves an edge by about
  0.03 pixel. Foundry's exact output differs from stb's by at most **16/255**, in 0.1% of
  texels (2,888 of 2,968,349 over 4/255), with a mean of **0.052/255**.
- **The test holds both sides.** An internal comptime mode, `Midpoints.stb`, reproduces stb's
  rounding, and the test holds it to §11's bound. The exact output, the only one anything
  draws with, is held to its measured bound (16/255, mean under 0.1/255), and its bytes and
  placements are pinned by hash.

**Analytic tests:**
- squares, a triangle, a thin sliver and a 24-gon at four subpixel shifts, each texel within
  one level of its exact clipped area;
- a whole-pixel square solid with no fringe, and a half-pixel one with 128 edges;
- the TrueType circle (eight off-curve points), within 1 px² of the exact area its curves
  enclose and mirror-symmetric on both axes;
- one square drawn twice saturating, and a square with its reverse cancelling.

**Guards broken, each failing:**
- the single-cell area split (three tests);
- coverage by magnitude, against clamping the signed sum (the corpus);
- the flatness (the circle and the corpus);
- the implied start of an all-off-curve contour. It survived the area check, so the
  circle's symmetry check was added, which catches it;
- the largest-bitmap guard;
- exact midpoints (the pin).

**Bar:**
- **Suites:** null 3,274/3,284 (ten skips), Metal 3,307/3,328 (21 skips). Metal was run again
  on the committed tree alone, with the same counts.
- **Checks and samples:** every check, and the four samples.
- **Other runs:** `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100,
  `integration-test` 172/180, and `editor-workflow` and `editor-smoke`.

## Resolution — Step 3: glyph pages (2026-11-18)

**What exists now:**
- **`render2d/glyphs.zig`, the bookkeeping, with no device in it:** `Cache` (pages, shelves,
  CPU shadows, the key map, recency and the counters), `FontRef`, `Key`, `Entry` and `Rect`.
  Every reuse and drop rule is a plain test there.
- **`Renderer.glyph(font, glyph, pixel_size)`:** answers an `Entry` (layer, texel, and the
  coverage's `raster.Placement` against the pen), an empty entry for a glyph with no outline,
  or null for a glyph dropped this frame. It works only while recording, between `begin`
  and `prepare`.
- **`prepare`:** uploads what changed.
- **`Stats`:** gains `glyph_pages_used`, `glyphs_rasterized`, `glyph_evictions` and
  `glyphs_dropped`.
- **`Config.glyph_pages`** (default 4, 1 to 64).
- **`asset.Registry.revisionOf(handle)`:** new, below.

**§6, sharpened:**
- **The array is made on first need,** as ADR-0081's transmittance twin is, so a game that
  never draws a scalable glyph holds neither the 4 MiB array nor its 4 MiB of shadows. A page
  count out of range is refused then, with `InvalidPageCount`, and nothing is made.
- **A reload is told by the registry, never by a pointer.** §6 keys a glyph by its font's
  "reload revision", which nothing provided. `asset.Registry` entries now carry a
  `revision`, bumped whenever their payload is replaced, and `revisionOf` answers it. The
  cache never compares payload addresses, which I1 rules out because a freed address can come
  back. A `FontRef` is the handle's bits, that revision and the loaded font; Step 4's faces
  resolve one from an asset handle.
- **Cells.** A glyph's cell is its coverage plus one texel of zero on every side. Shelves are
  first-fit, and an existing shelf takes a cell only if it is at most a quarter (plus two
  texels) taller, so a page of small text does not fill with rows sized for one tall glyph.
  A 256-pixel square of the fixture font is a 131×182 cell, 35 to a page.
- **Uploads.** Each page's dirty rectangle is the union of the cells placed since its last
  upload, copied from the shadow. A cleared page's shadow is zeroed, so a new glyph's padding
  goes up as zero over whatever the old one left. Staging is a buffer per frame slot, grown in
  64 KiB steps, with each rectangle's offset aligned to 4 as Vulkan needs. A rectangle is
  forgotten only after its copy is recorded, so a frame that fails in `prepare` loses no glyph.
- **The texture** is `r8_unorm`, `d2_array`, 1024² a layer, sampled and copy-destination, plus
  copy-source so a page can be read back. Its state is tracked across frames
  (`undefined` → `copy_dst` → `shader_read`).
- **Placement.** Glyphs are rasterized at shift (0, 0), each origin on a whole pixel, as §7 will
  place them.

**Proved:**
- **Headlessly:**
  - a glyph is rasterized once, its border texels are zero, its coverage is the rasterizer's,
    and its cell is the dirty rectangle;
  - a space is empty and takes no room, and pixel sizes 3 and 257 are refused while 4 and
    256 are not;
  - a reload's revision makes new glyphs;
  - with one page full in a frame, the next glyph is dropped and counted, never evicting;
    the next frame clears the page and forgets its glyphs;
  - of three full pages, with the newest drawn from this frame, the one drawn from least
    recently is cleared and the other's glyphs survive. The first version had two pages,
    where only one could be cleared anyway, and a reversed comparison survived it.
- **Through the renderer, on null and Metal:**
  - the array is absent until the first `glyph`, and `glyph` outside a frame is refused;
  - 16 glyphs rasterize and upload in frame 1, a repeat frame uploads nothing, and one new
    glyph, partway along an existing shelf, uploads exactly its cell;
  - the shadow is pinned by hash, the null backend records no violation, and **on Metal page 0
    reads back equal to its shadow** in every cell, padding included.
- **The allocation-failure sweep** now makes the array and draws a glyph, and leaks nothing.

**Guards broken, each failing:**
- never clearing a page drawn this frame;
- recency (after the three-page fix);
- the zero padding (two tests);
- the revision in the key (three tests);
- the registry's revision bump on reload;
- the copy's origin. This failed on the Metal readback only after the late glyph was moved
  off the page's left edge: at x = 0 a dropped x origin was invisible.

**Bar:**
- **Suites:** null 3,281/3,291 (ten skips), Metal 3,314/3,335 (21 skips).
- **Checks and samples:** every check, and the four samples.
- **Other runs:** `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100,
  `integration-test` 172/180, and `editor-workflow` and `editor-smoke`.
- **Not run:** no shader or Vulkan code changed, so the Vulkan checks. The array's Vulkan path
  is Step 7's.

## Resolution — Step 4: faces, layout and the glyph pipeline (2026-11-18)

**What exists now:**
- **`render2d.Face`** (`{ font: asset.AssetHandle, pixel_size: u16 }`), **`text.FaceMetrics`**,
  **`text.FaceLayout`** and **`text.measureFace(font, face, string, options)`**, which walks the
  same layout drawing does.
- **`Renderer.drawFaceText(assets, face, string, options)`** and **`render2d.resolveFont(assets,
  handle)`**, which answers the `glyphs.FontRef` the pages key a glyph by.
- **The `glyph` pipeline:** `shaders/glyph.metal` and `shaders/glyph.frag.glsl`, with the
  `glyph_fragment` SPIR-V profile, plus three blend pipelines, a group layout declaring a
  `d2_array` binding, a linear sampler and one bind group for the whole array. All are made
  with the array, on first need.
- **The batcher:** `batch.Pipeline` (`sprite`, `glyph`) on `Item` and `Batch`. A batch breaks
  on it, and the sort never looks at it.
- **The profiler panel:** a line of pages used, rasterized, evicted and dropped.

**§7, corrected and sharpened:**
- **The layer travels in `u`, not in a fifth attribute.** §7 said the glyph vertex is "the
  sprite vertex plus one `u32` layer". That would give sprites and glyphs two strides. One
  vertex buffer would then hold two vertex sizes, or every sprite would grow from 20 bytes to
  24, a fifth more vertex traffic for M12's sprite budget. Instead, a glyph's `u` is its page
  plus its position in that page, and the fragment stage splits the two with `floor`.
  - **Why this is safe:** a cell is inset from every page edge by its padding, so `u` never
    reaches the next whole number.
  - **Precision:** at 64 pages a float still resolves 1/256 of a texel.
  - **Result:** the batcher, the vertex buffers and the jobs that write them are shared,
    unchanged. ADR-0095's "a per-vertex layer" still holds.
  - **Vertex stage:** the glyph pipeline reuses the sprite's. Metal's library carries its own
    copy, and Vulkan reuses the sprite's SPIR-V.
- **`drawFaceText` takes the registry.** The renderer holds none, so the caller passes the
  registry that holds the font. This is how `render3d`'s content helpers take theirs.
- **`resolveFont` checks the loader, not only the schema** (`getIfLoader` with
  `asset.font.fontLoader()`). A payload is read as a `Font` only when the font loader made it.
  A texture's handle, `.none` and a stale handle all answer `InvalidFont`.
- **The pixel size is checked before any glyph**, so a refused string adds nothing and makes
  no page.
- **Layout rules:**
  - Pens are in face pixels; kerning is added before the glyph it precedes. A newline resets
    the pen and the previous glyph, and a carriage return is ignored, kerning included.
  - A codepoint the font lacks, and a malformed byte (U+FFFD, which the fixture lacks), draw
    `.notdef`.
  - Letter spacing is in world units, `column · letter_spacing` past the rounded origin.
  - A line's measured right edge is its rounded pen after its last advance. `measureFace` is
    the widest such edge by `lines · line_height · scale` plus the spacing between lines,
    `measure`'s shape.
- **Bitmap and scalable text share the UTF-8 step** (`text.step`), so the two cannot drift on
  `\r`, `\n` or bad bytes.

**Proved:**
- **Layout, with the fixture font kerned "AA" by −100 units at 20 px:**
  - the second origin is 11, not 13;
  - the line height is 20 and the baseline 16;
  - the second line is 20 down in Y-down and Y-up alike;
  - spaces, returns, missing codepoints and bad bytes behave as listed above;
  - measurement includes scale, letter spacing and line spacing.
- **Through the renderer, on null and Metal:**
  - a run of glyphs is one batch, a sprite between runs breaks it, and additive text gets its
    own batch;
  - each quad is the layout's placement, with the cache's page and cell in its `u`;
  - pixel sizes 3 and 257 are refused before anything is added.
- **On Metal, the exit:** the 64×64 frame of "AA\nC" reads back with every lit pixel inside
  `measureFace`'s 24 × 40 box at the string's position. The rightmost lit column is the kerned
  'A''s (unkerned, the box would be 26 wide). The frame's bytes are pinned
  (`0xd0cd82defcf10cf0`, Metal only; Vulkan's is Step 7's).
- **Through a real registry** (`engine/tests/asset_pipeline.zig`):
  - a `.ffnt` loads, resolves and draws;
  - a texture handle and `.none` are refused;
  - a reload changes the revision;
  - an evicted handle no longer resolves.

**Guards broken, each failing:**
- kerning;
- rounding origins;
- forgetting the previous glyph at a newline;
- the pipeline in the batch key. At first this survived, because the test's glyphs had their
  own texture handle, which split the batch anyway. They now share the sprites' handle;
- the pixel size checked first;
- the loader check. Reading a texture's payload as a font aborted the integration test.

**Not proved here:** the `glyph_fragment` profile, including its new check that binding 0 is a
2D arrayed image, compiles only with the Vulkan SDK. It runs in Step 7, on the PC.

**Bar:** null 3,288/3,298 (ten skips), Metal 3,321/3,342 (21 skips), every check, the four
samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 173/181,
`editor-workflow` and `editor-smoke`. The Vulkan checks need the SDK and are Step 7's.

## Resolution — Step 5: measuring and themes (2026-11-18)

**What exists now:**
- **`ui.Measurer`** (a context, a measure function and a line height) on
  `ui.FontMetrics.measurer`, and `FontMetrics.lineHeight()`.
  - With a measurer set, `measure` and `lineHeight` ask it; without one, the grid arithmetic is
    unchanged.
  - The text field's caret, the one place the kernel read the cell's height, now asks
    `lineHeight`.
- **`app.UiFont` is now a union:** `.bitmap`, the former struct renamed `ui_draw.Bitmap` with
  `Font.ofBitmap` beside it, and `.face`, a `*const app.UiFace`.
  - A `UiFace` is the registry, a `render2d.Face`, the window's `pixel_scale` and spacing in
    points.
  - Its `metrics` returns a measurer that walks `render2d.measureFace`.
  - The walker draws a face's text commands with `drawFaceText`.
- **`foundry:ui_theme` v2:**
  - `face { font <id> size <points> letter_spacing line_spacing }`, appended with
    `since 2`.
  - `font` is now optional. `asset.ui_theme.ui_theme_v1` keeps version 1's exact shape.
- **`app.resolveUiThemeAt(…, pixel_scale, …)`** beside `resolveUiTheme`, which is it at one
  pixel a point. `Theme.pixel_scale` records the scale a theme was resolved at.
- **The engine registers the font loader** beside the tile grid's: a font needs no device.

**§8, sharpened:**
- **A face's measurer points at a `UiFace` that must not move.** The design's
  `Measurer.context` is a pointer, and `ui_draw.Font` is passed by value. So the face variant
  holds a pointer, and a resolved theme allocates its `UiFace` in its own arena, which
  survives the `Theme` being returned and moved.
- **Points and pixels.**
  - **The size:** a theme's size in points times the window's scale, rounded, is the face's
    pixel size. It must land in 4 to 256 pixels, or the theme is refused by name.
  - **Drawing and measuring:** both use `1 / pixel_scale` points a face pixel
    (`UiFace.options`), so a glyph lands one to one on the display.
  - **The line height:** the face's line height in pixels over the scale. 12 points measure 12
    tall at 12 and at 24 pixels.
- **The font is resolved in the registry on every measure and draw**, never cached as a
  pointer (I1), so a reloaded font is the one used.
  - **When it no longer resolves:** it measures zero and the walker draws nothing, silently,
    as an unresolvable image does. The theme's resolution is where it is reported.
- **Exactly one of `font` and `face`**, checked when `app` resolves the record, as every other
  theme refusal is:
  - "names both a font and a face";
  - "names neither a font nor a face";
  - "a face whose font is not a `foundry:font` that loads" (a texture's ID, or nothing);
  - a size that is not positive;
  - a size outside 4 to 256 pixels at the window's scale.

  Each is one warning and the fallback style. A refused face keeps nothing acquired.
- **Version 1 is unchanged.** `font` changing from required to optional is allowed by the
  schema registry's additive rule, which compares names and types. A v1 package still loads,
  a v1 theme resolves exactly as before at any scale, and every v1 theme test passes
  untouched apart from reading the grid through `.bitmap`.
- **The debug overlay keeps package zero's bitmap font**, as §8 has it.
- **Call sites.** Making `ui_draw.Font` a union changed every place that built one:
  - in `app`;
  - the court, room, sandbox and sandbox3d samples;
  - the editor;
  - the overlay, text and theme integration tests.

  Each now builds the `.bitmap` variant, with no change in behaviour.

**Proved** (`engine/tests/ui_theme.zig`, through a real registry and the fixture font kerned
"AA"):
- **Resolution:** a v2 theme resolves at scales 1, 2 and 1.25 to 10, 20 and 13 pixels, with the
  kernel's line height in points.
- **Refusals:** the seven malformed faces are each refused with one warning naming the fault.
- **The corpus** (`ui_text.zig`'s, now shared), at window scales 1 and 2 and text scales 1 and
  1.5:
  - the kernel's measurement equals `measureFace` with the walker's options exactly;
  - every glyph quad the walker draws lies inside the kernel's measured box;
  - every quad is on the glyph pipeline.
- **A label:** laid out by the kernel and drawn by the walker, it draws its three glyphs at the
  vertical centre the face's height gives.

**Guards broken, each failing:**
- the measurer delegation;
- the measurer's line height;
- exactly one of `font` and `face`;
- the pixel-size range;
- acquiring the face's font as a font only;
- the points-per-pixel scale. At first this survived, because measuring and drawing share
  `UiFace.options` and moved together. The test now checks that a line measures 12 points at
  both scales.

**Bar:** null 3,293/3,303 (ten skips), Metal 3,326/3,347 (21 skips), every check, the four
samples, `fdt-check`, `sandbox3d-test` 83/84, `court-test` 98/100, `integration-test` 176/184,
`editor-workflow` and `editor-smoke`. The ABI is unchanged, so its header check was not
needed, and no shader changed.

## Resolution — Step 6: the samples, on Metal (2026-11-18)

**What exists now:**
- **The court's text is a font in its package.**
  - `samples/court/content/fonts/body.ttf` is Go Regular, the same bytes as the compiler's test
    font, and compiles to `court:fonts.body`.
  - `court:ui.theme` is version 2: `face { font court:fonts.body size 14 }` with `text_scale 1`, in
    place of the debug font's grid at `text_scale 2`.
  - The menus, HUD, rebinding and mod screens all draw through the theme, so they changed with no
    per-screen code.
  - The court resolves its theme with `resolveUiThemeAt` at the window's scale, and again when
    that scale changes, before the frame is described.
- **`serif`** (`samples/court/testdata/mods/serif`), a content-only mod, is installed beside
  `southpaw` and never selected automatically. It is one record:
  `foundry:font court:fonts.body { source "fonts/slab.ffnt" }`.
- **The sandbox's text panel**, at the bottom left in screen space, in `sandbox:fonts.slab`:
  - five sizes, 12, 16, 24, 36 and 64 points, each rasterized at that times the window's scale;
  - the pairs `AV`, `To`, `Wa`, `Yo` and `LT`;
  - Latin-1 accents;
  - U+4E2D, which the font lacks and draws as `.notdef`.

  The font is named by `sandbox:settings.main`'s new `text_font` (schema version 3, optional:
  absent, there is no panel).
- **Both samples report their text at exit:** frames, glyphs, rasterizations, the most pages used
  and drops. A run that drew a face and dropped a glyph, or drew none, exits with
  `error.TextDropped`.
- **Licences:** `THIRD_PARTY_LICENSES/roboto-slab.md` is new. `go-fonts.md` is now `distributed`,
  since the court ships Go Regular.

**§10, sharpened:**
- **The kerned font is Roboto Slab Regular 2.002, under Apache-2.0.** That licence is on
  ADR-0016's list, so row 12 of §13 stands as written: no OFL font, and no change to the policy.
  - It is in Google Fonts' own `apache/` tree, and upstream ships a static TrueType file with
    `GPOS` kerning. Our compiler expands it to 68,762 pairs.
  - The Go fonts were the design's choice for the sandbox too, but they have no kerning (Step 1),
    and a panel showing kerned pairs needs a kerned font. So the sandbox's panel is in Roboto
    Slab, and Go Regular is the court's alone. Go Mono is not shipped.
- **A face is rasterized at each text scale's own pixel size, not magnified.**
  - The court asks for text at 1, 1.5, 2 and 2.5 times the theme's size (body, the HUD's count,
    headings, the title). Step 5's `UiFace.options` scaled the theme's one raster, so a heading
    at twice the size was a 14-pixel glyph stretched to 28.
  - `UiFace.at(position, scale)` now returns the face at `round(pixel_size × scale)` pixels,
    drawn at one texel to a display pixel. Past the pages' 256-pixel limit, the largest size is
    scaled, the only case a glyph is magnified.
  - Measuring and drawing still share the one call, so the corpus test's equality holds
    unchanged. That test now also checks that 1.5 times a 12-point face is 18 points at 18 and
    36 pixels.
- **"Its HUD at 20" is the HUD's count at 1.5 times 14, which is 21 points.** The theme names
  one face, and the HUD's sizes are its layout's multiples of it, as they were of the grid's
  16 pixels. Body text is 14 points, headings 28 and the title 35.
- **A record overriding a font names the compiled `.ffnt`.** `author` compiles a package's
  `.ttf` into an `.ffnt` beside it, and derives that file's own record (`serif:fonts.slab`). A
  record taking another package's ID must name what a runtime reads, as a `.cube`'s does. A
  record naming the `.ttf` compiled and then failed at load with `SourceMissing`. The comment in
  `serif.fdt` says so.
- **The court's text is proved by its headless run, not its unit tests.** `court-test` is not
  granted `rhi`, so it cannot make the renderer a theme resolves against.
  - **The headless run** checks the theme's face drew glyphs and dropped none, and names the
    package whose font won.
  - **`court-test`** proves the font itself, through a real registry: the theme record is
    version 2; every character the text record uses is in both fonts; Go Regular has no
    kerning pairs; with `serif` selected, `court:fonts.body` is Roboto Slab and kerns `AV`, `To`
    and `Wa` narrower than their letters at 64 pixels; and the title measures differently in
    each.
  - **Measuring a pair.** A measured width is not the sum of advances: origins round to whole
    pixels, so Go's "AV" measures one pixel narrower than "A" and "V" apart. So the
    unkerned check allows that pixel, and the kerned one compares at 64 pixels, where "AV" closes
    by nine.

**Proved, headless on null:**
- **The court**, 30 frames: drawn from `court:ui.theme` in `court:fonts.body` at 14 pixels;
  6,300 glyphs, 49 rasterized, one page, none dropped. With `serif` selected, the same, with
  the font's definition from `serif:content`.
- **The sandbox**, 30 frames: 17,300 glyphs in all, 79 rasterized for the panel, one page, none
  dropped.
- **The court's replays and endings** keep their pins: `court-test` passes unchanged apart from
  the new test.

**Windowed on the M5**, from a relocated, read-only ReleaseSafe install, with saves in scratch:

| Run | Face | Frames | Frame work, median / p95 | Text |
| --- | --- | --- | --- | --- |
| The court, scripted win | `court:fonts.body` from `court:content`, 28 px at scale 2 | 2,438, none skipped | 1.72 / 1.99 ms | 184,083 glyphs, 72 rasterized, one page, none dropped |
| The court with `serif`, scripted win | the same ID from `serif:content`, 28 px | 2,438, none skipped | 1.62 / 1.89 ms | the same counts, none dropped |
| The sandbox | `sandbox:fonts.slab`, five sizes at scale 2 | 900 | — | 774,098 glyphs in all, 79 rasterized, one page, none dropped |

- **Both court runs replayed exactly:** 2,441 and 2,443 tick hashes matched a fresh simulation.
- **The theme follows the window.** It resolves at 14 pixels before the window reports its
  scale, then at 28 as the first frame sees 2.00 pixels a point.
- **The first `serif` run was interrupted** when the window lost focus at tick 68, as the court
  pauses by design. The rerun completed.

**The owner played the court on 2026-11-19** from a relocated ReleaseSafe Metal install and won
at tick 3078: the text read in the court's own font, and the rest played as before. The exit
reported 3,187 frames in the theme's face, 487,308 glyphs, 66 rasterized, one page, none
dropped; frame work 1.51 / 2.58 ms. Step 6's exit criterion is met.

**Guards broken, each failing (5):**
- `UiFace.at` keeping the theme's pixel size at every scale, which failed the theme test's
  18-point check;
- `serif`'s record naming another ID, which failed the court's font test;
- the court's tally counting no glyphs, which failed its headless run;
- the sandbox's tally counting a drop every frame, which failed its headless run;
- the court's theme resolved at a scale that refuses its face. At first this survived: the
  fallback style drew the screens, and a run that drew no face passed. Now a run whose theme
  names a face and never drew in it fails, naming the theme.

**Bar:**
- The null suite ran 3,294 of 3,304 tests (ten skipped) and the Metal suite 3,327 of 3,348
  (21 skipped).
- `zig fmt`, every check and the four headless samples passed, as did `fdt-check`,
  `editor-workflow` and `editor-smoke`.
- `sandbox3d-test` ran 83 of 84 tests, `court-test` 99 of 101 and `integration-test` on Metal
  176 of 184.
- Content changed, so `dist` staged both the court and the sandbox. No Vulkan code or shader
  changed, so there was no Vulkan check.

## Resolution — Step 7: Windows/Vulkan (2026-11-19)

**What exists now:**
- **`scripts/m43/`**, in M42's shape, run from a scratch folder on the PC:
  - `m43-setup.ps1` clones the repository and checks out the Mac's commit from a bundle;
  - `windows.ps1 -Mode build` runs the suites, the release tests and a relocated, read-only
    ReleaseSafe install;
  - `windows.ps1 -Mode desktop`, started by `m43-launch.ps1` from a scheduled task, runs the
    samples windowed from that install.
- **The glyph frame is compared across backends.** `testdata/glyph_frame.gray` is Metal's
  64×64 frame of the kerned "AA\nC", one byte a pixel: the tint is white over black, so the
  frame is grey, and Metal's red, green and blue were checked equal before it was kept.
  - On every device backend, each channel of every pixel must be within 3/255 of it, and
    alpha 255. This is the exit's "every readback within ±3/255".
  - Each backend's frame is also pinned: Metal's `0xd0cd82defcf10cf0`, as Step 4 left it, and
    now Vulkan's `0xcb5c44c3f6fc4bf9`, on the Arc A750.
  - The two frames are not equal, but they are within the tolerance.

**§11, sharpened:**
- **The page readbacks needed no tolerance.** A page read back from the device is its CPU
  shadow, byte for byte, on Vulkan as on Metal (Step 3's test, unchanged). Only a drawn frame,
  which samples and blends, differs between backends, so only the frame takes the ±3.
- **The `glyph_fragment` profile compiled and validated.** It is the first time the GLSL glyph
  stage and its 2D-arrayed binding ran: Steps 3 and 4 could only compile them on the Mac.
- **The PC draws at a pixel scale of 1.** The court's theme resolved at 14 pixels, not the
  M5's 28, so the PC proves the unscaled path and the Mac the scaled one.

**Proved on the PC** (Windows 11, Intel Arc A750, Vulkan SDK 1.4.357.0), from `5cb6998` with
this step's two files overlaid and hash-checked:
- **Suites:**
  - null 3,285/3,304 (19 skipped, Windows-conditional);
  - `test` and `vulkan-test` on Vulkan under validation, synchronization included,
    3,587/3,617 (30 skipped). The glyph pages read back as their shadows, and the frame
    reads within ±3/255 of Metal's;
  - `court-test` and `integration-test` at ReleaseSafe on Vulkan, 280/285 (5 skipped);
  - with Vulkan's pin in place, `test` on Vulkan again, 3,347/3,377 (30 skipped).
- **The install's content matches the Mac's.** 235 of 236 files in `content/` are identical,
  by SHA-256. The one that differs is the `orbiter` mod's native library, a `.dll` on Windows and
  a `.dylib` on the Mac.
- **Windowed, from the relocated install, each run also repeated under validation:**

| Run | Face | Frames | Frame work, median / p95 | Text |
| --- | --- | --- | --- | --- |
| The court, scripted win | `court:fonts.body` from `court:content`, 14 px | 2,428, none skipped | 0.56 / 0.66 ms | 182,583 glyphs, 72 rasterized, one page, none dropped |
| The court, caught | the same | 78, none skipped | 0.55 / 1.75 ms | 11,728 glyphs, none dropped |
| The court, fell | the same | 177, none skipped | 0.57 / 1.28 ms | 26,556 glyphs, none dropped |
| The court with `serif`, scripted win | the same ID from `serif:content` | 2,427, none skipped | 0.56 / 0.61 ms | 182,433 glyphs, 72 rasterized, none dropped |
| The sandbox | `sandbox:fonts.slab`, five sizes | 900 | — | 783,270 glyphs in all, 79 rasterized, one page, none dropped |

  - Every ending's replay matched a fresh simulation, tick for tick.
  - The validation logs hold only the layer's start-up information.
  - The install was unchanged afterwards, and no run wrote preferences.

**Guard broken, failing:** one byte of the Metal reference raised by 4 failed the frame test
on Metal. Restored byte-identical.

**Bar, on the Mac:**
- The null suite ran 3,294 of 3,304 tests (ten skipped) and the Metal suite 3,327 of 3,348
  (21 skipped).
- `zig fmt`, every check and the four headless samples passed, as did `fdt-check`,
  `editor-workflow` and `editor-smoke`.
- `sandbox3d-test` ran 83 of 84 tests, `court-test` 99 of 101 and `integration-test` on Metal
  176 of 184.
- A shader's test changed, so `vulkan-check` ran for Windows and Linux, and passed. No content
  changed, so there was no `dist`.

## Resolution — Step 8: Close M43 (2026-11-19)

- **Contract discrepancies resolved by dated notes:**
  - `render2d.md` §10's variable-width fonts and kerning "in M3" arrived in M43;
  - `ui.md` §7's and ADR-0024's fixed-cell metrics now have the `Measurer` beside them;
  - ADR-0041's version 1 theme now has version 2's `face` beside it;
  - ADR-0084's and `environment.md`'s "M43's glyph pages": the first array consumer, which needed
    no change to the array.
- **ADR-0094 and ADR-0095** are marked implemented, with CLAUDE.md §4.1's rows. §4.3 names M43's
  additions to `ui`, `asset`, `render2d` and `author`, and §9 adds M43.
- **`AGENTS.md`** gains M43's runs and `scripts/m43/windows.ps1`.
- **§14's owners are in their roadmap rows:** M44 (wrapping, alignment, signed-distance
  glyphs), M46 (fallback fonts), M48 (scalable text in the table), M122 (text gamma, stem
  darkening, LCD antialiasing) and M145 (CFF/CFF2, variable and colour fonts, ligatures).
  Hinting stays unplanned, and the page count stays at its default, each with its trigger in §14.
- **Cleaned:** the PC holds no M43 clone, scratch, helper script or scheduled task. The install's
  read-only ACL was removed first, and only exact Foundry paths were deleted. The Mac's session
  scratch is clean too.
- No code changed, so the bar is Step 7's.
