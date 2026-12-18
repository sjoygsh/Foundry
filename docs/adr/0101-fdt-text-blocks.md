# ADR-0101: `.fdt` text blocks

**Status:** Accepted 2026-12-06, when the owner asked to begin; implemented in M46 (2026-12-18, tag `m46`)
**Date:** 2026-11-21

## Context

An `.fdt` string ends at a newline (ADR-0020, `content-schemas.md`). A multi-line message is
`"line one\nline two"` on one line, which a translator cannot read or diff. M46's string tables are
where multi-line text becomes ordinary, so the format needs a multi-line form. It must round-trip
through the editor's source-preserving edits (ADR-0043) and leave `.fpk` alone.

## Decision

1. **A text block** opens with `"""` at the end of a line, and closes with `"""` on a line of its
   own.
2. **The closing delimiter's indentation** is stripped from every line, and the newline before it
   is not part of the value. These are Swift's and Java's rules.
3. **The escapes are a string's,** plus `\` at a line's end, which joins the line to the next.
4. **What is refused:** content after the opening delimiter, a line indented less than the closing
   one, and an unterminated block, each reported where it is.
5. **The emitter** writes a newline-bearing string as a block where it starts a line of its own.
   `splice` writes a value back in the form it was written. `.fpk` is unchanged.

## Consequences

**What gets easy:** multi-line messages read and diff as text, indented with the file.

**What it costs:**
- A second string form in the lexer, parser, emitter, formatter, splice and the external grammar.
- One more rule for authors to learn, but it is a well-known one.

## Alternatives considered

- **Literal newlines inside ordinary quotes.** An unclosed quote would then swallow the rest of the
  file before it was reported. Today's rule, that a newline ends a string, is what makes that error
  local.
- **Concatenation of adjacent strings** (`"a\n" "b"`). It keeps the escapes and the noise, and reads
  no better.
- **A heredoc with a named terminator.** It is more flexible than needed, and its indentation is
  less familiar.

## Revisit if

- Authors routinely need text whose lines start with less indentation than the closing delimiter,
  such as code samples. Then a raw form is its own decision.
