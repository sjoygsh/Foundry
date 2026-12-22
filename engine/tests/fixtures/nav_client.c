/*
 * People crossing a yard, from outside, in C (public-api-v10.md §7, M48 Step 7).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_nav.zig). Its package has a recipe for a yard
 * and it stands a wall of its own across most of that, as a body and as a box of the mesh. Four
 * characters then change ends through the gap: the crowd wishes, the mod moves them, and it says
 * where they came to. FOUNDRY_OK from init means every check there passed.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

#define PEOPLE 4u
#define READY_AFTER 3u

static const FoundryApi_v10 *api;
static FoundryMod me;
static FoundryNavMesh mesh;
static FoundryNavCrowd crowd;
static FoundryNavAgent agents[PEOPLE];
static FoundryCharacter bodies[PEOPLE];
static FoundryVec3 feet[PEOPLE];
static const FoundryVec3 wall_half = {0.2f, 1.0f, 1.9f};
static const FoundryPose3D wall_pose = {{6.0f, 1.0f, 1.9f}, {0.0f, 0.0f, 0.0f, 1.0f}};

/* Read by the test: ticks run, the tick that first saw the mesh, how many have arrived, failures,
 * and the line the first one was on. */
FOUNDRY_EXPORT uint32_t nav_client_report[5];
/* The least any two were apart, squared. */
FOUNDRY_EXPORT float nav_client_near = 1000.0f;
/* Every place everyone stood, folded. */
FOUNDRY_EXPORT uint64_t nav_client_hash = 14695981039346656037u;

#define EXPECT(cond)                                                                      \
    do {                                                                                  \
        if (!(cond) && nav_client_report[3]++ == 0u) nav_client_report[4] = __LINE__;     \
    } while (0)

static FoundryVec3 at(float x, float y, float z)
{
    FoundryVec3 v;
    v.x = x;
    v.y = y;
    v.z = z;
    return v;
}

static void fold(FoundryVec3 v)
{
    uint8_t bytes[sizeof v];
    size_t i;
    memcpy(bytes, &v, sizeof v);
    for (i = 0; i < sizeof v; i++) nav_client_hash = (nav_client_hash ^ bytes[i]) * 1099511628211u;
}

/* The way there goes round the wall, and says so. */
static void ask(void)
{
    FoundryNavMeshState state;
    FoundryNavLocation spot;
    FoundryNavPathDesc desc;
    FoundryNavPath path;
    FoundryNavCorner corners[8];
    float widest = 0.0f;
    uint32_t i;
    state.size = (uint32_t)sizeof state;
    EXPECT(api->nav_mesh_state(mesh, &state) == FOUNDRY_OK);
    EXPECT(state.sources == 2u && state.sources_omitted == 0u && state.polygons > 0u && state.result == FOUNDRY_OK);
    spot.size = (uint32_t)sizeof spot;
    EXPECT(api->nav_locate(mesh, at(1.0f, 0.1f, 1.0f), at(0.5f, 0.5f, 0.5f), &spot) == FOUNDRY_OK);
    EXPECT(spot.area.hash == 0u && spot.point.y < 0.1f);
    EXPECT(api->nav_locate(mesh, at(1.0f, 9.0f, 1.0f), at(0.5f, 0.5f, 0.5f), &spot) == FOUNDRY_ERR_NOT_FOUND);
    memset(&desc, 0, sizeof desc);
    desc.size = (uint32_t)sizeof desc;
    desc.from = at(1.0f, 0.0f, 1.0f);
    desc.to = at(11.0f, 0.0f, 1.0f);
    desc.extent = at(0.5f, 0.5f, 0.5f);
    path.size = (uint32_t)sizeof path;
    EXPECT(api->nav_path(mesh, &desc, corners, 8u, &path) == FOUNDRY_OK);
    EXPECT(path.complete && path.count == path.total && path.count >= 2u);
    for (i = 0; i < path.count; i++) {
        EXPECT(corners[i].by == FOUNDRY_NAV_WALK);
        if (corners[i].point.z > widest) widest = corners[i].point.z;
    }
    EXPECT(widest > 3.8f);
}

static void gather(void)
{
    const FoundryNavCrowdDesc desc = foundry_nav_crowd();
    const FoundryNavAgentDesc person = foundry_nav_agent();
    const FoundryContentId open_floor = {0};
    uint32_t i;
    EXPECT(api->nav_crowd_create(me, mesh, &desc, &crowd) == FOUNDRY_OK);
    for (i = 0; i < PEOPLE; i++) {
        EXPECT(api->nav_crowd_add(crowd, &person, feet[i], &agents[i]) == FOUNDRY_OK);
        EXPECT(api->nav_crowd_set_target(crowd, agents[i], at(12.0f - feet[i].x, 0.0f, feet[i].z)) == FOUNDRY_OK);
    }
    EXPECT(api->nav_crowd_set_speed(crowd, agents[0], 2.0f) == FOUNDRY_OK);
    /* Zero is floor that no volume marks, which is all of it. */
    EXPECT(api->nav_crowd_set_area_cost(crowd, agents[0], open_floor, 2.0f) == FOUNDRY_OK);
}

