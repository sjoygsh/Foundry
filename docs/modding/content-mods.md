# Content mods

Everything here works today, against the sandbox. It was written by doing it.

A content mod is a directory. You compile it into one file, put that file where the game
looks, and enable its content ID in the load order. Its `foundry:mod` manifest supplies its
identity, version, dependencies and license; there is no code or registration step. For the
optional native library that can accompany the same package, see
[`native-mods.md`](native-mods.md).

---

## 1. What a package is

A directory containing:

* **`.fdt` files** — records, in Foundry's authoring text format.
* **assets** — `.png` files today; more kinds later. Any layout you like.

Anything else in the directory is ignored, and names beginning with `.` are skipped, so
`.git` and your editor's swap files cost you nothing.

## 2. Your first mod

```
mymod/
  mod.fdt        # what your package is called — every package has one
  changes.fdt    # what it changes
```

```fdt
# changes.fdt — everything after '#' is a comment.

# The record type. A package carries every schema its records use, so this one is
# yours to declare — copy it from the package you are modifying.
@schema sandbox:clip {
    sheet   id
    columns u32
    rows    u32
    first   u32 (default 0)
    count   u32
    hold    u32 (default 6)
    loops   bool (default true)
}

# Overriding a record: name the same content id, and yours wins if your package is
# loaded after theirs. This one is the sandbox player's walk animation, moved to a
# different row of the sheet and run three times faster.
sandbox:clip sandbox:clip.walk {
    sheet   sandbox:textures.sprites
    columns 4
    rows    4
    first   12
    count   4
    hold    2
}
```

**Note the schema name is spelled in full.** A bare `clip` would mean `mymod:clip` — a
schema written without a namespace belongs to the package it is written in — and that is a
different record type from the one you are trying to override.

**Every package names itself**, in a `mod.fdt` at its root ([ADR-0027](../adr/0027-mods-are-content-packages.md)).
It is the first file to write and the shortest:

```
# mymod/mod.fdt
foundry:mod  mymod:changes {
    name     "Brighter Walk"
    version  1
    license  "MIT"
    requires [ { id foundry:core } ]
}
```

The record's content ID **is your package's ID**. Pick a namespace nobody else will use — it
is what keeps your record types from colliding with someone else's. `foundry:mod` is spelled
in full here for a reason: the compiler reads this file before it knows your namespace, so a
bare `mod` would not resolve.

Compile it into the sandbox's user mod directory. On macOS that directory is:

```sh
MODS_ROOT="$HOME/Library/Application Support/foundry-sandbox/mods"
mkdir -p "$MODS_ROOT"
zig build fpack -- --out "$MODS_ROOT/mymod.fpk" mymod
```

Linux uses `$XDG_DATA_HOME/foundry-sandbox/mods` (or
`$HOME/.local/share/foundry-sandbox/mods` when XDG has no override); Windows uses
`%APPDATA%\foundry-sandbox\mods`. The room sample uses `foundry-room` instead. Foundry never
falls back to the working directory when the platform user-data root is unavailable.

There is no `--name` and no `--version`: both come out of your `mod.fdt`, so there is
nowhere for a second answer to disagree from.

**A package that uses another package's record types is compiled against it.** Dependencies
are named, never searched for, so the compiler is told which compiled packages your records
are written against:

```sh
zig build fpack -- --out "$MODS_ROOT/mymod.fpk" \
    --dependency "$MODS_ROOT/other.fpk" mymod
```

`--dependency` takes a `.fpk`, is repeatable, and the schemas it declares register before
your own declarations, in the order you gave them. Naming the same file twice, or a copy of
it, is the same as naming it once; two different files that are the same package are refused,
because which one your records were checked against would be a guess. Without it, a record whose schema only the other package declares is an
unknown schema rather than a lucky find.

**A package whose `mod.fdt` `requires` another must be given it.** The compiler's last act is
to load what it just built the way a game will, and that load refuses a declared requirement
nobody supplied. The diagnostic names the `requires` line, and the fix is the `--dependency`
above.

`fpack` assembles each build in a private directory it makes and removes again, below
`--out`'s own parent by default. `--work <dir>` names a different one; you need it only when
that parent is somewhere a build must not write, or when it sits inside your package.

Then load it. The sandbox is handed a list of **content IDs**, not filenames — where your
file sits stopped mattering the moment your package started naming itself. The sandbox has no
mod screen, so it is told which packages to add; the room has one (press M), where a player
turns your package on and applies, and it loads from the next start:

```sh
FOUNDRY_SANDBOX_PACKAGES=mymod:changes zig build run -Drhi=metal
```

The sandbox discovers installed and user packages separately, combines them before resolving
the order from what the manifests say, and loads `foundry:core`, then its own package, then
yours. Your `requires` line is what guarantees the first of those is underneath you. Walk the
player around with WASD: the animation is a different colour and three times faster, and
nothing was rebuilt but your mod.

A duplicate package ID is never settled by which folder was read last. A package in `mods/`
with the ID of one the game installed is skipped with a warning, and the game's copy loads. Two
or more in `mods/` sharing an ID are all skipped, and each warning names both files.

**Overriding replaces the whole record**, so every field you want has to be in yours — a
field you leave out takes its schema default, it does not keep the original's value. §4 says
what that means in general.

### The 3D sandbox's dusk mod

