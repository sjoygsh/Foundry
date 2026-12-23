#include "foundry.h"
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

/* The tinker (`docs/design/public-api-v10.md` §1): somebody who paints at a bench, hammers at a
 * forge and comes over when called, a cart that carries you, and a panel that asks before it
 * touches anything of yours. This library knows only the installed header.
 *
 * Two halves. **The system** is the simulation: it owns where everybody is, and reads nothing the
 * frame knows. **The frame callback** is the screen: it owns the panel and what the buttons hold.
 * They share only plain values the system leaves behind.
 *
 * Every piece is made on its own. One the host refuses, by a grant or a limit, is left out and
 * counted, and the rest carries on. */

static const FoundryApi_v10 *api;
static FoundryMod owner;

/* -- words and numbers ------------------------------------------------------------------- */

#define PI 3.14159265f
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundryStr str(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = strlen(s);
    return out;
}
static void say(FoundryLogLevel level, const char *text) { (void)api->log_write(owner, level, str(text)); }
static FoundryVec3 vec(float x, float y, float z)
{
    FoundryVec3 v;
    v.x = x;
    v.y = y;
    v.z = z;
    return v;
}
static FoundryQuat turned(float yaw)
{
    FoundryQuat q;
    q.x = q.z = 0.0f;
    q.y = sinf(yaw * 0.5f);
    q.w = cosf(yaw * 0.5f);
    return q;
}
static FoundryMat4 at(FoundryVec3 p)
{
    FoundryMat4 m;
    memset(&m, 0, sizeof m);
    m.elements[0] = m.elements[5] = m.elements[10] = m.elements[15] = 1.0f;
    m.elements[12] = p.x;
    m.elements[13] = p.y;
    m.elements[14] = p.z;
    return m;
}

/* -- the shop ---------------------------------------------------------------------------- */

/* The bench on the west wall of the sandbox's room, the forge on the south one, and the cart along
 * that, a step from where the player starts. */
static const FoundryVec3 bench_at = {-2.72f, 0.42f, 0.75f}, bench_half = {0.25f, 0.42f, 0.45f};
static const FoundryVec3 forge_at = {-1.2f, 0.35f, 2.72f}, forge_half = {0.3f, 0.35f, 0.22f};
static const FoundryVec3 cart_half = {0.35f, 0.06f, 0.25f};
#define CART_Z 2.68f
#define CART_FROM 1.8f
#define CART_TO 2.6f
#define CART_TRAVEL 160u
#define CART_WAIT 90u

enum { BENCH, FORGE, LOOKOUT, STATIONS };
typedef struct Station {
    FoundryVec3 stand;
    float yaw;
    uint32_t work; /* ticks */
} Station;
static const Station stations[STATIONS] = {
    {{-2.1f, 0.0f, 0.75f}, PI * 0.5f, 180u},
    {{-1.2f, 0.0f, 2.15f}, PI, 240u},
    {{1.6f, 0.0f, 1.2f}, PI, 150u},
};
#define HEAT_MOST 240u
#define HEAT_STEPS 16u
#define CLANK_EVERY 40u
#define PATIENCE 1200u /* ticks on the way before it tries the next place */

/* Saved on the figure, as `tinker:work` lays it. */
typedef struct Work {
    uint32_t station;
    uint32_t busy;   /* ticks left here; 0 on the way */
    uint32_t walked; /* ticks on the way */
    uint32_t heat;
    uint32_t visits;
    float yaw;
} Work;

/* Saved as the mod's own, `tinker:memory`. */
typedef struct Memory {
    uint64_t figure;
    uint32_t cart;
    uint32_t strokes;
} Memory;

static FoundryComponentType work_type;
static FoundryInstance drawn, bench, forge, cart;
static FoundryRuntimeMesh bench_mesh, forge_mesh, cart_mesh;
static FoundryRuntimeTexture paint;
static FoundryRuntimeMaterial wood, iron, planks;
static FoundryLight lamp, glow;
static FoundryBody3D bench_body, forge_body, cart_body;
static FoundryCharacter body;
static FoundryParticleEmitter embers, strike;
static FoundryVoice hum;
static FoundryNavMesh ground;
static FoundryNavCrowd crowd;
static FoundryNavAgent walker;
static FoundryJob carpentry;
static FoundryFrameCallbackDesc turn;

/* What the last tick left, so a load that brings something else back is noticed. */
static Work last_work;
static Memory last_memory;
static FoundryBool begun, gone;
static uint32_t shown_heat;

/* For the panel. */
static uint32_t left_out;
static FoundryBool present;

/* Whether `what` was made. One that was not is said once and counted; the shop does without. */
static FoundryBool made(FoundryResult result, const char *what)
{
    char line[128];
    if (result == FOUNDRY_OK) return FOUNDRY_TRUE;
    if (result == FOUNDRY_ERR_LIMIT) ++left_out;
    (void)snprintf(line, sizeof line, "tinker: no %s: %s", what,
                   result == FOUNDRY_ERR_LIMIT         ? "over my limits"
                   : result == FOUNDRY_ERR_REFUSED     ? "not granted"
                   : result == FOUNDRY_ERR_UNAVAILABLE ? "this host has none to lend"
                                                       : "refused");
    say(FOUNDRY_LOG_INFO, line);
    return FOUNDRY_FALSE;
}

/* -- carpentry: boxes, and a painted bench made on another thread -------------------------- */

#define BOX_VERTICES 24u
#define BOX_INDICES 36u
#define BENCH_BOXES 5u
#define PAINT_SIDE 128u

typedef struct Shape {
    FoundryVec3 *positions, *normals;
    float (*uvs)[2];
    uint32_t *indices;
} Shape;

/* Box `n` of a shape, each face turned out and wearing the whole of the texture. */
static void add_box(const Shape *shape, uint32_t n, FoundryVec3 centre, FoundryVec3 half)
{
    /* For each face: its normal, then the way u runs. v runs down the third side. */
    static const float faces[6][6] = {
        {1, 0, 0, 0, 0, -1}, {-1, 0, 0, 0, 0, 1}, {0, 1, 0, 1, 0, 0},
        {0, -1, 0, 1, 0, 0}, {0, 0, 1, 1, 0, 0},  {0, 0, -1, -1, 0, 0},
    };
    static const float corners[4][2] = {{-1, -1}, {1, -1}, {1, 1}, {-1, 1}};
    static const uint32_t order[6] = {0, 1, 2, 0, 2, 3};
    uint32_t f, c;
    for (f = 0; f < 6u; ++f) {
        const float *w = faces[f];
        /* up = normal x u, so u, up and the normal are right-handed and the corners wind out. */
        const float up[3] = {w[1] * w[5] - w[2] * w[4], w[2] * w[3] - w[0] * w[5], w[0] * w[4] - w[1] * w[3]};
        const uint32_t first = n * BOX_VERTICES + f * 4u;
        for (c = 0; c < 4u; ++c) {
            const float a = corners[c][0], b = corners[c][1];
            shape->positions[first + c] = vec(centre.x + half.x * (w[0] + a * w[3] + b * up[0]),
                                              centre.y + half.y * (w[1] + a * w[4] + b * up[1]),
                                              centre.z + half.z * (w[2] + a * w[5] + b * up[2]));
            shape->normals[first + c] = vec(w[0], w[1], w[2]);
            shape->uvs[first + c][0] = 0.5f + 0.5f * a;
            shape->uvs[first + c][1] = 0.5f - 0.5f * b;
        }
        for (c = 0; c < 6u; ++c) shape->indices[n * BOX_INDICES + f * 6u + c] = first + order[c];
    }
}

