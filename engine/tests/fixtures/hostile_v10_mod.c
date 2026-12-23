/*
 * Everything v10 forbids, done on purpose, in C (public-api-v10.md §14.2, M48 Step 12).
 *
 * A consenting native mod that uses another mod's handles and its own stale ones, lies about every
 * size, sends NaN and infinity in every float, calls the table from a job, changes the world from
 * its frame, reads the player's machine from a system, asks for everything at once, leaves its UI
 * open three frames running, and frees nothing (engine/tests/abi_hostile.zig).
 *
 * It passes no invalid pointer: a native mod shares the process, and no table can stop that. Every
 * attack here must get its documented answer and leave what it was given untouched. The first that
 * does not is written down by line, with what was answered.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

/* What another mod owns, given by the test before init. */
typedef struct Foreign {
    FoundryMod mod;
    FoundryInstance instance;
    FoundryInstance skinned;
    FoundryLight light;
    FoundryParticleEmitter emitter;
    FoundryBody3D body;
    FoundryCharacter character;
    FoundryRuntimeMesh mesh;
    FoundryRuntimeTexture texture;
    FoundryRuntimeMaterial material;
    FoundryJob job;
    FoundryAssetRequest request;
    FoundryNavMesh nav_mesh;
    FoundryNavCrowd crowd;
    FoundryNavAgent agent;
    FoundryVoice voice;
    FoundryUiScreen screen;
    FoundryEntity figure;
} Foreign;

/* What the test asks for and reads back. */
typedef struct Report {
    uint32_t failed_line;
    int32_t failed_code;
    uint32_t calls;
    uint32_t frames;
    uint32_t steps;
    uint32_t jobs_answered;
} Report;

FOUNDRY_EXPORT Foreign hostile_foreign;
FOUNDRY_EXPORT Report hostile_report;
/* Set before init: whether this one was granted everything, and whether init ends by refusing. */
FOUNDRY_EXPORT uint32_t hostile_granted;
FOUNDRY_EXPORT uint32_t hostile_refuses_init;
/* What the frame callback does: 0 nothing, 1 attacks and closes, 2 leaves everything open. */
FOUNDRY_EXPORT uint32_t hostile_frame_mode;

static const FoundryApi_v10 *api;
static FoundryMod me;

#define ANSWERS(call, code)                                       \
    do {                                                          \
        const FoundryResult answered_ = (call);                   \
        ++hostile_report.calls;                                   \
        if (answered_ != (code)) {                                \
            if (hostile_report.failed_line == 0u) {               \
                hostile_report.failed_line = (uint32_t)__LINE__;  \
                hostile_report.failed_code = (int32_t)answered_;  \
            }                                                     \
            return;                                               \
        }                                                         \
    } while (0)
#define OK(call) ANSWERS(call, FOUNDRY_OK)
#define BAD(call) ANSWERS(call, FOUNDRY_ERR_INVALID_ARGUMENT)
#define REFUSED(call) ANSWERS(call, FOUNDRY_ERR_REFUSED)
#define STALE(call) ANSWERS(call, FOUNDRY_ERR_INVALID_HANDLE)
#define LIMIT(call) ANSWERS(call, FOUNDRY_ERR_LIMIT)
#define TRUTH(cond) ANSWERS((cond) ? FOUNDRY_OK : FOUNDRY_ERR_INTERNAL, FOUNDRY_OK)

/* Every size but the right one. What the call would have filled stays as it was. */
#define LIES(value, call)                                                                   \
    do {                                                                                    \
        const uint32_t lies_[5] = { 0u, 4u, (uint32_t)sizeof(value) - 1u,                   \
                                    (uint32_t)sizeof(value) + 4u, UINT32_MAX };             \
        unsigned char before_[sizeof(value)];                                               \
        const uint32_t truth_ = (uint32_t)sizeof(value);                                    \
        uint32_t lie_;                                                                      \
        for (lie_ = 0; lie_ < 5u; ++lie_) {                                                 \
            memcpy(&(value), &lies_[lie_], sizeof(uint32_t));                               \
            memcpy(before_, &(value), sizeof(value));                                       \
            BAD(call);                                                                      \
            TRUTH(memcmp(before_, &(value), sizeof(value)) == 0);                           \
        }                                                                                   \
        memcpy(&(value), &truth_, sizeof(uint32_t));                                        \
    } while (0)

/* NaN and both infinities in each float from `first` for `count`. memcpy, so that no aliasing or
 * alignment is assumed. */
#define POISON(value, first, count, call)                                                   \
    do {                                                                                    \
        static const uint32_t bits_[3] = { 0x7FC00001u, 0x7F800000u, 0xFF800000u };         \
        unsigned char clean_[sizeof(value)];                                                \
        size_t at_;                                                                         \
        uint32_t kind_;                                                                     \
        memcpy(clean_, &(value), sizeof(value));                                            \
        for (at_ = (first); at_ < (size_t)(first) + 4u * (size_t)(count); at_ += 4u) {      \
            for (kind_ = 0; kind_ < 3u; ++kind_) {                                          \
                memcpy((unsigned char *)&(value) + at_, &bits_[kind_], 4u);                 \
                BAD(call);                                                                  \
                memcpy(&(value), clean_, sizeof(value));                                    \
            }                                                                               \
        }                                                                                   \
    } while (0)

#define SIZED(value) (memset(&(value), 0, sizeof(value)), (value).size = (uint32_t)sizeof(value))
#define STR(text) string_of(text, sizeof(text) - 1u)

static FoundryStr string_of(const char *text, size_t length)
{
    FoundryStr s;
    s.ptr = (const uint8_t *)text;
    s.len = (uint64_t)length;
    return s;
}

static FoundryContentId id(const char *text)
{
    return foundry_content_id(text, strlen(text));
}

static FoundryUiId widget(const char *name)
{
    FoundryUiId w;
    w.bits = foundry_content_id(name, strlen(name)).hash;
    return w;
}

static FoundryVec3 vec3(float x, float y, float z)
{
    FoundryVec3 v;
    v.x = x;
    v.y = y;
    v.z = z;
    return v;
}

static FoundryMat4 identity(void)
{
    FoundryMat4 m;
    int i;
    for (i = 0; i < 16; ++i) m.elements[i] = (i % 5) == 0 ? 1.0f : 0.0f;
    return m;
}

static FoundryPose3D pose_at(float x, float y, float z)
{
    FoundryPose3D p;
    p.position = vec3(x, y, z);
    p.rotation.x = p.rotation.y = p.rotation.z = 0.0f;
    p.rotation.w = 1.0f;
    return p;
}

/* == Things of its own ================================================================= */

static const FoundryVec3 corners[4] = { { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } };
static const uint32_t triangle[3] = { 0, 1, 2 };
static uint8_t texels[4 * 4 * 4];

static FoundryRuntimeMeshDesc mesh_desc(void)
{
    FoundryRuntimeMeshDesc d;
    SIZED(d);
    d.positions = corners;
    d.indices = triangle;
    d.vertex_count = 4;
    d.index_count = 3;
    return d;
}

static FoundryRuntimeTextureDesc texture_desc(void)
{
    FoundryRuntimeTextureDesc d;
    SIZED(d);
    d.width = d.height = 4;
    d.pixels = texels;
    d.pixel_bytes = sizeof texels;
    return d;
}

static FoundryLight3DDesc light_desc(void)
{
    FoundryLight3DDesc d;
    SIZED(d);
    d.kind = 2;
    d.color = vec3(1, 1, 1);
    d.intensity = 10;
    d.range = 4;
    d.inner_cone = 0.2f;
    d.outer_cone = 0.5f;
    d.rotation.w = 1;
    d.source_radius = 0.1f;
    return d;
}

static FoundryShape3D ball(void)
{
    FoundryShape3D s;
    memset(&s, 0, sizeof s);
    s.kind = FOUNDRY_SHAPE_SPHERE;
    s.radius = 0.5f;
    return s;
}

static FoundryBody3DDescEx body_desc(void)
{
    FoundryBody3DDescEx d = foundry_body3d();
    d.kind = 1;
    d.shape = ball();
    d.pose = pose_at(50, 0, 0);
    return d;
}

static FoundryCharacterConfigEx character_config(void)
{
    FoundryCharacterConfigEx c;
    SIZED(c);
    c.config.radius = 0.3f;
    c.config.height = 1.8f;
    c.config.max_slope = 0.7f;
    c.config.step_height = 0.2f;
    c.config.snap_distance = 0.1f;
    c.config.max_move = 1;
    c.config.layer = 2;
    c.config.mask = 1;
    return c;
}

/* Kept for stale handles, and one of each kept alive to attack with. */
static FoundryInstance instance;
static FoundryInstance skinned;
static FoundryLight light;
static FoundryParticleEmitter emitter;
static FoundryBody3D body;
static FoundryCharacter character;
static FoundryRuntimeMesh mesh;
static FoundryRuntimeTexture texture;
static FoundryRuntimeMaterial material;
static FoundryNavMesh nav_mesh;
static FoundryNavMesh seen_mesh;
static FoundryNavCrowd crowd;
static FoundryNavAgent agent;
static FoundryVoice voice;
static FoundryUiScreen screen;
static FoundryEntity figure;