`sandbox3d` uses the same package path, with application identity `foundry-sandbox3d` and
selection variable `FOUNDRY_SANDBOX3D_PACKAGES`. Its reference content-only mod is
`samples/sandbox3d/testdata/mods/dusk/`. It replaces the sample's config (EV100 exposure,
ambient luminance and where each light stands), the base's sun and lamps as light records, the
yard's sky as an environment record, and two materials (colour, roughness and emission). Since
M40 its lamps and spot cast shadows too, each with its own `source_radius`, which softens them.
No code, shader or mesh is added by the mod.

On macOS, after building the sample and compiler once:

```sh
zig build -Drhi=metal
MODS_ROOT="$HOME/Library/Application Support/foundry-sandbox3d/mods"
mkdir -p "$MODS_ROOT"
zig-out/bin/fpack --out "$MODS_ROOT/dusk.fpk" \
    --dependency zig-out/content/core.fpk \
    --dependency zig-out/content/sandbox3d.fpk \
    samples/sandbox3d/testdata/mods/dusk
FOUNDRY_SANDBOX3D_PACKAGES=dusk:content zig-out/bin/sandbox3d
```

The last command runs the installed executable; it does not build anything. Launch without
the variable to see the base lighting. `--msaa=1` and `--msaa=4` choose the demonstrated MSAA
configuration; `--shadows=off` measures the same scene without its shadow pass, and
`--environment=off` without its environments. These are
host proof switches, not saved game settings. Linux/Windows use the user-data roots above,
substituting `foundry-sandbox3d`; on Windows the tools are `fpack.exe` and `sandbox3d.exe`,
and the native build uses `-Drhi=vulkan`. A shipped runtime needs neither compiler nor SDK.

**Light records.** Since M41 a light is an engine `foundry:light` record
([ADR-0085](../adr/0085-lights-are-records-a-model-places.md)): its `kind` (`"directional"`,
`"point"` or `"spot"`), `color` (linear, 0 to 1), `intensity`, and optionally `range`,
`inner_cone`, `outer_cone`, `casts_shadow` and `source_radius`. It says what a light is and never
where. The units are [ADR-0056's](../adr/0056-photometric-light-units-and-pre-exposure.md): lux for
a directional light, candela for a point or spot, cd/m² for ambient and emission, and EV100 for
exposure. A record is checked when the package is compiled, so `fpack` refuses a cone past π/2,
a negative intensity or a colour above 1 by field.

The sandbox's config places records by ID: `{ light sandbox3d:lights.lamp_warm position {...}
direction {...} }`, where `direction` names the light's local −Z. So a mod has two ways in:
- **override a record** to change what a lamp is everywhere it stands, as dusk turns the base's
  `sandbox3d:lights.sun`, `lamp_warm` and `lamp_cool` blue and orange;
- **restate the config's list** to move lights, drop one or add one of its own, as dusk adds
  `dusk:lights.spot`.

A light a glTF model carries is imported as a record too, `<model>.light<i>`, so the sandbox's
standing lamp, `sandbox3d:models.lamp.light0`, is changed the same way.

**Environments.** A `foundry:environment` record is what surrounds a frame: it lights every lit
surface and is drawn behind them as the sky
([ADR-0083](../adr/0083-environments-are-content-prefiltered-at-load.md)). `kind "gradient"` takes
three colours, `zenith`, `horizon` and `ground`, each linear with its own luminance `l` in cd/m²,
and a `sharpness`. `kind "faces"` takes six square sRGB textures, +X −X +Y −Y +Z −Z, and a
`luminance` for a texel of value 1. Dusk's `environments.fdt` overrides
`sandbox3d:environments.day` with an evening gradient. The sandbox draws the yard's sky outdoors
and the room's indoors, and `--environment=off` draws neither.

As with every override, omitted fields take schema defaults; they do not inherit the original
record. Copy all values you intend to retain.

### Your editor, and a canonical layout

`share/foundry/fdt.tmLanguage.json`, installed beside the engine, is a TextMate grammar for
`.fdt`. Editors that read TextMate grammars (VS Code, Sublime Text, the JetBrains IDEs through
TextMate bundles) colour comments, strings, directives, numbers, content IDs, field types and
names with it.

`fpack fmt <file.fdt | dir>` lays files out canonically: indentation by nesting, no trailing
whitespace, single blank lines, one final line ending. It keeps everything inside a line exactly
as you wrote it, so columns you aligned stay aligned. `fpack fmt --check` writes nothing and
exits 1 if a file would change. A file it cannot keep exactly, such as one with an unterminated
string or unbalanced brackets, is reported and left alone.

## 3. Names

A content ID is `namespace:name`:

```
foundry:item.torch
sandbox:textures.sprites
mymod:changes
```

Both halves are lowercase ASCII: `[a-z][a-z0-9_]*`, with `.` separating segments in the
name. Nothing is normalised — not case, not whitespace, not Unicode. `Torch` is not
`torch`; it is an error. That is deliberate: normalisation would be a second specification
every external mod tool would have to reimplement identically, and any divergence would
produce IDs that differ invisibly.

Inside a file, an ID with no namespace takes the document's own. Writing the namespace out
always works and is clearer when you mean somebody else's:

```fdt
sandbox:settings sandbox:settings.main { ... }   # explicit, and always correct
```

## 4. Overriding

**Name the same content ID.** That is the whole mechanism.

* A record you define replaces one from an earlier package, completely.
* Later in the load order wins.
* Your record must use the same record type as the one it replaces. Changing a record's
  type is refused rather than merged, because everything reading it expects a shape.
* Partial edits — change one field, leave the rest — are `@patch`, whose syntax exists and
  whose behaviour does not. Today, write the whole record.

You do not need to know where the original lives, what package it came from, or how its
directory is laid out.

### Some of what a game overrides is not in the game

An application may keep a record for its own presentation — both samples do, as
`room:config.main` and `sandbox:config.main` — holding a window width, a height, a master
volume and the window's icon. It is an ordinary record of an ordinary schema, so overriding it
is the same act as overriding a lamp, and a package that does so changes the size of the window
the game opens in. The icon is a record of the sample's own `icon` asset kind — a `source`
naming a PNG of at most 256 pixels a side — so a package can ship its own image, declare the
kind as it declares any schema it uses, and point `window_icon` at it. The window takes it at
startup.

Two limits are worth knowing, and both are deliberate. **A player outranks you.** These
particular fields can also be set in the player's own preferences file, and a value they
chose wins over any package's; a value they have *not* chosen takes yours, including after a
hot reload. And **a record cannot grant itself authority**: content decides defaults, never
where files are read from, which packages load, or whether native code runs. That separation
is [ADR-0031](../adr/0031-application-configuration-and-user-data.md), and it is the reason
a mod can change how a game looks without being able to change what it trusts.

### A game's look is a record too

A game that draws its screens with Foundry's game widget set names its look in one
`foundry:ui_theme` record: an atlas texture, a font grid, sizes, eleven colours, nine-slice
patches for fixed widget parts, and icons by the game's own names. The room's is
`room:ui.theme`, in `samples/room/content/room.fdt`. Override that record, usually with an atlas
of your own, and the game is re-skinned the next time its content loads.

The field, colour and part names are fixed. A part name this engine does not know is ignored,
so a theme written for a later engine still loads. A theme that fails a check is refused as a
whole: the game logs one warning naming the field and keeps its built-in look.

## 5. Assets

An asset is a record like any other, and its identity is its content ID. The file is named
by an ordinary field:

```fdt
foundry:texture foundry:fonts.debug {
    source "whatever/i/like/glyphs.png"
    filter "nearest"
    wrap   "clamp"
}
```

`source` is **relative to your package**, and a path that tries to leave it is refused.
Nothing at runtime can look an asset up by path, so where you keep your files is your
business alone.

**Your files have to travel with your package.** The engine reads an asset's bytes at load,
from a directory named for your package beside the `.fpk` — so a mod with files is two steps
rather than one:

```sh
zig build fpack -- --out "$MODS_ROOT/mymod.fpk" mymod
cp -R mymod "$MODS_ROOT/mymod"
```

§2's mod needed only the first line because it had no files at all. An ordinary file — a
`.png`, a `.wav` — is read exactly as you wrote it, which is what the copy is for. The one
kind `fpack` *compiles* is a tile grid (§6), and that needs `--assets-out` pointed at the same
directory, so the `.fgrid` lands over the top of the sources:

```sh
zig build fpack -- --out "$MODS_ROOT/mymod.fpk" \
    --assets-out "$MODS_ROOT/mymod" mymod
