# ADR-0100: Fallback fonts are chosen per glyph

**Status:** Accepted 2026-12-06, when the owner asked to begin; implemented in M46 (2026-12-18, tag `m46`)
**Date:** 2026-11-21

## Context

A theme names one face (ADR-0095), and a codepoint that face lacks draws its `.notdef`. Go Regular
covers Latin, Greek and Cyrillic, so a Georgian translation draws boxes. M46 (`localization.md`
§7) has to draw a language the base font cannot, without each language replacing the theme's font
and changing how its Latin text looks.

## Decision

1. **A face is an ordered chain of fonts:** the theme's face, then the current locale's `fonts`.
2. **Per glyph,** the first font in the chain with a glyph other than `.notdef` draws it. When none
   has one, the first font's `.notdef` is drawn.
3. **A fallback glyph:**
   - is scaled to the same pixel size and set on the first font's baseline;
   - uses the first font's line height and ascent;
   - is never kerned against a neighbour from another font.
4. **Glyphs of every font share the pages,** keyed by their own font as they are today. Measuring
   walks the same chain as drawing (ADR-0095's rule).

## Consequences

**What gets easy:**
- A language brings its own script by naming a font in its locale record, and the theme's Latin
  text is untouched.
- A mixed line, such as a Georgian title with a Latin number, draws.

**What it costs:**
- A glyph from a fallback font may look foreign beside the face, with a different weight or
  x-height. That is a typographic judgement M122 (the look) may answer with matched faces.
- A tall fallback glyph can reach past the first font's line.
- A miss costs one lookup per font in the chain, and a hit in the first font costs nothing more.

## Alternatives considered

- **Replace the face per locale.** Every language would restyle the whole UI, and a mixed line,
  Georgian with a Latin brand name, could not draw.
- **Fallback per string, choosing the font that covers the whole string.** A string mixing scripts
  has no single covering font.
- **Merge fonts at build time into one `.ffnt`.** It would bake one language set into the theme,
  so a mod could not add one, and mixed metrics would be hidden inside one font.

## Revisit if

- Shaping (M145) arrives: a run of glyphs must then come from one font. The choice moves from per
  glyph to per script run, and this record is superseded.
- An owner judges a fallback glyph's mismatch with the face unacceptable in a shipped language.
