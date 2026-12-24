# Panels and words

**Status:** works as of M48 Step 13, through `FoundryApi_v10`, on a host that gives mods a turn in the frame. A native
mod can lay out its own panels as content, write them in the player's language, and draw text in a scalable font.
A content mod can already replace a game's layouts and add a language to it with no code.

Read [`native-mods.md`](native-mods.md) and [`policy.md`](policy.md) first. The header is the contract; the design is
[`design/public-api-v10.md`](../design/public-api-v10.md) §4.3 and §10, with
[`design/game-ui.md`](../design/game-ui.md) for layouts and [`design/localization.md`](../design/localization.md) for
messages.

**Which hosts:** a host has to lend its UI and its 2D renderer, and call mods' frame callbacks. The 3D sandbox does: Tab
moves between a panel's controls and Enter presses one. With its 2D switched off (`FOUNDRY_SANDBOX3D_OVERLAY=0`),
`frame_callback_register` answers `FOUNDRY_ERR_UNAVAILABLE`, and this mod says so and does nothing else.

## What you build

One package, `tally`: a panel that counts lamps in English and Polish, with a button, a slider and a check box.

```
tally/
  package/
    mod.fdt
    tally.fdt
    fonts/
      body.ttf
  tally.c
  install/               # written by the commands below
```

A font is a TrueType file, and its path names it: `fonts/body.ttf` in this package is `tally:fonts.body`, with no
record to write. This guide borrows the court's:

```sh
mkdir -p tally/package/fonts && cd tally
cp /absolute/path/to/Foundry/samples/court/content/fonts/body.ttf package/fonts/body.ttf
```

`package/mod.fdt`:

```fdt
foundry:mod tally:content {
    name     "Tally"
    version  1
    license  "MIT"
    summary  "A panel that counts lamps, in two languages."
    requires [ { id foundry:core } ]
    native   "tally"
    abi      { min 10 max 10 }
}
```

`package/tally.fdt`:

```fdt
# The words, one table a language. The base has every key; another falls back to it.
foundry:string_table tally:strings.en {
    domain tally:words  locale "en"  base true
    messages [
        { key "title"  text "Lamps" }
        { key "count"  text "{lamps, plural, one {# lamp is lit} other {# lamps are lit}}" }
        { key "light"  text "Light one" }
        { key "glow"   text "Glow" }
        { key "hide"   text "Hide the count" }
    ]
}
foundry:string_table tally:strings.pl {
    domain tally:words  locale "pl"
    messages [
        { key "title"  text "Lampy" }
        { key "count"  text "{lamps, plural, one {Świeci # lampa} few {Świecą # lampy} many {Świeci # lamp} other {Świeci # lampy}}" }
        { key "light"  text "Zapal jedną" }
        { key "glow"   text "Blask" }
        { key "hide"   text "Ukryj licznik" }
    ]
}

# The panel. `#key` is a word from the table; `@name` is one the code gives each frame.
foundry:ui_layout tally:layouts.panel {
    strings tally:words
    root    "panel"
    focus   "light"
    nodes [
        { name "panel"  kind "stack"  anchor "top_right"  offset_x -24  offset_y 24  width 320  gap 6  align "stretch" }
        { name "title"  parent "panel"  kind "label"     text "#title"  scale 1.5 }
        { name "count"  parent "panel"  kind "label"     text "@count" }
        { name "light"  parent "panel"  kind "button"    text "#light" }
        { name "glow"   parent "panel"  kind "slider"    text "#glow"  min 0  max 1  step 0.05 }
        { name "hide"   parent "panel"  kind "checkbox"  text "#hide" }
    ]
}
```

`tally.c`:

```c
#include <foundry.h>
#include <string.h>

static const FoundryApi_v10 *api;
static FoundryMod self_mod;
static FoundryUiScreen screen;
static uint32_t lamps = 1;
static uint32_t asked;      /* what the player pressed, for the next tick to act on */
static float glow = 0.5f;   /* a setting of the screen's: nothing simulated reads it */
static FoundryBool hidden;

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundryStr str(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = strlen(s);
    return out;
}
static void say(const char *text) { (void)api->log_write(self_mod, FOUNDRY_LOG_INFO, str(text)); }

/* The rules live in a system: the frame only says what was pressed. */
static void update(void *ctx, const FoundryStep *step)
{
    (void)ctx;
    (void)step;
    lamps += asked;
    asked = 0;
}

static void panel(const uint8_t *count, uint64_t length)
{
    FoundryUiChange change;
    FoundryBool pressed = FOUNDRY_FALSE;
    FoundryStr words;
    words.ptr = count;
    words.len = length;

    if (api->ui_screen_begin(screen) != FOUNDRY_OK) return; /* the log says why */
    (void)api->ui_screen_text(screen, str("count"), FOUNDRY_UI_EVERY_ITEM, words);
    (void)api->ui_screen_visible(screen, str("count"), !hidden);
    (void)api->ui_screen_value(screen, str("glow"), FOUNDRY_UI_EVERY_ITEM, glow);
    (void)api->ui_screen_checked(screen, str("hide"), FOUNDRY_UI_EVERY_ITEM, hidden);
    if (api->ui_screen_run(screen) != FOUNDRY_OK) return;

    if (api->ui_screen_clicked(screen, str("light"), &pressed) == FOUNDRY_OK && pressed) ++asked;
    memset(&change, 0, sizeof change);
    change.size = (uint32_t)sizeof change;
    if (api->ui_screen_changed(screen, str("glow"), &change) == FOUNDRY_OK && change.changed) glow = change.value;
    if (api->ui_screen_changed(screen, str("hide"), &change) == FOUNDRY_OK && change.changed) hidden = change.checked;
}