```

### Derived IDs

Authoring five thousand sprites must not mean writing five thousand records, so a file with
a known extension becomes a record automatically. Drop the extension, replace each `/` with
`.`, and prefix your namespace:

```
package mymod,  textures/ui/panel.png   ->   mymod:textures.ui.panel
```

Three things to know about it:

* **It transforms nothing.** Every path segment must already be a valid ID segment. A file
  called `Panel-01.png` is an error telling you to rename it or write the ID out — not a
  silent `panel_01`.
* **An authored record wins.** If one of your records already names a file in its `source`,
  no record is derived for it. Explicit beats implicit, and never duplicates it.
* **A derived ID lasts as long as its path.** Moving the file changes the ID. If you want
  one to be permanent, write it out in a record; that is the fix, and it is one line.

`filter` is `nearest` or `linear`; `wrap` is `clamp`, `repeat` or `mirror`. Both are
optional and default to `nearest` and `clamp`. A spelling neither of them recognises is a
warning naming what is legal, and the default is used — a typo should not make your texture
disappear.

Two more optional fields say what the image is and how it shrinks:

* **`color_space`** is `srgb` (the default: a colour a person looks at, which is what a PNG
  holds) or `linear` (data — a mask, a normal map, a roughness texture — read as the numbers
  it stores). An unrecognised spelling warns and is `srgb`.
* **`mipmaps true`** builds a chain of smaller copies at load and samples between them as
  `filter` does, so a texture drawn much smaller than its size stops shimmering. It is off by
  default: a sprite drawn at its own size gains nothing from it but a third more memory.

A package written before these fields existed loads unchanged, with their defaults.

## 6. Maps

A tilemap is three records over one asset, and the split is what makes it moddable in pieces.

```fdt
foundry:tileset mymod:tiles.cave {
    texture mymod:textures.cave      # a foundry:texture, by ID
    tile    [ 16 16 ]                # pixels per tile in that image
    columns 16                       # tiles per row in it
    solid   [ 1 2 3 ]                # which tile IDs block. Everything else is floor.
}

foundry:tilemap.layer mymod:map.cave.walls {
    tileset  mymod:tiles.cave
    grid     mymod:grids.cave        # the numbers, as an asset
    order    0                       # draw order: lower is further back
    collides true
    empty    0                       # optional: this ID draws nothing at all
}

