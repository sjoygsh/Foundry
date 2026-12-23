/*
 * A figure from outside, in C (public-api-v10.md §8, M48 Step 8).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_animation.zig). Its figure stands, walks by its
 * machine when told to, and stops on a step, its feet on whatever is under them and its head turned
 * to a point. What it is to do is in a component of its own, so after a load it finds its figure and
 * carries on. FOUNDRY_OK from init means every check there passed.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryMod me;
static FoundryInstance drawn;
static FoundryEntity followed;
static FoundryComponentType figure_type;

/* t:figure. */
typedef struct Figure {
    uint32_t ticks;
    uint32_t steps;
} Figure;

/* Read by the test: ticks run, figures made, footsteps heard, failures, and the line of the first. */
FOUNDRY_EXPORT uint32_t animator_client_report[5];

#define EXPECT(cond)                                                                          \
    do {                                                                                      \
        if (!(cond) && animator_client_report[3]++ == 0u) animator_client_report[4] = __LINE__; \
    } while (0)

static FoundryStr text(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = (uint64_t)strlen(s);
    return out;
}

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }

static int same(FoundryStr a, const char *b)
{
    return a.len == strlen(b) && memcmp(a.ptr, b, (size_t)a.len) == 0;
}

static FoundryEntity make(void)
{
    static const Figure fresh = {0u, 0u};
    FoundryEntity entity = {0};
    FoundryTransform at;
    memset(&at, 0, sizeof at);
    at.rotation.w = 1.0f;
    at.scale.x = at.scale.y = at.scale.z = 1.0f;
    EXPECT(api->world_create_entity(&entity) == FOUNDRY_OK);
    EXPECT(api->world_transform_set(entity, &at) == FOUNDRY_OK);
    EXPECT(api->world_add_component(entity, figure_type, (const uint8_t *)&fresh, (uint32_t)sizeof fresh) == FOUNDRY_OK);
    EXPECT(api->animator_add(entity, id("demo:set"), id("demo:machine")) == FOUNDRY_OK);
    animator_client_report[1]++;
    return entity;
}

/* What is under each foot, for the instance. */
static void stand(void)
{
    FoundryFootProbe probes[FOUNDRY_ANIMATOR_MAX_LEGS];
    FoundryFootGround grounds[FOUNDRY_ANIMATOR_MAX_LEGS];
    FoundryFilter3D all;
    uint32_t i, legs = 0;
    memset(&all, 0, sizeof all);
    memset(grounds, 0, sizeof grounds);
    all.mask = 1u;
    EXPECT(api->render3d_instance_foot_probes(drawn, probes, FOUNDRY_ANIMATOR_MAX_LEGS, &legs) == FOUNDRY_OK);
    EXPECT(legs == 1u);
    for (i = 0; i < legs; i++) {
        FoundryRayHit3D hit;
        FoundryBool found = 0;
        EXPECT(api->physics3d_raycast(probes[i].origin, probes[i].direction, probes[i].distance, &all, &hit, &found) == FOUNDRY_OK);
        if (!found) continue;
        grounds[i].hit = 1;
        grounds[i].point = hit.point;
        grounds[i].normal = hit.normal;
    }
    EXPECT(api->render3d_instance_feet(drawn, grounds, legs, 1) == FOUNDRY_OK);
}

