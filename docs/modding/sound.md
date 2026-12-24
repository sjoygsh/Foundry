# Sound and music mods

**Status:** works as of M48 Step 13, through `FoundryApi_v10`, on a host that lends its mixer. A content mod can
replace sounds, playlists, buses and effects with no code ([`content-mods.md`](content-mods.md) §8). This page is
about the native calls: starting a sound on an exact frame, placing it in the world, fading it, and taking over
the music and the mix for a while.

Read [`native-mods.md`](native-mods.md) and [`policy.md`](policy.md) first. The header is the contract; the
design is [`design/public-api-v10.md`](../design/public-api-v10.md) §9.

**Which hosts:** a host has to lend `mixer`, and `music` for the music calls. The 3D sandbox does. It has no music of
its own, so there a mod's is all there is. Without a mixer every call here answers `FOUNDRY_ERR_UNAVAILABLE`, and this
mod says so and does nothing else.

## What you build

One package, `chime`: a hum that goes around the room, a click on every beat, and a tune of its own for ten
seconds if the host lets it have the music.

```
chime/
  package/
    mod.fdt
    chime.fdt
    sounds/
      hum.wav
      click.wav
      tune.ogg
  chime.c
  install/               # written by the commands below
```

Any 16-bit WAV or Ogg Vorbis file will do. This guide borrows three from the checkout:

```sh
mkdir -p chime/package/sounds && cd chime
cp /absolute/path/to/Foundry/samples/room/content/sounds/hum.wav package/sounds/hum.wav
cp /absolute/path/to/Foundry/samples/court/content/sounds/click.wav package/sounds/click.wav
cp /absolute/path/to/Foundry/samples/court/content/music/tracks/chase.ogg package/sounds/tune.ogg
```

`package/mod.fdt`:

```fdt
foundry:mod chime:content {
    name     "Chime"
    version  1
    license  "MIT"
    summary  "A hum that goes around, a click on the beat, and a tune if it may."
    requires [ { id foundry:core } ]
    native   "chime"
    abi      { min 10 max 10 }
    wants    [ "music" ]
}
```

`package/chime.fdt`:

```fdt
# How the hum fades with distance, in metres, and how it sounds from behind something.
foundry:audio_attenuation chime:attenuation.hum {
    min_distance 1  max_distance 12  occluded_gain 0.4  occluded_cutoff 900
}
foundry:sound chime:sounds.hum { source "sounds/hum.wav" attenuation chime:attenuation.hum }
foundry:sound chime:sounds.click { source "sounds/click.wav" }

# Music is streamed: decoded as it plays.
foundry:sound chime:sounds.tune { source "sounds/tune.ogg" stream true priority 255 }
foundry:music_playlist chime:music.tune { tracks [ chime:sounds.tune ] crossfade 1 }
```

`chime.c`:

```c
#include <foundry.h>
#include <math.h>
#include <string.h>

#define BEATS_PER_SECOND 2u
#define TUNE_TICKS 600u

static const FoundryApi_v10 *api;
static FoundryMod self_mod;
static FoundryVoice hum;
static FoundryBool have_music;
static uint64_t next_beat, last_tick;

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundryStr str(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = strlen(s);
    return out;
}
static void say(const char *text) { (void)api->log_write(self_mod, FOUNDRY_LOG_INFO, str(text)); }

/* Three metres out, once around every eight seconds. */
static FoundryVec3 around(uint64_t tick)
{
    const float angle = (float)(tick % 480u) * (6.2831853f / 480.0f);
    FoundryVec3 at;
    at.x = 3.0f * cosf(angle);
    at.y = 1.0f;
    at.z = 3.0f * sinf(angle);
    return at;
}

/* A system may start a sound and move one. It may not ask how one is doing. */
static void update(void *ctx, const FoundryStep *step)
{
    FoundryVec3 at = around(step->tick);
    (void)ctx;
    (void)api->audio_voice_set_position(hum, &at);
    if (last_tick == 0) last_tick = step->tick + TUNE_TICKS;
    if (have_music && step->tick >= last_tick) {
        /* The game's own music comes back where it would have been by now. */
        (void)api->mod_hold_release(self_mod, FOUNDRY_GRANT_MUSIC);
        have_music = FOUNDRY_FALSE;
        say("chime: the music is the game's again");
    }
}

/* The audio clock belongs to the frame, where nothing is simulated. */
static void beat(void *ctx, const FoundryFrame *frame)
{
    FoundryAudioClock clock;
    FoundryPlayDesc click;
    FoundryVoice voice;
    (void)ctx;
    (void)frame;
    memset(&clock, 0, sizeof clock);
    clock.size = (uint32_t)sizeof clock;
    if (api->audio_clock(&clock) != FOUNDRY_OK) return;
    /* Keep a tenth of a second of clicks asked for, so a slow frame cannot make one late. */
    if (next_beat < clock.frame) next_beat = clock.frame + clock.rate / 10u;
    while (next_beat < clock.frame + clock.rate / 10u + clock.rate / BEATS_PER_SECOND) {
        click = foundry_play(id("chime:sounds.click"));
        click.start_at = next_beat;
        click.gain = 0.5f;
        if (api->audio_play_ex(self_mod, &click, &voice) != FOUNDRY_OK) return;
        next_beat += clock.rate / BEATS_PER_SECOND;
    }
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryPlayDesc play;
    FoundryFadeDesc fade;
    FoundryFrameCallbackDesc turn;
    FoundrySystemDesc system;
    FoundryResult result;

    self_mod = self;
    next_beat = last_tick = 0;
    have_music = FOUNDRY_FALSE;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;

    /* Placed in the world, silent, then up over a second. */
    play = foundry_play(id("chime:sounds.hum"));
    play.looping = FOUNDRY_TRUE;
    play.spatial = FOUNDRY_TRUE;
    play.position = around(0);
    play.envelope = 0.0f;
    result = api->audio_play_ex(self, &play, &hum);
    if (result == FOUNDRY_ERR_UNAVAILABLE) {
        say("chime: this host lends no sound");
        return FOUNDRY_OK;
    }
    if (result != FOUNDRY_OK) return result;
    memset(&fade, 0, sizeof fade);
    fade.size = (uint32_t)sizeof fade;
    fade.what = FOUNDRY_FADE_ENVELOPE;
    fade.to = 1.0f;
    fade.frames = 48000u; /* a second, at 48,000 frames a second */
    result = api->audio_voice_fade(hum, &fade);
    if (result != FOUNDRY_OK) return result;

    have_music = api->mod_hold_acquire(self, FOUNDRY_GRANT_MUSIC) == FOUNDRY_OK;
    if (have_music && api->music_play(self, id("chime:music.tune")) == FOUNDRY_OK) say("chime: the music is mine for ten seconds");
    else say("chime: the music stays the game's");

    memset(&turn, 0, sizeof turn);
    turn.size = (uint32_t)sizeof turn;
    turn.run = beat;
    if (api->frame_callback_register(self, &turn) != FOUNDRY_OK) say("chime: no turn in the frame, so no beat");

    memset(&system, 0, sizeof system);
    system.name = str("chime:systems.update");
    system.id = id("chime:systems.update");
    system.update = update;
    return api->world_register_system(self, &system);
}
```

Compile the package and the library as [`3d.md`](3d.md) §1 and §2 do, with `chime` for `beacon`. This package needs
only `core.fpk` as a dependency. The sounds are files the package names, and `fpack` does not copy them, so put them
beside the library:

```sh
cp -R package/sounds install/chime/
```

Without them `foundry_mod_init` answers `FOUNDRY_ERR_NOT_FOUND`, and the mod is not loaded.

There is no `foundry_mod_shutdown`. The host stops your sounds and ends your holds when your mod stops.

## Two clocks

**A tick is not a moment in the sound.** The audio device has its own clock, counted in frames, and
`audio_clock` reads it. Everything that depends on it is `FOUNDRY_ERR_REFUSED` in a system: `audio_clock`,
`audio_sound_info`, `audio_report`, `audio_voice_state` and `music_current`. Two machines running one simulation
would get different answers.

So there are two ways to work:

* **Something happened in the game:** play a sound from the system it happened in, with `start_at` 0.
* **Something is on a beat:** read the clock in a frame callback, and ask for the sound a little ahead with
  `start_at`. It begins on exactly that frame. One asked for too late starts at once and is counted in
  `audio_report`.

A streamed sound needs a moment to start decoding. Ask for it a second ahead to have it on its frame.

## One sound

`foundry_play(sound)` fills a description that plays the sound as its record says. Change what you need:

* **`gain`, `pan`, `pitch`, `looping`, `priority`.** When every voice is taken, the lowest priority gives way.
* **`spatial` with `position`,** in metres in the world. Move it with `audio_voice_set_position`. `occlusion`, 0
  to 1, says how much stands in between: Foundry does not work that out, so cast a ray and say.
* **`envelope`** is for coming and going, and `gain` for how loud it is meant to be. `audio_voice_fade` moves
  either, and can end the voice with it (`stop`).

A sound ends by itself. A voice that has ended answers `FOUNDRY_ERR_INVALID_HANDLE`, which is not a fault. Let no
rule of your simulation depend on it.

