# What a mod may do: grants, limits, holds and jobs

**Status:** works as of M48 Step 13, through `FoundryApi_v10`. The rules are the same for native and script mods. The page is
written in C, with the same in Lua near its end. It covers the rules every other v10 call follows: what a host has to allow, how much of anything a mod may own,
what only one mod can have at a time, and how to do slow work without holding up the game.

Read [`native-mods.md`](native-mods.md) first. The header is the contract; the design is
[`design/public-api-v10.md`](../design/public-api-v10.md) §3 and §4, and ADR-0105, ADR-0106 and ADR-0108.

## The five rules

1. **A grant is the host's to give.** Eleven things change what a player sees, hears or has set, such as
   the camera, the music and the key bindings. A call that needs a grant answers `FOUNDRY_ERR_REFUSED`
   without it. A host that says nothing grants nothing.
2. **A limit is on what you own now.** Release something and there is room again. Past a limit a v10 call
   answers `FOUNDRY_ERR_LIMIT` and changes nothing.
3. **A hold is had by one mod at a time.** The camera, the pointer, the look, the music and the mix must be
   taken with `mod_hold_acquire` as well as granted. When the hold ends, the game's own come back.
4. **Every v10 struct starts with `size`.** Set it to `sizeof` the struct, for one you fill and for one the
   host fills. A wrong size is `FOUNDRY_ERR_INVALID_ARGUMENT`.
5. **You need no grant for what is yours.** Your own instances, sounds, crowds, panels and input contexts
   are yours to make and change.

A grant is consent and not security. A native mod is code in the game's own process, and a player who runs
one trusts it.

## What you build

One package, `scout`. It says what it was allowed, does a sum on another thread, and turns the camera around
the room once if it may. Everything it is refused, it does without.

```
scout/
  package/
    mod.fdt
  scout.c
  install/               # written by the commands below
```

`package/mod.fdt`:

```fdt
foundry:mod scout:content {
    name     "Scout"
    version  1
    license  "MIT"
    summary  "Says what it was allowed, and looks around the room if it may."
    requires [ { id sandbox3d:content } ]
    native   "scout"
    abi      { min 10 max 10 }
    wants    [ "camera" ]
}
```

**`wants` asks and grants nothing.** It lets a host show the player what a mod would like before any of its
code runs. The names are the grants' in lower case: `camera`, `pointer`, `look`, `music`, `mix`, `shadows`,
`input_contexts`, `bindings`, `rumble`, `audio_outputs`, `language`. A name this Foundry does not know is a
warning, so a manifest written for a later one still loads.

`scout.c`:

