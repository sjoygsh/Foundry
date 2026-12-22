/*
 * A platform the player rides, from outside, in C (public-api-v10.md §7, M48 Step 6).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_bodies.zig). Its init makes a steel platform
 * at the origin, and east of it a stone hull and a grass triangle. The test asks for the rest.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryBody3D platform;
static FoundryPose3D pose;

/* Moves the platform a tenth of a metre east and turns it about its middle, by the half-angle's
 * sine and cosine. How many it crushed, or a failure above them all. */
FOUNDRY_EXPORT uint32_t bodies_client_step(float s, float c)
{
    const FoundryQuat q = pose.rotation;
    FoundryCharacter crushed[4];
    FoundryBodyMove3D moved;
    moved.size = (uint32_t)sizeof moved;
    pose.position.x += 0.1f;
    pose.rotation.y = q.w * s + q.y * c;
    pose.rotation.w = q.w * c - q.y * s;
    if (api->physics3d_body_move(platform, &pose, crushed, 4u, &moved) != FOUNDRY_OK) return UINT32_MAX;
    return moved.crushed;
}

/* What is under a point: a ray down from 5 metres up. */
FOUNDRY_EXPORT FoundryResult bodies_client_under(float x, float z, FoundryContentId *surface)
{
    FoundryFilter3D all;
    FoundryHit3DEx hit;
    FoundryVec3 from, down;
    FoundryBool found = FOUNDRY_FALSE;
    FoundryResult result;
    memset(&all, 0, sizeof all);
    all.mask = 1u; /* not the player, who is on layer 2 */
    hit.size = (uint32_t)sizeof hit;
    from.x = x;
    from.y = 5.0f;
    from.z = z;
    down.x = down.z = 0.0f;
    down.y = -1.0f;
    result = api->physics3d_raycast_ex(from, down, 10.0f, &all, &hit, &found);
    if (result != FOUNDRY_OK) return result;
    if (!found) return FOUNDRY_ERR_NOT_FOUND;
    *surface = hit.surface;
    return FOUNDRY_OK;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    static const FoundryVec3 corners[5] = {
        {-1.0f, 0.0f, -1.0f}, {1.0f, 0.0f, -1.0f}, {1.0f, 0.0f, 1.0f}, {-1.0f, 0.0f, 1.0f}, {0.0f, 1.0f, 0.0f}
    };
    static const FoundryVec3 ground[3] = {
        {-1.0f, 0.0f, 1.0f}, {1.0f, 0.0f, 1.0f}, {0.0f, 0.0f, -1.0f}
    };
    static const uint32_t triangle[3] = {0u, 1u, 2u};
    FoundryBody3DDescEx desc = foundry_body3d();
    FoundryBody3D other;
    FoundryResult result;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;

    pose = desc.pose;
    desc.kind = 1;
    desc.shape.kind = FOUNDRY_SHAPE_BOX;
    desc.shape.half_extents.x = desc.shape.half_extents.z = 2.0f;
    desc.shape.half_extents.y = 0.25f;
    desc.surface = foundry_content_id("demo:surface.steel", 18);
    result = api->physics3d_body_create_ex(self, &desc, &platform);
    if (result != FOUNDRY_OK) return result;

    desc = foundry_body3d();
    desc.shape.kind = FOUNDRY_SHAPE_HULL;
    desc.positions = corners;
    desc.position_count = 5u;
    desc.scale.y = 2.0f;
    desc.pose.position.x = 20.0f;
    desc.surface = foundry_content_id("demo:surface.stone", 18);
    result = api->physics3d_body_create_ex(self, &desc, &other);
    if (result != FOUNDRY_OK) return result;

    desc = foundry_body3d();
    desc.shape.kind = FOUNDRY_SHAPE_MESH;
    desc.positions = ground;
    desc.position_count = 3u;
    desc.indices = triangle;
    desc.index_count = 3u;
    desc.pose.position.x = 30.0f;
    desc.surface = foundry_content_id("demo:surface.grass", 18);
    return api->physics3d_body_create_ex(self, &desc, &other);
}
