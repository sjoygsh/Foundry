# Script mods

**Status:** a script mod is a content package with one or more Lua files in it. Lua has worked since M8. **Since M49
(2026-12-24), a script that asks for `binding 3` may use nearly everything a native mod may:** 3D, bodies, walking
figures, sound, panels, input, networking and work in the background. This guide is about binding 3. §15 is for a script
written for binding 1 or 2, which still runs unchanged.

A script runs in a restricted Lua 5.5.1 VM of its own ([ADR-0028](../adr/0028-scripting-lua.md)). It reaches the engine only
through the table a native mod gets. It has a budget of memory, instructions and calls. You can change it while the game
runs, and its state stays. A script that fails is stopped and explained, and the game goes on.

The design is [`design/lua-3d.md`](../design/lua-3d.md). For data alone, with no code, see
[`content-mods.md`](content-mods.md). For C, see [`native-mods.md`](native-mods.md).

---

## Before you start

You need a checkout of Foundry with its pinned Zig 0.16.0, and a host that runs scripts. You need no compiler for your own
code: it is text, and the engine reads it when the game runs.

**Which hosts run scripts today:** the 2D sandbox does, up to four of them, and one of the four is its own. It lends a
script content, the world and, when it is started for it, a network session. It lends no 3D, sound, input, panels or
background work, it grants nothing, and it never calls a script's `frame` (§8). A call to what it does not lend answers
`nil, "unavailable"`. **The 3D sandbox runs up to eight,** and lends them everything in this guide but a network
session. It calls their frames, and grants what its player asks for in `FOUNDRY_SANDBOX3D_GRANTS`
([`policy.md`](policy.md)). `samples/sandbox3d/testdata/mods/gardener` is a whole mod to read: a figure who walks and works, a plant
grown in the background, a wheelbarrow that carries you, and a panel.

## 1. What a script package is

The directory a content mod is, with a script named in its manifest:

```
wisp/
  mod.fdt            # what the package is called, and that it has a script
  wisp.fdt           # what the script reads, and the templates it spawns
  scripts/
    main.lua         # the entry
    tuning.lua       # another module, which the entry imports
```

`wisp/mod.fdt`:

```fdt
foundry:mod wisp:content {
    name     "Wisps"
    version  1
    license  "MIT"
    # `sandbox:content` is here because this package builds entities out of the component
    # types that host registered.
    requires [ { id foundry:core }  { id sandbox:content } ]
    abi      { min 10  max 10 }
    script   { entry wisp:scripts.main  binding 3 }
}
```

* **`abi`** is the version of the public table, not of Foundry. Binding 3 needs 10. When the host does not offer it, the
  content still loads and the script does not run.
* **`entry`** is a content ID, not a path. `scripts/main.lua` gets the ID `wisp:scripts.main` by the ordinary rule
  ([`content-mods.md` §5](content-mods.md)).
* **`binding`** says which calls and which module fields the script expects.
* A manifest names a script or a native library, never both. With both, neither runs.
* A script that needs something a player should agree to also has `wants` ([`policy.md`](policy.md)).

## 2. What is content, and what is code

**Let the script decide when, and let content decide what and where.** Then a player, or another mod, can change
the numbers without touching your code.

`wisp/wisp.fdt`:

```fdt
# The component types belong to the host, so their schemas are copied from it, spelled in
# full and field for field. A script can only spawn a template made of types the host
# registered; these two are what the sandbox registers.

@schema sandbox:transform {
    x f32
    y f32
    rotation f32
}

@schema sandbox:visual {
    size f32
    cell u32
    tint { r f32  g f32  b f32  a f32 }
    additive bool
    layer i32
}

# A component type of this package's own. No code declares it: the engine lays it out from the schema,
# saves it with the world, and lets only this package write it. Its first version had `place` (§13).
@schema wisp:lit { order u32 (since 2 default 0) }
foundry:component_type wisp:lit { schema wisp:lit }

# What the script may decide is when. Where the wisps are and what they look like is here.

@schema wisp:tuning {
    interval i64
    lights   [id]
}

wisp:tuning wisp:tuning.main {
    interval 8
    lights   [ wisp:light.left  wisp:light.right  wisp:light.high ]
}

sandbox:transform wisp:at.left  { x -70  y  30  rotation 0 }
sandbox:transform wisp:at.right { x  70  y  30  rotation 0 }
sandbox:transform wisp:at.high  { x   0  y  80  rotation 0 }

sandbox:visual wisp:look.left  { size 12  cell 3  tint { r 0.55 g 1.0  b 0.8  a 1 }  additive true  layer 6 }
sandbox:visual wisp:look.right { size 12  cell 3  tint { r 0.8  g 0.85 b 1.0  a 1 }  additive true  layer 6 }
sandbox:visual wisp:look.high  { size 16  cell 3  tint { r 1.0  g 0.95 b 0.6  a 1 }  additive true  layer 6 }

foundry:entity wisp:light.left  { components [ wisp:at.left   wisp:look.left  ] }
foundry:entity wisp:light.right { components [ wisp:at.right  wisp:look.right ] }
foundry:entity wisp:light.high  { components [ wisp:at.high   wisp:look.high  ] }
```

You can only spawn templates made of component types the host registered, or that a package declares as `wisp:lit` is
declared here. `interval` is in ticks, not seconds: the game's rules count steps, and a tick is a sixtieth of a second.

## 3. The module

The entry returns a table with these fields, and no others. A misspelled one is refused, with its name.

| Field | When it runs |
| --- | --- |
| `state_version` | A number from 1. Raise it when the shape of `state` changes (§13). |
| `init()` | Once, for a new game. Returns the first `state`. |
| `setup(state, own)` | Before the first `update` after each start, reload or load. Makes what is not saved (§7). |
| `update(state, step, own)` | Every tick. The game's rules live here. |
| `frame(state, frame, own, view)` | Every drawn frame, if the host has them. Panels and drawing (§8). |
| `migrate(old, version)` | Instead of `init`, when `state` was written by another version (§13). |
| `migrations` | Converters for your own component types (§13). |

Only `state_version`, `init` and `update` are required.

There are four places to keep a value, and most mistakes are a value in the wrong one:

| Place | Kept through a reload and a save | What belongs in it |
| --- | --- | --- |
| `state` | Yes | What is true in the game: counters, choices, entities |
| `own` | No. Emptied, and `setup` fills it again | Handles to what the script made |
| `view` | No | What only the picture needs: which tab is open |
| A local at the top of the file | No. The file runs again | What is read from content |

`wisp/scripts/tuning.lua`:

```lua
-- What the package's content says, read once. Records count their fields and lists from 0, and Lua from 1.
local record = foundry.content_find("wisp:tuning.main")
local lights = foundry.record_field_index(record, "lights")
local templates = {}
for i = 0, foundry.record_list_len(record, lights) - 1 do
    templates[i + 1] = foundry.record_list_get_id(record, lights, i)
end

return {
    interval = foundry.record_get_i64(record, foundry.record_field_index(record, "interval")),
    templates = templates,
}
```

`wisp/scripts/main.lua`:

```lua
local tuning = foundry.import("wisp:scripts.tuning")
local lit_type = foundry.world_find_component_type("wisp:lit")

return {
    state_version = 1,

    init = function()
        return { wait = tuning.interval, lit = 0, total = 0, owned = {} }
    end,

    update = function(state)
        state.wait = state.wait - 1
        if state.wait > 0 then return end
        state.wait = tuning.interval

        if state.lit < #tuning.templates then
            -- `nil` when a later package took the template away. That is ordinary.
            local made = foundry.world_spawn(tuning.templates[state.lit + 1])
            if not made then return end
            state.lit, state.total = state.lit + 1, state.total + 1
            state.owned[state.lit] = made
            foundry.component_set(made, lit_type, "order", state.lit)
            foundry.log_write("info", "wisp " .. state.lit .. " lit (" .. state.total .. " so far)")
        else
            for i = 1, state.lit do
                foundry.world_destroy_entity(state.owned[i])
                state.owned[i] = nil
            end
            state.lit = 0
            foundry.log_write("info", "wisps out")
        end
    end,
}
```

