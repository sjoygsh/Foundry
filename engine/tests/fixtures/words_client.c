/*
 * A mod's panel from outside, in C (public-api-v10.md §10, M48 Step 10).
 *
 * A C99 consumer of foundry.h alone, in a host that knows nothing of it
 * (engine/tests/abi_words.zig). The panel is its own foundry:ui_layout and its words are its own
 * foundry:string_table, so it reads in the player's language without knowing which that is. Beside
 * it, a message drawn in its own font, and a second panel built in code.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v10 *api;
static FoundryUiScreen screen;
static FoundryContentId domain;
static FoundryContentId font;

typedef struct Report {
    uint32_t frames;
    uint32_t failures;
    /* What the panel keeps. */
    uint32_t lamps;
    float bright;
    uint32_t hue;
    /* The message about them, and how wide it is drawn. */
    uint32_t words_length;
    uint8_t words[32];
    float width;
    /* The nodes given nothing, and what was given for no node. */
    uint32_t missing;
    uint32_t unused;
} Report;

FOUNDRY_EXPORT Report words_client_report;

static FoundryStr text(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = (uint64_t)strlen(s);
    return out;
}

static void must(FoundryResult result)
{
    if (result != FOUNDRY_OK) words_client_report.failures++;
}

static void message(Report *report)
{
    FoundryStringArg args[2];
    FoundryTextStyle style = foundry_text(font, 20u);
    FoundryRenderTextOptions options;
    FoundryRenderVec2 box;
    FoundryStr words;
    uint64_t length = 0u;

    args[0] = foundry_arg_int(text("n"), (int64_t)report->lamps);
    args[1] = foundry_arg_float(text("bright"), (double)report->bright);
    must(api->string_format(domain, text("lamps"), args, 2u, report->words, sizeof report->words, &length));
    report->words_length = (uint32_t)length;
    words.ptr = report->words;
    words.len = length;

    memset(&options, 0, sizeof options);
    options.position.x = 400.0f;
    options.position.y = 40.0f;
    options.scale = 1.0f;
    options.tint.r = options.tint.g = options.tint.b = options.tint.a = 1.0f;
    must(api->render_draw_face_text(&style, words, &options));
    must(api->render_measure_face_text(&style, words, &options, &box));
    report->width = box.x;
}

static void panel(Report *report)
{
    FoundryUiChange change;
    FoundryUiScreenReport missed;
    FoundryBool clicked = 0;

    must(api->ui_screen_begin(screen));
    must(api->ui_screen_value(screen, text("bright"), FOUNDRY_UI_EVERY_ITEM, report->bright));
    must(api->ui_screen_run(screen));
    must(api->ui_screen_clicked(screen, text("more"), &clicked));
    report->lamps += clicked;
    change.size = (uint32_t)sizeof change;
    must(api->ui_screen_changed(screen, text("bright"), &change));
    if (change.changed) report->bright = change.value;
    missed.size = (uint32_t)sizeof missed;
    must(api->ui_screen_report(screen, &missed));
    report->missing = missed.missing;
    report->unused = missed.unused;
}

static void in_code(Report *report)
{
    FoundryStr hues[2];
    FoundryUiTextOptions options = foundry_ui_text();
    FoundryUiRect bounds;
    FoundryUiId id;
    FoundryBool changed = 0;

    hues[0] = text("A");
    hues[1] = text("B");
    bounds.x = 320.0f;
    bounds.y = 100.0f;
    bounds.w = 200.0f;
    bounds.h = 200.0f;
    id.bits = 1u;
    must(api->ui_begin_panel(id, &bounds));
    options.alignment = FOUNDRY_ALIGN_CENTER;
    must(api->ui_text_ex(text("AA AA AA"), &options));
    id.bits = 2u;
    must(api->ui_stepper(id, hues, 2u, &report->hue, &changed));
    must(api->ui_tooltip(text("A")));
    must(api->ui_end_panel());
}

static void draw(void *ctx, const FoundryFrame *frame)
{
    Report *report = (Report *)ctx;
    (void)frame;
    message(report);
    panel(report);
    in_code(report);
    report->frames++;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryFrameCallbackDesc desc;
    FoundryResult result;

    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    domain = foundry_content_id("t:words", 7);
    font = foundry_content_id("t:fonts.body", 12);
    words_client_report.lamps = 1u;
    words_client_report.bright = 0.5f;
    /* The player's choice, without the grant. */
    if (api->locale_choose(self, text("ka")) != FOUNDRY_ERR_REFUSED) return FOUNDRY_ERR_INTERNAL;
    result = api->ui_screen_open(self, foundry_content_id("t:layouts.lamps", 15), &screen);
    if (result != FOUNDRY_OK) return result;
    memset(&desc, 0, sizeof desc);
    desc.size = (uint32_t)sizeof desc;
    desc.ctx = &words_client_report;
    desc.run = draw;
    return api->frame_callback_register(self, &desc);
}
