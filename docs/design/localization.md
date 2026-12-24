# Design: M46 — Localization: string tables, plural rules, locale selection, fallback fonts and multi-line strings

**Status:** Accepted 2026-12-06, §13 as written (the owner: "begin adr for next step"). **Complete 2026-12-18 (tag `m46`).** All nine steps are done.
**Date:** 2026-11-21
**Baseline:** `6b845bc`. M0–M44 are complete (tag `m44`). M45 is open, but only for items the
owner holds: its Step 10 Linux runs and its headphone unplug. Its Step 11 records are done, and
nothing here depends on what is held. This milestone touches no module M45's held runs would change.
**Decisions:**
- **Constraining it:**
  - ADR-0006, ADR-0020 and ADR-0021 (content and its format);
  - ADR-0027 (mods are content packages) and ADR-0031 (preferences);
  - ADR-0094 and ADR-0095 (fonts are Foundry's, glyphs in pages);
  - ADR-0096 (layouts are content);
  - ADR-0013 and I9 (determinism).
- **Accepted 2026-12-06** (proposed 2026-11-21):
  - [ADR-0099](../adr/0099-strings-are-content-tables-formatted-by-locale.md): a string is a
    message in a `foundry:string_table`, found by a domain and a key, and formatted for a locale
    whose plural rules and number symbols are a `foundry:locale` record. A new L2 module,
    `locale`, does both. Strings are presentation, never simulation.
  - [ADR-0100](../adr/0100-fallback-fonts-are-chosen-per-glyph.md): a glyph the face lacks is
    drawn from the first font in an ordered chain that has it. The chain is the theme's face,
    then the locale's fonts. Glyphs of every font share the pages, and nothing is kerned across
    fonts.
  - [ADR-0101](../adr/0101-fdt-text-blocks.md): `.fdt` gains text blocks, `"""` on lines of
    their own, indentation stripped to the closing delimiter's.

## 1. Purpose and boundary

The roadmap's row is the contract:

> M46 | Localization | String tables as content, plural rules and locale selection; also
> multi-line strings in `.fdt`; also fallback fonts, for a locale the base font cannot draw
> (M43); also string tables in layouts, a third form of a layout's `text` (M44)

**What exists to localize.** The court already keeps every word it shows in content: two
records, `court:text.main` and `court:text.controls`. Its screens bind them by name (`@play`),
and "a translation overrides this one record". That was the right first step, and this
milestone finishes it.
- **One language at a time:** overriding the record *replaces* English. Two languages cannot be
  installed at once, and a player cannot choose between them.
- **No plurals or formatting:** the HUD's `"{d} / {d}  {s}"` is assembled in Zig, in English
  order, so no translation can say "2 z 3 latarni" ("2 of 3 beacons").
- **Partial translations break:** a translation that leaves a field out shows the field's name.
- **Unreachable scripts:** a language whose script Go Regular cannot draw shows boxes.

**The runnable result:**
- **Three languages, chosen live:** the court plays in English, in Polish, and in Georgian. A
  player picks among them from Options, and the change takes effect at once, with no restart.
- **Every word is a message in a string table:** the screens name messages by key, and the HUD
  formats its counts with each language's plural rules.
- **A language with no code:** Georgian arrives as a content-only mod, `kartuli`. It adds a
  `foundry:locale` record, a partial string table and a fallback font. Its missing strings fall
  back to English, and they are counted.
- **A test language:** a generated pseudo-locale draws every string accented and a third longer,
  so a layout that cannot take a longer language shows it.
- **Multi-line strings:** they are written in `.fdt` as text blocks, and round-trip through the
  editor's source-preserving edits.

**The exit:**
- the court's scripted play passes in each of the four locales, with nothing missing in English
  and Polish, and `kartuli`'s missing keys counted and drawn in English;
- the Georgian frame is pinned on Metal and Vulkan;
- plural selection matches CLDR's examples for every shipped locale;
- the owner has played it in Polish.

**In:**
- the two records (`foundry:locale`, `foundry:string_table`);
- the `locale` module: plural rules, messages, formatting, lookup chains and the pseudo-locale;
- the OS's preferred locales, and a locale preference;
- fallback fonts per glyph;
- `foundry:ui_layout` v2's `#key` text and its table;
- `.fdt` text blocks;
- the court and `kartuli`.

**Not in, each with its owner (rule 17):**
- **Bidirectional text, shaping, and breaking lines without spaces (CJK, Thai):** M145. Georgian
  is chosen *because* it needs none of them.
- **`@patch` to change one string of someone else's table:** M103, which owns `@patch`. Until then
  a table is replaced whole (§3.4).
- **String tables through the public ABI, and in Lua:** M48 (v9) and M49. *(Done in M49, 2026-12-25: [`lua-3d.md`](lua-3d.md).)*
- **The editor's own words in tables:** M114, the UI editor, which rebuilds the editor's screens.
  Its words stay in `foundry:editor` records until then, overridable as records are today.
- **Date, time and currency formatting:** M147, beside storefront integration. It is the first
  place a game shows a price or a timestamp to a player.
- **Speech, subtitles timing and audio per language:** M146.

## 2. What exists

- **`data`**, the format, at L1:
  - `lexer.zig`'s `string` ends a string at a newline and reports it unterminated;
  - `parser.zig`'s `stringValue` decodes a closed escape set (`\" \\ \n \r \t \u{…}`);
  - `emit.zig` writes strings back with exactly those escapes;
  - `format.zig` formats a file, and `splice.zig` replaces one construct's bytes (ADR-0043);
  - `fdt.tmLanguage.json` is the external editor's grammar.

  A multi-line string today is `"a\nb"`, one line long.
- **The court's words:**
  - `samples/court/text.zig` reads `court:text.main`, and `text.zig`'s `Text` defaults each
    field to its own name;
  - `input.fdt`'s `court:text.controls` holds the controls' words;
  - `hud.zig` formats `progress`, `volume_value` and the rest in Zig and binds them to the
    screens (`hud.Words`);
  - `layouts.fdt`'s five layouts bind words only by `@name`.
- **Layouts:** `asset/ui_layout.zig` (v1) is the record, and `app/ui_layout.zig` resolves it
  into `ui.Layout`, again per content generation (`UiLayoutHeld`). A node's `text` is a literal
  or `@binding`, and `@@` escapes an `@`. `game-ui.md` §9.4 reserved a third form for this
  milestone.
- **Fonts:**
  - `asset/font.zig`'s `Font.glyphFor` returns 0 (`.notdef`) for a codepoint the font lacks;
  - `render2d/text.zig`'s `FaceLayout` walks one font;
  - the glyph pages (`render2d/glyphs.zig`) key a glyph by `FontRef.id`, its pixel size and its
    kind, so glyphs from two fonts already live side by side;
  - `app/ui_draw.zig`'s `Face` measures and draws one font.
- **Preferences:** `app.settings` (ADR-0031) holds bounded per-game preference files. The court's
  `court:preferences` is v3.
- **The platform:** `platform` has no locale query. SDL3 has `SDL_GetPreferredLocales`.
- **Mods:** a content-only mod is a package (ADR-0027) whose records override by ID in load order.
  The court mounts `FOUNDRY_COURT_PACKAGES` after its own.

## 3. Strings as content (`locale`, ADR-0099)

### 3.1 The module

**`locale`, at L2, depends on `core` and `data`.** It reads records from the merged store, so it
sits beside `input`, which does the same, and below `app`. It holds:
- **the parsing:** plural rules (§4) and messages (§5);
- **the arithmetic:** plural operands and number formatting;
- **the lookup:** tables, chains and fallbacks (§3.3);
- **the pseudo-locale** (§6.3).

It draws nothing, reads no device and keeps no clock. `author` is granted it, to refuse a bad
message or rule at its line, as it refuses a bad layout. `app` is granted it, to hold the
resolved strings.

**Presentation only (I9).** No simulation reads a string. A tick that branched on a translated
string would make the game play differently in Polish. The court's game state never sees one, and
the module's documentation says so. Changing language therefore never touches a replay.

### 3.2 The records

**`foundry:locale`** is one language as data:
- **`tag`:** a BCP 47 tag, `en`, `pl`, `ka`, `pt-BR`. Its subtags are checked for shape, not
  against a registry.
- **`name`:** the language's name in itself, `Polski`, for a menu.
- **`plural` and `ordinal`:** CLDR plural rules for cardinals and ordinals, as lists of
  `{ category "one" rule "i = 1 and v = 0" }`. `other` is implicit and always last.
- **`decimal`, `group` and `group_size`:** the number symbols, `","`, `" "` (U+00A0) and 3 for
  Polish.
- **`fonts`:** zero or more `foundry:font` IDs, appended to a theme's face as fallbacks (§7).
- **`parent`:** optional, the tag this locale falls back to before the base (`pt-BR` → `pt`).

`content/core` ships the locales the samples use, `en` and `pl`, written from CLDR's data. CLDR's
data is under the Unicode License v3, which is permissive. Its entry in `THIRD_PARTY_LICENSES`
lands with the first record copied from it (CLAUDE.md §7). A mod adds a language with a record
of its own, as `kartuli` does.

**`foundry:string_table`** is one domain's messages in one locale:
- **`domain`:** a content ID naming the set of keys, `court:strings`. It is not a record: a domain
  is just the name that tables of different languages share.
- **`locale`:** the tag.
- **`messages`:** a list of `{ key "menu.play" text "Graj" }`. Keys are dotted lowercase names
  (`[a-z0-9_.]`), unique within the table.
- **`base`:** true on the one table per domain that every other language falls back to. Its
  locale is the domain's base.

A table's own ID is ordinary (`court:strings.pl`). The ID is what a mod overrides (§3.4), and the
`domain` and `locale` are what lookup uses. Two tables claiming the same domain and locale are
refused by name at load, and the first in load order is kept, so a domain never silently has two
Polish tables.

### 3.3 Lookup and fallback

The host chooses a locale, and `locale.Chain.negotiate` builds its fallback chain from the
installed `foundry:locale` records:
1. **the exact tag** (`pt-BR`), then each `parent`;
2. **the language alone** (`pt`), when installed;
3. **the domain's base table.**

The chain is computed once per content generation and choice, not per lookup.

**`Strings.find(domain, key)`** walks the chain's tables for that domain. A key the base lacks too
is **missing**:
- it is drawn as `⟦domain/key⟧`, legible and obviously not a string;
- it is counted in `Strings.report()`, by domain;
- a scripted run fails on any.

A key found only further down the chain is **fallen back**. It is counted separately, so
`kartuli`'s untranslated keys are visible but not an error.

**The OS's preference.** `platform.preferredLocales(buf)` returns the user's languages in order
(SDL3's `SDL_GetPreferredLocales`; the null backend's are scripted). A game's locale preference
(§3.5) overrides them. With neither, the first installed match in the OS's list wins, and then
the base.

### 3.4 Mods, and the replace rule

Records override whole, by ID (ADR-0006). A table is one record, so:
- **A new language:** a mod adds `kartuli:strings.court_ka` with domain `court:strings` and locale
  `ka`. Nothing is replaced, and English and Polish stay.
- **A correction:** a mod that fixes one Polish string overrides `court:strings.pl`, and must
  carry every other Polish string with it. That is the cost of having no `@patch` (M103). It is
  recorded as M103's trigger, with this as its example.
- **A domain of its own:** a mod's own screens use their own domain, `kartuli:strings`, with its
  own base.

### 3.5 Choosing a locale

**The preference.** `app` holds a `locale` value, a tag or empty for "the system's".
- **The court** keeps it in `court:preferences` v4, beside the audio output, validated as a tag
  and bounded.
- **A tag no longer installed** (its mod removed) is kept in the file, but not used: negotiation
  skips it with one warning. Reinstalling the mod brings it back.

**Live.** Choosing a language rebuilds the chain and bumps `app`'s string generation. Everything
that resolved words resolves them again on the next frame: layouts (§8), and the court's HUD
words. No restart, and no reload of content.

## 4. Plural rules (`locale`)

**CLDR's rules, parsed, not hand-coded.** A plural rule is CLDR's syntax: the operands `n i v w f t
e`, `=` and `!=`, `mod` (`%`), ranges and lists (`2..4, 22..24`), `and` binding tighter than `or`.
`locale.plural.parse` turns one into a small expression tree. It refuses, by name:
- an unknown operand;
- a malformed range;
- `within`, which CLDR dropped;
- a category not among `zero one two few many other`.

`select(rules, operands)` evaluates the rules in order and returns the first category that holds,
or `other`. `author` refuses a bad rule at its line.

**Operands from a number and its formatting.** `i`, `v`, `f`, `t` and `w` depend on the visible
fraction digits, as CLDR defines them, so "1" and "1.0" can select differently. Operands are
computed from the number as formatted (§5.2), never from a float's binary value. `e` (the compact
exponent) is always 0, because compact notation is not formatted here (M147).

