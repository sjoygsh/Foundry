#include "foundry.h"
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

/* This library knows only the installed header. No host symbols or Zig imports. */
static const FoundryApi_v9 *api;
static FoundryMod owner;
static FoundryInstance instance;
static FoundryLight light;
static FoundryBody3D body;
static FoundryComponentType spin_type;
/* Where the pair stands when it is made: from content and the floor, so never saved. */
static FoundryTransform root, offset;
/* Ticks spin has been held since it was last pressed, for the log. */
static uint64_t held;
/* The turn the last update left, so a load that brings another one back is said once. */
static int64_t left;
static int moved;
static int failed;

/* The turn, saved on the parent (`saves.md` §1), as `orbiter:spin` v2 lays it: where the turn
 * is, in ticks of the ordinary rate, and how many ticks spin has been held in all. Version 1
 * kept only `turn`, the place within one revolution; `spin_from_v1` brings it across. */
typedef struct Spin {
    int64_t turns;
    uint32_t spun;
    uint32_t pad;
} Spin;

/* The orbiter's own storage, `orbiter:memory`: its pair's handles, which a save keeps exactly,
 * and how many pairs it has made. Zeroed by a save that has none, which means "make one". */
typedef struct Memory {
    uint64_t parent;
    uint64_t child;
    uint32_t made;
    uint32_t pad;
} Memory;

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundrySchemaId schema(const char *s) { return foundry_schema_id(s, strlen(s)); }
static FoundryStr str(const char *s) { return (FoundryStr){(const uint8_t *)s, strlen(s)}; }
static FoundryMat4 translated(float x, float y, float z)
{
    FoundryMat4 m = {{1,0,0,0, 0,1,0,0, 0,0,1,0, x,y,z,1}};
    return m;
}

/* Inside the system: this step's view of the action and the keyboard (ADR-0090). Held, four
 * ticks of turn a tick; with a shift held too, four back. A host with no input, or content
 * without the action, turns at the ordinary rate. Each tick held is counted on the spin. */
static int64_t spin_rate(Spin *saved)
{
    FoundryActionState spin;
    FoundryKeyboardState keys;
    int64_t rate = 4;
    if (api->input_action(id("orbiter:action.spin"), &spin) != FOUNDRY_OK) return 1;
    if (spin.pressed) (void)api->log_write(owner, FOUNDRY_LOG_INFO, str("orbiter: spin held"));
    if (spin.released) {
        char line[96];
        (void)snprintf(line, sizeof line, "orbiter: spin released after %llu ticks at four times the turn",
                       (unsigned long long)held);
        (void)api->log_write(owner, FOUNDRY_LOG_INFO, str(line));
        held = 0;
    }
    if (!spin.held) return 1;
    ++held;
    if (saved->spun < UINT32_MAX) ++saved->spun;
    if (api->input_keyboard(&keys) == FOUNDRY_OK && (keys.modifiers & FOUNDRY_MODIFIER_SHIFT)) rate = -4;
    return rate;
}

/* Version 1 kept `turn`, the place within one revolution of 720 ticks. It is where the turn
 * is, so it is `turns`; how long spin was held before that was never kept. */
static FoundryResult spin_from_v1(void *ctx, FoundryRecord old, uint32_t old_version, void *out)
{
    Spin *spin = (Spin *)out;
    uint64_t turn = 0;
    (void)ctx;
    if (old_version != 1u) return FOUNDRY_ERR_UNSUPPORTED;
    if (api->record_get_u64(old, 0, &turn) != FOUNDRY_OK || turn >= 720u) return FOUNDRY_ERR_INVALID_ARGUMENT;
    spin->turns = (int64_t)turn;
    spin->spun = 0;
    return FOUNDRY_OK;
}

static Memory *memory(void)
{
    void *bytes = NULL;
    uint32_t size = 0;
    if (api->mod_storage_bytes(owner, &bytes, &size) != FOUNDRY_OK || size != sizeof(Memory)) return NULL;
    return (Memory *)bytes;
}

