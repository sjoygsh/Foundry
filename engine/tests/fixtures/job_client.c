/*
 * Jobs and asynchronous acquisition from outside, in C (public-api-v10.md §4, M48 Step 2).
 *
 * A C99 consumer of foundry.h alone, on its host's real background pool
 * (engine/tests/abi_policy.zig). Init calls each entry and the refusals a mod can reach from
 * there, starts a job for the next tick, and leaves a slow one running: FOUNDRY_OK means every
 * check passed. Its system reads the tick's result, and its shutdown writes down whether the
 * slow job had finished by then.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

typedef struct Range {
    uint32_t first;
    uint32_t count;
} Range;

static const FoundryApi_v10 *api;
static FoundryJob squares;
static volatile uint32_t slow_done;

/* Read by the test: ticks the system ran, the tick that saw the result, what it saw, and
 * whether the slow job was done when shutdown ran. */
FOUNDRY_EXPORT uint32_t job_client_report[4];

#define CHECK(cond)                                                                       \
    do {                                                                                  \
        if (!(cond)) {                                                                    \
            FoundryStr said;                                                              \
            said.ptr = (const uint8_t *)("job_client: check failed: " #cond);             \
            said.len = sizeof("job_client: check failed: " #cond) - 1u;                   \
            (void)api->log_write(self, FOUNDRY_LOG_WARN, said);                           \
            return FOUNDRY_ERR_INTERNAL;                                                  \
        }                                                                                 \
    } while (0)

/* Sums the squares in a range, and checks that it has no table on the way. */
static FoundryResult sum_squares(const void *input, uint64_t input_size, void *output, uint64_t output_size)
{
    const Range *range = (const Range *)input;
    uint64_t *sum = (uint64_t *)output;
    FoundryModLimits limits;
    FoundryMod nobody;
    uint32_t i;
    if (input_size != sizeof *range || output_size != sizeof *sum || *sum != 0u) return FOUNDRY_ERR_INVALID_ARGUMENT;
    memset(&nobody, 0, sizeof nobody);
    memset(&limits, 0, sizeof limits);
    limits.size = (uint32_t)sizeof limits;
    if (api->mod_limits(nobody, &limits) != FOUNDRY_ERR_UNAVAILABLE) return FOUNDRY_ERR_REFUSED;
    for (i = 0; i < range->count; i++) *sum += (uint64_t)(range->first + i) * (range->first + i);
    return FOUNDRY_OK;
}

static FoundryResult slow(const void *input, uint64_t input_size, void *output, uint64_t output_size)
{
    volatile uint32_t spin;
    (void)input_size;
    (void)output_size;
    if (input != NULL || output != NULL) return FOUNDRY_ERR_INVALID_ARGUMENT;
    for (spin = 0; spin < 30000000u; spin++) { }
    slow_done = 1;
    return FOUNDRY_OK;
}

static void on_step(void *ctx, const FoundryStep *step)
{
    FoundryJobStatus status;
    (void)ctx;
    (void)step;
    job_client_report[0]++;
    if (job_client_report[1] != 0u) return;
    memset(&status, 0, sizeof status);
    status.size = (uint32_t)sizeof status;
    if (api->job_poll(squares, &status) != FOUNDRY_OK || status.state != FOUNDRY_WORK_SUCCEEDED) return;
    job_client_report[1] = job_client_report[0];
    job_client_report[2] = (uint32_t)*(const uint64_t *)status.output;
    (void)api->job_release(squares);
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryJobDesc desc;
    FoundryJobStatus status;
    FoundryAssetStatus asset;
    FoundryAssetRequest request;
    FoundryJob job;
    FoundrySystemDesc system;
    Range range;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    if (api->size != sizeof(FoundryApi_v10)) return FOUNDRY_ERR_UNSUPPORTED;

    range.first = 1u;
    range.count = 10u;
    memset(&desc, 0, sizeof desc);
    memset(&status, 0, sizeof status);
    memset(&asset, 0, sizeof asset);
    memset(&request, 0, sizeof request);
    CHECK(api->job_start(self, &desc, &job) == FOUNDRY_ERR_INVALID_ARGUMENT);
    desc.size = (uint32_t)sizeof desc;
    CHECK(api->job_start(self, &desc, &job) == FOUNDRY_ERR_INVALID_ARGUMENT);
    desc.run = sum_squares;
    desc.input_size = sizeof range;
    CHECK(api->job_start(self, &desc, &job) == FOUNDRY_ERR_INVALID_ARGUMENT);
    desc.input = &range;
    desc.output_size = UINT64_MAX;
    CHECK(api->job_start(self, &desc, &job) == FOUNDRY_ERR_LIMIT);
    desc.output_size = sizeof(uint64_t);
    CHECK(api->job_start(self, NULL, &job) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->job_start(self, &desc, NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);

    /* For the next tick: pending until then, however long this takes. */
    desc.after_ticks = 1u;
    CHECK(api->job_start(self, &desc, &squares) == FOUNDRY_OK);
    memset(&range, 0xFF, sizeof range);
    CHECK(api->job_poll(squares, &status) == FOUNDRY_ERR_INVALID_ARGUMENT);
    status.size = (uint32_t)sizeof status;
    CHECK(api->job_poll(squares, &status) == FOUNDRY_OK);
    CHECK(status.state == FOUNDRY_WORK_PENDING && status.output == NULL);

    /* For presentation, left running. */
    memset(&desc, 0, sizeof desc);
    desc.size = (uint32_t)sizeof desc;
    desc.run = slow;
    CHECK(api->job_start(self, &desc, &job) == FOUNDRY_OK);

    /* This host has no asset registry to ask. */
    asset.size = (uint32_t)sizeof asset;
    CHECK(api->asset_acquire_start(self, foundry_content_id("a:thing", 7), 0u, &request) == FOUNDRY_ERR_UNAVAILABLE);
    CHECK(api->asset_acquire_poll(request, &asset) == FOUNDRY_ERR_UNAVAILABLE);
    CHECK(api->asset_acquire_release(request) == FOUNDRY_ERR_UNAVAILABLE);

    memset(&system, 0, sizeof system);
    system.name.ptr = (const uint8_t *)"a:collect";
    system.name.len = 9u;
    system.id = foundry_content_id("a:collect", 9);
    system.update = on_step;
    return api->world_register_system(self, &system);
}

FOUNDRY_EXPORT void foundry_mod_shutdown(FoundryMod self)
{
    (void)self;
    job_client_report[3] = slow_done;
}
