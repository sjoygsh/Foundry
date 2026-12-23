/*
 * A mod's hands on the controls from outside, in C (public-api-v10.md §11, M48 Step 11).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_controls.zig), which loads it once with the
 * grants and once without. Each export does one thing and answers what the table did.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryMod me;

static FoundryStr text(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = (uint64_t)strlen(s);
    return out;
}

static FoundryContentId id(const char *s)
{
    return foundry_content_id(s, strlen(s));
}

/* Its own context, and then the game's. */
FOUNDRY_EXPORT FoundryResult controls_client_own(FoundryBool on)
{
    return api->input_context_set(me, id("a:context.spells"), on);
}

FOUNDRY_EXPORT FoundryResult controls_client_games(FoundryBool on)
{
    return api->input_context_set(me, id("g:context.walk"), on);
}

/* Adds K to whatever jumps now. */
FOUNDRY_EXPORT FoundryResult controls_client_rebind(int32_t *saved)
{
    const FoundryContentId jump = id("g:action.jump");
    FoundryBinding bindings[8];
    uint8_t names[8][32];
    FoundryBindingChange change;
    FoundryResult result;
    uint32_t count = 0u;
    uint32_t i;

    result = api->input_action_binding_count(jump, &count);
    if (result != FOUNDRY_OK) return result;
    if (count > 7u) return FOUNDRY_ERR_LIMIT;
    for (i = 0u; i < count; ++i) {
        result = api->input_action_binding(jump, i, &bindings[i]);
        if (result != FOUNDRY_OK) return result;
        if (bindings[i].source.len > sizeof names[i]) return FOUNDRY_ERR_LIMIT;
        /* A name is borrowed until the next is asked for. */
        memcpy(names[i], bindings[i].source.ptr, (size_t)bindings[i].source.len);
        bindings[i].source.ptr = names[i];
    }
    bindings[count] = foundry_binding(text("key.k"));
    change.size = (uint32_t)sizeof change;
    result = api->input_binding_set(me, jump, bindings, count + 1u, &change);
    if (result == FOUNDRY_OK) *saved = change.saved;
    return result;
}

FOUNDRY_EXPORT FoundryResult controls_client_reset(void)
{
    return api->input_binding_clear(me, id("g:action.jump"), NULL);
}

FOUNDRY_EXPORT FoundryResult controls_client_buzz(void)
{
    return api->input_rumble(me, 0u, 0.25f, 1.0f, 2000u);
}

/* Moves the sound to the output of that name. */
FOUNDRY_EXPORT FoundryResult controls_client_listen(const char *wanted)
{
    const FoundryStr want = text(wanted);
    FoundryStr name;
    FoundryResult result;
    uint32_t count = 0u;
    uint32_t chosen = 0u;
    uint32_t i;

    result = api->audio_output_count(me, &count, &chosen);
    if (result != FOUNDRY_OK) return result;
    if (chosen != FOUNDRY_AUDIO_OUTPUT_DEFAULT) return FOUNDRY_ERR_INTERNAL;
    for (i = 0u; i < count; ++i) {
        result = api->audio_output_name(me, i, &name);
        if (result != FOUNDRY_OK) return result;
        if (name.len == want.len && memcmp(name.ptr, want.ptr, (size_t)want.len) == 0) return api->audio_output_choose(me, i);
    }
    return FOUNDRY_ERR_NOT_FOUND;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    me = self;
    return FOUNDRY_OK;
}