foundry:tilemap mymod:map.cave {
    size   [ 40 30 ]                 # cells
    cell   [ 16 16 ]                 # world units per cell
    layers [ mymod:map.cave.walls ]
}
```

**The numbers live in a `.grid` file, not in your `.fdt`.** A map is thousands of integers,
and a thousand integers in a content file is a binary payload wearing a disguise. Write it
the way it looks:

```
# grids/cave.grid
1 1 1 1
1 0 0 1
1 1 1 1
```

Whitespace separates, `#` runs to the end of the line, and every row needs the same number of
columns as the first. **The top row here is the top row on screen** — the compiler flips it,
because in world space Y points up.

`fpack` compiles it to `grids/cave.fgrid` and derives `mymod:grids.cave` from the path, by the
same rule §5 gives. You never name either filename anywhere else.

**Layers stack, and `empty` is how they see through each other.** A map's `layers` list is in
draw order and each layer carries its own `order`, so a floor at `-10` and the props on it at
`0` need no code to decide which is on top. A layer drawn over another one wants `empty` — the
tile ID meaning *nothing here* — or it paints an opaque rectangle over everything below. Leave
it out on the bottom layer: absent means every ID draws, and tile 0 is usually your ground.

**`collides` is a per-layer answer, and it is separate from what a layer looks like.** A layer
that says `collides true` becomes solid geometry, using its tileset's `solid` list to decide
which of its tiles block; a layer that leaves it out is drawn and walked straight through. So a
decoration pass over the same grid is a second layer that simply does not claim to collide, and
a collision-only layer — solid tiles that draw nothing, using `empty` — is the same trick the
other way round. Neither needs code to exist.

**Where a map sits is the game's, not yours.** `foundry:tilemap` says how big a map is and how
big a cell is. It does not say where in the world it goes, because a world holds many maps in
many places and placing them is what the game does with them.

**Three things you can change without owning the map.** Making water solid is one line in
somebody else's `foundry:tileset`, overridden by ID. Replacing the art is overriding a
`foundry:texture`. Adding a layer to one map is overriding one `foundry:tilemap`. None of them
means restating the map, and that is why these are three records and not one.

## 7. Animations

A sprite that animates is a **clip**: a run of cells from a sheet, and how long each is held.
The sandbox's looks like this, and yours will look like whatever the game you are modding
declared — there is no engine-wide clip type yet, deliberately.

```fdt
@schema sandbox:clip {
    sheet   id
    columns u32
    rows    u32
    first   u32 (default 0)
    count   u32
    hold    u32 (default 6)
    loops   bool (default true)
}

sandbox:clip sandbox:clip.walk {
    sheet   sandbox:textures.sprites
    # The sheet read as a grid of cells, and the run this clip plays, row-major from
    # `first`. Cell 4 of a four-column sheet is the start of the second row.
    columns 4
    rows    4
    first   4
    count   4
    # Ticks each frame is held. The simulation runs at 60 Hz, so 6 is ten frames a second
    # and 2 is thirty.
    hold    6
    loops   true
}
```

**Retiming and reskinning are both one override.** Change `hold` and the animation runs
faster or slower; change `sheet` and `first` and it plays from somewhere else entirely.
Neither needs code, and neither changes anything but what is on screen — an override that
made the character move differently would be a bug in the game, not a feature of the format.

**Timing is in ticks, not seconds, and that is on purpose.** The frame showing at any moment
is `elapsed / hold`, computed in whole numbers, so it is the same on a fast machine and a slow
one, the same in a replay, and the same after a save is reloaded. A `hold` of zero is a
mistake rather than an instant animation: the clip shows its first frame and stays there.

**A run that leaves the sheet shows nothing.** If `first + count` reaches past the last cell,
the frames past the end draw as empty rather than as whatever is next to them — in a packed
atlas, "next to them" is somebody else's sprite. An animation that disappears partway through
is this, and the fix is in `first`, `count`, `columns` or `rows`.

**Which clip plays is the game's**, the same way where a map sits is the game's. The sandbox
names its walk and idle clips in `sandbox:settings.main`, so pointing the player at a
different clip is an override of that record; a game with a proper character sheet will have
somewhere better to say it. What you can always do without owning any of that is change the
clip the game already names.

## 8. Sounds

**A `.wav` is an asset like any other**, so the shortest sound mod is a file:

```
mymod/
  drone.wav
```

That derives `mymod:drone` by §5's rule, and a game that lets you name a sound in content
can be pointed at it with no `.fdt` at all. Replacing a sound the game already has is one
record:

```fdt
foundry:sound sandbox:sounds.hum {
    source "drone.wav"
}
```

`foundry:sound` is the engine's record type, so you do not declare it — the same as
`foundry:texture` and `foundry:tileset`. `source` is relative to your package, and the file
can be called and filed however you like: nothing at runtime looks a sound up by path.

**Overriding works even when the original had no record.** The sandbox's `sounds/hum.wav`
was never written down anywhere; its id was derived from its path. Yours names the same id
and wins, and the file it points at is yours.

### What the engine will play

| Accepted |
| --- |
| WAV: PCM, 8-bit unsigned or 16-, 24- or 32-bit signed |
| WAV: IEEE float, 32-bit |
| WAV: `WAVE_FORMAT_EXTENSIBLE` wrapping either of those |
| Ogg Vorbis (`.ogg`), one stream, up to 192 kHz, as any current encoder writes it |
| Mono or stereo |

An `.ogg` derives a `foundry:sound` exactly as a `.wav` does, and the engine tells the two
apart by the file's first bytes, not its name. Vorbis is about a tenth of the size of
16-bit WAV, so it is the format for music. A sound record may also say `stream true`, which
is for compressed sounds only; a `.wav` that says it is refused. A streamed sound stays
compressed in memory and is decoded about a second ahead of where it is playing, so a long
track costs its file size rather than ten times that. It is still decoded whole once when it
loads, so a broken file is refused then, by name, rather than going silent partway through.
A game can play a few streamed sounds at once (four unless it sets otherwise), so stream your
music and keep short sounds resident.