/* Text with no panel around it, in the top left corner. */
static void corner(const uint8_t *count, uint64_t length)
{
    FoundryTextStyle style = foundry_text(id("tally:fonts.body"), 24);
    FoundryRenderTextOptions where;
    FoundryStr words;
    words.ptr = count;
    words.len = length;
    memset(&where, 0, sizeof where);
    where.position.x = 24.0f;
    where.position.y = 24.0f;
    where.scale = 1.0f;
    where.tint.r = where.tint.g = 1.0f;
    where.tint.b = 0.6f;
    where.tint.a = 0.4f + 0.6f * glow;
    (void)api->render_draw_face_text(&style, words, &where);
}

static void draw(void *ctx, const FoundryFrame *frame)
{
    uint8_t count[128];
    uint64_t length = 0;
    const FoundryStringArg arg = foundry_arg_int(str("lamps"), (int64_t)lamps);
    (void)ctx;
    (void)frame;
    if (api->string_format(id("tally:words"), str("count"), &arg, 1, count, sizeof count, &length) != FOUNDRY_OK) return;
    panel(count, length);
    corner(count, length);
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryFrameCallbackDesc turn;
    FoundrySystemDesc system;
    FoundryResult result;

    self_mod = self;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;

    memset(&turn, 0, sizeof turn);
    turn.size = (uint32_t)sizeof turn;
    turn.run = draw;
    result = api->frame_callback_register(self, &turn);
    if (result == FOUNDRY_ERR_UNAVAILABLE) {
        say("tally: this host gives mods no turn in the frame");
        return FOUNDRY_OK;
    }
    if (result != FOUNDRY_OK) return result;
    result = api->ui_screen_open(self, id("tally:layouts.panel"), &screen);
    if (result != FOUNDRY_OK) return result;

    memset(&system, 0, sizeof system);
    system.name = str("tally:systems.update");
    system.id = id("tally:systems.update");
    system.update = update;
    return api->world_register_system(self, &system);
}
```

Compile the package and the library as [`3d.md`](3d.md) §1 and §2 do, with `tally` for `beacon`. This package needs
only `core.fpk` as a dependency. There is no `foundry_mod_shutdown`: the host closes your screen and drops your
callback when your mod stops.

## Your turn in the frame

`frame_callback_register` asks the host to call you once a frame, after the game's own 2D and before its overlays.
The UI and the 2D renderer are already open.

* **Draw, and decide nothing.** Calls that change entities, components, bodies, characters, crowds or particle
  emitters answer `FOUNDRY_ERR_REFUSED` here. Remember what the player pressed and act on it in a system, as `asked`
  does. A frame may come twice between two ticks, or not at all.
* **Your own instances, lights and sounds may be changed here.**
* **Close what you open.** A panel, a scroll, an id or a screen left open is closed for you. After three such frames
  in a row, your callback is turned off for good, and the log names your mod.
* **Your widget ids are your own.** Another mod's "ok" is a different button.
* `ui_begin`, `ui_end` and themes are the host's here, and refused.

**3D has no turn.** Keep instances, and the host draws them ([`3d.md`](3d.md)).

## Panels: a layout and its names

A `foundry:ui_layout` says where things go, and your code says what they show. The two meet at the names of the
nodes, so another mod can rearrange your panel without your code.

Each frame: `ui_screen_begin`, give the nodes what they show, `ui_screen_run`, and ask what the player did.

* **Nothing of yours is written.** A slider that moved tells you so through `ui_screen_changed`. Keep the new value
  and give it back next frame, or the slider returns to the old one.
* **A name the layout lacks does nothing and is no error.** `ui_screen_report` counts those, and names the node whose
  words do not fit.
* **A repeat draws one node many times.** Set how many with `ui_screen_count`, and give each its own with the `item`
  argument. `ui_screen_item` says which one was pressed. `FOUNDRY_UI_EVERY_ITEM` is for a node in no repeat.
* **The pad and the keys work by themselves.** The focus moves over the game's widgets and yours alike.

`ui_` calls that describe a widget directly still work, and v10 adds text that wraps, a text area, a dropdown, a radio
group, a stepper, a progress bar, an icon button, popups, a modal, tooltips and `ui_animate`. A popup or modal goes:
`ui_popup_open` once, then each frame `ui_popup_begin` or `ui_modal_begin`. When `open` comes back 1, describe it and
call `ui_popup_end`. When it comes back 0, end nothing.

## Words

**Put every word in a table.** Then a translation is a content mod that adds one record.

* A **domain** is your name for a set of words, such as `tally:words`. Each language's table names it, and exactly one
  is the `base`.
* A message is ICU MessageFormat's plural, select and number forms. Polish counts lamps four ways, and the code does
  not know. `fpack` refuses a malformed message at its line.
* A layout writes `#key` for a word that takes no value. Format the others with `string_format`, and give the result to
  an `@name`.
