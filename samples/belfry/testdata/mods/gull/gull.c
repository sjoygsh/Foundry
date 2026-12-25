#include "foundry.h"
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

/* The gull (`docs/design/second3d.md` §11). It sits on the sea wall, and takes a weight that has lain
 * in the open yard too long to another place there. The keeper can take it back in the air.
 *
 * This library knows the installed header, and the belfry by what it publishes: its records and its
 * components' schemas. It reads where weights lie from `belfry:weight_state`, and asks for one to be moved
 * with a `belfry:weight_move`, since no mod writes another's component.
 *
 * What it does is in the simulation, and is the same whatever the player allowed. The camera is only
 * looked through. */

static const FoundryApi_v10 *api;
static FoundryMod owner;

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
#define DROPS 8u
#define WEIGHTS 16u
#define LOOK_TICKS 150u
/* The gull holds a weight by its top. */
#define GRIP 0.02f
static const float pi = 3.14159265f;

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundrySchemaId schema(const char *s) { return foundry_schema_id(s, strlen(s)); }
static FoundryStr str(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = strlen(s);
    return out;
}
static void say(const char *text) { (void)api->log_write(owner, FOUNDRY_LOG_INFO, str(text)); }
static FoundryVec3 vec(float x, float y, float z)
{
    FoundryVec3 v;
    v.x = x;
    v.y = y;
    v.z = z;
    return v;
}
static FoundryVec3 minus(FoundryVec3 a, FoundryVec3 b) { return vec(a.x - b.x, a.y - b.y, a.z - b.z); }
static float length(FoundryVec3 v) { return sqrtf(v.x * v.x + v.y * v.y + v.z * v.z); }
static float apart(FoundryVec3 a, FoundryVec3 b) { return length(minus(a, b)); }

/* -- what is saved --------------------------------------------------------------------------- */

enum { PERCHED, COMING, CARRYING, GOING_HOME, MODES };
typedef struct Bird {
    uint64_t seen;
    uint64_t weight; /* a content ID */
    uint32_t mode;
    uint32_t ticks;
    FoundryVec3 at;
    FoundryVec3 to;
} Bird;
typedef struct Memory {
    uint32_t thefts;
} Memory;

static FoundryComponentType bird_type;

/* -- content --------------------------------------------------------------------------------- */

static struct Habits {
    FoundryVec3 perch;
    float patience, speed, shy, yard, height;
    uint32_t thefts;
    FoundryVec3 drops[DROPS];
    uint32_t drop_count;
} habits;

static FoundryBool field(FoundryRecord record, const char *name, uint32_t *out)
{
    return api->record_field_index(record, str(name), out) == FOUNDRY_OK;
}
static FoundryBool number(FoundryRecord record, const char *name, float *out)
{
    uint32_t at;
    return field(record, name, &at) && api->record_get_f32(record, at, out) == FOUNDRY_OK && isfinite(*out);
}
static FoundryBool place(FoundryRecord record, FoundryVec3 *out)
{
    return number(record, "x", &out->x) && number(record, "y", &out->y) && number(record, "z", &out->z);
}
static FoundryBool place_in(FoundryRecord record, const char *name, FoundryVec3 *out)
{
    FoundryRecord nested;
    uint32_t at;
    return field(record, name, &at) && api->record_nested(record, at, &nested) == FOUNDRY_OK && place(nested, out);
}