typedef struct BenchPlan {
    FoundryVec3 half;
    float top, leg; /* how thick */
} BenchPlan;
typedef struct BenchParts {
    FoundryVec3 positions[BENCH_BOXES * BOX_VERTICES];
    FoundryVec3 normals[BENCH_BOXES * BOX_VERTICES];
    float uvs[BENCH_BOXES * BOX_VERTICES][2];
    uint32_t indices[BENCH_BOXES * BOX_INDICES];
    uint8_t pixels[PAINT_SIDE * PAINT_SIDE * 4u];
} BenchParts;

static uint32_t scatter(uint32_t x, uint32_t y)
{
    uint32_t h = x * 374761393u + y * 668265263u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return h ^ (h >> 16);
}

/* A pixel of the bare wood: four planks with a gap between, grain along them. */
static void grain(uint32_t x, uint32_t y, uint8_t *pixel)
{
    const uint32_t plank = y / 32u;
    const int32_t wave = (int32_t)(scatter(x / 24u + plank * 7u, y) % 23u) - 11;
    const int32_t speck = (int32_t)(scatter(x, y + 977u) % 9u) - 4;
    const int32_t shade = y % 32u == 0 ? -60 : wave + speck + (int32_t)(plank * 13u % 17u);
    pixel[0] = (uint8_t)(140 + shade);
    pixel[1] = (uint8_t)(98 + shade * 3 / 4);
    pixel[2] = (uint8_t)(62 + shade / 2);
    pixel[3] = 255u;
}

/* Runs on another thread, from its input to its output and nothing else. */
static FoundryResult make_bench(const void *input, uint64_t input_size, void *output, uint64_t output_size)
{
    const BenchPlan *plan = (const BenchPlan *)input;
    BenchParts *parts = (BenchParts *)output;
    Shape shape;
    FoundryVec3 leg, foot;
    uint32_t i, x, y;
    if (input_size != sizeof *plan || output_size != sizeof *parts) return FOUNDRY_ERR_INVALID_ARGUMENT;
    shape.positions = parts->positions;
    shape.normals = parts->normals;
    shape.uvs = parts->uvs;
    shape.indices = parts->indices;
    add_box(&shape, 0, vec(0.0f, plan->half.y - plan->top, 0.0f), vec(plan->half.x, plan->top, plan->half.z));
    leg = vec(plan->leg, plan->half.y - plan->top, plan->leg);
    for (i = 0; i < 4u; ++i) {
        foot.x = (i & 1u ? 1.0f : -1.0f) * (plan->half.x - plan->leg);
        foot.y = -plan->top;
        foot.z = (i & 2u ? 1.0f : -1.0f) * (plan->half.z - plan->leg);
        add_box(&shape, 1u + i, foot, leg);
    }
    for (y = 0; y < PAINT_SIDE; ++y)
        for (x = 0; x < PAINT_SIDE; ++x) grain(x, y, &parts->pixels[(y * PAINT_SIDE + x) * 4u]);
    return FOUNDRY_OK;
}

static void start_carpentry(void)
{
    BenchPlan plan;
    FoundryJobDesc job;
    plan.half = bench_half;
    plan.top = 0.03f;
    plan.leg = 0.035f;
    memset(&job, 0, sizeof job);
    job.size = (uint32_t)sizeof job;
    job.after_ticks = 30u; /* seen on the thirtieth tick from now, on every machine */
    job.run = make_bench;
    job.input = &plan;
    job.input_size = sizeof plan;
    job.output_size = sizeof(BenchParts);
    if (!made(api->job_start(owner, &job, &carpentry), "bench job")) carpentry.bits = 0;
}

/* A band of colour across the bench, over whatever was in its place. The strokes go round eight
 * places, so what shows depends on their count alone and a load can paint it again. */
static void paint_band(uint32_t stroke, FoundryBool bare)
{
    static const uint8_t colours[5][3] = {{196, 62, 52}, {232, 178, 60}, {70, 150, 92}, {64, 112, 190}, {222, 214, 196}};
    uint8_t band[PAINT_SIDE * 8u * 4u];
    const uint8_t *colour = colours[stroke % 5u];
    const uint32_t top = 4u + stroke % 8u * 16u;
    uint32_t x, y, c;
    if (paint.bits == 0) return;
    for (y = 0; y < 8u; ++y)
        for (x = 0; x < PAINT_SIDE; ++x) {
            uint8_t *pixel = &band[(y * PAINT_SIDE + x) * 4u];
            grain(x, top + y, pixel);
            if (bare) continue;
            /* Ragged at both ends, and thin at its edges. */
            if (x < 6u + scatter(y, stroke) % 9u || x > 120u - scatter(stroke, y) % 9u) continue;
            for (c = 0; c < 3u; ++c)
                pixel[c] = (uint8_t)((colour[c] * (y == 0 || y == 7u ? 1u : 5u) + pixel[c]) / (y == 0 || y == 7u ? 2u : 6u));
        }
    (void)api->runtime_texture_write(paint, 0, top, PAINT_SIDE, 8u, band, sizeof band);
}

static void paint_stroke(uint32_t stroke) { paint_band(stroke, FOUNDRY_FALSE); }

/* The whole bench as `strokes` strokes left it: the last eight, and bare wood where none were. */
static void paint_again(uint32_t strokes)
{
    uint32_t s = strokes > 8u ? strokes - 8u : 0u, i;
    for (i = 0; i < 8u; ++i) paint_band(s + i, s + i >= strokes);
}

static FoundryResult raise_mesh(const Shape *shape, uint32_t boxes, FoundryRuntimeMesh *mesh)
{
    FoundryRuntimeMeshDesc desc;
    memset(&desc, 0, sizeof desc);
    desc.size = (uint32_t)sizeof desc;
    desc.positions = shape->positions;
    desc.normals = shape->normals;
    desc.uvs = (const float(*)[2])shape->uvs;
    desc.indices = shape->indices;
    desc.vertex_count = boxes * BOX_VERTICES;
    desc.index_count = boxes * BOX_INDICES;
    return api->runtime_mesh_create(owner, &desc, mesh);
}

static FoundryResult show(FoundryRuntimeMesh mesh, FoundryRuntimeMaterial material, FoundryVec3 where, FoundryInstance *out)
{
    const FoundryMat4 world = at(where);
    FoundryMaterialRef ref;
    memset(&ref, 0, sizeof ref);
    ref.runtime = material;
    return api->render3d_instance_create_mesh(owner, mesh, &ref, 1u, &world, out);
}

/* The bench, on the tick its job was promised for: the simulation asked, so it is the same tick on
 * every machine whenever the other thread was done. */
static void collect_bench(const Memory *memory)
{
    FoundryJobStatus status;
    if (carpentry.bits == 0) return;
    memset(&status, 0, sizeof status);
    status.size = (uint32_t)sizeof status;
    if (api->job_poll(carpentry, &status) != FOUNDRY_OK || status.state == FOUNDRY_WORK_PENDING) return;
    if (status.state == FOUNDRY_WORK_SUCCEEDED) {
        /* Borrowed until the job is released. `const` ends at the table: it reads and copies. */
        BenchParts *parts = (BenchParts *)(uintptr_t)status.output;
        FoundryRuntimeTextureDesc image;
        FoundryRuntimeMaterialDesc look = foundry_runtime_material();
        Shape shape;
        shape.positions = parts->positions;
        shape.normals = parts->normals;
        shape.uvs = parts->uvs;
        shape.indices = parts->indices;
        memset(&image, 0, sizeof image);
        image.size = (uint32_t)sizeof image;
        image.width = image.height = PAINT_SIDE;
        image.wrap = FOUNDRY_WRAP_CLAMP;
        image.pixels = parts->pixels;
        image.pixel_bytes = sizeof parts->pixels;
        if (!made(api->runtime_texture_create(owner, &image, &paint), "paint")) paint.bits = 0;
        look.shading = id("foundry:shading.lit");
        look.roughness = 0.7f;
        look.base_color_texture.runtime = paint;
        if (!paint.bits) look.base_color[1] = 0.6f, look.base_color[2] = 0.35f;
        if (made(api->runtime_material_create(owner, &look, &wood), "bench's material") &&
            made(raise_mesh(&shape, BENCH_BOXES, &bench_mesh), "bench's mesh"))
            (void)made(show(bench_mesh, wood, bench_at, &bench), "bench");
        paint_again(memory->strokes);
    } else say(FOUNDRY_LOG_WARN, "tinker: the bench's job failed");
    (void)api->job_release(carpentry);
    carpentry.bits = 0;
}