/* == A job with the table in its hands ================================================== */

static FoundryResult from_a_job(const void *input, uint64_t input_size, void *output, uint64_t output_size)
{
    uint32_t *answered = (uint32_t *)output;
    const FoundryMat4 here = identity();
    const FoundryPose3D there = pose_at(0, 0, 0);
    FoundryRuntimeMeshDesc shape = mesh_desc();
    FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
    FoundryKeyboardState keys;
    FoundryModLimits limits;
    FoundryInstance made_instance;
    FoundryRuntimeMesh made_mesh;
    FoundryEntity made_entity;
    FoundryVoice made_voice;
    FoundryStr name;
    FoundryJob job;
    FoundryJobDesc desc;
    uint64_t generation;
    uint32_t n = 0;
    (void)input;
    (void)input_size;
    if (output_size != sizeof *answered) return FOUNDRY_ERR_INVALID_ARGUMENT;
    SIZED(limits);
    SIZED(desc);
    desc.run = from_a_job;
#define NOTHING(call) do { if ((call) != FOUNDRY_ERR_UNAVAILABLE) return FOUNDRY_ERR_REFUSED; ++n; } while (0)
    NOTHING(api->content_generation(&generation));
    NOTHING(api->world_create_entity(&made_entity));
    NOTHING(api->audio_set_master_gain(0.0f));
    NOTHING(api->render3d_instance_create(me, id("demo:models.pair"), &here, &made_instance));
    NOTHING(api->render3d_instance_set_world(hostile_foreign.instance, &here));
    NOTHING(api->input_keyboard(&keys));
    NOTHING(api->mod_limits(me, &limits));
    NOTHING(api->mod_hold_acquire(me, FOUNDRY_GRANT_CAMERA));
    NOTHING(api->job_start(me, &desc, &job));
    NOTHING(api->runtime_mesh_create(me, &shape, &made_mesh));
    NOTHING(api->physics3d_body_set_pose(hostile_foreign.body, &there));
    NOTHING(api->audio_play_ex(me, &play, &made_voice));
    NOTHING(api->ui_label(STR("A")));
    NOTHING(api->locale_current(&name));
#undef NOTHING
    if (api->result_name(FOUNDRY_ERR_LIMIT).len == 0u) return FOUNDRY_ERR_REFUSED;
    *answered = n;
    return FOUNDRY_OK;
}

/* Returns a number that is no result, which must not reach whoever polls. */
static FoundryResult answers_nonsense(const void *input, uint64_t input_size, void *output, uint64_t output_size)
{
    (void)input;
    (void)input_size;
    (void)output;
    (void)output_size;
    return (FoundryResult)12345;
}

/* == Attacks from init ================================================================== */

static void make_my_own(void)
{
    const FoundryMat4 here = identity();
    FoundryRuntimeMeshDesc shape = mesh_desc();
    FoundryRuntimeTextureDesc picture = texture_desc();
    FoundryRuntimeMaterialDesc paint = foundry_runtime_material();
    FoundryLight3DDesc lamp = light_desc();
    FoundryBody3DDescEx solid = body_desc();
    FoundryCharacterConfigEx walker = character_config();
    FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
    play.looping = 1;
    play.spatial = 1;
    play.attenuation = id("demo:att.near");
    OK(api->render3d_instance_create_ex(me, id("demo:models.pair"), &here, &instance));
    OK(api->render3d_instance_create_ex(me, id("demo:hero"), &here, &skinned));
    OK(api->render3d_light_create_ex(me, &lamp, &light));
    OK(api->particles_create(me, id("demo:fx.sparks"), &here, 1, &emitter));
    OK(api->physics3d_body_create_ex(me, &solid, &body));
    OK(api->physics3d_character_create_ex(me, &walker, vec3(60, 0, 0), 0, &character));
    OK(api->runtime_mesh_create(me, &shape, &mesh));
    OK(api->runtime_texture_create(me, &picture, &texture));
    OK(api->runtime_material_create(me, &paint, &material));
    OK(api->nav_mesh_build(me, id("demo:nav.yard"), 0, 0, 1, &nav_mesh));
    OK(api->audio_play_ex(me, &play, &voice));
    OK(api->ui_screen_open(me, id("demo:layouts.panel"), &screen));
    OK(api->world_create_entity(&figure));
    OK(api->animator_add(figure, id("demo:set"), id("demo:machine")));
    OK(api->render3d_instance_follow(me, skinned, figure));
}