```c
#include <foundry.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define TURN_TICKS 360u

static const FoundryApi_v10 *api;
static FoundryMod self_mod;
static FoundryJob sum;
static FoundryBool have_camera;
static uint32_t turned;

static FoundryStr str(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = strlen(s);
    return out;
}
static void say(const char *text) { (void)api->log_write(self_mod, FOUNDRY_LOG_INFO, str(text)); }

/* Runs on another thread, with these two buffers and nothing else: no table call works in here. */
static FoundryResult add_up(const void *input, uint64_t input_size, void *output, uint64_t output_size)
{
    const uint32_t *upto = (const uint32_t *)input;
    uint64_t *total = (uint64_t *)output;
    uint32_t i;
    if (input_size != sizeof *upto || output_size != sizeof *total) return FOUNDRY_ERR_INVALID_ARGUMENT;
    for (i = 1; i <= *upto; ++i) *total += i; /* the output starts as zeros */
    return FOUNDRY_OK;
}

static void collect(void)
{
    FoundryJobStatus status;
    char line[96];
    if (sum.bits == 0) return;
    memset(&status, 0, sizeof status);
    status.size = (uint32_t)sizeof status;
    if (api->job_poll(sum, &status) != FOUNDRY_OK || status.state == FOUNDRY_WORK_PENDING) return;
    if (status.state == FOUNDRY_WORK_SUCCEEDED) {
        /* Borrowed until job_release: read it first. */
        (void)snprintf(line, sizeof line, "scout: the sum is %llu", (unsigned long long)*(const uint64_t *)status.output);
        say(line);
    }
    (void)api->job_release(sum);
    sum.bits = 0;
}

static void look_around(void)
{
    FoundryCamera3D camera;
    const float angle = (float)turned * (6.2831853f / (float)TURN_TICKS);
    if (!have_camera) return;
    memset(&camera, 0, sizeof camera);
    camera.position.y = 1.6f;
    camera.rotation.y = sinf(angle * 0.5f);
    camera.rotation.w = cosf(angle * 0.5f);
    camera.fov_y = 1.0f;
    camera.near = 0.05f;
    camera.far = 100.0f;
    /* The host may take a hold back at any time. This is how a mod learns. */
    if (api->render3d_camera_set(self_mod, &camera) != FOUNDRY_OK) {
        have_camera = FOUNDRY_FALSE;
        say("scout: the camera was taken back");
        return;
    }
    if (++turned == TURN_TICKS) {
        (void)api->mod_hold_release(self_mod, FOUNDRY_GRANT_CAMERA);
        have_camera = FOUNDRY_FALSE;
        say("scout: once around, and the camera is the game's again");
    }
}

static void update(void *ctx, const FoundryStep *step)
{
    (void)ctx;
    (void)step;
    collect();
    look_around();
}

/* What the host says it is, and what it lets this mod do. */
static void report(void)
{
    static const char *const names[] = {"camera", "pointer", "look", "music", "mix", "shadows",
                                        "input_contexts", "bindings", "rumble", "audio_outputs", "language"};
    FoundryHostInfo info;
    FoundryModLimits limits;
    FoundryBool yes;
    char line[160];
    uint32_t i, granted = 0;

    memset(&info, 0, sizeof info);
    info.size = (uint32_t)sizeof info;
    if (api->host_info(&info) == FOUNDRY_OK) {
        (void)snprintf(line, sizeof line, "scout: Foundry %u.%u.%u, renderer %u, %s window", info.foundry_major,
                       info.foundry_minor, info.foundry_patch, info.renderer, info.has_window ? "a" : "no");
        say(line);
    }
    for (i = 0; i < 11u; ++i) {
        yes = FOUNDRY_FALSE;
        if (api->mod_granted(self_mod, (FoundryGrant)(i + 1u), &yes) != FOUNDRY_OK || !yes) continue;
        ++granted;
        (void)snprintf(line, sizeof line, "scout: may use %s", names[i]);
        say(line);
    }
    if (granted == 0) say("scout: was granted nothing, which is what a host does by default");

    memset(&limits, 0, sizeof limits);
    limits.size = (uint32_t)sizeof limits;
    if (api->mod_limits(self_mod, &limits) == FOUNDRY_OK) {
        (void)snprintf(line, sizeof line, "scout: %llu of %llu jobs, %llu of %llu instances",
                       (unsigned long long)limits.jobs.used, (unsigned long long)limits.jobs.limit,
                       (unsigned long long)limits.instances.used, (unsigned long long)limits.instances.limit);
        say(line);
    }
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    const uint32_t upto = 1000000u;
    FoundryJobDesc job;
    FoundrySystemDesc system;
    FoundryResult result;

    self_mod = self;
    turned = 0;
    sum.bits = 0;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;

    memset(&job, 0, sizeof job);
    job.size = (uint32_t)sizeof job;
    job.run = add_up;
    job.input = &upto; /* copied before job_start returns */
    job.input_size = sizeof upto;
    job.output_size = sizeof(uint64_t);
    job.after_ticks = 30; /* for the simulation: seen on the 30th tick from now, on every machine */
    result = api->job_start(self, &job, &sum);
    if (result != FOUNDRY_OK) say("scout: no job; this host has none to lend, or the limit is reached");
    report();

    have_camera = api->mod_hold_acquire(self, FOUNDRY_GRANT_CAMERA) == FOUNDRY_OK;
    if (!have_camera) say("scout: the camera stays the game's");

    memset(&system, 0, sizeof system);
    system.name = str("scout:systems.update");
    system.id = foundry_content_id("scout:systems.update", system.name.len);
    system.update = update;
    return api->world_register_system(self, &system);
}
```

Compile the package and the library as [`3d.md`](3d.md) §1 and §2 do, with `scout` for `beacon`, and run it as
its §3 does. `<math.h>` needs `-lm` on Linux.

