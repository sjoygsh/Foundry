# Figures that find their way and walk

**Status:** works as of M48 Step 13, through `FoundryApi_v10`. A native mod can build a navigation mesh from content,
walk a crowd along it, play a game's or its own animations on an entity, and draw the figure with its feet on the
ground.

Read [`native-mods.md`](native-mods.md), [`3d.md`](3d.md) and [`policy.md`](policy.md) first, and
[`content-mods.md`](content-mods.md) §9 and §10 for the records. The header is the contract; the design is
[`design/public-api-v10.md`](../design/public-api-v10.md) §7 and §8.

**Which hosts:** navigation needs a host that lends its tasks and assets, and animation one that lends its rigs. The 3D
sandbox does both. Without rigs `animator_add` answers `FOUNDRY_ERR_UNAVAILABLE`, and this mod walks its agent, says so
and draws nobody.

## What you build

One package, `stroller`: somebody who walks between two corners of the sandbox's room, forever.

```
stroller/
  package/
    mod.fdt
    stroller.fdt
  stroller.c
  install/               # written by the commands below
```

`package/mod.fdt`:

```fdt
foundry:mod stroller:content {
    name     "Stroller"
    version  1
    license  "MIT"
    summary  "Somebody who walks from one corner of the room to another."
    requires [ { id sandbox3d:content } ]
    native   "stroller"
    abi      { min 10 max 10 }
}
```

`package/stroller.fdt`:

```fdt
# The figure and its clips are the sandbox's. What decides between them is this: how fast it goes.
foundry:animation_machine stroller:machine {
    params [ { name "speed" } ]
    layers [ { name "body" entry "move" states [ { name "move" clip "move" } ] } ]
    axes [ { blend "move" x "speed" } ]
}
```

`stroller.c`:

```c
#include <foundry.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static const FoundryApi_v10 *api;
static FoundryMod self_mod;
static FoundryNavMesh ground;
static FoundryNavCrowd crowd;
static FoundryNavAgent walker;
static FoundryEntity figure;
static FoundryInstance drawn;
static FoundryBool animated;
static uint32_t laps, steps_taken;

static const FoundryVec3 corners[2] = {{-2.3f, 0.0f, 2.2f}, {2.3f, 0.0f, 2.2f}};

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundryStr str(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = strlen(s);
    return out;
}
static void say(const char *text) { (void)api->log_write(self_mod, FOUNDRY_LOG_INFO, str(text)); }

static FoundryTransform standing(FoundryVec3 at, float yaw)
{
    FoundryTransform t;
    memset(&t, 0, sizeof t);
    t.translation = at;
    t.rotation.y = sinf(yaw * 0.5f);
    t.rotation.w = cosf(yaw * 0.5f);
    t.scale.x = t.scale.y = t.scale.z = 1.0f;
    return t;
}

static FoundryResult dress(void);

/* The mesh is ready on the tick it was asked for: put somebody on it. */
static FoundryResult set_out(void)
{
    FoundryNavMeshState state;
    FoundryNavCrowdDesc many = foundry_nav_crowd();
    FoundryNavAgentDesc one = foundry_nav_agent();
    FoundryResult result;
    memset(&state, 0, sizeof state);
    state.size = (uint32_t)sizeof state;
    result = api->nav_mesh_state(ground, &state);
    if (result != FOUNDRY_OK || state.state == FOUNDRY_WORK_PENDING) return result;
    if (state.state == FOUNDRY_WORK_FAILED) return state.result;
    many.max_agents = 1; /* counts against the agent limit whole */
    result = api->nav_crowd_create(self_mod, ground, &many, &crowd);
    if (result != FOUNDRY_OK) return result;
    one.speed = 1.0f;
    result = api->nav_crowd_add(crowd, &one, corners[0], &walker);
    if (result != FOUNDRY_OK) return result;
    result = api->nav_crowd_set_target(crowd, walker, corners[1]);
    if (result != FOUNDRY_OK) return result;
    /* Now, and not in foundry_mod_init: component types have to be registered before a world has
     * its first entity, and the next mod to load may have some. */
    result = dress();
    animated = result == FOUNDRY_OK;
    if (!animated) say(result == FOUNDRY_ERR_UNAVAILABLE ? "stroller: this host lends no animation; walking unseen" : "stroller: the figure was refused; walking unseen");
    return FOUNDRY_OK;
}

/* Bends the legs to the floor under them: the mod looks, and the host bends. */
static void plant_feet(void)
{
    FoundryFootProbe probes[FOUNDRY_ANIMATOR_MAX_LEGS];
    FoundryFootGround found[FOUNDRY_ANIMATOR_MAX_LEGS];
    FoundryFilter3D filter;
    FoundryHit3DEx hit;
    uint32_t count = 0, i;
    if (api->render3d_instance_foot_probes(drawn, probes, FOUNDRY_ANIMATOR_MAX_LEGS, &count) != FOUNDRY_OK) return;
    memset(&filter, 0, sizeof filter);
    filter.mask = 1u;
    memset(found, 0, sizeof found);
    for (i = 0; i < count; ++i) {
        FoundryBool any = FOUNDRY_FALSE;
        memset(&hit, 0, sizeof hit);
        hit.size = (uint32_t)sizeof hit;
        if (api->physics3d_raycast_ex(probes[i].origin, probes[i].direction, probes[i].distance, &filter, &hit, &any) != FOUNDRY_OK) return;
        found[i].hit = any;
        found[i].point = hit.point;
        found[i].normal = hit.surface_normal;
    }
    (void)api->render3d_instance_feet(drawn, found, count, FOUNDRY_FALSE);
}

static void stroll(void *ctx, const FoundryStep *step)
{
    FoundryNavWish wish;
    FoundryTransform place;
    FoundryContentId events[8];
    uint32_t fired = 0;
    float speed;
    char line[96];

    (void)ctx;
    if (crowd.bits == 0) {
        if (ground.bits == 0) return;
        if (set_out() != FOUNDRY_OK) {
            say("stroller: found no way to walk");
            ground.bits = 0;
        }
        return;
    }
    if (api->nav_crowd_step(crowd, (float)step->delta_ns * 1.0e-9f) != FOUNDRY_OK) return;
    memset(&wish, 0, sizeof wish);
    wish.size = (uint32_t)sizeof wish;
    if (api->nav_crowd_wish(crowd, walker, &wish) != FOUNDRY_OK) return;
    if (wish.state == FOUNDRY_NAV_AGENT_ARRIVED) {
        ++laps;
        (void)api->nav_crowd_set_target(crowd, walker, corners[(laps + 1u) % 2u]);
        (void)snprintf(line, sizeof line, "stroller: crossing %u, %u footfalls", laps, steps_taken);
        say(line);
    }
    if (!animated) return;

    /* It has no body of its own, so it stands where the step put it. */
    speed = sqrtf(wish.velocity.x * wish.velocity.x + wish.velocity.z * wish.velocity.z);
    if (api->world_transform_get(figure, &place) != FOUNDRY_OK) return;
    if (speed > 0.05f) place = standing(wish.position, atan2f(-wish.velocity.x, -wish.velocity.z));
    else place.translation = wish.position;
    (void)api->world_transform_set(figure, &place);
    (void)api->animator_param_set(figure, str("speed"), speed); /* the next tick sees it */
    if (api->animator_events(figure, events, 8, &fired) == FOUNDRY_OK) steps_taken += fired;
    plant_feet();
}

/* An entity with an animator, and an instance that follows it. */
static FoundryResult dress(void)
{
    const FoundryTransform start = standing(corners[0], 0.0f);
    FoundryMat4 still;
    FoundryResult result = api->world_create_entity(&figure);
    if (result == FOUNDRY_OK) result = api->world_transform_set(figure, &start);
    if (result == FOUNDRY_OK) result = api->animator_add(figure, id("sandbox3d:walker.set"), id("stroller:machine"));
    memset(&still, 0, sizeof still);
    still.elements[0] = still.elements[5] = still.elements[10] = still.elements[15] = 1.0f;
    if (result == FOUNDRY_OK) result = api->render3d_instance_create_ex(self_mod, id("sandbox3d:models.walker"), &still, &drawn);
    if (result == FOUNDRY_OK) result = api->render3d_instance_follow(self_mod, drawn, figure);
    if (result != FOUNDRY_OK && figure.bits) (void)api->world_destroy_entity(figure);
    return result;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundrySystemDesc system;
    FoundryResult result;

    self_mod = self;
    laps = steps_taken = 0;
    animated = FOUNDRY_FALSE;
    api = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;

    /* Built on another thread, and there on the 60th tick from now on every machine. */
    result = api->nav_mesh_build(self, id("sandbox3d:nav.walker"), NULL, 0, 60, &ground);
    if (result != FOUNDRY_OK) return result;

    memset(&system, 0, sizeof system);
    system.name = str("stroller:systems.stroll");
    system.id = id("stroller:systems.stroll");
    system.update = stroll;
    return api->world_register_system(self, &system);
}

FOUNDRY_EXPORT void foundry_mod_shutdown(FoundryMod self)
{
    (void)self;
    /* The instance, crowd and mesh go with the mod. An entity is the world's, and would stay. */
    if (animated) (void)api->world_destroy_entity(figure);
}
```