static FoundryBool read_habits(void)
{
    FoundryRecord record, nested;
    uint32_t at, i, len = 0;
    uint64_t thefts;
    memset(&habits, 0, sizeof habits);
    if (api->content_find(id("gull:habits.main"), &record) != FOUNDRY_OK) return FOUNDRY_FALSE;
    if (!place_in(record, "perch", &habits.perch) || !number(record, "patience", &habits.patience) ||
        !number(record, "speed", &habits.speed) || !number(record, "shy", &habits.shy) ||
        !number(record, "yard", &habits.yard) || !number(record, "height", &habits.height)) return FOUNDRY_FALSE;
    if (!field(record, "thefts", &at) || api->record_get_u64(record, at, &thefts) != FOUNDRY_OK) return FOUNDRY_FALSE;
    habits.thefts = (uint32_t)thefts;
    if (!field(record, "drops", &at) || api->record_list_len(record, at, &len) != FOUNDRY_OK) return FOUNDRY_FALSE;
    for (i = 0; i < len && habits.drop_count < DROPS; ++i)
        if (api->record_list_nested(record, at, i, &nested) == FOUNDRY_OK && place(nested, &habits.drops[habits.drop_count]))
            ++habits.drop_count;
    /* Another package may have changed any of it. */
    return habits.speed > 0.0f && habits.speed <= 20.0f && habits.patience >= 0.0f && habits.patience <= 3600.0f && habits.drop_count > 0;
}

/* -- the belfry, as it publishes itself ------------------------------------------------------ */

typedef struct Lying {
    uint64_t record;
    uint32_t slot;
    FoundryVec3 feet;
    float height;
} Lying;
static struct Scene {
    Lying weights[WEIGHTS]; /* those that lie, by slot */
    uint32_t count;
    FoundryVec3 keeper;
    float water;
    uint64_t tick;
} belfry;

/* Goes through every entity with a component of the schema. */
static FoundryBool walk(const char *name, FoundryComponentType *type, FoundryCursor *cursor)
{
    return api->world_find_component_type(schema(name), type) == FOUNDRY_OK && api->world_query_begin(type, 1u, cursor) == FOUNDRY_OK;
}
static FoundryBool next(FoundryCursor *cursor, FoundryComponentType type, FoundryRecord *record)
{
    FoundryEntity entity;
    return api->world_query_next(cursor, &entity) == FOUNDRY_OK && api->world_read_component(entity, type, record) == FOUNDRY_OK;
}
static FoundryBool whole(FoundryRecord record, const char *name, uint64_t *out)
{
    uint32_t at;
    return field(record, name, &at) && api->record_get_u64(record, at, out) == FOUNDRY_OK;
}

/* False when no game is being played, or this is not the belfry this was written for. */
static FoundryBool look(void)
{
    FoundryComponentType type;
    FoundryCursor cursor;
    FoundryRecord record, content;
    uint64_t phase;
    belfry.count = 0;
    if (!walk("belfry:rules_state", &type, &cursor) || !next(&cursor, type, &record)) return FOUNDRY_FALSE;
    if (!whole(record, "phase", &phase) || !whole(record, "tick", &belfry.tick) || !number(record, "water", &belfry.water)) return FOUNDRY_FALSE;
    if (phase != 1u) return FOUNDRY_FALSE;
    if (!walk("belfry:keeper_state", &type, &cursor) || !next(&cursor, type, &record) || !place_in(record, "feet", &belfry.keeper)) return FOUNDRY_FALSE;
    if (!walk("belfry:weight_state", &type, &cursor)) return FOUNDRY_FALSE;
    while (belfry.count < WEIGHTS && next(&cursor, type, &record)) {
        Lying w;
        FoundryContentId of;
        uint64_t lies, slot;
        uint32_t at, i;
        if (!whole(record, "place", &lies) || lies != 0 || !whole(record, "slot", &slot) || !place_in(record, "feet", &w.feet)) continue;
        if (!field(record, "record", &at) || api->record_get_id(record, at, &of) != FOUNDRY_OK) continue;
        w.record = of.hash;
        w.slot = (uint32_t)slot;
        w.height = 0.6f;
        if (api->content_find(of, &content) == FOUNDRY_OK) (void)number(content, "height", &w.height);
        /* The order of entities is nobody's promise, and their slots are. */
        for (i = belfry.count++; i > 0 && belfry.weights[i - 1u].slot > w.slot; --i) belfry.weights[i] = belfry.weights[i - 1u];
        belfry.weights[i] = w;
    }
    return FOUNDRY_TRUE;
}
static const Lying *weight_of(uint64_t record)
{
    uint32_t i;
    for (i = 0; i < belfry.count; ++i)
        if (belfry.weights[i].record == record) return &belfry.weights[i];
    return NULL;
}