In the 3D sandbox the person who starts it grants things, one mod at a time, and may lower a mod's limits:

```sh
FOUNDRY_SANDBOX3D_GRANTS=scout:content=camera+look \
FOUNDRY_SANDBOX3D_LIMITS=scout:content=jobs:1 \
FOUNDRY_SANDBOX3D_PACKAGES=scout:content FOUNDRY_SANDBOX3D_NATIVE=scout:content ./bin/sandbox3d
```

`all` grants everything, commas separate mods, and the names are the ones in the tables below. A list it cannot read is
refused whole: nothing is granted, and the limits are the defaults. Another game decides for itself how it asks.

## Grants

| Grant | Allows | Held |
| --- | --- | --- |
| `FOUNDRY_GRANT_CAMERA` | `render3d_camera_set` | yes |
| `FOUNDRY_GRANT_POINTER` | `pointer_capture_set` | yes |
| `FOUNDRY_GRANT_LOOK` | `frame_environment_set`, `frame_tone_set` | yes |
| `FOUNDRY_GRANT_MUSIC` | the `music_` calls ([`sound.md`](sound.md)) | yes |
| `FOUNDRY_GRANT_MIX` | the listener, bus gains and effects ([`sound.md`](sound.md)) | yes |
| `FOUNDRY_GRANT_SHADOWS` | lights that cast ([`3d.md`](3d.md) §7) | no |
| `FOUNDRY_GRANT_INPUT_CONTEXTS` | switching another package's context ([`input.md`](input.md) §5) | no |
| `FOUNDRY_GRANT_BINDINGS` | changing the player's bindings ([`input.md`](input.md) §5) | no |
| `FOUNDRY_GRANT_RUMBLE` | `input_rumble` | no |
| `FOUNDRY_GRANT_AUDIO_OUTPUTS` | the `audio_output_` calls | no |
| `FOUNDRY_GRANT_LANGUAGE` | `locale_choose` ([`interface.md`](interface.md)) | no |

**Write the mod so that a refusal is ordinary.** Ask with `mod_granted`, or just call and read the answer.
Do not return an error from `foundry_mod_init` because a grant is missing, unless there is nothing left for
your mod to do: then the player loses all of it.

**A hold can be refused though it was granted,** because another mod has it. Try again later, not every tick.
Whatever you had set ends with the hold, whether you gave it back, the host took it back, or your mod stopped.

## Limits

`mod_limits` answers each limit with what you use of it now. The defaults, which a host may change:

| What | Default |
| --- | --- |
| instances; lights; of those, casting | 512; 4; 2 |
| bodies; characters | 128; 8 |
| runtime geometry; meshes; textures; materials | 32 MiB; 64; 32; 64 |
| particles; emitters | 8,192; 32 |
| navigation meshes; crowds; agents | 2; 2; 32 |
| animated instances; voices; screens | 16; 16; 8 |
| jobs; their input and output together | 4; 16 MiB |

What you made with v1 to v9 calls counts too, but those calls never refuse because of these limits.

Staying inside the limits does not make a mod fast. The profiler names each mod's time, and the player can see it.

## Jobs

`job_start` copies your input, runs your function on another thread and keeps its output for you.

**Choose `after_ticks` by who needs the result.**

* `0` is for the screen or the speakers. It is there when it is done. Polling it from a system is
  `FOUNDRY_ERR_REFUSED`, because when that is differs from one machine to another.
* `N` is for the simulation. It stays pending until the Nth tick from now, even if it was done long before,
  so two machines see it on the same tick. If it is late, the game waits for it, and the log names your mod.
  Ask far enough ahead.

**Inside the job there is no table.** Every call answers `FOUNDRY_ERR_UNAVAILABLE`, except `result_name`. Put
all it needs in the input, and touch none of your globals. It must return: nothing can stop it.

**Release every job.** One counts against your limit until you do. Releasing one that is still running
abandons it.

`asset_acquire_start`, `_poll` and `_release` load an asset the same way, with the same `after_ticks`. The first
poll that succeeds gives you one reference, which you end with `asset_release`.

**A save holds no job.** After a load, start again what your restored state still needs.

## What a mod learns about its host

`host_info` says which application this is and its version, Foundry's version, the kind of operating system and
of renderer, and whether there is a window. `render3d_stats` says what the last frame drew, in counts.