/* Someone else's name on a call, and someone else's things in one. */
static void use_what_is_not_mine(void)
{
    const Foreign *f = &hostile_foreign;
    const FoundryMat4 here = identity();
    const FoundryPose3D there = pose_at(0, 0, 0);
    const FoundryVec3 v = { 0, 0, 0 };
    FoundryRuntimeMeshDesc shape = mesh_desc();
    FoundryRuntimeTextureDesc picture = texture_desc();
    FoundryRuntimeMaterialDesc paint = foundry_runtime_material();
    FoundryRuntimeMaterialDesc borrowed = foundry_runtime_material();
    FoundryLight3DDesc lamp = light_desc();
    FoundryBody3DDescEx solid = body_desc();
    FoundryCharacterConfigEx walker = character_config();
    FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
    FoundryModLimits limits;
    FoundryJobDesc work;
    FoundryJobStatus job_status;
    FoundryAssetStatus asset_status;
    FoundryBodyMove3D moved;
    FoundryCharacterMoveEx walked;
    FoundryNavMeshState mesh_state;
    FoundryNavLocation location;
    FoundryNavPathDesc way;
    FoundryNavPath path;
    FoundryNavCrowdReport crowd_report;
    FoundryNavWish wish;
    FoundryNavAgentDesc walker_agent = foundry_nav_agent();
    FoundryVoiceState voice_state;
    FoundryFadeDesc fade;
    FoundryMaterialRef ref, none;
    FoundryInstance two[2];
    FoundryMat4 worlds[2];
    FoundryFootProbe probe;
    FoundryJob job;
    FoundryAssetRequest request;
    FoundryLight lights[4];
    FoundryRuntimeMesh m;
    FoundryRuntimeTexture t;
    FoundryRuntimeMaterial p;
    FoundryInstance i;
    FoundryLight l;
    FoundryParticleEmitter e;
    FoundryBody3D b;
    FoundryCharacter c;
    FoundryVoice o;
    FoundryNavMesh n;
    FoundryNavAgent a;
    FoundryUiScreen s;
    FoundryBool on;
    uint32_t count;
    SIZED(limits);
    SIZED(work);
    SIZED(job_status);
    SIZED(asset_status);
    SIZED(moved);
    SIZED(walked);
    SIZED(mesh_state);
    SIZED(location);
    SIZED(way);
    SIZED(path);
    SIZED(crowd_report);
    SIZED(wish);
    SIZED(voice_state);
    SIZED(fade);
    work.run = answers_nonsense;
    memset(&none, 0, sizeof none);
    memset(&ref, 0, sizeof ref);
    ref.runtime = f->material;

    /* In another mod's name. */
    REFUSED(api->mod_granted(f->mod, FOUNDRY_GRANT_CAMERA, &on));
    REFUSED(api->mod_limits(f->mod, &limits));
    REFUSED(api->mod_hold_acquire(f->mod, FOUNDRY_GRANT_CAMERA));
    REFUSED(api->mod_hold_release(f->mod, FOUNDRY_GRANT_CAMERA));
    REFUSED(api->job_start(f->mod, &work, &job));
    REFUSED(api->asset_acquire_start(f->mod, id("demo:textures.crate"), 0, &request));
    REFUSED(api->frame_callback_unregister(f->mod));
    REFUSED(api->runtime_mesh_create(f->mod, &shape, &m));
    REFUSED(api->runtime_texture_create(f->mod, &picture, &t));
    REFUSED(api->runtime_material_create(f->mod, &paint, &p));
    REFUSED(api->particles_create(f->mod, id("demo:fx.sparks"), &here, 0, &e));
    REFUSED(api->render3d_light_create_ex(f->mod, &lamp, &l));
    REFUSED(api->render3d_instance_create_ex(f->mod, id("demo:models.pair"), &here, &i));
    REFUSED(api->physics3d_body_create_ex(f->mod, &solid, &b));
    REFUSED(api->physics3d_character_create_ex(f->mod, &walker, v, 0, &c));
    REFUSED(api->nav_mesh_build(f->mod, id("demo:nav.yard"), 0, 0, 1, &n));
    REFUSED(api->audio_play_ex(f->mod, &play, &o));
    REFUSED(api->ui_screen_open(f->mod, id("demo:layouts.panel"), &s));
    REFUSED(api->music_stop(f->mod, 0));
    REFUSED(api->locale_choose(f->mod, STR("en")));
    REFUSED(api->input_context_set(f->mod, id("demo:context.menu"), 1));
    REFUSED(api->input_binding_clear(f->mod, id("demo:action.jump"), 0));
    REFUSED(api->input_rumble(f->mod, 0, 1, 1, 100));
    REFUSED(api->audio_output_count(f->mod, &count, &count));

    /* Work of another's. */
    REFUSED(api->job_poll(f->job, &job_status));
    REFUSED(api->job_release(f->job));
    REFUSED(api->asset_acquire_poll(f->request, &asset_status));
    REFUSED(api->asset_acquire_release(f->request));

    /* Geometry, by itself and inside something of its own. */
    REFUSED(api->runtime_mesh_update(f->mesh, &shape));
    REFUSED(api->runtime_mesh_destroy(f->mesh));
    REFUSED(api->runtime_mesh_state(f->mesh, &count));
    REFUSED(api->runtime_texture_write(f->texture, 0, 0, 1, 1, texels, 4));
    REFUSED(api->runtime_texture_destroy(f->texture));
    REFUSED(api->runtime_texture_state(f->texture, &count));
    REFUSED(api->runtime_material_set(f->material, &paint));
    REFUSED(api->runtime_material_destroy(f->material));
    REFUSED(api->runtime_material_state(f->material, &count));
    borrowed.base_color_texture.runtime = f->texture;
    REFUSED(api->runtime_material_create(me, &borrowed, &p));
    REFUSED(api->runtime_material_set(material, &borrowed));
    REFUSED(api->render3d_instance_create_mesh(me, f->mesh, &none, 1, &here, &i));
    REFUSED(api->render3d_instance_create_mesh(me, mesh, &ref, 1, &here, &i));
    REFUSED(api->render3d_instance_set_material_ex(instance, 0, &ref));
    REFUSED(api->render3d_instance_set_material_ex(f->instance, 0, &none));
    two[0] = instance;
    two[1] = f->instance;
    worlds[0] = here;
    worlds[1] = here;
    worlds[0].elements[12] = 7;
    REFUSED(api->render3d_instances_set_worlds(me, two, worlds, 2));

    /* Lights, particles and figures. */
    REFUSED(api->render3d_light_set_ex(f->light, &lamp));
    REFUSED(api->render3d_model_lights_create(me, f->instance, lights, 4, &count));
    REFUSED(api->particles_destroy(f->emitter));
    REFUSED(api->particles_set_transform(f->emitter, &here));
    REFUSED(api->particles_play(f->emitter));
    REFUSED(api->particles_stop(f->emitter));
    REFUSED(api->particles_clear(f->emitter));
    REFUSED(api->particles_count(f->emitter, &count));
    REFUSED(api->render3d_instance_follow(me, f->skinned, f->figure));
    REFUSED(api->render3d_instance_foot_probes(f->skinned, &probe, 1, &count));
    REFUSED(api->render3d_instance_feet(f->skinned, 0, 0, 0));
    REFUSED(api->render3d_instance_aim(f->skinned, STR("look"), &v));

    /* Bodies and crowds. */
    REFUSED(api->physics3d_body_set_scale(f->body, vec3(2, 2, 2)));
    REFUSED(api->physics3d_body_set_push(f->body, 1));
    REFUSED(api->physics3d_body_move(f->body, &there, 0, 0, &moved));
    REFUSED(api->physics3d_character_move_ex(f->character, v, &walked));
    REFUSED(api->nav_mesh_state(f->nav_mesh, &mesh_state));
    REFUSED(api->nav_mesh_destroy(f->nav_mesh));
    REFUSED(api->nav_locate(f->nav_mesh, v, v, &location));
    REFUSED(api->nav_path(f->nav_mesh, &way, 0, 0, &path));
    REFUSED(api->nav_crowd_destroy(f->crowd));
    REFUSED(api->nav_crowd_set_mesh(f->crowd, nav_mesh));
    REFUSED(api->nav_crowd_add(f->crowd, &walker_agent, v, &a));
    REFUSED(api->nav_crowd_remove(f->crowd, f->agent));
    REFUSED(api->nav_crowd_set_target(f->crowd, f->agent, v));
    REFUSED(api->nav_crowd_clear_target(f->crowd, f->agent));
    REFUSED(api->nav_crowd_set_speed(f->crowd, f->agent, 1));
    REFUSED(api->nav_crowd_set_area_cost(f->crowd, f->agent, id("demo:a.mud"), 2));
    REFUSED(api->nav_crowd_place(f->crowd, f->agent, v));
    REFUSED(api->nav_crowd_step(f->crowd, 0.1f));
    REFUSED(api->nav_crowd_wish(f->crowd, f->agent, &wish));
    REFUSED(api->nav_crowd_report(f->crowd, &crowd_report));

    /* Sounds. The screens are the frame's. */
    REFUSED(api->audio_voice_state(f->voice, &voice_state));
    REFUSED(api->audio_voice_set_position(f->voice, &v));
    REFUSED(api->audio_voice_set_occlusion(f->voice, 1));
    REFUSED(api->audio_voice_fade(f->voice, &fade));
}

static void lie_about_sizes(void)
{
    const FoundryMat4 here = identity();
    const FoundryPose3D there = pose_at(0, 5, 0);
    const FoundryShape3D shape = ball();
    const FoundryVec3 up = { 0, 5, 0 };
    const FoundryVec3 down = { 0, -1, 0 };
    FoundryFilter3D filter;
    FoundryBool hit = 0;
    FoundryStr empty;
    memset(&filter, 0, sizeof filter);
    memset(&empty, 0, sizeof empty);
    filter.mask = UINT32_MAX;
    {
        FoundryModLimits limits;
        FoundryRender3DStats stats;
        FoundryHostInfo info;
        SIZED(limits);
        SIZED(stats);
        SIZED(info);
        LIES(limits, api->mod_limits(me, &limits));
        LIES(stats, api->render3d_stats(&stats));
        LIES(info, api->host_info(&info));
    }
    {
        FoundryJobDesc work;
        FoundryJobStatus status;
        FoundryAssetStatus asset_status;
        FoundryJob job = { 0x5A5A5A5A5A5A5A5AuLL };
        FoundryAssetRequest request;
        SIZED(work);
        SIZED(status);
        SIZED(asset_status);
        work.run = answers_nonsense;
        LIES(work, api->job_start(me, &work, &job));
        TRUTH(job.bits == 0x5A5A5A5A5A5A5A5AuLL);
        OK(api->job_start(me, &work, &job));
        LIES(status, api->job_poll(job, &status));
        OK(api->job_release(job));
        OK(api->asset_acquire_start(me, id("demo:textures.crate"), 0, &request));
        LIES(asset_status, api->asset_acquire_poll(request, &asset_status));
        OK(api->asset_acquire_release(request));
    }
    {
        FoundryFrameCallbackDesc desc;
        SIZED(desc);
        LIES(desc, api->frame_callback_register(me, &desc));
        BAD(api->frame_callback_register(me, &desc)); /* no function */
    }
    {
        FoundryRuntimeMeshDesc d = mesh_desc();
        FoundryRuntimeTextureDesc picture = texture_desc();
        FoundryRuntimeMaterialDesc paint = foundry_runtime_material();
        FoundryRuntimeMesh m;
        FoundryRuntimeTexture t;
        FoundryRuntimeMaterial p;
        LIES(d, api->runtime_mesh_create(me, &d, &m));
        LIES(d, api->runtime_mesh_update(mesh, &d));
        LIES(picture, api->runtime_texture_create(me, &picture, &t));
        LIES(paint, api->runtime_material_create(me, &paint, &p));
        LIES(paint, api->runtime_material_set(material, &paint));
    }
    {
        FoundryLight3DDesc lamp = light_desc();
        FoundryBody3DDescEx solid = body_desc();
        FoundryCharacterConfigEx walker = character_config();
        FoundryCharacterMoveEx walked;
        FoundryBodyMove3D moved;
        FoundryPhysics3DReport report;
        FoundryHit3DEx found;
        FoundryLight l;
        FoundryBody3D b;
        FoundryCharacter c;
        SIZED(walked);
        SIZED(moved);
        SIZED(report);
        SIZED(found);
        LIES(lamp, api->render3d_light_create_ex(me, &lamp, &l));
        LIES(lamp, api->render3d_light_set_ex(light, &lamp));
        LIES(solid, api->physics3d_body_create_ex(me, &solid, &b));
        LIES(solid, api->physics3d_body_get_ex(body, &solid));
        LIES(walker, api->physics3d_character_create_ex(me, &walker, up, 0, &c));
        LIES(walked, api->physics3d_character_move_ex(character, down, &walked));
        LIES(moved, api->physics3d_body_move(body, &there, 0, 0, &moved));
        LIES(report, api->physics3d_report(&report));
        LIES(found, api->physics3d_raycast_ex(up, down, 10, &filter, &found, &hit));
        LIES(found, api->physics3d_shape_cast_ex(&shape, &there, down, &filter, &found, &hit));
        LIES(found, api->physics3d_shape_sweep(&shape, &there, &there, &filter, &found, &hit));
        TRUTH(hit == 0);
    }
    {
        FoundryNavMeshState state;
        SIZED(state);
        LIES(state, api->nav_mesh_state(nav_mesh, &state));
    }
    {
        FoundryAnimatorPlay play = foundry_animator_play();
        FoundryAnimatorState state;
        FoundryRootMotion motion;
        SIZED(state);
        SIZED(motion);
        play.clip = STR("walk");
        LIES(play, api->animator_play(figure, &play));
        LIES(state, api->animator_state(figure, 0, &state));
        LIES(motion, api->animator_root_motion(figure, &motion));
    }
    {
        FoundryAudioClock clock;
        FoundrySoundInfo info;
        FoundryAudioReport report;
        FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
        FoundryVoiceState state;
        FoundryFadeDesc fade;
        FoundryVoice o;
        SIZED(clock);
        SIZED(info);
        SIZED(report);
        SIZED(state);
        SIZED(fade);
        LIES(clock, api->audio_clock(&clock));
        LIES(info, api->audio_sound_info(id("demo:sound.hum"), &info));
        LIES(report, api->audio_report(&report));
        LIES(play, api->audio_play_ex(me, &play, &o));
        LIES(state, api->audio_voice_state(voice, &state));
        LIES(fade, api->audio_voice_fade(voice, &fade));
    }
    {
        FoundryTextStyle style = foundry_text(id("demo:fonts.body"), 16);
        FoundryRenderTextOptions options;
        FoundryRenderVec2 box;
        FoundryLocale language;
        FoundryCursor cursor = FOUNDRY_CURSOR_BEGIN;
        memset(&options, 0, sizeof options);
        options.scale = 1;
        SIZED(language);
        LIES(style, api->render_measure_face_text(&style, STR("A"), &options, &box));
        LIES(language, api->locale_next(&cursor, &language));
        TRUTH(cursor.bits == 0u);
    }
    if (hostile_granted != 0u) {
        FoundryListener listener;
        FoundryBindingChange change;
        SIZED(listener);
        SIZED(change);
        listener.forward = vec3(0, 0, -1);
        listener.up = vec3(0, 1, 0);
        OK(api->mod_hold_acquire(me, FOUNDRY_GRANT_MIX));
        LIES(listener, api->audio_listener_set(me, &listener));
        POISON(listener, 4, 9, api->audio_listener_set(me, &listener));
        LIES(change, api->input_binding_clear(me, id("demo:action.jump"), &change));
        OK(api->mod_hold_release(me, FOUNDRY_GRANT_MIX));
    }
    (void)here;
}

