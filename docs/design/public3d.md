# Design: M25 — Public 3D: `FoundryApi_v6`, a 3D content mod and a native one

**Status:** Complete 2026-10-02, tag `m25`. Accepted 2026-10-01, when the owner requested Step 1. `FoundryApi_v6` is frozen.
**Date:** 2026-10-01
**Baseline:** `211901d`, tag `m24`. M0–M24 are complete.
**Decisions:**
- ADR-0004 (one versioned C ABI), ADR-0026 (`abi` is a peer of `debug`; the host supplies its
  subsystems), ADR-0027 (a mod is a content package), ADR-0031 and ADR-0040 (native consent is
  the host's), ADR-0048 (3D conventions), ADR-0050 (the engine-declared hierarchy), ADR-0051
  (collision without dynamics), ADR-0053 (assets are not the renderer) and ADR-0058 (animation
  is the caller's) constrain it.
- [ADR-0059](../adr/0059-public-3d-retained-instances-owned-bodies.md), accepted: v6 publishes
  3D by content ID through **retained, mod-owned instances and lights** that the host submits
  in its own frame, the engine-declared transforms, and **mod-owned** `physics3d` bodies and
  characters beside world queries. It publishes no camera write, no animation, no runtime mesh
  or material creation and no shader.

`3d.md` §9 names what `FoundryApi_v6` covers, and §10's M25 row is the contract. M25 spans
`render3d`, `abi`, the C header, `sandbox3d` and the modding guide, so it writes its own
document, as M16 did for v5.

## 1. Purpose and boundary

`3d.md` §10's row, quoted:
- **Milestone:** `FoundryApi_v6`, and a 3D content mod and a native one.
- **Runnable result:** a mod that adds a 3D object and a material.
- **Exit condition:** an external C99 consumer uses v6 alone, and the table survives hostile
  input.
- **Regression coverage:** ABI conformance; hostile-input tests; the external consumer.

`3d.md` §9 lists v6's reach: "meshes, models and materials by content ID; instances; the
transform components; cameras; lights; and `physics3d` queries and the character". It is
published only after the Zig APIs have held for a milestone, which M24 satisfied for everything
here except animation.

**In M25:**
- `FoundryApi_v6`: v5's 233 calls unchanged, then 28 additive calls (§5–§8), with their types in
  `foundry.h` and Zig, proven to agree on every target;
- a retained instance set in `render3d` that the table fills and the host submits (§4);
- `sandbox3d` hosting two mods: a **content mod** that adds a model, its material and its
  collision with no code, and a **native C mod** that adds a model and a material through v6,
  moves it, lights it and makes it solid (§10);
- a hostile native mod, a seeded argument sweep over every v6 call, and an external C99 client
  that calls every v6 entry point (§12);
- `docs/modding/3d.md`, written from an out-of-repository consumer built against the installed
  header (§11).

**Not in M25** (each has its trigger in §14):
- animation through the ABI: poses, clips, skinned instances;
- a camera a mod writes;
- meshes, materials or textures a mod creates at runtime, and any shader or shading model;
- hull and mesh collision shapes from a mod, contacts, and a mod moving another mod's or the
  host's bodies;
- 3D in the Lua script host;
- an engine-declared "this entity draws this model" component;
- any change to v1–v5. They are frozen and stay byte-identical.

## 2. What exists

Read from the code at `211901d`:
- **`abi`** (`engine/src/abi/`) publishes `FoundryApi_v1` to `_v5`, 233 calls, each version the
  previous one's fields followed by a tail (`api.zig`'s `extendV4`). `foundry.h` is the
  specification; `agreement.zig`/`agreement.c` check every field's offset; `sweep.zig` walks
  the newest table's fields with `inline for`, so a call without a refusal path fails a test.
  `native_loader.zig` offers the versions in `offered_api_versions`. `abi`'s build grant has
  `scene` and `physics2d` but **not `render3d`, `physics3d` or `anim`**.
- **The host** (`host.zig`) holds optional subsystem pointers and the few fixed rings the
  boundary needs (texture slots, theme slots, nested views, authoring nodes). A callback a mod
  supplies is a system (per tick), an asset loader or a content-reload note (`public-abi.md`
  §8). **There is no per-frame callback.** v1's `render_draw_sprite` is legal only while the
  host's renderer is recording, which no mod callback is guaranteed to be inside.
- **`render3d`** draws immediately: `Renderer.begin`, `addLight`, `drawMesh`, then
  `Content.drawModel(ModelDraw{ model, world, overrides, skin })` with models and materials by
  handle, acquired by content ID (`content.zig`). A skinned model drawn without a palette is
  refused (`MissingSkin`). `Light` is a kind, colour, intensity, range, cones, a shadow flag and
  a world matrix; at most 16 a frame.
- **`scene.hierarchy`** has `worldTransform`, `parentOf`, `setParent`, `setParentKeepWorld` and
  their named refusals; `foundry:world_transform` has no serializer, so v1's generic read cannot
  see it (`hierarchy.md` §3.5).
- **`physics3d`** has spheres, capsules, boxes, hulls and meshes, static and kinematic bodies with
  a `u64` user value, `raycast`, `shapeCast`, `overlap`, `contacts`, and characters
  (`character.add`, `move`, `setFeet`, `remove`). `collision3d.md` §12 drew it for this table:
  generational handles, caller buffers with totals, named refusals, no callbacks.
- **`sandbox3d`** discovers packages from the install and the player's mods
  (`FOUNDRY_SANDBOX3D_PACKAGES`), owns a hierarchy world (the orrery), a collision world
  (`walk.zig`) and a `render3d.Content`, and loads **no native code**. No sample does: the
  room's mod screen manages profiles but "the room loads none". The native loader runs only in
  `engine/tests/`, against fixtures in `engine/tests/fixtures/*.c`.
- **External consumers** exist for v4 (`author_client.c`) and v5 (`net_client.c`), compiled by
  AGENTS.md's header matrix as C99 and C++17 for three targets.

## 3. The shape of v6, and why it is retained

The deciding problem is **when a mod's code runs**. A mod runs in `foundry_mod_init`, in its
systems at the fixed tick, and in loader and reload callbacks. None of those is inside the
host's frame, and the host's frame is the only place `render3d` accepts a draw. v1's 2D drawing
works only for a host that happens to update its world while recording, and no sample does.

There are two ways to give a mod a 3D object:
- **Immediate:** a per-frame draw callback, during which the mod calls `draw_model`. That is a
  new callback kind on the host's render path, running untrusted code between `begin` and
  `prepare`, with reentrancy rules for every other call made inside it.
- **Retained:** the mod creates an instance (a model by content ID, a world matrix, optional
  material overrides) from wherever its code runs, changes it from its systems, and destroys
  it. The host submits every live instance in its own frame, at a point it chooses.

**v6 is retained** (ADR-0059). It needs no new callback, so no untrusted code runs on the render
path and §8's reentrancy rules are unchanged. It is deterministic by construction: a system
writes an instance's pose at a tick, and every frame draws the last written pose, in a
documented order. It is cheap to validate, because every value is checked once at the call
that sets it rather than at every frame. And it is what `3d.md` §9 means by "instances". Lights
are retained the same way, for the same reason.

What stays immediate is the Zig API. `render3d` keeps submission per frame; the retained set
(§4) is a small mechanism above it, which a game may use or ignore.

**Ownership is per mod.** Every create call takes the caller's `FoundryMod self`, and a handle
remembers it. A mod may change or destroy only what it created; any other live handle answers
`FOUNDRY_ERR_REFUSED`. In 2D, `physics_destroy_body` accepts any body. 3D does not repeat that:
a query returns other bodies' handles, and a hostile mod must not be able to delete the player's
character with one (§8).

**Identity crosses as content IDs**, never as asset or `render3d` handles: a model, a material
and a collision mesh are named by `FoundryContentId`, and the boundary acquires them. A mod
cannot hold a payload pointer, and an override by another package reaches every mod's instance
at the next reload, exactly as it reaches the host's own draws.

## 4. `render3d`: the retained instance set

**A new file, `render3d/instances.zig`, `render3d.Instances`.** A fixed-capacity set of
instances and lights with generational handles, each carrying an opaque `owner: u64` that
`render3d` stores and never interprets, as `physics3d` stores `user`.

- **An instance** holds a `ModelHandle` acquired through `Content`, a world `Mat4`, up to
  `max_overrides` (8) slot overrides with their acquired `MaterialHandle`s, and a visibility
  flag. Creating one acquires the model; destroying it releases the model and its materials.
- **A light** holds a `Light` value.
- **`submit(content, renderer)`** draws every visible instance through `Content.drawModel` and
  adds every light through `addLight`, in **ascending slot index**. The host calls it once in its
  frame, after its own lights and draws, so that the host's lights are never the ones a full
  frame drops. A light that does not fit (`max_lights` is 16 in all) is counted in
  `Stats.instance_lights_dropped` rather than failing the frame; an instance whose draw is refused
  (a model reloaded into something undrawable) is counted in `instances_refused` and the frame
  goes on.
- **Capacity** comes from `Instances.Limits`: 1,024 instances and 8 lights by default. Bounds are
  refusals with names (`TooManyInstances`, `TooManyLights`), never growth.
- **Refusals at the call that sets a value:** a world matrix that is not finite or not affine
  (`InvalidTransform`), a model that is not a `foundry:model` (`NotAModel`), a model with a
  skeleton (`Unsupported`: drawing it needs a palette the ABI does not carry, §14), a slot the
  model lacks, more than one override per slot, and a light `lighting.valid` refuses.
- **Content reload:** `Content.contentChanged` already keeps model handles valid across reload.
  The set therefore needs no hook of its own. A model reloaded into a skinned one is refused at
  `submit` and counted, never drawn with a missing palette.

**Why `render3d` and not `abi`.** The set is engine state with a renderer's semantics — budgets,
order, reload — and `abi` holds no engine state (ADR-0026). The boundary only translates a call
into one `Instances` method and checks `owner` against the caller.

**What it is not.** It is not an entity, a component or a scene graph. A mod that wants an
instance to follow an entity reads the entity's world transform (§6) in its system and writes it
to the instance. An engine "draw this model" component is deferred (§14).

## 5. v6's `render3d` calls (9)

All take and return plain values. `FoundryMat4` is sixteen `float`s, column-major, column
vectors (ADR-0048), and `FoundryLight3D` places a light by a position and a unit rotation whose
−Z is its direction, which is the light's own frame and avoids a scale a light cannot have.

| Call | Does |
| --- | --- |
| `render3d_instance_create(self, model, const FoundryMat4 *world, FoundryInstance *out)` | Acquire `model` by content ID and draw it at `world` until destroyed |
| `render3d_instance_destroy(instance)` | Release it |
| `render3d_instance_set_world(instance, const FoundryMat4 *world)` | Move it |
| `render3d_instance_set_material(instance, slot, material)` | Override one slot by content ID; `FOUNDRY_ID_NONE` clears it |
| `render3d_instance_set_visible(instance, visible)` | Hide it without releasing it |
| `render3d_light_create(self, const FoundryLight3D *light, FoundryLight *out)` | Add a light to every frame until destroyed |
| `render3d_light_set(light, const FoundryLight3D *value)` | Change it |
| `render3d_light_destroy(light)` | Remove it |
| `render3d_camera_get(FoundryCamera3D *out)` | The camera the host drew its last frame with: position, rotation, vertical field of view, near, far, and the target's pixel size |

`render3d_stats(FoundryRender3dStats *out)` is not added: the overlay reads `render3d`'s
`Stats` through `debug`, and a mod's use of it has no consumer yet.

**Why no camera write.** 2D publishes `render_camera_set`. In 3D the camera belongs to the
host's player or tool, and two writers would fight every frame. Reading is enough to place a
label over an object or to face the viewer. A mod-owned camera (a spectator, a cutscene) is a
grant the host would have to hand out explicitly, and waits for a mod that needs one (§14).

**Why not runtime meshes and materials.** A native mod ships a content package (ADR-0027), so its
geometry and materials are records and assets in that package, compiled by the same compiler and
overridable by the next mod. A mod generating geometry at runtime would need mesh upload through
the table and lifetime rules for GPU resources; that waits for a mod that needs procedural
geometry (§14).

## 6. v6's transform calls (5)

`hierarchy.md` §3.5 promised the names in v6. The world is the one the host lends (`world`, as
v1's scene calls use), and a world whose host did not enable the hierarchy answers
`FOUNDRY_ERR_UNAVAILABLE`.

| Call | Does |
| --- | --- |
| `world_transform_get(entity, FoundryTransform *out)` | The local `foundry:transform` |
| `world_transform_set(entity, const FoundryTransform *value)` | Add or replace it, validated as `scene` validates a transform |
| `world_parent_get(entity, FoundryEntity *out)` | The parent, or the null entity for a root |
| `world_parent_set(entity, parent, mode)` | Re-parent, `mode` 0 keeping the local pose and 1 keeping the world pose (`hierarchy.md` §5); the null entity detaches |
| `world_world_transform(entity, FoundryMat4 *out)` | The world matrix the last propagation left |

`FoundryTransform` is a translation, a unit rotation `(x, y, z, w)` and a scale, 40 bytes, the
same layout as `scene.hierarchy.Transform`. **The refusals map to the boundary's codes:** a
cycle and an unrepresentable keep-world pose are `FOUNDRY_ERR_REFUSED`, a chain past the depth
limit is `FOUNDRY_ERR_LIMIT`, a dead entity is `FOUNDRY_ERR_INVALID_HANDLE`, and an invalid
transform is `FOUNDRY_ERR_INVALID_ARGUMENT`. Nothing is written on any refusal, which is
`hierarchy.md`'s rule, now said at the boundary. Ownership does not apply: entities are the
world's, as in v1, and a mod writing a transform is what v1's `world_add_component` already
permits by schema.

## 7. v6's world queries (3)

The world is the collision world the host lends with its allocator, as `physics2d` is lent.

| Call | Does |
| --- | --- |
| `physics3d_raycast(origin, direction, max_distance, const FoundryFilter3D *filter, FoundryRayHit3D *out, FoundryBool *hit)` | The nearest hit along a unit direction |
| `physics3d_shape_cast(const FoundryShape3D *shape, const FoundryPose3D *pose, displacement, filter, FoundryHit3D *out, FoundryBool *hit)` | The earliest hit of a moving sphere, capsule or box |
| `physics3d_overlap(shape, pose, filter, FoundryOverlap3D *out, capacity, count, total)` | Everything overlapping, in handle order, with the total so a short buffer knows it truncated |

"No hit" is `FOUNDRY_OK` with `*hit` false, not `FOUNDRY_END`, which means a walk has finished.
Capacity is bounded by `physics3d_max_hits` (4,096), as in 2D. A filter's `ignore` may name any
body: ignoring is not mutation. `contacts` is not published; depenetration is the character's
business and nothing outside it has asked (§14).

## 8. v6's bodies and characters (11)

| Call | Does |
| --- | --- |
| `physics3d_body_create(self, const FoundryBody3DDesc *desc, FoundryBody3D *out)` | A static or kinematic sphere, capsule or box, with a layer, a mask and a `u64` user value |
| `physics3d_body_destroy(body)` | |
| `physics3d_body_set_pose(body, const FoundryPose3D *pose)` | Move it; a kinematic body is what a moving platform is |
| `physics3d_body_set_filter(body, layer, mask)` | |
| `physics3d_body_get(body, FoundryBody3DDesc *out)` | Read any body, owned or not: shape, pose, kind, filter, user |
| `physics3d_character_create(self, const FoundryCharacterConfig *config, feet, user, FoundryCharacter *out)` | A capsule character with `collision3d.md` §7's settings |
| `physics3d_character_destroy(character)` | |
| `physics3d_character_move(character, displacement, FoundryCharacterMove *out)` | One move: feet, grounded, ground normal, walls, stepped, snapped, depenetrated, stuck |
| `physics3d_character_set_feet(character, feet)` | Teleport |
| `physics3d_character_feet(character, FoundryVec3 *out)` | |
| `physics3d_character_body(character, FoundryBody3D *out)` | The body a query hit names, so a mod can tell its character apart |

**Ownership is enforced here most of all.** The host records each body and character a mod
created, in a bounded table on the host (256 bodies and 16 characters by default), because
`physics3d` keeps one `user` value per body and that value is the mod's to choose. Destroying,
moving or refiltering a body the caller did not create is `FOUNDRY_ERR_REFUSED`, so the host's
room, the player and another mod's objects cannot be changed through the table, only read and
queried. A mod's body may block the player: that is what making an object solid means, and the
host chose to load the mod.

**Shapes are spheres, capsules and boxes.** Hulls need a point list crossing the boundary and a
geometry lifetime; meshes need a collision asset resolved by content ID. Both wait for a mod
whose object is not a primitive (§14). A content mod's object has mesh collision without any of
this, through its compiled `.fcol` (§10).

**Simulation discipline.** Bodies and characters change only when a mod calls; nothing ticks on
its own. A mod that moves a character from its system, at the fixed step, gets I9's replay.

## 9. `abi` and the header

- **`abi` is granted `render3d` and `physics3d`**, downward from L5, and still never `rhi` or
  `anim`. CLAUDE.md §4.3's `abi` line gains both at the close.
- **The host lends** `render3d_content: ?*render3d.Content`, `render3d_instances:
  ?*render3d.Instances`, a `render3d_camera: ?Camera3D` snapshot it refreshes each frame,
  `collision3d: ?*physics3d.World` with `collision3d_allocator`, and keeps its ownership tables.
  Each absence is `FOUNDRY_ERR_UNAVAILABLE` for its group, never a missing entry.
- **`FoundryApi_v6`** is v5's fields, then the 28 calls in the order §5, §6, §7, §8 list them.
  `api_version_6` joins `offered_api_versions` **in the same commit as the table** — M15 shipped
  v4 without it, and the external client was what found it.
- **Types**, each `extern`, explicitly padded, and offset-checked by `agreement` on every target:
  `FoundryVec3`, `FoundryQuat`, `FoundryMat4`, `FoundryTransform`, `FoundryPose3D`,
  `FoundryCamera3D`, `FoundryLight3D`, `FoundryShape3D`, `FoundryFilter3D`, `FoundryBody3DDesc`,
  `FoundryRayHit3D`, `FoundryHit3D`, `FoundryOverlap3D`, `FoundryCharacterConfig`,
  `FoundryCharacterMove`, and the handles `FoundryInstance`, `FoundryLight`, `FoundryBody3D`,
  `FoundryCharacter`. Enumerations (light kind, shape kind, body kind, parent mode) are `int32_t`
  with written values.
- **Validation is §6 of `public-abi.md`, all of it:** pointers before the host is looked up,
  values after; every float checked for NaN and infinity before it reaches simulation; unit
  quaternions within `Quat`'s tolerance; affine matrices; out-parameters written only on
  `FOUNDRY_OK`.
- **Names are permanent** (CLAUDE.md §7). The prefixes `render3d_`, `world_` and `physics3d_`
  match the modules a mod author reads about, beside v1's `render_` and `physics_`.

Nothing in v1–v5 changes, so every existing mod, the editor's client and the network client keep
their bytes. v6 is **frozen at M25's close**: M26 plays through Zig APIs, and a call it finds
missing goes into a later additive version (`3d.md` §10.1).

## 10. `sandbox3d`: two mods

**The content mod, `plinth`** (`samples/sandbox3d/testdata/mods/plinth/`): a stone plinth and its
material, with no code. Its glTF is generated in-repo by `scripts/m25/make_props.py`,
byte-reproducibly, as M20's and M24's are. Its `foundry:model_import` sets `collision true`, so
the compiler emits its `.fcol`. It adds one record of a new sample schema:

```fdt
@schema prop {
    model id
    position { x f32 y f32 z f32 }
    yaw f32 (default 0)
    scale f32 (default 1)
    collision id (optional)
}
```

`sandbox3d` draws **every** `sandbox3d:prop` record, in content-ID order, and adds each one's
collision mesh to the walk's world as a static body. That is the Tier 1 pattern any game uses:
the host enumerates records of a schema it owns, and a mod adds records. The sample's own package
has none, so a run without the mod is unchanged and M23's and M24's pinned hashes hold.

**Step 4 implementation clarification (2026-10-02):** the sample accepts at most 256 prop
records, ordered by unsigned content-ID hash. Exceeding that bound refuses the set rather
than silently truncating it. Invalid records or failed acquisitions are omitted with a
diagnostic, giving back any partial acquisitions. ADR-0057's rigid collision poses remain
authoritative: a collidable prop must have `scale 1`, with size baked at import; a decorative
prop may have a positive finite scale. Non-unit collidable scale refuses the entire prop,
never draws geometry at one size while colliding at another. No runtime-scaled collision
feature is introduced.
The draft's `(default none)` used a literal the FDT grammar does not have. `collision` is
optional, following the engine's existing optional material/model ID fields; absence reads
as `ContentId.none`. This corrects the authoring spelling, not the intended semantics.

**The native mod, `orbiter`** (`samples/sandbox3d/testdata/mods/orbiter/`): a C99 library built
by `build.zig` against the installed header, with a package that carries its own model and
material. Its `foundry_mod_init` asks for v6 and refuses itself legibly without it. It then:
- creates an entity with a `foundry:transform` and parents a second to it, then reads the child's
  world matrix (§6);
- raycasts down to find the floor, and creates an instance of its model there (§5, §7);
- overrides that instance's material with a second one from its package;
- adds a point light above it;
- creates a kinematic box body around it, so the player is stopped by it (§8);
- registers a system that turns the parent, propagation moves the child, and the system writes
  the child's world matrix to the instance and the body's pose each tick.

**Hosting native code is opt-in, by the host, per package.** `FOUNDRY_SANDBOX3D_NATIVE` lists
the package IDs the person running the sample consents to for this run. It is host bootstrap
(ADR-0031), not content: no package can grant it, and a mod named in it that is not also
selected loads nothing (ADR-0040's rule, applied without a profile). Without it the sample stays
content-only, as today. The sample binds `abi.Host` with its world, content, instances, camera
and collision world, then runs the native loader after content is live, as `public-abi.md` §13
orders.

**The tour gains a mod stage.** With both mods selected and `orbiter` consented,
`FOUNDRY_SANDBOX3D_WALK=tour` checks that the plinth is drawn and blocks a cast, that the
orbiter's instance, light and body exist and moved for a fixed number of ticks, and that the
player is stopped by the orbiter's body. It replays in a fresh process and requires the same
hash of the orbiter's poses. Without mods, the existing tour and its hashes are unchanged.

**Step 5 lifecycle clarification (2026-10-02), before implementation:** native systems
register after the orrery's existing propagation. The orbiter consumes the last propagated
child pose, then writes its parent's next local rotation. This deliberately uses §6's
last-propagation semantics and preserves one propagation per tick. It does not add a phase
or reorder the engine schedule. F9 rebuilds the sample's world, dropping registrations and
invalidating a native mod's entity handles: while any native image has run initialization,
the sample refuses F9 with a restart diagnostic. F5 and ordinary content reload remain
available; no native unload/reinitialization protocol is invented. An explicit
`FOUNDRY_SANDBOX3D_INSTANCES=1024` cost run fills the retained set with host-owned plinth
instances (including any orbiter instance in the total), never runs mod code in a frame,
and is separate from the ordinary orbiter budget. Fresh-process tour comparison is a
developer proof driver, not a runtime subprocess or a new ABI.

**Step 5 math-pin correction (2026-10-02), from targeted evidence:** linking the complete
ABI table pulls compiler-runtime sine/cosine definitions into the sample. `nm` shows the
Step 4 ReleaseSafe executable importing `_sin`/`_sinf`, while the Step 5 executable defines
them locally. Its no-mod and mod walker tours both produce the existing Zig-math pin
`62ed8c026c20482c`, rather than the existing Apple-math pin `fa431d9440d4cb2e`. No new hash
is accepted. As `anim/tests.zig` already does, the sample test must accept those two recorded
math variants rather than infer the provider solely from optimization mode. Every tick's
same-binary pose/palette replay remains byte-exact; the player pin remains unchanged.
This is ADR-0013's existing cross-binary distinction, not a relaxation of replay determinism,
a change to animation arithmetic, or a new portability claim.

## 11. The modding guide and the external consumer

`docs/modding/3d.md` is written the way `docs/modding/networking.md` was in M16: from a consumer
**outside the repository**, built only against the installed `foundry.h`, with every command run.
It covers a content mod's model, material and prop record, a native mod's instances, lights,
transforms and bodies, ownership and its refusals, and what v6 does not do. `native-mods.md`'s
statement that "the sandbox does not bind a native loader" gains its 3D exception.

`engine/tests/fixtures/render3d_client.c` is the in-repository conformance client: it calls
every v6 entry point and nothing else, the way `net_client.c` does for v5, and AGENTS.md's header
matrix compiles it as C99 and C++17 for macOS, Linux and Windows.

## 12. Verification

**Platforms first.** Nothing in `rhi`, the shaders or a backend changes: an instance is drawn by
the path every model already takes. **Windows/Vulkan, on the PC, is needed** (Step 6) for the
one new runtime path there, a native `.dll` loaded by a sample from a relocated install, and for
the native x86_64 `abi` suites, where struct layout and calling convention are what a cross
`check` compiles but does not run. **Linux is compile-only**: the loader's `.so` path predates
M25, and no window, surface, presentation or driver behaviour changes (`3d.md` §10.2).

**`render3d.Instances` (null backend):** every refusal of §4; submission order by slot; a
destroyed instance's model and materials released (refcounts back to their prior values); a
stale handle refused after slot reuse; lights beyond the frame's capacity counted, never fatal;
an instance whose model reloads into a skinned one refused at `submit` and counted; a
content-reload with a material override from another package seen at the next frame.

**`abi` (unit, with the test engine):**
- `sweep.zig` covers v6 by construction: every call with zeroed arguments returns an error and
  every call on an empty host answers `unavailable`;
- each call's refusals: null pointers, NaN and infinity in every float, non-unit quaternions,
  non-affine and non-finite matrices, zero and negative dimensions, an out-of-range enumeration, a
  content ID of the wrong schema, a skinned model, a stale handle, a foreign handle (`refused`),
  a capacity above the bound, a full table (`limit`); out-parameters untouched on every refusal;
- hierarchy refusals at the boundary (cycle, depth, unrepresentable, dead entity) with a
  snapshot of every component byte-identical before and after, as `hierarchy.md` requires;
- `agreement` offsets for every new type and the v6 table on every target; `offered_api_versions`
  includes 6.

**Hostile input (integration):**
- `engine/tests/fixtures/hostile3d_mod.c`, loaded through the real native loader, sends every
  refusal above and tries to destroy, move and refilter host bodies and another mod's instance.
  The host then draws a frame and runs the tour; both pass and the player's replay hash is
  unchanged;
- a **seeded argument sweep**: 10,000 calls a seed, across every v6 entry point, with random bit
  patterns for handles, IDs, floats (including NaN, infinities and denormals), enumerations and
  capacities, and pointers that are null or valid. No call faults, no assertion fires, every
  result is a documented code, and the host's state checks pass afterwards. Three fixed seeds run
  in `zig build test`.

**The external consumer:** `render3d_client.c` compiles in the header matrix and runs as a native
mod in an integration test, every call answering as documented. Out of the repository, the guide's
consumer (§11) builds against the installed header and runs in a relocated sample.

**The sample:** the tour with both mods passes headless on null, windowed on Metal and on
Windows/Vulkan from relocated ReleaseSafe installs (the native library beside its package), with
the replay hash stable on each machine; without mods, M23's `cb99ccfcf2b6d6c3` and M24's walker
hashes are unchanged. Both ad-hoc releases stage, since the sample gains a schema and test mods.

**Cost, measured inside the paced 60 Hz loop** at ReleaseSafe on the Mac and the PC: the median
and p95 of a new `abi.instances` zone around `Instances.submit` with the orbiter's instance and
light, **budget p95 under 0.05 ms**, and with 1,024 instances of the plinth recorded without a
budget, to show the cost of a mod that fills the table.

**By hand:** a person walks into the plinth and the orbiter, sees the orbiter turn under its
light, and says so.

## 13. Implementation order — eight bounded steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit. There
is no automatic chaining.

### Step 1 — `render3d`: the retained instance set

§4: `render3d.Instances`, its limits, refusals, ownership tag, submission order, reload behaviour
and the new `Stats` counters, with §12's `Instances` tests. No ABI. **Exit:** instances and lights
created, changed and destroyed through the set draw on the null backend in slot order, every
refusal is named, and every acquisition is released.

### Step 2 — `abi`: `FoundryApi_v6`

§5–§9: the build grants, the host's lent subsystems and ownership tables, the 28 calls, their
types in `foundry.h` and Zig, `agreement`, `offered_api_versions`, the sweep and the per-call
refusal tests. AGENTS.md's header matrix gains `render3d_client.c`. **Exit:** v6 is published
with every call tested against its refusals, the sweep covers it, the header compiles as C99 and
C++17 for three targets, and v1–v5's offsets are unchanged.

### Step 3 — hostile input and conformance

§12's hostile native mod through the real loader, the seeded sweep at three seeds, and
`render3d_client.c` loaded and run as a native mod. **Exit:** no hostile call faults or changes
anything it does not own, and the conformance client's every call answers as documented.

### Step 4 — `sandbox3d`: the content mod, on Metal

§10's `prop` schema, `scripts/m25/make_props.py`, the `plinth` package, drawing and colliding
every prop, and the tour's check of it. **Exit:** with `plinth` selected, the plinth draws lit and
blocks the player on Metal from a relocated install; without it, every pinned hash is unchanged.

### Step 5 — `sandbox3d`: the native mod, on Metal

§10's `FOUNDRY_SANDBOX3D_NATIVE` consent, the host binding and loader, the `orbiter` C mod built by
`build.zig` and installed beside its package, the tour's mod stage and replay, and the paced cost.
**Exit:** from a relocated ReleaseSafe Metal install with both mods, the orbiter turns, lights,
blocks and replays byte-exactly, and an unconsented `orbiter` loads its content but no code.

### Step 6 — Windows/Vulkan on the PC

The native `abi` and sample suites; `orbiter.dll` loaded from a relocated install; the tour with
both mods under synchronization validation and with layers off; the replay on that machine; the
recorded cost; pack-up. The PC rules stand: CPU at or under 50%, `-j2`, below-normal priority,
background jobs, a worktree. **Exit:** every suite and the tour pass natively with validation
clean, and the orbiter's replay is byte-identical on that machine.

### Step 7 — the external consumer and the guide

§11: an out-of-repository C99 mod built against the installed header, run in a relocated sample on
the Mac and compiled for Windows, and `docs/modding/3d.md` written from it. **Exit:** a mod built
outside the repository from the guide alone adds an object and a material through v6.

### Step 8 — Close M25

This step:
- reconciles `3d.md` §9 (what v6 covers: retained instances, no camera write, no animation) and
  §10's M25 row; `public-abi.md` gains a pointer to v6; `hierarchy.md` §3.5 and `collision3d.md`
  §12 record that their names are published; `native-mods.md`'s host note;
- adds `render3d` and `physics3d` to `abi`'s line in CLAUDE.md §4.3, moves ADR-0059 to Accepted
  and into §4.1, and updates §9's 3D row;
- updates AGENTS.md's header matrix if Step 2 changed it, the roadmap, the design index and
  `PROJECT_STATE.md`;
- runs the bar and tags `m25`. v6 is frozen from this commit.

It pushes only when asked, and stops before M26's design. **Exit:** every document names M25
complete and v6 frozen, and nothing names a contract the code does not have.

## 14. What stays open, deliberately

> **2026-10-18, at M26's close (CLAUDE.md §2, rule 17):** nothing here is deferred without an
> owner. Each item set aside below is either finished, in M26 Steps 8–11 for those that
> belonged to what was already built ([`playable3d.md`](playable3d.md) §12), or named by its
> milestone in [`docs/ROADMAP.md`](../ROADMAP.md)'s intent column (its 2026-10-17 note). A
> trigger written here still shapes that milestone's design; it no longer decides whether the
> item is built.

> **2026-10-02 (ADR-0060):** these items are now scheduled, in `docs/ROADMAP.md`'s long roadmap
> (M27–M149). Each trigger below no longer decides whether its item is built; it still names
> the need and the budget that milestone's design must meet.

| Deferred | Returns when |
| --- | --- |
| Animation through the ABI (poses, clips, skinned instances) | A mod needs an animated character; it would publish sampling over a model's named clips and a palette on an instance. **M48** (2026-11-06, M34's close): what it publishes is M34's `foundry:animator` and its events ([`animation-logic.md`](animation-logic.md) §12), not a pose. **Done in M48 (2026-12-23)** |
| A camera a mod writes | A mod needs a spectator or cutscene camera; it needs a host grant like `mods_write`. **Done in M48:** `render3d_camera_set`, by grant and held by one mod at a time |
| Runtime meshes, materials and textures from a mod | A mod needs procedural geometry or materials it cannot ship as content. **M28 built them in `render3d`** ([`runtime-geometry.md`](runtime-geometry.md), ADR-0063), owned by handle and never content; **M48 published them** in `FoundryApi_v10`, with mod-owned handles and per-mod byte limits |
| Mod-authored shaders and shading models | ADR-0015's trigger: a mod needs a look the engine's models cannot give |
| Hull and mesh shapes, and `contacts`, for mod bodies | A mod's object is not a primitive and is not content. **Done in M48** |
| An engine-declared "draws this model" component | A second host needs entity-driven drawing that a mod can join, or M26's sample does. **M26 did not fire it**: the court draws its level, beacons, gate and warden from its own state through `render3d`, and its mod is content only. It is M103's |
| 3D in the Lua script host | A script mod needs 3D; the script host's surface is validation over the table and would grow with it **Lua done in M49 (2026-12-25)**, [`lua-3d.md`](lua-3d.md) |
| Immediate-mode drawing through a frame callback | Retained instances measured as a burden for a real mod (thousands of short-lived objects a frame). **Answered in M48:** 2D and UI are drawn in a frame callback; 3D stays retained, with runtime meshes, particles and a batch write for many objects ([ADR-0107](../adr/0107-mods-draw-2d-in-a-frame-callback.md)) |
| Per-mod instance and body quotas | One mod starving another of a shared table in practice. **Done in M48:** limits per mod (ADR-0105) |
| `render3d_stats` for mods | A mod with a use for frame counts. **Done in M48** |
| A point or directional light accepted with zero cones | Mod authors keep tripping on it; it would be a later version's relaxation, since v6 refuses it and is frozen (Step 7). **Done in M48:** `render3d_light_create_ex` |

## 15. Decisions acceptance fixes

Every choice is recommended as written. Nothing blocks Step 1 once these are accepted.

| # | Choice | Where |
| --- | --- | --- |
| 1 | v6 is v5 unchanged plus 28 additive calls, frozen at the close (ADR-0004, `3d.md` §10.1) | §1, §9 |
| 2 | **3D drawing is retained, not immediate:** mod-owned instances and lights the host submits in its frame; no per-frame callback (ADR-0059) | §3 |
| 3 | The retained set is `render3d.Instances`, with an opaque owner tag; `abi` only translates | §4 |
| 4 | Models, materials and collision meshes cross as content IDs, never as handles or payloads | §3, §5 |
| 5 | **A mod may change or destroy only what it created**; foreign handles are `refused`, unlike 2D's bodies | §3, §8 |
| 6 | The transform calls publish `hierarchy.md` §3.5's names, with refusals mapped to boundary codes and nothing written on refusal | §6 |
| 7 | Queries are raycast, shape cast and overlap; bodies are sphere, capsule and box, static or kinematic; characters are published | §7, §8 |
| 8 | **No camera write, no animation, no runtime meshes or materials, no shaders, no Lua** in v6, each with its trigger | §5, §14 |
| 9 | `abi` is granted `render3d` and `physics3d`, never `rhi` or `anim`. *(Since M48 it is granted `anim`, `nav` and `locale` too, [ADR-0109](../adr/0109-abi-sees-anim-nav-and-locale.md); still never `rhi`.)* | §9 |
| 10 | `sandbox3d` gains a `prop` schema that a content mod adds records of, drawn and collided | §10 |
| 11 | **`sandbox3d` becomes the first sample to load native code**, only for packages named in `FOUNDRY_SANDBOX3D_NATIVE` | §10 |
| 12 | The two mods are `plinth` (content) and `orbiter` (native C99), generated and built in-repo | §10 |
| 13 | Hostile input is proven by a hostile native mod and a seeded sweep across every v6 call | §12 |
| 14 | Budget, read inside the paced loop: `abi.instances` p95 under 0.05 ms for the orbiter on both machines; 1,024 instances recorded without a budget | §12 |
| 15 | The PC is needed (Step 6) with the ordinary 50% CPU rule; Linux is compile-only, since nothing Linux-specific changes | §13 |

## Resolution — Step 2 caller identity, approved before implementation (2026-10-01)

The owner approved host-managed caller identity around native initialization and callbacks.
The shared table has no context argument, and its mutation signatures omit `self`, so an
owner tag alone cannot enforce §3. The host scopes identity around init, shutdown, systems
and component callbacks, restoring the previous identity after nested callbacks. Identity
is thread-local: another thread cannot inherit the driving thread's authority. Creation
checks that its explicit `self` matches this identity; mutation outside an identified
callback is `refused`. Reads and queries need no caller. This is bookkeeping in `abi`,
not a new callback kind or a change to v1–v5. Hosts invoking other native entry points must
scope them explicitly through the same host mechanism. Native code remains unsandboxed;
this prevents misuse through the table, not arbitrary memory writes or a mod directly
calling another mod's function. Failed initialization releases its new retained objects,
bodies and characters before invalidating the identity.

## Resolution — Step 1: the retained instance set (2026-10-01)

The owner's request for Step 1 accepted §15 as written, and ADR-0059 with it (CLAUDE.md §4.1
gains its row). Step 1 added `engine/src/render3d/instances.zig`, exported as
`render3d.Instances`, `InstanceHandle`, `InstanceLightHandle` and `InstancesLimits`. Nothing in
`abi`, the header or a sample changed.

**What the step pinned, where §4 left it open:**
- **The set holds no `Content`.** Every call that acquires or releases takes `*Content`
  (`create`, `destroy`, `setMaterial`, `submit`, `deinit`). The host owns both, and a set
  holding a pointer to a sibling would be a second owner of nothing.
- **Owner is stored, never checked.** `instanceOwner` and `lightOwner` return the tag or null
  for a stale handle. Step 2's boundary compares it with the caller, as §4 says.
- **Errors.** `InvalidHandle` covers a stale instance or light. `TooManyOverrides` names
  §4's eight-override bound, checked only when a new slot is overridden, so replacing one
  still fits. `Unsupported` is a skinned model. `InvalidTransform` refuses a non-finite world
  **or one whose last row is not `(0, 0, 0, 1)`**. That check is new here: `drawModel` checks
  only finiteness, but a projective pose is no pose, and v6's `FoundryMat4` will reach this
  call unchecked otherwise. The bounds are checked before anything is acquired, and a
  `setMaterial` acquires the new material before it releases the old, so every refusal holds
  and changes nothing.
- **A retained light never casts the shadow** (`InvalidShadowCaster` at create and set). The
  renderer allows one caster a frame, and §4 puts the host's lights first so they are never the
  ones a full frame drops. A mod's light claiming the shadow would take it from the host's sun
  whenever the host had none, so the rule is the same in every frame instead.
  *Note, 2026-11-15 (M40):* the renderer now lets any spot or point light cast, but a retained
  light still never does. Mod lights that cast, and a light's source radius in the public table,
  are M48's (`shadows-local.md` §15). *Since 2026-12-23 v10 has both; casting needs a grant and
  counts against the mod's limit.*
- **`submit` adds lights first, then draws instances**, each in ascending slot order. A light
  refused for room is counted in `Stats.instance_lights_dropped`. An instance whose draw content
  has made impossible (`InvalidModel`, `InvalidOverride`, `InvalidMaterial`, `InvalidMesh`,
  `MissingSkin`, `SkeletonMismatch`, `InvalidSkinCount`, `InvalidSkinMatrix`) is counted in
  `Stats.instances_refused`. `drawModel` records nothing on those. Anything else, such as
  `NotRecording`, allocation or the device, is the frame's failure and is returned.
- **`Limits.max_lights` above `render3d.max_lights` (16) is `InvalidConfig`.** §4's
  "16 in all" is the frame's capacity, and the set's default of 8 leaves the host the other half.
- **`Content` gained two reads, `slotCount` and `isSkinned`**, so the set validates an
  override's slot and refuses a skinned model without reaching into `Content`'s entries.
- The overlay's 3D line does not show the two new counters yet. Nothing displays them until a
  host submits a set (Step 5).

**Tests.**
- In `instances.zig` (unit): light refusals, the bound, owners, and stale handles after slot
  reuse; and the affine check.
- In `engine/tests/instances.zig`, against compiled packages through `model_content.zig`'s
  `Stack`, which is now `pub` for that reuse:
  - every create and override refusal leaves `Content`'s model, material and asset counts
    unchanged;
  - draws come in slot order, with overrides, hiding and moves;
  - the instance bound and the eight-override bound;
  - destruction gives every acquisition back, and stale handles stay refused after reuse;
  - retained lights follow the host's in slot order, with a reused slot keeping its place, and
    a full frame drops them, counted;
  - submission outside a frame is `NotRecording`;
  - a skinned model is `Unsupported`, and a plain one reloaded into a skinned one is counted at
    `submit` and draws nothing;
  - another package's override of a material reaches the instance's override at the next frame.

**Guards verified by mutation:** removing each guard below failed a test.
- the instance bound;
- the skinned refusal;
- releasing a replaced override;
- the affine last-row check;
- the shadow refusal;
- counting `MissingSkin`;
- counting dropped lights;
- the override cap;
- releasing on destroy.

**Bar:** `zig fmt --check`; `zig build test` **2,041 of 2,042**, the one expected skip, which is
six more than M24's close (two unit, four integration); `check` native, `-Drhi=metal`, Linux and
Windows null; the three 30-frame headless runs. All pass.

## Resolution — Step 2: the public v6 boundary (2026-10-02)

**Implemented from `f81c82e`.** `abi` now receives `render3d` and `physics3d` build grants,
not `rhi` or `anim`. The host lends content, the retained set, a camera snapshot and the collision
world/allocator. `public3d_types.zig`, `calls_public3d.zig`, the C header and `Api_v6` publish
§7's 28 calls: nine renderer, five hierarchy, three queries and eleven body/character calls.
The 233-call v5 prefix stays intact; v6 has 261 calls. `getApi`, native offered versions and
the pointer/absent-host sweep include v6. C and Zig agreement check every new value's size,
field offset and width, every tail offset and the complete v5 prefix.

**Ownership.** The approved caller mechanism above wraps native init/shutdown and registered
system/component callbacks, restores nested identity and refuses unscoped mutations. Creation's
explicit `self` must match. Existing component/system registration additionally refuses a
different explicit `self` when scoped, so a mod cannot manufacture another mod's callback
identity; direct unscoped host registrations remain compatible. No v1–v5 layout or function
prefix changes. The host has 256 body and 16 character ownership slots, recycling stale entries
without occupying the physics `user` value. Foreign live handles are `refused`; stale handles
are `invalid_handle`. Refusal and unbind release owned retained objects, characters and bodies.
Character backing bodies are never mutable through the body calls, even by their owner.

**Boundary details.** Null pointers are checked before service lookup; outputs are unchanged on
failure. Floats must be finite, poses affine and rotations nonzero/unit within ADR-0048's
tolerance; transform and light rotations normalize before storage. Reserved bytes and unused
primitive fields must be zero. Primitive kinds are sphere/capsule/box, body kinds static/kinematic,
light kinds directional/point/spot and parent modes local/keep-world. Hierarchy refusals preserve
local, parent and derived world state. Camera reads use only the supplied snapshot. Queries
are caller-independent, bounded at 4,096 output entries and report count/total for truncated
overlap; misses return a zero hit and false. A nonzero stale `ignore` body is invalid.
Primitive body reads are open; hull/mesh reads are `unsupported`, since v6 has no representation.
Skinned models and shadow-casting retained lights remain unsupported/refused as specified.

**Verification.** Sixteen focused table-driven/integration tests cover every pointer parameter,
each float field poisoned with NaN and both infinities, values/reserved bytes, ownership/stale
handles, thread isolation and nested callback identity, lifecycle cleanup, capacities, content
refusals, hierarchy atomicity, normalized rotations, characters and query hits/misses/truncation.
`abi-test` plus `abi-public3d-test` passes **150/150** in Debug; the focused suite passes
**16/16** in ReleaseSafe. Eighteen mutations were observed failing and restored: caller/creator
ownership, unscoped authority, scope restoration, callback scope, body/character/query caps,
shape enum, instance/light cleanup, C field width, v6 tail order, thread-local isolation,
stale query ignore, scoped registration ownership, transform normalization and light normalization.

The nine-command bar passes. The integration review exposed the ADR-0048 normalization issue;
after its localized fix, the affected test/check graphs were rerun, not the unrelated sample
runs. Final `test`: **2,058 of 2,059**, one expected skip; native, Metal, Linux-null and
Windows-null checks pass. All three 30-frame headless samples passed and do not use the new v6
calls. The installed header's `render3d_client.c` compiles as C99 and C++17 on native, Linux and
Windows targets. This consumer calls every new entry with typed values but is compile-only;
it does not claim Step 3's external/native runtime conformance. No PC runtime proof was required.

**Stop before Step 3.** No native hostile mod, seeded hostile sweep, sample package/consent path,
camera mutation, animation or runtime geometry was added. The durable parent architecture and
author-guide reconciliation remains the milestone's later planned work.

## Resolution — Step 3: native hostile input and conformance (2026-10-02)

**Implemented from `97f8932`.** No production table, host, ownership rule or architecture
changed. Two separately linked C99 libraries consume only `foundry.h` and are copied to a
package-local directory, then opened by the real native loader with an ABI-6-only entry.

`render3d_client.c` now checks each of the 28 calls rather than merely compiling them. It
creates/moves/overrides/sets visibility on an instance, creates/changes a light, reads the camera, uses all
five hierarchy entries, creates/moves/refilters/reads a primitive body, checks query hit values
and overlap counts, and creates/moves/teleports/reads/removes a character. It checks the
64-bit physics user value and gives every acquisition back. A derived matrix is `not_found`
before propagation; after the host propagates, a registered native callback checks its exact
matrix and destroys the temporary entity. This is the in-tree runtime proof, not Step 7's
out-of-repository guide consumer.

`hostile3d_mod.c` independently poisons every input float with NaN and both infinities,
checks every nullable parameter, enums/reserved bytes/dimensions, non-unit rotations,
non-affine matrices, wrong-schema and skinned content, stale handles and stale query-ignore,
query capacity, full instance/light/body/character pools, and hierarchy cycle/depth/singular/
unrepresentable/dead-entity refusals. It tries to impersonate another mod and mutate the
host's bodies, another mod's instance/light/body/character, and its own character's backing
body. Successful completion deliberately returns `refused` so the real loader's failed-init
sweep runs. Its failure-line probe distinguishes that deliberate result from a failed check.
Every hierarchy component is byte-identical afterwards, protected body values agree, retained
draw/light fingerprints agree, and the integration host's 120-tick player tour replays exactly.
The sandbox-native tour cannot run yet: hosting that path is Step 5, and remains there.

**Seeded sweep.** Seeds `0x25`, `0x5eed1234`, `0xdeadbeefcafebabe` each make exactly 10,000
calls. Reflection cycles all 28 entries (357 or 358 calls each), combining well-formed values
with random bits for handles/IDs/floats/enums/capacities and frequent NaN/infinity/denormal
values. Pointers are null or valid, with a full 4,096-element overlap buffer and distinct
parameter storage. Every refusal preserves all writable storage; iterator/registration/internal
results are rejected as undocumented for v6. Foreign objects survive; newly created objects
are swept, then a frame and the character replay pass. Entities remain world-owned, so valid
hierarchy writes are exercised on a separate test entity, not incorrectly treated as forbidden.

**Build and evidence.** Both fixtures are in `test`/`check`; `abi-public3d-test` now has
**21/21** passing tests in Debug, and `abi-public3d-proof` selects the five Step 3 proofs,
passing **5/5** in Debug and ReleaseSafe. Native-fixture compilation includes a header-byte
digest so a header-only edit cannot leave an old C object accepted. Four mutations were caught
and restored: foreign-owner acceptance, writing a body output on refusal, sweeping the wrong
owner, and reducing the seeded coverage. The nine-command bar passes, **2,063 of 2,064 tests**,
one expected skip. Native/Metal and Linux/Windows null checks, three headless samples and all
six installed-header C99/C++17 compilations pass. No renderer/backend, sample, content/release
description or production ABI changes require a PC run or release staging at this step.

**Stop before Step 4.** No `prop`, `plinth`, `orbiter`, sample consent/hosting, camera write,
animation binding, runtime geometry or Lua surface was implemented. No new ADR was required.

## Resolution — Step 4: the content-only plinth, on Metal (2026-10-02)

**Implemented from `6ea6548`.** The base package declares `sandbox3d:prop` but no prop records.
`samples/sandbox3d/props.zig` enumerates the merged store, orders IDs by unsigned hash, acquires
each accepted model through `render3d.Content` and draws it in that order. Optional collision
is an ordinary `foundry:collision_mesh` asset, copied through `World.addMesh` into a static
body at the record's position/yaw, with the prop's hash as its user value. It holds handles and
copied settings, never package or payload pointers. The same generation seam refreshes props,
visual content and the walk; old bodies retire before meshes, and asset/model references are
released. Player and walker state remain their existing followers' responsibility.

**The bounded contract:** at most 256 records, refusing the set rather than truncating it;
finite positions within physics' coordinate bound, yaw within ±2π, scale in `(0, 100]`, and
nonzero model IDs. Missing/wrong-kind models/collision, skinned models and malformed settings
are omitted with a diagnostic. Failed acquisitions give everything back, including a model
acquired before a missing collision was discovered. Source reloads use the asset registry's
current valid payload; a failed candidate preserves that asset's last valid bytes, as before.
Removing a prop removes its collision, not merely its visible model.

**Design clarification, recorded above before implementing it:** `(default none)` is not FDT
syntax. `collision id (optional)` gives the intended absent-as-none semantics, matching the
engine's existing optional ID fields. ADR-0057 is unchanged: collision poses have no scale,
so a non-unit scale on a solid prop refuses the whole prop; decorative scaling works. No
runtime-scaled collision or new engine component was added, and no new ADR was required.

**The package:** `testdata/mods/plinth` contains an authored lit stone material, one import with
`collision true` and one prop at `(-2.2, 0, 1.6)`, out of the existing tour/patrol paths.
`scripts/m25/make_props.py` generates its 72 vertices/36 triangles in glTF/bin form without
downloads; regeneration is SHA-256 identical. The normal package compiler emits the model,
mesh and `.fcol`. `build.zig` compiles the fixture against core and sandbox3d for the tests;
it is not automatically selected or installed as a required package. The runtime proof builds
it with `fpack` into the scratch player's mods directory and explicitly selects
`FOUNDRY_SANDBOX3D_PACKAGES=plinth:content`, using the existing discovery path.

**The tour:** only when the plinth record is present, it checks that a model part was actually
submitted (an accepted model with missing visual residency is not enough), casts the player's
capsule into its body and drives 120 ordinary forward moves. The player stops after 0.1950 m;
a refused step at the broad base need not increment the wall counter, so blocking is checked
from displacement, not that counter alone. Later frames face the prop. The old tour hash is
not extended or changed; the replay constructs the same prop collision in its fresh world.

**Tests and evidence:** four package-level tests cover lit drawing and player blocking,
validation/defaults/decorative scale, every merged prop in sorted submission order, missing/
wrong-kind/skinned/scaled-solid refusals, partial-acquisition rollback, refresh/removal,
the set limit, copied collision reload and failed candidates. The focused
`zig build sandbox3d-props-test -Dplatform=null -Drhi=null` passes **5/5** including the root;
the full sample suite passes **20/20** on null Debug, null ReleaseSafe and Metal ReleaseSafe.
Ten meaningful mutations fail and are restored: finiteness, position bounds, scaled collision,
skinned refusal, capacity, ordering, acquisition rollback, mesh retirement, collision pose,
and falsely counting a zero-part submission. The ordering mutation exposed an accidentally
pre-sorted fixture, corrected to reverse its declarations before accepting the test.

Base and plinth tours pass on null Debug and from a **relocated, read-only ReleaseSafe Metal
install**, with scratch user data and Zig/SDK off PATH. Both Metal tours have zero skipped
frames. Player replay remains `cb99ccfcf2b6d6c3`; walker replay remains `62ed8c026c20482c`
in Debug and `fa431d9440d4cb2e` in ReleaseSafe, including with the mod selected. The nine-command
bar passes: **2,067 of 2,068 tests**, one expected skip; native/Metal and Linux/Windows null
checks and three headless samples. Both ad-hoc macOS releases stage; none claims public
signing/notarization. Linux is compile-only and no Windows runtime proof is needed here.

**Stop before Step 5.** No native consent, loader/host binding, orbiter, retained submission
cost, new ABI, backend/shader, animation binding or guide was added. The milestone's person's
by-hand walk/watch remains unclaimed, not confused with these executable tours.

## Resolution — Step 5: the consented native orbiter, on Metal (2026-10-02)

**Implemented from `4ef1dda`.** `samples/sandbox3d/native.zig` owns a heap-stable `abi.Host`,
its native loader and `render3d.Instances`; the sample lends its orrery world, content, camera
snapshot and collision world. The host binds after content and collision are live, loads only
resolved entries named by `FOUNDRY_SANDBOX3D_NATIVE`, and shuts down/unbinds before the sample
or engine retires any lent subsystem. The per-run consent list is deduplicated and bounded at
64 IDs; malformed/overflowing input refuses the whole grant rather than accepting a prefix.
No content, profile or public call grants consent. A consented but unselected package is absent
from the resolved entries and cannot run; unconsented native content remains loaded.

**The fixture and installation:** `testdata/mods/orbiter` is an ordinary ABI-6 native package
with a generated rigid box model, bronze and blue lit materials, and a header-only C99 library.
`build.zig` compiles it with strict C warnings against the installed `foundry.h`, includes a
header-byte cache dependency, and installs the library in `content/orbiter` beside its package.
Plinth and orbiter are optional installed packages, not required or automatically selected.
The generator now produces both, with plinth unchanged and both byte-reproducible. Cross
checks also compile the C99 library for Linux/Windows; neither is a runtime claim here.

The mod asks for v6 and refuses without it. Init raycasts the floor, creates parent/child
transforms, retains its model with the blue slot override, adds a point light and creates a
kinematic box matching the visible geometry. A registered system reads the child's last
propagated matrix, writes the instance/body/light placement, then writes the parent's next
rotation. Placement at `(0, 0.5, 2)` with a 0.15 m child offset leaves the existing player and
walker routes clear. An earlier trial placement intersected the existing tour and was moved,
not hidden behind a collision exception. The single propagation and F9 refusal follow the
pre-implementation lifecycle clarification in §10. F5 and content reload remain available.
No ABI or engine scheduling change, new callback, unload protocol or ADR was required.

**Submission and executable tour:** retained lights/instances submit after the host's own
lights and draws, inside a new `abi.instances` profile zone. The tour observes actual native
objects, requires a material override and matching visual/kinematic pose, records 360 ticks
of visual/body/light matrices, rejects stationary motion or a light-only submission, casts
the actual player capsule at the orbiter and drives ordinary player movement into it. The
player stops after 0.5450 m; plinth still stops it after 0.1950 m. The proof selects a clear
approach among the four local sides, so the room's table/wall cannot masquerade as this body.
`FOUNDRY_SANDBOX3D_INSTANCES=1024` fills the retained set with host-owned plinth instances for
the separate cost run. `FOUNDRY_SANDBOX3D_NATIVE_TRACE` writes the fixed proof matrices only
after a completed native tour; this is developer evidence, not a save or a public asset format.

`scripts/m25/tour.py <relocated>/bin/sandbox3d <fresh-scratch-output>` runs two actual processes,
with disposable HOME/APPDATA and Zig/SDK off PATH, checks every tour marker and zero skipped
frames, and compares the complete **69,120-byte** traces, not just hashes. Both relocated,
read-only ReleaseSafe Metal and null proofs pass: native hash `d6ac3adfabc2c0c2`, unchanged
player `cb99ccfcf2b6d6c3`, walker `62ed8c026c20482c`. A separate relocated Metal run with both
packages selected but no native consent loads all four packages and no code. The no-mod Metal
tour also passes. The math-provider correction in §10 explains why the optimized walker now
uses its already-existing Zig-math pin; both old math pins remain accepted, and same-binary
pose/palette replay is still byte-exact. No animation arithmetic changed.

**Paced Metal cost:** over the last 240 frames of the 60 Hz ReleaseSafe tour, orbiter's one
instance/light costs median **0.0014 ms**, p95 **0.0020 ms** (second process 0.0003/0.0018 ms),
below the 0.05 ms budget. The 300-frame cost run with **1,024** plinth instances records
median **0.0790 ms**, p95 **0.1064 ms**, without a budget; no frames are skipped.

**Tests and verification:** three new tests cover bounded/deduplicated/invalid consent,
consent without selection, content without consent, real C99 loading, parent/child movement,
actual material/light submission, absent/hidden/stationary/mismatched-pose proof refusal,
player blocking, old player replay, native replay, the 1,024-instance bound, cleanup and a safe
inactive callback after unbind. The focused suite is **4/4**, including the root; the full
sample suite is **23/23** on null Debug, null ReleaseSafe and Metal ReleaseSafe. Eight guard
mutations fail and are restored: native consent, malformed-list atomicity, list capacity,
F9 protection, stationary motion, light-only submission, draw-proof gating and visual/collision
rotation agreement. The last non-mutating rotation proof check was verified by the affected
Metal/null suites and the final null process proof; it does not invalidate the already-clean
Metal submission measurements or earlier trace equality.

The nine-command integration bar passes: **2,070 of 2,071 tests**, one expected skip;
native/Metal and Linux/Windows null checks and three headless samples. Both ad-hoc macOS
releases stage; no public signing/notarization is claimed. The published ABI/header did not
change, so Step 3's installed-header matrix remains accepted. No PC or Linux runtime proof
is required here. The milestone's person's by-hand walk/watch remains unclaimed.

**Stop before Step 6.** Windows/Vulkan runtime qualification, the outside guide/consumer and
milestone close remain Steps 6–8. No camera write, animation binding, runtime geometry/material
creation, shader, Lua or later-step behavior was added.

## Resolution — Step 6: Windows/Vulkan on the PC (2026-10-02)

**Qualified at `d0ec988`, with no engine, sample, ABI or shader change.** The PC held a clean
linked worktree at that exact commit, transferred by Git bundle and never pushed. Everything
ran through `scripts/m25/windows.ps1`, a developer harness and not a build prerequisite: it
gates every child on measured total CPU at or under 50%, runs at below-normal priority on two
logical processors with `-j2`, and refuses stale output rather than accepting an earlier run.
An earlier session's attempt was interrupted by that CPU gate and left partial evidence; none
of it is relied on here. The whole qualification was rerun into a fresh output directory with
the machine at about 5% CPU, and that run alone is the record.

**Suites, natively on Windows:** `abi-test`, `abi-public3d-test` and `sandbox3d-test` pass
**178 of 178** on null Debug and again on null ReleaseSafe; `sandbox3d-test -Drhi=vulkan` in
ReleaseSafe passes **23 of 23**, the same count as Metal's. The real `orbiter.dll` and the
hostile fixtures are loaded by those suites through the Windows loader.

**The relocated install:** `zig build install -Drhi=vulkan -Doptimize=ReleaseSafe` to a
staging prefix, moved, then denied write, append, attribute and delete rights through
inherited ACLs. A write probe into it is refused. `orbiter.dll` sits in `content\orbiter`
beside its package. The tours run with `PATH` reduced to the system directories, so neither
Zig nor the Vulkan SDK binaries are reachable, and with a disposable `APPDATA`/`HOME` each.

**The tour, in the desktop session at normal integrity:** three fresh processes on the Intel
Arc A750 (Vulkan 1.4, 4x MSAA), with plinth and orbiter selected and the orbiter consented.
Two run under `VK_LAYER_KHRONOS_validation` with synchronization validation; the layer's own
`CURRENT-VALIDATION-ENABLED` line lists Synchronization, and both logs contain that
information block and nothing else. The third runs with every layer disabled, and the loader's
log confirms none was inserted. Each reports the mod's `v6 initialized (instance, override,
light, hierarchy, solid)`, the plinth pass (blocked after 0.1950 m), the orbiter pass (blocked
after 0.5450 m), the player replay `cb99ccfcf2b6d6c3`, the walker pass `62ed8c026c20482c` and
zero skipped frames over 2,098–2,099 paced frames. The three **69,120-byte** traces are
byte-identical (compared whole; SHA-256 `3c1a53d7…d5c66b`). The in-application native hash is
`d6ac3adfabc2c0c2`, the same value Metal recorded; that agreement is observed, not a
cross-machine guarantee (ADR-0013).

**Paced cost on that machine,** over the last 240 frames at 60 Hz: one orbiter instance and
light cost median/p95 **0.0009/0.0013 ms** and **0.0008/0.0012 ms** under validation and
**0.0007/0.0012 ms** with layers off, against the 0.05 ms budget. The 1,024-instance run,
layers off, records **0.1498/0.1518 ms** with no budget and no skipped frames; that is about
1.4 times Metal's figure and is recorded, not judged.

**Harness guards:** `scripts/m25/windows_tests.ps1` injects a 51% load and existing evidence,
and the harness refuses all three cases (busy machine, stale build output, stale trace) before
launching any child: 3 of 3.

**Pack-up:** the proof directories, the worktree, the bundle, the copied scripts and the
scheduled task are removed from the PC; its older checkouts are untouched. Nothing of the
machine's identity is recorded here.

The local nine-command bar passes unchanged: **2,070 of 2,071 tests**, one expected skip.
Linux remains compile-only for this milestone. A person's by-hand watch remains unclaimed.

**Stop before Step 7.** The external consumer, the guide and the close remain Steps 7–8.

## Resolution — Step 7: the external consumer and the guide (2026-10-02)

**The consumer.** `beacon` is a package written in a directory outside the checkout: a
manifest, two authored materials, a `foundry:model_import` of a glTF with `collision true`, one
`sandbox3d:prop`, and a C99 library that sees only the installed `foundry.h`. Its content half
adds a solid stone pillar with no code. Its native half raycasts for the floor, checks that
destroying the host's floor body is `REFUSED`, creates a transform entity, a retained instance
with a slot-0 material override, a retained point light and a kinematic box, reads the camera,
and registers a fixed-tick system that reads the propagated pose, moves what it owns and
confirms by raycast that its own box is hit. It is not committed: the guide is its record, and
a game's code does not live here (ADR-0017).

**The runs.** Built with the installed `fpack` and `zig cc` against a ReleaseSafe install that
was moved and made read-only, with `PATH` reduced to the system directories and a disposable
`HOME` holding the package in the player's mod directory. On Metal, 360 paced frames with none
skipped: the mod's three log lines, 4 lights and 46 draws against 3 and 44 without it, and
`abi.instances` median/p95 0.0009/0.0013 ms. On null, the same lines and counts headless. With
the package selected but not consented, the content pillar appears (45 draws) and the log
states that no code ran. The library compiles as strict C99 for macOS, Windows and Linux and
as C++17; the Windows and Linux libraries are compiled, not run. Compiling the package twice
gives identical bytes.

**From the guide alone.** `docs/modding/3d.md` embeds the three files verbatim. They were then
extracted from the guide into a fresh directory and built with the guide's commands: the
package is byte-identical to the original and the Metal run repeats. That is the exit
criterion checked literally.

**What the outside consumer found.** A zeroed point light is refused with
`INVALID_ARGUMENT`: `lighting.valid` requires `inner_cone < outer_cone` for every kind, and
the boundary passes a mod's light to it unchanged. The in-tree orbiter sets a cone on its point
light and so never showed it. The behaviour is kept, because relaxing it changes what Step 3's
sweep and Step 6's Windows runs qualified; instead the header's v6 comment now states the rule
with the colour and range bounds, and the guide lists it first among the light rules. **This
is for the owner to confirm at the close:** whether v6 should instead supply the cone for
non-spot lights is the one contract question this step leaves, and it must be settled before
the table freezes. Two smaller findings went into the guide only: `fpack` refuses an output
directory that contains the package, and a package must be compiled against every package
whose schema it uses.

**Documents.** `native-mods.md`'s statement that the sandbox binds no native loader now names
the 3D sandbox as the exception and gains a v6 section; the modding index counts 261 calls.

**Verification.** The header changed by a comment only, so the installed-header matrix was
rerun: `render3d_client.c` and the external `beacon.c` compile as C99 and C++17 for macOS,
Linux and Windows. The nine-command bar passes: **2,070 of 2,071 tests**, one expected skip.
No engine behaviour, ABI layout, sample or shader changed. A person's by-hand watch of the
walker and of this mod remains the owner's.

**Stop before Step 8.**

## Resolution — Step 8: M25 closed (2026-10-02)

**`FoundryApi_v6` is frozen from this commit:** v5 unchanged plus 28 calls, 261 in all.

**The one open contract question is settled by leaving the contract as qualified.** Step 7
asked whether v6 should supply the cone for point and directional lights. The owner asked for
the close without choosing otherwise, so the behaviour that Step 3's sweep and Step 6's Windows
runs qualified stands: every light kind needs `inner_cone < outer_cone`. The header states it,
the guide leads with it, and §14 records the trigger for relaxing it in a later version.
Relaxing is additive in effect (inputs refused today would be accepted), so it does not need
v6 to stay open.

**Reconciled where each claim originated:**
- `3d.md` §9 now says what v6 publishes and what it does not (retained instances, camera read
  only, ownership, no animation, runtime geometry or shaders); §10's M25 row is done;
- `public-abi.md` records v6 at 261 calls and points here;
- `hierarchy.md` §3.5 and `collision3d.md` §12 record that their names are published;
- `native-mods.md` names the 3D sandbox as the native-loading host and lists v6 as frozen;
- CLAUDE.md §4.3 adds `physics3d` and `render3d` to `abi`'s line (the build graph has had them
  since Step 2) and `abi` and `mod` to `sandbox3d`'s grant; §4.1's ADR-0059 row and §9's 3D
  row name M25 done;
- AGENTS.md's header matrix has named `render3d_client.c` since Step 3 and needed no change.

**The by-hand watch is recorded.** On 2026-10-02 the owner watched the 3D sandbox and reported
the walker's walking around as very good. That closes the item M24 left open
(`animation3d.md`), and it is the person's look this milestone's own steps did not claim.

**What M25 leaves, deliberately:** everything in §14. Linux stayed compile-only, as planned;
the external mod's Windows and Linux libraries are compiled and not run; no release artifact
changed.

The close is documentation only, on a tree whose bar passed at Step 7 with **2,070 of 2,071
tests**, one expected skip; `zig fmt --check` and the links added here were rechecked.
**Stop before M26's design.**