/* -- the forge --------------------------------------------------------------------------- */

static FoundryRuntimeMaterialDesc iron_at(uint32_t heat)
{
    FoundryRuntimeMaterialDesc look = foundry_runtime_material();
    look.shading = id("foundry:shading.lit");
    look.base_color[0] = 0.09f;
    look.base_color[1] = 0.085f;
    look.base_color[2] = 0.08f;
    look.roughness = 0.6f;
    look.emissive[0] = 1.0f;
    look.emissive[1] = 0.25f;
    look.emissive[2] = 0.05f;
    look.emissive_strength = 60.0f * (float)heat / (float)HEAT_STEPS;
    return look;
}
static FoundryLight3DDesc glow_at(uint32_t heat)
{
    FoundryLight3DDesc light;
    memset(&light, 0, sizeof light);
    light.size = (uint32_t)sizeof light;
    light.kind = 1;
    light.color = vec(1.0f, 0.42f, 0.14f);
    light.intensity = 8.0f + 60.0f * (float)heat / (float)HEAT_STEPS;
    light.range = 3.0f;
    light.position = vec(forge_at.x, 1.0f, forge_at.z - 0.1f);
    light.rotation.w = 1.0f;
    return light;
}

/* Heat shows in sixteen steps, so a tick that changes nothing costs nothing. */
static void show_heat(uint32_t heat)
{
    const uint32_t level = heat * HEAT_STEPS / HEAT_MOST;
    if (level == shown_heat) return;
    shown_heat = level;
    if (iron.bits) {
        const FoundryRuntimeMaterialDesc look = iron_at(level);
        (void)api->runtime_material_set(iron, &look);
    }
    if (glow.bits) {
        const FoundryLight3DDesc light = glow_at(level);
        (void)api->render3d_light_set_ex(glow, &light);
    }
}

static void clank(void)
{
    FoundryPlayDesc play = foundry_play(id("tinker:sounds.clank"));
    FoundryVoice voice;
    play.spatial = FOUNDRY_TRUE;
    play.position = vec(forge_at.x, forge_at.y * 2.0f, forge_at.z);
    play.pitch = 0.7f;
    (void)api->audio_play_ex(owner, &play, &voice); /* over the voices it may have, this one is not heard */
    if (strike.bits && api->particles_stop(strike) == FOUNDRY_OK) (void)api->particles_play(strike);
}

/* -- the cart ---------------------------------------------------------------------------- */

/* Where it is after `ticks`: along the wall, a wait, back and a wait. From its ticks alone, so a save
 * keeps one number. */
static FoundryPose3D cart_pose(uint32_t ticks)
{
    const uint32_t half = CART_TRAVEL + CART_WAIT;
    const uint32_t t = ticks % (2u * half);
    const uint32_t leg = t % half;
    float along = leg >= CART_TRAVEL ? 1.0f : (float)leg / (float)CART_TRAVEL;
    FoundryPose3D pose;
    along = along * along * (3.0f - 2.0f * along);
    if (t >= half) along = 1.0f - along;
    memset(&pose, 0, sizeof pose);
    pose.position = vec(CART_FROM + (CART_TO - CART_FROM) * along, cart_half.y, CART_Z);
    pose.rotation.w = 1.0f;
    return pose;
}

static void roll_cart(Memory *memory, FoundryBool jumped)
{
    FoundryPose3D pose;
    FoundryBodyMove3D moved;
    FoundryCharacter crushed[4];
    FoundryMat4 world;
    if (cart_body.bits == 0) return;
    memory->cart = (memory->cart + 1u) % (2u * (CART_TRAVEL + CART_WAIT));
    pose = cart_pose(memory->cart);
    if (jumped) (void)api->physics3d_body_set_pose(cart_body, &pose);
    else {
        memset(&moved, 0, sizeof moved);
        moved.size = (uint32_t)sizeof moved;
        if (api->physics3d_body_move(cart_body, &pose, crushed, COUNT(crushed), &moved) == FOUNDRY_OK && moved.crushed_total)
            say(FOUNDRY_LOG_INFO, "tinker: mind the cart");
    }
    world = at(pose.position);
    if (cart.bits) (void)api->render3d_instance_set_world(cart, &world);
}

/* -- the shop's furniture, at init ------------------------------------------------------- */

static FoundryBody3D solid(FoundryVec3 where, FoundryVec3 half, int32_t kind, const char *what)
{
    FoundryBody3DDescEx desc = foundry_body3d();
    FoundryBody3D out;
    desc.kind = kind;
    desc.shape.kind = FOUNDRY_SHAPE_BOX;
    desc.shape.half_extents = half;
    desc.pose.position = where;
    desc.surface = id("sandbox3d:surface.wood");
    if (!made(api->physics3d_body_create_ex(owner, &desc, &out), what)) out.bits = 0;
    return out;
}