static Spin *spin_of(FoundryEntity parent)
{
    void *bytes = NULL;
    uint32_t size = 0;
    if (api->world_component_bytes(owner, parent, spin_type, &bytes, &size) != FOUNDRY_OK || size != sizeof(Spin)) return NULL;
    return (Spin *)bytes;
}

/* The pose the instance, the body and the lamp take from the child's world. */
static FoundryResult place(const FoundryMat4 *world, FoundryQuat rotation)
{
    FoundryPose3D pose;
    FoundryLight3D lamp;
    FoundryResult r;
    pose.position = (FoundryVec3){world->elements[12], world->elements[13], world->elements[14]};
    pose.rotation = rotation;
    memset(&lamp, 0, sizeof(lamp));
    lamp.kind = 1; lamp.color = (FoundryVec3){0.5f,0.7f,1}; lamp.intensity = 80;
    lamp.range = 3; lamp.outer_cone = 0.7f; lamp.rotation.w = 1;
    lamp.position = pose.position; lamp.position.y += 1.2f;
    if ((r = api->render3d_instance_set_world(instance, world)) != FOUNDRY_OK) return r;
    if ((r = api->physics3d_body_set_pose(body, &pose)) != FOUNDRY_OK) return r;
    return api->render3d_light_set(light, &lamp);
}

/* The parent that turns and the child that rides it, made on the first tick with none: a
 * fresh start, or a save that had no orbiter. Their handles go in storage, so the next save
 * keeps them and a load brings them back. */
static FoundryResult make_pair(Memory *m)
{
    FoundryEntity parent, child;
    FoundryMat4 world;
    Spin start;
    FoundryResult r;
    char line[96];
    parent.bits = child.bits = 0;
    memset(&start, 0, sizeof start);
    if ((r = api->world_create_entity(&parent)) != FOUNDRY_OK) return r;
    if ((r = api->world_transform_set(parent, &root)) != FOUNDRY_OK ||
        (r = api->world_add_component(parent, spin_type, &start, (uint32_t)sizeof start)) != FOUNDRY_OK ||
        (r = api->world_create_entity(&child)) != FOUNDRY_OK ||
        (r = api->world_transform_set(child, &offset)) != FOUNDRY_OK ||
        (r = api->world_parent_set(child, parent, 0)) != FOUNDRY_OK) {
        (void)api->world_destroy_entity(parent); /* the child with it, once parented */
        if (child.bits) (void)api->world_destroy_entity(child);
        return r;
    }
    world = translated(root.translation.x + offset.translation.x, root.translation.y, root.translation.z);
    if ((r = place(&world, root.rotation)) != FOUNDRY_OK) return r;
    m->parent = parent.bits;
    m->child = child.bits;
    if (m->made < UINT32_MAX) ++m->made;
    left = 0;
    moved = 1;
    (void)snprintf(line, sizeof line, "orbiter: made its pair (%u so far)", (unsigned)m->made);
    (void)api->log_write(owner, FOUNDRY_LOG_INFO, str(line));
    return FOUNDRY_OK;
}

/* Says once where spin is bound, with the player's layout's label for a key (v8). */
static void announce(void)
{
    FoundryBinding binding;
    FoundryStr label;
    uint32_t count = 0, i, key;
    char line[96];
    size_t len;
    if (api->input_action_binding_count(id("orbiter:action.spin"), &count) != FOUNDRY_OK) {
        (void)api->log_write(owner, FOUNDRY_LOG_INFO, str("orbiter: no spin action; turning at one rate"));
        return;
    }
    for (i = 0; i < count; ++i) {
        if (api->input_action_binding(id("orbiter:action.spin"), i, &binding) != FOUNDRY_OK) continue;
        if (binding.source.len < 5 || memcmp(binding.source.ptr, "key.", 4) != 0) continue;
        if (api->input_key_from_name((FoundryStr){binding.source.ptr + 4, binding.source.len - 4}, &key) != FOUNDRY_OK) continue;
        if (api->input_key_label(key, &label) != FOUNDRY_OK || label.len == 0 || label.len > 16) continue;
        len = strlen("orbiter: spin is held on ");
        memcpy(line, "orbiter: spin is held on ", len);
        memcpy(line + len, label.ptr, (size_t)label.len);
        len += (size_t)label.len;
        memcpy(line + len, " or a pad's north", strlen(" or a pad's north") + 1);
        (void)api->log_write(owner, FOUNDRY_LOG_INFO, str(line));
        return;
    }
}