static void on_step(void *ctx, const FoundryStep *step)
{
    static const FoundryVec3 sight = {1.0f, 1.6f, -4.0f};
    FoundryEntity entity = {0};
    FoundryCursor cursor;
    FoundryAnimatorState state;
    FoundryRootMotion wish;
    FoundryTransform at;
    FoundryContentId heard[4];
    Figure *figure = NULL;
    void *bytes = NULL;
    uint32_t size = 0, count = 0;
    float speed = -1.0f;
    (void)ctx;
    (void)step;
    animator_client_report[0]++;
    EXPECT(api->world_query_begin(&figure_type, 1u, &cursor) == FOUNDRY_OK);
    if (api->world_query_next(&cursor, &entity) != FOUNDRY_OK || entity.bits == 0u) entity = make();
    if (entity.bits != followed.bits) {
        EXPECT(api->render3d_instance_follow(me, drawn, entity) == FOUNDRY_OK);
        followed = entity;
    }
    EXPECT(api->world_component_bytes(me, entity, figure_type, &bytes, &size) == FOUNDRY_OK && size == sizeof(Figure));
    if (bytes == NULL) return;
    figure = (Figure *)bytes;

    state.size = (uint32_t)sizeof state;
    EXPECT(api->animator_state(entity, 0u, &state) == FOUNDRY_OK);
    EXPECT(state.resolved && state.layers == 1u);
    EXPECT(api->world_transform_get(entity, &at) == FOUNDRY_OK);
    EXPECT(api->animator_param_get(entity, text("speed"), &speed) == FOUNDRY_OK);
    if (figure->ticks == 10u) EXPECT(speed == 0.0f && api->animator_param_set(entity, text("speed"), 1.0f) == FOUNDRY_OK);
    if (figure->ticks == 20u) EXPECT(same(state.state, "going") && same(state.clip, "walk"));
    if (at.translation.z < -2.0f && speed != 0.0f) EXPECT(api->animator_param_set(entity, text("speed"), 0.0f) == FOUNDRY_OK);
    if (figure->ticks == 180u) EXPECT(same(state.state, "standing") && same(state.clip, "idle"));

    /* Before its first tick a figure has made no move. */
    wish.size = (uint32_t)sizeof wish;
    if (figure->ticks != 0u) {
        EXPECT(api->animator_root_motion(entity, &wish) == FOUNDRY_OK);
        at.translation.x += wish.translation.x;
        at.translation.z += wish.translation.z;
        EXPECT(api->world_transform_set(entity, &at) == FOUNDRY_OK);
    }
    EXPECT(api->animator_events(entity, heard, 4u, &count) == FOUNDRY_OK && count <= 1u);
    if (count == 1u && heard[0].hash == id("demo:event.step").hash) {
        figure->steps++;
        animator_client_report[2]++;
    }
    stand();
    EXPECT(api->render3d_instance_aim(drawn, text("head"), at.translation.z < -2.0f ? &sight : NULL) == FOUNDRY_OK);
    figure->ticks++;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    static const char name[] = "a:pose";
    FoundryComponentDesc component;
    FoundryFieldLayout layout[2];
    FoundrySystemDesc system;
    FoundryMat4 world;
    FoundryResult result;

    memset(animator_client_report, 0, sizeof animator_client_report);
    followed.bits = 0u;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    me = self;

    memset(&component, 0, sizeof component);
    component.schema = foundry_schema_id("t:figure", 8);
    component.name = text("t:figure");
    component.size = (uint32_t)sizeof(Figure);
    component.alignment = 4u;
    memset(layout, 0, sizeof layout);
    layout[0].name = text("ticks");
    layout[0].offset = (uint32_t)offsetof(Figure, ticks);
    layout[1].name = text("steps");
    layout[1].offset = (uint32_t)offsetof(Figure, steps);
    result = api->world_register_saved_component(self, &component, layout, 2u, NULL, 0u, &figure_type);
    if (result != FOUNDRY_OK) return result;

    memset(&world, 0, sizeof world);
    world.elements[0] = world.elements[5] = world.elements[10] = world.elements[15] = 1.0f;
    if (api->render3d_instance_create(self, id("demo:hero"), &world, &drawn) != FOUNDRY_ERR_UNSUPPORTED) return FOUNDRY_ERR_INTERNAL;
    result = api->render3d_instance_create_ex(self, id("demo:hero"), &world, &drawn);
    if (result != FOUNDRY_OK) return result;

    memset(&system, 0, sizeof system);
    system.id = foundry_content_id(name, sizeof name - 1u);
    system.name = text(name);
    system.update = on_step;
    return api->world_register_system(self, &system);
}