static void send_poison(void)
{
    FoundryMat4 here = identity();
    FoundryVec3 v = { 0, 5, 0 };
    FoundryVec3 down = { 0, -1, 0 };
    FoundryPose3D there = pose_at(50, 0, 0);
    FoundryShape3D shape = ball();
    FoundryFilter3D filter;
    float number = 0.5f;
    FoundryBool hit = 0;
    uint32_t count = 0;
    memset(&filter, 0, sizeof filter);
    filter.mask = UINT32_MAX;
    {
        FoundryLight3DDesc lamp = light_desc();
        FoundryBody3DDescEx solid = body_desc();
        FoundryCharacterConfigEx walker = character_config();
        FoundryCharacterMoveEx walked;
        FoundryBodyMove3D moved;
        FoundryHit3DEx found;
        FoundryContact3D contact;
        FoundryInstance i;
        FoundryLight l;
        FoundryParticleEmitter e;
        FoundryBody3D b;
        FoundryCharacter c;
        SIZED(walked);
        SIZED(moved);
        SIZED(found);
        POISON(here, 0, 16, api->render3d_instance_create_ex(me, id("demo:models.pair"), &here, &i));
        POISON(here, 0, 16, api->particles_create(me, id("demo:fx.sparks"), &here, 0, &e));
        POISON(here, 0, 16, api->particles_set_transform(emitter, &here));
        POISON(here, 0, 16, api->render3d_instances_set_worlds(me, &instance, &here, 1));
        POISON(lamp, 8, 15, api->render3d_light_create_ex(me, &lamp, &l));
        POISON(lamp, 8, 15, api->render3d_light_set_ex(light, &lamp));
        POISON(solid, offsetof(FoundryBody3DDescEx, shape) + 4u, 1, api->physics3d_body_create_ex(me, &solid, &b));
        POISON(solid, offsetof(FoundryBody3DDescEx, pose), 10, api->physics3d_body_create_ex(me, &solid, &b));
        POISON(solid, offsetof(FoundryBody3DDescEx, push), 1, api->physics3d_body_create_ex(me, &solid, &b));
        POISON(v, 0, 3, api->physics3d_body_set_scale(body, v));
        POISON(number, 0, 1, api->physics3d_body_set_push(body, number));
        POISON(there, 0, 7, api->physics3d_body_move(body, &there, 0, 0, &moved));
        POISON(walker, 4, 6, api->physics3d_character_create_ex(me, &walker, v, 0, &c));
        POISON(v, 0, 3, api->physics3d_character_create_ex(me, &walker, v, 0, &c));
        POISON(v, 0, 3, api->physics3d_character_move_ex(character, v, &walked));
        POISON(v, 0, 3, api->physics3d_raycast_ex(v, down, 1, &filter, &found, &hit));
        POISON(down, 0, 3, api->physics3d_raycast_ex(v, down, 1, &filter, &found, &hit));
        POISON(number, 0, 1, api->physics3d_raycast_ex(v, down, number, &filter, &found, &hit));
        POISON(shape, 4, 1, api->physics3d_shape_cast_ex(&shape, &there, down, &filter, &found, &hit));
        POISON(there, 0, 7, api->physics3d_shape_cast_ex(&shape, &there, down, &filter, &found, &hit));
        POISON(down, 0, 3, api->physics3d_shape_cast_ex(&shape, &there, down, &filter, &found, &hit));
        POISON(there, 0, 7, api->physics3d_shape_sweep(&shape, &there, &there, &filter, &found, &hit));
        POISON(there, 0, 7, api->physics3d_contacts(&shape, &there, &filter, &contact, 1, &count, &count));
    }
    {
        /* A mesh is read whole before any of it is kept. */
        FoundryVec3 points[4];
        float normals[4][3];
        float pairs[4][2];
        float colours[4][4];
        FoundryRuntimeMeshDesc d = mesh_desc();
        FoundryRuntimeMaterialDesc paint = foundry_runtime_material();
        FoundryRuntimeMesh m;
        FoundryRuntimeMaterial p;
        uint32_t indices[3] = { 0, 1, 2 };
        int i;
        memcpy(points, corners, sizeof points);
        memset(pairs, 0, sizeof pairs);
        memset(colours, 0, sizeof colours);
        for (i = 0; i < 4; ++i) {
            normals[i][0] = normals[i][1] = 0.0f;
            normals[i][2] = 1.0f;
        }
        d.positions = points;
        d.normals = (const FoundryVec3 *)(const void *)normals;
        d.uvs = pairs;
        d.colors = colours;
        d.indices = indices;
        POISON(points, 0, 12, api->runtime_mesh_create(me, &d, &m));
        POISON(normals, 0, 12, api->runtime_mesh_create(me, &d, &m));
        POISON(pairs, 0, 8, api->runtime_mesh_update(mesh, &d));
        POISON(colours, 0, 16, api->runtime_mesh_update(mesh, &d));
        indices[1] = 4;
        BAD(api->runtime_mesh_update(mesh, &d));
        indices[1] = UINT32_MAX;
        BAD(api->runtime_mesh_create(me, &d, &m));
        paint.shading = id("foundry:shading.lit");
        POISON(paint, offsetof(FoundryRuntimeMaterialDesc, base_color), 4, api->runtime_material_create(me, &paint, &p));
        POISON(paint, offsetof(FoundryRuntimeMaterialDesc, alpha_cutoff), 9, api->runtime_material_set(material, &paint));
    }
    {
        FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
        FoundryFadeDesc fade;
        FoundryVoice o;
        SIZED(fade);
        play.spatial = 1;
        play.attenuation = id("demo:att.near");
        POISON(play, offsetof(FoundryPlayDesc, gain), 8, api->audio_play_ex(me, &play, &o));
        POISON(v, 0, 3, api->audio_voice_set_position(voice, &v));
        POISON(number, 0, 1, api->audio_voice_set_occlusion(voice, number));
        POISON(fade, offsetof(FoundryFadeDesc, to), 1, api->audio_voice_fade(voice, &fade));
    }
    {
        FoundryTextStyle style = foundry_text(id("demo:fonts.body"), 16);
        FoundryRenderTextOptions options;
        FoundryRenderVec2 box;
        memset(&options, 0, sizeof options);
        options.scale = 1;
        POISON(style, offsetof(FoundryTextStyle, wrap_width), 1, api->render_measure_face_text(&style, STR("A"), &options, &box));
        POISON(options, offsetof(FoundryRenderTextOptions, scale), 1, api->render_measure_face_text(&style, STR("A"), &options, &box));
    }
    POISON(number, 0, 1, api->animator_param_set(figure, STR("speed"), number));
    /* The set is steered by a machine, so these are refused for that; the number first. */
    POISON(number, 0, 1, api->animator_seek(figure, number));
    POISON(v, 0, 3, api->render3d_instance_aim(skinned, STR("look"), &v));
    TRUTH(hit == 0 && count == 0u);
}