static void update(void *ctx, const FoundryStep *step)
{
    FoundryMat4 world;
    FoundryTransform local;
    FoundryEntity parent, child;
    FoundryBool alive = 0;
    Memory *m;
    Spin *spin;
    float angle;
    (void)ctx;
    if (failed) return;
    if ((m = memory()) == NULL) goto fault;
    parent.bits = m->parent;
    child.bits = m->child;
    if (m->parent == 0 || api->world_contains(parent, &alive) != FOUNDRY_OK || !alive) {
        if (make_pair(m) != FOUNDRY_OK) goto fault;
        return;
    }
    if (api->world_has_component(parent, spin_type, &alive) != FOUNDRY_OK) goto fault;
    if (!alive) {
        /* A save made while the orbiter was away kept the pair and dropped its turn. */
        Spin start;
        memset(&start, 0, sizeof start);
        if (api->world_add_component(parent, spin_type, &start, (uint32_t)sizeof start) != FOUNDRY_OK) goto fault;
        (void)api->log_write(owner, FOUNDRY_LOG_INFO, str("orbiter: its pair came back without its turn; turning again from the start"));
        left = 0;
    }
    if ((spin = spin_of(parent)) == NULL) goto fault;
    if (moved && spin->turns != left) {
        char line[128];
        (void)snprintf(line, sizeof line, "orbiter: carried on from a save: turn %lld, spin held %u ticks, pair %u",
                       (long long)spin->turns, (unsigned)spin->spun, (unsigned)m->made);
        (void)api->log_write(owner, FOUNDRY_LOG_INFO, str(line));
    }
    /* The host already propagated this tick. Consume it, then write next tick's parent. */
    if (api->world_world_transform(child, &world) != FOUNDRY_OK ||
        api->world_transform_get(parent, &local) != FOUNDRY_OK) goto fault;
    if (place(&world, local.rotation) != FOUNDRY_OK) goto fault;
    spin->turns += spin_rate(spin);
    left = spin->turns;
    moved = 1;
    angle = (float)(((spin->turns % 720) + 720) % 720) * (float)step->delta_ns * 1e-9f * 0.5f;
    local.rotation = (FoundryQuat){0,sinf(angle * 0.5f),0,cosf(angle * 0.5f)};
    if (api->world_transform_set(parent, &local) != FOUNDRY_OK) goto fault;
    return;
fault:
    failed = 1;
    (void)api->log_write(owner, FOUNDRY_LOG_WARN, str("orbiter: update refused; motion stopped"));
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryRayHit3D floor;
    FoundryBool hit = 0;
    FoundryFilter3D filter = {1,0,{0}};
    FoundryBody3DDesc solid;
    FoundryLight3D lamp;
    FoundryMat4 world;
    FoundrySystemDesc system;
    FoundryComponentDesc desc;
    FoundryFieldLayout spin_layout[2], memory_layout[3];
    FoundryConverter from_v1;
    /* Nothing survives a process here: what is kept is in the world and the storage a save
     * holds, and the rest is reproducible from content and the floor. */
    instance.bits=light.bits=body.bits=spin_type.bits=0; held=0; left=0; moved=0; failed=0;
    owner = self;
    api = (const FoundryApi_v9 *)get_api(FOUNDRY_API_VERSION_9);
    if (!api || api->version != 9 || api->size != sizeof(*api)) return FOUNDRY_ERR_UNSUPPORTED;
#define OK(expr) do { FoundryResult r = (expr); if (r != FOUNDRY_OK) { \
    (void)api->log_write(owner,FOUNDRY_LOG_WARN,str("orbiter: initialization refused: " #expr)); \
    return r; } } while (0)
    /* Registered first, while the world has no entities, as every component type is. */
    memset(&desc,0,sizeof(desc)); desc.schema=schema("orbiter:spin"); desc.name=str("orbiter:spin");
    desc.size=(uint32_t)sizeof(Spin); desc.alignment=8;
    spin_layout[0].name=str("turns"); spin_layout[0].offset=(uint32_t)offsetof(Spin,turns); spin_layout[0].reserved=0;
    spin_layout[1].name=str("spun"); spin_layout[1].offset=(uint32_t)offsetof(Spin,spun); spin_layout[1].reserved=0;
    memset(&from_v1,0,sizeof(from_v1)); from_v1.from_version=1; from_v1.convert=spin_from_v1;
    OK(api->world_register_saved_component(owner,&desc,spin_layout,2,&from_v1,1,&spin_type));
    memory_layout[0].name=str("parent"); memory_layout[0].offset=(uint32_t)offsetof(Memory,parent); memory_layout[0].reserved=0;
    memory_layout[1].name=str("child"); memory_layout[1].offset=(uint32_t)offsetof(Memory,child); memory_layout[1].reserved=0;
    memory_layout[2].name=str("made"); memory_layout[2].offset=(uint32_t)offsetof(Memory,made); memory_layout[2].reserved=0;
    OK(api->mod_storage_register(owner,schema("orbiter:memory"),memory_layout,3,(uint32_t)sizeof(Memory),NULL,0));

    root = (FoundryTransform){{0,0.5f,2.0f},{0,0,0,1},{1,1,1}};
    offset = (FoundryTransform){{0.15f,0,0},{0,0,0,1},{1,1,1}};
    OK(api->physics3d_raycast((FoundryVec3){0,3,2},(FoundryVec3){0,-1,0},5,&filter,&floor,&hit));
    if (!hit) return FOUNDRY_ERR_NOT_FOUND;
    root.translation.y = floor.point.y + 0.5f;
    world = translated(root.translation.x + offset.translation.x,root.translation.y,root.translation.z);
    OK(api->render3d_instance_create(owner,id("orbiter:models.orbiter"),&world,&instance));
    OK(api->render3d_instance_set_material(instance,0,id("orbiter:materials.blue")));
    memset(&lamp,0,sizeof(lamp)); lamp.kind=1; lamp.color=(FoundryVec3){0.5f,0.7f,1};
    lamp.intensity=80; lamp.range=3; lamp.outer_cone=0.7f; lamp.rotation.w=1;
    lamp.position=(FoundryVec3){world.elements[12],world.elements[13]+1.2f,world.elements[14]};
    OK(api->render3d_light_create(owner,&lamp,&light));
    memset(&solid,0,sizeof(solid)); solid.shape.kind=2;
    solid.shape.half_extents=(FoundryVec3){0.4f,0.5f,0.25f}; solid.kind=1;
    solid.pose.position=(FoundryVec3){world.elements[12],world.elements[13],world.elements[14]};
    solid.pose.rotation.w=1; solid.layer=1; solid.mask=UINT32_MAX; solid.user=id("orbiter:solid").hash;
    OK(api->physics3d_body_create(owner,&solid,&body));
    memset(&system,0,sizeof(system)); system.id=id("orbiter:systems.turn");
    system.name=str("orbiter:systems.turn"); system.update=update;
    OK(api->world_register_system(owner,&system));
    announce();
    (void)api->log_write(owner,FOUNDRY_LOG_INFO,str("orbiter: v9 initialized (instance, override, light, solid, spin, saved turn and storage)"));
    return FOUNDRY_OK;
#undef OK
}

FOUNDRY_EXPORT void foundry_mod_shutdown(FoundryMod self)
{
    /* Best effort for handles another native mod may already have retired. The host's
     * unbind sweep releases any owned retained/physics objects still live afterwards. The
     * pair is the world's, and goes with its parent; its handles stay in storage for a save
     * made after this, which is the host's business. */
    Memory *m;
    FoundryEntity parent;
    (void)self;
    failed=1;
    if (body.bits) (void)api->physics3d_body_destroy(body);
    if (light.bits) (void)api->render3d_light_destroy(light);
    if (instance.bits) (void)api->render3d_instance_destroy(instance);
    if ((m = memory()) != NULL && m->parent) {
        parent.bits = m->parent;
        (void)api->world_destroy_entity(parent);
    }
    instance.bits=light.bits=body.bits=0;
}
