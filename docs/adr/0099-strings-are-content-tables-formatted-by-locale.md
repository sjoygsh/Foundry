# ADR-0099: Strings are content tables, formatted by locale

**Status:** Accepted 2026-12-06, when the owner asked to begin; implemented in M46 (2026-12-18, tag `m46`)
**Date:** 2026-11-21

## Context

The court keeps every word it shows in content already: `court:text.main` and
`court:text.controls`, which a translation overrides (playable3d.md §5.5). That holds one language
at a time. Overriding the record replaces English, so a player cannot choose between two installed
languages. A partial translation shows field names. And counts are assembled in Zig in English
order, so no translation can say "2 z 3 latarni". M46 (`localization.md`) has to let a game ship
several languages, let a mod add one with no code, and let each language count and format numbers
its own way.

CLDR is the shared description of how languages pluralize and write numbers. ICU MessageFormat is
the message syntax translators and their tools know.

## Decision

1. **A message is found by a domain and a key, and lives in a `foundry:string_table`:** one
   domain's messages in one locale. A domain is a content ID that tables of different languages
   share (`court:strings`). It is not a record. One table per domain is its base.
2. **A language is a `foundry:locale` record:**
   - its BCP 47 tag, its own name and an optional parent;
   - CLDR plural and ordinal rules, written in CLDR's syntax and parsed at load;
   - its number symbols and fallback fonts.

   The engine hardcodes no language (I5).
3. **Messages are a subset of ICU MessageFormat:** arguments, `number`, `integer`, `percent`,
   `plural`, `selectordinal`, `select` and ICU quoting. Everything else is refused by name. A
   translation may not use an argument its base lacks.
4. **Lookup falls back:** the exact tag, then its parents, then its language, then the base.
   - **A missing key** is drawn as `⟦domain/key⟧` and counted.
   - **A key found only further down the chain** is counted apart.
5. **A new L2 module, `locale`, on `core` and `data`,** parses, looks up and formats, and never
   allocates when formatting. `author` and `app` are granted it.
6. **Strings are presentation only.** No simulation reads one (I9), so changing language never
   changes a replay, and it applies live.

## Consequences

**What gets easy:**
- Languages sit side by side, so a player chooses one, and a mod adds one by adding records.
- Plurals and numbers follow each language's rules.
- A partial translation degrades to the base, visibly counted.

**What it costs:**
- **Two parsers in the engine,** CLDR's rule syntax and an ICU subset, both small, closed and
  refused by name.
- **Whole-table overrides:** until `@patch` (M103), a mod correcting one string of another
  package's table replaces the whole table.
- **Arguments only from the game:** a layout's `#key` can name only argument-free messages,
  because a layout cannot supply arguments. Counted words stay bindings the game formats.

## Alternatives considered

- **One record per string, per language.** Overrides would be fine-grained without `@patch`. But a
  court has 60 strings, so 60 records per language, and a translator's file becomes hundreds of
  records. A table per domain is how every localization tool exchanges strings, and `@patch` gives
  fine-grained overrides later.
- **Keep one overridable record per screen, as today.** This is the status quo. It cannot hold two
  languages at once, which is the milestone's purpose.
- **gettext's `.po` with English source strings as keys.** Changing an English string changes its
  key, and a string's identity becomes its text, the mistake `ui.md` §3 refuses for widgets.
  Stable keys are the I2-shaped answer.
- **Fluent's syntax.** It is capable and well designed, but fewer translators and tools speak it
  than ICU, and its full grammar is larger than this milestone needs.
- **Hand-coded plural functions per language.** That is game content in engine source (I5), and a
  mod could not add a language.

## Revisit if

- A shipped language needs a message feature outside the subset, such as gender agreement beyond
  `select`, or a nested plural the subset refuses.
- Whole-table overrides make two mods' corrections collide in practice before M103's `@patch`.
- A game needs a string inside simulation, for example a name hashed into a seed. That would test
  decision 6, and it deserves its own record.