**Proof by CLDR's own examples.** CLDR publishes sample numbers for each category of each locale
(`@integer 2~4, 22~24, …`). Each shipped locale record carries them as an optional `samples`
field, and a test selects every sample and checks its category:
- `en`: one, other;
- `pl`: one, few, many, other;
- `ka` (in `kartuli`): one, other.

## 5. Messages (`locale`)

### 5.1 The syntax: a subset of ICU MessageFormat

A message is text with arguments. The syntax is ICU MessageFormat's, a subset, because
translators and their tools already know it:
- **an argument:** `{name}`;
- **a number:** `{name, number}`, `{name, integer}` or `{name, percent}`;
- **a plural:** `{name, plural, =0 {…} one {…} few {…} other {…}}`, where `#` inside is the
  number, formatted;
- **an ordinal:** `{name, selectordinal, …}`;
- **a select:** `{name, select, a {…} b {…} other {…}}`;
- **quoting:** `'{'` writes a literal brace, and `''` an apostrophe, as ICU has it.

**What is refused, by name:**
- an argument type outside the five above, including ICU's skeletons, dates, times and
  `spellout`;
- a plural without `other`;
- a select without `other`;
- unbalanced braces.

`author` refuses each at its line, and `locale` refuses again at load, a table keeping its other
messages.

**Checked against the base.** A translation's message must use the same argument names as the
base's. An argument the base does not have is refused at load, because the game would never
supply it. An argument the translation omits is allowed, since a language may leave a number
unsaid.

### 5.2 Formatting

`Strings.format(writer, domain, key, args)` looks the message up (§3.3) and writes it.
- **The arguments** are `locale.Arg`s, a name and a value: an integer, a float, or a string.
- **Numbers** use the locale's symbols:
  - `number` writes up to three fraction digits, trimmed;
  - `integer` rounds half to even;
  - `percent` multiplies by 100.
- **No allocation:** the writer is the caller's, so the HUD formats into a frame arena.
- **A missing or mistyped argument** writes `⟦name⟧` and is counted, as a missing key is.

**The budget.** The court's words are 60 messages, re-formatted when a value changes and at most
once a frame. Formatting the HUD's three counted lines is at most **20 µs p95** on the M5, read
paced, as every budget is.

## 6. The court's languages

### 6.1 Tables

`court:text.main` and `court:text.controls` become two tables in domain `court:strings`:
- `court:strings.en`, the base;
- `court:strings.pl`.

Keys group by screen: `title.play`, `pause.restart`, `hud.beacons`, `options.volume`. The old
`court:text` and `court:controls_text` schemas go. A translation of them would have been an
override, which nothing outside the repository has written.

### 6.2 What the court formats

- **`hud.beacons`:** in English, `{lit, plural, one {# of {total} beacon lit} other {# of {total}
  beacons lit}}`. Polish selects `one`, `few` or `many` by `lit`.
- **The volumes and the sensitivity** become `{value, percent}` and `{value, number}`. Polish
  writes `1,5`.
- **The controls' sequences, conflicts and the end screens' details** are messages with
  arguments in place of Zig's `allocPrint`.

**The Options screen gains a Language dropdown.** Its rows are the installed locales' `name`s
plus "System", and choosing one applies at once (§3.5).

### 6.3 The pseudo-locale