* An argument the message wants and was not given shows as its name in white brackets.

`string_format` writes the length it needs even when your buffer is too small, which is `FOUNDRY_ERR_LIMIT`.

**The language is the player's,** and no system's: two players of one game read different words. Everything about text,
strings, languages and layouts is `FOUNDRY_ERR_REFUSED` in a system. `locale_current` and `locale_next` say what is
chosen and what there is. `locale_choose` needs `FOUNDRY_GRANT_LANGUAGE`.

## Text in a font

`foundry_text(font, pixels)` starts a style. `wrap_width` breaks lines, `alignment` lines them up, and `distance`
keeps the text sharp while its scale changes. `render_measure_face_text` says how big it will be. A letter your font
lacks is drawn from the chosen language's fonts.

## The same in Lua

Read [`script-mods.md`](script-mods.md) first. The content does not change:

```sh
cp -R package lua
```

`lua/mod.fdt`:

```fdt
foundry:mod tally:content {
    name     "Tally"
    version  1
    license  "MIT"
    summary  "A panel that counts lamps, in two languages."
    requires [ { id foundry:core } ]
    abi      { min 10 max 10 }
    script   { entry tally:scripts.main  binding 3 }
}
```

`lua/scripts/main.lua`:

```lua
return {
    state_version = 1,
    init = function() return { lamps = 1 } end,

    -- The rules live here. The frame only says what was pressed.
    update = function(state, step)
        for _, message in ipairs(step.messages) do
            if message.name == "light" then state.lamps = state.lamps + 1 end
        end
    end,

    -- `state` can be read here and not written. `view` is the frame's own.
    frame = function(state, frame, own, view)
        local count = foundry.string_format("tally:words", "count", { lamps = state.lamps })
        if not count then return end
        if not view.panel then
            view.panel, view.glow, view.hidden = foundry.ui_screen_open("tally:layouts.panel"), 0.5, false
            if not view.panel then return end
        end

        local panel = view.panel
        foundry.ui_screen_begin(panel)
        foundry.ui_screen_text(panel, "count", nil, count)
        foundry.ui_screen_visible(panel, "count", not view.hidden)
        foundry.ui_screen_value(panel, "glow", nil, view.glow)
        foundry.ui_screen_checked(panel, "hide", nil, view.hidden)
        foundry.ui_screen_run(panel)
        if foundry.ui_screen_clicked(panel, "light") then foundry.send("light") end
        local glow, hide = foundry.ui_screen_changed(panel, "glow"), foundry.ui_screen_changed(panel, "hide")
        if glow.changed then view.glow = glow.value end
        if hide.changed then view.hidden = hide.checked end

        -- Text with no panel around it, in the top left corner.
        foundry.render_draw_face_text({ font = "tally:fonts.body", pixel_size = 24 }, count,
            { position = { x = 24, y = 24 }, tint = { r = 1, g = 1, b = 0.6, a = 0.4 + 0.6 * view.glow } })
    end,
}
```

**`foundry.send` is what `asked` is in the C.** The next tick finds it in `step.messages`, whatever the frame rate.
There is no other way from a frame to the game's rules, so a script cannot get this wrong.

A panel can also be described directly. A widget gives back what it now holds:

<!-- lua: frame -->
```lua
foundry.ui_begin_panel("lamps", { x = 24, y = 80, w = 240, h = 120 })
view.on = foundry.ui_checkbox("Lamps on", view.on or false)
view.reach = foundry.ui_slider("Reach", view.reach or 2, 0, 10)
view.name = foundry.ui_text_field("name", view.name or "", 32)
if foundry.ui_button("Light one") then foundry.send("light", { reach = view.reach }) end
foundry.ui_end_panel()
```

`nil` stands for `FOUNDRY_UI_EVERY_ITEM`. The language the player chose with `foundry.locale_choose` stays chosen when
the script stops: it is the player's, and not the script's to put back.

## Verification record

On 2026-12-23 `scripts/m48/guides.py` wrote this page's files out, compiled the package with the installed `fpack`, and
compiled `tally.c` against the installed header as C99 and as C++17 for macOS, Windows and Linux.

The macOS library then ran in the engine's own test host, with this layout, these tables and the court's font. It drew
"1 lamp is lit". After its button was pressed it drew "2 lamps are lit", and after the language was changed to Polish it
drew "Świecą 2 lampy". The 3D sandbox drew the same on Metal, checked in pictures of its own frames: the panel, "2 lamps
are lit" once its button had been pressed, and "Świeci 1 lampa" when started in Polish.

On 2026-12-24 `scripts/m49/guides.py` compiled the Lua `tally` and ran it in the engine's own test host, granted everything and then
nothing, reloaded, saved and loaded each time. Its button was
pressed and the message reached a tick. It also ran headless in the 3D sandbox that day, where nobody pressed its button.
