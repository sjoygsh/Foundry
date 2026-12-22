/*
 * A mod's turn in the frame from outside, in C (public-api-v10.md §4.3, M48 Step 3).
 *
 * A C99 consumer of foundry.h alone, in a host that knows nothing of it
 * (engine/tests/abi_frame.zig). Its callback draws a line of text and a panel with a button, and
 * counts clicks; it tries to spawn from there and is refused.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryTexture glyphs;

/* Read by the test: frames drawn, clicks, spawns refused, calls that failed. */
FOUNDRY_EXPORT uint32_t frame_client_report[4];

static FoundryStr text(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = (uint64_t)strlen(s);
    return out;
}

static void draw(void *ctx, const FoundryFrame *frame)
{
    FoundryRenderFont font;
    FoundryRenderTextOptions options;
    FoundryUiRect panel;
    FoundryUiId id;
    FoundryEntity entity;
    FoundryBool clicked = 0;
    uint32_t *report = (uint32_t *)ctx;

    memset(&font, 0, sizeof font);
    memset(&options, 0, sizeof options);
    memset(&panel, 0, sizeof panel);
    font.texture = glyphs;
    font.uv.w = 1.0f;
    font.uv.h = 1.0f;
    font.width = 128u;
    font.height = 48u;
    font.cell_width = 8u;
    font.cell_height = 8u;
    font.columns = 16u;
    font.first_codepoint = 32u;
    font.glyph_count = 95u;
    font.substitute = (uint32_t)'?';
    options.position.x = 8.0f;
    options.position.y = frame->extent.y - 16.0f;
    options.scale = 1.0f;
    options.tint.r = options.tint.g = options.tint.b = options.tint.a = 1.0f;
    if (api->render_draw_text(&font, text("hello"), &options) != FOUNDRY_OK) report[3]++;

    panel.x = 100.0f;
    panel.y = 50.0f;
    panel.w = 120.0f;
    panel.h = 60.0f;
    id.bits = 1u;
    if (api->ui_begin_panel(id, &panel) != FOUNDRY_OK) report[3]++;
    id.bits = 2u;
    if (api->ui_button(id, text("ok"), &clicked) != FOUNDRY_OK) report[3]++;
    if (api->ui_end_panel() != FOUNDRY_OK) report[3]++;

    if (api->world_create_entity(&entity) == FOUNDRY_ERR_REFUSED) report[2]++;
    report[1] += clicked;
    report[0]++;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryFrameCallbackDesc desc;
    FoundryAsset asset;
    FoundryResult result;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    result = api->asset_acquire(foundry_content_id("t:textures.font", 15), &asset);
    if (result != FOUNDRY_OK) return result;
    result = api->render_texture_of_asset(asset, &glyphs);
    if (result != FOUNDRY_OK) return result;

    /* No grant for either: the holds are somebody else's. */
    if (api->pointer_capture_set(self, 1) != FOUNDRY_ERR_REFUSED) return FOUNDRY_ERR_INTERNAL;
    memset(&desc, 0, sizeof desc);
    if (api->frame_callback_register(self, &desc) != FOUNDRY_ERR_INVALID_ARGUMENT) return FOUNDRY_ERR_INTERNAL;
    desc.size = (uint32_t)sizeof desc;
    desc.ctx = frame_client_report;
    desc.run = draw;
    return api->frame_callback_register(self, &desc);
}