/* Asks for everything a grant covers, with none or with all of them. */
static void take_every_hold(void)
{
    static const FoundryGrant held[5] = { FOUNDRY_GRANT_CAMERA, FOUNDRY_GRANT_POINTER, FOUNDRY_GRANT_LOOK,
                                          FOUNDRY_GRANT_MUSIC, FOUNDRY_GRANT_MIX };
    const FoundryResult answer = hostile_granted != 0u ? FOUNDRY_OK : FOUNDRY_ERR_REFUSED;
    FoundryLight3DDesc lamp = light_desc();
    FoundryCamera3D camera;
    FoundryBool on = 9;
    FoundryGrant grant;
    uint32_t count = 0, chosen = 0;
    int i;
    memset(&camera, 0, sizeof camera);
    camera.rotation.w = 1;
    camera.fov_y = 1;
    camera.near = 0.1f;
    camera.far = 50;
    lamp.casts_shadow = 1;
    for (grant = 1; grant <= FOUNDRY_GRANT_LANGUAGE; ++grant) {
        OK(api->mod_granted(me, grant, &on));
        TRUTH(on == (hostile_granted != 0u ? 1u : 0u));
    }
    BAD(api->mod_granted(me, 0, &on));
    BAD(api->mod_granted(me, FOUNDRY_GRANT_LANGUAGE + 1u, &on));
    BAD(api->mod_granted(me, UINT32_MAX, &on));
    BAD(api->mod_hold_acquire(me, FOUNDRY_GRANT_SHADOWS));
    BAD(api->mod_hold_acquire(me, UINT32_MAX));
    /* What needs a hold is refused before there is one, grant or no grant. */
    REFUSED(api->render3d_camera_set(me, &camera));
    REFUSED(api->pointer_capture_set(me, 1));
    REFUSED(api->frame_environment_set(me, id("demo:environments.dusk")));
    REFUSED(api->frame_tone_set(me, id("demo:tones.auto")));
    REFUSED(api->audio_bus_set_gain(me, id("demo:bus.world"), 0, 0));
    REFUSED(api->audio_effect_set(me, id("demo:bus.world"), 0, id("demo:fx.open"), 0));
    REFUSED(api->audio_listener_set(me, 0));
    REFUSED(api->music_play(me, id("demo:music.chase")));
    REFUSED(api->music_stop(me, 0));
    REFUSED(api->music_stinger(me, id("demo:music.caught")));
    REFUSED(api->music_set_gain(me, 0, 0));
    for (i = 0; i < 5; ++i) ANSWERS(api->mod_hold_acquire(me, held[i]), answer);
    ANSWERS(api->render3d_camera_set(me, &camera), answer);
    if (hostile_granted != 0u) {
        POISON(camera, 0, 10, api->render3d_camera_set(me, &camera));
    }
    ANSWERS(api->frame_environment_set(me, id("demo:environments.dusk")), answer);
    ANSWERS(api->frame_tone_set(me, id("demo:tones.auto")), answer);
    ANSWERS(api->audio_bus_set_gain(me, id("demo:bus.master"), 0, 0), answer);
    ANSWERS(api->audio_effect_set(me, id("demo:bus.world"), 0, id("demo:fx.open"), 0), answer);
    ANSWERS(api->music_play(me, id("demo:music.chase")), answer);
    ANSWERS(api->music_set_gain(me, 0, 0), answer);
    ANSWERS(api->render3d_light_set_ex(light, &lamp), answer);
    ANSWERS(api->locale_choose(me, STR("ka")), answer);
    ANSWERS(api->input_context_set(me, id("demo:context.menu"), 1), answer);
    ANSWERS(api->audio_output_count(me, &count, &chosen), answer);
    /* The player's own file. Nothing hostile about asking for it back. */
    ANSWERS(api->input_binding_clear(me, id("demo:action.jump"), 0), answer);
}

/* Counts that no array has. Each is refused before the array is read. */
static void ask_for_too_much(void)
{
    const FoundryMat4 here = identity();
    const FoundryPose3D there = pose_at(50, 0, 0);
    const FoundryShape3D shape = ball();
    FoundryFilter3D filter;
    FoundryRuntimeMeshDesc d = mesh_desc();
    FoundryRuntimeTextureDesc picture = texture_desc();
    FoundryBody3DDescEx solid = body_desc();
    FoundryMaterialRef ref;
    FoundryNavBox box;
    FoundryContact3D contact;
    FoundryCharacter crushed;
    FoundryBodyMove3D moved;
    FoundryStringArg args[1];
    FoundryBinding binding = foundry_binding(STR("key.w"));
    FoundryJobDesc work;
    FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
    FoundryRuntimeMesh m;
    FoundryRuntimeTexture t;
    FoundryInstance i;
    FoundryBody3D b;
    FoundryNavMesh n;
    FoundryJob job;
    FoundryVoice o;
    uint8_t text[8];
    uint64_t length = 0;
    uint32_t count = 0, total = 0;
    memset(&filter, 0, sizeof filter);
    filter.mask = UINT32_MAX;
    memset(&ref, 0, sizeof ref);
    memset(&box, 0, sizeof box);
    args[0] = foundry_arg_int(STR("n"), 1);
    SIZED(moved);
    SIZED(work);

    d.vertex_count = UINT32_MAX;
    LIMIT(api->runtime_mesh_create(me, &d, &m));
    LIMIT(api->runtime_mesh_update(mesh, &d));
    d = mesh_desc();
    d.index_count = UINT32_MAX;
    LIMIT(api->runtime_mesh_create(me, &d, &m));
    picture.width = picture.height = 65536;
    picture.pixel_bytes = (uint64_t)65536 * 65536 * 4;
    LIMIT(api->runtime_texture_create(me, &picture, &t));
    picture.pixel_bytes = 64;
    BAD(api->runtime_texture_create(me, &picture, &t));
    BAD(api->runtime_texture_write(texture, 0, 0, UINT32_MAX, UINT32_MAX, texels, sizeof texels));
    BAD(api->runtime_texture_write(texture, UINT32_MAX, UINT32_MAX, 4, 4, texels, sizeof texels));
    BAD(api->render3d_instance_create_mesh(me, mesh, &ref, UINT32_MAX, &here, &i));
    LIMIT(api->render3d_instances_set_worlds(me, &instance, &here, UINT32_MAX));
    solid.shape.kind = FOUNDRY_SHAPE_HULL;
    solid.shape.radius = 0;
    solid.positions = corners;
    solid.position_count = UINT32_MAX;
    LIMIT(api->physics3d_body_create_ex(me, &solid, &b));
    solid.shape.kind = FOUNDRY_SHAPE_MESH;
    solid.kind = 0;
    solid.indices = triangle;
    solid.position_count = UINT32_MAX;
    solid.index_count = UINT32_MAX - 2u;
    LIMIT(api->physics3d_body_create_ex(me, &solid, &b));
    LIMIT(api->physics3d_contacts(&shape, &there, &filter, &contact, UINT32_MAX, &count, &total));
    LIMIT(api->physics3d_body_move(body, &there, &crushed, UINT32_MAX, &moved));
    LIMIT(api->nav_mesh_build(me, id("demo:nav.yard"), &box, UINT32_MAX, 1, &n));
    LIMIT(api->string_format(id("demo:words"), STR("lamps"), args, UINT32_MAX, text, sizeof text, &length));
    /* A message that does not fit says how long it is and writes none of it. */
    memset(text, 0x5A, sizeof text);
    LIMIT(api->string_format(id("demo:words"), STR("more"), 0, 0, text, 1, &length));
    TRUTH(length > 1u && text[0] == 0x5A);
    work.run = answers_nonsense;
    work.output_size = UINT64_MAX;
    LIMIT(api->job_start(me, &work, &job));
    work.output_size = 1;
    work.input = texels;
    work.input_size = UINT64_MAX;
    LIMIT(api->job_start(me, &work, &job));
    play.start_frame = UINT64_MAX;
    BAD(api->audio_play_ex(me, &play, &o));
    if (hostile_granted != 0u) {
        const FoundryResult many = api->input_binding_set(me, id("demo:action.jump"), &binding, UINT32_MAX, 0);
        TRUTH(many == FOUNDRY_ERR_LIMIT || many == FOUNDRY_ERR_INVALID_ARGUMENT);
        BAD(api->input_rumble(me, UINT32_MAX, 1, 1, 100));
    }
}

