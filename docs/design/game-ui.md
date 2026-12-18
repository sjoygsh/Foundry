# Design: M44 — Game UI: layouts as content, focus and layers, and text that wraps

**Status:** Complete 2026-11-20, tag `m44`. Accepted 2026-11-19, when the owner asked for Step 1, with §14 as written. Each step's Resolution follows §16.
**Date:** 2026-11-19
**Baseline:** `52263cd`, tag `m43`. M0–M43 are complete; M45 is parked after its Step 9
(ADR-0091), resuming at its Step 10 after M44 closes.
**Decisions:**
- ADR-0024 (one immediate-mode kernel, below the renderer), ADR-0041 (themes are content, the
  kernel stays at L1, layout stays code, until now), ADR-0087 (actions are content, evaluated
  from the snapshot), ADR-0094 and ADR-0095 (fonts are Foundry's, glyphs on demand in pages),
  ADR-0006, ADR-0020, ADR-0021 (content and its format) and ADR-0013 constrain it.
- [ADR-0096](../adr/0096-layouts-are-content-the-kernel-runs.md) (accepted, implemented): a screen's layout
  is a content record, `foundry:ui_layout`. It is a flat list of named nodes that `app` resolves
  into a plain `ui.Layout` value, and the kernel lays it out and runs it every frame. Its widget
  ids are derived from the layout's content ID and a node's name. A game binds values and reads
  results by node name. Code layouts stay as they are.
- [ADR-0097](../adr/0097-focus-layers-and-motion-are-kernel-state.md) (accepted, implemented): the kernel
  owns focus order, directional navigation from intents the host gives it (never keys or
  actions), three draw and input layers with popups, modals and tooltips, double-click from the
  platform's click count, and transitions stepped by a time the caller supplies.
- [ADR-0098](../adr/0098-text-wraps-in-one-walk-and-distance-glyphs-magnify-it.md) (accepted, implemented):
  wrapping and alignment belong to the one text walk that both measures and draws. Text drawn
  far larger than its raster, or at a scale that changes every frame, uses signed-distance
  glyphs. Foundry generates them from the same outlines, into pages of the same array.

---

## 1. Purpose and boundary

The roadmap's row for M44 reads: *"Content-described layouts and a fuller game widget set over
the existing kernel; also keyboard navigation and tab order, popups, tooltips, an overlay layer,
multi-line editing, animation and transitions, and double-click; also M43's wrapping, alignment
and signed-distance glyphs."* Each part comes from a decision that set it aside:
- **ADR-0041 decision 5:** layouts as content, keyboard and gamepad navigation, and popups,
  tooltips and an overlay layer.
- **`ui.md` §14–§15:** multi-line editing with selection, animation and transitions, and
  whether a content-authored widget's id is derived from a content ID.
- **`input.md` §15:** navigation reads `menu.*`-style actions, not keys.
- **`text.md` §14:** wrapping, alignment and signed-distance glyphs.

**The runnable result:** the court's screens are content, and a mod can change them:
- **Layouts:** the title, pause, ended, options and controls screens are `foundry:ui_layout`
  records.
- **Navigation:** the kernel moves the focus by the court's menu actions, from the keyboard or a
  pad. The court's hand-kept focus in `menus.zig` goes.
- **Popups:** the audio output is a dropdown; quitting and restarting ask in a modal dialog.
- **Help and motion:** options explain themselves in tooltips; screens and popups fade in, and
  controls blend between states.
- **The world:** each unlit beacon carries a label anchored to it in the world. It is drawn in
  distance glyphs and scales with distance.
- **Mods:** `compact`, a content-only mod, re-lays the options screen into two columns with no
  code.

The 2D sandbox's text panel gains three things:
- a paragraph wrapped and aligned three ways;
- a notes area edited with selection, the clipboard and undo;
- a title magnified past its raster in distance glyphs.

**The exit condition:** every one of those runs on Metal and on Windows/Vulkan, validation-clean.
On both:
- the sandbox's distance-glyph frame is pinned and agrees with Metal's within §12's tolerance;
- the court's scripted play navigates every screen by actions alone, its replay matching;
- the owner plays the court on the Mac.

**In M44:**
- wrapping and alignment in the shared text walk (§3);
- layers, popups, modals and tooltips, and double-click (§4);
- focus, tab order and directional navigation (§5);
- transitions and `foundry:ui_theme` version 3 (§6);
- the new widgets (§7);
- multi-line editing, selection, clipboard and undo (§8);
- `foundry:ui_layout` and the box layout (§9);
- the screen runner (§10);
- signed-distance glyphs and anchored widgets (§11);
- the samples and the mod (§12).

**Not in M44, each with its owner (rule 17):**
- Publishing any of it through the table: **M48**, beside the rest of M27–M47 (§13).
- Laying layouts out in a visual tool: **M114, UI editor**, whose row already names M44's game UI.
- String tables, plural rules and choosing a locale: **M46**. A layout's words come from its
  game until then (§9.4), and M46 adds table references to `foundry:ui_layout` additively.
- Justified text, bidirectional text, hyphenation by dictionary and line breaking for scripts
  without spaces: **M145, Text II**, with the shaping that needs them.
- IME composition in a text area: **M145**, where `input.md` already places IME preedit.
- Screen-reader hooks and focus announcements: **M146, Accessibility**. §5's focus order is
  what they will read, so M44 designs for them without building them.
- Docking, tables with resizable columns, a colour picker and drag-and-drop between widgets:
  **M104**, whose row holds them for the editor.
- UI drawn *into* the 3D world, depth-tested on a surface or as a floating panel: **M144, VR and
  XR**, whose world-space UI is its first need. M44's anchored widgets are screen-space overlays
  placed from a projected point (§11.3).
- Touch, and the press that lands already inside a control (`ui.md` §14's first question):
  **M139**, Android's input, the first platform where it is real.

## 2. What exists

**The kernel** (`engine/src/ui/`, L1 on `core` and `platform`):
- `Context` (`context.zig`) holds `hot`, `active` and `focus`, resolves `hot` at `end` from the
  last widget described under the pointer, and keeps per-id state in a swept `state.Store`.
- `focus` today is only "the widget the pointer last pressed", and it matters only to the text
  field, which alone calls `blockKeyboard`.
- **Layout** (`layout.zig`) is a stack of cursor regions, with no measuring pass. A widget takes
  the region's width and the height it asks for.
- **The draw list** (`draw.zig`) is one ordered array: `rect`, `text`, `image`, `nine_slice` and
  the clip push and pop. It has no layers, so whatever is described last paints on top, and
  nothing can be drawn over a later widget.
- **The widgets:** `widget.zig` holds the debug set; `game.zig` holds the game set (`tabs`,
  `selectable`, `image`, `icon`, `reorderList`). `textField` is single-line, with no selection,
  clipboard or undo.
- **Text:** `style.zig`'s `FontMetrics` measures a bitmap grid by arithmetic, or a face through
  M43's `Measurer`. Neither wraps or aligns.
- **Time:** `Input` (`input.zig`) carries the snapshot, the pointer, the wheel, typed text and a
  frame number. The kernel reads no clock, and the caret blinks by frames.

**`app`:**
- `ui_draw.zig` walks the list into `render2d`, through `UiFont`, a bitmap grid or a face.
- `ui_theme.zig` resolves `foundry:ui_theme` (v1 bitmap, v2 face) into `ui.Style` and `ui.Skin`
  at the window's scale.
- The schema itself is `asset/ui_theme.zig`. An unknown part name is ignored, so a part can be
  added without a version.

**`render2d`:**
- `text.zig` has `Layout` (bitmap) and `FaceLayout` (face), each a single walk shared by
  measuring and drawing; neither breaks lines except at `\n`.
- `glyphs.zig` rasterizes coverage on demand into one `r8_unorm` `d2_array` of 1024² pages,
  4 to 256 px, with a quarter page the largest glyph (ADR-0095).
- `asset/raster.zig` is the rasterizer; `asset/font.zig` and `asset/sfnt.zig` hold the outlines.

**`input`** (L2, M45 Steps 1–9): actions and contexts are content, and `Actions` evaluates
them each frame. The court's `menu` context holds `menu.up`, `down`, `left`, `right`, `accept`
and `back`, and `walk.pause` is in both contexts.

**`platform`:**
- **Absent:** no clipboard, and no click count. SDL reports both (`SDL_GetClipboardText`, and
  the `clicks` field of a button event), and Foundry reads neither.
- **Present:** keys and their modifiers are in `InputSnapshot`, with typed text as
  `event.TextInput`.

**The court** (`samples/court`):
- `menus.zig` keeps its own screens, items and focused row as plain state, moved by
  `menus.Keys` built from the menu actions.
- `hud.zig` draws every screen in code, from `court:text.main` and `court:text.controls`
  strings, and reports hovered and clicked items back. A resting pointer does not hold the focus.
- The options screen's rows are sliders, an output cycler, a checkbox and a button; the
  controls screen is a rebinding grid (`rebinding.zig`).

## 3. Wrapping and alignment (`render2d`, `ui`, `app`; ADR-0098)

**One walk, as before.** M43 kept measuring and drawing exact by having them share one walk
(`FaceLayout`, and `FontMetrics.measure` mirroring `Layout`). Wrapping keeps that property only
if it lives in the same walk. A wrap computed in the kernel and drawn by a walker that breaks
differently is `ui.md` §8's drift hazard again, now per line instead of per glyph.

**What `TextOptions` gains** (`render2d/text.zig`), for both walks:
- **`wrap_width`:** points, `0` for none.
- **`alignment`:** `.left`, `.center` or `.right`, each line placed within `wrap_width`, or
  within the widest line when there is no width.

**The break rule is deliberately small:**
- **Where a line breaks:** at a space, or after a hyphen. A run of spaces at a break is
  consumed.
- **A word wider than the width** is broken between glyphs, so nothing overflows.
- **Hard breaks:** `\n` always breaks. `\r` is still skipped.
- **Kerning:** the pair across a break is not applied.

That is UAX #14's behaviour for Latin text with spaces, and no more. Scripts without spaces,
and dictionary hyphenation, are M145's (§1).

**The kernel:**
- **Measuring:** `ui.Measurer.measure` gains the same two options, so a face is measured by
  M43's walker exactly as it draws.
- **The bitmap path:** `FontMetrics.measure` follows the same break rule by arithmetic, as it
  follows `Layout` today.
- **The text command:** `TextCommand` gains `wrap_width` and `alignment`, and the walker passes
  them through unchanged.
- **`ui.paragraph`** is a label that wraps to its region's width and takes the height that
  measures.

**Proof:**
- `ui.md` §8's drift corpus is measured both ways at three widths and three alignments, for both
  font kinds.
- On Metal, a wrapped, centred paragraph reads back inside its measured box, as M43's glyph frame
  did.

## 4. Layers, popups, modals, tooltips and double-click (`ui`, `platform`; ADR-0097)

**Three layers:** `base`, `popup` and `tooltip`, painted in that order. Each layer keeps its own
command list in the `DrawList`, and `end` concatenates them. So `items()` stays one ordered
array, and the walker does not change.
- **What may open a layer:** a widget described inside a popup records into the `popup` layer,
  whatever comes after it in `base`. Only the kernel opens a layer, through the calls below; a
  caller cannot name one.
- **Input:** `hot` is resolved per layer, top layer first. A pointer inside any open popup's
  rectangle is that layer's, and `base` sees no hot widget under it. So a dropdown's list over a
  button below it takes the click, which today's last-described-wins rule cannot do when the
  button is described later.

**Popups:**
- **`beginPopup(id, anchor, placement)` / `endPopup`** opens a region in the popup layer.
  - **Placement:** the popup goes below the anchor rectangle and flips above it if it would
    leave the viewport. It is clamped to the viewport.
  - **Open state:** whether it is open is kernel state for its id, set by `openPopup(id)`.
- **What closes it:** a press outside it, `back` (§5) or the caller (`closePopup`).
- **Nesting:** a popup inside a popup nests, to eight levels. A ninth is refused with a warning,
  not asserted.

**Modals:**
- **`beginModal(id)` / `endModal`:** a popup centred in the viewport over a dimming rectangle.
  The colour is the theme's `scrim`, a v3 colour (§6).
- **Blocking:** while a modal is open, nothing below it is hot or focusable, and
  `wantsPointer` and `wantsKeyboard` say so.
- **Closing:** a press outside a modal does not close it. Only `back`, or the caller, does.

**Tooltips:**
- **`tooltip(id, text)`** after a widget attaches text to that widget. The text is shown when
  the widget has been hot for the theme's `tooltip_delay`, or has had navigation focus for it
  (§5).
- **Placement:** the tip is placed below and right of the pointer, or below the focused widget,
  clamped to the viewport. It is a paragraph wrapped to the theme's `tooltip_width` (§3).
- **Count:** one tooltip shows at a time. It is never hot, so it takes no input.

**Double-click:**
- **Platform:** SDL's button event carries the OS's click count, honouring the user's
  double-click speed and distance. `platform.MouseState` gains `clicks`, the count of this
  frame's last primary press.
- **The kernel:** `Interaction` gains `double_clicked`, true on a press with `clicks >= 2` on the
  widget the first press went down on. The kernel keeps no timer of its own, so a test sets
  `clicks` directly.

**Why the platform's count, and not a timer:** the user's setting is the OS's, and a second
timer would disagree with every other application on the machine.

## 5. Focus and navigation (`ui`, `app`; ADR-0097)

**One focus, two ways to move it.** `Context.focus` today is "the widget last pressed". It
becomes the widget navigation is on. A press still sets it, and so do the intents below.

**Who can take focus:**
- A widget that can be acted on (button, checkbox, slider, stepper, dropdown, radio, field,
  area, selectable, tab) declares itself **focusable** inside `interact`, with its rectangle.
- A label or an image never does.
- A disabled widget is skipped.

**What the kernel is told.** The kernel never reads keys or actions for navigation. `Input`
gains `nav: Nav`, one frame's edges:

```zig
pub const Nav = struct {
    up: bool = false, down: bool = false, left: bool = false, right: bool = false,
    next: bool = false, previous: bool = false,
    accept: bool = false, back: bool = false,
};
```

The host fills it. `app.uiNav(actions, names)` builds it from the actions a game names:
`UiNavActions` is eight optional `ContentId`s, so the court names `court:action.menu.*`.
- **`next` and `previous`** are Tab and Shift+Tab, read from the snapshot. Both are platform
  conventions, and a modified key is a chord, which is not an action until M146 (`input.md`
  §15).
- **Layering:** the kernel stays on `core` and `platform`, and `input` is never imported by
  `ui`. A game with no action map fills `Nav` from keys, and a test fills it by hand.

**How focus moves:**
- **Tab order** is description order within the topmost open layer's scope. The kernel records
  each focusable id and rectangle as it is described. At `end`, `next` and `previous` move to the
  neighbour, wrapping at the ends.
- **Directional order** is geometric, over the same list. The candidate is the nearest widget
  whose centre lies in the direction pressed, inside a 45° cone either side. The score is
  distance along the axis plus twice the distance across it, with ties going to description
  order. That gives the expected result in a column, a row and a grid of slots without asking
  the layout which of them it is.
- **Latency:** like `hot`, focus moves at `end` and is read next frame. This is one frame, as
  hot is.

**What a focused widget does with intents:**
- **`accept`:** a button, checkbox, selectable or tab is clicked; a dropdown opens.
- **`left` and `right`:** a slider steps by its `step`, and a stepper or radio group changes its
  value. These widgets **consume** the intent instead of moving focus, which the court's options
  rows do by hand today.
- **Text:** a field or area takes `accept` to begin editing. While editing, it consumes the
  arrows and blocks the keyboard, and `back` ends editing without leaving the screen.
- **`back`:**
  - **with a popup open:** the topmost popup or modal closes, and the intent is consumed;
  - **otherwise:** `Context.backRequested()` is true after `end`, for the game to pop its own
    screen.

**Focus visibility.** A focus ring (the theme's `focus` part, or its colour) is drawn only
after a navigation intent, and is hidden again when the pointer moves. A mouse user never sees
it, and a pad user always does. `Context.focus_follows_pointer`, set by the host, makes hovering
move the focus too, which is what the court's menus do today. A resting pointer does not hold
the focus, as `hud.zig` already rules.

**Scopes:** opening a popup or modal pushes a focus scope. Focus moves to the scope's first
focusable widget and returns, when the scope closes, to the widget that opened it. A screen
entered fresh focuses its first focusable widget, or the node a layout names (§9).

**Designed for, not built:** M146's screen reader reads exactly this focus list, with each
widget's label and kind. The list is recorded in description order with its labels, so M146
adds the reading and no restructuring.

## 6. Transitions and theme version 3 (`ui`, `asset`, `app`; ADR-0097)

**Time is given, never read:**
- **`Input.dt`:** the frame's presentation time in seconds, supplied by the caller from its own
  frame clock, as `render3d.Exposure` is stepped (ADR-0092).
- **Zero `dt`:** every transition jumps to its target. That is how tests, and the scripted
  court, stay exact.
- **Never simulation:** nothing here reaches a tick, so I9 is not in question, and a replay
  still matches because no simulated quantity depends on it.
- **The caret:** it keeps blinking by frames, unchanged.

**`ui.Motion`:**
- **What it is:** a kernel store beside `state.Store`. Each id holds one value moving toward a
  target over a duration, on an ease (`linear`, `out_cubic`, `in_out_cubic`). It is swept like
  state.
- **`ui.animate(ctx, id, target, seconds, ease) f32`** steps the value and returns it, for a
  game's own motion, a HUD counter's pulse for example.

**What uses Motion:**
- **Control colours** blend between normal, hot and active over the theme's `hover` and `press`
  durations, instead of switching.
- **Popups, modals and tooltips** fade and rise in over `popup`. Closing is immediate, so a
  closed popup can never take a click while it fades.
- **A layout screen** that first appears fades or slides in by its root's `enter` (§9).

**`foundry:ui_theme` version 3**, additive over v2:
- **`transitions { hover press popup screen }`** in seconds, defaulting to `0.08 0.05 0.12
  0.18`. Zero turns one off.
- **`tooltip { delay width }`**, defaulting to `0.5` seconds and 280 points.
- **Two colours:** `focus` (the ring when no `focus` patch exists) and `scrim` (the modal's
  dimming).
- **New part names:**
  - the focus ring and the popup: `focus`, `popup`, `tooltip`;
  - the dropdown: `dropdown`, `dropdown_open`;
  - the radio group: `radio_off`, `radio_on`;
  - the progress bar: `progress_track`, `progress_fill`;
  - the slider: `slider_track`, `slider_thumb`;
  - the stepper: `stepper_left`, `stepper_right`.

  Part names were always additive (§2). Version 3 records the fields above. A v1 or v2 theme
  still resolves, every transition defaulting.

This answers ADR-0041's revisit clause, "a theme needs a value the schema cannot carry, such as
… animation". It is an additive version, which that ADR's consequences allowed, not a new
record.

## 7. The widget set (`ui`)

M14's game set, completed for game screens. Every widget is one function shared by both sets
(ADR-0041 decision 4), focusable and navigable (§5), skinned when a part exists and flat
otherwise. Each comes in a region form and an `In` form that takes explicit bounds, which the
screen runner calls (§10).

| Widget | What it is | Consumes |
| --- | --- | --- |
| `paragraph` | Wrapped, aligned text (§3) | — |
| `dropdown` | Shows the chosen option and opens a popup list of them; returns the new index | `accept` opens; in the list, `up`/`down`, `accept`, `back` |
| `radioGroup` | One choice of a few, in a row or column | `left`/`right`, or `up`/`down` in a column |
| `stepper` | `‹ value ›`, cycling a choice; what the court's output row is today | `left`/`right` |
| `progress` | A fill from 0 to 1, never focusable | — |
| `imageButton` | A button that is an image or icon, with an optional label | `accept` |
| `textArea` | Multi-line editing (§8) | while editing: arrows, typing |
| `tooltip`, `beginPopup`, `beginModal` | §4 | `back` |

`slider` gains `left`/`right` stepping and its skinned track and thumb. `textField` gains §8's
selection, clipboard and undo.

## 8. Multi-line editing (`ui`, `platform`, `app`)

**`textArea(ctx, id, buffer, len, rows)`** edits a caller-owned UTF-8 buffer, like `textField`:
- **Lines:** it wraps to its width (§3) and scrolls by its own scroll state.
- **The caret:** it moves by codepoint, by word (Alt on macOS, Ctrl elsewhere), to the line's
  start and end, by visual line up and down keeping its column in points, and by page.
- **Selection:** `selection` joins `caret` in the widget's state:
  - the shift-moved caret;
  - a drag;
  - a double-click on a word (§4);
  - select-all.

  Typing replaces the selection.

**The clipboard crosses the seam as data, both ways, so the kernel still touches no device:**
- **Pasting:** `Input.paste` is the clipboard's text, filled by `app` only on the frame the
  platform's paste chord is pressed (Cmd+V on macOS, Ctrl+V elsewhere). The focused editor
  inserts it, validated as UTF-8 and stripped of control characters but newlines, as typed
  text is. Nothing else reads it.
- **Copying and cutting:** these leave `Context.copied` set after `end`, and `app` writes it to
  the clipboard.
- **`platform`:** it gains `Clipboard.get` and `Clipboard.set` over SDL, its only new device
  call.

**Undo is the field's own:**
- **What is kept:** a bounded ring of edits for the focused editor, 64 entries, merging runs of
  typing.
- **The keys:** Cmd/Ctrl+Z undoes and Shift+Cmd/Ctrl+Z redoes.
- **When it is lost:** the history is cleared when focus leaves, because the caller owns the
  buffer and may rewrite it between frames. A history that outlived focus could undo into a
  buffer that is no longer the one it recorded.

Editor-wide undo is M104's and stays apart (`ui.md` §15).

**Limits:**
- **A buffer:** up to 64 KiB. A larger one is refused with a warning, not asserted.
- **What is drawn:** only the visible lines, as `debug-overlay.md` §11's console does.

## 9. `foundry:ui_layout` (`asset`, `author`, `app`; ADR-0096)

### 9.1 The record

A layout is a flat list of nodes, each named, each naming its parent:

```fdt
foundry:ui_layout court:layouts.options {
    root   "panel"
    focus  "volume"                        # the node focused when the screen opens
    enter  "fade"                          # or "slide_up", "none"
    nodes [
        { name "panel"   kind "stack"  axis "vertical"  anchor "center"  width 460  padding 18  gap 6 }
        { name "heading" parent "panel"  kind "label"  text "@options"  scale 2  align "center" }
        { name "volume"  parent "panel"  kind "slider" text "@master_volume"  tooltip "@volume_tip" }
        { name "output"  parent "panel"  kind "dropdown"  text "@output" }
        { name "invert"  parent "panel"  kind "checkbox"  text "@invert_look" }
        { name "back"    parent "panel"  kind "button"    text "@back" }
    ]
}
```

**Why flat:** `.fdt`'s lists of structs already carry it. A parent must appear earlier in the
list, so a cycle cannot be written, and sibling order is list order. A nested format would need
recursion `data` does not have, for no gain in what can be said.

**The node kinds:**

| Kind | What it is |
| --- | --- |
| `stack` | A row or column of its children (`axis`) |
| `grid` | Its children in `columns` |
| `overlay` | Its children placed over each other, each by its own `anchor` |
| `scroll` | One child, clipped and scrolled |
| `repeat` | Its one child, drawn once per item the game counts (§10) |
| widgets | §7's widgets, and `label`, `paragraph`, `image`, `icon`, `spacer`, `separator` |

**The box fields, all optional:**
- `width` and `height`: `fit` by default, a number of points, or `fill` with a `weight`;
- `min_width` and `max_width`;
- `padding` and `gap`;
- `align`: the cross axis, `start`, `center`, `end` or `stretch`;
- `justify`: the main axis, `start`, `center`, `end` or `between`;
- `anchor`: one of nine positions, with `offset_x` and `offset_y`, for a child of the viewport or
  of an overlay;
- `visible`: a boolean the game may bind.

**Widget fields:** `text`, `tooltip`, `image` or `icon` (the theme's names), `scale`, `align`
for text, `min`, `max` and `step` for a slider, `rows` for an area, and `enabled`.

### 9.2 Validation (`asset/ui_layout.zig`)

`fpack` refuses a malformed layout at its line, and the resolver refuses it again at load. The
reason is the theme's: content may come from a mod. Each refusal is named:
- a duplicate or empty node name;
- a parent named before it is defined, or one that does not exist;
- an unknown `kind`;
- a box field on a kind that has none;
- children under a leaf;
- a `scroll` or `repeat` with other than one child;
- a `root` or `focus` that names no node;
- more than 512 nodes, or a depth past 32;
- a negative or non-finite size;
- `min_width` above `max_width`.

A layout that fails at load is one warning, and its screen draws nothing. It is never a failed
frame, the theme's rule (ADR-0041 decision 3). The game is told, so the court can fall back to
showing the error in its HUD.

### 9.3 Resolution (`app/ui_layout.zig`)

`app.resolveUiLayout(assets, id)` reads the merged record into `ui.Layout`:
- **The value:** a plain kernel value, a node array and its strings in one arena.
- **What it is not:** `asset` and `data` types never reach `ui`, exactly as a theme becomes
  `ui.Style`.
- **Reload:** a new content generation resolves it again, so a reload re-lays a running screen.

### 9.4 Words

A node's `text` is either a literal or `@name`, a **text binding** the game fills by name (§10).

**Where the court's words come from:** they live in its own `court:text.*` records, which a
translation overrides. The court binds them, so a layout carries no language. A content-only
mod's screen can still use literals.

**M46's string tables add a third form,** a table key, to this field without changing the first
two. That is why the field is a string with a prefix, not a fixed type. *(2026-11-21: designed in
[`localization.md`](localization.md) §8, proposed.)* *(2026-12-18, answered by M46:
`foundry:ui_layout` v2 names a domain in `strings`, and `#key` draws that key's message in the
chosen language, `##` a literal `#`. A v1 layout keeps `#` literal. The court's words are no
longer `court:text` records: they are `court:strings` tables, and its layouts name them by key.)*

### 9.5 Ids, answering `ui.md` §14

**A content-authored widget's id is derived from its layout's content ID and its node's
name:** `Id.child(Id.ofContent(layout_id), node_name)`, and below a `repeat`, `childIndex(i)`.
- **Never equal to a content ID:** `ui.md` §3's rule stands. `Id.ofContent` mixes the 64-bit
  content ID through `ui`'s own seeded hash, so the two values never coincide and nothing
  persists the result.
- **Why the name and not the position:** a mod that reorders or re-parents the options rows
  keeps every row's focus, scroll and open state across a reload. Renaming a node resets its
  state, and only its state.
- **Same names in two layouts:** they differ, because the layout's ID seeds them.

### 9.6 The box layout (`ui/box.zig`)

A content layout is known whole before it is drawn, so it can be measured before it is placed,
which the cursor regions cannot do.
- **The passes:**
  1. measure, bottom up: a leaf through the font's measurer and the style, and a container from
     its children;
  2. place, top down: `fill` shares what is left by weight, and `align` and `justify` place
     within.
- **No solver:** each axis is resolved once per pass.
- **Wrapped text:** a `paragraph` measures at the width its parent gives it. In a `fit`
  container, that width is the container's maximum, so the result is deterministic.
- **What it is:** a pure function from nodes, style and viewport to rectangles, tested with no
  window.
- **Who may call it:** code layouts may call it too, for a part of a screen. The cursor regions
  stay as they are.

## 10. The screen runner (`ui`; ADR-0096)

`ui.Screen` runs a resolved `ui.Layout` through the kernel, one frame at a time, the
immediate-mode way:

```zig
var screen = try ui.Screen.begin(ctx, &layout, arena);
screen.text("options", t.options);              // fills "@options"
screen.slider("volume", &options.volume);        // binds a value, read and written in place
screen.choices("output", output_names, &output_index);
screen.count("rows", bindings.len);              // a repeat's items
try screen.run();                                // measures, places, calls each widget
if (screen.clicked("back")) ...
if (screen.changed("volume")) ...
```

**What `run` does:**
- **Placement:** it lays the tree out (§9.6) and calls each widget's `In` form with its
  rectangle, its derived id and its bound value.
- **Results:** it records each widget's result under its node's name.

**Bindings:**
- **Storage:** names map into a frame arena, so a binding lasts one frame, like every other
  immediate-mode argument.
- **A binding no node uses** is ignored, which lets a mod's layout drop a row.
- **A node whose binding was not given:** a widget draws with a neutral default and reports no
  change. A label shows its `@name`, so a missing string is visible and not blank. Each is
  counted, and `Screen.report()` returns the count for the game's tests.

**Repeat:** a `repeat` node's child is run `count` times, each pass under `childIndex(i)`.
Bindings inside it are read per item (`screen.textAt("label", i, s)`). The controls screen's
rebinding grid is a repeat of rows.

**The game keeps:**
- **its policy:** which screen is up, what a click means, and turning a choice into the next
  tick's intent, as `menus.zig` does now;
- **its own code layouts:** it may mix them with `Screen` in one frame, so the HUD stays code.

**What leaves the game:** where the rows are, how they look, and which one has the focus.

## 11. Signed-distance glyphs and anchored widgets (`asset`, `render2d`, `rhi` shaders, `ui`; ADR-0098)

### 11.1 Generating them (`asset/raster.zig`)

**What a distance glyph is:** a glyph at a fixed base size of 48 px, with a spread of 8 px.
Each texel holds the signed distance from its centre to the outline, mapped so 128 is the edge
and the spread reaches 0 and 255.

**How it is made:**
- **The input:** M43's flattened contours. Quadratics are already split to lines within a
  tolerance, so the distance is to line segments, exactly.
- **The sign:** the coverage rasterizer's own non-zero winding.
- **The code:** Foundry's own Zig, with no new dependency.

**The proof:** thresholding the field at the base size reproduces the coverage rasterizer's
glyph within one texel along the edge, for the Go and Roboto Slab corpora. A pinned hash per
glyph keeps it from moving.

### 11.2 Drawing them (`render2d`)

**Where they live:** in pages of the same `d2_array` (ADR-0095). A page holds one kind, coverage
or distance, so recency reuse is unchanged. The cache key gains the kind, and distance glyphs
are keyed at the base size alone, so every scale shares one raster.

**The pipeline:** `glyph_sdf`, with `glyph_sdf.metal` and `glyph_sdf.frag.glsl`, SPIR-V profile
`glyph_sdf_fragment`.
- **The shader:** it reconstructs coverage with a smoothstep whose width comes from the
  screen-space derivative of the distance. It needs no uniform beyond the sprite path's.
- **Batching:** the batch key already carries the pipeline (M43 Step 4).

**When text takes the distance path:**
- **By size:** above **72 px**, by a `Config` default. Below it, coverage pages are sharper, so
  small text never changes.
- **By flag:** a text command may set `distance`, for text whose scale changes every frame,
  which would otherwise rasterize a new size each frame and churn the pages.

### 11.3 Anchored widgets (`ui`)

**`ui.beginAnchored(ctx, id, point, scale)` / `endAnchored`** opens a region centred above a
screen point:
- **The point:** the game computes it by projecting a world position with its own camera.
- **The scale:** it multiplies the text inside, and text there carries `distance`.
- **Placement:** it is described into the `base` layer, under every popup, and is never
  focusable. It is a label over the world, not a control.

**What the kernel does not do:** it never sees a camera. The game decides where and how large,
and the kernel draws it there. Text depth-tested in the 3D world is M144's (§1).

## 12. The samples and the mod

**The court, on Metal and Windows/Vulkan:**
- **The screens are layouts:** `court:layouts.title`, `pause`, `ended`, `options` and
  `controls` live in a new `layouts.fdt`.
- **Run by `ui.Screen`:**
  - the HUD stays code;
  - `menus.zig` keeps its screens and commands, but loses `focused` and the row arithmetic;
  - `hud.zig` loses the menu drawing it held.
- **Navigation:** `app.uiNav` builds `Nav` from `court:action.menu.*`; `walk.pause` remains the
  game's own back.
- **Popups:** the output row becomes a dropdown. Quit, and restart from the pause screen, ask in
  a modal with Yes and No.
- **Tooltips** explain sensitivity, invert and the output.
- **Motion:** transitions are on.
- **The world:** each unlit beacon carries an anchored label, its `court:text.main` "Light"
  prompt, sized by distance and faded past 12 m.
- **The scripted play** (`FOUNDRY_COURT_SCRIPT`) navigates every screen, and both modals, by
  actions, with `dt` 0 so its replay stays exact. It reports every layout's `Screen.report()`
  at exit and fails on a missing binding or a dropped glyph.

**`compact`,** a content-only mod in `samples/court/testdata/mods/`:
- **What it does:** it overrides `court:layouts.options` alone, putting the audio rows and the
  look rows into two columns.
- **What it proves:** the court runs it with no code change. Focus order follows its new
  description order, and every binding still lands.

**The sandbox (2D), on Metal and Windows/Vulkan.** M43's text panel gains:
- **A paragraph:** one Latin-1 paragraph wrapped at a width the arrow keys change, in all three
  alignments.
- **Notes:** a six-row `textArea` with selection, the clipboard and undo.
- **A magnified title:** distance glyphs, its scale swept every frame by `ui.animate`. Its
  `Stats.glyphs_rasterized` must stop rising after the first second, which proves one raster
  serves every scale.

## 13. Platforms and verification

### 13.1 Platform assessment

**Metal (the M5):**
- **New shader:** `glyph_sdf.metal`.
- **Readback:** the distance-glyph frame is pinned by hash, beside M43's.
- **Clipboard:** SDL's, over `NSPasteboard`.

**Vulkan on Windows (the Arc A750):**
- **New shader:** `glyph_sdf.frag.glsl` and its SPIR-V. The frame is compared with Metal's
  within 3/255 a channel and pinned, as M43 Step 7 did.
- **Shortcuts:** the clipboard chords are Ctrl-based, which proves the platform's choice of
  modifier.
- **Double-click:** the OS's click count.

**This milestone needs the PC.**

**Linux:** no Linux-specific code is written. The clipboard and the click count are SDL's on
every desktop, and X11's and Wayland's clipboards are behind SDL alone. So by `3d.md` §10.2's
trigger no Linux run is due. `vulkan-check` for Linux and the null cross-check cover the build,
and M45's Step 10, the next Linux session, will meet M44's code as part of its own build.
- **Revisit if:** a Foundry change has to name X11 or Wayland to make the clipboard or the
  click count work.

**The PC's limits:** `-j2`, below-normal priority, a clone, and windowed runs by scheduled task.

### 13.2 Verification

**Kernel unit tests, with no device or window:**
- Layers: a later-described base button under an open popup is not hot.
- Modals block focus and capture.
- Popups flip and clamp.
- Tooltip delay counts `dt`.
- Double-click comes from `clicks`.
- Tab order wraps.
- Directional navigation works in a column, a row, a 3×3 grid and around a gap.
- `left`/`right` are consumed by a focused slider, stepper and radio group.
- `back` closes the topmost popup before reaching the game.
- Focus returns to a popup's opener.
- The focus ring shows after navigation and hides on pointer motion.
- `focus_follows_pointer` works, and a resting pointer does not hold the focus.

**Text:**
- **Exact:** the drift corpus at three widths and three alignments, both font kinds.
- **Break rules:** an overlong word breaks, a space run is consumed at a break, and no kerning
  is applied across a break.

**Editing:**
- caret by word, line and page;
- shift-selection and drag-selection;
- double-click word selection;
- paste validation: control bytes stripped, newlines kept in an area and dropped in a field;
- copy and cut fill `copied`;
- undo merges typing and is cleared on focus loss;
- a 64 KiB refusal, and invalid UTF-8 in the buffer is repaired, as `textField` does.

**Motion:**
- Zero `dt` jumps.
- Each ease's midpoint is exact.
- A closing popup takes no input.
- `ui.animate` is swept with its id.

**Layouts:**
- Every refusal of §9.2, by name, in `fpack` and at load.
- The box layout is checked against hand-computed rectangles for `fit`, `fill` by weight, the
  aligns, `justify between`, grids, overlays and anchors.
- Ids survive a reorder and change on a rename.
- The runner's binding report counts missing and unused bindings.
- A reload re-lays a screen and keeps focus by name.

**Distance glyphs:**
- The threshold reproduces coverage within a texel.
- Per-glyph hashes are pinned.
- On Metal and on Vulkan, the sandbox's distance frame is pinned, and Vulkan's is within 3/255
  of Metal's.

**Samples:**
- The court's scripted play, through every screen and modal by actions, its replay matching
  and nothing missing or dropped.
- `compact` loaded, the same script passes.
- The sandbox's 900 frames, the rasterized count flat after warm-up.
- Each under validation on the PC.

**Budgets (ReleaseSafe):**
- **The options screen** (about 40 nodes, measured, placed and run): at most **0.25 ms** p95
  a frame on the M5 and **0.5 ms** on the A750's host. *Revised 2026-11-20 at Step 10, by the
  owner's decision, from 60 µs and 120 µs: the screen's work is 11 µs p95 hot, but read paced,
  as every budget is, the processor idles between frames and the same work measures 0.14 to
  0.15 ms (the Step 10 Resolution).*
- **One 48-px distance glyph:** generated in at most **0.5 ms** on the M5.

Both are measured by the court's and the sandbox's own timing lines.

**Guards:** each new refusal and each pin is broken once and seen to fail (the step skill's
rule).

## 14. Decisions acceptance fixes

Each is recommended as written.

| # | Choice | Where |
| --- | --- | --- |
| 1 | M44 is one milestone, run alone (ADR-0091), in thirteen steps; no split is needed under ADR-0060 | §15 |
| 2 | Wrapping and alignment live in the one shared text walk; Latin break rule only, with justify, bidi and dictionary hyphenation going to M145 | §3, ADR-0098 |
| 3 | Three layers (`base`, `popup`, `tooltip`) in the draw list, concatenated at `end`, with hot resolved top layer first; the walker is unchanged | §4, ADR-0097 |
| 4 | Double-click comes from the OS's click count, which `platform` reads from SDL; the kernel has no timer | §4 |
| 5 | Navigation comes from a `Nav` intent struct the host fills (`app.uiNav` from named actions); `ui` never imports `input` | §5, ADR-0097 |
| 6 | Tab and Shift+Tab are read from the snapshot, since a chord is not an action until M146 | §5 |
| 7 | Directional navigation is geometric (a 45° cone, along plus twice across, ties by description order); tab order is description order | §5 |
| 8 | The focus ring shows only after navigation; `focus_follows_pointer` is the host's switch | §5 |
| 9 | Transitions are stepped by a caller-supplied `Input.dt`; zero jumps; nothing reaches a tick; the caret keeps frames | §6, ADR-0097 |
| 10 | `foundry:ui_theme` v3 adds transitions, tooltip settings and `focus` and `scrim` colours; new part names are additive. This answers ADR-0041's "animation" revisit clause additively | §6 |
| 11 | The widget set gains `paragraph`, `dropdown`, `radioGroup`, `stepper`, `progress`, `imageButton` and `textArea`, each with an `In` form | §7 |
| 12 | The clipboard crosses the seam as data (`Input.paste` in, `Context.copied` out); `platform` gains `Clipboard` | §8 |
| 13 | Undo is per focused editor, 64 merged entries, cleared on focus loss; editor-wide undo is M104's | §8 |
| 14 | `foundry:ui_layout` is a flat node list with parents named earlier, in the kinds and fields of §9.1; a failed layout warns and draws nothing | §9, ADR-0096 |
| 15 | A layout's text is a literal or an `@binding` the game fills, and M46 adds table keys additively | §9.4 |
| 16 | Content widget ids are `Id.child(Id.ofContent(layout), node name)`, answering `ui.md` §14: derived from, never equal to, a content ID | §9.5, ADR-0096 |
| 17 | A two-pass box layout (`fit`, points, `fill` by weight, align, justify, anchor) in `ui/box.zig`; the cursor regions stay | §9.6 |
| 18 | `ui.Screen` binds by node name for one frame and reports missing and unused bindings; the game keeps policy, the layout takes placement and focus | §10 |
| 19 | Distance glyphs: 48 px base, 8 px spread, generated by Foundry from M43's contours, in pages of the same array, by a `glyph_sdf` pipeline, above 72 px or when flagged | §11, ADR-0098 |
| 20 | Anchored widgets are screen-space regions at a point the game projects; UI depth-tested in the world is M144's | §11.3 |
| 21 | The court's five screens become layouts with a dropdown, two modals, tooltips, transitions and beacon labels; `compact` re-lays options; the sandbox gains a paragraph, notes and a magnified title | §12 |
| 22 | No Linux run: nothing Linux-specific is written. The PC is needed for Vulkan | §13.1 |
| 23 | Nothing new in the table; M48 publishes layouts, navigation, layers, the new widgets, editing, wrapping, distance text and motion, and its row gains them at the close | §1, §16 |
| 24 | Budgets: the options screen at most 0.25 ms p95 on the M5 and 0.5 ms on the A750 host (revised at Step 10 from 60 µs and 120 µs); a distance glyph at most 0.5 ms | §13.2 |
| 25 | The court's `menus.zig` focus and `hud.zig`'s menu drawing are replaced, not kept beside the layouts | §12 |

Once these are accepted, nothing blocks Step 1.

## 15. Implementation order — thirteen steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit.
There is no automatic chaining.

### Step 1 — `render2d`, `ui`, `app`: wrapping and alignment
§3:
- `TextOptions.wrap_width` and `alignment` in both walks;
- the `Measurer`'s and `FontMetrics`' matching measures;
- `TextCommand`'s fields and the walker's pass-through;
- `ui.paragraph`;
- the extended drift corpus and the Metal readback of a wrapped, centred paragraph.

**Exit:** the corpus measures exactly as it draws at three widths and three alignments for both
font kinds, and the paragraph's frame is pinned on Metal inside its measured box.

### Step 2 — `platform`, `ui`: layers, popups, modals, tooltips and double-click
§4: the three layers and per-layer hot, `beginPopup`, `beginModal`, `tooltip`, `MouseState.clicks`
and `Interaction.double_clicked`. `Input.dt` arrives here, for the tooltip delay alone. Tests as
§13.2 lists.

**Exit:** a later-described base button under an open popup is not hot, a modal blocks
everything below it, and a tooltip appears after its delay in `dt` and never takes input.

### Step 3 — `ui`, `app`: focus and navigation
§5:
- `Nav` and focusable registration;
- tab and directional order;
- consumed intents;
- `back` and `backRequested`;
- focus scopes and their return;
- the ring's visibility and `focus_follows_pointer`;
- `app.uiNav` with `UiNavActions`.

**Exit:** a column, a row, a 3×3 grid and a popup are navigated by `Nav` alone in unit tests,
and `app.uiNav` turns a real action map's presses into `Nav`.

### Step 4 — `ui`, `asset`, `app`: transitions and theme version 3
§6:
- `ui.Motion` and `ui.animate`;
- the eases;
- control colour blends;
- the popup fade and the screen `enter`;
- `foundry:ui_theme` v3's fields and colours, the new part names and its refusals;
- v1 and v2 unchanged.

**Exit:** with `dt` zero every frame equals Step 3's draw list exactly, and with `dt` set each
transition reaches its target in its theme duration.

### Step 5 — `ui`: the widget set
§7:
- `dropdown`, `radioGroup`, `stepper`, `progress` and `imageButton`;
- the slider's stepping and skinned parts;
- each navigable and skinned, each with its `In` form.

**Exit:** each widget is driven by pointer and by `Nav` in unit tests, skinned and flat, and its
draw list checked.

### Step 6 — `platform`, `ui`, `app`: multi-line editing
§8:
- `textArea`;
- selection in both editors;
- `Clipboard`, `Input.paste` and `Context.copied`;
- the paste chords per platform;
- per-editor undo;
- the 64 KiB limit.

**Exit:** §13.2's editing tests pass, and the debug overlay's existing text fields behave as
before with no change at their call sites.

### Step 7 — `asset`, `author`, `app`: `foundry:ui_layout`
§9.1 to §9.4:
- the schema, registered beside the theme;
- `fpack` refusing each malformed layout at its line;
- `app.resolveUiLayout` into `ui.Layout`;
- reload resolving it again.

**Exit:** every refusal of §9.2 is named in `fpack` and at load, and a real registry resolves the
court's options layout into the expected node array.

### Step 8 — `ui`: the box layout and the screen runner
§9.5, §9.6 and §10:
- `Id.ofContent` and derived ids;
- `ui/box.zig`'s two passes;
- `ui.Screen` with its bindings, repeats and report.

**Exit:** the box layout matches hand-computed rectangles for every field, ids survive a reorder
and change on a rename, and a screen run with a missing binding reports it.

### Step 9 — `asset`, `render2d`: distance glyphs and anchored widgets, on Metal
§11:
- the generator and its threshold proof against coverage, with per-glyph pins;
- distance pages, the cache's kind and `glyph_sdf.metal`;
- the 72 px threshold and the `distance` flag;
- `ui.beginAnchored`.

**Exit:** the threshold reproduces coverage within a texel for both corpora, and a magnified
"AV" frame is pinned on Metal.

### Step 10 — the court, on Metal
§12's court:
- `layouts.fdt` and `ui.Screen` on every screen;
- `app.uiNav`, the dropdown, both modals, tooltips, transitions and beacon labels;
- `menus.zig` and `hud.zig` reduced;
- the scripted play through every screen by actions;
- `compact`.

The owner plays it.

**Exit:** the scripted play passes with and without `compact`, its replay matching and nothing
missing or dropped, within the options budget on the M5, and the owner has played it.

### Step 11 — the sandbox, on Metal
§12's sandbox: the paragraph in three alignments, the notes area, and the magnified title whose
rasterized count goes flat. `dist` staging for both samples.

**Exit:** 900 frames with no glyph dropped and the rasterized count flat after warm-up, and both
samples stage and run relocated.

### Step 12 — Windows/Vulkan
On the PC:
- `glyph_sdf.frag.glsl` and its SPIR-V profile;
- the distance frame compared with Metal's within 3/255 and pinned;
- the bar under validation;
- `scripts/m44/` in M43's shape;
- windowed from a relocated read-only install, each also under validation:
  - the court's scripted play with and without `compact`;
  - the sandbox's 900 frames;
- the Ctrl clipboard chords and the OS click count, by a person or the script.

**Exit:** the Vulkan frames are within tolerance and pinned, every windowed run is clean under
validation, and the budgets hold on the A750.

### Step 13 — Close M44
Resolve every discrepancy in the documents this changes, each by a dated note:
- **`ui.md`:** §3 (derived ids), §5 (the box layout beside the regions), §6 (layers), §14 (keyboard
  navigation, multi-line editing and content ids answered), and §15;
- **ADR-0024 and ADR-0041:** decision 5 answered, and its animation revisit;
- **`text.md`:** §14;
- **`input.md`:** §15's navigation item;
- **`render2d.md`:** the distance pipeline.

Then:
- **Records:** move ADR-0096 to ADR-0098 to Accepted and into `CLAUDE.md` §4.1, and add §4.3's
  `ui`, `render2d`, `asset` and `platform` additions and §9's row.
- **The roadmap:** M48's and M146's rows gain their items.
- **Indexes and state:** `AGENTS.md`'s runs, the design index and `PROJECT_STATE.md`.
- **Cleanup and tag:** clean the PC and the Mac's scratch, and tag `m44`. Push when asked.

Stop: M45 resumes at its Step 10.

**Exit:** every document names M44 complete, and nothing names a contract the code does not have.

## 16. What stays open, deliberately

Each item names the milestone that owns it (rule 17).
- **The table:** layouts, navigation, layers, the new widgets, editing, wrapping, distance text
  and motion: **M48**.
- **A visual layout editor:** **M114**.
- **String tables in layouts:** **M46**, a third form of `text` (§9.4).
- **Justified and bidirectional text, dictionary hyphenation, breaking without spaces, and
  IME:** **M145**.
- **Reading the focus list aloud:** **M146**.
- **Docking, tables, a colour picker, drag-and-drop between widgets, and editor-wide undo:**
  **M104**.
- **UI depth-tested in the 3D world:** **M144**.
- **Touch, and a press already inside a control:** **M139**.
- **Multi-channel distance fields:** **M122**, the look-only redesign. Single-channel fields
  round sharp corners at large magnification, and that is a judgement about appearance.
  - **Revisit sooner if** the court's title or a beacon label shows visibly rounded corners to
    its owner at its largest size.
- **The 72 px threshold and the 48 px base:** a `Config` default.
  - **Revisit if** a sample's text visibly changes weight where it crosses the threshold, or a
    distance glyph's edge shows its texels at the sandbox's largest scale.

## Resolution — Step 1: wrapping and alignment (2026-11-19)

**What exists now:**
- **`render2d.TextOptions`** gains `wrap_width` (world units; zero, negative or non-finite wraps
  nothing) and `alignment` (`render2d.TextAlignment`: left, center, right).
- **Both walks:** `Layout` and `FaceLayout` plan their lines through one `scanLine`, which is the
  whole break rule. Each walk lends it a `Probe`, a copy of its line state that advances exactly
  as the walk does, so a line measures exactly as it draws. `measureText` and `measureFace`
  report the box.
- **The kernel:** `ui.Wrap` (a width and a `ui.TextAlignment`) and `FontMetrics.measureIn`. The
  grid repeats the rule by arithmetic; a face's `Measurer.measure` takes the wrap and walks
  `FaceLayout` itself.
- **The draw list:** `TextCommand.wrap` and `DrawList.addTextIn` carry the wrap, and the walker
  passes it to `render2d` unchanged (`wrapInto`).
- **The widgets:** `ui.paragraph` and `ui.paragraphIn`.

**Sharpened in the design:**
- **When a walk plans its lines:** only when it wraps or aligns. Otherwise it keeps its single
  pass, so every existing string draws byte for byte as before. The old corpus and M43's pinned
  glyph frame are unchanged.
- **Spaces:**
  - A run of spaces becomes a break only after a non-space glyph on the line, so a paragraph's
    indent stays and is never a break.
  - Only a glyph after an inked glyph may overflow, so a line always holds at least one glyph
    and the walk always advances.
  - Spaces before a hard break still count in the line's width, as they did unwrapped.
  - Spaces consumed at a soft break are not drawn.
- **Alignment offsets** are rounded *down* to whole font pixels (`TextOptions.scale` world units),
  not to the nearest. This keeps glyphs on their raster grid, and no line can leave the box
  that measured it.
- **The measured width:**
  - left-aligned text reports its widest line;
  - aligned text reports its box (the wrap, or the widest line), wider only when one glyph is
    wider than the wrap.
- **A space at a break:** `scanLine`'s overflow test uses the glyph's right edge after its
  advance. So "aa bb" exactly fills a width of 40, and a trailing space never forces a break.

**Proved:**
- **The bitmap drift corpus,** M43's strings plus nine paragraphs (runs of spaces, hyphens, an
  overlong word, an indent, a hard break, Latin-1):
  - measured by kernel and renderer at widths 17, 40 and 96, in all three alignments, four cells,
    two letter spacings and three scales;
  - identical in every case, and every placed glyph inside the box.
- **A face:** the same strings in the court's test face at window scales 1 and 2, kernel against
  `measureFace` exactly, every sprite the walker draws inside the box.
- **Unit tests:** in `render2d` and `ui`, for spaces, overlong words, hyphens, indents, hard
  breaks, widths that are not positive numbers, centring rounded down, and no kerning across a
  break.
- **On Metal:** "AA A AAA" at 20 px in 40, centred, reads back as "AA", "A" and "AAA". Every
  lit pixel is inside its measured 40 × 60 box, each line's ink is centred within two pixels,
  and the frame is pinned at `0xe73d783b2f1e473b`. Vulkan's pin is Step 12's.

**Guards broken, each failing:**
- kerning kept across a break (the face wrap test);
- the kernel's break at `>=` instead of `>` (four tests);
- the offset rounded to nearest (the drift corpus and the alignment test);
- the bitmap walker dropping the wrap (the walker test). That test's first draft assumed a
  sprite's position was its top-left, and it now compares against the first glyph.

**Bar:**
- **Tests:** null 3,322/3,332 (ten skips), Metal 3,337/3,358 (21 skips).
- **Checks:** all four `check` variants, `fdt-check`, and `vulkan-check` for Windows and Linux.
- **Runs:** the four samples' thirty-frame headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 182/185.

## Resolution — Step 2: layers, popups, modals, tooltips and double-click (2026-11-19)

**What exists now:**
- **`platform`:**
  - `MouseButtonEvent.clicks`, SDL's count on a press;
  - `MouseState.clicks`, the count of the frame's last primary press, an edge cleared each
    `capture`. A backend that cannot count still clicks once.
- **The draw list:**
  - `ui.Layer` (`base`, `popup`, `tooltip`) and `DrawList.beginScope` and `endScope`, each scope
    with its own commands and its own clip stack;
  - `finish`, called by `Context.end`, which joins the scopes after the base, popups in the
    order begun and then tooltips. `items()` stays one array, and the walker is unchanged.
- **`Context`:**
  - `openPopup`, `closePopup` and `isPopupOpen`, the open state kept in widget state;
  - `pushPopup` and `popPopup`, at most eight deep;
  - `rank` (how many popups are open around a widget), with `next_hot_rank` and `block_rank`,
    so hot is resolved top layer first;
  - `Interaction.double_clicked`;
  - `Input.dt`, and the hover timer that a tooltip reads.
- **`ui/popup.zig`:** `place` (below or to the right, flipped, clamped), `beginPopup` and
  `endPopup`, `beginModal` and `endModal`, and `tooltip`.
- **Style and skin:** `tooltip_delay`, `tooltip_width` and `scrim` on `Style`, defaulted until
  theme v3 sets them at Step 4. The skin gains `popup` and `tooltip` parts now, because this
  step draws them; part names were already additive.

**Sharpened in the design:**
- **A popup's size is the caller's,** passed to `beginPopup`. Immediate mode knows the size
  before the contents only when the caller does, and a dropdown does (its rows times the line
  height).
- **The press that closes a popup is not eaten.** It reaches whatever it lands on, as every
  press does, because hot was resolved last frame and the screen widget under it is hot. A
  caller that must swallow it uses a modal.
- **The anchor rectangle never closes its popup,** so the opener can toggle it (a dropdown's
  second click closes its list) without the outside press reopening it.
- **Nested popups:** a press inside a popup opened from within one counts as inside its parent.
  This is found as the inner popups end first, before their parent's `endPopup` decides.
- **Modals:** a modal blocks every rank below it, and sets both `wantsPointer` and
  `wantsKeyboard`. Nothing under it can be pressed, because nothing under it is ever hot.
- **`tooltip(ctx, text)` takes no id:** it attaches to the last widget `interact` answered,
  which removes a way to name the wrong one.
  - **When it shows:** only while that widget is hot and has been for `tooltip_delay` seconds
    of `dt`.
  - **Without time:** with `dt` zero it never shows, so scripted runs stay exact.
  - **Focus:** showing a tooltip for the focused widget is Step 3's.
- **Popup open state is touched** each time an open popup is described. That stops the sweep,
  which ages entries untouched for ten seconds, from closing a popup that stays open longer.

**Proved:** kernel tests with no device:
- placement, flipping and clamping;
- a later-described screen button under an open popup is neither hot nor pressed, and the popup
  paints last;
- a popup's empty space holds the pointer;
- presses outside, on the anchor and inside;
- a press in a nested popup keeps its parent open;
- a modal holds everything below it, dims the screen, is centred, survives a press outside, and
  lets go when closed;
- a ninth nested popup is refused;
- tooltip timing in eighth-second frames, none with time stopped, the wait reset by leaving, and
  a tooltip near a corner kept on screen and wrapped to 272;
- double-click by the platform's count on the same widget only;
- the platform's clicks as a one-frame edge;
- the draw list's scopes joining in layer order with their own clips.

**Guards broken, each failing:**
- the popup rank ignored;
- the block rank ignored (two tests);
- the anchor treated as outside;
- no propagation to the parent;
- double-click on any widget;
- no tooltip delay;
- clicks never cleared;
- a press closing a modal.

**Bar:**
- **Tests:** null 3,334/3,344 (ten skips), Metal 3,349/3,370 (21 skips).
- **Checks:** all four `check` variants, `fdt-check`, and `vulkan-check` for Windows and Linux.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 182/185.

## Resolution — Step 3: focus and navigation (2026-11-19)

**What exists now:**
- **`ui.Nav`** in `Input`.
- **`Context.focusable(id, bounds, interaction)`:** every widget that can be acted on calls it
  after `interact`, and it returns a `ui.Focus`, focused and accept.
- **`Context.takeNav(id, intent)`:** a focused widget takes an intent for itself.
- **Other calls:** `setFocus`, `beginEditing`, `endEditing` and `isEditing`; `backRequested`;
  `focus_follows_pointer`.
- **`navigate` at `end`,** which does all of this:
  - tab order;
  - geometric directions;
  - entering and leaving a popup's scope, with the focus given back to the widget it left;
  - `back` closing the innermost popup.
- **The ring:** drawn just outside the focused widget while it shows, from the skin's new
  `focus` part or the style's new `focus` colour (the accent when null).
- **Tooltips** now also show for the focused widget, under it, after the same delay.
- **`app.uiNav(frame, snapshot, UiNavActions)`.**
- **Focusable widgets:**
  - `button`, `checkbox`, `slider`, `sliderInt`, `collapsingHeader`, `textField`, each tab and
    `selectable`;
  - not labels, images, scrollbars or reorder grips.

**Sharpened in the design:**
- **Focus and editing are now two things.** `editing` is the field taking typing and the arrows.
  - **How it starts:** a press begins editing at once. Navigation only arrives, and `accept`
    begins editing, so a pad passing over a field never types into it.
  - **How it ends:** `accept` again, `back` (which goes no further), or focus leaving.
  - **`wantsKeyboard`** follows editing, not focus.
  - **Two tests changed:** they set the focus directly and expected typing, so they now begin
    editing. This is the intended change, not a regression.
- **The ring is drawn while widgets describe themselves,** so it lags focus moved at `end` by
  one frame, as `hot` does. It sits outside the widget, so no fill covers it.
- **Focus visibility is decided in `begin`:** a moved pointer hides the ring, and an intent shows
  it, the intent winning when both happen.
- **Slider steps:** `slider` steps a twentieth of its range and `sliderInt` steps one. An
  explicit step is Step 5's, with the layout's `step`.
- **Scope:** navigation runs only among the highest-ranked focusables registered this frame (the
  innermost popup's), so the screen behind an open popup or modal cannot be reached.
- **A press on nothing** clears focus and editing, as it always cleared focus.

**Proved:** kernel tests with no device:
- a column walked both ways with nothing past its ends;
- tab order wrapping both ways;
- a row;
- a 3×3 grid moving straight, and crossing a gap;
- a far-off widget outside the cone not counting as below;
- a focused slider taking left and right while accept clicks a button;
- `back` closing a popup before reaching the game;
- a popup taking the focus, keeping it from the screen, and giving it back;
- the ring shown by navigation and hidden by the pointer;
- `focus_follows_pointer`, with a resting pointer not holding the focus;
- a field passed over, edited by accept, holding its arrows and let go by back;
- a focus tooltip under its widget.

`app.uiNav` turns an evaluated frame's presses and Tab or Shift+Tab into `Nav`.

**Guards broken, each failing:**
- the cone;
- taking without consuming (two tests);
- focus not given back;
- `back` skipping the popup (two);
- the ring never hidden;
- a resting pointer holding the focus;
- navigation starting an edit;
- no tooltip on focus. Its first mutation was a compile error and was redone.

**Bar:**
- **Tests:** null 3,346/3,356 (ten skips), Metal 3,361/3,382 (21 skips).
- **Checks:** all four `check` variants, `fdt-check`, and `vulkan-check` for Windows and Linux.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 182/185.

## Resolution — Step 4: transitions and theme version 3 (2026-11-20)

**What exists now:**
- **`ui.motion`:** a store beside `state.Store`, keyed by `ui.Id` and swept by the same age
  rule. Each value moves from where it is toward a target over a duration, on `ui.Ease`
  (`linear`, `out_cubic`, `in_out_cubic`), stepped by `Input.dt`.
  - **One step a frame:** a new `Context.serial` counts frames begun, so a value asked for
    twice in a frame moves once.
  - **Jumps:** a `dt` or duration of zero, below zero or not finite jumps to the target.
  - **No allocation failure:** if the map can't grow, the value is its target.
- **Calls:**
  - `Context.animate` and `animateFrom`;
  - `ui.animate` for a game's own value;
  - `appear` and `disappear`, a 0-to-1 arrival that can be forgotten so it plays again;
  - `restartMotion`;
  - `blendFill`.
- **Control colours:** every flat fill now blends instead of switching: button, checkbox,
  slider tracks, header rows, field, scrollbar thumb, tabs and selectable. The blend runs toward
  hot over `hover` and toward pressed over `press`. With `dt` zero, the blend returns exactly the
  colour the state names, because `mix` returns its ends exactly.
- **Popups and modals:** they fade in over `popup` and rise `Style.popup_rise` (6) points into
  place, and a modal's scrim fades with it.
  - **Fading again:** `openPopup` forgets the arrival when the popup was closed, so each
    opening fades in again.
  - **Closing:** it is immediate, as designed.
- **Tooltips:** fade and rise the same way, and are forgotten while hidden, so each showing
  fades in.
- **`ui.beginEnter(ctx, id, enter, bounds)` and `endEnter`,** with `ui.Enter` = `none`, `fade`
  or `slide_up`:
  - the screen fades over `screen`, and `slide_up` also starts `Style.screen_rise` (24) points
    low;
  - the screen is laid out in the returned bounds;
  - Step 8's runner calls it with the root's `enter`.
- **Fades nest:** `Context.fade` is the product of the fades open (`pushFade`/`popFade`), and a
  disabled scope multiplies it by `disabled_alpha` instead of replacing it.
- **`ui.Transitions` on `Style`:** defaults `0.08 0.05 0.12 0.18`.
- **`foundry:ui_theme` version 3:**
  - four optional top-level fields: `transitions { hover press popup screen }`,
    `tooltip { delay width }`, and `focus` and `scrim`;
  - v2 is now frozen as `ui_theme_v2`, and v1 is derived from it;
  - `app` sets each onto the style;
  - **refused by name:** a transition or tooltip delay outside 0 to 10 seconds, and a tooltip
    width that is not positive.
- **Skin parts:** the §6 widget part names (`dropdown` … `stepper_right`) were added to
  `ui.SkinPart`, so a theme may name them now.

**Sharpened in the design:**
- **The colours are top-level fields, not two more inside `colors`.** A nested block's shape is
  part of its field's type, and `data`'s additive check compares types whole, so `colors` cannot
  grow without breaking every compiled package. The design's "two colours" stand. Their place is
  `focus 0x…` and `scrim 0x…` beside `colors`.
- **A skinned part still switches.** A nine-slice image cannot be blended, so a themed button
  changes patch at once and only flat fills blend. Blending patches would need a second image
  command per control. No game asks for it, and nothing in §6 does.
- **The rise moves only what is drawn.** The popup's recorded bounds, used for the pointer,
  stay at their place, so for those 0.12 seconds a click is judged against where the popup is
  going.
- **The court's font test pinned the theme's schema version at 2.** Packages now carry
  version 3, so the pin moved to 3. No record bytes the court reads changed.

**Exit, proved:** `ui/motion_tests.zig`, with no device:
- **`dt` zero:** a scene with every moving thing, described with `dt` zero, equals the same
  scene with every transition off, command for command, through hover, leaving and press. The
  scene has a button, checkbox, tabs, row, popup, modal with scrim, tooltip and a sliding
  screen. The pressed button is exactly `control_active`.
- **Timing:**
  - a control reaches hot in exactly its hover time and pressed in its press time;
  - a popup fades and rises over its time, is gone the frame after it closes, and fades in
    again when reopened;
  - a modal's scrim fades in;
  - a tooltip fades in each time it shows;
  - a screen slides up over its time, once, and again after `disappear`;
  - a fade nests inside a disabled scope.
- **Motion's own tests:** the eases' ends, a value reaching its target in its duration,
  stepping once a frame, turning back from where it is, and forget and sweep.
- **Theme:** a v3 theme resolves its fields with defaults filled in, a v1 theme keeps the
  kernel's defaults, and four bad values are each refused by name. The schema registers over
  v1 and v2 in either order.
- **Step 3's tests are unchanged and pass:** they run at `dt` zero, or check text and
  rectangles.

**Guards broken, each failing:**
- zero `dt` not jumping (six tests);
- hover switching instead of blending;
- the popup not fading (two);
- a reopened popup not fading again;
- a disabled scope dropping the fade;
- a tooltip fading only once;
- nothing rising (two);
- no upper bound on seconds;
- v3's transitions ignored.

**Bar:**
- **Tests:** null 3,359/3,369 (ten skips), Metal 3,374/3,395 (21 skips).
- **Checks:** all four `check` variants, `fdt-check`, and `vulkan-check` for Windows and Linux.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 183/186.

## Resolution — Step 5: the widget set (2026-11-20)

**What exists now** (`ui/controls.zig`, exported from `ui`):
- **`dropdown(ctx, id, options, selected) usize` and `dropdownIn`:**
  - A click or `accept` opens a popup list below it, and a second click closes it.
  - The list is a column of `selectable` rows, sized to them.
  - The focus starts on the chosen row; `up` and `down` move it, and `accept` or a click
    chooses and closes.
  - `back` or a press outside closes without choosing. The focus goes back to the dropdown.
  - **Parts:** `dropdown` and `dropdown_open`. Flat, it is the control fill and a dim square
    at the right.
- **`radioGroup(ctx, id, options, selected, axis) usize` and `radioGroupIn`:**
  - **One focus stop:** focused, `left` and `right` move along a row, or `up` and `down` along a
    column, stopping at the ends.
  - **The pointer:** each option takes it, and a press focuses the group.
  - **Parts:** `radio_on` and `radio_off`. Flat, a square with an accent mark.
- **`stepper(ctx, id, options, selected) usize` and `stepperIn`:**
  - The value sits between two arrows, each one line high.
  - A click on an arrow, or `left` and `right`, moves one option, wrapping at the ends.
  - **Parts:** `stepper_left` and `stepper_right`, with the centre drawn as a `field`. Flat, each
    arrow has a small mark at its outer edge.
- **`progress(ctx, fraction)` and `progressIn`:**
  - A track and a fill from the left. The fraction is clamped, and NaN is empty.
  - Never focusable, never hot.
  - **Parts:** `progress_track` and `progress_fill`, else the control colour and the accent.
- **`imageButton(ctx, id, source, text) bool` and `imageButtonIn`:**
  - A button showing an image, at its pixel size times the skin's `patch_scale` (one without a
    skin), shrunk to fit inside the padding and never stretched.
  - The image is centred alone, or at the left with the label after it.
  - **Parts:** the button parts.
- **Sliders:**
  - `sliderStepped` and `sliderIn` take an explicit `step`. A drag lands on `min` plus whole
    steps, and `left` and `right` move one step. A step that is not a positive number keeps
    Step 3's twentieth of the range with a free drag, so `slider` is unchanged.
  - `sliderIntIn` takes an integer step (below one is one).
  - **Skinned:** `slider_track` draws the row in place of `field`, and `slider_thumb` is drawn at
    the value, as wide as its image times the skin's scale, in place of the accent fill.
- **`Context.focusWhenOpened(id)`:** which widget gets the focus when the next popup takes the
  stage, if it is in it. It is forgotten once a popup has opened. This is how a dropdown starts
  on its choice while the focus still goes back to the dropdown.
- **Shared helpers:** `widget.zig`'s drawing helpers (`fillFor`, `drawPart`, `firstPart`,
  `drawText`, `inset`, `markerSide`, `squareIn`) are now `pub` for `controls.zig`, so there is
  one drawing path rather than a third copy.

**Sharpened in the design:**
- **A group is one focus stop.** A radio group and a stepper register their whole rectangle once
  and take their arrows. Their options and arrows take only the pointer. A press on one focuses
  the group, so a pad continues from where the mouse acted. In a disabled scope the group is not
  focusable, as any widget is not.
- **No glyph literals.** The kernel contains no strings (ADR-0024), so a flat stepper's arrows
  and a flat dropdown's opener are small squares, not "‹" or "▾". A theme draws real ones with
  its parts.
- **The dropdown's list does not scroll.** It is as tall as its options, and the popup is kept
  inside the viewport. The court's longest list is its audio outputs. A list taller than the
  screen would need a scroll region inside the popup. That is ordinary composition, which a
  caller can do with `beginPopup` and `beginScroll`. It is not built into the dropdown, because
  no screen in §12 needs it.
- **`imageButton`'s scale** is the skin's `patch_scale`, the theme's one statement of how big an
  atlas pixel is. A game wanting another size passes bounds to `imageButtonIn`.

**Exit, proved:** `ui/controls_tests.zig`, with no device, drives each widget by pointer and by
`Nav`, flat and skinned, and reads the draw list back:
- **Dropdown:** opened by a click, a row chosen by a click, and closed. Opened by accept with the
  focus on the choice, down and accept choosing, the focus back on the dropdown, and back closing
  without choosing or reaching the game. Its parts open and closed.
- **Radio group:** a click choosing and focusing, left and right stopping at the ends, a column
  by up and down ignoring right, flat marks and parts.
- **Stepper:** both arrows, wrapping both ways by `Nav`, and its parts placed.
- **Progress:** a quarter, clamped, negative and NaN, never focused, and its parts.
- **Image button:** clicked and accepted, centred at its own size, and shrunk to fit beside its
  label from the skin's parts.
- **Sliders:** a stepped slider moving by its step, a drag snapping, and a skinned track and
  thumb with no fill. An integer slider stepping by ten and snapping.
- **Disabled and empty:** disabled groups and dropdowns are not focused, and empty options
  return 0 and open nothing.

**Guards broken, each failing:**
- the dropdown not naming its focus, and `navigate` ignoring the named focus;
- a radio group running past its end, and a radio click not focusing the group;
- the stepper not wrapping;
- progress not clamped;
- a drag not snapped;
- the thumb drawn with the fill;
- the image not fitted;
- a disabled group focusable.

The last two first came out as compile errors and were redone.

**Bar:**
- **Tests:** null 3,370/3,380 (ten skips), Metal 3,385/3,406 (21 skips).
- **Checks:** all four `check` variants, `fdt-check`, and `vulkan-check` for Windows and Linux.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 183/186.

## Resolution — Step 6: multi-line editing (2026-11-20)

**What exists now:**
- **`ui/edit.zig`, one editor core for both editors:**
  - **Selection:** `State.anchor` joins `caret`, and `State.goal` keeps an area's column.
  - **Moving:** by codepoint and by word; to the drawn line's ends; by drawn line up and down,
    keeping the column through shorter lines; by page; to the whole text's ends.
  - **Selecting:** Shift extends any move, an arrow without Shift collapses a selection,
    typing replaces it, and there is select-all.
  - **Pointer:** a press places the caret (Shift extends), a drag selects, and a double-click
    selects the word or the run of spaces there.
  - **Copy, cut and paste:** copy and cut fill `Context.copied()`. The paste from
    `Input.paste` is cleaned.
  - **Undo:** undo and redo with a 64-entry history.
  - **Repairs:** invalid UTF-8 in a buffer being edited is repaired, and a buffer over 64 KiB is
    refused.
- **The keys by `ui.Shortcuts`:** an `Input` field defaulting to the build's platform.
  - **macOS:** Cmd for commands; Alt for words; Cmd with left or right for the line's ends;
    Cmd with up or down for the text's ends.
  - **Elsewhere:** Ctrl for commands and words, and Ctrl with Home or End for the text's ends.
  - **Everywhere:** Shift with Z redoes.
- **`textFieldIn`** (a field in given bounds). `textField` keeps its signature and goes through
  it, so no call site changed.
- **`textArea(ctx, id, buffer, len, rows)` and `textAreaIn`:** it wraps to its width, inserts a
  newline on Enter, scrolls by its own `scroll` and the wheel, keeps a moving caret in view,
  clips, and draws only the lines in view.
- **Line breaks for the caret:** `FontMetrics.lineAt` and `ui.LineBreak`.
  - **A grid:** by the kernel's mirror of `render2d`'s rule.
  - **A face:** by a new optional `Measurer.line`, which `app` fills with
    `render2d.faceLineAt`.
  - **`render2d`:** gains `lineAt` and `faceLineAt`, the one `scanLine` exposed.
- **The platform clipboard:** `Platform.getClipboard(buf)` and `setClipboard(text)` on every
  backend.
  - **Limits:** `platform.max_clipboard_bytes` (64 KiB) and `validClipboardText`.
  - **SDL:** through `SDL_GetClipboardText` and `SDL_SetClipboardText`.
  - **The null backend:** keeps it in memory.
- **`app.uiPaste(platform, snapshot, shortcuts, buf)` and `app.uiCopy(platform, ctx)`:** the
  host's half, reading on the paste chord and writing after `end`.
- **`Style.selection`:** the selection's colour without a skin. A skin's `selection` is used
  when there is one.

**Sharpened in the design:**
- **An area draws each line as its own run.** It does not hand the renderer one wrapped run.
  The lines come from `lineAt`, the walk's own break rule from each start, so the caret, a click
  and up or down are on exactly the lines drawn. A line drawn alone draws as it does inside the
  whole walk, because the walk starts each line's probe fresh too.
  - **The breaks are proved equal:** for the grid over the corpus and paragraphs at four widths,
    three scales and two letter spacings, and for the court's face in `ui_theme.zig`.
  - **A measurer without `line`** breaks only at newlines. It still edits correctly; it just
    does not wrap.
- **The clipboard is two `Platform` functions, not a `Clipboard` type.** That is the interface's
  shape for every other device call, and `interface.check` enforces it.
- **A press now places a field's caret at the pointer.** It used to leave the caret where it was.
  This is the intended improvement, and every existing field test passes unchanged.
- **The C1 control codes (U+0080 to U+009F) are stripped too.** They are as invisible as C0
  ones. A tab is stripped from pastes into an area as well, because Tab is navigation.
- **Undo checks before it applies.** An entry applies only if the bytes it recorded are still at
  its offset; otherwise the history is cleared and nothing changes. This covers a caller
  rewriting the buffer while it keeps the focus. The history is still forgotten whenever the
  focus leaves.
- **Any caret move ends a typed run,** so the next typing undoes on its own.
- **The history's memory is bounded:** 64 entries of at most the buffer's 64 KiB removed and
  inserted, reused rather than freed.
- **No host passes the clipboard yet.** The court is wired at Step 10 and the sandbox's notes
  area at Step 11. Until then an editor's copy and paste go nowhere, and everything else works.

**Exit, proved:** `ui/edit_tests.zig`, `edit.zig`'s own tests, the line drift tests in
`engine/tests/ui_text.zig` and `ui_theme.zig`, the null backend's clipboard test and
`app/ui_clipboard.zig`'s test cover all of §13.2's editing list:
- the caret by codepoint, word, drawn line (keeping the column through a shorter line) and page,
  and to the ends with both shortcut sets;
- Shift selection and its collapse, a drag, a double-clicked word, and a shifted press;
- a paste cleaned, with newlines kept in an area, dropped in a field, and cut to the buffer;
- copy, cut and select-all, on Ctrl and on Cmd;
- undo merging typing, redo, the history forgotten on focus loss and refused over a rewritten
  buffer, and kept to 64 edits;
- the 64 KiB refusal and a repaired buffer;
- an area's scroll, wheel, caret kept in view, and visible-only drawing.

Every earlier `textField` test, and the debug overlay's, pass with no call site changed.

**Guards broken, each failing:**
- controls kept, and a newline kept in a field (first a compile error, redone);
- typing not merged;
- the history outliving the focus, and undo into a rewritten buffer;
- the column not kept;
- a field not repaired, and an oversized buffer edited;
- nothing copied (the copy test aborts on the empty `copied`);
- a page of one line, and the caret leaving the view;
- a paste without its chord;
- the kernel's lines drifting from the renderer's;
- a history shorter than 64.

**Bar:**
- **Tests:** null 3,388/3,398 (ten skips), Metal 3,403/3,424 (21 skips).
- **Checks:** all four `check` variants, `fdt-check`, and `vulkan-check` for Windows and Linux.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 99/101, `integration-test` 184/187.

## Resolution — Step 7: `foundry:ui_layout` (2026-11-20)

**What exists now:**
- **`asset/ui_layout.zig`, the record:** `foundry:ui_layout` v1, with `root`, an optional
  `focus` and `enter`, and `nodes`, a list of nested structs. It is registered beside the theme
  in `author` (and listed in `engine_schema_names`) and in `app`'s content load.
  - **`check(fields, fault)`** is the whole of §9.2. It allocates nothing: fixed arrays of
    `max_nodes` hold names, kinds, parents, depths and child counts, so `fpack` and a load run
    it alike.
  - **`Fault`** says where: the node's index and name, and the field when one is at fault.
    `describeAt` turns that into "has a field on a node whose kind takes none (node 'back',
    field 'padding')".
  - **`header` and `node`** read the record for the resolver, `node` checking what one node
    shows alone.
- **`ui/tree.zig`, the kernel's value:** `ui.Layout`, a node array in description order with
  its root, focus and `popup.Enter`. Each `ui.LayoutNode` knows its parent, first child, next
  sibling and child count, so Step 8's passes walk it without allocating. `tree.link` fills those
  links from parents alone, for a layout code builds too. No `asset` or `data` type is in it.
- **`app/ui_layout.zig`, the resolver:** `app.resolveUiLayout(gpa, store, id, diags)` checks
  the merged record again and reads it into one arena. A layout that is missing, of another
  schema or refused is one warning, "ui layout '<id>' <why>; its screen draws nothing", and null.
  `app.UiLayoutHeld` keeps one per content generation and resolves it again when the
  generation moves, which is how a reload re-lays a screen.
- **The court's options screen as content:** `samples/court/content/layouts.fdt` holds
  `court:layouts.options`, fifteen nodes, every word a binding. The court does not draw from it
  yet; Step 10 does.

**Sharpened in the design:**
- **A size is points or a fill, spelled as two fields.** `data` has no field that is either a
  number or a word, so §9.1's "`fit`, a number, or `fill` with a `weight`" became `width` and
  `height` in points (absent is `fit`), and `fill "width" | "height" | "both"` with `weight`
  (1 by default). A size and a fill on one axis is refused (`SizeAndFill`).
- **"A box field on a kind that has none" became a per-kind table.** `fieldsOf(kind)` lists
  every field each kind takes, on top of the identity, size and place every node has. So
  `padding` on a button and `text` on a stack are both refused, at their field. A field a later
  schema version adds and this one does not know is not this check's.
- **`align` has two meanings, one word.** On a container it is the cross axis; on a label,
  paragraph or button it places the text, where `stretch` means nothing and is refused.
- **`@@` begins a literal that starts with `@`.** Otherwise no literal could.
- **The resolver takes the store, not `assets`.** §9.3 wrote `resolveUiLayout(assets, id)`. A
  layout is a record and names no texture, so unlike the theme it needs only the merged
  `data.Store`.
- **More is refused than §9.2 lists,** each named, because each would otherwise reach Step 8's
  passes as something they would have to guess about:
  - a name over 64 bytes, and a text, tooltip or image over 4096;
  - a word a field does not take (`UnknownValue`);
  - a root that names a parent, and a second parentless node;
  - a focus on a node the focus cannot rest on;
  - an anchor on a node that is neither the root nor a child of an overlay;
  - a weight or scale not above zero, a non-finite offset, a negative step, a column count
    outside 1–64, a row count outside 1–256;
  - a slider whose min is not below its max, judged against the kernel's defaults when only
    one end is written;
  - a binding with no name.
- **A parent named later is its own refusal** (`ParentNotEarlier`), distinct from one named
  nowhere, because it says how to fix it.
- **The bounds:** 513 nodes are refused; a chain 32 deep checks and one 33 deep is refused at
  its 33rd node.

**Exit, proved:**
- `asset/ui_layout.zig`'s tables refuse every §9.2 case and the additions above, naming the node.
- In `fpack`: "a malformed ui layout is refused at its line" and "fpack names every refusal of
  §9.2 at the layout's line" compile each case through the real compiler and find
  `layouts.fdt:2` and the full message.
- At load: "at load, every refusal of §9.2 is one warning that names it" resolves each case,
  and both bounds, from a store, and finds exactly one warning saying so.
- `app/ui_layout.zig` maps every field into the kernel's value, and `Held` resolves once a
  generation, again on a new one, and warns once when the record is gone.
- `samples/court/layout_tests.zig` loads the core and court packages into a real registry and
  store, resolves `court:layouts.options` and checks all fifteen nodes: names, kinds, parents,
  bindings, sizes, anchors, the sliders' numbers, child counts, root, focus and enter, with no
  diagnostic.

**Guards broken, each failing:**
Twenty, each run against the step's own suites:
- duplicate names allowed; a later parent reported as unknown; any field on any kind; children
  under a leaf; an empty scroll; depth 33;
- 513 nodes; a negative size; min above max; a size with a fill; an anchor anywhere; a second
  root; the focus on a label (first a compile error, redone); no `@@` escape;
- `fpack` not checking layouts, and a load not checking them;
- a reload not resolved again; every parent index 0 (caught by the court's test alone); siblings
  linked in reverse;
- the court's volume step changed, which at first passed: the court's test did not check the
  three volume sliders, and now does.

**Bar:**
- **Tests:** null 3,402/3,412 (ten skips), Metal 3,417/3,438 (21 skips).
- **Checks:** `zig fmt`, all four `check` variants and `fdt-check`.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 100/102, `integration-test` 184/187.

## Resolution — Step 8: the box layout and the screen runner (2026-11-20)

**What exists now:**
- **`Id.ofContent(content_id)`:** a content screen's seed, the ID's eight bytes mixed through
  `ui`'s hash from a seed of its own. `ui.Layout.seed` carries it, and `app` fills it in when it
  resolves a record. A content widget's id is `seed.child(node_name)`; below a repeat it is
  `seed.child(repeat).childIndex(i).child(node_name)`.
- **`ui/box.zig`, `box.place(layout, leaves, style, viewport, out)`:** a pure function from
  nodes, what each leaf measures (`box.Leaf`) and a viewport to a rectangle per node
  (`box.Placed`), with a repeat's stride and each node's effective visibility.
- **`ui/screen.zig`, `ui.Screen`:**
  - **Words** bind by their binding's name (`text`, `textAt` for one item of a repeat).
  - **Values** bind by node name: `slider`, `checkbox`, `choices`, `field`, `progress`, and
    `valueAt` for one item. `count` sets a repeat's items, and `visible` and `enable`
    override the layout's own flags.
  - **`run`** measures every leaf as its cursor form would, places the tree, and describes each
    widget's `In` form in its rectangle, in description order, inside `beginEnter`. A node's
    tooltip follows its widget.
  - **Results:** `clicked`, `changed`, and `item`, which item of a repeat it was. `rectOf` and
    `idOf` give a node's rectangle and id.
  - **`report`** counts what was missing and what went unused.
- **Widget pieces the runner needed:** `checkboxIn` (with `checkboxSize`), `textAreaHeight`,
  and `controls.radioSize` made public. No existing call site changed.
- **`zig build ui-test`:** the kernel's unit tests on their own, which no step had before.

**Sharpened in the design:**
- **Two passes per axis, widths first.** §9.6 wrote "measure, then place". Each axis takes
  both passes, widths before heights, so a paragraph's height is measured at the width it was
  actually placed at. That is what keeps wrapped text deterministic without a solver.
- **What absent means:** a container's `padding` is the style's (`padding.x` across,
  `padding.y` down), and its `gap` is the style's spacing. A `repeat` has no padding: its own
  box is its items'.
- **Sizes:**
  - An axis's `points` are kept.
  - `fit` is what the content measures.
  - `fill` shares what is left along a stack by weight. Across its container, `fill` takes the
    whole extent.
  - `align "stretch"` makes a `fit` child take the whole cross extent too.
  - With no fill, `justify` places the run; `between` spreads the leftover across the gaps.
  - `min_width` and `max_width` bound every width, a fill's share included; a share cut by
    `max_width` is not handed to the others.
- **Leaves that span:** a separator, a progress bar and a text area take their container's
  cross extent when `fit`, as their cursor forms take the region's width (`Leaf.across`).
- **Grids:** each column is as wide as its widest child, and each row as tall as its tallest.
  A grid that stretches gets equal columns instead, and each child is placed in its cell by
  `align`.
- **Overlays and the root:** an overlay's children sit at their anchors, then move by their
  offsets. The root sits in the viewport the same way; with no anchor, that is the top left.
- **Scrolls:** a scroll's child is as tall as it measures, under the scroll's top. Its width
  always leaves room for the bar, so it never depends on its own height.
- **Hidden nodes:** a node hidden by the layout or by `visible` takes no room and no gap, and
  neither do its children.
- **Repeats:** every item of a repeat is measured, and the template takes the largest, so the
  rows line up. Items are `stride` apart.
- **Opening the screen:** the layout's `focus` takes the focus on the frame the screen opens:
  the first time it is described, or the first time after a frame it was not, judged by
  `Input.frame`. A screen described every frame keeps its focus through a reload, by name.
- **Values that don't fit:** a binding whose kind does not fit its node counts as unused,
  because it names a node of another kind.
- **Missing values:** a widget with no value draws with a neutral one (the slider's `min`,
  unticked, the first option, an empty buffer) and reports no change.
- **Images:** an image, icon or image button draws its theme's icon by name. A name the skin
  lacks is counted missing; an image button then draws as a plain button.
- **Editors:** a field's or area's `text` is a hint, drawn while it is empty and not being
  edited.
- **Separators** follow their parent's axis: in a row, they stand up.
- **Containers draw nothing.** A panel's backdrop is the court's choice at Step 10, from what
  its options screen needs.
- **"Never equal to a content ID":** the two are different functions of the record's name
  (§9.5). The test pins that they differ; the 64-bit hash cannot rule out every coincidence,
  and nothing persists the result.

**Exit, proved:**
- `box.zig`'s ten tests check hand-computed rectangles for:
  - `fit` with padding and gaps;
  - `fill` by weight;
  - the three aligns, `stretch` included;
  - `justify` center, end and between;
  - a grid, fit and stretched;
  - an overlay's anchors with offsets, and a child that fills it;
  - an anchored root with `min_width` and `max_width`;
  - a paragraph measured at its placed width;
  - a repeat's stride, and a hidden node;
  - a spanning leaf, and a scroll's child.
- `screen_tests.zig` proves the rest:
  - **Placing and binding:** a screen places, fills words and values, clicks and drags by
    name, and reports two missing and two unused bindings.
  - **Ids:** they survive a reorder, change on a rename, keep the focus through a reload, and
    give the layout's focus again on reopening.
  - **Repeats:** items line up and click by item, each its own focus stop; a hidden node is not
    drawn. A repeat with no count is counted missing.
- `id.zig` pins `ofContent`, and `app/ui_layout.zig`'s test pins the resolved seed.

**Guards broken, each failing:**
Nineteen, each run against `ui-test` or `app-test`:
- **In the box:** fill ignoring weight; no `justify between`; no stretch; offsets ignored;
  grids without equal columns; a paragraph not measured again at its width; hidden nodes
  taking room; a repeat's stride without its gap; no room for a scroll's bar; `max_width`
  ignored.
- **Ids:** `ofContent` returning the content ID itself; ids by position. That one at first
  failed only the repeat test, so the reorder test now checks the focus is on the widget's new
  rectangle.
- **In the screen:**
  - the layout's focus given every frame;
  - an unbound value not counted missing, and unused words not counted;
  - a repeat's items sharing one id, and `textAt` ignored;
  - an unbound checkbox reporting a change. This one at first passed, because the test's
    click never reached the box: the slider drag before it was never released. The test now
    releases it.
- **In `app`:** the seed unset.

Two first came out as compile errors and were redone.

**Bar:**
- **Tests:** null 3,417/3,427 (ten skips), Metal 3,432/3,453 (21 skips), `ui-test` 179/179.
- **Checks:** `zig fmt`, all four `check` variants and `fdt-check`.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 100/102, `integration-test` 184/187.

## Resolution — Step 9: distance glyphs and anchored widgets, on Metal (2026-11-20)

**What exists now:**
- **The generator, in `asset/raster.zig`:**
  - `distanceField(scratch, outline, scale, placement, out)` and `placeDistance(glyph, scale)`,
    with the constants `distance_size` (48), `distance_spread` (8) and `distance_edge` (128).
  - Each texel is the distance from its centre to the flattened outline, positive inside by
    non-zero winding at the centre, stored as `128 + d · 128 / 8` clamped to a byte.
  - The contour walk is now one function, `walk`, shared with the coverage rasterizer, which
    hands either one lines and quadratics. So both read TrueType's points one way. Go
    Regular's coverage pin did not move.
- **Distance pages, in `render2d/glyphs.zig`:** `glyphs.Kind` (`coverage`, `distance`) is in
  the cache key.
  - A page takes its kind from its first glyph and loses it when cleared; a page is never
    mixed.
  - `Cache.lookupDistance(font, glyph)` keys at `distance_size` alone, so every size shares one
    field.
- **The pipeline:** `glyph_sdf`, as `glyph_sdf.metal` and `glyph_sdf.frag.glsl`, with the SPIR-V
  profile `glyph_sdf_fragment`. It uses the sprite vertex and the glyph pipeline's layout and
  group, and `batch.Pipeline` gains `glyph_sdf`. The shader turns distance into coverage with a
  smoothstep half a screen pixel either side of 128/255, its width from `fwidth`, and needs no
  new uniform.
- **When text takes it:** above `Config.distance_above` (72 px by default), or whenever
  `TextOptions.distance` is set.
  - **Placement:** a field's quad is its base-size box magnified to the drawn size, about the
    same pen and baseline the coverage walk places.
  - **Measuring is unchanged:** `measureFace` walks the same advances either way.
- **The flag through the UI:** `ui.TextCommand.distance` is set while `DrawList.distance` is,
  and `app`'s walker passes it to `TextOptions.distance`.
- **`ui.beginAnchored(ctx, id, point, scale)` and `endAnchored`:**
  - **Position:** a vertical region whose contents are centred on `point`, their bottom on it.
  - **Scale:** the style's text scale, line height, padding, spacing and separator are
    multiplied by `scale`, and its text carries `distance`.
  - **Layer:** it records into the base layer even when described inside a popup
    (`DrawList.suspendScopes`).
  - **No input:** what it holds takes no input and no focus (`Context.anchored_depth`).
- **Test plumbing:** `asset.test_fonts.go_regular` exposes the font for other modules' tests.
  Roboto Slab reaches `asset`'s tests as the anonymous import `roboto_slab_ttf`, its one copy
  in the tree. `zig build render2d-test` is new.

**Sharpened in the design:**
- **The sign is winding at the centre.** §11.1 said "the coverage rasterizer's own non-zero
  winding". The field counts edge crossings to the right of each texel centre, by the
  half-open rule, which is the non-zero rule the rasterizer's signed areas fill by, applied at a
  point. An outline and its reverse give the same field.
- **An anchored region is centred by what it drew last frame.** A cursor region grows down from
  its top and gives each row its whole width, so neither its size nor its placed extent says
  where its ink is.
  - **What it keeps:** the box of the commands it recorded, its text measured as the kernel
    measured it to draw it, stored in its widget state (`State.extent`).
  - **The first frame:** with no box yet, it is described invisible, rather than in the wrong
    place for a frame.
- **"Never focusable" is "never interactive":** a control described inside an anchored region
  is inert, as in a disabled scope, but not faded. An anchored region is for labels.
- **What the threshold proof holds:** a texel where the thresholded field and the coverage
  glyph disagree is within one pixel of the outline (16 levels of 128). Disagreements are under
  a tenth of the texels along the edge, over printable ASCII and twelve Latin-1 letters,
  composites included, in both fonts.
- **A magnified frame differs from a rasterized one at corners.** One channel of distance
  rounds a corner when magnified. "AV" at 120 px, magnified 2.5 times, against the same text
  rasterized at 120: on Metal, 16 pixels of 25,600 differ by more than half the range (the A's
  apex, where its bar meets its legs, the V's top corners), and the mean is 0.4/255. That is
  the trade ADR-0098 accepted; small text never takes this path.

**Exit, proved:**
- **The threshold proof:** for Go Regular and Roboto Slab, every disagreement is within a texel
  of the edge, and the per-glyph hashes of "A", "V" and "g" and each corpus's hash are pinned.
  A square's field is checked to the level, its reverse winding is the same field, and a wrong
  size is refused.
- **The pages:** a field is generated once at the base size, on a page of its own kind, equal to
  `distanceField`'s output. A full array of one kind drops the other and clears for it the next
  frame.
- **The renderer:** at 72 px text is coverage; at 96 and 200 px, and at 24 px with the flag, it
  is the one field per glyph in one `glyph_sdf` batch.
- **The pinned frame:** a magnified "AV" reads back its frame on Metal, pinned
  `0x4e295b6a2c104668`, and matches coverage at its size within the bounds above.
- **The walker:** a text command marked `distance` draws by `glyph_sdf` in a real face, and an
  unmarked one by `glyph` (`engine/tests/ui_theme.zig`).
- **Anchored:** a label is centred above its point, scaled, carries `distance`, follows its
  point, is invisible on its first frame, takes no input or focus, and stays in the base layer
  from inside a popup.

**Not yet:** `glyph_sdf.frag.glsl` compiles and validates under its profile, and is run on
Windows/Vulkan at Step 12 with its frame compared to Metal's. The 0.5 ms generation budget is
measured by the sandbox's timing line at Step 11. No host draws an anchored label until the
court (Step 10) and the sandbox (Step 11).

**Guards broken, each failing:**
Twenty, run against `asset-test`, `render2d-test` on null and on Metal, `integration-test`
and `ui-test`:
- **The generator:** the sign ignoring winding; the distance to segments' ends only; the
  wrong spread scale; a vertex on the ray counted twice; no spread margin; a box cull too
  eager.
- **The pages:** pages of mixed kinds, and a key without its kind. That one at first passed,
  because the test looked coverage up at 32 px; it now does so at the base size, the one size
  where only the kind separates the two.
- **The renderer:** no size threshold; the flag ignored; a field not magnified (Metal); fields
  drawn by the coverage pipeline; the shader's edge moved (Metal).
- **The walker:** the flag dropped.
- **Anchored:** not centred; its bottom not on the point; its first frame shown; its text not
  marked distance; it interacting; it recording into the popup. The last two at first passed,
  because the test never opened its popup, so its block never ran; it now opens it and checks
  it ran.

One first came out as a compile error and was redone.

**Bar:**
- **Tests:** null 3,426/3,436 (ten skips), Metal 3,441/3,462 (21 skips), `ui-test` 181/181,
  `render2d-test` 171/171.
- **Checks:** `zig fmt`, all four `check` variants and `fdt-check`; for the new shader, both
  `vulkan-check`s and the three Vulkan `check`s (Windows, Linux, Windows ReleaseSafe).
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 100/102, `integration-test` 185/188.

## Resolution — Step 10: the court, on Metal (2026-11-20)

**What exists now:**
- **The court's screens are content.** `samples/court/content/layouts.fdt` holds five layouts,
  `court:layouts.title`, `.pause`, `.ended`, `.options` and `.controls`, each run by `ui.Screen`
  every frame and held by `app.UiLayoutHeld`, so a new content generation resolves it again.
  - **Words:** every one is a binding filled from `court:text.main`, the controls text or a
    value the court formats (`@volume_value`, `@progress`).
  - **The report:** each layout's missing and unused bindings are kept per run and logged at
    exit, and a scripted run with any missing fails.
- **`menus.zig` and `hud.zig` are reduced.**
  - **`menus.zig`:** picks a row by its node name, holds the question being asked (`Confirm`)
    and which row takes the focus when a screen comes back.
  - **`hud.zig`:** runs the screen and its veil, the Yes/No modal, and the beacons' anchored
    "Light" labels, drawn from distance glyphs.
- **The host (`main.zig`):**
  - **Intents:** a person's are `controls.menuNav`, `app.uiNav` behind the guard that keeps a
    held jump from choosing a row. A script's are `controls.keysNav`, Tab included.
  - **Motion:** `dt` is the frame's own time, or zero under a script so its replay stays exact.
  - **Outputs:** the audio output is a dropdown (`outputs.names`, `position`, `choose`).
- **Both questions:** Quit, and Restart from the pause, ask first. The modal opens on No, with
  Yes to its left.
- **The `menus` script** (`testdata/play.zig`) passes through every screen and both questions
  by presses alone: Options' rows stepped by Tab, the dropdown opened and chosen from, Controls
  opened and closed.
- **`compact`** (`testdata/mods/compact`) overrides `court:layouts.options` alone, placing its
  rows in two columns. It is built and installed beside the court.
- **`menu_driver.zig`** drives the real layouts through a kernel in tests, as the host does,
  with no window or device.
- **Engine changes:**
  - `foundry:ui_layout` v1 gains `tone` (`plain`, `dim`, `accent`, `negative`) on a label or a
    paragraph, revised in place before any release.
  - Directional navigation measures `across` as the gap between the two rectangles' spans,
    not their centres (`spanGap`).
  - **Faster measuring:** `Font` derives two lookups at `read`, never encoded: the glyph for
    each ASCII codepoint, and where each left glyph's kerning pairs begin.
    `FaceLayout.measuring` walks advances, kerning and spacing exactly as drawing does, and
    skips each glyph's coverage box. The `.ffnt` format and every pin are unchanged.

**The budget, revised by the owner's decision.** The options screen was measured paced, as
every budget is, on Metal in ReleaseSafe:
- **Before the faster measuring:** p95 0.17 ms plain and 0.19 ms with `compact`. The owner's
  own play, with the window in front, read 0.24 ms.
- **Its work, timed hot** (run 3,000 times a frame): about 40 µs before and 11 µs p95 after.
  Most of it was text measurement, about 43 measures and 450 glyphs a frame.
- **Paced, after:** p95 0.10 to 0.15 ms over five runs. The processor idles between frames,
  so the same work is three to ten times slower.

60 µs could not be met paced, so §13.2 and decision 24 now read **0.25 ms** on the M5 and
**0.5 ms** on the A750's host.

**Runs on Metal (ReleaseSafe, relocated install):**
- The `menus` script passes plain and with `compact`.
  - Replay: 128 tick hashes matched a fresh simulation.
  - Every layout reports 0 missing and 0 unused.
  - Nothing was dropped.
- **The owner played it** (2026-11-20). It was all good: the screens and fades, both
  questions, the dropdown and tooltips, and the beacon labels.
- The input line's p95 is over its budget, as it was before. That is M45's span split.

**Guards broken, each failing:** eleven.
- **The kernel:** the span gap; the accent tone.
- **The court:** Quit asks; Restart asks from the pause; the ended screen's hidden heading;
  refocus on Options and on Controls; the menu guard.
- **Measuring:** a wrong ASCII glyph; kerning ranges off by one; measuring stopping before its
  advance.

Three first passed and led to new tests:
- the tone colours, read back from a drawn label and paragraph;
- each ending's screen reporting nothing missing;
- the guarded menu keys under a held jump.

Two came out as compile errors and were redone.

The scripted run's failure on a missing binding was also checked, by renaming `@goal_detail`.

**Bar:**
- **Tests:** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `ui-test` 183/183,
  `render2d-test` 171/171 on null and 165/171 on Metal (six skips).
- **Checks:** `zig fmt`, all four `check` variants and `fdt-check`.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 103/105, `integration-test` 185/188.

## Resolution — Step 11: the sandbox, on Metal (2026-11-20)

**What exists now:**
- **The sandbox's text panel** (`samples/sandbox/main.zig`, `TextPanel`) has a second UI
  kernel beside the overlay's. It measures and draws in the panel's scalable face at 16 points
  (`app.UiFace`, rebuilt each frame from the window's scale). The overlay keeps its bitmap
  font. It holds:
  - **A paragraph:** one Latin-1 paragraph in all three alignments, wrapped at a width `[` and
    `]` change between 120 and 520 points.
  - **Notes:** a six-row `textArea` with selection, undo and the clipboard. The clipboard is
    wired through `app.uiPaste` and `app.uiCopy`; the sandbox is the first host to do so.
  - **A magnified title:** "Foundry", its scale swept between 1 and 4.5 by
    `Context.animateFrom` every frame, drawn with `DrawList.distance` set.
- **Keys:**
  - The panel takes the keyboard only while the overlay does not want it.
  - `SpriteField.wantsKeyboard` is either kernel's answer, so a key typed into the notes is
    not a binding.
  - Pointer capture is either kernel's too.
- **The exit line** counts glyphs rasterized after the first 60 frames, and a frame-budgeted
  run fails (`TextNotFlat`) on any. Two things exempt it, since each rasterizes legitimately:
  text typed or pasted, and a change of window scale.
- **The timing line** `cost distance glyph` times one 48-px field for each of the title's
  letters, eight rounds, as `render2d` makes one on a miss. It runs on the panel's first
  frame, when the title's fields are really made.
- **A faster distance generator,** `asset/raster.zig`, every byte unchanged. The pins hold, and
  so does the Metal "AV" frame.
  - **The search is capped** a pixel past the spread, since anything farther clamps to the
    same byte.
  - **Each row** works out its edge crossings once, and keeps only the segments within that
    reach of it.
  - **Segments are sorted by left edge,** so each texel searches only the window that can
    reach it, bounded by the row's widest segment.

**Design sharpened:**
- **`[` and `]`, not the arrows,** change the paragraph's width: the arrows already pan the
  camera.
- **Motion's `dt`:** a headless run steps the sweep by a fixed 1/60 s, so its frames are the
  same on any machine. A windowed run uses the frame's own time.
- **"Flat after the first second"** is read as after the first 60 frames.

**The budget, one 48-px distance glyph (ReleaseSafe, Metal, the M5):**
- **As Step 9 left it:** median 0.39 ms, p95 0.95 ms, against 0.5 ms. `o` and `d` took up
  to 1 ms, because a curve is flattened into many short segments and every texel looked at
  every segment.
- **After, timed at exit as before:** p95 0.33 to 0.78 ms over eight runs, the medians moving
  with it. After 900 paced frames the processor has clocked down, as Step 10 found for the
  options screen.
- **After, timed on the panel's first frame:** median 0.083 to 0.090 ms, p95 0.17 to 0.18 ms
  over seven runs. The budget stands.

Sorting each row's segments separately made it slower (median 0.65 ms). They are sorted once,
before the rows.

**Runs on Metal (ReleaseSafe):**
- **`dist`** stages both `-Dapp=sandbox` and `-Dapp=court`, and each runs from its unzipped
  bundle in the scratchpad.
- **The sandbox:** 900 frames, 0 glyphs dropped, 109 rasterized and none of them after the
  first 60 frames, at most two pages.
- **The court:** the `menus` script passes, its replay matching, every layout with 0 missing
  and 0 unused, and nothing dropped.
- **Restaged after the generator change,** the sandbox's 900 frames again drop nothing and
  rasterize nothing after warm-up.

**Guards broken, each failing:** six.
- **The generator:** the right-hand break too early; the window without the widest segment;
  the row band too narrow; the cap too small; a crossing counted at the wrong place. Each
  fails the square's field or the Go Regular pins.
- **The panel:** the title without distance glyphs fails a 200-frame headless run, which
  rasterizes 56 glyphs after warm-up.

Disabling the late count itself fails nothing: no test reads the counter, and the run's check
is its only reader.

**Bar:**
- **Tests:** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `ui-test` 183/183,
  `render2d-test` 171/171 on null and 165/171 on Metal (six skips).
- **Checks:** `zig fmt`, all four `check` variants and `fdt-check`.
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 103/105, `integration-test` 185/188.
- **`dist`:** `-Dapp=sandbox` and `-Dapp=court`.

## Resolution — Step 12: Windows/Vulkan (2026-11-20)

Run on the Arc A750 PC, from a clone at `a66cc9c` with this step's files laid over it and
checked by hash (`scripts/m44/`, in M43's shape: `m44-setup.ps1`, `windows.ps1`,
`m44-launch.ps1`).

**The distance shader changed.** Vulkan's first frame of the magnified "AV" differed from
Metal's at 42 of 25,600 pixels, by up to 99/255, on the rows where the glyphs' horizontal
edges cross a row.
- **The cause:** the smoothing width came from `fwidth` of the *sampled* distance. A GPU may
  round a filtered 8-bit texel to eight bits, and then the width is noisy, and on some pixels
  it collapses to its floor, a hard step. Metal's own width was noisy at the same edges: its
  frame moved by up to 119 when the width changed.
- **The answer:** in both `glyph_sdf.metal` and `glyph_sdf.frag.glsl`, the width is taken from
  the geometry instead: the field's 16/255 a texel, times the texels a screen pixel spans
  (`fwidth` of the texel coordinate). No uniform is added.
- **The result:**
  - Vulkan matches Metal within 3/255 at every pixel (worst 3).
  - Against the same text rasterized at its size, 6 pixels differ by more than half the range,
    where there were 16, and the total difference is 17,184 against a bound of 25,600.

**Pinned:**
- **The distance frame:** `testdata/distance_frame.gray` is Metal's frame, one channel. Every
  backend must match it within 3/255.
  - Metal is re-pinned at `0xc1314e1926f786c4`, from `0x4e295b6a2c104668`.
  - Vulkan is pinned at `0xa38eafe654a88735`.
- **The paragraph frame (Step 1's):** Vulkan pinned at `0xb32c4abf47fa458c`.

**On the PC:**
- **Under validation, synchronization included:** null 3,405/3,424 (19 skips) and Vulkan
  3,707/3,737 (30 skips), the readbacks among them.
- **ReleaseSafe:** `court-test` and `integration-test`, 288/293 (five skips).
- **Windowed,** each from a relocated, read-only ReleaseSafe install in the desktop session:
  - **The court's `menus` script,** plain and with `compact`, each under validation and
    without:
    - every layout 0 missing and 0 unused;
    - the replay matched;
    - no frame skipped and no glyph dropped.
  - **The sandbox's 900 frames,** under validation and without: no glyph dropped, none
    rasterized after warm-up.
  - **The notes, by real keys and clicks** (`keybd_event`, `mouse_event`), read back from
    the Windows clipboard:
    - "alpha beta" typed;
    - a double-click past the line's end copied `beta`, which is the OS's click count;
    - Ctrl+V of `gamma`, then Ctrl+A and Ctrl+C, gave `alpha gamma`;
    - Ctrl+Z gave back `alpha beta`.
  - **The install:** unchanged after the runs, and no run wrote preferences.

**Budgets on the A750:**
- **The options screen:** p95 0.16 ms plain and 0.12 ms with `compact`, against its 0.5 ms.
- **One 48-px distance glyph:** p95 0.46 and 0.64 ms in two runs, median 0.27 ms. Its 0.5 ms
  is the M5's (§13.2), and the A750's is recorded, not held.

**Corrections to the harness, both on its first desktop run:**
- It held the distance glyph to the M5's 0.5 ms; it now only records it.
- Its first click into the notes only activated the window, so the typing went to the game.
  It now clicks twice, well apart.

The two failed runs were rerun alone into a fresh evidence folder, and passed.

**Guards broken, each failing:**
- **The old width on Metal** fails the reference comparison before the pin.
- **On Vulkan,** the same comparison is what failed the first run.

**Bar (Mac):**
- **Tests:** null 3,432/3,442 (ten skips), Metal 3,447/3,468 (21 skips), `ui-test` 183/183,
  `render2d-test` 171/171 on null and 165/171 on Metal.
- **Checks:** `zig fmt`, all four `check` variants, `fdt-check`, both `vulkan-check`s, and the
  three Vulkan `check`s (Windows, Linux, Windows ReleaseSafe).
- **Runs:** the four samples' headless runs, `editor-workflow` and `editor-smoke`.
- **Suites:** `sandbox3d-test` 83/84, `court-test` 103/105, `integration-test` 185/188.

**Left on the PC for Step 13 to delete, by exact path:** `%USERPROFILE%\src\Foundry-m44` and
`%USERPROFILE%\m44`, the latter with a read-only ACL on `out\relocated` (reset with icacls
first).

## Resolution — Step 13: Close M44 (2026-11-20)

**M44 is complete, tag `m44`.** Game screens are content:
- `foundry:ui_layout` describes them, and `ui.Screen` runs them by node name through a two-pass
  box layout.
- Focus moves by `Nav` intents a host fills from actions, and popups, modals and tooltips sit in
  layers above the base.
- Motion steps by a given `dt`, and text fields and areas edit many lines with selection, undo
  and the clipboard.
- Text wraps and aligns in the one walk that measures and draws, and magnifies from distance
  glyphs.

The court's five screens run from layouts, and `compact` rearranges its options with no code.
The sandbox wraps, edits and magnifies text in its panel. Both run on macOS/Metal and
Windows/Vulkan, and the owner played the court.

**The documents, each by a dated note:**
- **`ui.md`:**
  - §3: content ids are derived from a layout's ID, never equal to one;
  - §5: the box layout beside the regions;
  - §6: layers, and the wrap and distance marks;
  - §14: keyboard navigation, multi-line editing and content ids, each answered, and the press
    already inside a control given to M139;
  - §15: what is built, and every other item's owner.
- **ADR-0024:** its third revisit tested, and "one kernel, two widget sets" stands.
- **ADR-0041:** decision 5's three open items answered, and its revisit's "animation" answered
  by theme v3.
- **`text.md` §14, `input.md` §15 and `render2d.md`'s text section:** done, and the distance
  pipeline described.

**Records:**
- ADR-0096 to ADR-0098 are marked implemented, in their status lines and in `CLAUDE.md` §4.1.
- `CLAUDE.md` §4.3 gains `platform`'s clipboard and click count, `ui`'s focus, layers, motion,
  editing, box layout and `Screen`, `asset`'s `foundry:ui_layout` and distance fields, and
  `render2d`'s wrapping and `glyph_sdf`. §9's row names M44 done.
- **The roadmap:** M44 is done. §16's items are in their owners' rows:
  - M46: string tables in layouts;
  - M48: the table;
  - M104: editor-wide undo;
  - M122: multi-channel distance fields;
  - M139: the press already inside a control;
  - M144: UI depth-tested in the 3D world;
  - M145: justified and bidirectional text, hyphenation and breaking without spaces;
  - M146: the focus list read aloud.
  - M114 already named the visual layout editor.
- **`AGENTS.md`** gains M44's runs and `scripts/m44/windows.ps1`, and the design index names M44
  complete.

**Cleanup:**
- **The PC:** `%USERPROFILE%\src\Foundry-m44` and `%USERPROFILE%\m44` are deleted, by exact
  path, the install's read-only ACL reset first; the scheduled task is gone.
- **The Mac:** the session's scratch is cleared.

**Bar:** no code changed, so the bar is Step 12's.