Compile the package and the library as [`3d.md`](3d.md) §1 and §2 do, with `stroller` for `beacon`, and run it as its
§3 does. `<math.h>` needs `-lm` on Linux.

## Finding a way

**A mesh is built from a recipe.** `foundry:nav_mesh` names collision, the size of whoever walks and the areas and
links. `nav_mesh_build` reads the content as it is now, with up to 256 boxes of your own beside it. When a box moves,
build another mesh and give it to the crowd with `nav_crowd_set_mesh`.

**`after_ticks` matters** ([`policy.md`](policy.md), Jobs). A crowd walks only on a mesh built with 1 or more. With 0
you can look at the mesh and ask it for paths from a frame callback, and no system may use it, not even to destroy it.

**An agent wishes, and you move it.** Each tick: `nav_crowd_step`, then `nav_crowd_wish` for each agent.

* With no body, as here, it stands at `wish.position`.
* With a body, move that by `wish.displacement` with `physics3d_character_move_ex`, then say where its feet ended up
  with `nav_crowd_place`. Otherwise the agent walks on without it.
* While `on_link` is set it is in the air over a jump, a drop or a ladder. Put the body at `wish.position` and do not
  sweep it.
* An agent with no target stands still and the others walk around it. Add the player like that.

`nav_path` answers the corners of one path with no crowd. A path that cannot get there is `FOUNDRY_OK` with `complete`
0, and ends as near as it could.

A crowd is yours alone. Your agents do not see the game's, nor the game's yours.

## Playing animations

**The animator is the world's, and the instance is yours.** `animator_add` gives an entity a `foundry:animator`, which
the world saves and plays before your systems run. The instance draws it and is never saved. The entity needs a
transform, since that is where the figure stands.

* **With a machine,** as here, set its parameters with `animator_param_set` and let it choose. `animator_play`,
  `_set_speed` and `_seek` are then refused.
* **With no machine** (a zeroed ID), play clips yourself: `foundry_animator_play()`, a clip's name, a fade.
* **`animator_events`** answers what the clips fired on this tick. Read it each tick, since the next one replaces it.
* **`animator_root_motion`** answers how far the clips themselves moved. It is a wish as well: carry it out or do not.