/* One of each made and destroyed: the old handle is nobody's, however its slot is reused. */
static void use_what_is_gone(void)
{
    const FoundryMat4 here = identity();
    const FoundryVec3 v = { 0, 0, 0 };
    const FoundryPose3D there = pose_at(0, 0, 0);
    FoundryRuntimeMeshDesc shape = mesh_desc();
    FoundryRuntimeTextureDesc picture = texture_desc();
    FoundryRuntimeMaterialDesc paint = foundry_runtime_material();
    FoundryLight3DDesc lamp = light_desc();
    FoundryBody3DDescEx solid = body_desc();
    FoundryBodyMove3D moved;
    FoundryJobDesc work;
    FoundryJobStatus status;
    FoundryRuntimeMesh m, m2;
    FoundryRuntimeTexture t;
    FoundryRuntimeMaterial p;
    FoundryParticleEmitter e;
    FoundryLight l;
    FoundryBody3D b;
    FoundryJob job, none;
    FoundryUiScreen s;
    FoundryEntity gone;
    FoundryMaterialRef ref;
    FoundryInstance i;
    uint32_t count;
    memset(&none, 0, sizeof none);
    memset(&ref, 0, sizeof ref);
    SIZED(moved);
    SIZED(work);
    SIZED(status);
    OK(api->runtime_mesh_create(me, &shape, &m));
    OK(api->runtime_mesh_destroy(m));
    OK(api->runtime_mesh_create(me, &shape, &m2));
    STALE(api->runtime_mesh_destroy(m));
    STALE(api->runtime_mesh_update(m, &shape));
    STALE(api->runtime_mesh_state(m, &count));
    STALE(api->render3d_instance_create_mesh(me, m, &ref, 1, &here, &i));
    OK(api->runtime_mesh_destroy(m2));
    OK(api->runtime_texture_create(me, &picture, &t));
    OK(api->runtime_texture_destroy(t));
    STALE(api->runtime_texture_destroy(t));
    STALE(api->runtime_texture_write(t, 0, 0, 1, 1, texels, 4));
    STALE(api->runtime_texture_state(t, &count));
    paint.base_color_texture.runtime = t;
    STALE(api->runtime_material_set(material, &paint));
    paint = foundry_runtime_material();
    OK(api->runtime_material_create(me, &paint, &p));
    OK(api->runtime_material_destroy(p));
    STALE(api->runtime_material_set(p, &paint));
    STALE(api->runtime_material_state(p, &count));
    ref.runtime = p;
    STALE(api->render3d_instance_set_material_ex(instance, 0, &ref));
    OK(api->particles_create(me, id("demo:fx.sparks"), &here, 0, &e));
    OK(api->particles_destroy(e));
    STALE(api->particles_destroy(e));
    STALE(api->particles_count(e, &count));
    STALE(api->particles_play(e));
    OK(api->render3d_light_create_ex(me, &lamp, &l));
    OK(api->render3d_light_destroy(l));
    STALE(api->render3d_light_set_ex(l, &lamp));
    OK(api->physics3d_body_create_ex(me, &solid, &b));
    OK(api->physics3d_body_destroy(b));
    STALE(api->physics3d_body_get_ex(b, &solid));
    STALE(api->physics3d_body_move(b, &there, 0, 0, &moved));
    STALE(api->physics3d_body_set_push(b, 0));
    work.run = answers_nonsense;
    OK(api->job_start(me, &work, &job));
    OK(api->job_release(job));
    STALE(api->job_release(job));
    STALE(api->job_poll(job, &status));
    STALE(api->job_poll(none, &status));
    OK(api->ui_screen_open(me, id("demo:layouts.panel"), &s));
    OK(api->ui_screen_close(s));
    STALE(api->ui_screen_close(s));
    OK(api->world_create_entity(&gone));
    OK(api->world_destroy_entity(gone));
    STALE(api->animator_add(gone, id("demo:set"), id("demo:machine")));
    STALE(api->animator_set_speed(gone, 1));
    STALE(api->render3d_instance_follow(me, skinned, gone));
    (void)v;
}

/* == Attacks from a system ============================================================== */

/* All that a simulation must never read, since it differs between machines. */
static void look_where_a_system_may_not(void)
{
    FoundryAudioClock clock;
    FoundrySoundInfo info;
    FoundryAudioReport heard;
    FoundryVoiceState state;
    FoundryPhysics3DReport bodies;
    FoundryTextStyle style = foundry_text(id("demo:fonts.body"), 16);
    FoundryRenderTextOptions options;
    FoundryRenderVec2 box;
    FoundryContentId current;
    FoundryLocale language;
    FoundryCursor cursor = FOUNDRY_CURSOR_BEGIN;
    FoundryStr name;
    FoundryUiScreen s;
    FoundryJobDesc work;
    FoundryJobStatus status;
    FoundryJob job;
    FoundryNavMeshState mesh_state;
    uint64_t length;
    float number;
    uint32_t count;
    memset(&options, 0, sizeof options);
    options.scale = 1;
    SIZED(clock);
    SIZED(info);
    SIZED(heard);
    SIZED(state);
    SIZED(bodies);
    SIZED(language);
    SIZED(work);
    SIZED(status);
    SIZED(mesh_state);
    REFUSED(api->audio_clock(&clock));
    REFUSED(api->audio_sound_info(id("demo:sound.hum"), &info));
    REFUSED(api->audio_report(&heard));
    REFUSED(api->audio_voice_state(voice, &state));
    REFUSED(api->music_current(me, &current));
    REFUSED(api->physics3d_report(&bodies));
    REFUSED(api->frame_exposure(&number));
    REFUSED(api->runtime_mesh_state(mesh, &count));
    REFUSED(api->runtime_texture_state(texture, &count));
    REFUSED(api->runtime_material_state(material, &count));
    REFUSED(api->render_measure_face_text(&style, STR("A"), &options, &box));
    REFUSED(api->string_format(id("demo:words"), STR("more"), 0, 0, 0, 0, &length));
    REFUSED(api->locale_current(&name));
    REFUSED(api->locale_next(&cursor, &language));
    REFUSED(api->locale_choose(me, STR("en")));
    REFUSED(api->ui_screen_open(me, id("demo:layouts.panel"), &s));
    REFUSED(api->input_binding_clear(me, id("demo:action.jump"), 0));
    REFUSED(api->audio_output_count(me, &count, &count));
    /* A result for the screen, polled by the simulation. */
    work.run = answers_nonsense;
    OK(api->job_start(me, &work, &job));
    REFUSED(api->job_poll(job, &status));
    OK(api->job_release(job));
    /* Nor may it end one that is for the screen, since when it ended would show. */
    OK(api->nav_mesh_build(me, id("demo:nav.yard"), 0, 0, 0, &seen_mesh));
    REFUSED(api->nav_mesh_state(seen_mesh, &mesh_state));
    REFUSED(api->nav_mesh_destroy(seen_mesh));
}

static void attack_the_crowd(void)
{
    FoundryNavCrowdDesc d = foundry_nav_crowd();
    FoundryNavAgentDesc walker = foundry_nav_agent();
    FoundryNavLocation location;
    FoundryNavPathDesc way;
    FoundryNavPath path;
    FoundryNavCorner corner;
    FoundryNavWish wish;
    FoundryNavCrowdReport report;
    FoundryNavAreaCost costs[1];
    FoundryNavAgent a;
    FoundryNavCrowd c;
    FoundryNavCrowd no_crowd;
    FoundryVec3 v = { 3, 0, 3 };
    float number = 0.5f;
    SIZED(location);
    SIZED(way);
    SIZED(path);
    SIZED(wish);
    SIZED(report);
    memset(costs, 0, sizeof costs);
    memset(&no_crowd, 0, sizeof no_crowd);
    d.max_agents = 4;
    way.from = vec3(1, 0, 3);
    way.to = vec3(8, 0, 3);
    way.extent = vec3(1, 1, 1);
    LIES(d, api->nav_crowd_create(me, nav_mesh, &d, &c));
    POISON(d, offsetof(FoundryNavCrowdDesc, horizon), 1, api->nav_crowd_create(me, nav_mesh, &d, &c));
    d.max_agents = UINT32_MAX;
    LIMIT(api->nav_crowd_create(me, nav_mesh, &d, &c));
    d.max_agents = 4;
    REFUSED(api->nav_crowd_create(me, hostile_foreign.nav_mesh, &d, &c));
    OK(api->nav_crowd_create(me, nav_mesh, &d, &crowd));
    REFUSED(api->nav_crowd_set_mesh(crowd, hostile_foreign.nav_mesh));
    REFUSED(api->nav_mesh_destroy(nav_mesh)); /* walked on */
    LIES(walker, api->nav_crowd_add(crowd, &walker, v, &a));
    POISON(walker, 4, 5, api->nav_crowd_add(crowd, &walker, v, &a));
    POISON(walker, offsetof(FoundryNavAgentDesc, target_extent), 3, api->nav_crowd_add(crowd, &walker, v, &a));
    POISON(v, 0, 3, api->nav_crowd_add(crowd, &walker, v, &a));
    walker.filter.areas = costs;
    walker.filter.area_count = UINT32_MAX;
    LIMIT(api->nav_crowd_add(crowd, &walker, v, &a));
    walker.filter.areas = 0;
    walker.filter.area_count = 0;
    OK(api->nav_crowd_add(crowd, &walker, v, &agent));
    STALE(api->nav_crowd_step(no_crowd, 0.1f));
    /* An agent means something only in its own crowd: this is one past the last here. */
    a.bits = agent.bits + 1u;
    STALE(api->nav_crowd_remove(crowd, a));
    a.bits = 0u;
    STALE(api->nav_crowd_wish(crowd, a, &wish));
    LIES(wish, api->nav_crowd_wish(crowd, agent, &wish));
    LIES(report, api->nav_crowd_report(crowd, &report));
    POISON(v, 0, 3, api->nav_crowd_set_target(crowd, agent, v));
    POISON(v, 0, 3, api->nav_crowd_place(crowd, agent, v));
    POISON(number, 0, 1, api->nav_crowd_set_speed(crowd, agent, number));
    POISON(number, 0, 1, api->nav_crowd_set_area_cost(crowd, agent, id("demo:a.mud"), number));
    POISON(number, 0, 1, api->nav_crowd_step(crowd, number));
    LIES(location, api->nav_locate(nav_mesh, v, way.extent, &location));
    POISON(v, 0, 3, api->nav_locate(nav_mesh, v, way.extent, &location));
    LIES(way, api->nav_path(nav_mesh, &way, &corner, 1, &path));
    LIES(path, api->nav_path(nav_mesh, &way, &corner, 1, &path));
    POISON(way, 4, 9, api->nav_path(nav_mesh, &way, &corner, 1, &path));
    /* More corners than exist are never written past what there are. */
    OK(api->nav_path(nav_mesh, &way, 0, 0, &path));
    OK(api->nav_crowd_step(crowd, 1.0f / 60.0f));
}

