/*
 * Sound, the mix and music from outside, in C (public-api-v10.md §9, M48 Step 9).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_sound.zig), which loads it once with the
 * grants and once without. Each export does one thing and answers what the table did.
 */
#include <stddef.h>
#include <stdint.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryMod me;
static FoundryVoice voice;

/* Starts the ping `ahead` frames from now, on a clock frame it says, and has it leave as it ends. */
FOUNDRY_EXPORT FoundryResult sound_client_schedule(uint32_t ahead, uint64_t *frame)
{
    const FoundryContentId ping = foundry_content_id("t:sound.ping", 12);
    FoundryAudioClock clock;
    FoundrySoundInfo info;
    FoundryPlayDesc play = foundry_play(ping);
    FoundryFadeDesc fade;
    FoundryResult result;

    clock.size = (uint32_t)sizeof clock;
    result = api->audio_clock(&clock);
    if (result != FOUNDRY_OK) return result;
    info.size = (uint32_t)sizeof info;
    result = api->audio_sound_info(ping, &info);
    if (result != FOUNDRY_OK) return result;
    play.start_at = clock.frame + ahead;
    result = api->audio_play_ex(me, &play, &voice);
    if (result != FOUNDRY_OK) return result;
    *frame = play.start_at;

    fade.size = (uint32_t)sizeof fade;
    fade.what = FOUNDRY_FADE_ENVELOPE;
    fade.at = play.start_at + info.frames / 2u;
    fade.frames = (uint32_t)(info.frames / 4u);
    fade.to = 0.0f;
    fade.curve = FOUNDRY_FADE_EQUAL_POWER;
    fade.stop = 1;
    fade.reserved[0] = fade.reserved[1] = fade.reserved[2] = 0u;
    return api->audio_voice_fade(voice, &fade);
}

/* The frame it began on. FOUNDRY_ERR_INVALID_HANDLE once it has gone. */
FOUNDRY_EXPORT FoundryResult sound_client_began(uint64_t *frame)
{
    FoundryVoiceState state;
    FoundryResult result;
    state.size = (uint32_t)sizeof state;
    result = api->audio_voice_state(voice, &state);
    if (result == FOUNDRY_OK) *frame = state.started ? state.started_at : 0u;
    return result;
}

/* A hum three metres to the right, behind something, and then to the left in the open. */
FOUNDRY_EXPORT FoundryResult sound_client_place(void)
{
    FoundryPlayDesc play = foundry_play(foundry_content_id("t:sound.hum", 11));
    FoundryVec3 left = {-3.0f, 0.0f, 0.0f};
    FoundryResult result;
    play.looping = 1;
    play.spatial = 1;
    play.position.x = 3.0f;
    play.occlusion = 1.0f;
    result = api->audio_play_ex(me, &play, &voice);
    if (result != FOUNDRY_OK) return result;
    result = api->audio_voice_set_position(voice, &left);
    if (result != FOUNDRY_OK) return result;
    return api->audio_voice_set_occlusion(voice, 0.0f);
}

/* Half the world's bus, through its quiet effect, heard from behind. */
FOUNDRY_EXPORT FoundryResult sound_client_mix(void)
{
    const FoundryContentId world = foundry_content_id("t:bus.world", 11);
    const FoundryVec3 origin = {0.0f, 0.0f, 0.0f};
    const FoundryVec3 behind = {0.0f, 0.0f, 1.0f};
    const FoundryVec3 up = {0.0f, 1.0f, 0.0f};
    FoundryListener ears;
    FoundryResult result;
    /* Refused without the grant, and then so is what needed the hold. */
    (void)api->mod_hold_acquire(me, FOUNDRY_GRANT_MIX);
    ears.size = (uint32_t)sizeof ears;
    ears.position = origin;
    ears.forward = behind;
    ears.up = up;
    result = api->audio_listener_set(me, &ears);
    if (result != FOUNDRY_OK) return result;
    result = api->audio_bus_set_gain(me, world, 0.5f, 0u);
    if (result != FOUNDRY_OK) return result;
    return api->audio_effect_set(me, world, 0u, foundry_content_id("t:fx.quiet", 10), 0u);
}

FOUNDRY_EXPORT FoundryResult sound_client_conduct(FoundryContentId *playing)
{
    FoundryResult result;
    (void)api->mod_hold_acquire(me, FOUNDRY_GRANT_MUSIC);
    result = api->music_play(me, foundry_content_id("t:music.b", 9));
    if (result != FOUNDRY_OK) return result;
    result = api->music_stinger(me, foundry_content_id("t:music.s", 9));
    if (result != FOUNDRY_OK) return result;
    result = api->music_set_gain(me, 0.5f, 0.0f);
    if (result != FOUNDRY_OK) return result;
    return api->music_current(me, playing);
}

FOUNDRY_EXPORT FoundryResult sound_client_hush(void)
{
    return api->music_stop(me, 0.0f);
}

FOUNDRY_EXPORT FoundryResult sound_client_release(FoundryGrant grant)
{
    return api->mod_hold_release(me, grant);
}

FOUNDRY_EXPORT uint32_t sound_client_voices(void)
{
    FoundryAudioReport report;
    report.size = (uint32_t)sizeof report;
    return api->audio_report(&report) == FOUNDRY_OK ? report.voices : UINT32_MAX;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    me = self;
    return FOUNDRY_OK;
}
