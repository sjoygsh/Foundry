/*
 * A light that casts and a chosen sky, from outside, in C (public-api-v10.md §6, M48 Step 5).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_effects.zig). Its init puts a wall and a
 * smaller quad in front of it, and starts an emitter. The rest is asked for by the test, which
 * loads it once with the grants and once without.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryMod me;
static FoundryLight lamp;
static FoundryParticleEmitter sparks;

static FoundryLight3DDesc lamp_desc(FoundryBool casts)
{
    FoundryLight3DDesc d;
    memset(&d, 0, sizeof d);
    d.size = (uint32_t)sizeof d;
    d.kind = 1; /* a point: its cones stay zero */
    d.color.x = d.color.y = d.color.z = 1.0f;
    d.intensity = 60.0f;
    d.range = 20.0f;
    d.position.y = 3.0f;
    d.position.z = -1.0f;
    d.rotation.w = 1.0f;
    d.source_radius = 0.01f;
    d.casts_shadow = casts;
    return d;
}

FOUNDRY_EXPORT FoundryResult effects_client_lamp(FoundryBool casts)
{
    const FoundryLight3DDesc d = lamp_desc(casts);
    return lamp.bits == 0 ? api->render3d_light_create_ex(me, &d, &lamp) : api->render3d_light_set_ex(lamp, &d);
}

FOUNDRY_EXPORT FoundryResult effects_client_sky(FoundryContentId environment)
{
    /* Refused without the grant, and then so is what needed the hold. */
    (void)api->mod_hold_acquire(me, FOUNDRY_GRANT_LOOK);
    return api->frame_environment_set(me, environment);
}

FOUNDRY_EXPORT FoundryResult effects_client_end_sky(void)
{
    return api->mod_hold_release(me, FOUNDRY_GRANT_LOOK);
}

FOUNDRY_EXPORT uint32_t effects_client_sparks(void)
{
    uint32_t count = 0u;
    return api->particles_count(sparks, &count) == FOUNDRY_OK ? count : UINT32_MAX;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    static const FoundryVec3 positions[4] = {
        {-1.0f, -1.0f, 0.0f}, {1.0f, -1.0f, 0.0f}, {1.0f, 1.0f, 0.0f}, {-1.0f, 1.0f, 0.0f}
    };
    static const FoundryVec3 normals[4] = {
        {0.0f, 0.0f, 1.0f}, {0.0f, 0.0f, 1.0f}, {0.0f, 0.0f, 1.0f}, {0.0f, 0.0f, 1.0f}
    };
    static const uint32_t indices[6] = {0u, 1u, 2u, 0u, 2u, 3u};
    FoundryRuntimeMeshDesc desc;
    FoundryRuntimeMaterialDesc plaster;
    FoundryRuntimeMesh mesh;
    FoundryMaterialRef ref;
    FoundryMat4 world;
    FoundryInstance instance;
    FoundryContentId id;
    FoundryResult result;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    me = self;

    memset(&desc, 0, sizeof desc);
    desc.size = (uint32_t)sizeof desc;
    desc.positions = positions;
    desc.normals = normals;
    desc.indices = indices;
    desc.vertex_count = 4u;
    desc.index_count = 6u;
    result = api->runtime_mesh_create(self, &desc, &mesh);
    if (result != FOUNDRY_OK) return result;
    memset(&ref, 0, sizeof ref);
    plaster = foundry_runtime_material();
    id = foundry_content_id("foundry:shading.lit", 19);
    plaster.shading = id;
    result = api->runtime_material_create(self, &plaster, &ref.runtime);
    if (result != FOUNDRY_OK) return result;

    /* The wall, 6 metres across and 4 away. */
    memset(&world, 0, sizeof world);
    world.elements[0] = world.elements[5] = 3.0f;
    world.elements[10] = world.elements[15] = 1.0f;
    world.elements[14] = -4.0f;
    result = api->render3d_instance_create_mesh(self, mesh, &ref, 1u, &world, &instance);
    if (result != FOUNDRY_OK) return result;
    /* What casts on it: the lamp above throws its shadow lower than it stands. */
    world.elements[0] = world.elements[5] = 0.4f;
    world.elements[13] = 1.2f;
    world.elements[14] = -2.5f;
    result = api->render3d_instance_create_mesh(self, mesh, &ref, 1u, &world, &instance);
    if (result != FOUNDRY_OK) return result;

    /* Behind the camera, so that nothing here depends on how sparks look. */
    world.elements[14] = 5.0f;
    id = foundry_content_id("demo:fx.sparks", 14);
    return api->particles_create(self, id, &world, 1u, &sparks);
}