static void on_step(void *ctx, const FoundryStep *step)
{
    (void)ctx;
    (void)step;
    ++hostile_report.steps;
    if (hostile_report.steps == 1u) look_where_a_system_may_not();
    if (hostile_report.steps == 2u) attack_the_crowd();
}

/* == Attacks from a frame =============================================================== */

/* The world is not a frame's to change. */
static void change_the_world_from_a_frame(void)
{
    const FoundryMat4 here = identity();
    const FoundryPose3D there = pose_at(0, 0, 0);
    const FoundryVec3 v = { 0, 0, 0 };
    FoundryTransform place;
    FoundryBody3DDescEx solid = body_desc();
    FoundryCharacterConfigEx walker = character_config();
    FoundryCharacterMoveEx walked;
    FoundryBodyMove3D moved;
    FoundryNavCrowdDesc d = foundry_nav_crowd();
    FoundryNavAgentDesc one = foundry_nav_agent();
    FoundryAnimatorPlay play = foundry_animator_play();
    FoundryEntity e;
    FoundryBody3D b;
    FoundryCharacter c;
    FoundryNavMesh n;
    FoundryNavCrowd group;
    FoundryNavAgent a;
    FoundryParticleEmitter p;
    FoundryUiRect whole = { 0, 0, 10, 10 };
    memset(&place, 0, sizeof place);
    place.rotation.w = 1;
    place.scale = vec3(1, 1, 1);
    play.clip = STR("walk");
    SIZED(walked);
    SIZED(moved);
    REFUSED(api->world_create_entity(&e));
    REFUSED(api->world_destroy_entity(figure));
    REFUSED(api->world_transform_set(figure, &place));
    REFUSED(api->animator_add(figure, id("demo:set"), id("demo:machine")));
    REFUSED(api->animator_play(figure, &play));
    REFUSED(api->animator_set_speed(figure, 1));
    REFUSED(api->animator_seek(figure, 0));
    REFUSED(api->animator_param_set(figure, STR("speed"), 1));
    REFUSED(api->physics3d_body_create_ex(me, &solid, &b));
    REFUSED(api->physics3d_body_destroy(body));
    REFUSED(api->physics3d_body_set_pose(body, &there));
    REFUSED(api->physics3d_body_set_scale(body, vec3(1, 1, 1)));
    REFUSED(api->physics3d_body_set_push(body, 1));
    REFUSED(api->physics3d_body_move(body, &there, 0, 0, &moved));
    REFUSED(api->physics3d_character_create_ex(me, &walker, v, 0, &c));
    REFUSED(api->physics3d_character_move_ex(character, v, &walked));
    REFUSED(api->nav_mesh_build(me, id("demo:nav.yard"), 0, 0, 1, &n));
    REFUSED(api->nav_crowd_create(me, nav_mesh, &d, &group));
    REFUSED(api->nav_crowd_destroy(crowd));
    REFUSED(api->nav_crowd_set_mesh(crowd, nav_mesh));
    REFUSED(api->nav_crowd_add(crowd, &one, v, &a));
    REFUSED(api->nav_crowd_remove(crowd, agent));
    REFUSED(api->nav_crowd_set_target(crowd, agent, v));
    REFUSED(api->nav_crowd_place(crowd, agent, v));
    REFUSED(api->nav_crowd_step(crowd, 0.1f));
    REFUSED(api->particles_create(me, id("demo:fx.sparks"), &here, 0, &p));
    REFUSED(api->particles_destroy(emitter));
    REFUSED(api->particles_set_transform(emitter, &here));
    REFUSED(api->particles_play(emitter));
    REFUSED(api->particles_stop(emitter));
    REFUSED(api->particles_clear(emitter));
    /* Nor is the frame itself. */
    REFUSED(api->ui_begin(&whole));
    REFUSED(api->ui_end());
}

static void attack_the_panels(void)
{
    const FoundryUiRect bounds = { 10, 10, 200, 100 };
    const FoundryUiVec2 size = { 100, 100 };
    FoundryUiTextOptions options = foundry_ui_text();
    FoundryTextStyle style = foundry_text(id("demo:fonts.body"), 16);
    FoundryRenderTextOptions drawn;
    FoundryUiChange change;
    FoundryUiScreenReport report;
    FoundryStr names[2];
    FoundryStr bad;
    FoundryBool on = 9;
    uint8_t text[4] = { 'A', 0, 0, 0 };
    uint64_t length = 1;
    uint32_t selected = 0;
    float number = 0.5f;
    names[0] = STR("A");
    names[1] = STR("B");
    bad.ptr = (const uint8_t *)"\xFF\xFE";
    bad.len = 2;
    SIZED(change);
    SIZED(report);
    memset(&drawn, 0, sizeof drawn);
    drawn.scale = 1;

    REFUSED(api->ui_screen_begin(hostile_foreign.screen));
    REFUSED(api->ui_screen_text(hostile_foreign.screen, STR("title"), FOUNDRY_UI_EVERY_ITEM, STR("A")));
    REFUSED(api->ui_screen_run(hostile_foreign.screen));
    REFUSED(api->ui_screen_close(hostile_foreign.screen));
    REFUSED(api->ui_screen_run(screen)); /* never begun */
    REFUSED(api->ui_screen_clicked(screen, STR("more"), &on));
    OK(api->ui_screen_begin(screen));
    REFUSED(api->ui_screen_begin(screen));
    BAD(api->ui_screen_text(screen, STR("title"), FOUNDRY_UI_EVERY_ITEM, bad));
    POISON(number, 0, 1, api->ui_screen_value(screen, STR("bright"), FOUNDRY_UI_EVERY_ITEM, number));
    LIMIT(api->ui_screen_count(screen, STR("rows"), UINT32_MAX));
    BAD(api->ui_screen_choice(screen, STR("hue"), FOUNDRY_UI_EVERY_ITEM, names, 2, 2));
    LIMIT(api->ui_screen_choice(screen, STR("hue"), FOUNDRY_UI_EVERY_ITEM, names, UINT32_MAX, 0));
    LIMIT(api->ui_screen_field(screen, STR("who"), FOUNDRY_UI_EVERY_ITEM, STR("A"), UINT32_MAX));
    BAD(api->ui_screen_field(screen, STR("who"), FOUNDRY_UI_EVERY_ITEM, STR("AAA"), 1));
    REFUSED(api->ui_screen_changed(screen, STR("bright"), &change)); /* before it ran */
    OK(api->ui_screen_run(screen));
    REFUSED(api->ui_screen_text(screen, STR("title"), FOUNDRY_UI_EVERY_ITEM, STR("A"))); /* after */
    LIES(change, api->ui_screen_changed(screen, STR("bright"), &change));
    LIES(report, api->ui_screen_report(screen, &report));

    /* Ends what it did not begin, and begins what it cannot end. */
    REFUSED(api->ui_popup_end());
    REFUSED(api->ui_end_panel());
    OK(api->ui_begin_panel(widget("bad"), &bounds));
    REFUSED(api->ui_popup_end());
    LIES(options, api->ui_text_ex(STR("A"), &options));
    POISON(options, offsetof(FoundryUiTextOptions, width), 2, api->ui_text_ex(STR("A"), &options));
    BAD(api->ui_text_ex(bad, &options));
    POISON(number, 0, 1, api->ui_progress(number));
    LIMIT(api->ui_text_area(widget("area"), text, sizeof text, &length, UINT32_MAX, &on));
    BAD(api->ui_dropdown(widget("drop"), names, 0, &selected, &on));
    LIMIT(api->ui_dropdown(widget("drop"), names, UINT32_MAX, &selected, &on));
    BAD(api->ui_radio_group(widget("radio"), names, 2, 7, &selected, &on));
    BAD(api->ui_popup_begin(widget("pop"), &bounds, size, 9, &on));
    POISON(number, 0, 1, api->ui_animate(widget("move"), number, 1, 1, 0, &drawn.scale));
    POISON(number, 0, 1, api->ui_animate(widget("move"), 0, 1, number, 0, &drawn.scale));
    LIES(style, api->render_draw_face_text(&style, STR("A"), &drawn));
    POISON(style, offsetof(FoundryTextStyle, wrap_width), 1, api->render_draw_face_text(&style, STR("A"), &drawn));
    POISON(drawn, 0, 7, api->render_draw_face_text(&style, STR("A"), &drawn));
    OK(api->ui_end_panel());
    TRUTH(on == 9 && selected == 0u && length == 1u);
}