/* Whether something is on the way. With no collision to ask, nothing is. */
static FoundryBool ray(FoundryVec3 from, FoundryVec3 to, FoundryVec3 *point)
{
    FoundryFilter3D filter;
    FoundryRayHit3D found;
    FoundryBool hit = FOUNDRY_FALSE;
    FoundryVec3 way = minus(to, from);
    const float far = length(way);
    if (far < 0.01f) return FOUNDRY_FALSE;
    way = vec(way.x / far, way.y / far, way.z / far);
    memset(&filter, 0, sizeof filter);
    filter.mask = 0xffffffffu;
    if (api->physics3d_raycast(from, way, far, &filter, &found, &hit) != FOUNDRY_OK || !hit) return FOUNDRY_FALSE;
    if (point) *point = found.point;
    return FOUNDRY_TRUE;
}
static FoundryVec3 above(FoundryVec3 at, float by) { return vec(at.x, at.y + by, at.z); }

/* In the yard, with the sky over it, and nobody by. */
static FoundryBool in_the_open(const Lying *w)
{
    const FoundryVec3 top = above(w->feet, w->height + 0.1f);
    return fabsf(w->feet.x) < habits.yard && fabsf(w->feet.z) < habits.yard && w->feet.y < habits.height &&
           apart(w->feet, belfry.keeper) > habits.shy && !ray(top, above(top, 40.0f), NULL);
}

/* Somewhere else in the yard: dry, clear, and reached without going through the tower. */
static FoundryBool choose_drop(const Lying *w, uint32_t first, FoundryVec3 *out)
{
    const FoundryVec3 from = above(w->feet, 2.5f);
    uint32_t i, k;
    for (i = 0; i < habits.drop_count; ++i) {
        FoundryVec3 at = habits.drops[(first + i) % habits.drop_count];
        FoundryBool taken = FOUNDRY_FALSE;
        (void)ray(above(at, 3.0f), above(at, -3.0f), &at);
        for (k = 0; k < belfry.count; ++k) taken = taken || apart(at, belfry.weights[k].feet) < 2.0f;
        if (taken || at.y < belfry.water + 0.05f || apart(at, belfry.keeper) < habits.shy) continue;
        if (ray(from, above(at, 2.5f), NULL) || ray(above(at, 2.5f), above(habits.perch, 1.0f), NULL)) continue;
        *out = at;
        return FOUNDRY_TRUE;
    }
    return FOUNDRY_FALSE;
}

/* -- the bird -------------------------------------------------------------------------------- */

static uint32_t looking;
static FoundryVec3 eye;

/* Toward `to`, over whatever is between: high in the middle of the way and down at its end. */
static FoundryBool fly(Bird *bird, FoundryVec3 to, float step)
{
    FoundryVec3 way = vec(to.x - bird->at.x, 0.0f, to.z - bird->at.z);
    const float flat = length(way);
    float far;
    way.y = to.y + (flat * 0.6f < 2.5f ? flat * 0.6f : 2.5f) - bird->at.y;
    far = length(way);
    if (far <= step) {
        bird->at = to;
        return flat <= step;
    }
    bird->at = vec(bird->at.x + way.x * step / far, bird->at.y + way.y * step / far, bird->at.z + way.z * step / far);
    return FOUNDRY_FALSE;
}