static void walk(float dt)
{
    FoundryNavCrowdReport report;
    uint32_t i, j;
    EXPECT(api->nav_crowd_step(crowd, dt) == FOUNDRY_OK);
    for (i = 0; i < PEOPLE; i++) {
        FoundryNavWish wish;
        FoundryCharacterMoveEx moved;
        FoundryVec3 go;
        wish.size = (uint32_t)sizeof wish;
        EXPECT(api->nav_crowd_wish(crowd, agents[i], &wish) == FOUNDRY_OK);
        go = wish.displacement;
        go.y -= 0.05f;
        moved.size = (uint32_t)sizeof moved;
        EXPECT(api->physics3d_character_move_ex(bodies[i], go, &moved) == FOUNDRY_OK);
        feet[i] = moved.move.feet;
        EXPECT(api->nav_crowd_place(crowd, agents[i], feet[i]) == FOUNDRY_OK);
        fold(feet[i]);
        for (j = 0; j < i; j++) {
            const float dx = feet[i].x - feet[j].x, dz = feet[i].z - feet[j].z;
            const float apart = dx * dx + dz * dz;
            if (apart < nav_client_near) nav_client_near = apart;
        }
    }
    report.size = (uint32_t)sizeof report;
    EXPECT(api->nav_crowd_report(crowd, &report) == FOUNDRY_OK);
    EXPECT(report.agents == PEOPLE);
    nav_client_report[2] = report.agents_in[FOUNDRY_NAV_AGENT_ARRIVED];
}

static void on_step(void *ctx, const FoundryStep *step)
{
    FoundryNavMeshState state;
    (void)ctx;
    nav_client_report[0]++;
    if (nav_client_report[1] == 0u) {
        state.size = (uint32_t)sizeof state;
        EXPECT(api->nav_mesh_state(mesh, &state) == FOUNDRY_OK);
        if (state.state == FOUNDRY_WORK_PENDING) return;
        EXPECT(state.state == FOUNDRY_WORK_SUCCEEDED);
        nav_client_report[1] = nav_client_report[0];
        ask();
        gather();
    }
    walk((float)step->delta_ns * 1e-9f);
}

/* Everyone goes, then the crowd, then the mesh, which it held. */
FOUNDRY_EXPORT FoundryResult nav_client_leave(void)
{
    uint32_t i;
    for (i = 0; i < PEOPLE; i++) {
        if (api->nav_crowd_clear_target(crowd, agents[i]) != FOUNDRY_OK) return FOUNDRY_ERR_INTERNAL;
        if (api->nav_crowd_remove(crowd, agents[i]) != FOUNDRY_OK) return FOUNDRY_ERR_INTERNAL;
    }
    if (api->nav_crowd_set_mesh(crowd, mesh) != FOUNDRY_OK) return FOUNDRY_ERR_INTERNAL;
    if (api->nav_mesh_destroy(mesh) != FOUNDRY_ERR_REFUSED) return FOUNDRY_ERR_INTERNAL;
    if (api->nav_crowd_destroy(crowd) != FOUNDRY_OK) return FOUNDRY_ERR_INTERNAL;
    return api->nav_mesh_destroy(mesh);
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    static const char name[] = "a:walk";
    static const float starts[PEOPLE][2] = {{1.0f, 1.0f}, {1.0f, 2.5f}, {11.0f, 1.0f}, {11.0f, 2.5f}};
    const FoundryContentId recipe = foundry_content_id("demo:nav.yard", 13);
    FoundryBody3DDescEx wall = foundry_body3d();
    FoundryCharacterConfigEx config;
    FoundrySystemDesc system;
    FoundryNavBox box;
    FoundryBody3D solid;
    FoundryResult result;
    uint32_t i;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    me = self;

    wall.shape.kind = FOUNDRY_SHAPE_BOX;
    wall.shape.half_extents = wall_half;
    wall.pose = wall_pose;
    result = api->physics3d_body_create_ex(self, &wall, &solid);
    if (result != FOUNDRY_OK) return result;
    box.half_extents = wall_half;
    box.pose = wall_pose;
    if (api->nav_mesh_build(self, foundry_content_id("demo:nav.none", 13), &box, 1u, READY_AFTER, &mesh) != FOUNDRY_ERR_NOT_FOUND)
        return FOUNDRY_ERR_INTERNAL;
    result = api->nav_mesh_build(self, recipe, &box, 1u, READY_AFTER, &mesh);
    if (result != FOUNDRY_OK) return result;

    memset(&config, 0, sizeof config);
    config.size = (uint32_t)sizeof config;
    config.config.radius = 0.3f;
    config.config.height = 1.8f;
    config.config.max_slope = 0.785398f;
    config.config.step_height = 0.35f;
    config.config.snap_distance = 0.1f;
    config.config.max_move = 1.0f;
    config.config.layer = 2u;
    config.config.mask = 1u;
    for (i = 0; i < PEOPLE; i++) {
        feet[i] = at(starts[i][0], 0.0f, starts[i][1]);
        result = api->physics3d_character_create_ex(self, &config, feet[i], i, &bodies[i]);
        if (result != FOUNDRY_OK) return result;
    }

    memset(&system, 0, sizeof system);
    system.id = foundry_content_id(name, sizeof name - 1u);
    system.name.ptr = (const uint8_t *)name;
    system.name.len = sizeof name - 1u;
    system.update = on_step;
    return api->world_register_system(self, &system);
}