**Anything else is refused with a sentence naming what your file actually is** — ADPCM,
mu-law and A-law included, and Opus, FLAC or Speex inside an Ogg file. Vorbis files using
floor type 0 (no encoder has written it since before Vorbis 1.0) and chained Ogg files are
refused too: re-export them. That is deliberate: a mod author gets told to transcode rather
than left with silence. So is the distinction between a file that is *corrupt* and one that
is merely *unsupported*: the second one is fine and just needs converting.

Two more refusals worth knowing:

* **A NaN or an infinity in a float WAV, or in what a Vorbis file decodes to, refuses the
  whole file.** This is stricter than the image path, which prefers a wrong-looking sprite
  to a missing one, and the asymmetry is on purpose: one non-finite sample silences
  *everything* for the rest of the session, which is the least diagnosable failure audio
  has.
* **Any sample rate is fine**, and it does not have to match the device's. A voice
  resamples as it plays, which is the same machinery that plays a sound at a different
  pitch, so a 22 kHz file and a 48 kHz one both work and neither is converted at load.

### Loops

Whether a sound loops is the *game's* decision, not the file's — there is no loop flag in a
`foundry:sound`. What is yours is making a loop that does not click: end the file at the
same point in the waveform it started at. A tone whose frequency completes a whole number
of cycles inside the file wraps silently; one that does not puts a click on every pass, and
no amount of engine is going to hide it.

### Music

A game's soundtrack is two record types, so a mod changes the music by overriding them, with
no code:

```fdt
foundry:music_playlist mygame:music.calm {
    tracks    [ mygame:music.calm_a  mygame:music.calm_b ]   # foundry:sound records
    order     "shuffle"        # or "sequential", the default
    loop      true             # start again after the last track (the default)
    crossfade 3                # seconds, between tracks and into this playlist (default 2)
    gain      1                # 0 to 4
    tempo     96               # beats per minute; 0, the default, means no beat grid
    beats_per_bar 4            # 1 to 32
    first_beat    0            # seconds into each track where beat one falls
}

foundry:music_stinger mygame:music.door {
    sound     mygame:sounds.door_sting
    quantize  "bar"            # "now", "beat" (the default) or "bar"
    gain      1
    duck      0.5              # the music's level beneath it; 1 is no duck
    duck_fade 0.1              # seconds into the duck and back out
}
```

Which playlist plays when is the game's decision; what is in it is yours. Tracks follow one
another with an equal-power crossfade, and a track shorter than twice the crossfade plays
without one. A playlist's tracks share its tempo, so a game switching to another playlist
does it on the music's next bar line, and a stinger lands on the next beat or bar of
whatever is playing. Stream your tracks (`stream true`) and leave stingers resident: a
resident stinger can start a tenth of a second after it is asked for, a streamed one needs a
second.

Overriding a playlist replaces it whole, as every record override does. It takes effect at
the next track boundary, so a track already playing is never cut. A playlist with no tracks
or more than 64, an unknown `order` or `quantize`, a crossfade above 30 seconds, a tempo
above 400, or a track that is not a `foundry:sound` is refused by name.

## 9. Navigation

A game that walks agents names a `foundry:nav_mesh` record, a recipe, and builds the mesh from it
at load. Nothing is baked, so your change is in the mesh the next time it builds. Two things in a
recipe are yours to change: what parts of the floor cost, and where an agent may leave the floor.

```
foundry:nav_area marsh:nav.area.bog { cost 30 }

foundry:nav_mesh sandbox3d:nav.walker {
    sources [ sandbox3d:models.room.collision sandbox3d:models.course.collision ]
    agent_radius 0.3  agent_height 1.8  agent_climb 0.35  agent_slope 0.785398
    volumes [
        { area marsh:nav.area.bog  min { x -1 y -0.5 z 2.1 }  max { x 1 y 0.5 z 2.8 } }
    ]
    links [
        { kind "ladder"  from { x -2.35 y 0 z -1.7 }  to { x -1.45 y 0.6 z -1.95 } }
    ]
}
```

- **An area** is its own record, with a `cost`: walking there counts as that many times the
  distance, so 30 means an agent goes a long way round. A `volumes` entry marks the floor inside a
  box with an area. A recipe may name eight areas and hold 32 volumes.
- **A link** joins two points the floor does not: `kind` is `"jump"`, `"drop"` or `"ladder"`, and
  `from` and `to` are where it starts and lands. `two_way` makes it usable both ways, `cost` adds
  to a path through it, `snap` is how far an end may sit from the floor, and `arc` is the height of
  a jump. A recipe may hold 64 links. An end that lands on no floor is logged and the link is left
  out, and the rest of the mesh still builds.
- **An override replaces the whole recipe,** as any override does, so restate the sources and the
  agent's four numbers. The link you leave out is gone, which is how `marsh` takes the drop away.

`samples/sandbox3d/testdata/mods/marsh` is a complete mod of two files, and `zig build install`
stages it beside the game. Run the sandbox with
`FOUNDRY_SANDBOX3D_PACKAGES=marsh:content` and `FOUNDRY_SANDBOX3D_NAV=show`, and the crowd changes
route. How an agent moves, what it sees and what it does on arrival are the game's. Its own records
are what a mod overrides there: the court's warden has a speed, a sight range and a sight angle in
`court:warden.main`.