## The mix and the music

Both are everybody's. Each needs its grant and its hold ([`policy.md`](policy.md)).

* **The mix** (`FOUNDRY_GRANT_MIX`): `audio_listener_set` says who hears, `audio_bus_set_gain` puts a factor on a
  bus, and `audio_effect_set` gives an effect in a bus's slot the values of another record of the same kind. Your
  factor stands beside the player's own volume and never replaces it.
* **The music** (`FOUNDRY_GRANT_MUSIC`): `music_play` crossfades to a playlist, on the next bar when it has a tempo.
  `music_stinger` plays over it, `music_set_gain` turns it down, and `music_stop` is silence. The game's own
  requests are remembered meanwhile, so what it wanted last is what plays when you let go.

The buses are the game's. A sound on a bus the game's mix does not have is heard on the root, and counted.

## The same in Lua

Read [`script-mods.md`](script-mods.md) first. The content does not change:

```sh
cp -R package lua
```

`lua/mod.fdt`:

```fdt
foundry:mod chime:content {
    name     "Chime"
    version  1
    license  "MIT"
    summary  "A hum that goes around, a click on the beat, and a tune if it may."
    requires [ { id foundry:core } ]
    abi      { min 10 max 10 }
    script   { entry chime:scripts.main  binding 3 }
    wants    [ "music" ]
}
```

`lua/scripts/main.lua`:

```lua
local beats_per_second = 2
local function say(text) foundry.log_write("info", "chime: " .. text) end

-- Three metres out, once around every eight seconds.
local function around(tick)
    local angle = tick % 480 * 2 * math.pi / 480
    return { x = 3 * math.cos(angle), y = 1, z = 3 * math.sin(angle) }
end

return {
    state_version = 1,
    init = function() return { tune_ticks = 600 } end,

    setup = function(state, own)
        -- Placed in the world, silent, then up over a second.
        local hum, why = foundry.audio_play_ex({
            sound = "chime:sounds.hum", looping = true, spatial = true, position = around(0), envelope = 0,
        })
        if not hum then say("no sound here: " .. why) return end
        foundry.audio_voice_fade(hum, { what = "envelope", to = 1, frames = 48000 })
        own.hum = hum
        if state.tune_ticks > 0 and foundry.mod_hold_acquire("music") then
            own.music = true
            foundry.music_play("chime:music.tune")
            say("the music is mine for a while")
        end
    end,

    update = function(state, step, own)
        if own.hum then foundry.audio_voice_set_position(own.hum, around(step.tick)) end
        if own.music then
            state.tune_ticks = state.tune_ticks - 1
            if state.tune_ticks == 0 then
                foundry.mod_hold_release("music")
                own.music = nil
                say("the music is the game's again")
            end
        end
    end,

    -- The audio clock belongs to the frame. A tenth of a second of clicks is always asked for.
    frame = function(state, frame, own, view)
        local clock = foundry.audio_clock()
        if not clock then return end
        local ahead, beat = clock.rate // 10, clock.rate // beats_per_second
        if not view.next or view.next < clock.frame then view.next = clock.frame + ahead end
        while view.next < clock.frame + ahead + beat do
            if not foundry.audio_play_ex({ sound = "chime:sounds.click", start_at = view.next, gain = 0.5 }) then return end
            view.next = view.next + beat
        end
    end,
}
```

* A voice that has ended answers `nil, "stale_handle"`. That is ordinary, and does not stop the script.
* `state.tune_ticks` is saved, and the hold and the voice are not. So a game loaded half way through the tune plays the
  other half.
* When the script stops, its voices stop, its hold ends and whatever it did to the mix goes back.

## Verification record

On 2026-12-23 `scripts/m48/guides.py` wrote this page's files out, compiled the package with the installed `fpack`, and
compiled `chime.c` against the installed header as C99 and as C++17 for macOS, Windows and Linux.

The macOS library then ran for 700 ticks in the engine's own test host, on the null platform's stepped audio, with these
three sound files. It held the music for 600 ticks with its own playlist playing, let go, and left nothing behind when it
was stopped. In the 3D sandbox, in a window on macOS/Metal with everything granted, it had the music for its ten seconds
and gave it back. Nobody has listened for the hum's place or the beat yet.

On 2026-12-24 `scripts/m49/guides.py` compiled the Lua `chime` and ran it in the engine's own test host, granted everything and then
nothing, reloaded, saved and loaded each time. With the grant it
held the music. Nobody has listened to it. It also ran headless in the 3D sandbox that day, where it had the music with the grant and gave it back.