`qps-ploc` is generated, never a table. Every message of the base passes through a fixed
transform:
- letters are accented (`a` → `å`, and so on through Latin-1 and Latin Extended-A, which Go draws);
- each message is wrapped in `[` and `]`;
- each word is padded about 30% longer;
- arguments and plural syntax are kept untouched.

The court offers it under `FOUNDRY_COURT_LOCALE=qps-ploc`, never in its menu. Its scripted play
must pass with every layout's text inside its box. It is the cheapest proof that a longer language
fits, and the brackets show where a string was cut.

### 6.4 `kartuli`, a language by content alone

`samples/court/testdata/mods/kartuli/` holds:
- a `foundry:locale` for `ka`, with CLDR's Georgian rules (one and other);
- a `foundry:string_table` translating the title screen, the pause screen and the HUD;
- a `foundry:font`, DejaVu Sans, which draws Georgian, named in the locale's `fonts`.

The rest falls back to English and is counted, not failed (§3.3). Georgian is written with spaces
and needs no shaping and no right-to-left, so everything here holds without M145. DejaVu's
licence (the Bitstream Vera licence and public-domain changes) is permissive, and its entry
lands with the font.

## 7. Fallback fonts (`render2d`, `app`, ADR-0100)

**Per glyph, in a chain.** A face becomes an ordered list of fonts:
- the theme's face first;
- then the current locale's `fonts`, in order.

`FaceLayout` asks each font in turn for a codepoint, and the first with a glyph other than
`.notdef` draws it. When none has one, the first font's `.notdef` is drawn, as today.

**What a glyph from a fallback font is:**
- **scaled** to the same pixel size, and placed on the first font's baseline;
- **not kerned** against its neighbours: kerning pairs are within one font, and a pair across two
  fonts has no source;
- **its own page entry,** keyed by its own font, as the pages already key one. Nothing in the page
  cache changes.

`FacePlacement` gains the font's index in the chain, and the walker and the pages use it. The line
height and the ascent stay the first font's, so a line of mixed scripts does not jump. A tall
fallback glyph may reach past the line, which is what every engine does without shaping.

**Measuring is the same walk** (ADR-0095's rule): `measureFace` takes the chain, so the kernel and
the walker still cannot disagree. `app.UiFace` gains `fallbacks`, a short slice, borrowed and
rebuilt when the locale changes.

**The budget.** A chain only costs when the first font misses. An all-Latin string in a two-font
chain measures within 5% of one font.

## 8. Layouts with string keys (`asset`, `app`)

**`foundry:ui_layout` v2:**
- **`strings`:** an optional field naming a domain;
- **`text "#key"`:** the message `key` in that domain, for the current locale;
- **`##`:** escapes a literal `#`, as `@@` escapes an `@`.

A v1 layout is unchanged, and a `#` in its text is still literal. That is why this is a version,
not an addition (I8).

**Resolved by `app`, not `ui`.** `app.resolveUiLayout` replaces each `#key` with the formatted
message when it builds the `ui.Layout`, so `ui.Screen` still sees literals and bindings and
nothing else. `UiLayoutHeld` resolves again on a new content generation *or* a new string
generation (§3.5). A key with arguments cannot be resolved without them, so a layout names only
argument-free messages, and `author` refuses `#key` on a message with arguments. Words with
values stay `@bindings` the game formats (§6.2).

**Missing keys count in the layout's report** beside missing bindings, so the scripted play's
existing check covers them.

## 9. Multi-line strings in `.fdt` (`data`, ADR-0101)

**A text block:**

```
foundry:string_table court:strings.en {
    messages [
        { key "title.goal_detail" text """
            Walk through the gate to leave.
            Keep clear of the warden, and of the gap.
            """ }
    ]
}
```

**The rules** are Swift's and Java's, which are the most widely known:
- the opening `"""` ends its line;
- the closing `"""` stands on a line of its own, and its indentation is stripped from every
  line;
- the newline before the closing delimiter is not part of the value;
- the escapes are the string's, plus `\` at a line's end, which joins it to the next.

**What is refused:**
- content on the opening line;
- a line indented less than the closing delimiter;
- an unterminated block, reported where it opened, as a string is.

**Through every tool:**
- **`lexer` and `parser`** read a block as a string, and nothing past them sees a difference.
- **`emit`** writes a string containing a newline as a block, when it starts a line of its own,
  and as an escaped string otherwise.
- **`format`** keeps a block a block.
- **`splice`** writes a string value back in the form it was written, so an editor edit of
  one line of a block stays a block (ADR-0043).
- **`fdt.tmLanguage.json`** colours it.

`.fpk` is unchanged, because a string is bytes either way.

## 10. The public ABI

**Nothing in this milestone.** Looking up and formatting strings through the table, and a mod
choosing its own locale chain, are M48's v9. Lua's bindings are M49's. A content-only mod already
gets everything here through content: its tables, its locales and its fonts.

## 11. Platforms and verification

### 11.1 Platform assessment

- **macOS/Metal:** everything first, including the court's three languages and the pseudo-locale.
  `SDL_GetPreferredLocales` reads the system's language list.
- **Windows/Vulkan (the PC):** the Georgian fallback frame pinned within 3/255 of Metal's, and the
  court's scripted plays in each locale, windowed from a relocated read-only install under
  validation. Windows' preferred-locale list is read and logged, never asserted, since it is the
  owner's.
- **Linux:** nothing here is Linux-specific. SDL reads `LANG`, and that path is exercised by the
  null backend's scripted list. No Linux run (3d.md §10.2's trigger is not met), and M45's held
  Linux runs are not taken here.

### 11.2 Verification

**Tests:**
- **Plural rules:** CLDR's samples for `en`, `pl` and `ka` select their categories. Each refusal
  of §4 is named.
- **Messages:** each form of §5.1 formats; each refusal is named, with its line in `fpack`; and a
  translation's foreign argument is refused at load.
- **Lookup:** exact, parent, language and base fallbacks. Missing and fallen-back keys are counted
  apart, and two tables for one domain and locale are refused.
- **Numbers:** Polish `1,5` and `1 000`, English `1,000.5`, percent, and half-even rounding.
- **Text blocks:** the rules and refusals of §9; a parse, emit and parse round trip; a splice of
  one line keeping its block; and `fdt-check` over the samples.
- **Fallback fonts:**
  - a mixed Latin and Georgian line measures as it draws;
  - the right glyphs come from the fallback;
  - no pair is kerned across fonts;
  - a frame is pinned on Metal and Vulkan, within 3/255 of Metal's on Vulkan.
- **Layouts v2:** `#key`, `##`, v1's literal `#`, a missing key in the report, and the refusal of
  a key with arguments.
- **The court:** the `menus` script in `en`, `pl`, `ka` (with `kartuli`) and `qps-ploc`:
  - every layout 0 missing;
  - `ka` reports its fallen-back keys;
  - the replay matches in each;
  - a scripted language switch mid-run re-resolves every screen on the next frame.

**Budgets (ReleaseSafe, paced):**
- the HUD's formatted lines, 20 µs p95 on the M5;
- an all-Latin measure through a two-font chain, within 5% of one font.

**Guards:** each new refusal, and the fallback's per-glyph choice, broken once and seen to fail.

## 12. Implementation order — nine steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit. There
is no automatic chaining.

### Step 1 — `data`: text blocks
§9: the lexer, parser, emitter, formatter, splice and grammar, with their refusals and round
trips.

**Exit:** a text block parses, emits, formats and splices back as a block, and every refusal of §9
is named at its line.

### Step 2 — `locale`: the module, `foundry:locale` and plural rules
§3.1, §3.2's locale record and §4: the module in the build graph, the rule parser and evaluator,
operands, and `en` and `pl` in `content/core` with CLDR's samples and licence entry.

**Exit:** every CLDR sample of `en` and `pl` selects its category, and each refusal of §4 is named.

### Step 3 — `locale`: string tables, messages and formatting
§3.2's table, §3.3, §5 and §6.3: tables, the chain, the ICU subset, numbers, the pseudo-locale,
the report, and `author`'s refusals at their line.

**Exit:** §11.2's message, lookup and number tests pass, and `fpack` refuses a malformed message at
its line.

