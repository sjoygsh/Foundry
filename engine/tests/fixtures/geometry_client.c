/*
 * A computed mesh with a painted texture, from outside, in C (public-api-v10.md §5, M48 Step 4).
 *
 * A C99 consumer of foundry.h alone (engine/tests/abi_geometry.zig). Its init makes a quad and a
 * 4x4 texture, red on the left and green on the right, and places them; then it asks for a texture
 * past its limit. `geometry_client_repaint` turns the left half white.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryRuntimeTexture texture;
static uint8_t big[64 * 64 * 4];

static void fill(uint8_t *texel, uint8_t r, uint8_t g, uint8_t b)
{
    texel[0] = r;
    texel[1] = g;
    texel[2] = b;
    texel[3] = 255u;
}

FOUNDRY_EXPORT FoundryResult geometry_client_repaint(void)
{
    uint8_t patch[2 * 4 * 4];
    uint32_t i;
    for (i = 0; i < 8u; i++) fill(patch + i * 4u, 255u, 255u, 255u);
    return api->runtime_texture_write(texture, 0u, 0u, 2u, 4u, patch, (uint64_t)sizeof patch);
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    static const FoundryVec3 positions[4] = {
        {-1.0f, -1.0f, -2.0f}, {1.0f, -1.0f, -2.0f}, {1.0f, 1.0f, -2.0f}, {-1.0f, 1.0f, -2.0f}
    };
    static const float uvs[4][2] = {{0.0f, 1.0f}, {1.0f, 1.0f}, {1.0f, 0.0f}, {0.0f, 0.0f}};
    static const uint32_t indices[6] = {0u, 1u, 2u, 0u, 2u, 3u};
    uint8_t paint[4 * 4 * 4];
    FoundryRuntimeMeshDesc mesh_desc;
    FoundryRuntimeTextureDesc texture_desc;
    FoundryRuntimeMaterialDesc material_desc;
    FoundryRuntimeMesh mesh;
    FoundryRuntimeTexture refused;
    FoundryRuntimeMaterial material;
    FoundryMaterialRef ref;
    FoundryMat4 world;
    FoundryInstance instance;
    FoundryResult result;
    uint32_t i;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;

    memset(&mesh_desc, 0, sizeof mesh_desc);
    mesh_desc.size = (uint32_t)sizeof mesh_desc;
    mesh_desc.positions = positions;
    mesh_desc.uvs = uvs;
    mesh_desc.indices = indices;
    mesh_desc.vertex_count = 4u;
    mesh_desc.index_count = 6u;
    result = api->runtime_mesh_create(self, &mesh_desc, &mesh);
    if (result != FOUNDRY_OK) return result;

    for (i = 0; i < 16u; i++) {
        if (i % 4u < 2u) fill(paint + i * 4u, 255u, 0u, 0u);
        else fill(paint + i * 4u, 0u, 255u, 0u);
    }
    memset(&texture_desc, 0, sizeof texture_desc);
    texture_desc.size = (uint32_t)sizeof texture_desc;
    texture_desc.width = 4u;
    texture_desc.height = 4u;
    texture_desc.filter = FOUNDRY_FILTER_NEAREST;
    texture_desc.wrap = FOUNDRY_WRAP_CLAMP;
    texture_desc.pixels = paint;
    texture_desc.pixel_bytes = (uint64_t)sizeof paint;
    result = api->runtime_texture_create(self, &texture_desc, &texture);
    if (result != FOUNDRY_OK) return result;

    texture_desc.width = 64u;
    texture_desc.height = 64u;
    texture_desc.pixels = big;
    texture_desc.pixel_bytes = (uint64_t)sizeof big;
    if (api->runtime_texture_create(self, &texture_desc, &refused) != FOUNDRY_ERR_LIMIT) return FOUNDRY_ERR_INTERNAL;

    material_desc = foundry_runtime_material();
    material_desc.base_color_texture.runtime = texture;
    result = api->runtime_material_create(self, &material_desc, &material);
    if (result != FOUNDRY_OK) return result;

    memset(&ref, 0, sizeof ref);
    ref.runtime = material;
    memset(&world, 0, sizeof world);
    for (i = 0; i < 4u; i++) world.elements[i * 5u] = 1.0f;
    result = api->render3d_instance_create_mesh(self, mesh, &ref, 1u, &world, &instance);
    if (result != FOUNDRY_OK) return result;

    /* The instance keeps both: neither handle is needed again. */
    result = api->runtime_material_destroy(material);
    return result == FOUNDRY_OK ? api->runtime_mesh_destroy(mesh) : result;
}