static void furnish(void)
{
    FoundryVec3 positions[2u * BOX_VERTICES], normals[2u * BOX_VERTICES];
    float uvs[2u * BOX_VERTICES][2];
    uint32_t indices[2u * BOX_INDICES];
    Shape shape;
    FoundryRuntimeMaterialDesc look;
    FoundryLight3DDesc light;
    FoundryMat4 world;
    FoundryPlayDesc play;
    FoundryFadeDesc fade;
    FoundryResult result;
    const FoundryPose3D start = cart_pose(0);

    shape.positions = positions;
    shape.normals = normals;
    shape.uvs = uvs;
    shape.indices = indices;

    bench_body = solid(bench_at, bench_half, 0, "bench to lean on");
    forge_body = solid(forge_at, forge_half, 0, "forge to lean on");
    cart_body = solid(start.position, cart_half, 1, "cart to ride");

    /* The forge: a block with a hearth on it. */
    add_box(&shape, 0, vec(0.0f, -0.04f, 0.0f), vec(forge_half.x, forge_half.y - 0.04f, forge_half.z));
    add_box(&shape, 1, vec(0.0f, forge_half.y - 0.04f, 0.0f), vec(forge_half.x * 0.8f, 0.04f, forge_half.z * 0.8f));
    look = iron_at(0);
    if (made(api->runtime_material_create(owner, &look, &iron), "forge's material") &&
        made(raise_mesh(&shape, 2u, &forge_mesh), "forge's mesh"))
        (void)made(show(forge_mesh, iron, forge_at, &forge), "forge");

    /* The cart: a deck to stand on. */
    if (cart_body.bits) {
        add_box(&shape, 0, vec(0.0f, 0.0f, 0.0f), cart_half);
        look = foundry_runtime_material();
        look.shading = id("foundry:shading.lit");
        look.base_color[0] = 0.12f;
        look.base_color[1] = 0.3f;
        look.base_color[2] = 0.33f;
        look.roughness = 0.5f;
        if (made(api->runtime_material_create(owner, &look, &planks), "cart's material") &&
            made(raise_mesh(&shape, 1u, &cart_mesh), "cart's mesh"))
            (void)made(show(cart_mesh, planks, start.position, &cart), "cart");
    }

    /* A lamp over the shop. It asks to cast, and lights without it when it may not. */
    memset(&light, 0, sizeof light);
    light.size = (uint32_t)sizeof light;
    light.kind = 2;
    light.color = vec(1.0f, 0.84f, 0.62f);
    light.intensity = 160.0f;
    light.range = 5.0f;
    light.inner_cone = 0.5f;
    light.outer_cone = 0.85f;
    light.position = vec(-1.9f, 2.4f, 1.6f);
    light.rotation.x = -0.70710678f;
    light.rotation.w = 0.70710678f;
    light.source_radius = 0.04f;
    light.casts_shadow = FOUNDRY_TRUE;
    result = api->render3d_light_create_ex(owner, &light, &lamp);
    if (result == FOUNDRY_ERR_REFUSED || result == FOUNDRY_ERR_LIMIT) {
        (void)made(result, "shadow under the lamp");
        light.casts_shadow = FOUNDRY_FALSE;
        result = api->render3d_light_create_ex(owner, &light, &lamp);
    }
    if (!made(result, "lamp")) lamp.bits = 0;
    light = glow_at(0);
    if (!made(api->render3d_light_create_ex(owner, &light, &glow), "forge light")) glow.bits = 0;

    world = at(vec(forge_at.x, forge_at.y * 2.0f, forge_at.z));
    if (!made(api->particles_create(owner, id("tinker:effects.embers"), &world, 1u, &embers), "embers")) embers.bits = 0;
    if (!made(api->particles_create(owner, id("tinker:effects.strike"), &world, 2u, &strike), "sparks")) strike.bits = 0;
    else (void)api->particles_stop(strike);

    play = foundry_play(id("tinker:sounds.hum"));
    play.looping = play.spatial = FOUNDRY_TRUE;
    play.position = forge_at;
    play.gain = 0.5f;
    play.envelope = 0.0f;
    if (made(api->audio_play_ex(owner, &play, &hum), "hum")) {
        memset(&fade, 0, sizeof fade);
        fade.size = (uint32_t)sizeof fade;
        fade.what = FOUNDRY_FADE_ENVELOPE;
        fade.to = 1.0f;
        fade.frames = 48000u;
        (void)api->audio_voice_fade(hum, &fade);
    } else hum.bits = 0;
}

/* The floor to walk on, less the shop's own furniture, the cart's whole way, and the room's
 * pot with the gap behind it, where somebody else may have put something the recipe does not know. */
static void survey(void)
{
    FoundryNavBox boxes[4];
    memset(boxes, 0, sizeof boxes);
    boxes[0].half_extents = bench_half;
    boxes[0].pose.position = bench_at;
    boxes[1].half_extents = forge_half;
    boxes[1].pose.position = forge_at;
    boxes[2].half_extents = vec((CART_TO - CART_FROM) * 0.5f + cart_half.x, 0.4f, cart_half.z);
    boxes[2].pose.position = vec((CART_TO + CART_FROM) * 0.5f, 0.4f, CART_Z);
    boxes[3].half_extents = vec(0.8f, 0.4f, 0.35f);
    boxes[3].pose.position = vec(-2.15f, 0.4f, 1.65f);
    boxes[0].pose.rotation.w = boxes[1].pose.rotation.w = boxes[2].pose.rotation.w = boxes[3].pose.rotation.w = 1.0f;
    if (!made(api->nav_mesh_build(owner, id("tinker:nav.floor"), boxes, COUNT(boxes), 60u, &ground), "way to walk")) ground.bits = 0;
}

/* -- who else is here -------------------------------------------------------------------- */

/* Everybody else near the tinker, the player among them, as agents that go nowhere: the crowd then
 * walks the tinker around them. Asked of the collision world each tick, so a system may. */
#define PASSERS 7u
static struct Passer {
    uint64_t body;
    FoundryNavAgent agent;
    FoundryBool seen;
} passers[PASSERS];
#define TINKER_USER 0x74696e6b6572ull

static void notice(FoundryVec3 feet)
{
    FoundryShape3D reach;
    FoundryPose3D centre;
    FoundryFilter3D filter;
    FoundryOverlap3D near[32];
    uint32_t count = 0, total = 0, i, k;
    memset(&reach, 0, sizeof reach);
    reach.kind = FOUNDRY_SHAPE_SPHERE;
    reach.radius = 1.6f;
    memset(&centre, 0, sizeof centre);
    centre.position = vec(feet.x, feet.y + 0.9f, feet.z);
    centre.rotation.w = 1.0f;
    memset(&filter, 0, sizeof filter);
    filter.mask = 3u;
    if (api->physics3d_overlap(&reach, &centre, &filter, near, COUNT(near), &count, &total) != FOUNDRY_OK) return;
    for (k = 0; k < PASSERS; ++k) passers[k].seen = FOUNDRY_FALSE;
    for (i = 0; i < count; ++i) {
        FoundryBody3DDesc desc;
        FoundryNavAgentDesc agent;
        FoundryVec3 stands;
        struct Passer *slot = NULL;
        if (near[i].user == TINKER_USER) continue;
        if (api->physics3d_body_get(near[i].body, &desc) != FOUNDRY_OK) continue;
        /* Upright, and moved by somebody: a person, not a pillar. */
        if (desc.kind != 1 || desc.shape.kind != FOUNDRY_SHAPE_CAPSULE) continue;
        stands = desc.pose.position;
        stands.y -= desc.shape.half_height + desc.shape.radius;
        for (k = 0; k < PASSERS; ++k)
            if (passers[k].body == near[i].body.bits) slot = &passers[k];
        for (k = 0; slot == NULL && k < PASSERS; ++k)
            if (passers[k].body == 0) slot = &passers[k];
        if (slot == NULL) return;
        if (slot->body == 0) {
            agent = foundry_nav_agent();
            agent.radius = desc.shape.radius;
            if (api->nav_crowd_add(crowd, &agent, stands, &slot->agent) != FOUNDRY_OK) continue;
            slot->body = near[i].body.bits;
        } else (void)api->nav_crowd_place(crowd, slot->agent, stands);
        slot->seen = FOUNDRY_TRUE;
    }
    for (k = 0; k < PASSERS; ++k)
        if (passers[k].body != 0 && !passers[k].seen) {
            (void)api->nav_crowd_remove(crowd, passers[k].agent);
            passers[k].body = 0;
        }
}

/* -- the tinker -------------------------------------------------------------------------- */

static Memory *memory_now(void)
{
    void *bytes = NULL;
    uint32_t size = 0;
    if (api->mod_storage_bytes(owner, &bytes, &size) != FOUNDRY_OK || size != sizeof(Memory)) return NULL;
    return (Memory *)bytes;
}
static Work *work_of(FoundryEntity figure)
{
    void *bytes = NULL;
    uint32_t size = 0;
    if (api->world_component_bytes(owner, figure, work_type, &bytes, &size) != FOUNDRY_OK || size != sizeof(Work)) return NULL;
    return (Work *)bytes;
}

static FoundryTransform stands(FoundryVec3 feet, float yaw)
{
    FoundryTransform t;
    t.translation = feet;
    t.rotation = turned(yaw);
    t.scale = vec(1.0f, 1.0f, 1.0f);
    return t;
}

/* The entity a save keeps: a place, an animator and the work. Not in foundry_mod_init, because a
 * world takes component types only until its first entity, and another mod may have some. */