Ask `get_api` which calls exist, and never work it out from a version number.

Paths, the player's name, device names and the list of languages the system prefers are not published. The
names of audio outputs need a grant, since they often hold a person's name.

## The same in Lua

Read [`script-mods.md`](script-mods.md) first. **The five rules hold for scripts, and a host does not ask which kind of mod
is calling.** `size` is filled in for you.

```sh
cp -R package lua
```

`lua/mod.fdt`:

```fdt
foundry:mod scout:content {
    name     "Scout"
    version  1
    license  "MIT"
    summary  "Says what it was allowed, and looks around the room if it may."
    requires [ { id sandbox3d:content } ]
    abi      { min 10 max 10 }
    script   { entry scout:scripts.main  binding 3 }
    wants    [ "camera" ]
}
```

A job is a module of its own, `lua/scripts/sum.lua`:

```lua
-- Runs on another thread, in a VM of its own: bytes in, bytes out, and no `foundry` at all.
return function(bytes)
    local total = 0
    for i = 1, string.unpack("<I4", bytes) do total = total + i end
    return string.pack("<I8", total)
end
```

`lua/scripts/main.lua`:

```lua
local turn_ticks = 360
local grants = {
    "camera", "pointer", "look", "music", "mix", "shadows", "input_contexts", "bindings", "rumble", "audio_outputs", "language",
}
local function say(text) foundry.log_write("info", "scout: " .. text) end

local function report()
    local host = foundry.host_info()
    if host then say("Foundry " .. host.foundry_major .. "." .. host.foundry_minor .. ", renderer " .. host.renderer) end
    local granted = {}
    for _, grant in ipairs(grants) do
        if foundry.mod_granted(grant) then granted[#granted + 1] = grant end
    end
    say(#granted > 0 and "may use " .. table.concat(granted, ", ") or "was granted nothing, as a host does by default")
    local jobs = foundry.mod_limits().jobs
    say(jobs.used .. " of " .. jobs.limit .. " jobs")
end

return {
    state_version = 1,
    init = function() return { turned = 0 } end,

    setup = function(state, own)
        if not state.sum then
            -- For the simulation: seen on the 30th tick from now, on every machine.
            own.job = foundry.job_start("scout:scripts.sum", string.pack("<I4", 1000000), 30)
        end
        report()
        own.camera = state.turned < turn_ticks and foundry.mod_hold_acquire("camera")
    end,

    update = function(state, step, own)
        if own.job then
            local status, answer = foundry.job_poll(own.job)
            if status ~= "pending" then
                if status == "succeeded" then
                    state.sum = string.unpack("<I8", answer)
                    say("the sum is " .. state.sum)
                else
                    say("no sum: " .. answer)
                end
                foundry.job_release(own.job)
                own.job = nil
            end
        end

        if not own.camera then return end
        local angle = state.turned * 2 * math.pi / turn_ticks
        local ok = foundry.render3d_camera_set({
            position = { x = 0, y = 1.6, z = 0 }, rotation = { x = 0, y = math.sin(angle / 2), z = 0, w = math.cos(angle / 2) },
            fov_y = 1, near = 0.05, far = 100, width = 0, height = 0,
        })
        state.turned = state.turned + 1
        if not ok or state.turned == turn_ticks then
            foundry.mod_hold_release("camera")
            own.camera = nil
            say(ok and "once around, and the camera is the game's again" or "the camera was taken back")
        end
    end,
}
```

**Jobs in Lua** follow the same rules, with these of their own:

* **16 MiB is room for three.** A Lua job counts its bytes, its text and the 4 MiB its VM may use, so the default limit on
  a mod's jobs is reached by the fourth, though four are allowed.
* **One let go before its tick keeps its place until that tick.** Otherwise the limit would depend on when a thread
  finished.
* **Frame jobs share the limit, and how many are running depends on the frame rate.** If you start jobs on both sides,
  leave room for the ticks'.
* **`after_ticks` 0 is for the frame side.** A tick that polls such a job is refused.
* **Starting one is not free.** The bytes are copied on the main thread. On an M5, 95 of 100 ticks that started one took at
  most 43 µs with a few bytes, 154 µs with 64 KiB and 1.7 ms with 1 MiB. Start a large one at a quiet moment.