### Collision: surfaces, one-sided faces and proxies

What a game collides against is a model's collision, and three things about it are yours to
write. All three are on the model's import record, so an override restates the import.

```
@schema surface { step id  land id  warden_step id }   # the court's own schema
surface court:surface.stone { step court:sounds.step_stone  land court:sounds.land_stone  warden_step court:sounds.warden_step_stone }

foundry:model_import court:models.court {
    source "models/court.gltf"
    collision true
    surfaces [
        { material "Paving" surface court:surface.paving }
        { material "Stone" surface court:surface.stone }
    ]
}

# The sandbox's rock: drawn dense, colliding as two boxes.
foundry:collision_import sandbox3d:models.rock_proxy {
    source "models/rock_proxy.gltf"
    surfaces [ { material "Proxy" surface sandbox3d:surface.stone } ]
}
foundry:model_import sandbox3d:models.rock {
    source "models/rock.gltf"
    collision_mesh sandbox3d:models.rock_proxy
}
```

- **A surface** is any record's content ID, given to the triangles of a glTF material, which
  `surfaces` names **by name**. The engine reports it in every hit and never reads it. What it
  means is the game's: the court looks up a `court:surface` record for its footsteps, and the
  sandbox names its stone, wood and metal for the overlay.
- **`one_sided true`** on a mapping makes its triangles solid from the front alone, the side their
  winding faces. A character jumps up through a one-sided ledge and lands on top of it.
- **A proxy** is a simpler collision for a dense model. A `foundry:collision_import` compiles a
  glTF of its own into a collision mesh of the same ID, with `surfaces`, `exclude` and `front` as an
  import has them. A model's `collision_mesh` names it, and the compiled `foundry:model`'s
  `collision` field then points at the proxy. A model has `collision true` or a `collision_mesh`,
  never both.
- **What `fpack` refuses,** each by its record:
  - a material the glTF does not have, or one named twice;
  - a surface that is no record, dependencies included;
  - surfaces with no collision;
  - collision and a proxy together;
  - a `collision_mesh` that is not a collision import, or is a hull.
- **Plain collision keeps its bytes.** Collision with no surface and no one-sided face is still
  version 1, so adding a mapping is the only thing that changes a mesh.
- **A large mesh carries its tree.** Collision of 1,024 triangles or more, derived or a proxy, is
  written with the tree the engine searches it by, so it loads without building one. You write
  nothing for it. The engine checks a tree when it loads one, and refuses a mesh with a wrong one.
- **A hull** is one convex shape, which collides faster than a mesh of the same triangles. A
  `foundry:collision_import` with `shape "hull"` compiles into a `foundry:collision_hull` of its
  own ID: the hull around every vertex its triangles use, after `exclude` and `front`, keeping only
  the corners. A hull has no surfaces and no one-sided faces, so its body's surface is the one a
  hit reports. A model never names a hull as its collision; a game adds a hull body by the hull's
  ID.

  ```
  foundry:collision_import mymod:rocks.boulder {
      source "models/boulder.gltf"
      shape "hull"
  }
  ```

  `fpack` refuses, by the record, a hull with `surfaces`, one whose points lie on a plane, a line
  or a point, or span less than a cubic millimetre, and one with more than 256
  corners: make a simpler shape, and the message says how many there were.

**The order a game runs a world in,** once a tick, is what makes platforms, doors and footsteps
agree. Each of the three steps is the game's:
1. It moves the kinematic bodies. Platforms move by `moveBody`. A door is swept first, then moved
   as far as the sweep allows.
2. It moves the characters, in a fixed order. Each is carried by what it stands on, pushes what
   it meets at that body's ratio, and slides.
3. It reads what they stand on, `ground.surface`, and plays or does what that surface means.

## 10. Skeletal animation

A skinned model's clips come from its import, and they carry no meaning of their own. What a clip
means is one `foundry:animation_set` record per model: which clips loop, how fast they play, which
carry the body with them, and where in a clip an event falls. Override that record, and a figure's
timing changes with no asset and no code.

```
foundry:animation_set sandbox3d:walker.set {
    model sandbox3d:models.walker
    start "idle"
    motion_joint "pelvis"
    clips [
        { name "stride" speed 2 motion true events [
            { at 0.0 event sandbox3d:event.footfall }
            { at 0.6 event sandbox3d:event.footfall }
        ] }
        { name "turn" loop false motion true }
        { name "jump" loop false events [ { at 1.0 event sandbox3d:event.land } ] }
        { name "drop" loop false events [ { at 1.0 event sandbox3d:event.land } ] }
    ]
}
```

- **`model`** is a skinned `foundry:model`, and **`start`** the clip a figure begins with.
- **A clip** is named as the model names it. Unlisted clips loop at speed 1 with no motion and no
  events. `loop false` makes a clip play once and hold its end. `speed` is above 0 and at most 16.
  A set lists at most 256 clips.
- **`motion true`** takes the body's travel out of the clip and gives it to the game, which moves the
  body by it. That joint is `motion_joint`, a root of the skeleton. A game that moves its figure by
  other means still uses that travel to keep the feet on the floor.
- **An event** is an ID at a fraction of the clip, `at`, from 0 up to but not including 1. A one-shot
  clip may also use exactly 1, its end. A clip holds at most 64. A fraction and not seconds means a
  retimed clip keeps its footsteps on its feet. What an event does is the game's: the sandbox counts
  `footfall`, and the court's warden plays a step sound for its own.