static FoundryResult make_figure(Memory *memory)
{
    const FoundryTransform start = stands(stations[BENCH].stand, stations[BENCH].yaw);
    FoundryEntity figure;
    FoundryResult result = api->world_create_entity(&figure);
    Work work;
    if (result != FOUNDRY_OK) return result;
    memset(&work, 0, sizeof work);
    work.busy = stations[BENCH].work;
    work.yaw = stations[BENCH].yaw;
    result = api->world_transform_set(figure, &start);
    if (result == FOUNDRY_OK) result = api->animator_add(figure, id("sandbox3d:walker.set"), id("tinker:machine.figure"));
    if (result == FOUNDRY_OK) result = api->world_add_component(figure, work_type, &work, (uint32_t)sizeof work);
    if (result != FOUNDRY_OK) {
        (void)api->world_destroy_entity(figure);
        return result;
    }
    memory->figure = figure.bits;
    return FOUNDRY_OK;
}

/* What the entity needs that no save holds: a body, somebody drawn, and a place in the crowd. Again
 * after every load, since the figure is then somewhere else. */
static FoundryBool dress(FoundryEntity figure, FoundryVec3 feet)
{
    const FoundryMat4 within = at(vec(0.0f, 0.0f, 0.0f));
    if (body.bits == 0) {
        FoundryCharacterConfigEx config;
        memset(&config, 0, sizeof config);
        config.size = (uint32_t)sizeof config;
        config.config.radius = 0.22f;
        config.config.height = 1.7f;
        config.config.max_slope = PI * 0.25f;
        config.config.step_height = 0.35f;
        config.config.snap_distance = 0.3f;
        config.config.max_move = 1.0f;
        config.config.layer = 2u; /* the sandbox's figures', which the player walks through */
        config.config.mask = 1u;
        if (!made(api->physics3d_character_create_ex(owner, &config, feet, TINKER_USER, &body), "body for the tinker")) {
            body.bits = 0;
            return FOUNDRY_FALSE;
        }
        if (!made(api->render3d_instance_create_ex(owner, id("sandbox3d:models.walker"), &within, &drawn), "tinker to look at")) drawn.bits = 0;
    } else (void)api->physics3d_character_set_feet(body, feet);
    if (drawn.bits) (void)api->render3d_instance_follow(owner, drawn, figure);
    return FOUNDRY_TRUE;
}

/* On the mesh's own tick, or after a load: the tinker among the crowd, where they stand. */
static void join(FoundryVec3 feet, const Work *work)
{
    FoundryNavAgentDesc one = foundry_nav_agent();
    if (crowd.bits == 0) {
        FoundryNavMeshState state;
        FoundryNavCrowdDesc many = foundry_nav_crowd();
        if (ground.bits == 0) return;
        memset(&state, 0, sizeof state);
        state.size = (uint32_t)sizeof state;
        if (api->nav_mesh_state(ground, &state) != FOUNDRY_OK || state.state == FOUNDRY_WORK_PENDING) return;
        many.max_agents = 1u + PASSERS;
        if (state.state == FOUNDRY_WORK_FAILED || !made(api->nav_crowd_create(owner, ground, &many, &crowd), "crowd to walk in")) {
            crowd.bits = 0;
            ground.bits = 0;
            return;
        }
    }
    if (walker.bits) (void)api->nav_crowd_remove(crowd, walker);
    one.radius = 0.25f;
    one.speed = 1.0f;
    one.arrival_radius = 0.12f;
    if (!made(api->nav_crowd_add(crowd, &one, feet, &walker), "place in the crowd")) {
        walker.bits = 0;
        return;
    }
    if (work->busy == 0) (void)api->nav_crowd_set_target(crowd, walker, stations[work->station].stand);
}

static void leave_for(Work *work, uint32_t station)
{
    work->station = station;
    work->busy = work->walked = 0;
    if (walker.bits) (void)api->nav_crowd_set_target(crowd, walker, stations[station].stand);
}

static void arrive(Work *work, Memory *memory)
{
    work->busy = stations[work->station].work;
    ++work->visits;
    if (work->station == BENCH) paint_stroke(memory->strokes++);
    if (walker.bits) (void)api->nav_crowd_clear_target(crowd, walker);
}

/* Legs to the floor under them. The mod looks and the host bends. */
static void plant_feet(void)
{
    FoundryFootProbe probes[FOUNDRY_ANIMATOR_MAX_LEGS];
    FoundryFootGround found[FOUNDRY_ANIMATOR_MAX_LEGS];
    FoundryFilter3D filter;
    uint32_t count = 0, i;
    if (api->render3d_instance_foot_probes(drawn, probes, FOUNDRY_ANIMATOR_MAX_LEGS, &count) != FOUNDRY_OK) return;
    memset(&filter, 0, sizeof filter);
    filter.mask = 1u;
    memset(found, 0, sizeof found);
    for (i = 0; i < count; ++i) {
        FoundryHit3DEx hit;
        FoundryBool any = FOUNDRY_FALSE;
        memset(&hit, 0, sizeof hit);
        hit.size = (uint32_t)sizeof hit;
        if (api->physics3d_raycast_ex(probes[i].origin, probes[i].direction, probes[i].distance, &filter, &hit, &any) != FOUNDRY_OK) return;
        found[i].hit = any;
        found[i].point = hit.point;
        found[i].normal = hit.surface_normal;
    }
    (void)api->render3d_instance_feet(drawn, found, count, FOUNDRY_TRUE);
}

/* The camera is where the player looks from, and only the picture hears of it. */
static void look_up(FoundryVec3 feet)
{
    FoundryCamera3D camera;
    float x, z;
    memset(&camera, 0, sizeof camera);
    if (api->render3d_camera_get(&camera) != FOUNDRY_OK) return;
    x = camera.position.x - feet.x;
    z = camera.position.z - feet.z;
    (void)api->render3d_instance_aim(drawn, str("head"), x * x + z * z < 9.0f ? &camera.position : NULL);
}

static float toward(float from, float to, float most)
{
    float by = to - from;
    while (by > PI) by -= 2.0f * PI;
    while (by < -PI) by += 2.0f * PI;
    by = by > most ? most : by < -most ? -most : by;
    from += by;
    while (from > PI) from -= 2.0f * PI;
    while (from < -PI) from += 2.0f * PI;
    return from;
}

static void walk(FoundryEntity figure, Work *work, Memory *memory, float dt)
{
    FoundryNavWish wish;
    FoundryCharacterMoveEx moved;
    FoundryTransform place;
    FoundryActionState call;
    float speed = 0.0f;
    FoundryVec3 step = vec(0.0f, -3.0f * dt, 0.0f);

    if (api->world_transform_get(figure, &place) != FOUNDRY_OK) return;
    if (api->input_action(id("tinker:action.call"), &call) == FOUNDRY_OK && call.pressed && work->station != LOOKOUT) {
        say(FOUNDRY_LOG_INFO, "tinker: coming");
        leave_for(work, LOOKOUT);
    }

    memset(&wish, 0, sizeof wish);
    wish.size = (uint32_t)sizeof wish;
    if (walker.bits) {
        notice(place.translation);
        if (api->nav_crowd_step(crowd, dt) == FOUNDRY_OK && api->nav_crowd_wish(crowd, walker, &wish) == FOUNDRY_OK) {
            step.x = wish.displacement.x;
            step.z = wish.displacement.z;
        }
    }
    memset(&moved, 0, sizeof moved);
    moved.size = (uint32_t)sizeof moved;
    if (api->physics3d_character_move_ex(body, step, &moved) != FOUNDRY_OK) return;
    if (walker.bits) (void)api->nav_crowd_place(crowd, walker, moved.move.feet);

    if (work->busy == 0) {
        speed = sqrtf(wish.velocity.x * wish.velocity.x + wish.velocity.z * wish.velocity.z);
        if (speed > 0.05f) work->yaw = toward(work->yaw, atan2f(-wish.velocity.x, -wish.velocity.z), 6.0f * dt);
        if (wish.state == FOUNDRY_NAV_AGENT_ARRIVED) arrive(work, memory);
        else if (walker.bits && ++work->walked > PATIENCE) leave_for(work, (work->station + 1u) % STATIONS);
    } else {
        work->yaw = toward(work->yaw, stations[work->station].yaw, 4.0f * dt);
        if (work->station == FORGE) {
            if (work->busy % CLANK_EVERY == 0) clank();
            if (work->heat < HEAT_MOST) ++work->heat;
        }
        /* With no crowd there is nowhere to go, and the work here never ends. */
        if (work->busy > 1u) --work->busy;
        else if (walker.bits) leave_for(work, (work->station + 1u) % STATIONS);
    }
    if (work->heat > 0 && (work->station != FORGE || work->busy == 0)) --work->heat;

    place = stands(moved.move.feet, work->yaw);
    (void)api->world_transform_set(figure, &place);
    (void)api->animator_param_set(figure, str("speed"), speed);
    (void)api->animator_param_set(figure, str("effort"), work->station == FORGE && work->busy ? 1.0f : 0.0f);
    if (drawn.bits) {
        plant_feet();
        look_up(moved.move.feet);
    }
}