* **The top of a file, `init` and `migrate` are preparation.** They may read content and the world. They may change
  nothing and log nothing.
* **`step` has `tick`, `delta_ns` and `messages`** (§8). There is no clock to read. The same ticks give the same
  result at any frame rate.
* **`step.tick` starts again at 0 each time the game is started, and `state` does not.** So never keep a tick in `state` to
  compare with later: after a load it may be hours away. Count in `state` instead, as `wait` does here.
* **You may destroy and change only the entities your package spawned.**

## 4. Several files

`foundry.import("wisp:scripts.tuning")` runs another file and returns what it returned.

* The name is written out as a string, and it is a content ID. The file is in your own package, or in one your manifest
  `requires`. So a library is only a package that others require.
* Imports happen while a file loads: at its top, not inside `update`.
* Each VM gets a copy of its own. Two packages that import one library share nothing.
* A module must return something. Two that import each other are refused.
* At most 32 modules, 8 deep, 256 KiB each and 1 MiB together, the entry counted.

## 5. Compile it, install it, run it

```sh
FOUNDRY_ROOT="/absolute/path/to/Foundry"
MOD_ROOT="/absolute/path/to/wisp"
MODS_ROOT="$HOME/Library/Application Support/foundry-sandbox/mods"
cd "$FOUNDRY_ROOT"
zig build
mkdir -p "$MODS_ROOT"
zig build fpack -- --out "$MODS_ROOT/wisp.fpk" "$MOD_ROOT"
cp -R "$MOD_ROOT" "$MODS_ROOT/wisp"
```

