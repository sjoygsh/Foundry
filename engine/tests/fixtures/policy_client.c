/*
 * Grants, limits, holds and the host from outside, in C (public-api-v10.md §3, M48 Step 1).
 *
 * A C99 consumer of foundry.h alone, loaded as a native mod and handed FoundryApi_v10. Its host
 * (engine/tests/abi_policy.zig) grants it the camera, music and rumble, and a limit of three
 * instances. Init calls every policy and host entry and every refusal a mod can reach;
 * FOUNDRY_OK means every check passed, and anything else names the first that did not in the
 * host's log. It returns still holding the camera and never gives it back, because a mod's
 * holds have to end with it whether or not it remembers.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;

static FoundryStr text(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = (uint64_t)strlen(s);
    return out;
}

#define CHECK(cond)                                                                       \
    do {                                                                                  \
        if (!(cond)) {                                                                    \
            (void)api->log_write(self, FOUNDRY_LOG_WARN,                                  \
                                 text("policy_client: check failed: " #cond));            \
            return FOUNDRY_ERR_INTERNAL;                                                  \
        }                                                                                 \
    } while (0)

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryMod nobody;
    FoundryMod stranger;
    FoundryBool granted = 7;
    FoundryModLimits limits;
    FoundryHostInfo info;
    FoundryRender3DStats stats;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    if (api->version != 10u || api->size != sizeof(FoundryApi_v10)) return FOUNDRY_ERR_UNSUPPORTED;
    memset(&nobody, 0, sizeof nobody);
    stranger.bits = self.bits ^ (UINT64_C(1) << 40);

    /* What it was granted, and what it was not. */
    CHECK(api->mod_granted(self, FOUNDRY_GRANT_CAMERA, &granted) == FOUNDRY_OK && granted == 1);
    CHECK(api->mod_granted(self, FOUNDRY_GRANT_RUMBLE, &granted) == FOUNDRY_OK && granted == 1);
    CHECK(api->mod_granted(self, FOUNDRY_GRANT_POINTER, &granted) == FOUNDRY_OK && granted == 0);
    CHECK(api->mod_granted(self, FOUNDRY_GRANT_LANGUAGE, &granted) == FOUNDRY_OK && granted == 0);
    granted = 7;
    CHECK(api->mod_granted(self, 0u, &granted) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_granted(self, 12u, &granted) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_granted(self, FOUNDRY_GRANT_CAMERA, NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_granted(stranger, FOUNDRY_GRANT_CAMERA, &granted) == FOUNDRY_ERR_INVALID_HANDLE);
    /* A running mod is never the application's client. */
    CHECK(api->mod_granted(nobody, FOUNDRY_GRANT_CAMERA, &granted) == FOUNDRY_ERR_REFUSED);
    CHECK(granted == 7);

    /* Its limits, by a struct that says its size. */
    memset(&limits, 0, sizeof limits);
    CHECK(api->mod_limits(self, &limits) == FOUNDRY_ERR_INVALID_ARGUMENT);
    limits.size = (uint32_t)sizeof limits - 1u;
    CHECK(api->mod_limits(self, &limits) == FOUNDRY_ERR_INVALID_ARGUMENT);
    limits.size = (uint32_t)sizeof limits;
    CHECK(api->mod_limits(self, NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_limits(nobody, &limits) == FOUNDRY_ERR_REFUSED);
    CHECK(api->mod_limits(self, &limits) == FOUNDRY_OK);
    CHECK(limits.size == sizeof limits);
    CHECK(limits.instances.limit == 3u && limits.instances.used == 0u);
    CHECK(limits.bodies.limit == 2u && limits.jobs.limit == 4u);

    /* Holds. */
    CHECK(api->mod_hold_release(self, FOUNDRY_GRANT_CAMERA) == FOUNDRY_ERR_NOT_FOUND);
    CHECK(api->mod_hold_acquire(self, FOUNDRY_GRANT_POINTER) == FOUNDRY_ERR_REFUSED);
    CHECK(api->mod_hold_acquire(self, FOUNDRY_GRANT_RUMBLE) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_hold_acquire(self, 0u) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_hold_acquire(nobody, FOUNDRY_GRANT_CAMERA) == FOUNDRY_ERR_REFUSED);
    CHECK(api->mod_hold_acquire(stranger, FOUNDRY_GRANT_CAMERA) == FOUNDRY_ERR_INVALID_HANDLE);
    CHECK(api->mod_hold_acquire(self, FOUNDRY_GRANT_CAMERA) == FOUNDRY_OK);
    CHECK(api->mod_hold_acquire(self, FOUNDRY_GRANT_CAMERA) == FOUNDRY_OK);
    CHECK(api->mod_hold_release(self, FOUNDRY_GRANT_CAMERA) == FOUNDRY_OK);
    CHECK(api->mod_hold_release(self, FOUNDRY_GRANT_RUMBLE) == FOUNDRY_ERR_INVALID_ARGUMENT);

    /* The host: which game, never whose machine. */
    memset(&info, 0, sizeof info);
    CHECK(api->host_info(NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->host_info(&info) == FOUNDRY_ERR_INVALID_ARGUMENT);
    info.size = (uint32_t)sizeof info;
    CHECK(api->host_info(&info) == FOUNDRY_OK);
    CHECK(info.application.hash == foundry_content_id("demo:game", 9).hash);
    CHECK(info.application_version == 4u && info.renderer == FOUNDRY_RENDERER_METAL);
    CHECK(info.has_window == 1);

    memset(&stats, 0, sizeof stats);
    CHECK(api->render3d_stats(NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->render3d_stats(&stats) == FOUNDRY_ERR_INVALID_ARGUMENT);
    stats.size = (uint32_t)sizeof stats;
    CHECK(api->render3d_stats(&stats) == FOUNDRY_OK);

    return api->mod_hold_acquire(self, FOUNDRY_GRANT_CAMERA);
}