static void tick(float dt)
{
    Memory *memory = memory_now();
    FoundryEntity figure;
    FoundryTransform place;
    FoundryBool alive = FOUNDRY_FALSE, loaded;
    Work *work;
    FoundryResult result;

    if (memory == NULL) return;
    /* A load replaces the storage and the world under the mod, without a word. */
    loaded = begun && memcmp(memory, &last_memory, sizeof last_memory) != 0;
    roll_cart(memory, loaded || !begun);
    if (loaded && carpentry.bits == 0) paint_again(memory->strokes);
    collect_bench(memory);

    if (!gone) {
        figure.bits = memory->figure;
        if (figure.bits == 0 || api->world_contains(figure, &alive) != FOUNDRY_OK || !alive) {
            result = make_figure(memory);
            if (!made(result, "tinker")) gone = FOUNDRY_TRUE;
            figure.bits = memory->figure;
            loaded = FOUNDRY_TRUE;
        }
    }
    if (!gone && api->world_has_component(figure, work_type, &alive) == FOUNDRY_OK && !alive) {
        /* A save made while this mod was away kept the figure and not the work. */
        Work fresh;
        memset(&fresh, 0, sizeof fresh);
        (void)api->world_add_component(figure, work_type, &fresh, (uint32_t)sizeof fresh);
        loaded = FOUNDRY_TRUE;
    }
    if (!gone && (work = work_of(figure)) != NULL && api->world_transform_get(figure, &place) == FOUNDRY_OK) {
        if (work->station >= STATIONS) work->station = BENCH; /* a save is a file, and anybody's */
        if (work->heat > HEAT_MOST) work->heat = HEAT_MOST;
        if (!isfinite(work->yaw) || fabsf(work->yaw) > PI) work->yaw = 0.0f;
        loaded = loaded || memcmp(work, &last_work, sizeof last_work) != 0;
        if (loaded) {
            char line[96];
            if (!dress(figure, place.translation)) gone = FOUNDRY_TRUE;
            if (begun && !gone) {
                (void)snprintf(line, sizeof line, "tinker: carried on from a save: %u visits, %u strokes", (unsigned)work->visits, (unsigned)memory->strokes);
                say(FOUNDRY_LOG_INFO, line);
            }
        }
        if (!gone && (loaded || walker.bits == 0)) join(place.translation, work);
        if (!gone) {
            walk(figure, work, memory, dt);
            show_heat(work->heat);
            last_work = *work;
        }
    }
    present = !gone;
    last_memory = *memory;
    begun = FOUNDRY_TRUE;
}

static void update(void *ctx, const FoundryStep *step)
{
    const FoundryResult scope = api->scope_begin(str("tinker.system")); /* what the sample's report times */
    (void)ctx;
    tick((float)step->delta_ns * 1.0e-9f);
    if (scope == FOUNDRY_OK) (void)api->scope_end();
}

/* -- the panel --------------------------------------------------------------------------- */

static const char *const grants[] = {"camera", "pointer", "look", "music", "mix", "shadows",
                                     "input_contexts", "bindings", "rumble", "audio_outputs", "language"};
static FoundryUiScreen screen;
static FoundryBool has_camera, has_look, has_mix, has_pointer, walk_off;
static float orbit, fanfare;      /* seconds */
static const char *note;          /* a key of the words, or NULL */
static char speaker[96];          /* the player's own name for it: shown, and kept nowhere else */
static char allowed[256];         /* the grants, in words */
static char allowed_in[16];       /* and the language they were put in */

static FoundryBool granted(FoundryGrant grant)
{
    FoundryBool yes = FOUNDRY_FALSE;
    return api->mod_granted(owner, grant, &yes) == FOUNDRY_OK && yes;
}

/* What to tell the player about an answer. A refusal is one of two things, and the grant tells them apart. */
static const char *words_for(FoundryResult result, FoundryGrant grant)
{
    switch (result) {
    case FOUNDRY_OK: return "done";
    case FOUNDRY_ERR_REFUSED: return granted(grant) ? "held" : "refused";
    case FOUNDRY_ERR_LIMIT: return "limit";
    case FOUNDRY_ERR_ALREADY_EXISTS: return "taken";
    default: return "missing";
    }
}

static FoundryStr words(const char *key, const FoundryStringArg *args, uint32_t count, char *buffer, size_t capacity)
{
    FoundryStr out;
    uint64_t length = 0;
    out.ptr = (const uint8_t *)buffer;
    out.len = api->string_format(id("tinker:words"), str(key), args, count, (uint8_t *)buffer, capacity, &length) == FOUNDRY_OK ? length : 0u;
    return out;
}

/* Takes a hold for a switch, or gives it back. What it changed ends with it. */
static FoundryResult switch_hold(FoundryGrant grant, FoundryBool *on)
{
    FoundryResult result = FOUNDRY_OK;
    if (*on) {
        (void)api->mod_hold_release(owner, grant);
        *on = FOUNDRY_FALSE;
        return FOUNDRY_OK;
    }
    result = api->mod_hold_acquire(owner, grant);
    *on = result == FOUNDRY_OK;
    return result;
}

/* The shop, from slowly around it. While this has the camera the walk is switched off, if it may be,
 * so that nobody steers a body they cannot see. */