### Step 4 — `platform`, `app`: the preferred locales and the live choice
§3.3's OS list and §3.5: `platform.preferredLocales`, `app`'s locale value, negotiation, held
strings per content and string generation.

**Exit:** a chosen, removed or system locale resolves as §3.5 says, and a change takes effect on
the next frame with no reload.

### Step 5 — `render2d`, `app`: fallback fonts
§7: the chain in `FaceLayout`, `measureFace` and the walker, `UiFace.fallbacks`, and the Metal
frame.

**Exit:** a mixed line measures as it draws, takes Georgian from the fallback, kerns nothing across
fonts, and its frame is pinned on Metal.

### Step 6 — `asset`, `app`: layouts v2
§8: `strings`, `#key` and `##`, resolution in `app`, re-resolution on a string generation, and the
report.

**Exit:** a v2 layout draws its keys in the current locale, a v1 layout is unchanged, and a missing
key fails a scripted run.

### Step 7 — the court and `kartuli`, on Metal
§6: the tables, the HUD's messages, the Language dropdown, preferences v4, the pseudo-locale run,
`kartuli` with DejaVu, and the scripted plays in four locales. The owner plays it in Polish.

**Exit:** §11.2's court runs pass on Metal within the budgets, and the owner has played it in
Polish.

### Step 8 — Windows/Vulkan
On the PC: the Georgian frame within 3/255 of Metal's and pinned, the bar under validation, and
the court's four locales windowed from a relocated read-only install, `scripts/m46/` in M44's
shape.

**Exit:** the Vulkan frame is within tolerance and pinned, and every windowed run is clean under
validation.

### Step 9 — Close M46
Resolve every discrepancy in the documents this changes, each by a dated note:
- **`content-schemas.md`:** the string's grammar and text blocks;
- **ADR-0020:** text blocks;
- **`game-ui.md` §9.4:** the third form, answered;
- **`text.md` §14:** fallback fonts, answered;
- **`playable3d.md` §5.5:** the court's words.

Then:
- **Records:** move ADR-0099 to ADR-0101 to Accepted and into `CLAUDE.md` §4.1. Add `locale` to
  §4.3, with `author`'s and `app`'s grants, and §9's row.
- **The roadmap:** M48, M49, M103, M114, M145, M146 and M147 gain their items from §1.
- **Indexes and state:** `AGENTS.md`'s runs, the design index and `PROJECT_STATE.md`.
- **Cleanup and tag:** clean the PC and the Mac's scratch, and tag `m46`. Push when asked.

**Exit:** every document names M46 complete, and nothing names a contract the code does not have.

## 13. Decisions acceptance fixes

Each is recommended as written.