/* Asks the belfry to put the weight there before its next tick. */
static void ask(FoundryEntity self, uint64_t weight, FoundryVec3 to)
{
    static const char *const names[4] = {"weight", "x", "y", "z"};
    FoundryComponentType type;
    FoundryContentId of;
    FoundrySchema shape;
    uint64_t block[8]; /* aligned for whatever is in it */
    uint8_t *bytes = (uint8_t *)block;
    uint32_t size, i, n, fields, offset;
    if (api->world_find_component_type(schema("belfry:weight_move"), &type) != FOUNDRY_OK) return;
    if (api->world_component_type_size(type, &size) != FOUNDRY_OK || size > sizeof block) return;
    if (api->schema_find(schema("belfry:weight_move"), &shape) != FOUNDRY_OK || api->schema_field_count(shape, &fields) != FOUNDRY_OK) return;
    memset(block, 0, sizeof block);
    of.hash = weight;
    for (i = 0; i < 4u; ++i) {
        const void *value = i == 0 ? (const void *)&of.hash : i == 1u ? &to.x : i == 2u ? &to.y : &to.z;
        const uint32_t bytes_of = i == 0 ? 8u : 4u;
        const FoundryStr want = str(names[i]);
        FoundryStr name;
        for (n = 0; n < fields; ++n)
            if (api->schema_field_name(shape, n, &name) == FOUNDRY_OK && name.len == want.len && memcmp(name.ptr, want.ptr, name.len) == 0) break;
        if (n == fields || api->world_component_type_field_offset(type, n, &offset) != FOUNDRY_OK || offset + bytes_of > size) return;
        memcpy(bytes + offset, value, bytes_of);
    }
    (void)api->world_add_component(self, type, bytes, size);
}

static void perch(Bird *bird)
{
    bird->mode = PERCHED;
    bird->ticks = 0;
    bird->weight = 0;
    bird->at = habits.perch;
}

/* One look at the theft, if the player allowed it and nobody else has the camera. */
static void start_look(const Bird *bird)
{
    const float out = sqrtf(bird->at.x * bird->at.x + bird->at.z * bird->at.z);
    if (api->mod_hold_acquire(owner, FOUNDRY_GRANT_CAMERA) != FOUNDRY_OK) {
        say("gull: the camera stays yours");
        return;
    }
    /* From outside, with the tower behind. */
    eye = out > 0.1f ? vec(bird->at.x + bird->at.x / out * 5.0f, bird->at.y + 3.0f, bird->at.z + bird->at.z / out * 5.0f) : above(bird->at, 5.0f);
    looking = LOOK_TICKS;
}
static void keep_looking(const Bird *bird)
{
    FoundryCamera3D camera;
    FoundryVec3 way;
    float yaw, pitch;
    if (looking == 0) return;
    memset(&camera, 0, sizeof camera);
    way = minus(bird->at, eye);
    yaw = atan2f(-way.x, -way.z) * 0.5f;
    pitch = atan2f(way.y, sqrtf(way.x * way.x + way.z * way.z)) * 0.5f;
    camera.position = eye;
    camera.rotation.x = cosf(yaw) * sinf(pitch);
    camera.rotation.y = sinf(yaw) * cosf(pitch);
    camera.rotation.z = -sinf(yaw) * sinf(pitch);
    camera.rotation.w = cosf(yaw) * cosf(pitch);
    camera.fov_y = 0.9f;
    camera.near = 0.1f;
    camera.far = 200.0f;
    /* The belfry takes the camera back for a menu, and this is how a mod learns. */
    if (api->render3d_camera_set(owner, &camera) != FOUNDRY_OK) looking = 0;
    else if (--looking == 0) (void)api->mod_hold_release(owner, FOUNDRY_GRANT_CAMERA);
}