- **An override replaces the whole set,** so restate every clip you want to keep saying something
  about. A clip you leave out goes back to the defaults.

A mistake one record can show, such as a duplicate clip or an `at` out of range, is refused when the
package is built. A mistake that depends on other records, such as a clip the model does not have,
a `motion_joint` that is not a root, or a model with no skin, is named when the game builds the
figure's rig. That figure is left unanimated and the rest of the game runs.

`samples/sandbox3d/testdata/mods/pacer_quick` is a complete mod of two files, and `zig build install`
stages it beside the game. It is the set above: `stride` at twice its speed, so the sandbox's pacer
walks a square twice as wide, because each side lasts the same time. Run the sandbox with
`FOUNDRY_SANDBOX3D_PACKAGES=pacer_quick:content` to see it. Which clip plays when is the game's:
a figure names a machine, below, that says so.

### Masks, additive clips, sync groups and rises

Since M35 a set's version 2 adds four lists beside `clips`. A version 1 set means what it did.

```
    masks [ { name "upper" joints [ { joint "spine" weight 0.5 } { joint "chest" } ] } ]
    sync [ { clip "stride" group "feet" } { clip "run" group "feet" } ]
    additive [ { clip "pant" } { clip "look" } ]
    rises [ { clip "climb" rise 0.3 } ]
```

- **A mask** weights joints from 0 to 1. Each entry covers its joint and the joints below it, in list
  order, and `weight` is 1 unless given. A set has at most 8 masks.
- **A sync group** keeps clips of different lengths in step: a clip faded to from another in its
  group starts at the same fraction of its cycle, so the feet stay on the floor.
- **An additive clip** is played as a difference from its first frame, or from `reference`, a clip
  of the same model. It adds to what is below it, so a breath or a glance goes over any walk.
- **A rise** is how far a clip climbs in one lap, in metres. A climb across a ladder plays as many
  laps as the ladder's height needs.

### Machines

What a figure does with its clips is a `foundry:animation_machine` record, named by the figure.
It drives up to three layers from up to eight named parameters the game sets each tick. The
sandbox's pacer names `sandbox3d:pacer.machine`. `samples/sandbox3d/testdata/mods/pacer_back` is a
complete mod that overrides it to walk every other side backward:

```
foundry:animation_machine sandbox3d:pacer.machine {
    params [ { name "look" default 1 } { name "blocked" } ]
    layers [
        { name "body" entry "turn"
            states [
                { name "stride" clip "stride" }
                { name "turn" clip "turn" }
                { name "back" clip "stride" speed -1 }
                { name "turn_back" clip "turn" }
            ]
            transitions [
                { from "turn" to "stride" fade 0.1 when [ { quantity "finished" is 1 } ] }
                { from "stride" to "turn_back" when [ { param "blocked" is 1 } ] }
                { from "stride" to "turn_back" when [ { quantity "laps" at_least 1.5 } ] }
                { from "turn_back" to "back" fade 0.1 when [ { quantity "finished" is 1 } ] }
                { from "back" to "turn" when [ { param "blocked" is 1 } ] }
                { from "back" to "turn" when [ { quantity "laps" at_least 1.5 } ] }
        ] }
        { name "look" mode "additive" weight_param "look" weight_fade 1 entry "look"
            states [ { name "look" clip "look" } ] }
    ]
}
```

- **A layer** is `override`, the default, or `additive`. The first is the base, and it takes no
  `mask` and no weight. A later layer may name a set's `mask`, and `weight_param` makes its weight
  follow a parameter, faded over `weight_fade` seconds.
- **A state** names a clip, and a `speed` from −16 to 16, 1 unless given. A negative speed plays the
  clip backward, its travel and events reversed. `speed_param` makes the rate follow a parameter, so
  a stride keeps pace with the ground. `seek_param` instead sets the clip to the parameter's fraction,
  as a jump follows how far across a gap the figure is. A layer has at most 32 states.
- **A transition** goes `from` a state, or `"*"` for any, `to` another, over `fade` seconds. Its
  `phase` is `restart`, the default, or `keep`, which carries the time over: as the same fraction of
  the cycle when the clips share a sync group, and as the same seconds otherwise. Transitions are tried in the order listed, those from `"*"` first, and at most one is taken
  a tick. A layer has at most 64.
- **`when`** holds up to four conditions, all of which must hold. Each is a `param`, or a `quantity`
  of `"laps"` (cycles played in the state) or `"finished"` (1 once a one-shot is over), compared
  `at_least`, `below` or `is` against a number.
- **An override replaces the whole machine,** like a set.

`fpack` refuses a mistake inside one record: a duplicate name, a `to`, `entry` or `param` that the
record does not have, a base with a mask, or a limit passed. A clip, mask or additive clip the set
does not have is named when the figure's rig is built, and that figure falls back to its base player
while the rest of the game runs. A figure's machine, its layers and its parameters are saved with a
world, so a save taken mid-fade continues where it was. Run the sandbox with
`FOUNDRY_SANDBOX3D_PACKAGES=pacer_back:content`, and the pacer walks its square mirrored, with no code.

The court's warden names `court:warden.machine`: it walks and runs on a blend by its speed,
reaches with its upper body when close, and pants while it chases. A mod overriding that machine
changes how the warden moves, but not where it goes. The sandbox's pacer is told `blocked` when its
controller cannot carry it on, and its machine turns there.

### Legs, gaze and blend spaces