* **What is in flight is not saved.** The example starts its job again in `setup` when `state.sum` is not there yet.

## What a player is asked: the belfry

`samples/belfry` asks its player, and is the reference for a game that does (`design/second3d.md` §9). It shows
one page for each package that wants something, **before any mod's code is opened**:

* **Whether its library may run,** for a native mod. A library that is not allowed is never opened: its
  content is loaded, and no call is made. A script is not asked about, since its VM holds it.
* **Each grant in `wants`,** by name. One you do not list is never asked about, and is always refused.
  Ask for as little as you can: each is a line somebody has to read.

The answers are kept in the player's profile, by package and version (ADR-0114). **A new version is asked
about again,** and so is a package that a save or a profile names and this player has never answered for. An
answer can be changed on the mods screen, and is in effect from the next start.

**A refusal is an ordinary answer, and there is no call to ask again.** `mod_granted` says what you have at
any time, a call that needed the grant is `FOUNDRY_ERR_REFUSED`, and in Lua it is `nil, "refused"`. Say once in the
log what you go without, and go on. Keep what a grant changes out of the simulation: a mod whose ticks
differ with the camera granted plays differently for two people with one save.

The belfry's limits are lower than a host's defaults: 64 instances, two lights of which one casts, 8 MiB of
geometry, 32 bodies, two screens, two jobs. While a menu is open it takes every hold back.

Your frame callback runs while the game is played, and not on the title, in a pause or at the end. The pointer is the
look's then, so a player goes through your panel's controls with Tab, Shift-Tab and Enter, or with the d-pad's
down, up and right.

### What the belfry publishes

Its components are its `belfry:` schemas, and any mod can read them: `belfry:keeper_state`, `belfry:weight_state`,
`belfry:rules_state` and the rest. **No mod can write another package's component,** so what the belfry lets be changed
is asked for. To move a weight that lies free, put a `belfry:weight_move` on an entity of yours:

```fdt
@schema weight_move {
    weight id              # the weight's record, such as belfry:weight.yard
    x f32  y f32  z f32    # where its foot goes
}
```

The belfry carries it out before the next tick and takes it off, whether or not it could: a weight in
the keeper's hands or on the hoist does not move, nor does one asked to go more than three metres in a tick. Read the
weight on the next tick to learn what came of it. In C, take each field's place from
`world_component_type_field_offset`; `samples/belfry/testdata/mods/gull` does it.

### Your saved component, when it comes back

* **A save holds your entities and your storage.** After a load both are as they were saved. A handle or an
  entity you kept in a static is not: find your entity again with a query each tick, as `gull` does.
* **Your mod is taken out, and the game saved without it.** Your *storage* is kept, and is there when the mod is
  back. Your *components* are not: a world has no type to hold them in. So keep on an entity what can be lost with
  it, make the entity again when a query finds none, and keep in storage what must not be lost.
* **A load may go back in time, and a new game may start over the same world.** Compare the game's own tick
  (`belfry:rules_state`'s `tick`) with the one you last saw, and begin again when it is lower.
* **A save is a file from anybody.** Check what you read back before you use it, as you would content.

## Verification record

On 2026-12-23 `scripts/m48/guides.py` wrote this page's files out, compiled the package with the installed `fpack`, and
compiled `scout.c` against the installed header as C99 and as C++17 for macOS, Windows and Linux.

The macOS library then ran in the 3D sandbox: headless with nothing granted, where `scout` said so, kept off the camera
and read its sum of 500000500000; and in a window on macOS/Metal with everything granted, where it also held the camera
for one turn and gave it back.

`samples/sandbox3d/testdata/mods/tinker` is the larger example: one mod that uses all eleven grants, says which calls
were refused, and goes without whatever is over its limits.

On 2026-12-24 `scripts/m49/guides.py` compiled the Lua `scout` and ran it in the engine's own test host, granted everything and then
nothing, reloaded, saved and loaded each time. Its sum was
500000500000 both times, and with the grant it turned the camera once around and gave it back. It also ran headless in the 3D sandbox that day, with the same sum and, with the grant, the same turn.

`samples/sandbox3d/testdata/mods/gardener` is the larger example in Lua, and has a button for each of the eleven grants it was given.