| # | Choice | Where |
| --- | --- | --- |
| 1 | A new L2 module `locale` on `core` and `data`; `author` and `app` are granted it | §3.1 |
| 2 | Strings are presentation only: no simulation reads one, so a language never changes a replay | §3.1 |
| 3 | `foundry:locale` carries a language's tag, name, CLDR plural and ordinal rules, number symbols, fallback fonts and parent | §3.2 |
| 4 | `foundry:string_table` is one domain's messages in one locale, the domain a content ID and keys dotted names; one base table per domain | §3.2 |
| 5 | Two tables for one domain and locale are refused by name, the first kept | §3.2 |
| 6 | Lookup falls back exact tag → parents → language → base; missing keys draw `⟦domain/key⟧` and fail a scripted run, fallen-back keys are counted only | §3.3 |
| 7 | Until M103's `@patch`, a table is replaced whole; a new language is a new table and replaces nothing | §3.4 |
| 8 | The locale is a preference (empty for the system's) applied live, a missing tag kept but skipped | §3.5 |
| 9 | Plural rules are CLDR's syntax parsed at load, never hand-coded per language; CLDR data under the Unicode License v3 gets its `THIRD_PARTY_LICENSES` entry | §4, §3.2 |
| 10 | Plural operands come from the number as formatted, so "1" and "1.0" may differ | §4 |
| 11 | Messages are an ICU MessageFormat subset: arguments, number, integer, percent, plural, selectordinal, select and ICU quoting; everything else refused by name | §5.1 |
| 12 | A translation may not use an argument its base lacks | §5.1 |
| 13 | Formatting writes into the caller's writer and never allocates; the HUD's lines at most 20 µs p95 on the M5 | §5.2 |
| 14 | The court's two text records become `court:strings` tables in `en` and `pl`, and their old schemas go | §6.1 |
| 15 | A generated pseudo-locale, `qps-ploc`, accented, bracketed and 30% longer, by environment only | §6.3 |
| 16 | `kartuli`, a content-only Georgian mod with a partial table and DejaVu Sans, chosen because Georgian needs no shaping, bidi or space-less breaking | §6.4 |
| 17 | DejaVu Sans (the Bitstream Vera licence, public-domain changes) is admitted as permissive | §6.4 |
| 18 | Fallback is per glyph through the face, then the locale's fonts; the first font's metrics; no kerning across fonts; the pages unchanged | §7 |
| 19 | `foundry:ui_layout` v2 adds `strings` and `#key` (`##` escapes), resolved by `app` into literals; a v1 layout is unchanged; a layout names only argument-free messages | §8 |
| 20 | `.fdt` text blocks with Swift's and Java's rules; the emitter writes a newline-bearing string as a block where it can; `.fpk` unchanged | §9 |
| 21 | Nothing in the public ABI: strings through the table are M48's (v9), Lua's M49's | §10 |
| 22 | The editor's words move to tables in M114, date, time and currency formatting are M147's, and speech is M146's | §1 |
| 23 | Windows/Vulkan on the PC for the fallback frame and the court's locales; no Linux run | §11.1 |

Nothing blocks Step 1 once these are accepted.

## Resolution — Step 1, text blocks (2026-12-06)

**Accepted.** The owner's "begin adr for next step", after M45's close, accepted §13 as written,
and ADR-0099 to ADR-0101 with it.

**What was built,** in `data` alone:
- **`text_block.zig`**, new: a block's extent for the lexer, and its layout stripped for the
  parser, still escaped, so both kinds of string decode their escapes in one place.
- **The lexer** reads a well-formed block as one `string` token, so nothing past the parser sees
  a difference. Two new tokens carry the refusals: `malformed_text_block` (text after the
  opening `"""`, running to that line's end) and `unterminated_text_block`.
- **The parser** names each refusal at its line: "must end its line", "indented less than its
  closing", "unterminated text block" (at the opening), and a bad escape as a string's.
- **The formatter** moves a block whole, its closing delimiter one level inside the line that
  opened it, its lines kept relative to it and its blank lines kept, since they are part of the
  value. The rest of the closing line is ordinary text, and may open another block. Its own
  check compares a block by its value, so a moved block is not a changed token.
- **The emitter** writes a string with a line break as a block where it ends a line of its own:
  a record's field, a field or element of a block laid out over lines, or where a caller says
  so (`Context.own_line`). Elsewhere it stays quoted. `Context.strings` can force either form.
  Inside a block it escapes what the layout would eat: a line's trailing space or tab, a `"`
  that would begin a delimiter, every tab and carriage return, and control bytes.
- **`splice`** writes a replaced string in the form it was written, so an edited block stays a
  block and a quoted string stays quoted. A new field on a line of its own takes a block.
- **`fdt.tmLanguage.json`** colours a block as `string.quoted.triple.fdt`.

**One rule the design left open, settled:** a line's trailing spaces and tabs are not part of
the value, as in Java, so no editor or formatter that trims them can change a string; `\u{20}`
keeps one. A line of nothing but blanks is an empty line, whatever its indentation.

**Documents:** `content-schemas.md` §4.3 specifies blocks and closes its first open question;
`docs/modding/content-mods.md`'s type table names them.

**Bar:** null 3,426/3,436 (ten skips), Metal 3,459/3,480 (21 skips; eleven new tests); `zig fmt`, all four `check` variants, both Vulkan cross-checks, `fdt-check`, the four samples' headless runs, `court-test` 104/106, `integration-test` 180/188 on Metal, `editor-workflow` and `editor-smoke` all pass.

## Resolution — Step 2, the `locale` module and plural rules (2026-12-17)

**What was built:**
- **`locale`, at L2 on `core` and `data`**, in the build graph with its own `locale-test`.
  `author` and `app` are granted it. `author` registers `foundry:locale`, lists its spelling for
  the editor, and refuses a bad record at its line. `app` registers it before package zero
  loads. Nothing in `app` reads a locale yet; that is Step 4.
- **`plural.zig`:**
  - CLDR's rule syntax, parsed into a fixed-size `Rule`, with no allocation. The bounds are
    256 bytes, 16 relations and 32 ranges; Polish `many`, the longest shipped rule, has seven
    relations.
  - `Rules.select`, first match in the record's order, then `other`.
  - `Operands`, read from decimal text as written: "1" and "1.0" select differently in English.
  - `Samples`, which walks CLDR's sample lists. A range steps in its last digit, and a range
    is capped at 1,000 numbers.
- **`tag.zig`:** BCP 47 shape only. A language subtag of 2–3 or 5–8 letters, then subtags of
  1–8 letters or digits, at most 35 bytes. Comparison ignores case.
- **`schemas.zig`:** `foundry:locale` v1, decoded with every refusal named, and its place given
  for a rule or a sample.
- **`content/core/locales.fdt`:** `en` and `pl` from CLDR 49 (2026-10-22). Each carries CLDR's
  samples for every cardinal and ordinal category.
- **`THIRD_PARTY_LICENSES/unicode-cldr.md`:** the Unicode License v3, verbatim from
  unicode.org.
- **`engine/tests/locale_content.zig`:** compiles the shipped file from source. It checks that
  exactly `en` and `pl` ship, that each has exactly its CLDR categories, and that each category
  has samples.

**Where the design was sharpened:**
- **Samples are checked wherever a locale is decoded,** not only by a test. `fpack` refuses a
  record whose own examples select a different category (`SampleDisagrees`, naming the number
  and what it selected). So a rule copied wrongly from CLDR is refused at its line, and
  `kartuli`'s Georgian record will be held to the same check.
- **The `samples` shape:** a record-level list of
  `{ ordinal category integers decimals }`, because `other` is implicit and has no rule entry to
  carry its samples. An `integers` list may hold no fraction, and a `decimals` list must.
- **`group_min` is added** (CLDR's `minimumGroupingDigits`, 1 to 4, default 1). Polish is 2
  (checked in CLDR 49's `pl.xml`), so Polish writes 1000 whole and 10 000 grouped. §11.2's
  "Polish `1 000`" was wrong, and Step 3's number tests use `1000` and `10 000`. The separator
  is U+00A0, also checked.
- **Refused relations:** `within`, `is`, `in` and `not` are refused together as
  `WithinRelation`, since CLDR's data uses only `=` and `!=`. `mod 0` is `ZeroModulus`. A rule
  past the bounds is `RuleTooComplex`. Any other break of the grammar is `MalformedRule`.
- **A compact exponent in a sample (`1c6`) is refused,** since `e` is always 0 here (M147).
- **Not in v1:** secondary grouping (Indian `#,##,##0`). No shipped or planned locale needs it.
  It joins M147's number and currency formatting.

**Guards broken and seen to fail:**
- the sample check (two `schemas` tests);
- `n` keeping its fraction through `mod`;
- `ExplicitOther`;
- the range order;
- `ZeroModulus`;
- the language subtag's shape;
- the sample range bound.

**Bar:** null 3,460/3,470 (ten skips) and Metal 3,475/3,496 (21 skips). These also pass:
- `zig fmt` and all four `check` variants;
- `fdt-check` and the four samples' headless runs;
- `court-test` 104/106 and `integration-test` 181/189 on Metal;
- `editor-workflow` and `editor-smoke`;
- `dist` for the room and the court, with the CLDR notice in each release's attribution.

## Resolution — Step 3, string tables, messages and formatting (2026-12-18)

**What was built, all in `locale`:**
- **`foundry:string_table` v1**, in `schemas.zig` beside `foundry:locale`: `domain` (a content
  ID), `locale`, `base` (default false) and `messages`. `check` answers for both records, so
  `author`'s existing branch refuses a bad table at its line, naming the message and the byte of
  its text. Keys are dotted names of `a-z`, `0-9` and `_`, no empty name, at most 64 bytes;
  a table holds at most 1,024 messages.
- **`message.zig`:** the ICU subset of §5.1, one walk that checks at load and formats at draw.
  It never allocates, and a missing or mistyped argument is written `⟦name⟧` and counted.
- **`number.zig`:** a number becomes its digits first, so what is written and its plural
  operands come from the same digits. `number` gives up to three fraction digits, half to even,
  trimmed; `integer` and `percent` round half to even.
- **`strings.zig`:** `Strings.build` over the merged store, `Chain.negotiate`, `Strings.choose`,
  `find`, `format` and `report`. The pseudo-locale is chosen as the tag `qps-ploc`.

**Where the design was sharpened:**
- **ICU's own spellings are accepted too:** `{n, number, integer}` and `{n, number, percent}`,
  beside §5.1's `{n, integer}` and `{n, percent}`. A translator's tool that checks ICU syntax
  flags the short forms, so both must work. Every other style or skeleton is
  `UnsupportedStyle`, and so is a plural `offset:`.
- **Quoting is ICU's (apostrophe mode "double optional"):** `''` is an apostrophe; `'` before
  `{`, `}`, `|`, or `#` in a plural, quotes to the next lone `'`; any other apostrophe is
  literal, so "don't" needs no doubling. An unterminated quote is refused
  (`UnterminatedQuote`), where ICU would quote to the end.
- **`#` is the innermost plural's.** A select inside a plural case writes `#` as itself, as ICU
  does.
- **An exact case (`=N`) beats a category wherever it is written.** `N` is a whole,
  non-negative number, and matches a value written as exactly that.
- **Kinds are strict:** a plural or number needs an integer or a float, a select a string.
  Anything else is written `⟦name⟧` and counted.
- **Bounds:** a message is at most 2,048 bytes, nests 4 deep, and has 16 arguments and 16 cases
  in one; a name is at most 32 bytes. `Strings` holds 64 locales, 256 tables and 64 domains,
  and a chain holds 8 languages before the base. Past a bound, the records last in content-ID
  order are left out.
- **A message is formatted in its own table's language**, its plural rules and its symbols,
  because its cases are written for that language. A message fallen back to English in a Polish
  game shows English numbers. A table whose language is not installed is formatted with `root`:
  no plural rules, `.` and `,`.
- **The percent sign is `%` directly after the number, and the minus `-`,** as both are in every
  shipped locale. A locale's own percent pattern (French's spaced `%`) joins M147 with
  secondary grouping.
- **What the report counts:**
  - `missing` is lookups of keys found nowhere since the language was chosen;
  - `fallen_back` is the base's keys that the chosen language's own table lacks;
  - `arguments` is values written `⟦name⟧`.

  `choose` resets them and bumps `Strings.generation`, which Step 4's live choice uses.
- **A domain is passed by its spelling,** `Domain.of("court:strings")`. A `.id` field keeps no
  spelling, and `⟦domain/key⟧` needs one.
- **Installed locales are listed in tag order,** for a menu, never in load order. A second
  locale with one tag is refused and the first in load order kept, as tables are.
- **A translation's key its base lacks is kept and not checked.** No fallback ever reaches it,
  and there is no base message to compare its arguments with.
- **`negotiate` treats `qps-ploc` as the pseudo-locale wherever it appears in the list.**
  Keeping it to the environment is Step 4's and Step 7's choice of what to pass.
- **The 20 µs budget** is measured on the court's HUD lines in Step 7, where they exist.

**Guards broken and seen to fail:**
- the foreign-argument check;
- the duplicate table, base and key refusals;
- the missing and fallen-back counts;
- plural without other;
- the exact case winning;
- the pseudo-locale's padding;
- a select's value;
- half-to-even rounding;
- `group_min`.

**Bar:** null 3,482/3,492 (ten skips) and Metal 3,497/3,518 (21 skips). These also pass:
- `zig fmt` and all four `check` variants;
- `fdt-check` and the four samples' headless runs;
- `court-test` 104/106 and `integration-test` 181/189 on Metal;
- `editor-workflow` and `editor-smoke`.

## Resolution — Step 4, the preferred locales and the live choice (2026-12-18)

**What was built:**
- **`platform.preferredLocales(out) usize`**, in the interface's check (23 calls). Each entry is
  a `platform.LocaleTag`, a bounded value. `platform` checks only a tag's spelling: ASCII
  letters, digits and `-`, with SDL's `_` read as `-`, and SDL's language and region joined.
  Whether a tag names an installed language is `locale`'s question, which `platform` cannot
  see.
  - **SDL3** reads `SDL_GetPreferredLocales`. A 30-frame Metal sandbox run on the Mac logged
    `language: en` from the system's list, through package zero's two locales.
  - **The null backend** lists none until a test calls `setPreferredLocales`, so a headless run
    takes every domain's base.
- **`app`:**
  - `Config.locale`, the preference at start;
  - `setLocale`, `localePreference`, `chosenLocale`, `strings()`, `stringGeneration` and
    `formatString`;
  - `locale.Strings`, built in `readAll` with each content generation and swapped in by
    `adopt`, which chooses again against the new content.

**Where the design was sharpened:**
- **A new event, `locales_changed`** (SDL's `SDL_EVENT_LOCALE_CHANGED`). The engine chooses
  again on the frame it hears it, so a game following the system's language follows an OS
  change live. Without it the system's choice would go stale until a restart, a limit this step
  would otherwise have left open.
- **The order of a choice:**
  1. the preference, only if it alone matches (exactly, through its parents, or by its
     language);
  2. otherwise the preference is kept, said once, and skipped; then the OS's list;
  3. then every domain's base.
- **The two generations stay apart.** `stringGeneration` moves on a choice, an OS change or a
  reload. `contentGeneration` does not move on a choice, which is what "no reload" means and
  what the tests check.
- **A configured locale that is not a tag's shape** came from a file, so it is said once and
  read as empty, never asserted on. `setLocale` refuses one (`InvalidLocale`) and changes
  nothing.
- **`init` stores the preference without choosing,** because there is no content to choose from
  until `loadContent`; choosing earlier warned that every language was missing.
- **Problems with string content are warnings at load,** naming the record, as `input`'s are.
- **Not here:** the court's preference file (v4) and its Language dropdown are Step 7's.
  Windows' list is read and logged in Step 8.

**Guards broken and seen to fail:**
- following an OS change;
- choosing again on a reload;
- the tag check;
- the string generation;
- the preference coming first;
- the null backend's event.

**Bar:** null 3,487/3,497 (ten skips) and Metal 3,502/3,523 (21 skips). These also pass:
- `zig fmt`, all four `check` variants, and `check -Drhi=vulkan` for Windows and Linux, which
  compile SDL3's new call;
- `fdt-check` and the four samples' headless runs;
- `court-test` 104/106 and `integration-test` 181/189 on Metal;
- `editor-workflow` and `editor-smoke`.

The warning's wording changed after the bar (it now names the record); `zig fmt`, `app-test`
and `check` were run again on that.

## Resolution — Step 5, fallback fonts (2026-12-18)

**What was built:**
- **In `render2d`:**
  - `Fonts`, a face's chain: its own font, then up to `max_fallbacks` (4) more. `pick` asks
    the first font, and the fallbacks only on a miss.
  - `FaceLayout`, `measureFace` and `faceLineAt` take a `Fonts` (`Fonts.one` for one font), so
    measuring, breaking and drawing are still one walk.
  - `FacePlacement.font` says which font in the chain a glyph is from.
  - `Face.fallbacks`, borrowed asset handles, and `resolveFace`, which resolves the whole
    chain. `drawFaceText` draws each glyph from its own font's pages, keyed by that font's
    handle as before.
- **In `app`:**
  - `UiFace` measures, breaks and draws through `face.fallbacks`; its line height stays the
    face's.
  - `Theme.useFallbacks` acquires a list of `foundry:font` IDs, points the face at them, and
    releases the fonts held before. `deinit` releases them too.
  - `Engine.localeFonts` is the chosen language's `fonts`. It is empty when no language is
    chosen, or for the pseudo-locale.
- **`asset.sfnt_fixture.georgian()`:** a test font with its own em (2048 units), taller metrics,
  a wide 'A' and two Georgian letters, ა at glyph 2 and a tall ბ.

**Where the design was sharpened:**
- **Kerning is decided by the font, not the glyph index.** Two glyphs are kerned only when both
  come from one font. Indices collide across fonts, so a pair looked up by index alone would
  kern a face's 'A' against a fallback's ა. The fixture puts ა at the index the face kerns,
  and the test catches exactly that.
- **Each font is scaled by its own em** to the face's pixel size, for its advance, kerning and
  coverage. The glyph pages already rasterize each font at its own em.
- **The chain holds the face's font and up to four fallbacks.** That matches
  `foundry:locale`'s four fonts, and a compile-time check in `app` keeps the two in step. Any
  past four are not asked.
- **A fallback that does not resolve is skipped,** as a missing glyph is. When the face's own
  font does not resolve, nothing draws, as before.
- **U+FFFD (a malformed byte):** if a fallback has the glyph, it draws it; otherwise the face's
  `.notdef` is drawn.
- **Who holds the fonts:** the theme, as it holds its face's font. The engine only names them.
  A host calls `useFallbacks(engine.localeFonts())` after resolving a theme and whenever the
  string generation moves. The court does this in Step 7, which brings the first language
  with fonts (`kartuli`).
- **Only the chosen language's own fonts are used,** not its parents'. A `pt-BR` that wants
  `pt`'s fonts names them itself.
- **The test font is synthetic.** DejaVu Sans and its licence entry arrive with `kartuli` in
  Step 7, as §6.4 and decision 17 place them.
- **The budget is measured in Step 7.** §11.2's budgets are ReleaseSafe and paced, which is
  how M44 measured text, so the two-font Latin measure is timed in the running court beside
  the HUD's lines. On a hit in the face, the walk does only one more comparison per glyph.

**Tests:**
- **In `text.zig`:** a glyph the face lacks comes from the fallback at its own em, on the
  face's baseline. 'A' stays the face's even though the fallback has one. A codepoint no font
  has draws the face's `.notdef`. A fallback's own pair kerns, and no pair kerns across fonts.
  A mixed line measures exactly as it draws, on the face's line height, and wraps by the same
  rule. Only four fallbacks are asked.
- **`renderer.zig`, the frame:** "Kაaბ1" in Go Regular with the fixture as its fallback, at 20
  px. The pages hold the fallback's two glyphs under its own handle and no `.notdef`; the ink
  is inside the measured width; each Georgian glyph's middle is fully lit. The frame is pinned
  on Metal (`0xc7c316ff267c86dd`), and its one channel is kept in
  `testdata/fallback_frame.gray`, so Step 8 can hold Vulkan within 3/255 of it.
- **`engine/tests/ui_theme.zig`:** a face theme given a missing font, a texture and the Georgian
  font skips the first two and uses the third. The kernel's measure is the chain's walk; the
  line height stays the face's. The fallback's glyph is in the pages under its handle. An empty
  list returns the face to itself.

**Guards broken and seen to fail:**
- **Kerning across fonts:** failed the kerning, first-fallback and mixed-line tests, and the
  theme's.
- **The four-fallback limit:** failed its test.
- **Drawing from the face's pages instead of the glyph's own font:** the frame test stopped on
  the placement assertion.
- **A fallback scaled by the face's em:** failed the three text tests and the theme's. The
  frame did not notice, because Go Regular and the fixture both have a 2048-unit em.
- **`useFallbacks` not pointing the face at its fonts:** failed the theme test.

**Bar:** null 3,493/3,503 (ten skips) and Metal 3,508/3,529 (21 skips). These also pass:
- `zig fmt`, all four `check` variants and `fdt-check`;
- the four samples' headless runs;
- `court-test` 104/106 and `integration-test` 182/190 on Metal;
- `editor-workflow` and `editor-smoke`.

`zig fmt` first failed on the new fixture's alignment; that was whitespace only, and it passes
now.

## Resolution — Step 6, layouts v2 (2026-12-18)

**What was built:**
- **`foundry:ui_layout` v2, in `asset`:**
  - `strings`, an optional content ID naming the domain, written like a table's `domain`;
  - `#key` text and tooltips, and `##` for a literal `#`;
  - two refusals: a key with no `strings`, and a key that is not a table key's shape.
  - `ui_layout_v1` is kept, so a package compiled before keeps `#` literal. The version is
    read from the record's own fields: a v1 record has no `strings` field.
- **`ui`:** `Layout.unresolved`, the words a layout's builder could not find. `Screen.report`
  adds it to `missing` once a frame.
- **`locale`:** `Strings.formatFound`, which formats a message `find` returned and gives back
  how many of its arguments were missing.
- **`app`:**
  - `resolveUiLayout` takes the strings, and replaces each key with its message in the chosen
    language, so the kernel still sees only literals and bindings.
  - `UiLayoutHeld.get` resolves again when the content generation or the string generation
    moves.
- **`author`:** a key whose message in the domain's base table takes arguments is refused at
  the layout's line. The base may be in the package or a dependency.
- **The court:** its two callers pass the engine's strings and string generation. Its layouts
  name no key yet; that is Step 7's.

**Where the design was sharpened:**
- **`strings` is a content ID, like a table's `domain`.** A compiled ID keeps only its hash, so
  a layout's missing key is drawn `⟦#key⟧`, in the layout's own spelling, rather than
  `⟦domain/key⟧`. It also counts in the domain's `missing`, as any lookup does.
- **A message that wants arguments at load** (a mod overrode the base after the layout
  compiled) draws its arguments as `⟦name⟧`, and counts as unresolved.
- **A key no base in view has is not refused by `author`.** A table may come from a mod the
  compiler never sees, so it is counted where it resolves, at load.
- **Where a missing key is counted:** in the layout's report, once a frame, beside missing
  bindings. Any scripted run that requires zero missing therefore fails on one. The court's
  scripted plays gain keys in Step 7.
- **Recompiling a layout makes it v2,** so text starting with `#` would then be a key. No
  layout in the repository starts with `#`.

**Tests:**
- **The record:** `#key`, `##` and v1's literal `#`; each refusal, naming its node and field.
- **`app`:** keys in the base and in Polish, with a missing Polish tooltip falling back to the
  base. A missing key and a message wanting arguments are drawn as such and counted. With no
  strings, every key is missing. A held layout is re-worded when the string generation moves,
  and not before. A v1 package, loaded by an engine that knows v2, keeps its `#` literal.
- **`ui`:** unresolved words count once a frame in the screen's report.
- **`author`:** a key with arguments is refused at its line. A key without arguments compiles,
  and so does one no base in view has. A key with no domain is the checker's refusal.

**Guards broken and seen to fail:**
- **`#` read as a key in a v1 record:** failed the record's parse test, its refusal test, and
  `app`'s v1 test.
- **The report ignoring unresolved words:** failed the screen test.
- **`author` skipping the argument check:** failed its test.
- **The held layout ignoring the string generation:** failed the re-wording test.
- **A missing key not counted:** failed the missing-key test.
- **A key allowed with no domain:** failed the record's refusal test and `author`'s.
- **`##` not escaping:** failed the parse test and `app`'s key test.

**Bar:** null 3,501/3,511 (ten skips) and Metal 3,516/3,537 (21 skips). These also pass:
- `zig fmt`, all four `check` variants and `fdt-check`;
- the four samples' headless runs;
- `court-test` 104/106 and `integration-test` 182/190 on Metal;
- `editor-workflow` and `editor-smoke`.

## Resolution — Step 7, the court and `kartuli` (2026-12-18)

**What was built:**
- **The court's words are tables.** `court:strings.en` (the base) and `court:strings.pl`, 127
  messages each, in `samples/court/content/strings.fdt`. The `court:text`, `court:controls_text`
  and `court:source_names` schemas and records are gone.
  - Every layout names `strings court:strings`, and its words are `#keys`.
  - The code's words are read once per string generation into `text.Words`.
  - The counted and formatted lines are messages: the HUD's count, beacons, objective and goal;
    the volumes as `{value, percent}`; the sensitivity as `{value, number}×`; the controls'
    prompts and conflicts; the end screens' details.
  - The source names (38) and pad faces (8) are messages too, keyed `source.<name>` and
    `face.<label>`.
- **The Language row,** on Options after the output: "System", then each installed language's
  own name, in tag order. A choice applies on the next frame and is saved.
- **Preferences v4** add `locale`, a tag checked for shape. v3 files migrate with the system's
  language.
- **`FOUNDRY_COURT_LOCALE`** chooses a language for the run only, and is never saved.
- **`kartuli`,** in `samples/court/testdata/mods/kartuli/`, is a content-only mod:
  - a `foundry:locale` for `ka`, from CLDR 49 (plural, ordinal, `,` and a no-break space from
    five digits, with CLDR's samples);
  - a table of 21 Georgian messages (the title, pause and HUD);
  - DejaVu Sans 2.37, compiled to `.ffnt`, with its entry `THIRD_PARTY_LICENSES/dejavu-fonts.md`.
- **`ui.Screen.Report.overflowing`,** new in the kernel. It counts a visible node whose words are
  wider than its box. A paragraph never counts, since it wraps. It is what the pseudo-locale
  check reads.
- **The court's scripted runs fail** on any missing word or argument and on any overflowing
  node, and log each layout's counts and the strings' report.
- **Timing:**
  - `cost hud.lines`, the HUD's four counted lines formatted each frame;
  - `cost text through 2 font(s)`, an all-Latin measure with the language's fonts against the
    face alone, in interleaved batches. It runs only when the language has fonts.
- **Grants:** the court is granted `locale`, in its development and release builds alike.

**Where the design was sharpened:**
- **English plurals on the total, Polish on `lit`.** §6.2 put English on `lit`. But "2 of 3
  beacons" agrees with the 3, and Polish's noun agrees with the count it follows.
- **The source names and faces moved into the tables.** A source no list names is never looked
  up, so it is never counted missing.
- **The pseudo-locale is listed in the menu only in a run started in it.** It sits last, by its
  tag, so that run's scripted language switch can choose away and back. Any other run never
  offers it, as §6.3 says.
- **The Language row shows "System"** for an empty preference and for a tag no installed
  language has (a removed mod). The tag is kept in the file, so the language returns with its
  mod.
- **A preference read from the file is written back with the rest.** Before, the audio output
  was not marked chosen, so the next save of any other preference dropped it. The new
  migration test found this, and the locale follows the same rule.
- **`noon` carries the whole English table.** That is §3.4's cost of overriding one string
  until M103's `@patch`. It changes the heading, goal and endings.
- **The tests' monospace kernel is not the overflow judge.** The grid font is wider than Go, so
  the Polish screen test checks words and bindings only. Overflow is judged by the court's
  runs, in the theme's own face.
- **`compact`'s dropdowns widen from 180 to 220 points.** Its first Polish run cut "Domyślne
  systemowe", and the run failed as designed.

**Runs (`FOUNDRY_COURT_PLAY=menus`, ReleaseSafe, windowed on Metal, paced):**
- in `en`, `pl`, `ka` (with `kartuli`), `qps-ploc`, and `pl` with `compact`:
  - every layout had 0 missing, 0 unused and 0 overflowing;
  - the strings had 0 missing and 0 arguments missing;
  - `ka` fell back on 106 keys, the others on none;
  - the replay matched in each (143–144 tick hashes).
- The same five also pass headless, as do `compact` in `en`, `qps-ploc` and `ka`.
- Each script switches language on the Options row and back. The log shows the choice, and
  every screen is worded again on the next frame.
- `ka` logs the face falling back to one font.

**Budgets:**
- **An all-Latin measure through two fonts:** 1.011 of one font (budget 1.050).
- **The HUD's lines (budget 0.02 ms p95):**

  | Run | Frames | Median | p95 |
  | --- | --- | --- | --- |
  | `en`, `win` | 2,443 | 0.0123 ms | 0.0196 ms |
  | `pl`, `win` | 2,442 | 0.0141 ms | 0.0231 ms |
  | `pl`, `win`, rerun | 2,449 | 0.0130 ms | 0.0214 ms |
  | `menus` runs | 138 | — | 0.020–0.027 ms |

  - The same four messages formatted warm cost 0.9 µs in all (0.21, 0.37, 0.29 and 0.04 µs,
    ReleaseSafe, measured in a throwaway benchmark). So the paced figure is a cold cache after
    the frame's sleep, as M44 Step 10 found for the options screen.
  - One growth-free writer and one shared buffer were each tried and changed nothing, and both
    were reverted.
  - **Polish is over by up to 3 µs at p95.** The owner raised the budget to 0.03 ms (2026-12-18),
    as M44 Step 10 did for `ui.options`. Every run above is within it.

**Tests:**
- `ui`: words wider than their box count as overflowing, and a wrapping paragraph does not.
- The court:
  - every code word is a message in English and Polish, including Polish's three plural forms,
    `15%`, `1.5×` and `1,5×`, a missing key counted, and the pseudo-locale's brackets;
  - choosing Polski on the Language row words the next frame in Polish, with no reload;
  - a v3 preferences file migrates, and a chosen tag is kept;
  - a value that is not a tag's shape is refused;
  - `kartuli` adds Georgian by content alone: its name, its font, its words and plural, English
    for the rest, and 106 keys fallen back;
  - `noon`'s table in English and Polish;
  - the layouts' tests read keys.

**Guards broken and seen to fail:**
- **The overflow count ignoring width:** failed the `ui` test.
- **The locale preference skipping its shape check:** failed the damaged-file test.
- **A read output not marked chosen:** failed the migration test.
- **The Language row's choice ignored:** failed the Polski test.
- **One key removed from both tables:** failed the `pl` `menus` run with one missing.
- **`compact` at 180 points:** failed its `pl` run with one overflowing (found, not planted).

**Bar:** null 3,507/3,517 (ten skips) and Metal 3,522/3,543 (21 skips). These also pass:
- `zig fmt`, all four `check` variants and `fdt-check`;
- the four samples' headless runs;
- `court-test` 109/111 and `integration-test` 182/190 on Metal;
- `editor-workflow` and `editor-smoke`;
- the court's `dist` staging, whose notices list DejaVu Fonts.

**The owner's play (2026-12-18):** in Polish, from the ReleaseSafe Metal build with `kartuli`
installed. They won once, were caught three times, and returned to the title. The screens were in
Polish, and otherwise the court played as it does in English (the owner's words). The log had 0
missing, 0 overflowing and no warnings. `hud.lines` read 0.0245 ms p95 over 3,064
frames. Step 7 is done.

## Resolution — Step 8, Windows/Vulkan (2026-12-18)

**What was done:**
- **The Georgian frame on Vulkan.** On the Arc A750 it is within 3/255 of Metal's, and Vulkan's
  own frame is pinned at `0x6b871ab69f7c3fed`. The comparison already ran on every backend, so
  only the pin is new.
- **The system's languages are logged.** The engine's `language:` line now names the list
  `platform` read, so every run shows it. Windows gave `en-US`, which is the Step 4 note's
  "Windows' list is read and logged in Step 8".
- **The kernel's report names the node cut the most,** and by how many points. The court logs it
  at exit beside each layout's counts, so an overflow on another machine says what to widen.
- **`scripts/m46/`, in M44's shape:**
  - `m46-setup.ps1` checks out a commit from a bundle, with an overlay;
  - `windows.ps1` has three modes: `pins`, `build` and `desktop`;
  - `m46-launch.ps1` runs `desktop` from a scheduled task, `-Install` naming the install.

**Found on the PC, and the answer:**
- **The first desktop runs all failed, in every language,** on one overflowing node on Options.
  It was the output dropdown, sized by its widest option, the OS's audio device names. The PC
  has one of 45 characters, about 340 points in the court's face, against a 240-point box. A
  player there sees it cut, so the check was right and the layouts change:
  - the court's output dropdown is 400 points;
  - `compact` puts it under its name, at the column's whole width.

  No language or translation was at fault. Every language and both layouts still fit, on the Mac
  and the PC. A machine with longer names than these will fail its scripted run, which is the
  intended answer: the run says what a player there would see cut.
- **The release tests were stopped partway** at the owner's word, then resumed. After the
  layouts changed, the whole `build` ran again from scratch into a fresh directory, since the
  first install is read-only.

**Runs on the Arc A750 (Windows 11, Vulkan, the SDK 1.4.357.0 validation layer):**
- **`build`:**
  - null suite 3,480/3,499 (19 skips);
  - Vulkan suite under validation, synchronization included, 3,782/3,812 (30 skips);
  - `court-test`, `locale-test` and `integration-test` at ReleaseSafe, 331/336 (5 skips);
  - a relocated, read-only ReleaseSafe install.
- **`desktop`, windowed, from that install:** `menus` in `en`, `pl`, `ka` with `kartuli`,
  `qps-ploc`, and `pl` with `compact`, each under validation and without, ten runs.
  - Every run passed. Validation was clean.
  - Every layout had 0 missing, 0 unused and 0 overflowing.
  - The strings had 0 missing; `ka` fell back on 106 keys, the rest on none.
  - The replay matched, and 0 glyphs were dropped.
  - Each run switched language and back.
  - The install was unchanged, and no preferences were written.
- **Budgets, on the i3-10105F:**
  - `hud.lines` p95 0.0079–0.0109 ms (budget 0.03);
  - the two-font measure 1.013 of one font (budget 1.050);
  - `ui.options` p95 0.080–0.101 ms (the A750's budget 0.5).

**Guard broken and seen to fail:** narrowing `compact`'s output dropdown to 100 points failed its
run, naming `output`, cut by 53.0 points.

**Bar (Mac):** null 3,507/3,517 (ten skips) and Metal 3,522/3,543 (21 skips). These also pass:
- `zig fmt`, all four `check` variants and `fdt-check`;
- the four samples' headless runs;
- `court-test` 109/111 and `integration-test` 182/190 on Metal;
- `editor-workflow` and `editor-smoke`.

## Resolution — Step 9, the close (2026-12-18)

**The discrepancies, each answered by a dated note:**
- **`content-schemas.md` §4.3:** text blocks as built, and the multi-line question, answered in
  Step 1.
- **ADR-0020:** ADR-0101 adds text blocks, a multi-line form of the same string. A one-line
  string and its escapes are unchanged.
- **`game-ui.md` §9.4:** the third form is `foundry:ui_layout` v2's `#key`, and the court's
  words are tables.
- **`text.md` §14:** fallback fonts, done by ADR-0100.
- **`playable3d.md` §5.5:** `court:text` is gone, and the court's words are `court:strings`
  tables.

**Records:**
- ADR-0099 to ADR-0101 are marked implemented, and so are their `CLAUDE.md` §4.1 rows.
- `CLAUDE.md` §4.3 gains `locale` at L2, on `core` and `data` alone, and `app`'s live choice.
  `author`'s grant of `locale` is listed, with its reason. The court's grants already named it
  (Step 7).
- §4.5 lists `input/` and `locale/`, and §9's row names M46 done.

**The roadmap:**
- M46 is marked complete. The head's "M0–M33 are done" now reads M0–M46, and M45's parked note
  says it closed.
- Each of §1's exclusions joined its owner's row:
  - M48: string tables, locales and the language choice through the table;
  - M49: string tables and messages in Lua;
  - M103: `@patch` of one message;
  - M114: the editor's own words;
  - M145: shaping, right-to-left and lines without spaces;
  - M146: speech, subtitle timing and audio per language;
  - M147: date, time, currency and compact numbers, secondary grouping, and a locale's percent
    pattern.

**Indexes and state:** the design index names M46 complete. `AGENTS.md`'s M46 runs were written
in Steps 7 and 8, and `PROJECT_STATE.md` is current.

**Cleanup:**
- On the PC, `src\Foundry-m46` and `m46\` are deleted by exact path, the installs' read-only
  ACLs reset first. No scheduled task remains.
- The Mac's scratch from M46 is cleared.

**Check:** `zig fmt`, `zig build check` and `fdt-check` pass on the closing tree. It changes only
documents over Step 8's, whose full bar passed on the Mac and the PC.

M46 is complete: tag `m46`.