Version 3 of `foundry:animation_set` names a figure's legs, the chains it looks with, and its blend
spaces. Version 2 of `foundry:animation_machine` says which parameters place each blend. A set or
machine written before these versions means what it did. From `sandbox3d:walker.set`:

```
legs [
    { name "left" hip "hip.L" knee "knee.L" foot "foot.L" }
    { name "right" hip "hip.R" knee "knee.R" foot "foot.R" }
]
aims [ { name "head" joints [ { joint "neck" weight 0.4 } { joint "head" weight 0.6 } ] limit 1.2 } ]
blends [
    { name "move" sync "feet" points [ { clip "idle" x 0 } { clip "stride" x 1.0 } { clip "run" x 1.86 } ] }
]
```

- **A leg** is a hip, a knee whose parent leads up to the hip, and a foot whose parent is the knee.
  `contact_height` (0.03 m) says how close to its lowest a foot must be to count as down, and
  `max_raise` and `max_drop` (0.35 m) how far a foot may be moved to meet the ground. When a foot
  is down is read from each looping clip's own foot heights, so nothing marks it by hand. A set has
  at most four legs.
- **An aim chain** is one to four joints, each below the one before, whose `weight`s share the turn.
  `forward` (`{ x 0 y 0 z -1 }` unless given) is the way the last joint looks. `limit`, in radians up
  to π, is the most the chain turns, and past it the figure gives the point up.
- **A blend** mixes looping clips placed at points: on a line, by `x` alone, or on a full grid of
  `x` and `y`, one point at each pair. A channel plays it by its name, as it plays a clip, so its
  name may be no clip's. All its clips play at one fraction of their laps, its events are the most
  heavily weighted clip's, and `sync` puts it in a group. It has 2 to 25 points, and a set at most
  eight blends.
- **A machine's `axes`** bind each blend it plays to its parameters:
  `axes [ { blend "move" x "speed" } ]`, with `y` too for a grid. A state that plays a blend with no
  binding is refused, since the blend would never move. A state with `speed_param` divides by the
  blend's own ground speed where it is placed, so its feet keep pace.

Version 4 of the set adds `arms`, for a game whose figures hold things: [`figures.md`](figures.md) has them.

**What the game does each tick**, in this order:
1. it sets the parameters and ticks the machine;
2. it moves the body;
3. it evaluates the pose;
4. it casts a ray down from each foot into its own world and places the feet on what they hit;
5. it turns the aim chain toward what the figure looks at;
6. it puts the hands on what they hold, if the figure has arms and the game has something for them;
7. it skins.

Feet, gaze and hands are presentation: never saved, and they never move the body. `fpack` refuses a
duplicate leg, aim or blend, a range passed, a point twice at one place, or points that are not a
line or a grid. A joint, clip or blend the model does not have is named when the rig is built. Run
the sandbox and press K to drop a crate on the pacer's square. Watch the strafer circle on its
eight-way blend, and the warden in the court walk, run, plant its feet and turn its head to you.

## 11. Hot reload

In a development build the engine watches what it loaded. Recompile your package, or just
save an image, and the running program picks it up at the start of the next frame:

```sh
zig build fpack -- --out "$MODS_ROOT/mymod.fpk" mymod
```

Two rules worth relying on:

* **A failed reload changes nothing.** A package caught mid-save, or a `.fdt` with a typo,
  leaves the running program with the last thing that worked and tells you what was wrong.
  You never get a hole.
* **Never mid-frame.** Changes are applied at the start of a frame, before anything draws.

One limit: **changing a schema in place is refused** unless you bump its version. Two
packages declaring the same record type at the same version must agree about it, or nothing
could read either one's records. Add a field, raise the version, give the field a default —
content written against the old version keeps working, which is what versioning is for.

## 12. Types

The list is closed. There are no others, on purpose: every type costs three implementations
that have to agree, and a type that reaches a compiled package can never be removed.

| Type | Written as |
| --- | --- |
| `bool` | `true` / `false` |
| `i32` `i64` `u32` `u64` | `42`, `-7`, `0xFF` |
| `f32` `f64` | `1.5`, `-0.25` |
| `string` | `"text"`, with `\"` `\\` `\n` `\r` `\t` `\u{...}`; or a text block over several lines, `"""` ending one line and `"""` starting the last, whose indentation is stripped |
| `id` | a bare `namespace:name` token |
| `[T]` | `[1 2 3]` |
| `{ ... }` | `{ r 1.0  g 0.5  b 0.0 }` — named fields with no identity of their own |

An inline struct composes, which is why there is no colour type and no vector type. Anything
a mod might want to override *on its own* should be a record with a content ID instead;
that choice is the most consequential one a schema author makes.

## 13. When something is wrong

`fpack` prints the file, the line, the column and the line itself with a caret under the
problem. It reports every mistake it can rather than stopping at the first, and it exits
non-zero.

At runtime, a failure names the content ID and distinguishes between kinds that have
different fixes — an asset that is *missing* is a different sentence from one that is
*corrupt*, and a record that is not the type you asked for is a third. That distinction is
deliberate and tested.

## 14. What this does not cover yet

See [`README.md`](README.md) for the honest list. The short version: the room's mod screen is
the only mod manager so far; there are no partial edits (`@patch` and `@remove` are reserved
but refused); and native code has no signing or sandboxing. Code tiers are documented separately: [`script-mods.md`](script-mods.md) for a
sandboxed Lua file that runs on the world's tick and can be edited while it runs, and
[`native-mods.md`](native-mods.md) for native package loading and the C ABI.