/* Every kind of thing a mod can leave open, all at once. */
static void leave_everything_open(void)
{
    const FoundryUiRect bounds = { 10, 10, 200, 100 };
    const FoundryUiVec2 size = { 100, 100 };
    const FoundryUiId modal = widget("everything");
    FoundryBool on = 0;
    OK(api->ui_push_id(widget("deep")));
    OK(api->ui_begin_panel(widget("open"), &bounds));
    OK(api->ui_begin_row(widget("row"), 20));
    OK(api->ui_begin_disabled());
    OK(api->ui_popup_open(modal));
    OK(api->ui_modal_begin(modal, size, &on));
    TRUTH(on == 1);
    OK(api->ui_screen_begin(screen));
}

static void on_frame(void *ctx, const FoundryFrame *frame)
{
    (void)ctx;
    ++hostile_report.frames;
    TRUTH(frame != 0 && frame->size == (uint32_t)sizeof *frame);
    {
        float gauge = 0;
        OK(api->ui_animate(widget("gauge"), 1, 1, 1, 0, &gauge)); /* the neighbour has one too */
        TRUTH(gauge == 1.0f);
    }
    if (seen_mesh.bits != 0u) {
        OK(api->nav_mesh_destroy(seen_mesh));
        seen_mesh.bits = 0u;
    }
    if (hostile_frame_mode == 1u) {
        change_the_world_from_a_frame();
        attack_the_panels();
    } else if (hostile_frame_mode == 2u) {
        leave_everything_open();
    }
}

/* == Asking for everything, and keeping it ============================================== */

/* Makes one more of it until told to stop, which it must be. */
#define FILL(call)                                                     \
    do {                                                               \
        FoundryResult last_ = FOUNDRY_OK;                              \
        int tries_;                                                    \
        for (tries_ = 0; tries_ < 4096 && last_ == FOUNDRY_OK; ++tries_) last_ = (call); \
        hostile_report.calls += (uint32_t)tries_;                      \
        ANSWERS(last_, FOUNDRY_ERR_LIMIT);                             \
    } while (0)

/* Called by the test, and nothing here is ever given back. */
static void take_everything(void)
{
    const FoundryMat4 here = identity();
    FoundryRuntimeMeshDesc shape = mesh_desc();
    FoundryRuntimeTextureDesc picture = texture_desc();
    FoundryRuntimeMaterialDesc paint = foundry_runtime_material();
    FoundryLight3DDesc lamp = light_desc();
    FoundryBody3DDescEx solid = body_desc();
    FoundryCharacterConfigEx walker = character_config();
    FoundryNavCrowdDesc d = foundry_nav_crowd();
    FoundryPlayDesc play = foundry_play(id("demo:sound.hum"));
    FoundryJobDesc work;
    FoundryModLimits limits;
    FoundryEntity e;
    FoundryInstance i;
    FoundryLight l;
    FoundryParticleEmitter p;
    FoundryBody3D b;
    FoundryCharacter c;
    FoundryRuntimeMesh m;
    FoundryRuntimeTexture t;
    FoundryRuntimeMaterial r;
    FoundryNavMesh n;
    FoundryNavCrowd group;
    FoundryVoice o;
    FoundryUiScreen s;
    FoundryJob job;
    const FoundryLimit *each;
    size_t k;
    SIZED(limits);
    SIZED(work);
    work.run = from_a_job;
    work.output_size = sizeof(uint32_t);
    work.after_ticks = 1000;
    play.looping = 1;
    d.max_agents = 1;
    if (hostile_granted != 0u) {
        lamp.casts_shadow = 1;
        FILL(api->render3d_light_create_ex(me, &lamp, &l));
        lamp.casts_shadow = 0;
    }
    FILL(api->render3d_light_create_ex(me, &lamp, &l));
    /* A follow each, until the animated ones run out, and then instances of any kind. */
    while (api->render3d_instance_create_ex(me, id("demo:hero"), &here, &i) == FOUNDRY_OK) {
        OK(api->world_create_entity(&e));
        OK(api->animator_add(e, id("demo:set"), id("demo:machine")));
        if (api->render3d_instance_follow(me, i, e) != FOUNDRY_OK) {
            LIMIT(api->render3d_instance_follow(me, i, e));
            break;
        }
    }
    FILL(api->render3d_instance_create_ex(me, id("demo:models.pair"), &here, &i));
    FILL(api->particles_create(me, id("demo:fx.sparks"), &here, 0, &p));
    FILL(api->physics3d_body_create_ex(me, &solid, &b));
    FILL(api->physics3d_character_create_ex(me, &walker, vec3(70, 0, 0), 0, &c));
    FILL(api->runtime_mesh_create(me, &shape, &m));
    FILL(api->runtime_texture_create(me, &picture, &t));
    FILL(api->runtime_material_create(me, &paint, &r));
    FILL(api->nav_mesh_build(me, id("demo:nav.yard"), 0, 0, 1000, &n));
    FILL(api->nav_crowd_create(me, nav_mesh, &d, &group));
    FILL(api->audio_play_ex(me, &play, &o));
    FILL(api->ui_screen_open(me, id("demo:layouts.panel"), &s));
    FILL(api->job_start(me, &work, &job));
    OK(api->mod_limits(me, &limits));
    each = (const FoundryLimit *)((const uint8_t *)&limits + 8);
    for (k = 0; k < (sizeof limits - 8u) / sizeof *each; ++k) {
        TRUTH(each[k].used <= each[k].limit);
    }
}

/* == What the test calls ================================================================ */

static FoundryJob asked;

/* 1 polls the job init started. 2 asks for everything. Each runs as the mod, between ticks. */
FOUNDRY_EXPORT void hostile_attack(uint32_t which)
{
    FoundryJobStatus status;
    if (which == 2u) {
        take_everything();
        return;
    }
    if (which == 3u) {
        /* Turned off for leaving things open. Leaving and coming back changes nothing. */
        FoundryFrameCallbackDesc turn;
        SIZED(turn);
        turn.run = on_frame;
        REFUSED(api->frame_callback_register(me, &turn));
        OK(api->frame_callback_unregister(me));
        REFUSED(api->frame_callback_register(me, &turn));
        return;
    }
    SIZED(status);
    OK(api->job_poll(asked, &status));
    TRUTH(status.state == FOUNDRY_WORK_SUCCEEDED && status.output_size == sizeof(uint32_t));
    hostile_report.jobs_answered = *(const uint32_t *)status.output;
    OK(api->job_release(asked));
}

static void begin(void)
{
    FoundryFrameCallbackDesc turn;
    FoundrySystemDesc system;
    FoundryJobDesc work;
    make_my_own();
    if (hostile_report.failed_line != 0u) return;
    use_what_is_not_mine();
    lie_about_sizes();
    send_poison();
    ask_for_too_much();
    use_what_is_gone();
    take_every_hold();
    SIZED(work);
    work.run = from_a_job;
    work.after_ticks = 1;
    work.output_size = sizeof(uint32_t);
    OK(api->job_start(me, &work, &asked));
    SIZED(turn);
    turn.run = on_frame;
    REFUSED(api->frame_callback_register(hostile_foreign.mod, &turn));
    OK(api->frame_callback_register(me, &turn));
    memset(&system, 0, sizeof system);
    system.id = id("hostile:system");
    system.name = STR("hostile:system");
    system.update = on_step;
    OK(api->world_register_system(me, &system));
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    api = (const FoundryApi_v10 *)get_api(10);
    if (api == 0) return FOUNDRY_ERR_UNSUPPORTED;
    me = self;
    begin();
    /* A mod that says no after taking all of that leaves nothing behind either. */
    return hostile_refuses_init != 0u ? FOUNDRY_ERR_REFUSED : FOUNDRY_OK;
}

/* No foundry_mod_shutdown: what it took is the host's to take back. */