static void press_camera(void)
{
    note = words_for(switch_hold(FOUNDRY_GRANT_CAMERA, &has_camera), FOUNDRY_GRANT_CAMERA);
    if (has_camera) walk_off = api->input_context_set(owner, id("sandbox3d:context.play"), FOUNDRY_FALSE) == FOUNDRY_OK;
}
static void hold_camera(float delta)
{
    const FoundryVec3 target = {-1.7f, 0.5f, 1.9f};
    FoundryCamera3D camera;
    float x, y, z, yaw, pitch;
    if (has_camera) {
        orbit += delta;
        memset(&camera, 0, sizeof camera);
        camera.position = vec(0.3f + 0.15f * sinf(orbit * 0.4f), 2.6f, 0.8f + 0.25f * cosf(orbit * 0.4f));
        x = target.x - camera.position.x;
        y = target.y - camera.position.y;
        z = target.z - camera.position.z;
        yaw = atan2f(-x, -z) * 0.5f;
        pitch = atan2f(y, sqrtf(x * x + z * z)) * 0.5f;
        camera.rotation.x = cosf(yaw) * sinf(pitch);
        camera.rotation.y = sinf(yaw) * cosf(pitch);
        camera.rotation.z = -sinf(yaw) * sinf(pitch);
        camera.rotation.w = cosf(yaw) * cosf(pitch);
        camera.fov_y = 1.0f;
        camera.near = 0.05f;
        camera.far = 200.0f;
        /* The host may take a hold back at any time, and this is how a mod learns. */
        if (api->render3d_camera_set(owner, &camera) != FOUNDRY_OK) has_camera = FOUNDRY_FALSE;
    }
    if (!has_camera && walk_off) {
        (void)api->input_context_set(owner, id("sandbox3d:context.play"), FOUNDRY_TRUE);
        walk_off = FOUNDRY_FALSE;
    }
}
static void press_look(void)
{
    FoundryResult result = switch_hold(FOUNDRY_GRANT_LOOK, &has_look);
    if (has_look) result = api->frame_tone_set(owner, id("tinker:tones.forge"));
    note = words_for(result, FOUNDRY_GRANT_LOOK);
}
static void press_mix(void)
{
    FoundryResult result = switch_hold(FOUNDRY_GRANT_MIX, &has_mix);
    if (has_mix) result = api->audio_effect_set(owner, id("sandbox3d:bus.world"), 0u, id("tinker:fx.blanket"), 24000u);
    note = words_for(result, FOUNDRY_GRANT_MIX);
}
static void press_pointer(void)
{
    FoundryResult result = switch_hold(FOUNDRY_GRANT_POINTER, &has_pointer);
    if (has_pointer) result = api->pointer_capture_set(owner, FOUNDRY_FALSE);
    note = words_for(result, FOUNDRY_GRANT_POINTER);
}
static void press_music(void)
{
    FoundryResult result = api->mod_hold_acquire(owner, FOUNDRY_GRANT_MUSIC);
    if (result == FOUNDRY_OK) {
        result = api->music_stinger(owner, id("tinker:music.done"));
        fanfare = 6.0f; /* and then the music is the game's again */
    }
    note = words_for(result, FOUNDRY_GRANT_MUSIC);
}
static void press_rumble(void)
{
    uint32_t slots = 0, slot;
    FoundryResult result = api->input_gamepad_slots(&slots);
    for (slot = 0; result == FOUNDRY_OK && slot < slots; ++slot) {
        result = api->input_rumble(owner, slot, 0.4f, 0.7f, 400u);
        if (result != FOUNDRY_ERR_NOT_FOUND) break;
        if (slot + 1u < slots) result = FOUNDRY_OK;
    }
    note = words_for(result, FOUNDRY_GRANT_RUMBLE);
}

/* The label of the key that calls, as the player's own keyboard has it. */
static FoundryStr call_key(void)
{
    FoundryBinding binding;
    FoundryStr name, label = str("?");
    uint32_t key;
    if (api->input_action_binding(id("tinker:action.call"), 0u, &binding) != FOUNDRY_OK || binding.source.len < 5u) return label;
    name.ptr = binding.source.ptr + 4;
    name.len = binding.source.len - 4u;
    if (api->input_key_from_name(name, &key) == FOUNDRY_OK) (void)api->input_key_label(key, &label);
    return label;
}
static void press_key(void)
{
    FoundryBinding now, next;
    FoundryBindingChange change;
    const FoundryBool on_q = api->input_action_binding(id("tinker:action.call"), 0u, &now) == FOUNDRY_OK && now.source.len == 5u && now.source.ptr[4] == 'q';
    next = foundry_binding(str(on_q ? "key.x" : "key.q"));
    memset(&change, 0, sizeof change);
    change.size = (uint32_t)sizeof change;
    note = words_for(api->input_binding_set(owner, id("tinker:action.call"), &next, 1u, &change), FOUNDRY_GRANT_BINDINGS);
}
static void press_output(void)
{
    uint32_t count = 0, chosen = 0;
    FoundryStr name;
    FoundryResult result = api->audio_output_count(owner, &count, &chosen);
    if (result == FOUNDRY_OK) {
        chosen = chosen == FOUNDRY_AUDIO_OUTPUT_DEFAULT ? 0u : chosen + 1u;
        if (chosen >= count) chosen = FOUNDRY_AUDIO_OUTPUT_DEFAULT;
        speaker[0] = 0;
        if (chosen != FOUNDRY_AUDIO_OUTPUT_DEFAULT && api->audio_output_name(owner, chosen, &name) == FOUNDRY_OK && name.len < sizeof speaker) {
            memcpy(speaker, name.ptr, (size_t)name.len);
            speaker[name.len] = 0;
        }
        result = api->audio_output_choose(owner, chosen);
    }
    note = result != FOUNDRY_OK ? words_for(result, FOUNDRY_GRANT_AUDIO_OUTPUTS) : speaker[0] ? "speaker" : "speaker_any";
}
static void press_language(void)
{
    FoundryStr now;
    FoundryResult result = api->locale_current(&now);
    if (result == FOUNDRY_OK)
        result = api->locale_choose(owner, str(now.len >= 2u && memcmp(now.ptr, "pl", 2) == 0 ? "en" : "pl"));
    note = words_for(result, FOUNDRY_GRANT_LANGUAGE);
}

static const struct Button {
    const char *node;
    void (*press)(void);
    const FoundryBool *on; /* for one with two faces */
} buttons[] = {
    {"camera", press_camera, &has_camera}, {"look", press_look, &has_look}, {"mix", press_mix, &has_mix},
    {"pointer", press_pointer, &has_pointer}, {"music", press_music, NULL}, {"rumble", press_rumble, NULL},
    {"key", press_key, NULL}, {"output", press_output, NULL}, {"language", press_language, NULL},
};

/* What was granted, put into words once a language. */
static FoundryStr allowances(void)
{
    FoundryStr now;
    char list[200], key[40], word[48];
    FoundryStringArg arg;
    size_t used = 0;
    uint32_t i;
    if (api->locale_current(&now) != FOUNDRY_OK || now.len >= sizeof allowed_in) now.len = 0;
    if (allowed[0] && strlen(allowed_in) == now.len && memcmp(allowed_in, now.ptr, (size_t)now.len) == 0) return str(allowed);
    if (now.len) memcpy(allowed_in, now.ptr, (size_t)now.len);
    allowed_in[now.len] = 0;
    list[0] = 0;
    for (i = 0; i < COUNT(grants); ++i) {
        FoundryStr said;
        if (!granted((FoundryGrant)(i + 1u))) continue;
        (void)snprintf(key, sizeof key, "%s_grant", grants[i]);
        said = words(key, NULL, 0, word, sizeof word);
        if (used + said.len + 3u > sizeof list) break;
        if (used) {
            memcpy(list + used, ", ", 2);
            used += 2u;
        }
        memcpy(list + used, said.ptr, (size_t)said.len);
        used += (size_t)said.len;
        list[used] = 0;
    }
    arg = foundry_arg_string(str("list"), str(list));
    allowed[words(used ? "granted" : "nothing", &arg, 1u, allowed, sizeof allowed - 1u).len] = 0;
    return str(allowed);
}