static void live(FoundryEntity self, Bird *bird, Memory *memory, float dt)
{
    const float step = habits.speed * dt;
    const Lying *w = weight_of(bird->weight);
    char line[96];
    uint32_t i;
    switch (bird->mode) {
    case PERCHED:
        if (w == NULL || !in_the_open(w)) {
            bird->ticks = 0;
            bird->weight = 0;
            for (i = 0; i < belfry.count && bird->weight == 0; ++i)
                if (in_the_open(&belfry.weights[i])) bird->weight = belfry.weights[i].record;
            break;
        }
        if ((float)++bird->ticks * dt < habits.patience || memory->thefts >= habits.thefts) break;
        bird->ticks = 0; /* and if there is nowhere to take it, it waits as long again */
        if (ray(above(habits.perch, 1.0f), above(w->feet, w->height + 1.0f), NULL) || !choose_drop(w, memory->thefts, &bird->to)) break;
        bird->mode = COMING;
        break;
    case COMING:
        if (w == NULL || !in_the_open(w)) {
            bird->mode = GOING_HOME;
            break;
        }
        if (!fly(bird, above(w->feet, w->height + GRIP), step)) break;
        bird->mode = CARRYING;
        ++memory->thefts;
        (void)snprintf(line, sizeof line, "gull: a weight left in the open is mine: %u so far", (unsigned)memory->thefts);
        say(line);
        start_look(bird);
        break;
    case CARRYING:
        /* The keeper has it again, or something else has moved it. */
        if (w == NULL || apart(above(w->feet, w->height + GRIP), bird->at) > 1.0f) {
            bird->mode = GOING_HOME;
            break;
        }
        if (fly(bird, above(bird->to, w->height + GRIP), step)) {
            ask(self, bird->weight, bird->to);
            bird->mode = GOING_HOME;
        } else ask(self, bird->weight, above(bird->at, -w->height - GRIP));
        break;
    default:
        if (fly(bird, habits.perch, step)) perch(bird);
        break;
    }
}

/* -- how it looks ---------------------------------------------------------------------------- */

static FoundryInstance parts[3]; /* the body and each wing */
static FoundryVec3 drawn_at;
static float heading;

