# ADR-0094: Fonts are compiled outlines that Foundry rasterizes itself

**Status:** Accepted 2026-11-18, when the owner requested M43 Step 1; implemented in M43 (2026-11-19)
**Date:** 2026-11-18
**Informed by:** ADR-0006, ADR-0016, ADR-0018, ADR-0021, ADR-0065, ADR-0086, `docs/design/text.md` §3–§5

## Context

Foundry's only text is a fixed grid of bitmap cells (M2). M43 brings scalable fonts. Fonts
arrive as TrueType or OpenType files: containers of interlinked tables, composite glyphs,
two kerning formats and hinting bytecode. A mod's font is untrusted. The usual answers are
FreeType (FreeType licence or GPL-2, a large C library) or stb_truetype (public domain, a
single header that trusts its input). Where the parsing happens, and whose code does it,
constrains every later text milestone (M44, M46, M145).

## Decision

- **A font is content.** A `.ttf` in a package compiles to a `foundry:font` whose ID its path
  derives (ADR-0021), overridable like any asset.
- **`author` compiles it into `.ffnt`,** Foundry's own versioned format: sorted codepoint map,
  per-glyph metrics and boxes, flattened outlines (composites resolved at compile), vertical
  metrics, and one sorted kerning pair table built from `kern` format 0 and `GPOS` pair
  adjustment. The runtime reads only `.ffnt`, validated in one linear pass.
- **Foundry parses and rasterizes in its own Zig code, in `asset`.** The rasterizer is exact
  signed-area coverage with non-zero winding. stb_truetype 1.26 is built by `zig cc` in scratch
  by a developer script as a reference for tests, and never by the build.
- **TrueType (`glyf`) outlines only.** CFF and CFF2 are refused by name, and belong to M145
  with variable and colour fonts and shaping.
- **No hinting.** Glyph origins and the baseline snap to whole pixels; outlines are otherwise
  drawn as designed, with grayscale coverage.

## Consequences

- The runtime's untrusted surface is a flat format with checked offsets, not an sfnt.
- A game ships only the data it draws; hinting bytecode, names and unused tables are dropped.
- Small sizes on low-DPI displays look softer than hinted text would.
- An `.otf` with PostScript outlines cannot be used until M145; its author must convert it.
- Foundry owns a parser and rasterizer (roughly 1,500 lines) and their tests.

## Alternatives

- **FreeType.** Rejected: a large C dependency for what one pure function and a compiler pass
  do, and its dual licence's permissive half (the FTL) asks for a documentation credit that the
  generated attribution would have to carry; its hinting is the one thing it adds that this
  ADR declines.
- **stb_truetype in the build.** Rejected: it trusts its input by design, so a mod's font would
  reach the runtime unvalidated, and it parses the sfnt at runtime, which the compile removes.
- **Ship the `.ttf` and parse at load.** Rejected for the same untrusted-input reason, and
  because a shipped build would carry tables it never reads.
- **Signed-distance fonts baked at compile.** Rejected as the only path: they blur at small UI
  sizes and are their own milestone's (M44), beside coverage rather than instead of it.

## Revisit if

- A shipped game's text at 9–12 pixels on a 96-DPI display is judged unreadable by its owner
  against the same font hinted (then: a hinting interpreter, by its own ADR);
- Foundry's coverage cannot be held within 4/255 of stb_truetype's on the corpus;
- a game needs a CFF font before M145.