static void draw(void *ctx, const FoundryFrame *frame)
{
    static const char *const places[STATIONS] = {"bench", "forge", "you"};
    char line[320];
    FoundryStringArg args[3];
    FoundryBool pressed;
    uint32_t i;
    (void)ctx;

    hold_camera(frame->delta);
    if (fanfare > 0.0f && (fanfare -= frame->delta) <= 0.0f) (void)api->mod_hold_release(owner, FOUNDRY_GRANT_MUSIC);
    if (screen.bits == 0 || api->ui_screen_begin(screen) != FOUNDRY_OK) return;

    args[0] = foundry_arg_string(str("busy"), str(last_work.busy ? "yes" : "no"));
    args[1] = foundry_arg_string(str("where"), str(places[last_work.station]));
    args[2] = foundry_arg_int(str("strokes"), (int64_t)last_memory.strokes);
    (void)api->ui_screen_text(screen, str("doing"), FOUNDRY_UI_EVERY_ITEM, words(present ? "doing" : "away", args, 3u, line, sizeof line));
    (void)api->ui_screen_value(screen, str("heat"), FOUNDRY_UI_EVERY_ITEM, (float)last_work.heat / (float)HEAT_MOST);
    (void)api->ui_screen_text(screen, str("granted"), FOUNDRY_UI_EVERY_ITEM, allowances());
    args[0] = foundry_arg_int(str("count"), (int64_t)left_out);
    (void)api->ui_screen_text(screen, str("left_out"), FOUNDRY_UI_EVERY_ITEM, words("left_out", args, 1u, line, sizeof line));
    (void)api->ui_screen_visible(screen, str("left_out"), left_out != 0);
    for (i = 0; i < COUNT(buttons); ++i) {
        if (buttons[i].on == NULL) continue;
        args[0] = foundry_arg_string(str("on"), str(*buttons[i].on ? "yes" : "no"));
        (void)api->ui_screen_text(screen, str(buttons[i].node), FOUNDRY_UI_EVERY_ITEM, words(buttons[i].node, args, 1u, line, sizeof line));
    }
    args[0] = foundry_arg_string(str("key"), call_key());
    (void)api->ui_screen_text(screen, str("key"), FOUNDRY_UI_EVERY_ITEM, words("key", args, 1u, line, sizeof line));
    args[0] = foundry_arg_string(str("name"), str(speaker));
    (void)api->ui_screen_text(screen, str("note"), FOUNDRY_UI_EVERY_ITEM, words(note ? note : "done", args, 1u, line, sizeof line));
    (void)api->ui_screen_visible(screen, str("note"), note != NULL);

    if (api->ui_screen_run(screen) != FOUNDRY_OK) return;
    for (i = 0; i < COUNT(buttons); ++i) {
        pressed = FOUNDRY_FALSE;
        if (api->ui_screen_clicked(screen, str(buttons[i].node), &pressed) != FOUNDRY_OK || !pressed) continue;
        note = NULL;
        buttons[i].press();
        (void)snprintf(line, sizeof line, "tinker: %s: %s", buttons[i].node, note ? note : "nothing");
        say(FOUNDRY_LOG_INFO, line);
    }
}

/* -- coming and going -------------------------------------------------------------------- */

static FoundryResult register_types(void)
{
    static const struct { const char *name; size_t offset; } work_fields[] = {
        {"station", offsetof(Work, station)}, {"busy", offsetof(Work, busy)}, {"walked", offsetof(Work, walked)},
        {"heat", offsetof(Work, heat)}, {"visits", offsetof(Work, visits)}, {"yaw", offsetof(Work, yaw)},
    }, memory_fields[] = {
        {"figure", offsetof(Memory, figure)}, {"cart", offsetof(Memory, cart)}, {"strokes", offsetof(Memory, strokes)},
    };
    FoundryFieldLayout layout[COUNT(work_fields)];
    FoundryComponentDesc desc;
    FoundryResult result;
    size_t i;
    for (i = 0; i < COUNT(work_fields); ++i) {
        layout[i].name = str(work_fields[i].name);
        layout[i].offset = (uint32_t)work_fields[i].offset;
        layout[i].reserved = 0;
    }
    memset(&desc, 0, sizeof desc);
    desc.name = str("tinker:work");
    desc.schema = foundry_schema_id("tinker:work", desc.name.len);
    desc.size = (uint32_t)sizeof(Work);
    desc.alignment = 4u;
    result = api->world_register_saved_component(owner, &desc, layout, (uint32_t)COUNT(work_fields), NULL, 0, &work_type);
    if (result != FOUNDRY_OK) return result;
    for (i = 0; i < COUNT(memory_fields); ++i) {
        layout[i].name = str(memory_fields[i].name);
        layout[i].offset = (uint32_t)memory_fields[i].offset;
        layout[i].reserved = 0;
    }
    return api->mod_storage_register(owner, foundry_schema_id("tinker:memory", strlen("tinker:memory")), layout,
                                     (uint32_t)COUNT(memory_fields), (uint32_t)sizeof(Memory), NULL, 0);
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundrySystemDesc system;
    FoundryHostInfo host;
    FoundryResult result;
    char line[128];

    /* Nothing survives a process here, and a second run in one process starts as the first did. */
    drawn.bits = bench.bits = forge.bits = cart.bits = 0;
    bench_mesh.bits = forge_mesh.bits = cart_mesh.bits = paint.bits = 0;
    wood.bits = iron.bits = planks.bits = lamp.bits = glow.bits = 0;
    bench_body.bits = forge_body.bits = cart_body.bits = body.bits = 0;
    embers.bits = strike.bits = hum.bits = ground.bits = crowd.bits = walker.bits = carpentry.bits = 0;
    screen.bits = 0;
    memset(passers, 0, sizeof passers);
    memset(&last_work, 0, sizeof last_work);
    memset(&last_memory, 0, sizeof last_memory);
    begun = gone = present = has_camera = has_look = has_mix = has_pointer = walk_off = FOUNDRY_FALSE;
    shown_heat = left_out = 0;
    orbit = fanfare = 0.0f;
    note = NULL;
    speaker[0] = allowed[0] = allowed_in[0] = 0;

    owner = self;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL || api->version != 10 || api->size != sizeof *api) return FOUNDRY_ERR_UNSUPPORTED;

    /* First, while the world has no entities. */
    result = register_types();
    if (result != FOUNDRY_OK) return result;
    furnish();
    survey();
    start_carpentry();
    (void)made(api->input_context_set(owner, id("tinker:context.shop"), FOUNDRY_TRUE), "key to call with");

    memset(&turn, 0, sizeof turn);
    turn.size = (uint32_t)sizeof turn;
    turn.run = draw;
    if (made(api->frame_callback_register(owner, &turn), "turn in the frame") &&
        !made(api->ui_screen_open(owner, id("tinker:layouts.panel"), &screen), "panel"))
        screen.bits = 0;

    memset(&system, 0, sizeof system);
    system.id = id("tinker:systems.work");
    system.name = str("tinker:systems.work");
    system.update = update;
    result = api->world_register_system(owner, &system);
    if (result != FOUNDRY_OK) return result;

    memset(&host, 0, sizeof host);
    host.size = (uint32_t)sizeof host;
    if (api->host_info(&host) == FOUNDRY_OK)
        (void)snprintf(line, sizeof line, "tinker: open for business on Foundry %u.%u.%u, %u thing%s left out",
                       (unsigned)host.foundry_major, (unsigned)host.foundry_minor, (unsigned)host.foundry_patch,
                       (unsigned)left_out, left_out == 1u ? "" : "s");
    else (void)snprintf(line, sizeof line, "tinker: open for business");
    say(FOUNDRY_LOG_INFO, line);
    return FOUNDRY_OK;
}

FOUNDRY_EXPORT void foundry_mod_shutdown(FoundryMod self)
{
    /* What it owns goes with it, and every hold. The figure is the world's, and would stay. */
    Memory *memory = memory_now();
    FoundryEntity figure;
    (void)self;
    if (memory == NULL || memory->figure == 0) return;
    figure.bits = memory->figure;
    (void)api->world_destroy_entity(figure);
}