static FoundryBool shape(const FoundryVec3 *points, uint32_t triangles, FoundryRuntimeMaterial look_of, FoundryInstance *out)
{
    FoundryVec3 normals[24];
    uint32_t indices[24], i;
    FoundryRuntimeMeshDesc desc;
    FoundryRuntimeMesh mesh;
    FoundryMaterialRef material;
    FoundryMat4 world;
    for (i = 0; i < triangles; ++i) {
        const FoundryVec3 a = minus(points[i * 3u + 1u], points[i * 3u]), b = minus(points[i * 3u + 2u], points[i * 3u]);
        FoundryVec3 n = vec(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
        const float l = length(n);
        n = vec(n.x / l, n.y / l, n.z / l);
        normals[i * 3u] = normals[i * 3u + 1u] = normals[i * 3u + 2u] = n;
    }
    for (i = 0; i < triangles * 3u; ++i) indices[i] = i;
    memset(&desc, 0, sizeof desc);
    desc.size = (uint32_t)sizeof desc;
    desc.positions = points;
    desc.normals = normals;
    desc.indices = indices;
    desc.vertex_count = desc.index_count = triangles * 3u;
    memset(&material, 0, sizeof material);
    material.runtime = look_of;
    memset(&world, 0, sizeof world);
    world.elements[0] = world.elements[5] = world.elements[10] = world.elements[15] = 1.0f;
    return api->runtime_mesh_create(owner, &desc, &mesh) == FOUNDRY_OK &&
           api->render3d_instance_create_mesh(owner, mesh, &material, 1u, &world, out) == FOUNDRY_OK;
}

/* A body of eight faces, long along -Z, and two wings that open from its sides. */
static void dress(void)
{
    static const FoundryVec3 nose = {0.0f, 0.12f, -0.32f}, tail = {0.0f, 0.12f, 0.38f}, back = {0.0f, 0.24f, 0.0f},
                             belly = {0.0f, 0.02f, 0.0f}, left = {-0.11f, 0.13f, 0.0f}, right = {0.11f, 0.13f, 0.0f};
    FoundryVec3 body[24], wing[6];
    FoundryRuntimeMaterialDesc desc = foundry_runtime_material();
    FoundryRuntimeMaterial white, grey;
    uint32_t side, n = 0;
    desc.shading = id("foundry:shading.lit");
    desc.flags = FOUNDRY_MATERIAL_DOUBLE_SIDED;
    desc.roughness = 0.8f;
    desc.base_color[0] = desc.base_color[1] = desc.base_color[2] = 0.75f;
    if (api->runtime_material_create(owner, &desc, &white) != FOUNDRY_OK) return;
    desc.base_color[0] = desc.base_color[1] = 0.3f;
    desc.base_color[2] = 0.34f;
    if (api->runtime_material_create(owner, &desc, &grey) != FOUNDRY_OK) return;
#define FACE(a, b, c) (body[n] = (a), body[n + 1u] = (b), body[n + 2u] = (c), n += 3u)
    FACE(nose, left, back);
    FACE(nose, back, right);
    FACE(nose, belly, left);
    FACE(nose, right, belly);
    FACE(tail, back, left);
    FACE(tail, right, back);
    FACE(tail, left, belly);
    FACE(tail, belly, right);
#undef FACE
    if (!shape(body, 8u, white, &parts[0])) parts[0].bits = 0;
    for (side = 0; side < 2u; ++side) {
        const float s = side ? 1.0f : -1.0f;
        const FoundryVec3 front = vec(s * 0.08f, 0.0f, -0.12f), rear = vec(s * 0.08f, 0.0f, 0.14f), tip = vec(s * 0.75f, 0.0f, 0.12f), bend = vec(s * 0.4f, 0.05f, -0.1f);
        /* The faces turn up on either side. */
        wing[0] = front;
        wing[1] = side ? rear : bend;
        wing[2] = side ? bend : rear;
        wing[3] = bend;
        wing[4] = side ? rear : tip;
        wing[5] = side ? tip : rear;
        if (!shape(wing, 2u, grey, &parts[1u + side])) parts[1u + side].bits = 0;
    }
}

static void show(const Bird *bird)
{
    const FoundryVec3 way = minus(bird->at, drawn_at);
    const FoundryBool flying = bird->mode != PERCHED;
    const float beat = flying ? 0.7f * sinf((float)(bird->seen % 24u) * pi / 12.0f) : -1.2f;
    uint32_t i;
    if (way.x * way.x + way.z * way.z > 1.0e-6f) heading = atan2f(-way.x, -way.z);
    drawn_at = bird->at;
    for (i = 0; i < 3u; ++i) {
        /* A turn about its own length for a wing, then the way it faces. */
        const float roll = i == 0 ? 0.0f : i == 1u ? -beat : beat;
        const float c = cosf(heading), s = sinf(heading), cr = cosf(roll), sr = sinf(roll);
        FoundryMat4 m;
        if (parts[i].bits == 0) continue;
        memset(&m, 0, sizeof m);
        m.elements[0] = c * cr;
        m.elements[1] = sr;
        m.elements[2] = -s * cr;
        m.elements[4] = -c * sr;
        m.elements[5] = cr;
        m.elements[6] = s * sr;
        m.elements[8] = s;
        m.elements[10] = c;
        m.elements[12] = bird->at.x;
        m.elements[13] = bird->at.y + (i == 0 ? 0.0f : 0.16f);
        m.elements[14] = bird->at.z;
        m.elements[15] = 1.0f;
        (void)api->render3d_instance_set_world(parts[i], &m);
    }
}

/* -- a tick ---------------------------------------------------------------------------------- */

/* The bird's entity: the one a save brought, or a new one. */
static Bird *find_bird(FoundryEntity *self)
{
    FoundryCursor cursor;
    void *bytes = NULL;
    uint32_t size = 0;
    if (api->world_query_begin(&bird_type, 1u, &cursor) != FOUNDRY_OK) return NULL;
    if (api->world_query_next(&cursor, self) != FOUNDRY_OK) {
        Bird fresh;
        memset(&fresh, 0, sizeof fresh);
        perch(&fresh);
        if (api->world_create_entity(self) != FOUNDRY_OK) return NULL;
        if (api->world_add_component(*self, bird_type, &fresh, (uint32_t)sizeof fresh) != FOUNDRY_OK) {
            (void)api->world_destroy_entity(*self);
            return NULL;
        }
    }
    if (api->world_component_bytes(owner, *self, bird_type, &bytes, &size) != FOUNDRY_OK || size != sizeof(Bird)) return NULL;
    return (Bird *)bytes;
}
static FoundryBool usable(const Bird *bird)
{
    return bird->mode < MODES && length(bird->at) < 1000.0f && length(bird->to) < 1000.0f; /* a NaN is not */
}

static void update(void *ctx, const FoundryStep *step)
{
    FoundryEntity self;
    Bird *found, bird;
    Memory *memory;
    void *bytes = NULL;
    uint32_t size = 0;
    (void)ctx;
    if (!look()) return;
    if ((found = find_bird(&self)) == NULL) return;
    if (api->mod_storage_bytes(owner, &bytes, &size) != FOUNDRY_OK || size != sizeof(Memory)) return;
    memory = (Memory *)bytes;
    bird = *found;
    if (belfry.tick < bird.seen) {
        memory->thefts = 0; /* a new game */
        perch(&bird);
    }
    if (!usable(&bird)) perch(&bird); /* a save is a file, and anybody's */
    bird.seen = belfry.tick;
    live(self, &bird, memory, (float)step->delta_ns * 1.0e-9f);
    /* Found again: asking for a move adds a component, and what was borrowed ends with that. */
    if (api->world_component_bytes(owner, self, bird_type, &bytes, &size) == FOUNDRY_OK) *(Bird *)bytes = bird;
    show(&bird);
    keep_looking(&bird);
}

/* -- start ----------------------------------------------------------------------------------- */

static FoundryResult register_types(void)
{
    static const struct { const char *name; size_t offset; } fields[] = {
        {"mode", offsetof(Bird, mode)},     {"ticks", offsetof(Bird, ticks)},  {"seen", offsetof(Bird, seen)},
        {"weight", offsetof(Bird, weight)}, {"x", offsetof(Bird, at.x)},       {"y", offsetof(Bird, at.y)},
        {"z", offsetof(Bird, at.z)},        {"to_x", offsetof(Bird, to.x)},    {"to_y", offsetof(Bird, to.y)},
        {"to_z", offsetof(Bird, to.z)},
    };
    FoundryFieldLayout layout[COUNT(fields)];
    FoundryComponentDesc desc;
    FoundryResult result;
    size_t i;
    for (i = 0; i < COUNT(fields); ++i) {
        layout[i].name = str(fields[i].name);
        layout[i].offset = (uint32_t)fields[i].offset;
        layout[i].reserved = 0;
    }
    memset(&desc, 0, sizeof desc);
    desc.name = str("gull:bird");
    desc.schema = schema("gull:bird");
    desc.size = (uint32_t)sizeof(Bird);
    desc.alignment = 8u;
    result = api->world_register_saved_component(owner, &desc, layout, (uint32_t)COUNT(fields), NULL, 0, &bird_type);
    if (result != FOUNDRY_OK) return result;
    layout[0].name = str("thefts");
    layout[0].offset = (uint32_t)offsetof(Memory, thefts);
    return api->mod_storage_register(owner, schema("gull:memory"), layout, 1u, (uint32_t)sizeof(Memory), NULL, 0);
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundrySystemDesc system;
    FoundryResult result;
    /* A second run in one process starts as the first did. */
    looking = 0;
    heading = 0.0f;
    memset(parts, 0, sizeof parts);
    owner = self;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL || api->version != 10 || api->size != sizeof *api) return FOUNDRY_ERR_UNSUPPORTED;
    if (!read_habits()) {
        say("gull: gull:habits.main cannot be used, so there is no gull");
        return FOUNDRY_ERR_NOT_FOUND;
    }
    drawn_at = habits.perch;
    result = register_types();
    if (result != FOUNDRY_OK) return result;
    dress();
    memset(&system, 0, sizeof system);
    system.name = str("gull:systems.gull");
    system.id = id("gull:systems.gull");
    system.update = update;
    return api->world_register_system(owner, &system);
}