**Feet and gaze change only the picture.** `render3d_instance_foot_probes` says where to look, you look with your own
rays, and `render3d_instance_feet` bends the legs. `render3d_instance_aim` turns a chain, such as a head, toward a
point. No system can read what they did.

**Hands are content for now, and not a call.** A set can name a figure's arms (below), and a game holds things with them.
No table version has a call for it yet, so a mod can give its own figure arms but cannot tell them what to hold. M115 adds
that, or an earlier milestone that adds a table version.

**After a load** the world holds the save's entities, and a saved animator plays on by itself. Keep your entity's handle
in your package's own storage ([`design/saves.md`](../design/saves.md) §7): a save keeps handles exactly, so it names your
entity again. Then call `render3d_instance_follow` with it. Meshes and crowds are never saved, so build them again. This
example keeps nothing, and is for a game that is not loaded.

## A figure's arms

Version 4 of `foundry:animation_set` names the arms a game may hold things with: a rung, a ledge, a rope, a handle. A set
written before it means what it did, and a figure with no arms is still a figure. A figure whose fingers run along each
wrist's −Y, as the sandbox's walker's do when its arms hang, would say:

```
arms [
    { name "left" shoulder "shoulder.L" elbow "elbow.L" wrist "wrist.L" grip { x 0 y -0.08 z -0.02 } fingers { x 0 y -1 z 0 } }
    { name "right" shoulder "shoulder.R" elbow "elbow.R" wrist "wrist.R" grip { x 0 y -0.08 z -0.02 } fingers { x 0 y -1 z 0 } }
]
```

* **The joints** are a shoulder, an elbow whose parents lead up to the shoulder, and a wrist whose parent is the elbow.
* **`grip`** is where the palm is from the wrist, in the wrist joint's own frame. The palm is what lands on the point.
* **`fingers` and `palm`** are the way the fingers point and the way the palm faces, in the same frame: `{ x 0 y 1 z 0 }`
  and `{ x 0 y 0 z -1 }` unless given. They matter only when a game turns the hand. They must be two different
  directions, and `palm` wins where they are not at a right angle.
* A set has at most four arms.

`fpack` refuses an arm named twice, a fifth arm, and a `palm` or `fingers` that is zero or the same way as the other. A joint
the skeleton lacks, or three that are not a chain, is named when the figure's rig is built.

**The clip does most of the work.** The arms correct centimetres: author a climb whose hands come near the rungs, with the
elbows bent the way you want them, because the correction keeps that bend. A hand fades on and off its point over 0.2 s,
moves to a new one at up to 4 m/s, and lets go of a point the arm cannot reach. Like feet and gaze, it changes only the
picture.

## The same in Lua

Read [`script-mods.md`](script-mods.md) first. The content does not change:

```sh
cp -R package lua
```

`lua/mod.fdt`:

```fdt
foundry:mod stroller:content {
    name     "Stroller"
    version  1
    license  "MIT"
    summary  "Somebody who walks from one corner of the room to another."
    requires [ { id sandbox3d:content } ]
    abi      { min 10 max 10 }
    script   { entry stroller:scripts.main  binding 3 }
}
```

`lua/scripts/main.lua`:

```lua
local corners = { { x = -2.3, y = 0, z = 2.2 }, { x = 2.3, y = 0, z = 2.2 } }
local function say(text) foundry.log_write("info", "stroller: " .. text) end

-- An entity with an animator. A save keeps both, so this happens once and never again.
local function somebody()
    local figure = foundry.world_create_entity()
    foundry.world_transform_set(figure, { translation = corners[1] })
    local ok, why = foundry.animator_add(figure, "sandbox3d:walker.set", "stroller:machine")
    if ok then return figure end
    say("no animation here (" .. why .. "); walking unseen")
    foundry.world_destroy_entity(figure)
end

-- On the mesh, from wherever the figure stands.
local function set_out(state, own)
    local built = foundry.nav_mesh_state(own.ground)
    if built.state == "pending" then return end
    if built.state == "failed" then
        say("found no way to walk: " .. built.result)
        own.ground = nil
        return
    end
    local at = state.figure and foundry.world_transform_get(state.figure).translation or corners[1]
    own.crowd = assert(foundry.nav_crowd_create(own.ground, { max_agents = 1 }))
    own.walker = assert(foundry.nav_crowd_add(own.crowd, { speed = 1 }, at))
    foundry.nav_crowd_set_target(own.crowd, own.walker, corners[state.toward])
end

-- Bends the legs to the floor under them: the script looks, and the host bends.
local function plant_feet(drawn)
    local grounds = {}
    for i, probe in ipairs(foundry.render3d_instance_foot_probes(drawn) or {}) do
        local hit = foundry.physics3d_raycast_ex(probe.origin, probe.direction, probe.distance, { mask = 1 })
        grounds[i] = hit and { hit = true, point = hit.point, normal = hit.surface_normal } or {}
    end
    if #grounds > 0 then foundry.render3d_instance_feet(drawn, grounds, false) end
end

return {
    state_version = 1,
    init = function() return { toward = 2, laps = 0, footfalls = 0 } end,

    setup = function(state, own)
        own.ground = foundry.nav_mesh_build("sandbox3d:nav.walker", {}, 60)
        if not state.figure then state.figure = somebody() end
        if state.figure then
            own.drawn = assert(foundry.render3d_instance_create_ex("sandbox3d:models.walker", {}))
            foundry.render3d_instance_follow(own.drawn, state.figure)
        end
    end,

    update = function(state, step, own)
        if not own.crowd then
            if own.ground then set_out(state, own) end
            return
        end
        foundry.nav_crowd_step(own.crowd, step.delta_ns / 1000000000)
        local wish = foundry.nav_crowd_wish(own.crowd, own.walker)
        if wish.state == "arrived" then
            state.laps, state.toward = state.laps + 1, 3 - state.toward
            foundry.nav_crowd_set_target(own.crowd, own.walker, corners[state.toward])
            say("crossing " .. state.laps .. ", " .. state.footfalls .. " footfalls")
        end
        if not state.figure then return end

        local v = wish.velocity
        local speed = math.sqrt(v.x * v.x + v.z * v.z)
        local place = foundry.world_transform_get(state.figure)
        place.translation = wish.position
        if speed > 0.05 then
            local yaw = math.atan(-v.x, -v.z)
            place.rotation = { x = 0, y = math.sin(yaw / 2), z = 0, w = math.cos(yaw / 2) }
        end
        foundry.world_transform_set(state.figure, place)
        foundry.animator_param_set(state.figure, "speed", speed)
        state.footfalls = state.footfalls + #foundry.animator_events(state.figure)
        plant_feet(own.drawn)
    end,
}
```

**What is saved and what is not** is the thing to see here. The figure is an entity with a component, so it is in
`state` and in the save. The mesh, the crowd and the picture are not, so `setup` makes them again, and the walk goes on
from where the figure stands. Ask before adding an animator to an entity that may have been loaded:
`foundry.animator_state(figure, 0)` is `nil` when there is none.

## Verification record

On 2026-12-23 `scripts/m48/guides.py` wrote this page's files out, compiled the package with the installed `fpack`, and
compiled `stroller.c` against the installed header as C99 and as C++17 for macOS, Windows and Linux.

The macOS library then ran in the 3D sandbox, in a window on macOS/Metal: the figure crossed the room twice in 700
frames, with 17 footfalls. On a host that lent no rigs it said so, and walked its agent unseen.

On 2026-12-24 `scripts/m49/guides.py` compiled the Lua `stroller` and ran it in the engine's own test host, granted everything and then
nothing, reloaded, saved and loaded each time. It crossed the room and counted 8 footfalls. It also ran headless in the 3D sandbox that day, and crossed the room twice in 700 frames with 17 footfalls, as the C one did.