That is the macOS path. The others are in [`content-mods.md` §2](content-mods.md#2-your-first-mod).

`wisp.fpk` and the directory `wisp` beside it belong together. The records are in the file, and the files they name,
**your `.lua` among them, are read from the directory**. `fpack` does not read Lua, so a mistake in it shows when the
game runs.

```sh
FOUNDRY_SANDBOX_PACKAGES=wisp:content zig build run -Drhi=metal
```

Or with no window, for a run to read afterwards:

```sh
FOUNDRY_SANDBOX_PACKAGES=wisp:content FOUNDRY_SANDBOX_FRAMES=400 zig build run -Dplatform=null -Drhi=null
```

```
debug(mod): found wisp:content version 1 in wisp.fpk
info(sandbox): load order: foundry:core version 1
info(sandbox): load order: sandbox:content version 1
info(sandbox): load order: wisp:content version 1
info(sandbox): scripts: 2 of 2 package(s) running
info(mod): [wisp:content] wisp 1 lit (1 so far)
info(mod): [wisp:content] wisp 2 lit (2 so far)
info(mod): [wisp:content] wisp 3 lit (3 so far)
info(mod): [wisp:content] wisp 1 lit (4 so far)
```

The name in brackets is your package's, so its lines are yours.

## 6. Change it while it runs

Leave it running and edit the installed `wisp/scripts/main.lua`, or `tuning.lua`. The next tick runs the new code:

```
info(mod): [wisp:content] wisp 1 lit (4 so far)
info(asset): reloaded 'wisp:scripts.main'
info(sandbox): 'wisp:content' is running new code (1 reload(s) in)
info(mod): [wisp:content] wisp 2 lit (5 so far, edited)
info(mod): [wisp:content] wisp 3 lit (6 so far, edited)
```

**The count goes on.** `init` did not run again, `state` is as it was, and the entities are still yours. The new code is
built beside the old, and takes over only when all of it worked. All your files are replaced together. If anything is
wrong, the old code runs on:

```
info(asset): reloaded 'wisp:scripts.main'
warning(mod): [wisp:content] wisp:content / wisp:scripts.main:20 — load, tick 0: syntax — load: 'end' expected
  (to close 'if' at line 19) near '='. The last working version is still running; fix the source and reload it.
info(mod): [wisp:content] wisps out
```

Mend the file and save it, and the next tick takes it.

## 7. `setup`, `own` and what is made again

A light, a body, a playing sound, a crowd, a job: **nothing a script makes is saved, except the entities it spawned.** So make such
things in `setup`, from what `state` says, and keep their handles in `own`:

<!-- lua: fields -->
```lua
setup = function(state, own)
    own.lights = {}
    for i, place in ipairs(state.lamps or {}) do
        own.lights[i] = foundry.render3d_light_create_ex({
            kind = "point", color = { x = 1, y = 0.8, z = 0.5 }, intensity = 40, range = 4, outer_cone = 0.7, position = place,
        })
    end
end,
```

* After a reload or a load, `own` is empty and `setup` runs first in the next tick. What the old code had made is taken
  away for you. The picture keeps the old things until then.
* **When a script stops, what it made goes, its holds end, and what it switched goes back.** The camera, a context, the
  music and the mix are the game's again.
* **What the player chose stays:** a rebinding, the language, the audio output.
* **Entities stay.** They are the world's. Keep their handles in `state`, because `setup` runs again and would spawn them
  twice.
* **What was in flight is not saved either.** A job or a request for an asset is started again in `setup`, if `state`
  still wants its answer (§9).
* A script may have made 1,024 things at once. Past that, a call that makes one answers `nil, "limit"`. Sounds that have
  ended make room by themselves.

## 8. The two sides: ticks and frames

`update` runs sixty times a second whatever the screen does. `frame` runs once for each picture, so how often
depends on the player's machine. If a frame could change the game, two players would get two games. So **the file is run
twice**, once for each side, and they share no local and no global:

* **`frame` reads `state` and `own` and cannot write them.** An attempt stops the script. A function kept in either cannot
  be read from there.
* **`foundry.send(name, value)` is how a frame asks.** The next tick finds `{ name =, value = }` in `step.messages`, in
  the order they were sent. `messages` is always there, and mostly empty.
* **Drawing, panels and words are the frame's.** What changes the world is the tick's.
* **Close what a frame opens, before it returns:** a panel, a row, a scroll, a popup, a pushed ID, a disabled part, and a
  screen, which is closed by running it. One left open stops the script, and the message names the call that is missing:
  `frame returned with something open: it wants a foundry.ui_end_panel`. Watch for a `return` in the middle.
* The libraries are the same on both sides: `math`, `string`, `table` and `foundry`.
* `frame` holds `delta` (seconds), `alpha` (how far between two ticks), `extent.x`, `extent.y` and `index`.

```lua
return {
    state_version = 1,
    init = function() return { coins = 0 } end,

    update = function(state, step)
        for _, message in ipairs(step.messages) do
            if message.name == "take" then state.coins = state.coins + message.value end
        end
    end,

    frame = function(state, frame, own, view)
        foundry.ui_begin_panel("coins", { x = 24, y = 24, w = 200, h = 90 })
        foundry.ui_label("Coins: " .. state.coins)
        if foundry.ui_button("Take three") then foundry.send("take", 3) end
        foundry.ui_end_panel()
    end,
}
```

A name has 1 to 64 bytes. A value is anything `state` may hold. At most 64 messages and 16 KiB may be waiting. They wait while
the game is paused, and a reload or a load drops them.

A frame reads what the last tick left. For smooth movement, let an instance follow an entity
(`render3d_instance_follow`), and the host does the rest. To start a sound exactly, see [`sound.md`](sound.md).

## 9. Work in the background

A job is a module of its own that returns one function, from bytes to bytes. It runs on another thread, in a VM of its
own, with the same language and **no `foundry`**. So it can touch nothing, and its answer depends on its bytes alone.

[`policy.md`](policy.md) has a whole example, with what a job costs. This asks for one again after a load, when
`state.left` counts the ticks down to its answer, one in each `update`:

<!-- lua: fields -->
```lua
setup = function(state, own)
    if state.left then
        own.job = foundry.job_start("wisp:scripts.path", state.question, math.max(state.left - 1, 1))
    end
end,
```

* `job_start(module, bytes, after_ticks)`. Give at least 1 for the simulation. The answer is then seen on that tick,
  whether the thread was fast or slow, and if it was too slow the tick waits for it.
* `job_poll(job)` answers `"pending"`, or `"succeeded"` and the bytes, or `"failed"` and why. A job that failed does not stop your script.
* `job_release(job)` when you are done with it.
* `after_ticks` 0 is for `frame`, which sees the answer as soon as it is there. A tick that polls such a job is refused.
* Bytes in and out are at most 1 MiB each, the VM's memory 4 MiB, and its work 10,000,000 instructions.

`string.pack` and `string.unpack` turn numbers into bytes and back (§11).

## 10. Calling the engine

**A C name is a Lua name.** `api->physics3d_raycast_ex` is `foundry.physics3d_raycast_ex`. So any guide or header comment about
the C table is also about yours, with these changes:

| In C | In Lua |
| --- | --- |
| `self`, and a struct's `size` and `reserved` | Left out |
| A pointer that is filled in | Returned |
| An array and its count | A table, which knows its own length |
| `FOUNDRY_BODY_KINEMATIC` | `"kinematic"`: the end of the name, in lower case |
| Flags | `{ double_sided = true }` |
| A struct | A table with its field names. A field you leave out has the value the header's `foundry_...()` helper gives, or 0 |
| `FoundryVec3`, `FoundryQuat` | `{ x =, y =, z = }`, and `w` too |
| `FoundryMat4` | `{ translation =, rotation =, scale = }`, each optional, or sixteen numbers |
| A content ID | `"wisp:tuning.main"` |
| `FoundryUiId` | The widget's name, as a string |
| `FOUNDRY_OK` with nothing to return | `true` |

**Where the full list is:** [`engine/src/script/calls.zig`](../../engine/src/script/calls.zig) has every call. `rows` describes
each one, with where it may be used. `withheld` has the ones a script does not get, with the reason. A few older calls are
there only in their newer form: `audio_play_ex`, and never `audio_play`. What each does is in `foundry.h`.

**How a call answers.** This is the rule to learn:

* **What a correct script can meet is an answer: `nil` and a name.** `"not_found"`, `"refused"`, `"limit"`,
  `"unavailable"`, `"unsupported"`, `"already_exists"`, and `"end"` when a walk is over. Look at it and go on.
  A sound that has ended and a player who has left answer `"stale_handle"`.
* **A mistake stops the script.** A wrong type, a field that does not exist, a number out of range, a handle to
  something you destroyed, a call in the wrong place. The log says the file, the line and what was wrong. There is no
  `pcall`, so nothing hides it. Mend it and save, and the script goes on from its state.

<!-- lua: setup -->
```lua
local lamp, why = foundry.render3d_light_create_ex({
    kind = "point", color = { x = 1, y = 1, z = 1 }, intensity = 40, range = 4, outer_cone = 0.7, casts_shadow = true,
})
if why == "refused" then foundry.log_write("info", "no shadows for us, and that is fine") end
own.lamp = lamp
```

Use `assert(...)` only for what must work, since it stops the script when it does not.

**Where a call may be made:**

| Where | What |
| --- | --- |
| The top of a file, `init`, `migrate` | Reading content and the world |
| `setup`, `update`, `frame` | Reading input, instances, lights, meshes, starting and stopping sounds, the camera, queries |
| `setup`, `update` | What changes the world: entities, bodies, characters, crowds, animators, particles |
| `frame` only | Panels, drawing, words, the audio clock, changing the player's keys |
| `update` only | Networking |

In the wrong place, the message names the right ones.

**Handles are opaque.** An entity, a light and a content ID are values you can compare, keep and pass back. You cannot
make one from a number. A record and a cursor are good only until the function returns, so find them again.

**A walk** gives back where it is, and takes it for the next:

<!-- lua: update -->
```lua
local entity, at = foundry.world_next_entity()
local count = 0
while entity do
    count = count + 1
    entity, at = foundry.world_next_entity(at)
end
```

## 11. The language

Lua 5.5.1, with what is safe and gives the same answer every time.

| | |
| --- | --- |
| Base | `assert`, `error`, `type`, `select`, `tonumber`, `tostring`, `ipairs`, `pairs` |
| `math` | `abs`, `ceil`, `floor`, `min`, `max`, `sqrt`, and in binding 3 `sin`, `cos`, `tan`, `asin`, `acos`, `atan(y, x)`, `pi` |
| `string` | `len`, `sub`, `byte`, `char`, `lower`, `upper`, and in binding 3 `pack`, `unpack`, `packsize` |
| `table` | `concat`, in binding 3 |
| Foundry's | `foundry.rng(seed, stream)`, whose `next_u32()` gives the numbers. Keep it in `state` |

**Not there, on purpose:** `pcall`, `string.rep`, `string.format`, string patterns, metatables, coroutines,
`require`, `load`, `next`, `io`, `os`, `debug`, `math.random`, and `table`'s other functions. Write
`list[#list + 1] = x` for `table.insert`.

* **Use these functions and not `^` for what the game's rules depend on.** `sin` and the rest are Foundry's own.
  `x ^ 2` is a multiplication. Any other power comes from the system's library, which may differ from one machine to another.
* **`pairs` goes in order:** integers from the lowest, then strings by their bytes. It takes at most 1,024 keys, all integers or
  strings.
* **`string.pack`** writes numbers as bytes, the lowest byte first. The letters are Lua's own: `b B h H i4 I4 i8 I8 j J`
  for whole numbers, `f` and `d` for the others, `s4` for a string with its length before it, `c8` for eight bytes, `x`
  for an empty one. `string.unpack` answers `nil, "short"` when the bytes end too soon, because they may have come from
  somebody else:

<!-- lua: update -->
```lua
local bytes = string.pack("<I4 f s1", 7, 0.5, "seven")
local number, half, word = string.unpack("<I4 f s1", bytes)
assert(number == 7 and half == 0.5 and word == "seven")

local missing, why = string.unpack("<I4", "ab")
assert(missing == nil and why == "short")
```

## 12. The limits

| | |
| --- | --- |
| Instructions in an `update`, and in a `frame` | 100,000 each |
| Instructions in `setup`, and in loading, `init` or `migrate` | 1,000,000 |
| Engine calls in a tick, and in a frame | 2,048 each |
| Memory | 8 MiB for each script, 160 MiB for all |
| `state` | 64 KiB, 16 tables deep, 1,024 entries |
| Things made at once | 1,024 |
| Entities | 256 at once, 8 spawned in a tick |
| Log lines | 8 in a tick |
| A string given to a call, or got from one | 16 KiB. Mesh data, jobs and network payloads have limits of their own |
| Script packages | 16 (the 2D sandbox runs 4) |

A host may set any of them lower. What a mod may own of each kind, such as lights and jobs, is the host's limit
too: `foundry.mod_limits()` says what is used and what is allowed ([`policy.md`](policy.md)).

A loop that never ends meets the first of these at once. That is what they are for.

## 13. Saving, and changing the shape of `state`

A host that saves its world saves each script's `state` with it. A load gives it back, empties `own` and `view`, and
runs `setup`. The 2D sandbox saves with F5 and loads with F9.

**`state` may hold** nil, booleans, integers, finite numbers, strings, tables keyed by integers or strings, content IDs,
random generators and the entities you own. It may not hold a function, a record, a light or any other handle.

**One table may be in `state` only once.** If two fields hold the same table, or a table holds itself, `state` cannot be
carried over an edit: the new code is refused, and the old runs on. It cannot be saved either, and `init` may not return
it. Copy the table, or keep a key to it.

When a new version of your code needs another shape, raise `state_version` and say how to get there:

<!-- lua: fields -->
```lua
migrate = function(old, version)
    -- From version 1, where `lit_total` was called `total`.
    return {
        wait = old.wait, lit = old.lit, lit_total = old.total or 0, cycles = 0,
        owned = old.owned, -- without these the new code would not know what to put out
    }
end,
```

It runs instead of `init`, at a reload and at a load. A changed `state_version` with no `migrate` is refused, and the old
code runs on: starting over silently would leave the world full of things nobody remembers.

**A component type of your own** has a version too, its schema's. If the new shape is more than fields added, give `migrations`
a function for each old version. `wisp:lit` is at version 2, since that is its highest `since`:

<!-- lua: fields -->
```lua
migrations = {
    ["wisp:lit"] = {
        [1] = function(old) return { order = old.place } end,
    },
},
```

## 14. When it does not work

A message says the package, the file and line, what was running, the tick, and one of these words:

| Word | What it means |
| --- | --- |
| `syntax` | The file is not Lua. |
| `contract` | The module or a call is not used as it is meant to be: a misspelled field, a call in the wrong place, a write from `frame`, a panel left open. |
| `invalid_argument` | A call was given something it cannot take. |
| `stale_handle` | A handle to something that is gone, or that was good only until its function returned. |
| `unavailable` | The table lacks something the script needs. |
| `instruction_limit` | Too much work in one go. Look for a loop with no end. |
| `memory_limit` | The script's memory, or everybody's, is full. |
| `native_work_limit` | Too many calls or spawns in one go, or one call was given too much. |
| `migration` | `migrate` failed, or there is none. |
| `source_rejected` | The file is too large, is not UTF-8, or is not the package's. |
| `runtime` | Any other error, `assert` and `error` among them. |

**A new version that is refused leaves the old one running,** and is a warning. **An error in a running script stops it,** and
is an error in the log. Its state is kept from then, and the next version of your file that works goes on from it.

* **No line from the script at all:** look for `load order:` and `scripts:` in the log. Without `FOUNDRY_SANDBOX_PACKAGES`,
  the package is found and not enabled.
* **`no such call`:** a misspelled name, or one that is not for scripts. Look it up in `calls.zig`.
* **`unavailable` from every call of a group:** this host does not lend that ("Before you start").
* **It draws nothing:** the host calls no frames, which the log says when the script starts, or `setup` has not run because
  the game is paused.

## 15. Bindings 1 and 2, and moving to 3

They run as they did, and no script has to move. Binding 1 (`abi { min 2 max 2 }`) reads content and the world, spawns,
destroys and logs.
Binding 2 (`abi { min 9 max 9 }`) adds `component_get`, `component_set`, `migrations`, and `state` in a save. Both have
one file, no `setup`, no `frame` and no `own`.

To move a script to binding 3:

1. Write `abi { min 10 max 10 }` and `binding 3` in the manifest. Every call you use has the same name and does the same.
2. Do not write to a library table, as in `math.half = ...`. Binding 3 refuses it.
3. Keep `state` and `state_version` as they are. A save made by the old one loads in the new.
4. Where you now make things, make them in `setup` and keep them in `own`.

## 16. What a script cannot do

* **Open a file, read a clock, or start another program.** This will stay.
* **Run a shader of its own.** That is planned for M71.
* **Add a component type or a system from Lua.** Declare the type in content, as `wisp:lit` is. A script is one system.
* **Appear or go while the game runs.** Which packages are enabled is read when the game starts.
* **Protect a player from a hostile author.** The sandbox contains a script's mistakes. It is not proof against
  an unknown fault in Lua itself. Install code you trust.

## Rules worth keeping visible

* **Content decides what. The script decides when.**
* **`state` is what is true, `own` is what is made.** If it must survive, it is in `state`. If it can be made again,
  make it in `setup`.
* **The frame asks, and the tick decides.**
* **Ticks, never seconds,** and count them in `state`.
* **`nil` is an answer.** Another mod may take things away, and a host may say no.
* **You own what you made, and only that.**
* **Check what came from another machine** ([`networking.md`](networking.md)).

## Verification record

On 2026-12-24 `scripts/m49/guides.py` wrote every guide's files out and compiled its packages with the installed `fpack`.
It then ran **every Lua example in this directory in a real VM, in the engine's own test host**, which lends everything and
draws on the null backend. Each package ran twice, granted everything and then nothing, and each time it was reloaded, saved
and loaded. The fragments ran inside a function, as the comment above each in this page's source says.

`wisp` was then compiled and installed as §5 says, and run in the 2D sandbox on macOS with no window. While it ran, its installed
file was edited, broken, mended, given a new `state_version` without `migrate`, and then with the `migrate` in §13. The output in §5 and §6
is from that run. The new version was refused without `migrate`, and with it the count went on. A save, loaded by a
later run, went on from its count too.

No Lua example has run in a window, on Windows or on Linux.
