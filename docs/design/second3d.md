# Design: M50 — The second 3D sample: `samples/belfry`, a third-person body, save slots, and mods a player manages

**Status:** Complete 2026-12-29 (tag `m50`). Accepted 2026-12-25 as written (§18), when the owner asked to begin. Where a Resolution below differs from §§1–18, the Resolution holds.
**Date:** 2026-12-25
**Baseline:** `8150a73`, tag `m49`. M0–M49 are complete.
**Decisions:**
- **Constraining it:**
  - I1 to I5, I8 and I9;
  - ADR-0017 (a sample is not a game), ADR-0040 (a selection applies at the next start; consent is the host's alone), ADR-0047 (unsigned, labelled pre-releases);
  - ADR-0051 and ADR-0075 (collision without dynamics), ADR-0073 (inverse kinematics corrects a pose), ADR-0102 (a save carries its package set), ADR-0105 (a policy per mod).
- **Accepted with it:**
  - [ADR-0114](../adr/0114-a-players-grants-live-in-the-profile.md): what a player allows a mod is kept in the profile, per version, and a save never brings it.
  - [ADR-0115](../adr/0115-a-save-slot-is-one-file.md): a save slot is one file, holding its label, its picture and the save.
  - [ADR-0116](../adr/0116-a-character-has-its-own-up.md): a character has its own up.
  - [ADR-0117](../adr/0117-hands-hold-points-the-game-finds.md): a figure's hands hold points the game finds.

## 1. Purpose and boundary

The roadmap's row, quoted: "A game slice built only from the above, played by someone who did not build it; also
a third-person body, a save game, the mod screen and profiles, and the sample published as a labelled
pre-release; also a save's package set applied as a profile, and save slots, thumbnails and a save screen (M47);
also the screen that asks the player for what a mod `wants` (M48)."

It closes Phase 6. M27 to M49 were each proved in a corner of a sample. This milestone asks whether they hold
together in one small game, in the hands of somebody who has not read the code.

**The runnable result: `samples/belfry`.** A bell tower stands in the sea at dusk, and the tide is coming in.
The player is its keeper, seen from behind. They find three weights, fit them to the bell's hoist, climb to the
top and ring it, before the water or the sextons get them. §3 describes it.

**The exit:**
- somebody who did not write the sample plays it on macOS/Metal and on Windows/Vulkan, from the very archives to
  be published. They report that they understood the goal from its own screens, reached an ending, saved and came
  back to a save, and turned a mod on (§14.4);
- a scripted play-through reaches each ending, and replays to the same hash every tick;
- a run that saves and a run that loads that save are the same run from there on, tick for tick;
- a content mod, a Lua mod and a native mod work in it at once. Each was turned on through its own screens, and
  has only what the player allowed;
- a save made with those mods, opened without them, says what differs and offers to bring them back;
- the pre-release is published, once the owner says yes to that publication.

**In:** the sample; the engine pieces that earlier designs left to M50 by name (§13 maps each); one fault in the
release build (§12); and two questions about the PC's test time (§15).

**Engine work is limited to what was already left here.** "Built only from the above" is the test this milestone
sets, so §§4–9 are the whole list. If a step finds another engine change it cannot do without, it stops and puts
it to the owner, as M26 did.

**Not in, each with its owner (rule 17):**
- **Applying a changed mod selection while running:** M121. Here it applies at the next start (ADR-0040).
- **Publishing slots, pictures, hands or a character's own up in the table:** M115, or an earlier milestone if one
  needs a new table version first. `FoundryApi_v10` is frozen, and no mod has asked for these.
- **Dates in the player's own format:** M147. The save screen shows time played and puts the newest first (§7).
- **Finding, downloading or updating mods:** M123.
- **A block that falls, rolls or stacks:** M51 and M52. The block here is pushed along the ground (ADR-0075).
- **Fingers:** M54, with full-body solving. The figure's hand is one joint.
- **A Linux release:** M137. **Certification:** M150.
- **A second level, an inventory, combat, a score:** not planned. Those are a game's (ADR-0017).

## 2. What exists

Read from the code at the baseline.

- **`samples/court`** (about 11,000 lines with tests) is the model for a playable sample. It has phases, menus as
  `foundry:ui_layout`, English and Polish, rebinding, music and spatial sound, and scripted play-throughs replayed
  against a twin. It is first person, keeps its state in one plain struct, saves nothing and runs no mod's code.
- **`samples/sandbox3d`** has the rest: a `scene.World` with saved components, moving platforms, a crowd, particles,
  native and Lua mods with a policy each. It takes consent and grants from environment variables
  (`main.zig:532`, `grants.zig`).
- **`samples/room/mods_screen.zig`** (996 lines) is a mod screen over the public table alone. It has profiles,
  order, conflicts and problems. It is laid out in code, for a mouse, with no consent and no grants.
- **`app.ModSet` and `app.profiles`** keep profiles as `foundry:profile` v1: a name, the ordered packages, and
  native consents by `{id, version}`. `consented` and `setConsent` exist (`mods.zig:359`), and **no host calls
  either**. Grants are kept nowhere. The profile store passes no migrations to its settings files.
- **A manifest's `wants`** reaches the host in `mod.resolve.Entry`. The host's `PolicySource` is asked once, when
  a mod is loaded (`abi/host.zig:689`).
- **`scene/save.zig`** writes `.fsav` v2 with the package set, and `compare` reports what differs. Reading the
  package set needs the whole file. `Os.readFileConfined` reads a file whole or refuses it.
- **`render3d`** reads one small thing back: a frame's luminance, copied into a buffer per frame slot and read when
  the slot comes round (`renderer.zig:3186`). Nothing gives a game a picture. The RHI has the copy on every backend.
- **`ui.Screen`** has scrolling, repeated rows and images, but an image names an icon in the theme. A row cannot
  show a picture made at run time.
- **`physics3d`** has one up a world, set before any character exists. A character is carried by a moving body and
  pushes a pushable one (M37). What it stands on is reported as a surface ID.
- **`anim`** has `ik.twoBone`, `Feet` and `Aim`. The generated figure has a shoulder, an elbow, a wrist and one hand
  joint on each side, and clips to idle, walk, stride, run, turn, jump, drop, climb and reach.
- **No player climbs anything today,** and no third-person camera exists.

## 3. The slice

### 3.1 What a person does

One level, a tower about 25 m tall with a yard round its foot. It should take five to ten minutes. That figure is
a guess until Step 9's play, and it is tuned by content.

1. **The yard.** Weed slows the keeper, wet stone slides, and boards are quick. The first weight lies here. A block
   pushed against the wall makes the step up to a ledge.
2. **The tower's inside.** A ladder, a ledge to hang from and pull up on, and a counterweight lift that carries the
   keeper. Sextons walk their rounds by lamplight and chase the keeper on sight.
3. **The buttress.** A curved wall grown over with mussels, which the keeper's boots hold to. They walk up it, and
   their own up turns with it (§4).
4. **The bell chamber.** Three weights on the hoist, then the rope.

**The tide rises in stages,** each at a tick from the start of the game. Water over the keeper's head sweeps them
away. The lower yard floods first, so a weight left there has to be fetched early.

- **Won:** the bell rings.
- **Lost:** caught by a sexton, or swept away. The end screen offers the latest save, or the start.
- **Carrying a weight,** the keeper can walk and climb steps. They cannot run, hang or climb a ladder. The lift is
  how weights go up.

### 3.2 Why these pieces

Each uses something M27 to M49 built, so the play-through is their regression test together: background loading and
runtime meshes (the water's surface), particles (spray, lamp sparks), streamed music and spatial sound, navigation
and a crowd (the sextons, and crabs that scatter), animation machines, feet and aims, platforms, pushing and
surfaces, all three kinds of shadow, environment and automatic exposure (a dark stair, then the open roof), scalable text,
layouts, actions and pads, two languages, saves, and mods of all three tiers.

### 3.3 State lives in a world

The court keeps a struct. `belfry` keeps its state in a `scene.World`, as components with schemas in its package:
the keeper, each weight, the block, the lift, each sexton, and one entity for the tide and the rules. Two things
follow: the world is what gets saved, and a mod can see and add to it through the table like any other world.

**What is not in the world is rebuilt from it:** physics bodies, navigation agents and paths, voices, particles and
poses in flight. This matters for saving. If a running game kept a path that a loaded one had to search for again,
the two would drift apart. So **taking a save also rebuilds that derived state in the running game, on the same
tick,** by the same function a load uses. The game that saved and the game that loaded are then equal by
construction, and one test proves it at every tick after.

### 3.4 Everything is content

`belfry:content` holds every position, speed, time, word and sound (I5): `belfry:rules`, `belfry:surface`,
`belfry:ladder`, `belfry:ledge`, `belfry:weight`, `belfry:lift`, `belfry:sexton`, `belfry:tide`, `belfry:camera` and
string tables in English and Polish. A record that is wrong is refused with a log line, and the sample says what it
cannot do.

## 4. Up, for one character (`physics3d`, ADR-0116)

`collision-extras.md` §3 gave a world one up, and said an up that changes each step "is a different controller, not
a field". Reading the controller again shows it is nearly a field. Every step of a move already works along one local
`up`, and the tilted-world test shows that any up gives the same answers.

- **A character has its own `up`,** copied from its world when it is added. `World.setUp` keeps its rule and
  supplies the default.
- **`World.setCharacterUp(handle, up) error{InvalidUp, InvalidPose, Blocked}!bool`** turns it. The capsule pivots about its
  lower sphere's centre, not its feet: in an inside corner that sphere already touches both faces, so only the
  upper part moves. If the turned capsule would overlap something, the answer is `Blocked` and nothing changes.
- **The ground is asked for again at once.** Without that, the next move would neither step nor snap.
- **Walkable, steps, snapping and ceilings** follow the character's up. A carrier turns its rider about the rider's
  up. A pushed character moves under its own.
- **The game chooses the up.** `belfry` turns it toward the ground's normal, a bounded angle a tick, while the surface
  underfoot is one its content says holds. It turns back to +Y otherwise. The engine never turns a character by itself.

**Nothing at +Y may change.** The four court digests, sandbox3d's five pins and `up_tests.zig` stay bit for bit.

**In the public table,** `physics3d_character_feet` answers feet from the world's up. It moves to the character's own,
which is the same value for every character a mod can make.

## 5. Surfaces that change how the keeper moves (`belfry`)

`collision-extras.md` §18 left "a friction or speed a surface sets **in the controller**" to M50. Its own §6 says
`physics3d` interprets nothing about a surface, and I5 agrees. **This design keeps §6 and corrects the row:** the
controller moves what it is asked, and the game decides what to ask.

`belfry:surface` gives each surface a `speed` (a scale), a `grip` (how quickly the keeper's velocity follows the
stick, so that wet stone slides), a `holds` flag for §4, and its footstep. The body reads the surface from the last
move's ground, so it is one tick behind. That is deterministic, and cannot be felt.

## 6. Hands (`asset`, `anim`, `scene`, ADR-0117)

- **`foundry:animation_set` v4 gains `arms`:** a name, the shoulder, elbow and wrist joints, and the grip, which is
  where the palm is from the wrist. v3 sets read as before. An arm that is not a chain in the skeleton is refused by
  name, as a leg is.
- **`anim.Hands`** holds, for each arm, a world point or none, and a weight that eases in and out as `Aim`'s does. It
  solves with `ik.twoBone`, keeps the clip's own elbow direction, and lets go when the point is out of reach. The
  wrist may be given a rotation. The grip's offset is solved after it, or the palm would miss.
- **`scene.animation.Figure`** applies hands last, after feet and aims, because both of those move the shoulders.
- **It is presentation:** never saved, stepped once a tick, and nothing in the simulation reads it (ADR-0073).
- **The game finds the points** with its own queries: a rung, a ledge's edge, the sides of a weight, the block, the
  bell rope.

**Climbing is the sample's.** A ladder is a record with a foot, a top, a facing and a rung spacing. A ledge is found
by three queries `physics3d` has: a cast forward to the wall, a cast down beyond it to a top that can be stood on,
and an overlap to see that the keeper fits. Pulling up is a move up and then forward through the controller, never a
teleport, so it cannot end inside a wall.

## 7. Save slots (`platform`, `scene`, `app`, ADR-0115)

**One file for each slot,** `<user data>/saves/<key>.fslot`. In order:
- a versioned header: the label, where the player was (a string key), ticks played, when it was saved, the packages
  it was made with, the picture's size, and the length and hash of the save;
- the picture, as plain sRGB bytes;
- the `.fsav`, unchanged, which `app` never interprets.

One file, replaced whole, cannot lose its picture or show another save's.

**`app.Slots`** follows `app.profiles.Store`: `list`, `read`, `write` and `remove`, with numbered files, so a label
never becomes a path. **Listing reads only the front of each file,** through a new
`Os.readFilePrefixConfined`, so fifty saves do not mean fifty worlds read. `belfry` offers eight slots and one autosave,
written when a weight is fitted. The store allows 64.

**Every byte of a slot is untrusted.** Players share saves. Sizes are bounded before anything is allocated, and a file
that is cut short, malformed, from a newer version, or whose save does not match its hash is listed as unusable with
the reason. It is never deleted for them. The header is for showing. What loads is decided by the `.fsav` alone.

**`scene.save.readPackages(gpa, bytes, limits)`** answers which packages a save names without building a world. The
private reader already does this.

**Writing does not hold up a frame.** The world is copied out on the tick. The file is written on the background pool,
and the slot shows as saving until it is done. Quitting waits for it.

**When it was saved** is a UTC time used only for sorting. Showing it properly needs time zones and date formats, which
are M147's. The row shows the picture, the place, the time played and the mods.

## 8. A picture of the frame (`render3d`, `ui`)

- **`Renderer.requestCapture(size)`** asks for a small picture of the next frame. **`takeCapture()`** gives it a few
  frames later, as sRGB bytes with its frame's number, or nothing yet.
- **It takes the path exposure already takes:** reduce the lit image on the GPU, tone it into a small target of its own,
  copy that into the frame slot's buffer, and read the buffer when the slot comes round. No frame waits for it, and no
  RHI type appears. Reducing first matters, since toning one pixel in thirty would shimmer. (Since Step 13 one pass does both.)
- **The picture has no menu in it,** since 2D is drawn afterwards. It is cropped to 16:9 from the middle, at 320 × 180.
- **A device that is lost, or a window that is minimised,** gives no picture. The save is written without one after
  thirty frames, and its row shows the place's icon.
- **`ui.Screen` gains `image(node, source)` and `imageAt(node, item, source)`,** asked before the theme's icons, so
  that a repeated row can show its own picture. The layout record does not change.

## 9. What the player allows (`app`, ADR-0114)

**`foundry:profile` v2** adds `grants`: for a package and a version, the names allowed and the names refused. An entry
means the player was asked. A new version, or a name not in either list, asks again. v1 profiles migrate, and the old
file is kept once, as settings do. The migration must be given to both reading and writing a profile, or every
existing profile would read as another build's.

- **`ModSet.answer` and `setAnswer`** sit beside `consented` and `setConsent`.
- **`ModSet.unanswered()`** lists what the loaded set still has to ask: native code without consent, and wants without an
  answer.
- **`ModSet.createProfileFrom(name, packages)`** makes a profile from an ordered list, keeping names that are not
  installed. It copies consents and grants from the current profile, only where the package and its version match what
  is installed. **It takes none from the list,** because a save comes from anyone.

**When the player is asked.** Content is mounted, then the question screen runs, and only then are libraries opened and
policies given. So an answer counts from this start, and no mod's code has run before it. A refused native mod keeps its
content and loads no code. A refused grant is `REFUSED` to the mod, which it must already handle.

**The screen says plainly what each thing means,** from string tables: "move the camera", "change your key bindings". For
native code it says that the mod can do anything the player's own programs can, and that Foundry does not check it.
"Allow" is never the focused button, and there is no "allow all".

**None of this is in the table.** Consent is the host's alone (ADR-0040, decision 5). A mod cannot read what another was
allowed.

## 10. The sample's screens

All are layouts in content, in two languages, for mouse, keys and pad, in the court's look.

- **Title, pause, options, controls and end screens,** as the court has them.
- **Saves:** rows with a picture, the place, the time played and the mods. Load, save, rename, delete. Deleting and
  overwriting ask first.
- **"This save was made with other mods."** Shown when `compare` finds a difference. It lists what is missing, added,
  changed or moved, with three choices: load anyway, load with its mods, or back. "Load with its mods" makes the profile
  (§9), notes the slot in the preferences, and asks the player to quit. The next start asks what it must and opens that
  slot. A mod that is not installed is named, with the folder it belongs in.
- **Mods:** profiles, the ordered list, conflicts, problems, and what each mod was allowed, which can be changed there.
  Changes apply at the next start, and the screen says so.
- **Questions** (§9).

**The mod screen is built on `app.ModSet` directly,** not on the public table as the room's is. The room has already
proved that a mod could build that screen, and this one must also show consent, which the table never carries.

## 11. Mods

The sample loads all three tiers from `<user data>/mods`, scripts included. Three examples live in its `testdata`, built
from the guides and never installed with it:
- **`neap`, content:** a slower tide and a calmer sky;
- **`wisp`, Lua:** a light that leads the keeper to the nearest weight, with a panel; it wants `shadows`;
- **`gull`, C99:** a gull that steals a weight if it is left in the open; it wants `camera`, for one look at the theft,
  and saves where it is.

## 12. One copy fewer, and a broken release

**Rebinding moves into `app`.** Hearing the next press, refusing a clash and putting back the defaults are about 450
lines in the court. A third screen would be a second copy of them. `app.Rebinding` takes them, the court's copy goes, and
the screen stays each sample's own. This is what M14 did with the mod set. The rest of the court's shell is wording and
layout, and `belfry` writes its own.

**`zig build dist -Dapp=editor` stages the wrong content.** `build.zig:1362` picks a package by its place in a list, and
`sandbox3d` was put into that place later. The published editor was built before that. Packages are now found by name,
and a test stages each app's description and checks that its own package is in it.

## 13. Every item earlier designs left here

| Item | From | Section |
| --- | --- | --- |
| A third-person player body, on the animation machine | `playable3d.md` §13, `animation3d.md` §14, `animation-logic.md` | §§3–6 |
| A save game, proved in the sample | `playable3d.md` §13 | §3.3, §7 |
| Save slots, thumbnails and a save screen | `saves.md` §14 | §§7, 8, 10 |
| A save's package set applied as a profile | `saves.md` §14, ADR-0102 | §§9, 10 |
| The mod screen and profiles in a 3D sample | `playable3d.md` §13 | §10 |
| The screen that asks for what a mod `wants` | `public-api-v10.md` §16, `lua-3d.md` §1 | §9 |
| A hand on a rung, a ledge, a door | `animation-ik.md` §18 | §6; no door, but the same call serves one |
| An up that changes with each step | `collision-extras.md` §18 | §4 |
| A friction or speed a surface sets | `collision-extras.md` §18 | §5, corrected to the game |
| A published, labelled pre-release | `playable3d.md` §13 | §14.5 |

## 14. Platforms and verification

### 14.1 Platforms

- **macOS/Metal and Windows/Vulkan:** built, run, played and published.
- **Linux: compile-only.** `3d.md` §10.2's trigger, a change specific to Linux, is not met. The prefix read is POSIX code
  the Mac runs too.
- **The new GPU work** is one small target and one copy. Both are read back on Metal and Vulkan.

### 14.2 Tests

- **Up:** every pin at +Y unchanged; a walk round an inside corner, under a ceiling and back; `Blocked` leaves everything
  as it was; a carrier under a tilted rider.
- **Hands:** the palm lands within 1 mm of a point in reach, for a turned wrist too; out of reach lets go with no jump;
  a set naming a broken chain is refused.
- **Profiles:** v1 fixtures migrate; asked, refused and new names; a profile from a list takes no consent from it.
- **Slots:** every refusal in §7, by a sweep that cuts a good file at each length and flips each header byte; two copies
  of the game writing at once; a full disk.
- **Pictures:** pinned on the null backend; a reference within ±2/255 on Metal and ±3/255 on Vulkan; no frame waits.
- **The game:** each ending scripted; the replay's twin; a save taken at many ticks, on the lift, on a ladder, on the
  curved wall and mid-chase, where the saver and the loader stay equal; a save re-saved byte for byte, and carried
  between the Mac and the PC.
- **Mods:** the three together, with everything allowed, with nothing, and removed after a save.

**Each new guard is broken once and seen to fail.**

### 14.3 Budgets, read inside the paced loop at ReleaseSafe

| What | M5 | A750 |
| --- | --- | --- |
| Frame work at 60 Hz, p95 | 16.67 ms, no skipped frame | the same |
| The keeper's move, p95 | 0.25 ms | 0.25 ms |
| Feet, aims and hands for one figure, p95 | 0.05 ms | 0.10 ms |
| The tick that takes a save, rebuilding included | 8 ms | 12 ms |
| A frame that makes a picture, extra CPU | 0.20 ms | 0.40 ms |

### 14.4 The play

An agent cannot claim this (`playable3d.md` §10.5). On each of the two systems, somebody who did not write the sample
starts it from the archive with nothing but its own screens. They say whether they understood the goal, how it ended,
whether they saved and came back, whether they turned a mod on, and what confused them. The owner may be that person,
as in M26. What confused them is fixed before publishing, and does not wait for a later milestone.

### 14.5 The pre-release

`v0.50.0-preview`, in the form ADR-0047 set: a macOS and a Windows zip, `foundry.h` as a file of its own, checksums, and
notes that say it is unsigned, how to open it, what it needs, and that native mods are not checked. The archives are run
before publishing, and once more as downloaded. **Publishing is a separate yes from the owner at that step.** Accepting
this design is not that yes.

## 15. The PC's test time

The owner asked for shorter PC steps, and M49 left two questions here.

**The no-graphics suite leaves the PC.** The Mac runs it on every commit. On the PC, the Vulkan Debug suite covers the same
modules, `platform`'s Windows code among them. Eleven tests need the null renderer, and their logic is the same on every
system. The matrix that `courier` repeats goes too. *The risk* is a fault in those eleven that appears only when run on
Windows. The Windows null `check` still compiles them, and each phase's last milestone runs the full suite there once.
M50 is Phase 6's last, so Step 14 runs it.

**Building the PC's tests on the Mac waits for a number.** Linking them on the Mac works: 95 seconds for all of them. But
they carry the Mac's paths, and tests that need built mods would skip without a word. Making them portable is a step's
work, and no record says how long the PC's builds take. So Step 14 records the time of every part, and **M51's design
decides** with that in hand.

## 16. Implementation order — 16 bounded steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit. There is no automatic chaining.
Steps 1 to 6 do not depend on one another, so they can be drafted side by side by subagents, then checked and committed one
at a time.

### Step 1 — `physics3d`: a character's own up
§4. **Exit:** a character walks from a floor up a wall and back, and every pin at +Y is unchanged.

### Step 2 — `asset`, `anim`, `scene`: hands
§6's set v4, `anim.Hands` and the figure's correction. **Exit:** both palms stay on a moving bar, with a turned wrist, and
let go smoothly out of reach.

### Step 3 — `app`: grants in the profile
§9 without its screen. **Exit:** an answer survives a restart, a new version asks again, and a profile made from a save's
list carries no consent from it.

### Step 4 — `platform`, `scene`, `app`: save slots
§7. **Exit:** a list of 64 slots reads no world, and every damaged file is refused by name.

### Step 5 — `render3d`, `ui`: the picture
§8. **Exit:** a frame's picture matches its reference on Metal, no frame waits for it, and two rows show two pictures.

### Step 6 — `app`, `build.zig`, `scripts`: rebinding, releases and the PC's suites
§12 and §15's first part. **Exit:** the court's rebinding tests pass on `app.Rebinding`, and each app stages its own content.

### Step 7 — `belfry`: the package and the figure
The sample's module, its place in the bar, and `scripts/m50/`: the level, props, textures and sounds, and the figure with
new clips to hang, shimmy, pull up, climb, land, carry and push. **Exit:** the tower draws on Metal with every clip
playing, and the generator repeats byte for byte.

### Step 8 — `belfry`: the body and the camera
§§4–6 in the sample: running, jumping, ladders, ledges, the curved wall, surfaces, pushing, carrying. The camera follows on
a boom that a sphere cast shortens at walls. The yaw that steers the keeper is tick state, and the rest of the camera is
presentation. **Exit:** a scripted tour does every verb, and replays exactly.

### Step 9 — `belfry`: the game
Weights, hoist, lift, tide, sextons, crabs, and the endings, all in the world of §3.3. **Exit:** scripts reach all three
endings and replay exactly, and the owner has tried it once for length and feel.

### Step 10 — `belfry`: how it looks and sounds
Lights and shadows, sky, exposure, water, particles, buses, spatial sound and music that follows the chase. **Exit:** the
scripts' hashes are unchanged by all of it, and the frame is in budget on Metal.

### Step 11 — `belfry`: menus and saves
§10's menus and save screen, in two languages. **Exit:** the saver and the loader stay equal at every tested tick, and a
script saves, dies and loads by pad alone.

### Step 12 — `belfry`: mods
§9's questions, the mod screen, the other-mods screen, §11's three mods, and the guides. **Exit:** the three run together with
only what was allowed, and a save made with them brings them back through the screens.

### Step 13 — Metal, from a relocated install
`dist -Dapp=belfry`, the scripts windowed from a read-only copy, and §14.3's budgets. **Exit:** everything passes paced, with
no skipped frame.

### Step 14 — Windows/Vulkan
The same on the PC, with and without validation, `gull` as a DLL, a save crossing both ways, the full null suite once, and the
time of every part. **Exit:** every run is clean, and the times are in the record.

### Step 15 — The play and the pre-release
§14.4 on both systems, the fixes it asks for, then §14.5 when the owner says yes. **Exit:** both reports are in, and the
published files run as downloaded.

### Step 16 — Close M50, and Phase 6
Resolve each discrepancy by a dated note:
- **`collision-extras.md` §3, §6 and §18:** a character's own up, and surfaces staying the game's;
- **`animation-ik.md`, `animation-logic.md`, `animation3d.md`:** hands, and the third-person body;
- **`saves.md`, `playable3d.md`, `public-api-v10.md`, `lua-3d.md`:** what each left to M50;
- **`mod-management.md`, ADR-0040 and ADR-0102:** profile v2, and a set applied as a profile;
- **`distribution.md`:** the editor's package, and the new release.

Then ADR-0114 to ADR-0117 to implemented and into `CLAUDE.md` §4.1; its §4.3, §4.5 and §9; the roadmap, with M51's, M115's and
M147's additions; `AGENTS.md`; the README; the design index and `PROJECT_STATE.md`. Clean the PC and the Mac, and tag `m50`. Push
when asked. **Exit:** every document names M50 and Phase 6 complete, and nothing names a contract the code does not have.

## 17. What stays open, deliberately

| Item | Owner |
| --- | --- |
| Slots, pictures, hands and a character's up in the public table and in Lua | M115, or the first milestone before it that adds a table version |
| A changed selection applied without a restart | M121 |
| When a save was made, as a date the player reads | M147 |
| Building the PC's tests on the Mac | M51's design, with Step 14's times |
| Fingers | M54 |
| Blocks that fall and stack | M51, M52 |
| A Linux release of the sample | M137 |

## 18. Decisions acceptance fixes

Every choice is recommended as written.

| # | Choice | Where |
| --- | --- | --- |
| 1 | The sample is `samples/belfry`: one level, a bell tower in a rising tide, third person, five to ten minutes | §3 |
| 2 | Its state is a `scene.World`, and taking a save rebuilds derived state in the running game, so saver and loader are the same run | §3.3 |
| 3 | A character has its own up, which only the game turns; this corrects `collision-extras.md` §3's "a different controller" | §4, ADR-0116 |
| 4 | A surface's speed and grip are the game's, correcting §18 of the same document, which put them in the controller | §5 |
| 5 | Hands hold points the game finds, through `foundry:animation_set` v4; climbing itself is the sample's | §6, ADR-0117 |
| 6 | A slot is one file with its picture; eight and an autosave; the save's date is not shown until M147 | §7, ADR-0115 |
| 7 | The renderer gives a small picture a few frames later, and no frame waits | §8 |
| 8 | What a player allows is kept in the profile, by version, and asked before any mod's code runs; no "allow all" | §9, ADR-0114 |
| 9 | "Load with its mods" makes a profile, takes no consent from the save, and applies at the next start | §§9, 10 |
| 10 | The mod screen is the host's own, over `app.ModSet`, since consent is never in the table | §10 |
| 11 | No new table version; these pieces are published by M115 or the first version before it | §1, §17 |
| 12 | Rebinding moves into `app`, and the editor's release is mended | §12 |
| 13 | The PC stops running the null suite, except at each phase's last milestone | §15 |
| 14 | Building the PC's tests on the Mac is decided in M51's design, from times Step 14 records | §15 |
| 15 | Played by a person on macOS and Windows; Linux is compile-only | §14 |
| 16 | `v0.50.0-preview` is published only on a separate yes at Step 15 | §14.5 |
| 17 | Sixteen steps, the first six drafted side by side; a step that is too big is split, not the milestone | §16 |

Nothing blocks Step 1 once these are accepted.

## Resolution — Step 1: a character's own up (2026-12-25)

A character walks from a floor up a wall, under the ceiling, down the other wall and home, and then all of it backwards, on
boxes and on a mesh. Two runs give the same bytes.

**Where it is.** `Character.up` and `Character.up_rotation`, copied from the world by `addCharacter`.
`World.setCharacterUp(handle, up)` turns them, and `SetCharacterUpError` names what it refuses. Every use of the world's up in
the controller is now the character's: moves, carries, pushes, steps, snaps, ceilings, and the choice among the faces of a
box's or a hull's edge. `physics3d_character_feet` reads it too. The world's up is only what a new character is given.

**At +Y nothing moved.** The court's digests, sandbox3d's pins and `up_tests.zig` pass unedited.

**What the step settled:**
- **It takes no allocator,** like `setPush`. A stale handle is false, but an up that is no direction is refused first.
- **The up a character already has changes nothing, not even by rounding.** A game may then ask every tick without its
  character drifting.
- **What it stood on stays its ground while that is still walkable.** The lower sphere has not moved, so nothing need be
  asked. The ground is probed when the old one is too steep under the new up, was put elsewhere, or was never there.
- **A turn between a lift's move and its rider's keeps the carry owed.** The lift is judged where the rider last stood on
  it. Judged where it now is, a rising lift would block every turn, and a sinking one would lose its rider.
- **A one-sided wall blocks a turn from its front.** The controller judges such a face from the capsule's centre, and a
  turn can swing the centre behind it. So a turn is judged from the lower sphere's centre as well.
- **Only the end of a turn is tested,** as §4 says. One large turn can pass something thin, so a game turns by a bounded
  angle. The test's game turns 6 degrees a tick.
- **The feet move when a character turns,** since the lower sphere's centre is what stays. A game that keeps feet of its own
  reads them again after a turn.

**A limit found, older than this step, and mended in it.** The ground probe took the first face it met. Where the lower
sphere touched a floor and a steep face that leans back from it, both were met at once, and the lower body handle won. If that
was the steep face, the character was told it was on nothing, though it was held. It happened at +Y, by the order two boxes
were added, and in the middle of a turn: 35 of the corner walk's 1,590 ticks.
- **Now, of the faces a ground probe meets at once, one that can be stood on wins,** whichever body or triangle it belongs
  to. At once is within `cast_tolerance` of travel, 0.01 mm. The probes for ground, for a step's landing and for a snap all
  follow it.
- **A floor met any later is still behind the steep face,** and holds nobody: one 0.1 mm lower is not chosen.
- **Nothing else changed.** Two walkable faces tie as they did. A slide, a pushed body and the public queries choose as
  they did.
- **This does change an answer at +Y,** the wrong one above. ADR-0116's fourth decision is about a character's own up,
  and no pin or digest moved.
- **The corner walk now has no ungrounded tick,** and `probe_tests.zig` presses a character into corners of six leans at
  three speeds, as boxes and as a mesh, in both orders, with none either.

**Guards broken, and each seen to fail:** the world's up used for a move, for walkable ground, for the ground probe, for a
push, and for the face choice in a cast and in a probe; the world's up not copied; the capsule not turned; a pivot about
the feet; no ground asked for; a ground kept when too steep, or when put elsewhere; the serial not synced; an owed carry
spent; the carrier judged where it now is, or not at all; no overlap test; no one-sided test; no coordinate test; the same
up rounded again; a long up, a NaN up and an up not normalised; an up stored before `Blocked`; the ABI's feet by the
world's up. For the probe: the old rule; one body only; no tolerance, and one a hundred times wider; a steep face let displace
a floor, and a floor not let displace a steep face; a slide given the probe's rule.

**Tests:** 16 new ones in `character_up_tests.zig` and 5 in `probe_tests.zig`, and the ABI's feet asked of a turned character in an
existing one. The whole null suite: 3,897 pass and 10 are skipped, of 3,907.

## Resolution — Step 2: Hands that hold (2026-12-25)

**What exists.** `foundry:animation_set` v4 has `arms`. A rig carries them as `anim.Arm`. `anim.Hands` holds each palm on
an `anim.Hold`: a world point or none, a rotation or none, and how firmly. `scene.animation.Corrections` has `hands`, a
`Grasp`, and `Figure.correct` runs it last. It knows no rung and no ledge. Nothing is saved, and nothing reads a clock.

**Pinned:**
- A set holds at most four arms, as it does legs. The refusals are `TooManyArms`, `DuplicateArm`, `InvalidGrip`,
  `NotAChain` and `UnknownJoint`.
- A hand fades on or off in 0.2 s, a third less than a gaze's 0.3 s. A climber changes rungs faster than a head turns.
- A held hand sweeps to a new point at 4 m/s, and turns at 10 rad/s, both relative to the figure.

**What the design had not settled:**
- **A weight is not enough to stop a jump.** With the weight at 1, the next rung would take the palm there in one tick. So
  the point held is swept, as `Aim`'s is. A point that moves slower than 4 m/s against the figure is followed exactly.
- **What is held is kept in model space, not world space** as `Aim` and a foot's lock are. The sweep's speed is then
  against the figure, so a fast lift leaves no hand behind, and a body that is moved while a hand lets go takes the hand
  with it.
- **A rotation needs axes.** A wrist's own axes face any way in a file, and a game knows only which way the palm and the
  fingers should go. An arm may say `fingers` and `palm` in the wrist's frame, +Y and −Z unless given. A `Hold`'s rotation
  is then `Quat.lookRotation(palm, fingers)`, the same on every figure.
- **With no rotation, the hand keeps facing as the clip has it in the model,** and does not turn with the forearm. The
  grip's offset is then known before the solve, so one closed-form solve lands the palm.
- **Too close is out of reach as well.** An arm of two unequal bones cannot fold to nothing, so the palm would miss.
- **A straight arm has no elbow direction.** It bends down and back. `Feet`'s pole moved into `ik.poleOf` and takes that
  fallback as an argument. A knee's is still forward, and its poses are unchanged.
- **A point so far that its distance overflows** was never swept to, so the hand never let go. A test found it. Such a point
  is now no point.

**Unchanged:** no pin and no pose hash was edited. A figure with no hands, with hands given nothing, or whose weight is 0 has
the same bytes as before. A set compiled against version 3 reads with no arms.

**Guards broken, each seen to fail and restored (24):** the grip offset by the clip's rotation; no letting go past reach, or
too close; the point, the turn or the weight not eased; the elbow ignoring the clip; a straight arm bending up; the wrist
inheriting; the grip unscaled; the hand's frame dropped; the overflowing point kept; no bone-length guard; an arm at no
weight solved; a broken state used; the rig's count, duplicate, chain and grip checks; hands before gazes; the set's count,
duplicate and grip checks; and `arms` marked as version 3's. Two of these passed at first, an arm at no weight and the
version, so their tests were made stronger.

**Tests:** 17 new: 11 in `anim`, 4 in `asset`, 1 in `scene` and 1 in `engine/tests/animation_rigs.zig`.

**Time,** by a throwaway in a tight loop at ReleaseSafe on the Mac, 19 joints, 20,000 ticks: feet, a gaze and both hands take
5.9 µs p95, of which the hands are 2.9 µs. The budget is 50 µs. Step 13 reads it in the paced loop.

**The animation panel shows hands.** `Report.addHands` adds each arm's weight and whether its point is out of reach, beside
the feet and gazes. Added in review, since no milestone owned it.

**Not here:** no sample's set has arms yet; the figure of Step 7 is the first.

## Resolution — Step 3: what a player allows is kept in the profile (2026-12-25)

An answer survives a restart. A new version asks again. A profile made from a save's list carries no consent from it. There is
no screen: Step 12 builds that over what is here.

**Where it is.** `app/profiles.zig` has `foundry:profile` v2 and its migration. `app/mods.zig` has the questions and the
answers. `mod.resolve.Entry` gains `wants_unknown`. Nothing is in the ABI, and `build.zig` is unchanged.

**The file.** `grants` is a list of `{ id, version, allowed, refused }`, where the last two are lists of names. The bounds are
1,024 entries and 64 names in each list, each name of 1 to 64 bytes. A file past a bound, with an entry or a name twice, or with a
name in both lists is refused whole, says which, and stays as it was. v1 converts when it is read, for reading and writing
alike, because one function opens the file for both. The first write keeps the old one as `<key>.fset.v1`.

**Two times to answer:**
- **On a mod screen,** `setConsent` and `setAnswer` are pending, and `apply` saves them, as every other edit.
- **At a start,** between `ModSet.start` and the first library or script:
  1. `unanswered` lists what to ask, from the selection as it was started.
  2. `answerNow` settles one package, for this session.
  3. `saveAnswers` writes only the answers, to the profile this session started from.
  4. `allowsNative` and `grantsFor` are what the host acts on. `grantsFor` is the `mod.GrantSet` that its `PolicySource`
     returns.

  Answering and saving are two calls because they fail apart. A run that may not write still plays by its answers.

**What the design had not settled:**
- **A refusal of native code has to be remembered.** Consents record only a yes, so §9's "native code without consent" would
  ask at every start. ADR-0114 says an entry means the player was asked. So an entry without a consent is a refusal, even when
  both its lists are empty, and `setConsent(false)` now leaves one. The grants of a refused native mod are not asked about,
  because its code does not run. `setAnswer` also marks the package as asked, so a mod screen must show consent beside the
  grants.
- **A name this build lacks is shown and is not asked about.** Were it a question, the only answer would be a refusal, and a
  later build that has the grant would never ask. A mod that wants only unknown names raises no question. The mod screen finds
  them in its manifest. One already in a profile is written back as it was.
- **Some packages are not asked about:** a required one, whose policy is the host's; one with no code; and one with both
  native and script code, which no loader runs.
- **A package enabled by the environment is asked about,** and its answer is saved, though it is not in the profile's list.
- **`grantsFor` gives only what the manifest wants,** whatever the profile says.
- **"The current profile" is the pending selection, edits included,** as for `createProfile`'s copy. A consent the player
  has just taken back is then not copied.
- **"Installed" is the copy that would load.** Of two copies in the player's folder neither loads, so nothing is copied for it.
- **A list that is not all content IDs, or enables more than 1,024 packages, is refused whole.** Nothing is written.
- **Taking consent back always works,** even in a full profile with no room to remember it. The call says `SelectionFull`, and
  the next start asks.
- **An `apply` to the started profile drops answers not yet saved.** It is the player's later word.

**A fault found on the way.** On a first run nothing has written "Default" yet. Making a profile, selecting it and applying it
left the set believing that the new profile was the unwritten one: it was listed twice, and `savedIsFresh` was true, so a host
would not have kept its key. "Load with its mods" on a first run does exactly this. `apply` now clears that state.

**Left as it was:** deleting a profile leaves its `.v1` file. No list shows it.

**Tests.** The v1 fixture was written by M49's code before any of this was. It starts a mod set and the room, with its order
and its consents. Twelve tests are new: three in `profiles.zig`, eight in `mods.zig` and one in the room.
`app-test` passes 177 of 177, and the whole null suite 3,888 of 3,898 with ten skipped.

**Guards broken, each seen to fail:**
- **The file:** opened without the migration; a migration that drops consents; each of the entry and name bounds; an entry
  twice; a name twice; a name in both lists; a name that is no name.
- **The selection:** comparing, copying, or copying from disk without answers; dropping unknown names; an answer both ways; the
  bound on answers; taking consent back only when there is room.
- **The start:** questions, or the native answer, read from pending edits; a refusal asked again; packages without one kind of
  code asked about; a grant that is not wanted; an answer to a package that is not asked about.
- **Saving:** to the pending profile; with the pending edits; over another instance's answers; after a later `apply`; an
  answer copied into another profile's edits.
- **A made profile:** another version's consent copied; two copies taken as installed; answers for packages not in the list.
- **The first run:** the unwritten name kept after `apply`.

Two of these passed at first: comparing without answers, and copying from disk without them. The tests now cover both.

## Resolution — Step 4: save slots (2026-12-25)

A game can now write a save with a label, a place, the time played, its packages and a picture, list 64 of them without
reading one, and be told by name why a slot cannot be used. A write runs on the background pool. No ABI, renderer or
screen changed, and `.fsav` stays at version 2.

**What was added.**
- `Os.readFilePrefixConfined`: the front of a file and the whole file's size, from one open handle. It never allocates
  more than the front.
- `scene.save.readPackages`, returning `SavedPackages`: the packages a save names, with no world built. `readWith` and it
  now share one check of the header and sections, and one reader of the package set. A save it refuses, a load refuses.
- `app.saves`, with `Slots` (also `app.Slots`): `list`, `read`, `readPicture`, `begin`, `poll`, `update`, `write`,
  `rename`, `remove`, `finishWrites`, and `Listing.freeKey`.

**The file, version 1.** `<user data>/saves/<key>.fslot`, little-endian, packed. A test pins its bytes.

| At | Field | Type |
| --- | --- | --- |
| 0 | `FSLT` | 4 bytes |
| 4 | format version, 1 | u32 |
| 8 | header size; the picture starts there | u32 |
| 12 | flags, zero | u32 |
| 16 | FNV-1a of the header from byte 24 to its end | u64 |
| 24 | FNV-1a of the save | u64 |
| 32 | saved at, UTC nanoseconds since 1970 | i64 |
| 40 | ticks played | u64 |
| 48 | save length, never zero | u64 |
| 56 | picture length, width × height × 4 or zero | u32 |
| 60, 64 | picture width, height | u32 each |
| 68 | package count | u32 |
| 72, 76 | label length, place length | u32 each |
| 80 | label, then place, then the packages | |

A package is its ID (u64), version (u32), flags (u32: 1 native, 2 loaded), name length (u32) and name. The picture and
then the save follow, and the file ends exactly there. **Limits:** 64 slots, a label of 128 bytes, a place of 255, 2,048
packages, a picture of 1,024 pixels a side, a save of 64 MiB, eight writes at once.

**Where the code sharpened or contradicted the design.**
- **A list cannot know that a save fails its hash.** §7 asks for both that and a list that reads no save. So `read` finds
  it, `Slots` remembers which file it was, and later lists name it `save_damaged`. That memory lasts for one run.
- **The header has a hash too.** Without it, a changed label or time would have been shown as true. The picture has none:
  a damaged picture is a wrong picture. Hashes find damage, not malice.
- **The autosave is key 0,** and counts as one of the 64. A key was chosen over a mark in the file, because a copied file
  would then make two autosaves, and finding it would mean reading. `freeKey` starts at 1.
- **A write over an unusable slot is refused,** as `Unusable`. The game asks the player and calls `remove` first. This
  includes a symlink or a folder with a slot's name, which is listed as `not_a_file` so its number does not look free.
  Damage nobody has read yet cannot be refused this way.
- **The `saves` folder itself may be a link,** as the profiles folder may. Nothing below it is followed.
- **The header keeps `loaded` beside `native`.** A `.fsav` also lists absent mods whose storage it keeps, and a row that
  showed those as used would be wrong.
- **A full disk had no name.** `FileError` gains `DiskFull`. A failed write also lost its cause inside `std`'s writer, so a
  full disk would have been `IoFailed` even so. `writeSynced` now asks the file's writer.
- **`Os` was not ready to write from two threads.** The counter behind its temporary names is now atomic, and
  `startBackground` lists what a task may call.
- **Order for one slot is kept by `Slots`, not by the pool.** The next write to a slot starts when the one before it is
  over, at a `poll`, `list` or `update`. A game that keeps no ticket calls `update` once a frame.
- **Reading, renaming and removing wait for that slot's writes.** `deinit` finishes every write, and runs on the caller
  any that never started. It must come before the engine's.
- **`rename` reads the file once and writes it once, on the calling thread.** It keeps the time it was saved.

**Allocator.** `Slots` takes one that is safe from any thread when its writes run on others: `Engine.taskAllocator()`.

**Tests.** 25 in `app`, 3 in `scene`, 3 in `platform`, and one `platform` symlink test extended. A good file is cut at every
length of its header and picture and at samples of its save, and every header byte is changed three ways. The list of 64
runs over 64 MiB saves that are nearly all holes, and bounds what was allocated. On the Mac, a real 2 MB disk was also
filled by hand once: `DiskFull`, with the old slot whole.

**Guards broken, each seen to fail a test:** the length check, the header hash, the save hash, the newer version, the flags,
the header and save bounds, the header used up exactly, a list that reads whole files, a write over an unusable slot and
over a known bad save, order for one slot, the wait at shutdown, a finished write hidden behind a refused start, a running write hidden from the list, `DiskFull`'s name,
the autosave's key offered, the writer's cause dropped, the prefix's bound, the flags check shared by `.fsav`'s readers,
and package names left borrowing the save's bytes.

**What a crash leaves is removed.** A crash in the middle of a write can leave a hidden `.<key>.fslot.tmp-…` file, as every
atomic replacement can. `Os.sweepTemporaries` removes one that is more than a day old, by the wall clock. It takes only an
ordinary file, directly in the folder it is given, whose name is exactly one a replacement makes: both use one function
for the name. It keeps a younger file, which may be another copy's write in progress, and one dated in the future. It
follows and removes no link. It looks at 4,096 names and removes 64 files at most, and a failure is a line in the log.
`Slots`, the profile store and `settings.File` each call it once when they open, and only when they may write. The settings
call covers `bindings.fset` too, which is in the same folder. It is in `File.open` and not `Storage.open`, since every read
of a profile opens a `Storage`, and a `Storage` does not know whether it may write. Seven tests cover it, and each guard was
broken and seen to fail: the exact name, the kind, not following, the age, the future, the bound, and `persist` at each of
the three callers.

**On Windows** the symlink and unwritable-folder tests are skipped, as their siblings are.

## Resolution — Step 5: the picture (2026-12-25)

A game can ask the renderer for a small picture of its next frame, and a screen's rows can each show their own. Nothing in the ABI, the layout
record or the shaders changed.

**What it gives:**
- **`Renderer.requestCapture(size)`,** 16 to 1024 pixels a side. **`takeCapture(gpa)`** answers `idle`, `pending`, `picture` or `no_picture`.
  A picture is an `asset.Image` in the caller's memory, opaque sRGB RGBA8 in tight rows, with its frame's number. `render2d.createTexture` takes it as it is.
- **`ui.Screen.image(node, source)` and `imageAt(node, item, source)`,** for `image` and `image_button` nodes. A row given none shows the theme's icon.

**What the step settled:**
- **One request at a time.** A second is `CaptureInFlight` until the first is answered.
- **The reduction is the bloom chain's downsample, without its firefly weighting,** halving while two texels are left for each of the picture's. The
  frame's own chain could not be reused, since its first level carries that weighting. A frame's bloom is halved beside it.
- **No new shader.** The picture is the tone shader in a second pipeline that writes `rgba8_unorm_srgb`. The crop is a viewport larger than the picture.
- **The request waits for a frame that is drawn.** One refused acquisition does not lose it. The thirtieth `takeCapture` with no answer ends it, so the
  renderer keeps §8's thirty frames and a game needs no count of its own. It should call once a frame.
- **Four reasons for no picture:** `no_frame` (minimised, device lost, or no 3D drawn), `frame_failed`, `no_memory`, and `frame_shape`, for a
  frame so long that its crop cannot be drawn. A picture that cannot be made never fails its frame.
- **A resize loses nothing.** §8 did not say. A picture already drawn is in a buffer of its own, and one not yet drawn is of the new size.
- **A picture is never an older one's bytes.** The frame's number is copied into the buffer after the rows, by the same command buffer, and checked when it
  is read. The measurement of `tone.md` §5.1 has no such check. The null backend's copies move no bytes, so there a picture is black and unchecked.
- **Alpha is set to 255 on the CPU,** because the tone pass hands on the clear colour's.
- **Rows need no unpadding.** Every backend's copy already writes them tight.
- **The walker needed no change.** A game gives it a table that starts with the theme's atlas and goes on with its own textures.
- **A wordless image button no longer counts as cut words** when its picture is larger than its box, since the picture shrinks to fit.

**The exit holds:**
- **The reference** is the frame's HDR image read back at full size, then reduced, cropped and toned on the CPU by `tone.zig`. Four cases at 1x and 4x
  agree within ±2/255 on Metal: a whole frame, a crop at the sides with a grade, a table, AgX and bloom, a crop above and below, and no reduction. The same
  tests allow ±3/255 on Vulkan and run on the PC at Step 14.
- **No frame waits.** With two frames in flight the picture comes two frames later. The null backend now counts passes, draws and copies: a plain frame is
  2, 3 and 0 before, between and after pictures, and a 320 × 180 picture of 1280 × 720 adds 3 passes, 3 draws and 2 copies. The surface's bytes are the same.
- **Two rows show two pictures** beside the theme's icon in a third, by draw list, and by readback on Metal within ±1/255.

**Cost** (Metal on this Mac, offscreen, ReleaseSafe, 200 pictures at 2560 × 1440 with bloom, metering and 4x, load 2 to 3.5, eight runs, the first of them
before the pipeline moved). The same work ran at two speeds, a plain frame too, so the machine's clock is the likely cause and both are given. The budget
is 0.20 ms:

| ms | Fast, 2 runs | Slow, 6 runs |
| --- | --- | --- |
| Prepare and record, plain: median / p95 | 0.07 / 0.11 | 0.42–0.69 / 0.63–0.88 |
| Prepare and record, with a picture: median / p95 | 0.10 / 0.13–0.14 | 0.54–0.92 / 0.84–1.11 |
| A picture's extra, between medians | 0.03 | 0.12–0.22 |
| Taking it, in a later frame: median / p95 | 0.03 / 0.04 | 0.11–0.18 / 0.19–0.26 |
| The first picture's extra, 12 fresh renderers a run: median / worst | 0.13–0.14 / 0.16–0.19 | 0.13–0.76 / 0.17–0.96 |

**The picture's pipeline is made in `Renderer.init`.** Metal had it cached in these runs, so it cost a frame about 0.03 ms. A pipeline of the same shaders
that Metal had never seen took 55 ms for one target format and 12 ms for another, and a player's first picture would have waited for that. `init` gains 0.01 to 0.12 ms
when it is cached, and a compile like those when it is not. The targets and reductions are still made on the first request, and they are why a slow first picture is over budget.
§14.3's reading inside the paced loop is still to come.

**Twenty-six guards** were broken, and a test now catches each. Two first slipped through: the resize test used sizes that hid a stale binding, and
nothing counted a leaked level. A third, an `errdefer`, guarded nothing and was removed.

**Checks,** each once before the pipeline moved to `init`, all exit 0: the null suite (3891 of 3901 tests passed, 10 skipped), the Metal suite (3924 of 3945, 21 skipped), the
Windows cross-check on null, and for Vulkan `vulkan-check` and `check` for Windows and Linux, and Windows again in ReleaseSafe. Those compile the Vulkan
readbacks and do not run them. After the move, `render3d`'s 191 tests passed on null and on Metal.

## Resolution — Step 6: rebinding in `app`, releases by name, shorter PC suites (2026-12-25)

**`app.Rebinding`** (`engine/src/app/rebinding.zig`) hears a binding for one action on one device. A caller calls `begin`,
then `feed`s each later frame's snapshot, and gets a `Change` or a clash. `swap` settles a clash and `cancel` leaves it.
`clear` empties one device's half, `restore_defaults` drops everything, and `save` goes through `Engine.saveBindings`.
It has no words, rows, focus or keys. The court's copy of the logic is gone; its screen, words and rows stay its own.

**Where the code sharpened the design:**

- **A clash is refused by `app` and swapped by the game.** §12 says "refusing a clash". The court asks and then swaps, and
  its behaviour had to stay. So `feed` answers `.clash`, no change exists, and only `swap` makes one.
- **One clash rule, two readings.** `input.Map.conflicts` was already shared. The loop over several bindings was not, and is
  now `app.rebinding.clashes`, for the screen and the table's `input_binding_set`. The table still leaves out a source the
  action reads already, and the court still asks about one. Both are as they were.
- **The press that opened it is not heard because feeding starts on the next frame.** A key still down has no new press,
  and an axis must leave rest again. `begin` says so.
- **The caller says "cancel".** Its Back may be a key, a pad or a script. `begin` takes the cancelling actions, and their
  sources are never bound: the first eight, in the order given, so the court names Pause first.
- **An action that reads only motion is refused by `begin`.** No press can feed it, and the map would have ignored the
  override. The court has no such row.
- **A new press always has room.** With eight bindings on the other device, the court's copy dropped the new one without
  a word. Now the last old one goes. The court's content never reaches this.
- **`clear` is new**, since the court never had it. It leaves an override with nothing on that device. That is not the
  table's `input_binding_clear`, which puts the defaults back.
- **The court's log line** counts the engine's overrides after the save, not the set it asked for. A refused and an
  unsaved change now share one warning.

**Releases.** Every description now comes from one function, `distDescription`, which finds `core` and the application's
own name by stem. `build.zig` makes all four on every configuration and passes their packages to
`tools/distribution/apps_test.zig`, which is in `zig build test` and `distribution-test`. The install loop's
"index 0 is `core`" is found by name too.

**The PC.** `scripts/m50/windows.ps1` has M49's three modes. `suites` is `release`, `vulkan-debug` and `courier`, whose
matrix `zig build test` already runs. `-PhaseEnd` adds `null-debug`. Each part, failed or passed, adds a line to
`times.tsv`. `desktop` holds six runs of the existing samples, with a marked place for `belfry`'s. **It has not been run or
parsed:** this Mac has no PowerShell, so it was read by eye. Its `-setup` and `-launch` scripts are Step 14's.

**Guards broken, and each seen to fail:**

- `app.Rebinding`: a cancelling source heard; motion-only actions listened for; one action named twice in a clash; `clear`
  taking the other device; every swap giving back the first source; the defaults ignored; a clash not refused; the new
  press dropped from a full action; a pad heard for a key, and a key for a pad (its test was added in review).
- The table: a source already read counted as a clash; a clash accepted.
- The court: its Back not cancelling a capture.
- The releases: the editor's old index put back. The test names it: `dist -Dapp=editor stages …sandbox3d…`.

**Staged once each on the Mac**, ReleaseSafe on Metal: the editor, the room, the sandbox and the court each held `core.fpk`
and their own package, and no other. The outputs were deleted.

**Tests:** the null suite passes 3,887 of 3,897, with 10 skipped. Eleven are new: nine for `app.Rebinding`, one that saves
through an engine and its file, and one for the releases. The court's tests of the moved logic stayed where they were,
since they run it through its screen. No pin or digest changed.

## Resolution — Step 7: the package and the figures (2026-12-25)

**What exists:** `samples/belfry` with its tower, records and dusk; a keeper of 17 clips and 3 blends, a sexton of 5 clips and
1 blend, and a crab; and a host that draws them. `scripts/m50/make_tower.py` and `make_keeper.py` write every model and
texture, and `--check` compares them byte for byte. `zig build belfry`, `belfry-test`, `check`, the install and
`dist -Dapp=belfry` know the sample. `FOUNDRY_BELFRY_CLIPS=<ticks>` plays every clip by the door, one after another.

**A shared base came first,** so that Steps 7 to 12 could be drafted side by side: `state.zig` (the saved components),
`intent.zig` (one tick's input), `events.zig` (what a tick did) and `content/schemas.fdt`.

**Where the design was sharpened:**

- **The lift has stops,** one a floor. With only a bottom and a top, the weights in the loft and on the balcony could be put
  aboard only as it passed.
- **The sill ledge is at 3.1 m,** 1.9 above the block, as the stair's ledges are above each other. Lower, a jump might reach
  it without the block.
- **Climbing, shimmying, pulling up and hauling are placed, not played.** The height climbed or the distance along the edge
  sets the clip's place, so a climber who stops, stops, and one who goes down plays it backward.
- **Hands take turns.** Each holds for 0.6 of a lap and then moves on. A body at rest puts both on holds.
- **A foot's contact height is 0.012 m.** At 0.03 a landing foot was held about 2 cm off the ground.
- **What a figure saves is its `foundry:animator`.** Feet, gaze and hands settle again. The rate of turning needs the tick
  before, so the rebuild §3.3 describes calls `Figure.forget` in the saver and the loader.
- **`World.enableAnimation` comes before any entity and before a load.**
- **The environment is kept dim.** It knows no walls, so a bright sky would light the inside of the tower too.

**Checked:** a character turned at the rules' 6 radians a second goes from the yard to the balcony up the buttress, walking and
running, on three lines, and is never off the ground. Palms are within 1 mm of rungs, an edge, a weight, the block and the
rope, apart from the first ticks of a hold. A planted foot moves less than 0.5 mm a tick.

**Guards broken, and each seen to fail (32):**

- **Figures, 16:** the shimmy's phase; hands left between holds; a resting hand reaching on; a rung's spacing ignored; a ladder
  with no rungs; hands kept past the pull-up; the block's top; the weight's radius; a wrong grip; a stair taken for a fall; the
  yaw's rate not wrapped; `forget` doing nothing; the keeper's up ignored; `attach` writing over a save; an early contact; a wade
  that never starts.
- **Level and host, 16:** a list past its bound; `valid` not asked; a place outside the world; records out of order; a missing model
  not counted; waiting counted as work; mussels that do not hold, or are not mapped; a late tide; a ledge record off its edge; the
  up not turned; a shaft edge flush with the platform; the counterweight's slot and a hatch not cut; a wall across the loft; a
  buttress foot of three facets.

**Not yet known:** the frame's cost. A Debug run beside other builds read 20 ms against 16.67; §14.3's budgets are read at
ReleaseSafe in Step 13, and Step 10 answers for them first. `render3d` warns about three glass materials' unread fields.

## Resolution — Step 8: the body and the camera (2026-12-25)

**What exists:** `body.zig` walks, runs, jumps, slides, leans to a wall that holds, climbs, hangs, shimmies, pulls up, pushes and
hauls. `camera.zig` is the boom. A scripted tour does every verb on the compiled tower: the block pushed and climbed, the sill
taken, both ladders, the three stair ledges, the rope, the lift ridden down 18 m, and the buttress to the balcony. It replays
exactly, and a twin rebuilt at every tick stays the same.

**What the step settled:**

- **Everything a later tick reads is in `state.Keeper`.** `Body.rebuild` finds the rest again. It stands the character up well
  above the level and then puts it down, since turned on the spot it could be refused where it had been standing.
- **Steering takes the shortest turn from +Y to the keeper's up,** so ahead goes up the wall and no heading jumps.
- **Jumping off the wall falls along the world's down.** Ladders and ledges are taken only when upright.
- **After letting go, only `use` takes hold again before landing.** A stick still held would undo it.
- **A ledge too low to hang from is pulled up on at once.** A held stick pulls up after `pull_up_seconds`, and a jump at once.
- **The edge of anything that moves is refused as a hold,** but for the block. A hold is saved as a place, and a place does not
  say where a moving edge will be.
- **Too near a wall, the camera goes over the keeper's head.** If there is no room even there, the keeper is not drawn.
- **`Keeper.let_go` and the rules' `stride`** were added to the shared base.
- **The lengths and seconds of the shimmy and the haul stay in code,** beside the clips they mirror.
- **The block rests 8 mm up in the tower,** clear of the contact skin.

**Two older faults in `physics3d`, mended here** (in a commit of their own, and no pin moved):

- **A ray onto a box or a hull** could answer the face's normal reversed, miss, or hit at no distance, when its last step landed on
  the face only to rounding. A normal that opposes the last step's is now not believed, and a step that lands too deep is taken
  again, shorter. 120,000 rays are held to an exact answer.
- **A pushed body could stick for good** while resting at the contact skin above a floor, whose normal there was read 2.2 degrees
  off. A push now passes a contact whose face it runs along, if the body lies wholly clear of that face's plane. A push into a
  wall still stops, down to a thousandth of a radian.

**Guards broken, and each seen to fail:**

- **Moving:** a jump in the air, or with a weight; a surface's speed and grip; a wall taking the speed into it; the push's speed;
  pushing with a weight; the rope before the weights are fitted, and from too far.
- **Up:** `holds`; the turn's bound; an up kept when blocked; the velocity turned with it; the world's down in the air.
- **Holds:** letting go; taking hold with a weight; a ladder's facing, width, reach and top, a crossing that is blocked; no room on a
  ledge; the wait before pulling up; the low ledge; a weak stick; the leading hand; the shimmy's velocity; a moving edge.
- **Rebuilding:** its check, the up and the ground.
- **The camera:** its first cast; shortening at once and lengthening slowly; going over the head; angles the short way round.
- **Records:** bounds, order, and `nearest` against `distance`.
- **The engine:** the reversed normal, and the shorter step; the push along a face, and its two conditions.

**Not yet known:** how it feels, which is Step 9's play. The tour sets `carrying` by itself; picking up is the rules'.

## Resolution — Step 9: the game (2026-12-25)

**What exists:** `game.zig` and beside it the weights, the lift, the tide, the sextons and the crabs, over a `scene.World`;
`world_save.zig`; and scripts that reach all three endings on the compiled tower with the real body. Each replays exactly:

| Ending | Ticks | Time |
| --- | --- | --- |
| Won | 9,613 | 2:40 |
| Caught | 1,222 | 0:20 |
| Drowned | 20,355 | 5:39 |

**The saver is the loader's equal at every later tick,** saving on the lift, on a ladder, on the curved wall, with a weight in hand,
in a chase and while ringing. Each save re-saves byte for byte.

**One tick, in order:** a navigation mesh the input names; a menu's action, which is then the whole tick; the tide; the lifts and
what lies on them; `use`, if the game has something to use, and otherwise the body gets the press; the body; the block's place
and a carried weight; the sextons, the crabs and the crowd; one ending (the bell, then the water, then a sexton); the count.

**What the step settled:**

- **A save changes what follows it, on both sides alike.** Rebuilding the crowd can send a sexton another way. So a run that saves
  is not, tick for tick, the run that never did.
- **Bodies are made in one order and taken down in the reverse,** so a rebuild gives each the handle it had. `physics3d` breaks
  ties by handle.
- **The lift moves before the keeper,** so nobody is owed a ride at a tick's end. It stops for a person or a weight beneath it, and
  for a rider with no headroom. Called to a stop it is too fast for, it runs past and comes back.
- **A weight has no body.** One lying in reach is picked up before the lift is sent. It is refused where there is no room.
- **A save is read into a world of its own and checked there first.** A wrong one is refused by name, and the game is as it was.
  One made with other content loads only when the player says so, matched by record.
- **A tick looks its entities up afresh,** since a mod may add or change them.
- **`Sexton.stride`** was added to the shared base.

**Guards broken, and each seen to fail:**

- **Saves:** the rebuild when saving; the checks when loading; two of what there is one of; a missing thing; counters, velocities and
  the tick; the hoisted count; ringing too early; what is in hand; the lift's height and stop; a waypoint; an edge while hanging.
- **Weights:** reaching through a wall; put down through a board, off an edge, and on another weight.
- **The lift:** a person and a weight beneath; headroom; weights riding; a stop too near; a lever's own floor; turning at an end.
- **Sextons and crabs:** the sight's range, angle and clear ray; catching through a wall; scattering.
- **The rest:** a record in the wrong slot; every weight fitted; the block's place written back; a mod's moving it; standing still
  when paused; records in order; the tide's stages; the order of taking down; the host's two counts; old animators dropped.

**For the owner's try, which is the other half of this step's exit:**

- **Length.** The winning script knows the way. How long a person takes, and whether that is the five to ten minutes of §3.1, is not
  known.
- **The lift's platform is a refuge.** A sexton stops at the shaft's edge, about a metre off, and catches at 0.8.

**The owner's try (2026-12-26), which closes the step.** They had the game open for 8 minutes 47 seconds, menus included, in the build with Step 10's and Step 11's
work. They found it far too hard, the figures flickering and roughly animated, no stutter, and "all else fine". They expect an engine test's polish, and
will not play it again.

- **The flicker was measured** over the winning script. Each sexton snapped at every stop, a joint going 20 to 32 cm in a tick: a body stops in one tick, and
  the pose's `speed` stopped with it. The posed speed now changes by at most 14 m/s a second, going on from the animator's own parameter, which a save holds. 23
  snaps became 2. This counted poses, not pixels, so it may not be all that the owner saw.
- **The camera was suspected and is not changed.** It was never inside the keeper in the script. It comes in at once when a wall, a floor or a doorway gets
  behind them, as Step 8 meant it to, and in a tower that is often. Two changes to it made no fewer jumps, and were taken out.
- **A sexton on its round is a moment being sure:** `belfry:sexton`'s `notice_seconds`, 0.7 in the tower, counted in the saved `noticed_ticks` and forgotten
  as fast as gathered. One already chasing or searching sees at once.
- **The clips stay as they are,** and so does the lift as a refuge: it is the one place to breathe in a game found too hard.
- **Both mends were broken** and their tests failed.

## Resolution — Step 10: how it looks and sounds (2026-12-26)

**What exists:** `atmosphere.zig`, which owns `sounds.zig`, `music.zig`, `water.zig` and `effects.zig`; their content; and `scripts/m50/make_sounds.py`, which
makes the 38 sounds and two particle textures. **Nothing here is read by a tick:** it is given a tick's events and copies of the state.

- **Sound.** Each of the 23 kinds of event has one, and a kind without a field in `SoundSet` does not compile. Steps and landings are the surface's own, or a wade in
  water. `belfry:space` records say which bus a room uses and how much sea and wind come in. The ears are at the keeper's head and face as the camera does. The lift,
  wading, sea and wind follow the state, so a load needs nothing saved. Short sounds are held from the start, or a tick would decode them.
- **Music.** Five tracks and four stingers. A chase outranks the tide, and each lasts three seconds past its cause.
- **The sea** is one runtime mesh at `Rules.water`, reaching 110 m and flat before its squares are too wide for a wave.
- **Particles:** 11 standing emitters and 6 that events start. One under the water stops.
- **The glass casts no coloured shadow.** It is nearly clear, and `render3d`'s transmittance atlas (ADR-0081) costs the M5's GPU more than the glass
  is worth: the winning script drew 8,147 frames for 9,627 ticks with it, and 9,328 for 9,620 without. Smaller tiles did not help. The engine's default is unchanged.
- **`render3d` no longer says a blended material that casts has an ignored field.** That was so until M40.

**The exit holds.** The three endings have the same hashes with and without all of this (`FOUNDRY_BELFRY_BARE=1`), new since `notice_seconds`:

| Ending | Tick | Hash |
| --- | --- | --- |
| Won | 9,612 | `ad31aaa7e6b097c9` |
| Caught | 1,248 | `27671132a0696199` |
| Drowned | 20,354 | `d452b37d4e18d729` |

**The frame** (ReleaseSafe, Metal, in a window, the winning script with its twin): frame work p95 5.89 ms of 16.67, the tick 0.23 of 1 and audio 0.074 of 0.10, with no
frame skipped. **It does not yet draw every refresh.** That run drew 97 in 100, and `caught` 90 in 100, where shadows off altogether draw all of them. Pacing is not
why: the sleep woke at most about 1 ms late, and without it frames were lost as before. `caught` also read the figures at 0.275 ms p95 against 0.25. Step 13 owes both.

**Twenty-eight guards** were broken in the parts and all were caught: six of the music, three of the sea, eleven of the sounds and eight of the effects.

**Still to do in M50:** changed content does not reach sounds, music, sea or particles until a restart, and the bell rope's drop repeats constants of `figure.zig`. With
the whole tower in view the atlas is full and one light casts nothing.

## Resolution — Step 11: menus and saves (2026-12-26)

**What exists:** `host.zig`, which is one frame of the belfry in order; `menus.zig` over its screens, which holds no game state and answers with one `Command` a
frame; fourteen layouts, and their words in English and Polish; `save_screen.zig` on `app.Slots`; `controls.zig` and `prefs.zig`; and `play.zig`, the game with its
figures and no device. `scripts/m50/make_ui.py` makes the theme's images.

- **One path for everybody.** `FOUNDRY_BELFRY_PLAY` plays scripts through this same host: `menus` and `saves` by a virtual pad, and the three endings beside a twin.
- **Allow does nothing for its first twenty frames,** so that a held press consents to nothing, and the focus starts on Don't allow. Refusing a library refuses its
  grants unasked.
- **A save is compared with this run's packages from its own bytes,** never from its slot's header, before any load, Continue's included.
- **Where the design was silent or is departed from:** loading waits for the first navigation mesh; a game saved from a pause goes on at once when loaded; losing the
  focus pauses; there is no prompt for pushing, which walking begins; a run with a frame budget saves nothing; the display option is the window's size alone; a long list
  shows a window of rows that follows the focus; and a dependency not installed is "another mod", since a manifest keeps only its hash.
- **A release stages a file once when two of its records name it.** The tower and its rope share a texture, and `dist -Dapp=belfry` refused the second. Another file
  for the same place is still refused.

**The exit holds:** a saver and a loader stay equal at every tested tick through the host's own save and load, animators included. By pad alone `menus` does its 50 steps and
`saves` its 29: it saves, dies and loads. Every layout resolves whole in both languages and the pseudo-locale at two window sizes.

**Thirty-one guards** were broken: 24 of the screens and seven of `play.zig`. Three slipped through at first, and their tests are stricter now.

**Not seen by a reader of Polish.** The words are the drafter's.

## Resolution — Step 12: mods (2026-12-26)

**What exists:** `mod_host.zig` over one `abi.Host`, with `native.zig` and `scripting.zig` (or `scripting_absent.zig` in a build without Lua); three mods in
`testdata/mods/`; and `docs/modding/policy.md`'s account of what a player is asked. `zig build belfry-mods` stages the belfry with the three, for tests alone: an
install and a release hold none of them.

- **Starting is two calls, and no mod's code runs in the first.** `init` registers what content declares. The world has nobody in it until each question has its answer.
  Then `open` runs what was allowed, and the game begins. `open` refuses while a question is left, and a policy asked for earlier grants nothing.
- **A tick:** what mods' jobs promised it, the weights they asked to move, the game's step, then mods' systems. None of it runs in a menu, and a menu takes back every hold.
- **A mod's panel** is drawn under the belfry's screens and used by Tab and Enter or the d-pad, which play uses for nothing.
- **Limits are the belfry's own** and lower than a host's defaults, since a frame's sixteen lights are the tower's first.

**The three mods:**

- **`neap`,** content alone: a slower and lower tide, another dusk and a grade.
- **`wisp`,** in Lua: a light that goes ahead to the nearest weight, with a panel and a button. Refused `shadows`, it lights without one.
- **`gull`,** in C99: a bird that carries off a weight left in the open yard. Refused `camera`, it steals unseen, and every tick is the same.

**`belfry:weight_move` is a public name.** No mod may write another package's component, so the gull puts this one on an entity of its own, and the belfry
carries it out before the next tick and takes it off. It refuses a weight that is not lying free, a move over three metres, a place outside the yard and tower, a
number that is not finite, and any phase but playing.

**Less than §11 says:** a mod away for a save keeps its storage and loses its components, since a world has no type to hold them. The gull makes its bird again, and its
count of thefts survives.

**The exit holds,** headless and in a window on Metal, by pad alone (`scripts/m50/play_mods.py`): one player's five starts choose the three; answer three questions, play and save with
exactly what was allowed; turn them off; open the save without them, which offers them back; and get them back with it, asked nothing again.

**Eighteen guards** were broken and all were caught: thirteen of the mod host and the mods, and five of the game's host, among them storage neither saved nor restored,
and the host marked open before the answers.

**Checked besides:** `dist -Dapp=belfry` stages a signed application, and the build without Lua compiles. **Not measured yet:** the frame with the three running.

## Resolution — Step 13: Metal, from a relocated install (2026-12-26), not closed

**What ran:** `dist -Dapp=belfry` at ReleaseSafe, its application copied to a folder with spaces in its name, made read-only and started from `/`; its signature holds there. Each script played in
a window on the M5, muted, one at a time. The three mods ran from `zig build belfry-mods`, since a release holds none. No engine or game code changed in this step.

| Script | Frames for ticks | Skipped | Frame work, p95 | Tick, p95 | All figures, p95 |
| --- | --- | --- | --- | --- | --- |
| `win` | 9,624 for 9,627 | 0 | 6.10 ms | 0.234 ms | 0.191 ms |
| `caught` | 1,256 for 1,259 | 0 | 6.11 ms | 0.202 ms | 0.192 ms |
| `drowned` | 18,909 for 20,365 | 0 | 6.06 ms | 0.198 ms | 0.183 ms |
| `menus` | 744 for 746 | 0 | 5.69 ms | 0.112 ms | 0.132 ms |
| `saves` | 1,398 for 1,402 | 0 | 6.12 ms | 0.207 ms | 0.187 ms |
| `mods_play`, three mods running | 371 for 381 | 0 | 6.37 ms | 0.201 ms | 0.171 ms |

The first `caught` after installing drew 1,245 for 1,259. The other four `mods_` starts pass too.

**Frames are still lost, and why is not known.** `drowned` drew 93 of 100 refreshes, though its CPU work was as short as the others'. "Skipped" counts only frames the engine gave up, so it reads 0
there too, and is not enough to judge this step by. In 330 of its frames no tick ran, so its frames came unevenly. It ran once, last, while the Mac was in use.

**Shadows are not shown to be the cause.** Steps 10 and 11 read `win` at 97 of 100 and `caught` at 90, and laid it on the GPU's cost of shadows. With the same settings both now draw every
refresh but three. `caught` with shadows off, local tiles at 512, cascades at 1,024, two cascades, or one sample a pixel drew no more, so nothing was turned down. Next: `drowned` again on an idle Mac,
with the time of each late frame written down, and what else the Mac was doing.

**§14.3's budgets on the M5.** The body, one figure and the picture were timed by clocks in a build thrown away afterwards:

| What | Budget | Read |
| --- | --- | --- |
| Frame work, p95, no skipped frame | 16.67 ms | 6.4 ms at most; **`drowned` lost 7 refreshes in 100** |
| The keeper's move, p95 | 0.25 ms | 0.064 to 0.071 ms |
| Feet, aims and hands for one figure, p95 | 0.05 ms | a sexton's whole pose 0.045 to 0.047 ms, the keeper's 0.057 to 0.061; the corrections are a part of it, not timed alone |
| The tick that takes a save | 8 ms | 2.34 ms |
| **A frame that makes a picture, extra CPU** | **0.20 ms** | **0.42 to 0.60 ms: missed** |

**The picture misses its budget.** Its targets are made in 0.28 to 0.37 ms, it records in 0.14 to 0.24, and a later frame reads it back in 0.19 to 0.42. It happens
once a save. Keeping the targets between saves would remove most of the first. Either that is done or the owner changes the budget, before M50 closes.

**Two smaller readings.** `win`'s audio is 0.1004 ms p95 against the host's own 0.10. And `win` in this window ended at tick 9,616 with hash `fdbd92d6a0132961`, where the headless run ends at
9,612 with `ad31aaa7e6b097c9`; its twin matched it on every tick, and why the two runs differ was not looked into. `caught` has the headless hash.

## Resolution — Step 13, closed: the two limits it missed (2026-12-29)

**The lost frames were the GPU's, and only a long run showed them.** `drowned` was run again with each frame's GPU time and macOS's thermal state
written down. For four minutes a frame took the GPU about 14 ms. Then it took 30 to 37 ms, and frames were lost until the end: 19,966 for 20,365 ticks. Two things meet there:
- **The sea fills the view** once it reaches the camera. It is seen through, so almost every pixel is lit twice.
- **The Mac has warmed up.** macOS had left its nominal thermal state by then, which is taken to mean a slower GPU clock; the clock itself was not read. The same scenes
  reached in 34 seconds, by a tide ten times as fast, lost nothing.

**The lit shader now skips a light that adds nothing** (`lit.metal`, `lit.frag.glsl`): one out of range, outside its cone, or behind the surface. Such a light's
shadow was still filtered, with up to 32 reads, and then multiplied by zero. Every readback in the Metal suite still holds, with none changed.
With no frame limit, deep water went from 15.5 to 10.1 ms a frame and the yard from 9.9 to 8.4, the new shader run second, on the warmer machine.
At 60 Hz the GPU slows its clock to fit the work, so its times there do not show the saving.

**A picture is one pass** (`capture.zig`, `tone.metal`, `tone.frag.glsl`), in place of up to six. Each of its pixels averages a grid of up to 16 by 16 linear reads
of the frame, and of its bloom, and is then toned. This replaces Step 5's chain of halvings, its targets, and its "no new shader". A picture 32 or more times smaller than its
frame skips some texels. The surface's own path is unchanged.

**The record above was wrong about the picture's cost.** Its targets were already kept between saves. The time went on recording six passes and two copies, and,
in the later frame, on a safe build filling the picture's memory before the copy wrote over it. That fill is skipped, and the copy takes sixteen texels at a time.

| A picture, paced, ReleaseSafe | Before | Now | Budget |
| --- | --- | --- | --- |
| The frame that makes it, the first of a run, at worst | 0.60 ms | 0.18 ms | 0.20 ms |
| The frame that makes it, afterwards, at worst | 0.29 ms | 0.06 ms | 0.20 ms |
| The later frame that reads it, at worst | 0.42 ms | 0.08 ms | |

"Now" is three starts of 21 pictures each.

**The package was made again and every script played** from a read-only copy, as before, with no timers in it:

| Script | Frames for ticks | Frame work, p95 | Tick, p95 | All figures, p95 | Audio, p95 |
| --- | --- | --- | --- | --- | --- |
| `win` | 9,616 for 9,625 | 4.76 ms | 0.132 ms | 0.121 ms | 0.066 ms |
| `caught` | 1,245 for 1,259 | 5.16 ms | 0.133 ms | 0.133 ms | 0.033 ms |
| `drowned` | 20,354 for 20,363 | 3.28 ms | 0.108 ms | 0.099 ms | 0.037 ms |
| `menus` | 743 for 750 | 5.59 ms | 0.143 ms | 0.138 ms | 0.035 ms |
| `saves` | 1,395 for 1,401 | 5.03 ms | 0.121 ms | 0.109 ms | 0.027 ms |
| `mods_play`, three mods running | 371 for 382 | 5.62 ms | 0.208 ms | 0.183 ms | 0.031 ms |

The other four `mods_` starts pass. The engine gave up no frame. Each run is 4 to 14 frames short of its ticks, `drowned` no more than the short ones, so the loss does not grow with
the run; it is taken to be the start's, and was not traced. The three endings have the hashes they had on 2026-12-26. A save takes 1.3 ms at most. For part of the timed runs another window covered the game's.

**Guards broken and caught, eight:** too few reads; a grid too wide; the bloom not averaged; a texel left transparent; a source kept past a resize (null backend); a target's
allocations refused; a light skipped while it still lights; a light skipped while the surface still faces it. No test notices if the skip is removed, since only its cost would change.

**Left open here:** the feet, aims and hands are still timed only inside the whole pose, and `win` still ends four ticks later in a window than headless. Both stay on M50's list.
Vulkan has the same shader changes, which compile and validate; Step 14 runs them.

**Bar:** `zig build test` 4,157/4,167 (10 skips), null 4,139/4,149 (10), `-Drhi=metal` 4,172/4,193 (21). The checks, the five Vulkan checks, the samples and the rest pass.

## Resolution — Step 14: Windows/Vulkan on the A750 (2026-12-29)

**What ran:** the release, moved and made read-only, and the staging with the three test mods, `gull` as a DLL, played every script in a window on the owner's PC
(Arc A750, i3-10105F), with synchronization validation and without. The sandbox, the room, sandbox3d with its tour, and the court's two scripts ran the same way.
All 36 runs pass, and validation has nothing to say.

**The two systems agree.** `win`, `caught` and `drowned` end on the PC with the Mac's headless hashes: tick 9,612 `ad31aaa7e6b097c9`, 1,248 `27671132a0696199` and
20,354 `d452b37d4e18d729`. Step 13's Mac window ended `win` four ticks later; the PC's window does not, and the Mac's window was not run again after the fixes below.

**A save crosses both ways as the same bytes.** A new script, `carried`, loads slot 1 and saves it again before any tick. The Mac's two saves do so on the PC, and the PC's two on the
Mac (headless): 13,969 bytes without mods and 14,796 with the three.

**Two faults, found by frames of uneven length, both fixed:**
- **A mod could lose its panel for the whole session.** With two ticks in the frame where play begins, a script started while the host had frames switched off, and its frame side was
  never asked again. The host now leaves that switch alone, and says each frame whether it is the mods' turn.
- **A menu's button could make the keeper jump.** `Guard` let go of a button in a frame that ran no tick, before the next tick read the false press. It now waits until a tick has
  read it. The court had the same fault and the same fix.

`FOUNDRY_BELFRY_UNEVEN=<n>` repeats such frames headless: 12 seeds of seven scripts, 84 runs, all pass, and with both fixes taken out the same failures return.
A script's window also no longer hears the real keyboard.

**§14.3's budgets on the A750,** from the runs without validation, alone on the PC:

| What | Read | Budget |
| --- | --- | --- |
| Frame work, p95, the three endings | 10.93, 11.26 and 7.95 ms, no skipped frame | 16.67 ms |
| The keeper's move, p95, at worst | 0.095 ms | 0.25 ms |
| Feet, aims and hands, the costliest figure, p95, at worst | 0.087 ms | 0.10 ms |
| The tick that takes a save | 0.64 ms, and 1.84 ms p95 with an autosave every 57 frames | 12 ms |
| A picture's frame, after the first, at worst | 0.022 ms | 0.40 ms |
| **The first picture of a session** | **0.68 to 0.74 ms: missed** | 0.40 ms |

- **The first picture misses.** Which part of it is slow was not looked into. The frame has room for it, so none is lost. Reading a picture back later takes 0.08 ms at worst.
- **The host's own line for all figures** is 0.25 ms, and `win` reads 0.31 p95, `caught` 0.28 and `carried` with mods 0.27. It is not one of §14.3's. The report prints the Mac's
  0.05 beside the corrections on both systems.
- **Frames for ticks:** `win` 9,609 for 9,628, `caught` 1,249 for 1,263, `drowned` 20,352 for 20,369.
- The picture was timed by clocks in a build thrown away afterwards: three runs of 23 pictures.

**The time of every part on the PC,** for M51's design (§15). At High priority, by the owner's word:

| Part | Time | Result, and what ran beside it |
| --- | --- | --- |
| Install, from nothing (below normal, `-j2`) | 955 s | passes |
| Install again, after the fixes | 631 s | passes |
| 18 windowed runs with validation, in three groups at once | 6 min; 743 s in sum | pass; beside the release suite |
| Release suite | 1,277 s | one failure, below; beside the runs above and the null suite |
| Release suite again, alone, most of it cached | 99 s | 1,031 of 1,037, 6 skipped |
| Full null Debug suite, this phase's one time (`-j2`) | 860 s | 4,128 of 4,151, 23 skipped; beside the release and Vulkan suites |
| Vulkan Debug suite | 667 s | 4,431 of 4,465, 34 skipped; beside the null suite |
| `courier` | 143 s | passes |
| 18 windowed runs without validation, one at a time | 12 min; 702 s in sum | pass |
| `vulkan-window-test` | not timed apart | 10 pass, and one that needs a person skips |

`drowned` is almost half of each windowed pass: 340 s played in real time.

**The release suite's one failure was a time limit.** The stream queued behind the whole gallery (`music.md` §6.2) had its first frames after 509 ms against 500 on a full PC, and after
492 alone. M30 read 440 there. It has almost no room left, and is on M50's list.

**Guards broken and caught:** the mods' turn and the belfry's guard (their two tests, and the uneven runs), the court's guard, and `carried`'s comparison, by one tick between the load and the save.

**Left for M50 before it closes,** beside what earlier steps left: the first picture's cost, the stream's margin on the PC, and the figures' line in `win`.
The body and corrections timers are done.

**Bar (Mac):** `zig build test` 4,159/4,169 (10 skips), null 4,141/4,151 (10), `-Drhi=metal` 4,174/4,195 (21). The checks, the five Vulkan checks, the samples and the rest pass.

## Step 15, begun: the play on both systems (2026-12-29)

The owner played the release application of Step 14's commit, with the three test mods in the player's folder, in two starts of about four and six minutes on the M5. Asked §14.4's
questions (the goal, the ending, the save, the mods, what confused them), they answered "All good" and nothing more, so how it ended is not on record.

The logs show what they do not say: a save in the first start; `wisp`, `neap` and `gull` turned on, and `wisp`'s shadows and `gull`'s camera allowed, for the second; no error, and
no frame given up. **The music's stream ran short three times in the second start,** and never in the first. Why is not known, and it joins M50's list.
The owner says they muted the game towards the end, which has not been tied to it.

It was started from its build folder, not from a downloaded archive.

**On Windows** they played on the A750 through Moonlight, in three starts of about eighteen, two and one minutes, the last with the three mods on and allowed as on the Mac. They saved, and
again answered "All good". The logs have no error, no frame given up and no music underrun. That build was made on the Mac for Windows from the same commit, with the Mac build's
content, so it was not the archive either. **Frames were lost there that the scripts did not lose:** 64,438 for 66,680 ticks in the long start, 6,541 for 6,603 and 3,463 for 3,560
in the others. The cause was not looked into; Moonlight was running, as it may not have been for the scripts.

**Still to do in Step 15:** the archives and their notes, run before publishing and as downloaded, and the owner's separate yes to publish. *(All done, below.)*

## Resolution — Step 15, closed: the open fixes and the pre-release (2026-12-29)

**The fixes Steps 13, 14 and the play had left:**

| Left open | What was done |
| --- | --- |
| Music's refill waits behind other background work: 509 ms on a busy A750 against a margin of 500, and three underruns in the owner's play | `core.Task.urgent`: a task with a deadline is taken before all that have none. Refills are urgent, and start at three quarters full. The same test on the same PC reads **115 ms**, with no underrun. The belfry now logs an underrun with the length of the frame it came on |
| A session's first picture, 0.74 ms on the A750 against 0.40 | The host takes one of its first frame and throws it away. In three windowed runs that one cost 0.38 to 0.86 ms, and the 63 taken in play **at most 0.062 ms** |
| Changed content did not reach sounds, music, the sea or particles | `Atmosphere.contentChanged`. What did not change goes on: loops, waves, standing emitters and mods' emitters. Four reloads during one play were followed, each with its new navigation mesh |
| The bell rope's drop repeated `figure.zig`'s constants | `figure.haulDrop` |
| The Mods screen did not say whether a mod runs code | The list and the mod's page say a script, a program, or neither, in both languages |
| Escape did not pause while typing in a mod's field | `controls.keyboardTaken` |
| `win` ended four ticks later in a Mac window | Not a fault. That run saved, and taking a save rebuilds the running game (§3.3). Headless with a folder to save in, `win` ends at the same tick 9,616 with the same hash `fdbd92d6a0132961`, as it does on the A750; without one, at 9,612 |
| The figures' line in `win`, 0.31 ms on the A750 against 0.25 | The line is the host's own and not one of §14.3's. It is 0.5 on Windows now. The runs below read 0.17 to 0.31, so it is the target that moved and not the cost |
| The PC drew 97 frames for 100 ticks in the owner's play | Not reproduced. At normal priority `win` drew 9,614 for 9,631, and the title, the menus and the saves came within 10 to 15 ticks of every one. Moonlight is what differs, and it was not measured |
| One lamp loses its shadow when the whole tower is seen | As ADR-0080 decides: five lamps and the sun's cascades want 34 tiles of 32, and the farthest gives way |
| `docs/modding`'s examples not rebuilt since `policy.md` changed | Rebuilt: 151 checks, none failed |

**Each new guard was broken once and its test failed:** the urgent lane, Escape, and in the reload the loops, the muffle, the
music's set, the sea's phases and the emitters kept.

**Left as it is:** nobody who speaks Polish has read the Polish, which joins M145's text work, and `belfry:weight_move` keeps its name.

**The pre-release.** The owner said yes to publishing on 2026-12-29. Two faults were found in the archives before that, and fixed:
- **The Mac's zip held a metadata file beside every real one,** since macOS now marks what a program writes. Unpacked with
  `unzip`, they broke the application's seal. `ditto` is now told to leave them out.
- **Both programs carried their builder's home folder in their source paths.** Both are now built in a folder outside any
  home (`AGENTS.md`, "Staging a release"). The Mac archives of 0.17 have the same fault, and were left as they are.

**Where this differs from §14.4.** The owner played a build of the commit before these fixes, from its folder and not from the
archive. The archives themselves were run by script, before publishing and as downloaded, and the release's notes say so.

**The archives,** built from `5f84c62` and published as `v0.50.0-preview` with `foundry.h` and `SHA256SUMS.txt`:

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `Foundry-Belfry-macos-arm64.zip` | 8,943,262 | `22545d17d124751c0cb68943a59f2934d66e82f47650ddb0ed026ac86d311c26` |
| `Foundry-Belfry-windows-x64.zip` | 7,749,378 | `9d529929c04fb70bee4a572457e73233fb007cf4dab4faf7b3aeb4f071a2741c` |

- **Before publishing,** unpacked in a new folder and run by script in a window: `caught` and `saves` on the M5, and `caught`,
  `saves` and `win` on the A750. All ended as they should; `caught` has the hash `27671132a0696199` on both, and `win`
  `fdbd92d6a0132961`. The Mac application's seal verifies.
- **As downloaded from GitHub,** the checksums match, and `caught` and `saves` pass again on both.
- **Two runs on the Mac before those were not clean.** `saves` failed once, since the script had not let the simulated pad be heard
  without the focus; with that set it passed. `caught` in the same try drew 457 frames for 1,259 ticks, and 1,177 and 1,257 in the
  two after it. The cause was not looked into.
- **The Mac's archive was built twice.** The first still named a home folder in two places, the compiler's own folder and its cache,
  so both were moved outside too.
- **The Mac program is built for macOS 27.3,** the system it was built on, though its bundle says 26.0. The notes say 27.3 or
  later. Building for the oldest system the bundle names joins M150.

**Bar (Mac):** `zig build test` 4,163/4,173 (10 skips), null 4,145/4,155 (10), and `-Drhi=metal` 4,178/4,199 (21). The rest of the
bar passes, with the Vulkan checks. On the PC, the release suites pass 395/400 (5).

## Resolution — Step 16: M50 closed, and Phase 6 (2026-12-29)

Every document §16 lists has its dated note. Two of them named contracts the code does not have, and are corrected where they
stand: `collision-extras.md` §3's "a different controller, not a field" (ADR-0116), and its §18's friction in the controller, which
stays the game's. ADR-0114 to ADR-0117 are implemented, each with what the building showed. What §17 leaves open is in its
owner's row of the roadmap. Tagged `m50`.
